//! System thermal and screen sleep state for OpenHarmony consumers.

use std::fmt;
use std::sync::atomic::{AtomicBool, AtomicU64, Ordering};
use std::sync::{Arc, RwLock};

use crossbeam_channel::{unbounded, Receiver, Sender, TrySendError};
use napi_derive_ohos::napi;
use napi_ohos::bindgen_prelude::{Uint8Array, Unknown};
use napi_ohos::{Error, Result};
use openharmony_ability::{
    impl_bridge_napi_type, AsyncBridge, BridgeCallOptions, BridgeContextRequirement,
    BridgeMainThreadEvent, BridgePlugin, BridgeRuntime, OpenHarmonyApp, PluginLifecycleEvent,
};

#[derive(Default)]
struct SystemStateSessionState {
    retired: AtomicBool,
    session_generation: AtomicU64,
    state_event_sender: RwLock<Option<Sender<SystemStateChangedEvent>>>,
    media_command_sender: RwLock<Option<Sender<MediaCommandEvent>>>,
}

impl SystemStateSessionState {
    fn is_retired(&self) -> bool {
        self.retired.load(Ordering::Acquire)
    }

    fn mark_retired(&self) {
        self.retired.store(true, Ordering::Release);
    }

    fn ensure_active(&self) -> Result<()> {
        if self.is_retired() {
            return Err(Error::from_reason("SystemState session has been destroyed"));
        }
        Ok(())
    }

    fn bind_generation(&self, generation: u64) -> Result<()> {
        if generation == 0 {
            return Err(Error::from_reason(
                "SystemState bridge session generation is invalid",
            ));
        }
        self.ensure_active()?;
        match self.session_generation.compare_exchange(
            0,
            generation,
            Ordering::AcqRel,
            Ordering::Acquire,
        ) {
            Ok(_) => self.ensure_active(),
            Err(existing) if existing == generation => self.ensure_active(),
            Err(_) => Err(Error::from_reason(
                "SystemState bridge runtime and plugin state belong to different Ability sessions",
            )),
        }
    }

    fn bind_runtime(&self, bridge: &BridgeRuntime) -> Result<()> {
        if bridge.is_closed() {
            return Err(Error::from_reason(
                "SystemState bridge session has been closed",
            ));
        }
        self.bind_generation(bridge.session_generation())?;
        if bridge.is_closed() {
            return Err(Error::from_reason(
                "SystemState bridge session has been closed",
            ));
        }
        Ok(())
    }

    fn set_state_event_sender(
        &self,
        sender: Option<Sender<SystemStateChangedEvent>>,
    ) -> Result<()> {
        let mut slot = self
            .state_event_sender
            .write()
            .map_err(|_| Error::from_reason("System state event sender lock poisoned"))?;
        self.ensure_active()?;
        *slot = sender;
        Ok(())
    }

    fn set_media_command_sender(&self, sender: Option<Sender<MediaCommandEvent>>) -> Result<()> {
        let mut slot = self
            .media_command_sender
            .write()
            .map_err(|_| Error::from_reason("Media command event sender lock poisoned"))?;
        self.ensure_active()?;
        *slot = sender;
        Ok(())
    }

    fn emit_state_event(&self, event: SystemStateChangedEvent) {
        let sender = self
            .state_event_sender
            .read()
            .ok()
            .and_then(|guard| guard.as_ref().cloned());
        if let Some(sender) = sender {
            if let Err(TrySendError::Full(_)) = sender.try_send(event) {
                openharmony_ability::warn!(
                    "[ohos.system-state] dropping state-changed event: channel full"
                );
            }
        }
    }

    fn emit_media_command(&self, event: MediaCommandEvent) {
        let sender = self
            .media_command_sender
            .read()
            .ok()
            .and_then(|guard| guard.as_ref().cloned());
        if let Some(sender) = sender {
            if let Err(TrySendError::Full(_)) = sender.try_send(event) {
                openharmony_ability::warn!(
                    "[ohos.system-state] dropping media-command event: channel full"
                );
            }
        }
    }

    fn clear(&self) {
        if let Ok(mut slot) = self.state_event_sender.write() {
            *slot = None;
        }
        if let Ok(mut slot) = self.media_command_sender.write() {
            *slot = None;
        }
    }
}

pub struct SystemStateBridgePlugin {
    state: RwLock<Arc<SystemStateSessionState>>,
}

impl Default for SystemStateBridgePlugin {
    fn default() -> Self {
        Self {
            state: RwLock::new(Arc::new(SystemStateSessionState::default())),
        }
    }
}

impl SystemStateBridgePlugin {
    pub fn new() -> Self {
        Self::default()
    }

    fn current_state(&self) -> Arc<SystemStateSessionState> {
        self.state
            .read()
            .unwrap_or_else(|poisoned| poisoned.into_inner())
            .clone()
    }

    /// Replaces the session-scoped system-state event sender (pass `None` to clear).
    pub fn set_state_event_sender(
        &self,
        sender: impl Into<Option<Sender<SystemStateChangedEvent>>>,
    ) -> Result<()> {
        self.current_state().set_state_event_sender(sender.into())
    }

