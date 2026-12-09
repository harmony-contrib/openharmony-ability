//! Application-control plugin facade: main-thread synchronous actions plus a
//! worker-safe [`AppControlClient`] for `restart`.

use std::collections::HashMap;
use std::sync::{LazyLock, Mutex};

use napi_derive_ohos::napi;
use napi_ohos::bindgen_prelude::Unknown;
use napi_ohos::{Env, Error, Result};
use openharmony_ability::{
    impl_bridge_napi_type, version, BridgeContextRequirement, BridgeMainThreadEvent, BridgePlugin,
    BridgeRuntime,
    MainThreadSyncBridge, OpenHarmonyApp,
};

/// Minimum API level for `ApplicationContext.restartApp()`.
const MIN_RESTART_API_VERSION: i32 = 12;

pub struct AppControlBridgePlugin;

impl BridgePlugin for AppControlBridgePlugin {
    type Mode = MainThreadSyncBridge;

    const ID: &'static str = "ohos.app-control";
    const REQUIRED_CONTEXTS: &'static [BridgeContextRequirement] =
        &[BridgeContextRequirement::Ability];

    /// ArkTS → Rust reverse events for work that completes after the bridge
    /// response already returned (`startAbility`/`setColorMode` both run on a
    /// deferred tick — see AppControlPlugin.ets). ArkTS delivers them through
    /// the instance-scoped `BridgePluginContext.invokeNativeSync` captured in
    /// `onInstall`, so only this plugin's own registration receives them.
    fn on_main_thread_event<'env>(
        &self,
        event: BridgeMainThreadEvent<'env>,
    ) -> Result<Unknown<'env>> {
        match event.name() {
            "ui-ability-start-failed" => {
                let failed: UiAbilityStartFailedEvent = event.decode()?;
                // Restore a label the failed spawn had taken over before the
                // pending-registry rollback removes the failed id's entries.
                rollback_label(failed.window_id, failed.label.as_deref());
                ::openharmony_ability::notify_ui_ability_start_failed(failed.window_id);
                event.respond(true)
            }
            "set-color-mode-completed" => {
                let completed: SetColorModeCompletedEvent = event.decode()?;
                if completed.success {
                    ::openharmony_ability::notify_set_color_mode_succeeded();
                } else {
                    ::openharmony_ability::notify_set_color_mode_failed(
                        completed.code,
                        completed.message,
                    );
                }
                event.respond(true)
            }
            other => Err(Error::from_reason(format!(
                "Unsupported ohos.app-control main-thread event '{other}'"
            ))),
        }
    }
}

/// Label → displaced id binding a failed spawn must undo (the pre-existing
/// binding, if any; `None` for a fresh label). Keyed by the spawned window id;
/// removed on rollback, superseded by a later spawn of the same id, or pruned
/// once the spawn's D7 handshake marks the id ready.
///
/// Background: `register_window_label` is a one-entry-per-label map. Spawning a
/// window with an existing label overwrites the live window's binding, so a
/// failure rollback that only removed the failed id would silently lose the
/// still-alive window's label. The snapshot lets both the synchronous failure
/// legs and the deferred ArkTS failure event restore it. A fresh label records
/// `None` so rollback also removes the dead binding instead of leaking it.
static PENDING_LABEL_ROLLBACK: LazyLock<Mutex<PendingLabelRollbackMap>> =
    LazyLock::new(|| Mutex::new(HashMap::new()));

/// Snapshots of the label binding a spawn displaced, keyed by spawned window id.
type PendingLabelRollbackMap = HashMap<i64, (String, Option<i64>)>;

fn pending_label_rollback() -> std::sync::MutexGuard<'static, PendingLabelRollbackMap> {
    PENDING_LABEL_ROLLBACK
        .lock()
        .unwrap_or_else(|poisoned| poisoned.into_inner())
}

