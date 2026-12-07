//! Asynchronous global shortcut bridge plugin facade.
//!
//! Provides `register`, `unregister`, and `unregister-all` actions through the bridge plugin model.
//! The ArkTS side uses `inputConsumer.on('hotkeyChange', ...)` to interact with the system
//! shortcut manager. Triggered shortcuts are pushed back to Rust via `invokeNativeSync` as
//! `on-shortcut-triggered` main-thread events, decoded here and forwarded through a crossbeam
//! channel for consumer consumption.
//!
//! Version guard: `inputConsumer` hotkey registration requires API 14+. On lower API levels,
//! `register` silently returns `Ok(())`.
//!
//! ## Registration generations (stale-registration race)
//!
//! Registration is fire-and-forget: the caller's local shortcut store is
//! updated synchronously while the physical `inputConsumer` registration runs
//! here and can be served out of order. Without an ordering token, a `register`
//! dispatched before a later `unregister` / `unregister-all` can arrive
//! afterwards and resurrect a physical registration the caller no longer
//! tracks.
//!
//! Every register / unregister / unregister-all request therefore carries an
//! **optional** `generation`: a monotonically increasing sequence number
//! sampled at dispatch time. The ArkTS side keeps a global floor (raised only
//! by `unregister-all`) plus a per-id watermark (raised by every request for
//! that id) and rejects requests whose generation is older than the watermark
//! they would affect.
//!
//! The field is optional on purpose: it is an additive wire change to the
//! existing named types, so new crates keep working with older ArkTS HARs
//! (they ignore the unknown field) and older crates keep working with new
//! HARs (no generation means no ordering information, i.e. the pre-generation
//! behaviour). The plain [`GlobalShortcutClient::register`] /
//! [`GlobalShortcutClient::unregister`] /
//! [`GlobalShortcutClient::unregister_all`] methods stamp calls from a
//! process-wide monotonic counter, so normal callers get the ordering fix
//! without an API change. Callers that need their own ordering (sampling
//! under the lock that mutates their local store) use the
//! `*_with_generation` variants.
//!
//! Caller contract for the `*_with_generation` variants (not enforceable from
//! this crate):
//!
//! - Sample `generation` under the same lock that mutates the caller's local
//!   store, so generation order matches store update order. Sampling outside
//!   that lock lets two threads disagree — `unregister(6)` can update the store
//!   before `register(5)`, after which the ArkTS side rejects the register the
//!   store believes succeeded, leaving a dead hotkey.
//! - Keep the counter monotonic for the lifetime of the ArkTS plugin instance.
//!   A new instance starts with cleared watermarks, so a fresh counter is fine
//!   there.

use std::sync::atomic::{AtomicU32, Ordering};
use std::sync::OnceLock;

use crossbeam_channel::{unbounded, Receiver, Sender};
use napi_derive_ohos::napi;
use napi_ohos::bindgen_prelude::Unknown;
use napi_ohos::{Error, Result};
use openharmony_ability::{
    impl_bridge_napi_type, version, AsyncBridge, BridgeCallOptions, BridgeContextRequirement,
    BridgeMainThreadEvent, BridgeNapiType, BridgePlugin, BridgeRuntime, OpenHarmonyApp,
};

/// OHOS `inputConsumer.preKeys` supports at most 2 modifier keys.
const MAX_MODIFIERS: usize = 2;

/// Minimum API level for `inputConsumer.on('hotkeyChange')`.
const MIN_HOTKEY_API_VERSION: i32 = 14;

// ── Bridge plugin declaration ─────────────────────────────────────────────────

pub struct GlobalShortcutBridgePlugin;

impl BridgePlugin for GlobalShortcutBridgePlugin {
    type Mode = AsyncBridge;

    const ID: &'static str = "ohos.global-shortcut";
    const REQUIRED_CONTEXTS: &'static [BridgeContextRequirement] =
        &[BridgeContextRequirement::Ability];

    fn on_main_thread_event<'env>(
        &self,
        event: BridgeMainThreadEvent<'env>,
    ) -> Result<Unknown<'env>> {
        match event.name() {
            "on-shortcut-triggered" => {
                let triggered: ShortcutTriggeredEvent = event.decode()?;
                let _ = SHORTCUT_EVENT_CHANNEL
                    .get()
                    .map(|(sender, _)| sender.send(triggered));
                event.respond(true)
            }
            other => Err(Error::from_reason(format!(
                "Unsupported ohos.global-shortcut main-thread event '{other}'"
            ))),
        }
    }
}

// ── Crossbeam event channel ───────────────────────────────────────────────────

static SHORTCUT_EVENT_CHANNEL: OnceLock<(
    Sender<ShortcutTriggeredEvent>,
    Receiver<ShortcutTriggeredEvent>,
)> = OnceLock::new();