    /// Replaces the session-scoped media-command event sender (pass `None` to clear).
    pub fn set_media_command_sender(
        &self,
        sender: impl Into<Option<Sender<MediaCommandEvent>>>,
    ) -> Result<()> {
        self.current_state().set_media_command_sender(sender.into())
    }

    /// Installs a fresh session-scoped channel for system-state events and returns its receiver.
    pub fn subscribe_state_events(&self) -> Result<Receiver<SystemStateChangedEvent>> {
        let (tx, rx) = unbounded();
        self.set_state_event_sender(Some(tx))?;
        Ok(rx)
    }

    /// Installs a fresh session-scoped channel for media-command events and returns its receiver.
    pub fn subscribe_media_commands(&self) -> Result<Receiver<MediaCommandEvent>> {
        let (tx, rx) = unbounded();
        self.set_media_command_sender(Some(tx))?;
        Ok(rx)
    }
}
#[napi(object)]
#[derive(Clone, Debug, Default)]
pub struct PreferredLanguagesRequest {}
impl_bridge_napi_type!(
    PreferredLanguagesRequest,
    "ohos.system-state.PreferredLanguagesRequest"
);
#[napi(object)]
#[derive(Clone, Debug)]
pub struct PreferredLanguagesResponse {
    pub languages: Vec<String>,
}
impl_bridge_napi_type!(
    PreferredLanguagesResponse,
    "ohos.system-state.PreferredLanguagesResponse"
);

/// Resolves the system-configured PAC policy. Empty/missing policies are errors.
#[napi(object)]
#[derive(Clone, Debug)]
pub struct ResolveProxyRequest {
    pub url: String,
}
impl_bridge_napi_type!(ResolveProxyRequest, "ohos.system-state.ResolveProxyRequest");
#[napi(object)]
#[derive(Clone, Debug)]
pub struct ResolveProxyResponse {
    pub directives: String,
}
impl_bridge_napi_type!(
    ResolveProxyResponse,
    "ohos.system-state.ResolveProxyResponse"
);

/// Hold an idle-system sleep inhibitor without keeping the display on (API 23+).
#[napi(object)]
#[derive(Clone, Debug)]
pub struct PreventSleepRequest {
    pub reason: String,
}
impl_bridge_napi_type!(PreventSleepRequest, "ohos.system-state.PreventSleepRequest");
#[napi(object)]
#[derive(Clone, Debug)]
pub struct PreventSleepResponse {
    pub id: String,
}
impl_bridge_napi_type!(
    PreventSleepResponse,
    "ohos.system-state.PreventSleepResponse"
);
#[napi(object)]
#[derive(Clone, Debug)]
pub struct ReleaseSleepRequest {
    pub id: String,
}
impl_bridge_napi_type!(ReleaseSleepRequest, "ohos.system-state.ReleaseSleepRequest");
#[napi(object)]
#[derive(Clone, Debug)]
pub struct ReleaseSleepResponse {
    pub accepted: bool,
}
impl_bridge_napi_type!(
    ReleaseSleepResponse,
    "ohos.system-state.ReleaseSleepResponse"
);

/// Request a short-term background suspend delay (transient task).
#[napi(object)]
#[derive(Clone, Debug)]
pub struct SuspendDelayRequest {
    pub reason: String,
}
impl_bridge_napi_type!(SuspendDelayRequest, "ohos.system-state.SuspendDelayRequest");

#[napi(object)]
#[derive(Clone, Debug)]
pub struct SuspendDelayResponse {
    pub id: String,
}
impl_bridge_napi_type!(
    SuspendDelayResponse,
    "ohos.system-state.SuspendDelayResponse"
);

#[napi(object)]
#[derive(Clone, Debug)]
pub struct CancelSuspendDelayRequest {
    pub id: String,
}
impl_bridge_napi_type!(
    CancelSuspendDelayRequest,
    "ohos.system-state.CancelSuspendDelayRequest"
);

#[napi(object)]
#[derive(Clone, Debug)]
pub struct CancelSuspendDelayResponse {
    pub accepted: bool,
}
impl_bridge_napi_type!(
    CancelSuspendDelayResponse,
    "ohos.system-state.CancelSuspendDelayResponse"
);

impl BridgePlugin for SystemStateBridgePlugin {
    type Mode = AsyncBridge;

    const ID: &'static str = "ohos.system-state";
    const REQUIRED_CONTEXTS: &'static [BridgeContextRequirement] =
        &[BridgeContextRequirement::Ability];

    fn on_main_thread_event<'env>(
        &self,
        event: BridgeMainThreadEvent<'env>,
    ) -> Result<Unknown<'env>> {
        let state = self.current_state();
        match event.name() {
            "state-changed" => {
                let change: SystemStateChangedEvent = event.decode()?;
                state.emit_state_event(change);
                event.respond(true)
            }
            "media-command" => {
                let cmd: MediaCommandEvent = event.decode()?;
                state.emit_media_command(cmd);
                event.respond(true)
            }
            other => Err(Error::from_reason(format!(
                "Unsupported ohos.system-state event '{other}'"
            ))),
        }
    }

    fn on_lifecycle(&self, event: &PluginLifecycleEvent) -> Result<()> {
        if matches!(event, PluginLifecycleEvent::AbilityDestroyed) {
            let previous = {
                let mut guard = self
                    .state
                    .write()
                    .unwrap_or_else(|poisoned| poisoned.into_inner());
                guard.mark_retired();
                std::mem::replace(&mut *guard, Arc::new(SystemStateSessionState::default()))
            };
            previous.clear();
        }
        Ok(())
    }
}