/// Restores the binding a failed spawn displaced (or removes a fresh label's
/// dead binding), then forgets the snapshot. `label` comes from the deferred
/// event (the ArkTS side still has it); the snapshot is authoritative when
/// present because it also records the id of the still-alive window.
///
/// `WINDOW_ID_BY_LABEL` is last-writer-wins per label while the snapshots are
/// keyed per spawned id, so two in-flight spawns of the same label can fail out
/// of order. A stale rollback must not overwrite the newer spawn's binding, and
/// a newer spawn whose predecessor failed must restore the predecessor's
/// predecessor — snapshots chaining through the failed id are rewritten
/// accordingly. The app-side rollback compares and writes under its own lock;
/// this mutex stays held across it (lock order: plugin → app, the same order
/// the spawn path takes) so no concurrent spawn/rollback can interleave its
/// chain rewrite with this label write.
fn rollback_label(window_id: i64, _event_label: Option<&str>) {
    let mut pending = pending_label_rollback();
    let Some((label, previous_id)) = pending.remove(&window_id) else {
        return;
    };
    for (_, previous) in pending.values_mut() {
        if *previous == Some(window_id) {
            *previous = previous_id;
        }
    }
    // A newer spawn of the same label is the current owner: the app-side CAS
    // leaves its binding (and the snapshots already rewritten above) untouched.
    ::openharmony_ability::rollback_window_label(&label, window_id, previous_id);
    drop(pending);
}

/// ArkTS → Rust event: `startAbility` was rejected after the bridge response
/// already returned accepted=true.
#[napi(object)]
#[derive(Clone, Debug)]
pub struct UiAbilityStartFailedEvent {
    /// Pre-allocated window id whose spawn failed.
    pub window_id: i64,
    /// Window label carried by the request; `None` from an older ArkTS HAR.
    pub label: Option<String>,
}

impl_bridge_napi_type!(
    UiAbilityStartFailedEvent,
    "ohos.app_control.UiAbilityStartFailedEvent"
);

/// ArkTS → Rust event: the deferred `setColorMode` tick finished.
#[napi(object)]
#[derive(Clone, Debug)]
pub struct SetColorModeCompletedEvent {
    /// `true` when `setColorMode` executed without throwing.
    pub success: bool,
    /// Error code when `success == false` (0 otherwise).
    pub code: i32,
    /// Error message when `success == false` (empty otherwise).
    pub message: String,
}

impl_bridge_napi_type!(
    SetColorModeCompletedEvent,
    "ohos.app_control.SetColorModeCompletedEvent"
);

#[napi(object)]
#[derive(Clone, Debug)]
pub struct TerminateRequest {
    pub code: i32,
}

impl_bridge_napi_type!(TerminateRequest, "ohos.app_control.TerminateRequest");

#[napi(object)]
#[derive(Clone, Debug)]
pub struct TerminateResponse {
    pub accepted: bool,
}

impl_bridge_napi_type!(TerminateResponse, "ohos.app_control.TerminateResponse");

/// Restart the application into the calling Ability after application cleanup.
#[napi(object)]
#[derive(Clone, Debug, Default)]
pub struct RestartRequest {}

impl_bridge_napi_type!(RestartRequest, "ohos.app_control.RestartRequest");

#[napi(object)]
#[derive(Clone, Debug)]
pub struct RestartResponse {
    pub accepted: bool,
}

impl_bridge_napi_type!(RestartResponse, "ohos.app_control.RestartResponse");

// ── hide-ability ────────────────────────────────────────────────────────────────

/// Request to hide the application's UIAbility (fire-and-forget).
#[napi(object)]
#[derive(Clone, Debug, Default)]
pub struct HideAbilityRequest {}

impl_bridge_napi_type!(HideAbilityRequest, "ohos.app_control.HideAbilityRequest");

#[napi(object)]
#[derive(Clone, Debug)]
pub struct HideAbilityResponse {
    pub accepted: bool,
}

impl_bridge_napi_type!(HideAbilityResponse, "ohos.app_control.HideAbilityResponse");

// ── show-ability ─────────────────────────────────────────────────────────────────

/// Request to restore a hidden UIAbility to the foreground (fire-and-forget).
#[napi(object)]
#[derive(Clone, Debug, Default)]
pub struct ShowAbilityRequest {}

impl_bridge_napi_type!(ShowAbilityRequest, "ohos.app_control.ShowAbilityRequest");

#[napi(object)]
#[derive(Clone, Debug)]
pub struct ShowAbilityResponse {
    pub accepted: bool,
}

impl_bridge_napi_type!(ShowAbilityResponse, "ohos.app_control.ShowAbilityResponse");