fn shortcut_event_channel() -> &'static (
    Sender<ShortcutTriggeredEvent>,
    Receiver<ShortcutTriggeredEvent>,
) {
    SHORTCUT_EVENT_CHANNEL.get_or_init(unbounded)
}

// ── register ──────────────────────────────────────────────────────────────────

#[napi(object)]
#[derive(Clone, Debug)]
pub struct ShortcutRegisterRequest {
    pub id: u32,
    /// Modifier key names: `"Control"`, `"Shift"`, `"Alt"`, `"Super"`.
    /// At least 1 is required; at most 2 are supported (OHOS `inputConsumer.preKeys` limit).
    pub modifiers: Vec<String>,
    /// Key name: `"A"`, `"F5"`, `"Space"`, etc.
    pub key: String,
    /// Optional registration generation: a strictly increasing sequence
    /// number sampled at dispatch time, under the same lock that mutates the
    /// caller's local shortcut store. The ArkTS side rejects requests carrying
    /// a generation older than the newest one it has served (see the module
    /// docs: stale-registration race). `None` keeps the pre-generation
    /// behaviour and stays wire-compatible with older callers and HARs.
    pub generation: Option<u32>,
}

impl_bridge_napi_type!(
    ShortcutRegisterRequest,
    "ohos.global-shortcut.RegisterRequest"
);

// ── unregister ─────────────────────────────────────────────────────────────────

#[napi(object)]
#[derive(Clone, Debug)]
pub struct ShortcutUnregisterRequest {
    pub id: u32,
    /// Optional operation generation (see
    /// [`ShortcutRegisterRequest::generation`]): the per-id watermark on the
    /// ArkTS side is raised to this value, so any in-flight register for the
    /// same id dispatched earlier (smaller generation) is rejected on arrival.
    pub generation: Option<u32>,
}

impl_bridge_napi_type!(
    ShortcutUnregisterRequest,
    "ohos.global-shortcut.UnregisterRequest"
);

// ── unregister-all ────────────────────────────────────────────────────────────

#[napi(object)]
#[derive(Clone, Debug, Default)]
pub struct ShortcutUnregisterAllRequest {
    /// Optional sweep generation (see
    /// [`ShortcutRegisterRequest::generation`]): the ArkTS side raises its
    /// global generation floor to this value, so any in-flight register
    /// dispatched earlier (smaller generation) is rejected on arrival instead
    /// of resurrecting a hotkey after the sweep. `None` sweeps without raising
    /// the floor (pre-generation behaviour).
    pub generation: Option<u32>,
}

impl_bridge_napi_type!(
    ShortcutUnregisterAllRequest,
    "ohos.global-shortcut.UnregisterAllRequest"
);

// ── acknowledgement ───────────────────────────────────────────────────────────

#[napi(object)]
#[derive(Clone, Debug)]
pub struct ShortcutAcknowledgement {
    pub accepted: bool,
}

impl_bridge_napi_type!(
    ShortcutAcknowledgement,
    "ohos.global-shortcut.Acknowledgement"
);

impl ShortcutAcknowledgement {
    fn ensure(self) -> Result<()> {
        if self.accepted {
            Ok(())
        } else {
            Err(Error::from_reason(
                "Global shortcut plugin rejected the requested operation",
            ))
        }
    }
}

// ── triggered event (ArkTS → Rust reverse event) ──────────────────────────────

#[napi(object)]
#[derive(Clone, Debug)]
pub struct ShortcutTriggeredEvent {
    pub id: u32,
    /// `"Pressed"` or `"Released"`.
    pub state: String,
}

impl_bridge_napi_type!(
    ShortcutTriggeredEvent,
    "ohos.global-shortcut.TriggeredEvent"
);

// ── Modifier validation ────────────────────────────────────────────────────────

/// Validates and deduplicates consecutive modifier entries.
///
/// - At least 1 modifier is required (OHOS `inputConsumer.preKeys` must be non-empty).
/// - At most 2 modifiers are supported (OHOS `inputConsumer.preKeys` limit).
/// - Consecutive duplicate modifiers are removed (e.g. `["Control", "Control"]` → `["Control"]`),
///   matching the legacy `dedup()` behavior.
fn validate_and_dedup_modifiers(modifiers: &[String]) -> Result<Vec<String>> {
    if modifiers.is_empty() {
        return Err(Error::from_reason("At least 1 modifier key is required"));
    }
    if modifiers.len() > MAX_MODIFIERS {
        return Err(Error::from_reason(format!(
            "OHOS supports at most {} modifier keys",
            MAX_MODIFIERS
        )));
    }
    let mut unique: Vec<String> = modifiers.to_vec();
    unique.dedup();
    Ok(unique)
}