/// 0..7 correspond to `thermal.ThermalLevel`. `kind` is one of:
/// `thermal`, `sleep`, `wake`, `lock-screen`, `unlock-screen`, `locale`,
/// `power-source`, `network`, `available-area`, `displays`, or
/// `suspend-delay-expired`.
#[napi(object)]
#[derive(Clone, Debug)]
pub struct SystemStateChangedEvent {
    pub kind: String,
    pub thermal_level: Option<i32>,
    pub available_area: Option<AvailableArea>,
    pub displays: Option<Vec<DisplaySnapshot>>,
}

impl_bridge_napi_type!(SystemStateChangedEvent, "ohos.system-state.ChangedEvent");

#[napi(object)]
#[derive(Clone, Debug)]
pub struct AvailableArea {
    pub left: i32,
    pub top: i32,
    pub width: i32,
    pub height: i32,
}

#[napi(object)]
#[derive(Clone, Debug)]
pub struct DisplaySnapshot {
    pub id: i64,
    pub width: i32,
    pub height: i32,
    pub density_pixels: f64,
    pub refresh_rate: Option<f64>,
    pub available_area: Option<AvailableArea>,
    pub is_default: bool,
}

#[napi(object)]
#[derive(Clone, Debug, Default)]
pub struct GetThermalLevelRequest {}

impl_bridge_napi_type!(
    GetThermalLevelRequest,
    "ohos.system-state.GetThermalLevelRequest"
);

#[napi(object)]
#[derive(Clone, Debug)]
pub struct GetThermalLevelResponse {
    pub level: i32,
}

impl_bridge_napi_type!(
    GetThermalLevelResponse,
    "ohos.system-state.GetThermalLevelResponse"
);

#[napi(object)]
#[derive(Clone, Debug, Default)]
pub struct GetBundleCodeDirRequest {}

impl_bridge_napi_type!(
    GetBundleCodeDirRequest,
    "ohos.system-state.GetBundleCodeDirRequest"
);

#[napi(object)]
#[derive(Clone, Debug)]
pub struct GetBundleCodeDirResponse {
    pub path: String,
}

impl_bridge_napi_type!(
    GetBundleCodeDirResponse,
    "ohos.system-state.GetBundleCodeDirResponse"
);

#[napi(object)]
#[derive(Clone, Debug, Default)]
pub struct GetAvailableAreaRequest {}

impl_bridge_napi_type!(
    GetAvailableAreaRequest,
    "ohos.system-state.GetAvailableAreaRequest"
);

#[napi(object)]
#[derive(Clone, Debug)]
pub struct GetAvailableAreaResponse {
    pub area: AvailableArea,
}

impl_bridge_napi_type!(
    GetAvailableAreaResponse,
    "ohos.system-state.GetAvailableAreaResponse"
);

#[napi(object)]
#[derive(Clone, Debug, Default)]
pub struct GetDisplaysRequest {}

impl_bridge_napi_type!(GetDisplaysRequest, "ohos.system-state.GetDisplaysRequest");

#[napi(object)]
#[derive(Clone, Debug)]
pub struct GetDisplaysResponse {
    pub displays: Vec<DisplaySnapshot>,
}

impl_bridge_napi_type!(GetDisplaysResponse, "ohos.system-state.GetDisplaysResponse");

#[napi(object)]
#[derive(Clone, Debug, Default)]
pub struct GetLocaleRegionRequest {}
impl_bridge_napi_type!(
    GetLocaleRegionRequest,
    "ohos.system-state.GetLocaleRegionRequest"
);

#[napi(object)]
#[derive(Clone, Debug)]
pub struct GetLocaleRegionResponse {
    pub locale: String,
    /// `0` = Sunday .. `6` = Saturday, or `-1` when unavailable (API < 18).
    pub first_weekday: i32,
    pub hour_cycle: i32,
    pub app_preferred_language: String,
}
impl_bridge_napi_type!(
    GetLocaleRegionResponse,
    "ohos.system-state.GetLocaleRegionResponse"
);

#[napi(object)]
#[derive(Clone, Debug)]
pub struct SetAppPreferredLanguageRequest {
    pub tag: String,
}
impl_bridge_napi_type!(
    SetAppPreferredLanguageRequest,
    "ohos.system-state.SetAppPreferredLanguageRequest"
);

#[napi(object)]
#[derive(Clone, Debug)]
pub struct SetAppPreferredLanguageResponse {
    pub kept: bool,
}
impl_bridge_napi_type!(
    SetAppPreferredLanguageResponse,
    "ohos.system-state.SetAppPreferredLanguageResponse"
);

#[napi(object)]
#[derive(Clone, Debug, Default)]
pub struct GetPackageInfoRequest {}
impl_bridge_napi_type!(
    GetPackageInfoRequest,
    "ohos.system-state.GetPackageInfoRequest"
);