#[napi(object)]
#[derive(Clone, Debug)]
pub struct SetColorModeRequest {
    /// 0 = Dark, 1 = Light, 2 = NoSet (follow system).
    pub color_mode: i32,
}

impl_bridge_napi_type!(SetColorModeRequest, "ohos.app_control.SetColorModeRequest");

#[napi(object)]
#[derive(Clone, Debug)]
pub struct SetColorModeResponse {
    pub accepted: bool,
}

impl_bridge_napi_type!(
    SetColorModeResponse,
    "ohos.app_control.SetColorModeResponse"
);

/// Worker-safe handle for application control, obtained with
/// [`AppControlExt::app_control`].
///
/// The synchronous methods on [`AppControlExt`] need the N-API main thread and
/// an [`Env`]; this handle can be created once and held across `.await` points
/// on a Rust worker. It provides the worker-callable `restart` entry point that
/// the removed `ohos.process` facade used to offer.
#[derive(Clone)]
pub struct AppControlClient {
    bridge: BridgeRuntime,
}

impl AppControlClient {
    /// Binds to the bridge session active at construction. Re-obtain the
    /// client after the session closes.
    pub fn new(app: &OpenHarmonyApp) -> Result<Self> {
        Ok(Self {
            bridge: app.bridge()?,
        })
    }

    /// Restarts the application into the calling Ability.
    ///
    /// Callable from a Rust worker thread; the ArkTS handler still runs
    /// synchronously on the N-API main thread through
    /// [`BridgeRuntime::call_sync_from_worker`], which rejects a call made on
    /// the main thread itself (it would deadlock on its own queue). Use
    /// [`AppControlExt::restart_application`] from the main thread.
    ///
    /// `Ok(())` means the restart request was accepted. The ArkTS handler calls
    /// `ApplicationContext.restartApp` synchronously, so failures the platform
    /// reports there — for example 16000053 when the Ability is not on top of
    /// the UI, or 16000064 when restarting within 3 seconds of the previous
    /// restart — surface as `Err`. Once accepted the system restarts and
    /// reclaims the process, so callers should stop doing work and must not
    /// expect a second callback; if the process exits before the worker's
    /// response arrives, the awaiting future simply never resumes.
    pub async fn restart(&self) -> Result<()> {
        let response = self
            .bridge
            .call_sync_from_worker::<AppControlBridgePlugin, RestartRequest, RestartResponse>(
                "restart",
                RestartRequest {},
            )
            .await?;
        if !response.accepted {
            return Err(Error::from_reason("App-control plugin rejected restart"));
        }
        Ok(())
    }
}

// ── start-ui-ability ────────────────────────────────────────────────────────────

/// Request to spawn a new UIAbility instance carrying a pre-allocated window id
/// (multi-UIAbility windows, openspec multi-uiability-windows D1).
#[napi(object)]
#[derive(Clone, Debug)]
pub struct StartUiAbilityRequest {
    /// Pre-allocated window id (`next_window_id()` on the tao side). Travelled
    /// to the new instance via the `openharmony.ability.windowId` want parameter.
    pub window_id: i64,
    /// Window label (tauri window registry key).
    pub label: String,
    /// Initial webview URL; empty string leaves the instance on its default
    /// page (OQ5 — delivered separately by wry's WebviewCreateRequest).
    pub url: String,
    /// Window transparency flag (mirrors `WebviewWindowBuilder` semantics).
    pub transparent: bool,
    /// Optional creation-time window width, physical px (tao#26 review
    /// follow-up F5): applied via `StartOptions.windowWidth` on
    /// `startAbility` (API 11+). `None` keeps the OS default. StartOptions
    /// sizes the window rectangle (frame included) — same contract as the
    /// sub-window path's `WindowCreateParams`.
    pub width: Option<i32>,
    /// Optional creation-time window height, physical px — see `width`.
    pub height: Option<i32>,
    /// Optional creation-time window left, physical px — applied via
    /// `StartOptions.windowLeft`. `None` keeps the OS default placement.
    pub left: Option<i32>,
    /// Optional creation-time window top, physical px — see `left`.
    pub top: Option<i32>,
}