// ── Client facade ─────────────────────────────────────────────────────────────

/// Process-wide monotonic operation counter used by the convenience methods.
///
/// Starts at 1 so `0` remains a valid explicit value for callers that stamp
/// their own operations (the ArkTS side cannot use `0` as a sentinel). Wraps
/// after `u32::MAX` operations; the ArkTS watermarks only compare relative
/// order, and reaching the wrap point requires billions of shortcut calls.
static NEXT_GENERATION: AtomicU32 = AtomicU32::new(1);

fn next_generation() -> u32 {
    NEXT_GENERATION.fetch_add(1, Ordering::Relaxed)
}

/// Worker-safe facade for the system global shortcut manager.
#[derive(Clone)]
pub struct GlobalShortcutClient {
    bridge: BridgeRuntime,
}

impl GlobalShortcutClient {
    pub fn new(app: &OpenHarmonyApp) -> Result<Self> {
        Ok(Self {
            bridge: app.bridge()?,
        })
    }

    async fn call<Request, Response>(&self, action: &str, request: Request) -> Result<Response>
    where
        Request: BridgeNapiType,
        Response: BridgeNapiType,
    {
        self.bridge
            .call_async::<GlobalShortcutBridgePlugin, Request, Response>(
                action,
                request,
                BridgeCallOptions::default(),
            )
            .await
    }

    /// Registers a global shortcut. On API levels below 14, silently returns `Ok(())`.
    ///
    /// The `modifiers` slice uses the cross-platform modifier names:
    /// `"Control"`, `"Shift"`, `"Alt"`, `"Super"`.
    ///
    /// The operation is stamped from the facade's process-wide monotonic
    /// counter, so a register dispatched before a later unregister /
    /// unregister-all cannot be served afterwards and resurrect the hotkey
    /// (see the module docs: stale-registration race). Callers that maintain
    /// their own ordering use [`Self::register_with_generation`].
    pub async fn register(&self, id: u32, modifiers: &[String], key: &str) -> Result<()> {
        self.register_with_generation(id, modifiers, key, next_generation())
            .await
    }

    /// Registers a global shortcut with a caller-supplied operation generation.
    ///
    /// `generation` must be sampled under the same lock that mutates the
    /// caller's local shortcut store; the ArkTS side rejects it when a
    /// newer-generation unregister / unregister-all has already been served
    /// (see the module docs), which surfaces here as [`Error::from_reason`]
    /// just like any other rejection.
    pub async fn register_with_generation(
        &self,
        id: u32,
        modifiers: &[String],
        key: &str,
        generation: u32,
    ) -> Result<()> {
        if version::sdk_api_version() < MIN_HOTKEY_API_VERSION {
            return Ok(());
        }
        let deduped = validate_and_dedup_modifiers(modifiers)?;
        let response = self
            .call::<ShortcutRegisterRequest, ShortcutAcknowledgement>(
                "register",
                ShortcutRegisterRequest {
                    id,
                    modifiers: deduped,
                    key: key.to_owned(),
                    generation: Some(generation),
                },
            )
            .await?;
        response.ensure()
    }

    /// Unregisters a previously registered shortcut by ID. Idempotent — unregistering an
    /// unknown ID succeeds silently.
    ///
    /// Stamped from the facade's monotonic counter (see [`Self::register`]);
    /// use [`Self::unregister_with_generation`] to supply the generation from a
    /// caller-side store lock.
    pub async fn unregister(&self, id: u32) -> Result<()> {
        self.unregister_with_generation(id, next_generation()).await
    }

    /// Unregisters a shortcut with a caller-supplied generation, which raises
    /// the per-id watermark on the ArkTS side: an in-flight register for the
    /// same id dispatched before this call (smaller generation) is rejected
    /// when it arrives.
    pub async fn unregister_with_generation(&self, id: u32, generation: u32) -> Result<()> {
        if version::sdk_api_version() < MIN_HOTKEY_API_VERSION {
            return Ok(());
        }
        let response = self
            .call::<ShortcutUnregisterRequest, ShortcutAcknowledgement>(
                "unregister",
                ShortcutUnregisterRequest {
                    id,
                    generation: Some(generation),
                },
            )
            .await?;
        response.ensure()
    }

    /// Unregisters all previously registered shortcuts.
    ///
    /// Stamped from the facade's monotonic counter; use
    /// [`Self::unregister_all_with_generation`] to supply the generation from a
    /// caller-side store lock.
    pub async fn unregister_all(&self) -> Result<()> {
        self.unregister_all_with_generation(next_generation()).await
    }