#[napi(object)]
#[derive(Clone, Debug)]
pub struct GetPackageInfoResponse {
    pub identifier: String,
    pub name: String,
    pub version: String,
}
impl_bridge_napi_type!(
    GetPackageInfoResponse,
    "ohos.system-state.GetPackageInfoResponse"
);

#[napi(object)]
#[derive(Clone, Debug, Default)]
pub struct GetNetworkStatusRequest {}
impl_bridge_napi_type!(
    GetNetworkStatusRequest,
    "ohos.system-state.GetNetworkStatusRequest"
);

#[napi(object)]
#[derive(Clone, Debug)]
pub struct GetNetworkStatusResponse {
    pub online: bool,
    pub metered: bool,
}
impl_bridge_napi_type!(
    GetNetworkStatusResponse,
    "ohos.system-state.GetNetworkStatusResponse"
);

#[napi(object)]
#[derive(Clone, Debug, Default)]
pub struct GetPowerStatusRequest {}
impl_bridge_napi_type!(
    GetPowerStatusRequest,
    "ohos.system-state.GetPowerStatusRequest"
);

#[napi(object)]
#[derive(Clone, Debug)]
pub struct GetPowerStatusResponse {
    pub on_battery: bool,
    pub has_battery: bool,
}
impl_bridge_napi_type!(
    GetPowerStatusResponse,
    "ohos.system-state.GetPowerStatusResponse"
);

#[napi(object)]
#[derive(Clone, Debug, Default)]
pub struct GetBatteryStatusRequest {}
impl_bridge_napi_type!(
    GetBatteryStatusRequest,
    "ohos.system-state.GetBatteryStatusRequest"
);

#[napi(object)]
#[derive(Clone, Debug)]
pub struct GetBatteryStatusResponse {
    /// Battery state of charge in percent, 0–100.
    pub battery_percent: i32,
    /// Raw BatteryChargeState: 0 unknown, 1 charging, 2 not charging, 3 full.
    pub charging_state: i32,
    /// Raw BatteryPluggedType: 0 none, 1 AC, 2 USB, 3 wireless.
    pub plugged_type: i32,
}
impl_bridge_napi_type!(
    GetBatteryStatusResponse,
    "ohos.system-state.GetBatteryStatusResponse"
);

/// Bitmask flags for [`SetNowPlayingRequest::commands`].
pub mod media_command {
    pub const PLAY: u32 = 1 << 0;
    pub const PAUSE: u32 = 1 << 1;
    pub const STOP: u32 = 1 << 2;
    pub const NEXT: u32 = 1 << 3;
    pub const PREVIOUS: u32 = 1 << 4;
    pub const SEEK: u32 = 1 << 5;
    pub const ALL: u32 = PLAY | PAUSE | STOP | NEXT | PREVIOUS | SEEK;
}

#[napi(object)]
pub struct SetNowPlayingRequest {
    pub active: bool,
    pub title: String,
    pub artist: String,
    pub album: String,
    pub artwork: Option<Uint8Array>,
    pub state: String,
    pub duration_ms: i64,
    pub position_ms: i64,
    pub rate: f64,
    /// Bitmask of [`media_command`] flags indicating which transport controls are enabled.
    pub commands: u32,
}

impl Clone for SetNowPlayingRequest {
    fn clone(&self) -> Self {
        Self {
            active: self.active,
            title: self.title.clone(),
            artist: self.artist.clone(),
            album: self.album.clone(),
            artwork: self
                .artwork
                .as_ref()
                .map(|bytes| Uint8Array::with_data_copied(bytes.as_ref())),
            state: self.state.clone(),
            duration_ms: self.duration_ms,
            position_ms: self.position_ms,
            rate: self.rate,
            commands: self.commands,
        }
    }
}

impl fmt::Debug for SetNowPlayingRequest {
    fn fmt(&self, f: &mut fmt::Formatter<'_>) -> fmt::Result {
        f.debug_struct("SetNowPlayingRequest")
            .field("active", &self.active)
            .field("title", &self.title)
            .field("artist", &self.artist)
            .field("album", &self.album)
            .field(
                "artwork_bytes",
                &self.artwork.as_ref().map(|bytes| bytes.len()),
            )
            .field("state", &self.state)
            .field("duration_ms", &self.duration_ms)
            .field("position_ms", &self.position_ms)
            .field("rate", &self.rate)
            .field("commands", &self.commands)
            .finish()
    }
}
impl_bridge_napi_type!(SetNowPlayingRequest, "ohos.system-state.NowPlayingRequest");

#[napi(object)]
#[derive(Clone, Debug)]
pub struct SetNowPlayingResponse {
    pub accepted: bool,
}
impl_bridge_napi_type!(
    SetNowPlayingResponse,
    "ohos.system-state.SetNowPlayingResponse"
);

#[napi(object)]
#[derive(Clone, Debug, PartialEq, Eq)]
pub struct MediaCommandEvent {
    pub command: String,
    pub position_ms: i64,
}
impl_bridge_napi_type!(MediaCommandEvent, "ohos.system-state.MediaCommandEvent");