impl_bridge_napi_type!(
    StartUiAbilityRequest,
    "ohos.app_control.StartUiAbilityRequest"
);

/// Acknowledgement for `start-ui-ability`.
#[napi(object)]
#[derive(Clone, Debug)]
pub struct StartUiAbilityResponse {
    /// `true` when the ArkTS handler validated the payload and queued
    /// `startAbility` (the spawn result itself is only observable through
    /// the D7 handshake registry).
    pub accepted: bool,
}

impl_bridge_napi_type!(
    StartUiAbilityResponse,
    "ohos.app_control.StartUiAbilityResponse"
);

/// Dispatches `startAbility` for a new UIAbility instance (fire-and-forget).
///
/// Worker-thread facade for tao's `Window::new` (multi-UIAbility path, design
/// D1): the window id is allocated synchronously by the caller and registered
/// in the pending-ability registry *before* this call, so the handshake stays
/// event-driven (D7) — no blocking wait for the new instance's
/// `register_ui_ability_stage` (HC-5).
///
/// `accepted` only means the ArkTS handler validated the payload and queued
/// `context.startAbility` via `setTimeout(…, 0)`; the actual spawn result is
/// observable only through the D7 registry (`register_ui_ability_stage` /
/// hilog), not through this response.
///
/// `inner_size` / `position` (physical px tuples) carry the builder's
/// creation-time geometry through to the `startAbility` StartOptions
/// (tao#26 review follow-up F5); `None` leaves the OS default for that
/// axis pair.
///
/// Must be awaited off the N-API main thread (e.g. from tao's
/// `BridgeExecutor` worker) — `call_sync_from_worker` rejects main-thread
/// callers outright to avoid the self-deadlock.
pub async fn start_ui_ability(
    app: &OpenHarmonyApp,
    window_id: i64,
    label: String,
    url: String,
    transparent: bool,
    inner_size: Option<(i32, i32)>,
    position: Option<(i32, i32)>,
) -> Result<()> {
    // Rust-side validation (defense in depth — ArkTS validates the same
    // payload, but a non-ArkTS/replacement host must not be able to register a
    // nonsensical binding or spawn a garbage window id).
    if window_id <= 0 {
        return Err(Error::from_reason(
            "start_ui_ability: window_id must be a positive integer",
        ));
    }
    if label.trim().is_empty() {
        return Err(Error::from_reason(
            "start_ui_ability: label must be a non-empty string",
        ));
    }
    if let Some((width, height)) = inner_size {
        if width <= 0 || height <= 0 {
            return Err(Error::from_reason(
                "start_ui_ability: inner_size must be positive",
            ));
        }
    }
    // Record the label→id pairing so deep-link's per-window resolution can map a
    // calling Window's label back to its instance's want-URI storage (design D9).
    // The previous binding (if the label is already live) is snapshotted so a
    // failure restores it instead of orphaning the still-alive window; a fresh
    // label snapshots `None` so a failure removes the dead binding.
    let previous_label_id = ::openharmony_ability::register_window_label(&label, window_id);
    let previous_label_id = previous_label_id.filter(|previous| *previous != window_id);
    {
        let mut pending = pending_label_rollback();
        // Drop snapshots of spawns that have since completed: once the D7
        // handshake marks the id ready, no deferred failure event can arrive
        // for it (a rejected spawn never registers its stage), so the entry
        // would otherwise linger until the process exits. This bounds the map
        // to in-flight spawns without needing a success notification.
        pending.retain(|id, _| !::openharmony_ability::is_ui_ability_stage_ready(*id));
        pending.insert(window_id, (label.clone(), previous_label_id));
    }
    let (width, height) = match inner_size {
        Some((w, h)) => (Some(w), Some(h)),
        None => (None, None),
    };
    let (left, top) = match position {
        Some((x, y)) => (Some(x), Some(y)),
        None => (None, None),
    };
    let result = match app.bridge() {
        Ok(bridge) => {
            bridge
                .call_sync_from_worker::<AppControlBridgePlugin, StartUiAbilityRequest, StartUiAbilityResponse>(
                    "start-ui-ability",
                    StartUiAbilityRequest {
                        window_id,
                        label: label.clone(),
                        url,
                        transparent,
                        width,
                        height,
                        left,
                        top,
                    },
                )
                .await
        }
        Err(e) => Err(e),
    };
    // Roll the pairing back on every failure path (G15): a label whose start
    // never completed must not keep resolving to a dead id — deep-link's
    // "never spawned → primary (id 0)" contract (D9) would silently break.
    match result {
        Ok(response) if response.accepted => {
            // accepted means "queued", not "created": the ArkTS side runs
            // `ctx.startAbility` on a deferred tick and reports an AMS
            // rejection through the "ui-ability-start-failed" main-thread
            // event. The snapshot must survive until that event (or until a
            // later spawn supersedes it) — removing it here made
            // rollback_label unable to restore a displaced same-label
            // binding. The entry is still cleared on every synchronous
            // failure leg below, and the insert path prunes completed ids.
            Ok(())
        }
        Ok(_) => {
            rollback_label(window_id, None);
            Err(Error::from_reason(
                "App-control plugin rejected start-ui-ability",
            ))
        }
        Err(e) => {
            rollback_label(window_id, None);
            Err(e)
        }
    }
}