    /// Unregisters all shortcuts with a caller-supplied sweep generation,
    /// which raises the ArkTS-side global generation floor: any in-flight
    /// register dispatched before this sweep (smaller generation) is rejected
    /// on arrival, so a late register cannot resurrect a hotkey the Rust side
    /// no longer tracks.
    pub async fn unregister_all_with_generation(&self, generation: u32) -> Result<()> {
        if version::sdk_api_version() < MIN_HOTKEY_API_VERSION {
            return Ok(());
        }
        let response = self
            .call::<ShortcutUnregisterAllRequest, ShortcutAcknowledgement>(
                "unregister-all",
                ShortcutUnregisterAllRequest {
                    generation: Some(generation),
                },
            )
            .await?;
        response.ensure()
    }

    /// Returns the crossbeam receiver for shortcut trigger events.
    ///
    /// Each triggered shortcut produces a `ShortcutTriggeredEvent` with `state: "Pressed"`
    /// followed by a synthesized `state: "Released"` event.
    pub fn event_receiver(&self) -> &'static Receiver<ShortcutTriggeredEvent> {
        &shortcut_event_channel().1
    }
}

pub trait GlobalShortcutExt {
    fn global_shortcut(&self) -> Result<GlobalShortcutClient>;
}

impl GlobalShortcutExt for OpenHarmonyApp {
    fn global_shortcut(&self) -> Result<GlobalShortcutClient> {
        GlobalShortcutClient::new(self)
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn global_shortcut_plugin_targets_ability_context() {
        assert_eq!(GlobalShortcutBridgePlugin::ID, "ohos.global-shortcut");
        assert_eq!(
            GlobalShortcutBridgePlugin::REQUIRED_CONTEXTS,
            &[BridgeContextRequirement::Ability]
        );
    }

    #[test]
    fn global_shortcut_types_have_stable_named_napi_contracts() {
        assert_eq!(
            <ShortcutRegisterRequest as BridgeNapiType>::TYPE_NAME,
            "ohos.global-shortcut.RegisterRequest"
        );
        assert_eq!(
            <ShortcutUnregisterRequest as BridgeNapiType>::TYPE_NAME,
            "ohos.global-shortcut.UnregisterRequest"
        );
        assert_eq!(
            <ShortcutUnregisterAllRequest as BridgeNapiType>::TYPE_NAME,
            "ohos.global-shortcut.UnregisterAllRequest"
        );
        assert_eq!(
            <ShortcutAcknowledgement as BridgeNapiType>::TYPE_NAME,
            "ohos.global-shortcut.Acknowledgement"
        );
        assert_eq!(
            <ShortcutTriggeredEvent as BridgeNapiType>::TYPE_NAME,
            "ohos.global-shortcut.TriggeredEvent"
        );
    }

    #[test]
    fn generations_are_strictly_increasing_and_never_zero() {
        let first = next_generation();
        let second = next_generation();
        assert!(first >= 1, "counter must reserve 0 for explicit callers");
        assert!(second > first, "counter must be strictly increasing");
    }

    #[test]
    fn generation_fields_are_optional_on_the_wire() {
        // Pre-generation callers and older ArkTS HARs omit the field; the
        // structs must still represent that state (`None`), and the
        // unregister-all `Default` must not stamp an operation.
        let register = ShortcutRegisterRequest {
            id: 1,
            modifiers: vec!["Control".to_owned()],
            key: "A".to_owned(),
            generation: None,
        };
        assert!(register.generation.is_none());
        assert!(ShortcutUnregisterRequest {
            id: 1,
            generation: None
        }
        .generation
        .is_none());
        assert!(ShortcutUnregisterAllRequest::default().generation.is_none());
    }

    #[test]
    fn modifier_validation_rejects_empty() {
        assert!(validate_and_dedup_modifiers(&[]).is_err());
    }

    #[test]
    fn modifier_validation_rejects_more_than_two() {
        let mods = vec!["Control".to_owned(), "Shift".to_owned(), "Alt".to_owned()];
        assert!(validate_and_dedup_modifiers(&mods).is_err());
    }

    #[test]
    fn modifier_validation_dedups_consecutive_duplicates() {
        let mods = vec!["Control".to_owned(), "Control".to_owned()];
        let result = validate_and_dedup_modifiers(&mods).unwrap();
        assert_eq!(result, vec!["Control".to_owned()]);
    }

    #[test]
    fn modifier_validation_accepts_two_distinct() {
        let mods = vec!["Control".to_owned(), "Shift".to_owned()];
        let result = validate_and_dedup_modifiers(&mods).unwrap();
        assert_eq!(result, vec!["Control".to_owned(), "Shift".to_owned()]);
    }

    #[test]
    fn modifier_validation_does_not_dedup_non_consecutive() {
        let mods = vec![
            "Control".to_owned(),
            "Shift".to_owned(),
            "Control".to_owned(),
        ];
        assert!(validate_and_dedup_modifiers(&mods).is_err());
    }
}