#[derive(Clone)]
pub struct SystemStateClient {
    bridge: BridgeRuntime,
    state: Arc<SystemStateSessionState>,
}

impl SystemStateClient {
    pub fn new(app: &OpenHarmonyApp) -> Result<Self> {
        let plugin = app
            .registered_plugin::<SystemStateBridgePlugin>()?
            .ok_or_else(|| {
                Error::from_reason(
                    "SystemStateBridgePlugin is not registered on this OpenHarmonyApp",
                )
            })?;
        app.with_active_bridge_session(|bridge| Self::from_plugin(bridge, &plugin))
    }

    pub fn from_plugin(bridge: BridgeRuntime, plugin: &SystemStateBridgePlugin) -> Result<Self> {
        if bridge.is_closed() {
            return Err(Error::from_reason(
                "SystemState bridge session has been closed",
            ));
        }
        let state = plugin.current_state();
        state.bind_runtime(&bridge)?;
        Ok(Self { bridge, state })
    }

    fn ensure_active(&self) -> Result<()> {
        if self.bridge.is_closed() {
            return Err(Error::from_reason(
                "SystemState bridge session has been closed",
            ));
        }
        self.state.ensure_active()
    }

    /// Replaces the session-scoped system-state event sender (pass `None` to clear).
    pub fn set_state_event_sender(
        &self,
        sender: impl Into<Option<Sender<SystemStateChangedEvent>>>,
    ) -> Result<()> {
        self.ensure_active()?;
        self.state.set_state_event_sender(sender.into())
    }

    /// Replaces the session-scoped media-command event sender (pass `None` to clear).
    pub fn set_media_command_sender(
        &self,
        sender: impl Into<Option<Sender<MediaCommandEvent>>>,
    ) -> Result<()> {
        self.ensure_active()?;
        self.state.set_media_command_sender(sender.into())
    }

    /// Installs a fresh session-scoped channel for system-state events and returns its receiver.
    pub fn subscribe_state_events(&self) -> Result<Receiver<SystemStateChangedEvent>> {
        let (tx, rx) = unbounded();
        self.set_state_event_sender(Some(tx))?;
        Ok(rx)
    }

    /// Installs a fresh session-scoped channel for media-command events and returns its receiver.
    pub fn subscribe_media_commands(&self) -> Result<Receiver<MediaCommandEvent>> {
        let (tx, rx) = unbounded();
        self.set_media_command_sender(Some(tx))?;
        Ok(rx)
    }

    pub async fn preferred_languages(&self) -> Result<Vec<String>> {
        let response = self.bridge.call_async::<SystemStateBridgePlugin, PreferredLanguagesRequest, PreferredLanguagesResponse>(
            "preferred-languages", PreferredLanguagesRequest {}, BridgeCallOptions::default()).await?;
        Ok(response.languages)
    }
    pub async fn resolve_proxy(&self, url: String) -> Result<String> {
        if !(url.starts_with("http://") || url.starts_with("https://"))
            || url.chars().any(char::is_control)
        {
            return Err(Error::from_reason("Invalid proxy target URL"));
        }
        let response = self
            .bridge
            .call_async::<SystemStateBridgePlugin, ResolveProxyRequest, ResolveProxyResponse>(
                "resolve-proxy",
                ResolveProxyRequest { url },
                BridgeCallOptions::default(),
            )
            .await?;
        if response.directives.trim().is_empty() {
            return Err(Error::from_reason("System PAC policy unavailable"));
        }
        Ok(response.directives)
    }

    pub async fn thermal_level(&self) -> Result<i32> {
        let response = self
            .bridge
            .call_async::<SystemStateBridgePlugin, GetThermalLevelRequest, GetThermalLevelResponse>(
                "get-thermal-level",
                GetThermalLevelRequest {},
                BridgeCallOptions::default(),
            )
            .await?;
        Ok(response.level)
    }

    pub async fn prevent_sleep(&self, reason: String) -> Result<String> {
        if reason.trim().is_empty()
            || reason.chars().count() > 256
            || reason.chars().any(char::is_control)
        {
            return Err(Error::from_reason("Invalid sleep prevention reason"));
        }
        let response = self
            .bridge
            .call_async::<SystemStateBridgePlugin, PreventSleepRequest, PreventSleepResponse>(
                "prevent-sleep",
                PreventSleepRequest { reason },
                BridgeCallOptions::default(),
            )
            .await?;
        Ok(response.id)
    }

    pub async fn release_sleep(&self, id: String) -> Result<()> {
        let response = self
            .bridge
            .call_async::<SystemStateBridgePlugin, ReleaseSleepRequest, ReleaseSleepResponse>(
                "release-sleep",
                ReleaseSleepRequest { id },
                BridgeCallOptions::default(),
            )
            .await?;
        if !response.accepted {
            return Err(Error::from_reason("Sleep prevention release rejected"));
        }
        Ok(())
    }

    pub async fn bundle_code_dir(&self) -> Result<String> {
        let response = self
            .bridge
            .call_async::<SystemStateBridgePlugin, GetBundleCodeDirRequest, GetBundleCodeDirResponse>(
                "get-bundle-code-dir",
                GetBundleCodeDirRequest {},
                BridgeCallOptions::default(),
            )
            .await?;
        Ok(response.path)
    }