/// A synchronous capability must be invoked in an exported N-API callback that owns `Env`.
pub trait AppControlExt {
    /// Requests graceful termination of the calling Ability.
    ///
    /// Returns once the ArkTS side has acknowledged the request; termination
    /// is then performed on the next event-loop tick. This is best-effort:
    /// other UIAbility instances can keep the process alive, and `code` is
    /// advisory (logged only) because OHOS ability termination has no process
    /// exit-code channel.
    fn terminate(&self, env: &Env, code: i32) -> Result<()>;
    fn restart_application(&self, env: &Env) -> Result<()>;
    fn hide_ability(&self, env: &Env) -> Result<()>;
    fn show_ability(&self, env: &Env) -> Result<()>;
    /// Worker-safe handle for application control (currently `restart`).
    ///
    /// Unlike the methods above it needs no [`Env`] and can be used from a
    /// Rust worker thread — this is the replacement for the removed
    /// `ohos.process` async facade.
    fn app_control(&self) -> Result<AppControlClient>;
}

impl AppControlExt for OpenHarmonyApp {
    fn app_control(&self) -> Result<AppControlClient> {
        AppControlClient::new(self)
    }

    fn restart_application(&self, env: &Env) -> Result<()> {
        if version::sdk_api_version() < MIN_RESTART_API_VERSION {
            return Err(Error::from_reason(format!(
                "restart requires API level {MIN_RESTART_API_VERSION}+ on OpenHarmony (current: {})",
                version::sdk_api_version()
            )));
        }
        self.with_main_thread_bridge(env, |bridge| {
            let response = bridge
                .call_sync::<AppControlBridgePlugin, RestartRequest, RestartResponse>(
                    "restart",
                    RestartRequest {},
                )?;
            if !response.accepted {
                return Err(Error::from_reason("App-control plugin rejected restart"));
            }
            Ok(())
        })
    }

    fn terminate(&self, env: &Env, code: i32) -> Result<()> {
        self.with_main_thread_bridge(env, |bridge| {
            let response = bridge
                .call_sync::<AppControlBridgePlugin, TerminateRequest, TerminateResponse>(
                    "terminate",
                    TerminateRequest { code },
                )?;
            if !response.accepted {
                return Err(Error::from_reason(
                    "App-control plugin rejected termination",
                ));
            }
            Ok(())
        })
    }

    fn hide_ability(&self, env: &Env) -> Result<()> {
        self.with_main_thread_bridge(env, |bridge| {
            let response = bridge
                .call_sync::<AppControlBridgePlugin, HideAbilityRequest, HideAbilityResponse>(
                    "hide-ability",
                    HideAbilityRequest {},
                )?;
            if !response.accepted {
                return Err(Error::from_reason(
                    "App-control plugin rejected hide-ability",
                ));
            }
            Ok(())
        })
    }

    fn show_ability(&self, env: &Env) -> Result<()> {
        self.with_main_thread_bridge(env, |bridge| {
            let response = bridge
                .call_sync::<AppControlBridgePlugin, ShowAbilityRequest, ShowAbilityResponse>(
                    "show-ability",
                    ShowAbilityRequest {},
                )?;
            if !response.accepted {
                return Err(Error::from_reason(
                    "App-control plugin rejected show-ability",
                ));
            }
            Ok(())
        })
    }
}