    pub async fn available_area(&self) -> Result<AvailableArea> {
        let response = self
            .bridge
            .call_async::<SystemStateBridgePlugin, GetAvailableAreaRequest, GetAvailableAreaResponse>(
                "get-available-area",
                GetAvailableAreaRequest {},
                BridgeCallOptions::default(),
            )
            .await?;
        Ok(response.area)
    }

    pub async fn displays(&self) -> Result<Vec<DisplaySnapshot>> {
        let response = self
            .bridge
            .call_async::<SystemStateBridgePlugin, GetDisplaysRequest, GetDisplaysResponse>(
                "get-displays",
                GetDisplaysRequest {},
                BridgeCallOptions::default(),
            )
            .await?;
        Ok(response.displays)
    }

    pub async fn locale_region(&self) -> Result<GetLocaleRegionResponse> {
        self.bridge
            .call_async::<SystemStateBridgePlugin, GetLocaleRegionRequest, GetLocaleRegionResponse>(
                "get-locale-region",
                GetLocaleRegionRequest {},
                BridgeCallOptions::default(),
            )
            .await
    }

    pub async fn set_app_preferred_language(&self, tag: String) -> Result<bool> {
        let response = self
            .bridge
            .call_async::<SystemStateBridgePlugin, SetAppPreferredLanguageRequest, SetAppPreferredLanguageResponse>(
                "set-app-preferred-language",
                SetAppPreferredLanguageRequest { tag },
                BridgeCallOptions::default(),
            )
            .await?;
        Ok(response.kept)
    }

    pub async fn package_info(&self) -> Result<GetPackageInfoResponse> {
        self.bridge
            .call_async::<SystemStateBridgePlugin, GetPackageInfoRequest, GetPackageInfoResponse>(
                "get-package-info",
                GetPackageInfoRequest {},
                BridgeCallOptions::default(),
            )
            .await
    }

    pub async fn network_status(&self) -> Result<GetNetworkStatusResponse> {
        self.bridge
            .call_async::<SystemStateBridgePlugin, GetNetworkStatusRequest, GetNetworkStatusResponse>(
                "get-network-status",
                GetNetworkStatusRequest {},
                BridgeCallOptions::default(),
            )
            .await
    }

    pub async fn power_status(&self) -> Result<GetPowerStatusResponse> {
        self.bridge
            .call_async::<SystemStateBridgePlugin, GetPowerStatusRequest, GetPowerStatusResponse>(
                "get-power-status",
                GetPowerStatusRequest {},
                BridgeCallOptions::default(),
            )
            .await
    }

    pub async fn battery_status(&self) -> Result<GetBatteryStatusResponse> {
        self.bridge
            .call_async::<SystemStateBridgePlugin, GetBatteryStatusRequest, GetBatteryStatusResponse>(
                "get-battery-status",
                GetBatteryStatusRequest {},
                BridgeCallOptions::default(),
            )
            .await
    }

    pub async fn request_suspend_delay(&self, reason: String) -> Result<String> {
        if reason.trim().is_empty()
            || reason.chars().count() > 256
            || reason.chars().any(char::is_control)
        {
            return Err(Error::from_reason("Invalid suspend delay reason"));
        }
        let response = self
            .bridge
            .call_async::<SystemStateBridgePlugin, SuspendDelayRequest, SuspendDelayResponse>(
                "request-suspend-delay",
                SuspendDelayRequest { reason },
                BridgeCallOptions::default(),
            )
            .await?;
        Ok(response.id)
    }

    pub async fn cancel_suspend_delay(&self, id: String) -> Result<()> {
        if id.trim().is_empty() {
            return Err(Error::from_reason("Invalid suspend delay id"));
        }
        let response = self
            .bridge
            .call_async::<
                SystemStateBridgePlugin,
                CancelSuspendDelayRequest,
                CancelSuspendDelayResponse,
            >(
                "cancel-suspend-delay",
                CancelSuspendDelayRequest { id },
                BridgeCallOptions::default(),
            )
            .await?;
        if !response.accepted {
            return Err(Error::from_reason("Suspend delay cancellation rejected"));
        }
        Ok(())
    }

    pub async fn set_now_playing(&self, request: SetNowPlayingRequest) -> Result<bool> {
        let response = self
            .bridge
            .call_async::<SystemStateBridgePlugin, SetNowPlayingRequest, SetNowPlayingResponse>(
                "set-now-playing",
                request,
                BridgeCallOptions::default(),
            )
            .await?;
        Ok(response.accepted)
    }
}

/// Extension trait providing the `system_state()` client on [`OpenHarmonyApp`].
pub trait SystemStateExt {
    fn system_state(&self) -> Result<SystemStateClient>;
}

impl SystemStateExt for OpenHarmonyApp {
    fn system_state(&self) -> Result<SystemStateClient> {
        SystemStateClient::new(self)
    }
}

#[cfg(test)]
mod tests {
    use super::*;
    use openharmony_ability::{BridgeContextRequirement, BridgeNapiType, BridgePlugin};

    #[test]
    fn bridge_types_are_named() {
        assert_eq!(
            PreferredLanguagesRequest::TYPE_NAME,
            "ohos.system-state.PreferredLanguagesRequest"
        );
        assert_eq!(
            PreferredLanguagesResponse::TYPE_NAME,
            "ohos.system-state.PreferredLanguagesResponse"
        );
        assert_eq!(
            ResolveProxyRequest::TYPE_NAME,
            "ohos.system-state.ResolveProxyRequest"
        );
        assert_eq!(
            ResolveProxyResponse::TYPE_NAME,
            "ohos.system-state.ResolveProxyResponse"
        );
        assert_eq!(
            PreventSleepRequest::TYPE_NAME,
            "ohos.system-state.PreventSleepRequest"
        );
        assert_eq!(
            PreventSleepResponse::TYPE_NAME,
            "ohos.system-state.PreventSleepResponse"
        );
        assert_eq!(
            ReleaseSleepRequest::TYPE_NAME,
            "ohos.system-state.ReleaseSleepRequest"
        );
        assert_eq!(
            ReleaseSleepResponse::TYPE_NAME,
            "ohos.system-state.ReleaseSleepResponse"
        );
        assert_eq!(
            SuspendDelayRequest::TYPE_NAME,
            "ohos.system-state.SuspendDelayRequest"
        );
        assert_eq!(
            SuspendDelayResponse::TYPE_NAME,
            "ohos.system-state.SuspendDelayResponse"
        );
        assert_eq!(
            CancelSuspendDelayRequest::TYPE_NAME,
            "ohos.system-state.CancelSuspendDelayRequest"
        );
        assert_eq!(
            CancelSuspendDelayResponse::TYPE_NAME,
            "ohos.system-state.CancelSuspendDelayResponse"
        );
        assert_eq!(SystemStateBridgePlugin::ID, "ohos.system-state");
        assert_eq!(
            SystemStateBridgePlugin::REQUIRED_CONTEXTS,
            &[BridgeContextRequirement::Ability]
        );
        assert_eq!(
            SystemStateChangedEvent::TYPE_NAME,
            "ohos.system-state.ChangedEvent"
        );
        assert_eq!(
            GetThermalLevelRequest::TYPE_NAME,
            "ohos.system-state.GetThermalLevelRequest"
        );
        assert_eq!(
            GetThermalLevelResponse::TYPE_NAME,
            "ohos.system-state.GetThermalLevelResponse"
        );
        assert_eq!(
            GetBundleCodeDirRequest::TYPE_NAME,
            "ohos.system-state.GetBundleCodeDirRequest"
        );
        assert_eq!(
            GetBundleCodeDirResponse::TYPE_NAME,
            "ohos.system-state.GetBundleCodeDirResponse"
        );
        assert_eq!(
            GetAvailableAreaRequest::TYPE_NAME,
            "ohos.system-state.GetAvailableAreaRequest"
        );
        assert_eq!(
            GetAvailableAreaResponse::TYPE_NAME,
            "ohos.system-state.GetAvailableAreaResponse"
        );
        assert_eq!(
            GetDisplaysRequest::TYPE_NAME,
            "ohos.system-state.GetDisplaysRequest"
        );
        assert_eq!(
            GetDisplaysResponse::TYPE_NAME,
            "ohos.system-state.GetDisplaysResponse"
        );
        assert_eq!(
            GetLocaleRegionRequest::TYPE_NAME,
            "ohos.system-state.GetLocaleRegionRequest"
        );
        assert_eq!(
            GetLocaleRegionResponse::TYPE_NAME,
            "ohos.system-state.GetLocaleRegionResponse"
        );
        assert_eq!(
            SetAppPreferredLanguageRequest::TYPE_NAME,
            "ohos.system-state.SetAppPreferredLanguageRequest"
        );
        assert_eq!(
            SetAppPreferredLanguageResponse::TYPE_NAME,
            "ohos.system-state.SetAppPreferredLanguageResponse"
        );
        assert_eq!(
            GetPackageInfoRequest::TYPE_NAME,
            "ohos.system-state.GetPackageInfoRequest"
        );
        assert_eq!(
            GetPackageInfoResponse::TYPE_NAME,
            "ohos.system-state.GetPackageInfoResponse"
        );
        assert_eq!(
            GetNetworkStatusRequest::TYPE_NAME,
            "ohos.system-state.GetNetworkStatusRequest"
        );
        assert_eq!(
            GetNetworkStatusResponse::TYPE_NAME,
            "ohos.system-state.GetNetworkStatusResponse"
        );
        assert_eq!(
            GetPowerStatusRequest::TYPE_NAME,
            "ohos.system-state.GetPowerStatusRequest"
        );
        assert_eq!(
            GetPowerStatusResponse::TYPE_NAME,
            "ohos.system-state.GetPowerStatusResponse"
        );
        assert_eq!(
            GetBatteryStatusRequest::TYPE_NAME,
            "ohos.system-state.GetBatteryStatusRequest"
        );
        assert_eq!(
            GetBatteryStatusResponse::TYPE_NAME,
            "ohos.system-state.GetBatteryStatusResponse"
        );
        assert_eq!(
            SetNowPlayingRequest::TYPE_NAME,
            "ohos.system-state.NowPlayingRequest"
        );
        assert_eq!(
            SetNowPlayingResponse::TYPE_NAME,
            "ohos.system-state.SetNowPlayingResponse"
        );
        assert_eq!(
            MediaCommandEvent::TYPE_NAME,
            "ohos.system-state.MediaCommandEvent"
        );
        assert_eq!(media_command::ALL, 0b11_1111);
    }