/// Synchronous color-mode control scoped to the active N-API `Env`.
///
/// The `color_mode` integer uses the bridge contract: `0 = Dark`, `1 = Light`,
/// `2 = NoSet` (follow system). The ArkTS side maps this to
/// `ConfigurationConstant.ColorMode` via a switch/default and defers the actual
/// `setColorMode` call with `setTimeout(…, 0)` to avoid re-entrant
/// `onConfigurationUpdate` deadlocks (see ohos-constraints 4.3).
pub trait ColorModeExt {
    fn set_color_mode(&self, env: &Env, color_mode: i32) -> Result<()>;
}

impl ColorModeExt for OpenHarmonyApp {
    fn set_color_mode(&self, env: &Env, color_mode: i32) -> Result<()> {
        self.with_main_thread_bridge(env, |bridge| {
            let response = bridge
                .call_sync::<AppControlBridgePlugin, SetColorModeRequest, SetColorModeResponse>(
                    "set-color-mode",
                    SetColorModeRequest { color_mode },
                )?;
            if !response.accepted {
                return Err(Error::from_reason(
                    "App-control plugin rejected color mode change",
                ));
            }
            Ok(())
        })
    }
}

#[cfg(test)]
mod tests {
    use super::{
        AppControlClient, HideAbilityRequest, HideAbilityResponse, RestartRequest, RestartResponse,
        SetColorModeRequest, SetColorModeResponse, ShowAbilityRequest, ShowAbilityResponse,
        StartUiAbilityRequest, StartUiAbilityResponse, TerminateRequest, TerminateResponse,
    };
    use openharmony_ability::BridgeNapiType;

    #[test]
    fn app_control_client_is_send_for_worker_use() {
        fn assert_send<T: Send>() {}
        fn assert_sync<T: Sync>() {}
        assert_send::<AppControlClient>();
        // `async fn restart(&self)` moves `&AppControlClient` into the future;
        // pinning Sync/Send<&T> here keeps that future Send by construction.
        assert_sync::<AppControlClient>();
        assert_send::<&AppControlClient>();
    }

    #[test]
    fn restart_uses_a_stable_named_napi_contract() {
        assert_eq!(
            <RestartRequest as BridgeNapiType>::TYPE_NAME,
            "ohos.app_control.RestartRequest"
        );
        assert_eq!(
            <RestartResponse as BridgeNapiType>::TYPE_NAME,
            "ohos.app_control.RestartResponse"
        );
        assert!(RestartResponse { accepted: true }.accepted);
    }

    #[test]
    fn terminate_uses_a_stable_named_napi_contract() {
        assert_eq!(
            <TerminateRequest as BridgeNapiType>::TYPE_NAME,
            "ohos.app_control.TerminateRequest"
        );
        assert_eq!(
            <TerminateResponse as BridgeNapiType>::TYPE_NAME,
            "ohos.app_control.TerminateResponse"
        );
        assert_eq!(TerminateRequest { code: -1 }.code, -1);
        assert!(TerminateResponse { accepted: true }.accepted);
    }

    #[test]
    fn set_color_mode_uses_a_stable_named_napi_contract() {
        assert_eq!(
            <SetColorModeRequest as BridgeNapiType>::TYPE_NAME,
            "ohos.app_control.SetColorModeRequest"
        );
        assert_eq!(
            <SetColorModeResponse as BridgeNapiType>::TYPE_NAME,
            "ohos.app_control.SetColorModeResponse"
        );
        assert_eq!(SetColorModeRequest { color_mode: 0 }.color_mode, 0);
        assert!(SetColorModeResponse { accepted: true }.accepted);
    }

    #[test]
    fn hide_ability_uses_a_stable_named_napi_contract() {
        assert_eq!(
            <HideAbilityRequest as BridgeNapiType>::TYPE_NAME,
            "ohos.app_control.HideAbilityRequest"
        );
        assert_eq!(
            <HideAbilityResponse as BridgeNapiType>::TYPE_NAME,
            "ohos.app_control.HideAbilityResponse"
        );
        assert!(HideAbilityResponse { accepted: true }.accepted);
    }