    #[test]
    fn event_senders_are_instance_scoped_and_clear_on_ability_destroy() {
        let plugin_a = SystemStateBridgePlugin::new();
        let plugin_b = SystemStateBridgePlugin::new();
        let session_a1 = plugin_a.current_state();

        let (tx1, rx1) = crossbeam_channel::unbounded();
        let rx2 = plugin_a.subscribe_state_events().unwrap();
        plugin_b.set_state_event_sender(tx1).unwrap();

        session_a1.emit_state_event(SystemStateChangedEvent {
            kind: "network".to_string(),
            thermal_level: None,
            available_area: None,
            displays: None,
        });
        assert!(rx1.try_recv().is_err());
        assert_eq!(rx2.try_recv().unwrap().kind, "network");

        let rx_media = plugin_a.subscribe_media_commands().unwrap();
        session_a1.emit_media_command(MediaCommandEvent {
            command: "play".to_string(),
            position_ms: 42,
        });
        assert_eq!(
            rx_media.try_recv().unwrap(),
            MediaCommandEvent {
                command: "play".to_string(),
                position_ms: 42,
            }
        );

        let now_playing = SetNowPlayingRequest {
            active: true,
            title: "Track".to_string(),
            artist: "Artist".to_string(),
            album: "Album".to_string(),
            artwork: Some(Uint8Array::new(vec![1, 2, 3, 4])),
            state: "playing".to_string(),
            duration_ms: 1000,
            position_ms: 100,
            rate: 1.0,
            commands: media_command::PLAY | media_command::PAUSE,
        };
        assert_eq!(now_playing.clone().artwork.unwrap().as_ref(), &[1, 2, 3, 4]);

        plugin_a
            .on_lifecycle(&PluginLifecycleEvent::AbilityDestroyed)
            .unwrap();
        assert!(matches!(
            rx2.try_recv(),
            Err(crossbeam_channel::TryRecvError::Disconnected)
        ));
        assert!(matches!(
            rx_media.try_recv(),
            Err(crossbeam_channel::TryRecvError::Disconnected)
        ));

        // Retained session state from the destroyed Ability cannot mutate the next session.
        let session_a2 = plugin_a.current_state();
        assert!(!Arc::ptr_eq(&session_a1, &session_a2));
        let (tx_stale, _rx_stale) = crossbeam_channel::unbounded();
        assert!(session_a1.set_state_event_sender(Some(tx_stale)).is_err());
        let rx_a2 = plugin_a.subscribe_state_events().unwrap();
        assert!(session_a1.set_state_event_sender(None).is_err());
        session_a2.emit_state_event(SystemStateChangedEvent {
            kind: "wake".to_string(),
            thermal_level: None,
            available_area: None,
            displays: None,
        });
        assert_eq!(rx_a2.try_recv().unwrap().kind, "wake");
    }

    #[test]
    fn emit_is_nonblocking_when_bounded_channel_is_full() {
        let plugin = SystemStateBridgePlugin::new();
        let (state_tx, state_rx) = crossbeam_channel::bounded::<SystemStateChangedEvent>(1);
        let (media_tx, media_rx) = crossbeam_channel::bounded::<MediaCommandEvent>(0);
        plugin.set_state_event_sender(state_tx).unwrap();
        plugin.set_media_command_sender(media_tx).unwrap();
        let state = plugin.current_state();

        state.emit_state_event(SystemStateChangedEvent {
            kind: "first".to_string(),
            thermal_level: None,
            available_area: None,
            displays: None,
        });
        state.emit_state_event(SystemStateChangedEvent {
            kind: "dropped".to_string(),
            thermal_level: None,
            available_area: None,
            displays: None,
        });
        state.emit_media_command(MediaCommandEvent {
            command: "pause".to_string(),
            position_ms: 0,
        });

        assert_eq!(state_rx.try_recv().unwrap().kind, "first");
        assert!(state_rx.try_recv().is_err());
        assert!(media_rx.try_recv().is_err());
    }

    #[test]
    fn session_state_enforces_single_bridge_generation() {
        let plugin = SystemStateBridgePlugin::new();
        let state_1 = plugin.current_state();
        assert!(state_1.bind_generation(0).is_err());
        assert!(state_1.bind_generation(21).is_ok());
        assert!(state_1.bind_generation(21).is_ok());
        assert!(state_1.bind_generation(22).is_err());

        plugin
            .on_lifecycle(&PluginLifecycleEvent::AbilityDestroyed)
            .unwrap();
        assert!(state_1.bind_generation(21).is_err());
        let state_2 = plugin.current_state();
        assert!(state_2.bind_generation(22).is_ok());
        assert!(state_2.bind_generation(21).is_err());
    }
}