    #[test]
    fn show_ability_uses_a_stable_named_napi_contract() {
        assert_eq!(
            <ShowAbilityRequest as BridgeNapiType>::TYPE_NAME,
            "ohos.app_control.ShowAbilityRequest"
        );
        assert_eq!(
            <ShowAbilityResponse as BridgeNapiType>::TYPE_NAME,
            "ohos.app_control.ShowAbilityResponse"
        );
        assert!(ShowAbilityResponse { accepted: true }.accepted);
    }

    #[test]
    fn start_ui_ability_uses_a_stable_named_napi_contract() {
        assert_eq!(
            <StartUiAbilityRequest as BridgeNapiType>::TYPE_NAME,
            "ohos.app_control.StartUiAbilityRequest"
        );
        assert_eq!(
            <StartUiAbilityResponse as BridgeNapiType>::TYPE_NAME,
            "ohos.app_control.StartUiAbilityResponse"
        );
        // NAPI wire names are camelCase (window_id → windowId); the Rust-side
        // field stays snake_case. Round-trip the payload shape the ArkTS
        // parser expects (integer id, string label/url, boolean transparent,
        // optional physical-px geometry — absent reads as undefined).
        let request = StartUiAbilityRequest {
            window_id: 1,
            label: "uiability-1".into(),
            url: String::new(),
            transparent: false,
            width: Some(700_i32),
            height: Some(500_i32),
            left: Some(90_i32),
            top: Some(70_i32),
        };
        assert_eq!(request.window_id, 1);
        assert_eq!(request.label, "uiability-1");
        assert!(request.url.is_empty());
        assert!(!request.transparent);
        assert_eq!(request.width, Some(700_i32));
        assert_eq!(request.height, Some(500_i32));
        assert_eq!(request.left, Some(90_i32));
        assert_eq!(request.top, Some(70_i32));
        let unset = StartUiAbilityRequest {
            window_id: 2,
            label: "uiability-2".into(),
            url: String::new(),
            transparent: true,
            width: None,
            height: None,
            left: None,
            top: None,
        };
        assert!(unset.width.is_none() && unset.height.is_none());
        assert!(unset.left.is_none() && unset.top.is_none());
        assert!(StartUiAbilityResponse { accepted: true }.accepted);
    }

    #[test]
    fn rollback_label_keeps_the_newest_same_label_binding() {
        use super::{pending_label_rollback, rollback_label};
        use openharmony_ability::{register_window_label, window_id_for_label};

        const LABEL: &str = "rollback-chain-label";
        // Label live on id 1; spawns 905 and 906 are both in flight for the
        // same label, so the per-id snapshots and the last-writer-wins label
        // map diverge.
        assert_eq!(register_window_label(LABEL, 1), None);
        register_window_label(LABEL, 905);
        pending_label_rollback().insert(905, (LABEL.to_string(), Some(1)));
        register_window_label(LABEL, 906);
        pending_label_rollback().insert(906, (LABEL.to_string(), Some(905)));

        // The older spawn fails first: the newer spawn still owns the label,
        // so its binding must survive the stale rollback.
        rollback_label(905, None);
        assert_eq!(window_id_for_label(LABEL), 906);

        // The newer spawn fails later: the snapshot chain was rewritten to the
        // surviving predecessor, not the dead intermediate id.
        rollback_label(906, None);
        assert_eq!(window_id_for_label(LABEL), 1);

        ::openharmony_ability::unregister_window_label(1);
        assert_eq!(window_id_for_label(LABEL), 0);
    }

    #[test]
    fn rollback_label_removes_a_fresh_labels_dead_binding() {
        use super::{pending_label_rollback, rollback_label};
        use openharmony_ability::{register_window_label, window_id_for_label};

        const LABEL: &str = "rollback-fresh-label";
        // The label had no predecessor; the snapshot still records the spawn so
        // the failure leg removes the dead binding instead of leaking it.
        assert_eq!(register_window_label(LABEL, 907), None);
        pending_label_rollback().insert(907, (LABEL.to_string(), None));

        rollback_label(907, None);
        assert_eq!(window_id_for_label(LABEL), 0);
        assert!(pending_label_rollback().get(&907).is_none());
    }
}
