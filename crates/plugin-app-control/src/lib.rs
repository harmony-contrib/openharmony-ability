//! Application-control plugin facade: main-thread synchronous actions plus a
//! worker-safe [`AppControlClient`] for `restart` and `set_color_mode`.

use std::collections::HashMap;
use std::sync::atomic::{AtomicBool, AtomicI64, AtomicU64, Ordering};
use std::sync::{Arc, Mutex, RwLock};

use futures_channel::oneshot;
use napi_derive_ohos::napi;
use napi_ohos::bindgen_prelude::Unknown;
use napi_ohos::{Env, Error, Result};
use openharmony_ability::{
    impl_bridge_napi_type, version, BridgeContextRequirement, BridgeMainThreadEvent, BridgePlugin,
    BridgeRuntime, MainThreadSyncBridge, OpenHarmonyApp, PluginLifecycleEvent,
};

/// Minimum API level for `ApplicationContext.restartApp()`.
const MIN_RESTART_API_VERSION: i32 = 12;

fn validate_color_mode(color_mode: i32) -> Result<()> {
    match color_mode {
        0..=2 => Ok(()),
        other => Err(Error::from_reason(format!(
            "Invalid color_mode {other}: expected 0 (Dark), 1 (Light), or 2 (NoSet)"
        ))),
    }
}

struct AppControlSessionState {
    retired: AtomicBool,
    session_generation: AtomicU64,
    next_request_id: AtomicI64,
    pending_color_modes: Mutex<HashMap<i64, oneshot::Sender<Result<()>>>>,
}

impl Default for AppControlSessionState {
    fn default() -> Self {
        Self {
            retired: AtomicBool::new(false),
            session_generation: AtomicU64::new(0),
            next_request_id: AtomicI64::new(1),
            pending_color_modes: Mutex::new(HashMap::new()),
        }
    }
}

impl AppControlSessionState {
    fn is_retired(&self) -> bool {
        self.retired.load(Ordering::Acquire)
    }

    fn mark_retired(&self) {
        self.retired.store(true, Ordering::Release);
    }

    fn ensure_active(&self) -> Result<()> {
        if self.is_retired() {
            return Err(Error::from_reason("AppControl session has been destroyed"));
        }
        Ok(())
    }

    fn bind_generation(&self, generation: u64) -> Result<()> {
        if generation == 0 {
            return Err(Error::from_reason(
                "AppControl bridge session generation is invalid",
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
                "AppControl bridge runtime and plugin state belong to different Ability sessions",
            )),
        }
    }

    fn bind_runtime(&self, bridge: &BridgeRuntime) -> Result<()> {
        if bridge.is_closed() {
            return Err(Error::from_reason(
                "AppControl bridge session has been closed",
            ));
        }
        self.bind_generation(bridge.session_generation())?;
        if bridge.is_closed() {
            return Err(Error::from_reason(
                "AppControl bridge session has been closed",
            ));
        }
        Ok(())
    }

    fn allocate_request(&self) -> Result<(i64, oneshot::Receiver<Result<()>>)> {
        let mut pending = self
            .pending_color_modes
            .lock()
            .unwrap_or_else(|poisoned| poisoned.into_inner());
        self.ensure_active()?;
        let request_id = self.next_request_id.fetch_add(1, Ordering::Relaxed);
        let (tx, rx) = oneshot::channel();
        pending.insert(request_id, tx);
        Ok((request_id, rx))
    }

    fn remove_request(&self, request_id: i64) {
        self.pending_color_modes
            .lock()
            .unwrap_or_else(|poisoned| poisoned.into_inner())
            .remove(&request_id);
    }

    fn complete_request(&self, event: SetColorModeCompletedEvent) {
        let sender = self
            .pending_color_modes
            .lock()
            .unwrap_or_else(|poisoned| poisoned.into_inner())
            .remove(&event.request_id);
        if let Some(sender) = sender {
            let outcome = if event.success {
                Ok(())
            } else {
                Err(Error::from_reason(format!(
                    "setColorMode failed ({}): {}",
                    event.code, event.message
                )))
            };
            let _ = sender.send(outcome);
        }
    }

    fn fail_all(&self, reason: &str) {
        let drained: Vec<_> = self
            .pending_color_modes
            .lock()
            .unwrap_or_else(|poisoned| poisoned.into_inner())
            .drain()
            .collect();
        for (_, sender) in drained {
            let _ = sender.send(Err(Error::from_reason(reason)));
        }
    }
}

struct ColorModeRequestGuard {
    state: Arc<AppControlSessionState>,
    request_id: i64,
}

impl Drop for ColorModeRequestGuard {
    fn drop(&mut self) {
        self.state.remove_request(self.request_id);
    }
}

pub struct AppControlBridgePlugin {
    state: RwLock<Arc<AppControlSessionState>>,
}

impl Default for AppControlBridgePlugin {
    fn default() -> Self {
        Self {
            state: RwLock::new(Arc::new(AppControlSessionState::default())),
        }
    }
}

impl AppControlBridgePlugin {
    pub fn new() -> Self {
        Self::default()
    }

    fn current_state(&self) -> Arc<AppControlSessionState> {
        self.state
            .read()
            .unwrap_or_else(|poisoned| poisoned.into_inner())
            .clone()
    }
}

impl BridgePlugin for AppControlBridgePlugin {
    type Mode = MainThreadSyncBridge;

    const ID: &'static str = "ohos.app-control";
    const REQUIRED_CONTEXTS: &'static [BridgeContextRequirement] =
        &[BridgeContextRequirement::Ability];

    fn on_main_thread_event<'env>(
        &self,
        event: BridgeMainThreadEvent<'env>,
    ) -> Result<Unknown<'env>> {
        let state = self.current_state();
        match event.name() {
            "set-color-mode-completed" => {
                let completed: SetColorModeCompletedEvent = event.decode()?;
                state.complete_request(completed);
                event.respond(true)
            }
            other => Err(Error::from_reason(format!(
                "Unsupported ohos.app-control main-thread event '{other}'"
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
                std::mem::replace(&mut *guard, Arc::new(AppControlSessionState::default()))
            };
            previous.fail_all("Ability destroyed before deferred setColorMode completed");
        }
        Ok(())
    }
}

/// ArkTS -> Rust completion event for a request-tracked deferred `setColorMode`.
#[napi(object)]
#[derive(Clone, Debug)]
pub struct SetColorModeCompletedEvent {
    /// Request id matching [`SetColorModeRequest::request_id`].
    pub request_id: i64,
    /// `true` when `applicationContext.setColorMode` succeeded without throwing.
    pub success: bool,
    /// Platform error code when `success == false` (`0` otherwise).
    pub code: i32,
    /// Platform error message when `success == false` (empty otherwise).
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

// ── close-ability ───────────────────────────────────────────────────────────────

/// Request to terminate exactly one UIAbility instance (`terminateSelf`) while the other
/// UIAbility windows in the same process keep running (session handoff).
#[napi(object)]
#[derive(Clone, Debug, Default)]
pub struct CloseAbilityRequest {
    /// Target selector when `window_id` is absent: `"main"` (default) closes the main Ability
    /// (window id 0); `"primary"` closes the current primary Ability (main, or the promoted
    /// survivor after a handoff).
    pub target: Option<String>,
    /// Explicit independent UIAbility window id (`> 0`) to terminate.
    pub window_id: Option<u32>,
}

impl_bridge_napi_type!(CloseAbilityRequest, "ohos.app_control.CloseAbilityRequest");

#[napi(object)]
#[derive(Clone, Debug)]
pub struct CloseAbilityResponse {
    pub accepted: bool,
}

impl_bridge_napi_type!(
    CloseAbilityResponse,
    "ohos.app_control.CloseAbilityResponse"
);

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
    /// `0 = Dark`, `1 = Light`, `2 = NoSet` (follow system).
    pub color_mode: i32,
    /// Optional correlation id for [`AppControlClient::set_color_mode`]. When
    /// present, ArkTS reports the deferred `setColorMode` execution result back
    /// through `set-color-mode-completed`.
    pub request_id: Option<i64>,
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
#[derive(Clone)]
pub struct AppControlClient {
    bridge: BridgeRuntime,
    state: Arc<AppControlSessionState>,
}

impl AppControlClient {
    /// Binds to the bridge session active at construction. Re-obtain the
    /// client after the session closes.
    pub fn new(app: &OpenHarmonyApp) -> Result<Self> {
        let plugin = app
            .registered_plugin::<AppControlBridgePlugin>()?
            .ok_or_else(|| {
                Error::from_reason(
                    "AppControlBridgePlugin is not registered on this OpenHarmonyApp",
                )
            })?;
        app.with_active_bridge_session(|bridge| Self::from_plugin(bridge, &plugin))
    }

    pub fn from_plugin(bridge: BridgeRuntime, plugin: &AppControlBridgePlugin) -> Result<Self> {
        if bridge.is_closed() {
            return Err(Error::from_reason(
                "AppControl bridge session has been closed",
            ));
        }
        let state = plugin.current_state();
        state.bind_runtime(&bridge)?;
        Ok(Self { bridge, state })
    }

    fn ensure_active(&self) -> Result<()> {
        if self.bridge.is_closed() {
            return Err(Error::from_reason(
                "AppControl bridge session has been closed",
            ));
        }
        self.state.ensure_active()
    }

    /// Restarts the application into the calling Ability.
    pub async fn restart(&self) -> Result<()> {
        self.ensure_active()?;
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

    /// Sets the application color mode (`0 = Dark`, `1 = Light`, `2 = NoSet`)
    /// from a worker thread and awaits the deferred ArkTS execution outcome.
    ///
    /// Unlike [`AppControlExt::set_color_mode`], which returns as soon as the
    /// request is queued on the main thread, this method correlates the
    /// deferred `applicationContext.setColorMode` tick by `request_id` and
    /// surfaces late platform errors (such as a destroyed context) directly as
    /// `Err`. Must be awaited off the N-API main thread.
    pub async fn set_color_mode(&self, color_mode: i32) -> Result<()> {
        validate_color_mode(color_mode)?;
        self.ensure_active()?;
        let (request_id, rx) = self.state.allocate_request()?;
        let _guard = ColorModeRequestGuard {
            state: Arc::clone(&self.state),
            request_id,
        };

        let response = self
            .bridge
            .call_sync_from_worker::<AppControlBridgePlugin, SetColorModeRequest, SetColorModeResponse>(
                "set-color-mode",
                SetColorModeRequest {
                    color_mode,
                    request_id: Some(request_id),
                },
            )
            .await?;
        if !response.accepted {
            return Err(Error::from_reason(
                "App-control plugin rejected color mode change",
            ));
        }

        rx.await.map_err(|_| {
            Error::from_reason("set-color-mode completion channel closed unexpectedly")
        })?
    }
}

/// Synchronous application-control capabilities scoped to an active N-API `Env`,
/// plus a worker-safe [`AppControlClient`] accessor.
pub trait AppControlExt {
    /// Requests graceful termination of the calling Ability.
    ///
    /// Process-level exit: the ArkTS handler terminates every live UIAbility window in this
    /// process (`terminateAllAbilityWindows`) and then the primary Ability. To close exactly one
    /// UIAbility while other windows keep running (session handoff), use
    /// [`Self::close_ability`] instead.
    fn terminate(&self, env: &Env, code: i32) -> Result<()>;
    /// Requests termination of exactly one UIAbility instance (`terminateSelf`) without sweeping
    /// the other UIAbility windows in this process. `request.window_id` selects an independent
    /// UIAbility window (`> 0`); otherwise `request.target` selects `"main"` (default, window id
    /// 0) or `"primary"` (main, or the promoted survivor after handoff). Fire-and-forget: the
    /// ArkTS handler defers `terminateSelf` to a later tick; a missing target returns `Err`.
    fn close_ability(&self, env: &Env, request: CloseAbilityRequest) -> Result<()>;
    fn restart_application(&self, env: &Env) -> Result<()>;
    fn hide_ability(&self, env: &Env) -> Result<()>;
    fn show_ability(&self, env: &Env) -> Result<()>;
    /// Queues a color-mode change (`0 = Dark`, `1 = Light`, `2 = NoSet`) on the main thread.
    fn set_color_mode(&self, env: &Env, color_mode: i32) -> Result<()>;
    /// Worker-safe handle for application control (`restart`, `set_color_mode`).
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

    fn close_ability(&self, env: &Env, request: CloseAbilityRequest) -> Result<()> {
        self.with_main_thread_bridge(env, |bridge| {
            let response = bridge
                .call_sync::<AppControlBridgePlugin, CloseAbilityRequest, CloseAbilityResponse>(
                    "close-ability",
                    request,
                )?;
            if !response.accepted {
                return Err(Error::from_reason(
                    "App-control plugin rejected close-ability",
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

    fn set_color_mode(&self, env: &Env, color_mode: i32) -> Result<()> {
        validate_color_mode(color_mode)?;
        self.with_main_thread_bridge(env, |bridge| {
            let response = bridge
                .call_sync::<AppControlBridgePlugin, SetColorModeRequest, SetColorModeResponse>(
                    "set-color-mode",
                    SetColorModeRequest {
                        color_mode,
                        request_id: None,
                    },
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
    use std::sync::Arc;

    use super::{
        validate_color_mode, AppControlBridgePlugin, AppControlClient, CloseAbilityRequest,
        CloseAbilityResponse, ColorModeRequestGuard, HideAbilityRequest, HideAbilityResponse,
        RestartRequest, RestartResponse, SetColorModeCompletedEvent, SetColorModeRequest,
        SetColorModeResponse, ShowAbilityRequest, ShowAbilityResponse, TerminateRequest,
        TerminateResponse,
    };
    use openharmony_ability::{BridgeNapiType, BridgePlugin, PluginLifecycleEvent};

    #[test]
    fn app_control_client_is_send_for_worker_use() {
        fn assert_send<T: Send>() {}
        fn assert_sync<T: Sync>() {}
        assert_send::<AppControlClient>();
        assert_sync::<AppControlClient>();
        assert_send::<&AppControlClient>();
        assert_send::<AppControlBridgePlugin>();
        assert_sync::<AppControlBridgePlugin>();
    }

    #[test]
    fn color_mode_validation_accepts_only_0_1_2() {
        assert!(validate_color_mode(0).is_ok());
        assert!(validate_color_mode(1).is_ok());
        assert!(validate_color_mode(2).is_ok());
        assert!(validate_color_mode(-1).is_err());
        assert!(validate_color_mode(3).is_err());
        assert!(validate_color_mode(i32::MAX).is_err());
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
    fn close_ability_uses_a_stable_named_napi_contract() {
        assert_eq!(
            <CloseAbilityRequest as BridgeNapiType>::TYPE_NAME,
            "ohos.app_control.CloseAbilityRequest"
        );
        assert_eq!(
            <CloseAbilityResponse as BridgeNapiType>::TYPE_NAME,
            "ohos.app_control.CloseAbilityResponse"
        );
        let default_request = CloseAbilityRequest::default();
        assert!(default_request.target.is_none());
        assert!(default_request.window_id.is_none());
        let request = CloseAbilityRequest {
            target: Some("main".to_string()),
            window_id: Some(3),
        };
        assert_eq!(request.target.as_deref(), Some("main"));
        assert_eq!(request.window_id, Some(3));
        assert!(CloseAbilityResponse { accepted: true }.accepted);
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
        assert_eq!(
            <SetColorModeCompletedEvent as BridgeNapiType>::TYPE_NAME,
            "ohos.app_control.SetColorModeCompletedEvent"
        );
        let req = SetColorModeRequest {
            color_mode: 0,
            request_id: Some(7),
        };
        assert_eq!(req.color_mode, 0);
        assert_eq!(req.request_id, Some(7));
        assert!(SetColorModeResponse { accepted: true }.accepted);
    }

    #[test]
    fn color_mode_request_correlates_per_plugin_instance_and_cleans_up_on_drop_or_destroy() {
        let plugin_a = AppControlBridgePlugin::new();
        let plugin_b = AppControlBridgePlugin::new();
        let state_a1 = plugin_a.current_state();
        let state_b = plugin_b.current_state();

        // Out-of-order completion pairs strictly by request_id (no FIFO skew).
        let (id1, mut rx1) = state_a1.allocate_request().unwrap();
        let (id2, mut rx2) = state_a1.allocate_request().unwrap();
        let (id_b, mut rx_b) = state_b.allocate_request().unwrap();

        state_a1.complete_request(SetColorModeCompletedEvent {
            request_id: id2,
            success: false,
            code: 16000011,
            message: "context does not exist".to_string(),
        });
        state_a1.complete_request(SetColorModeCompletedEvent {
            request_id: id1,
            success: true,
            code: 0,
            message: String::new(),
        });

        assert!(rx1.try_recv().unwrap().unwrap().is_ok());
        assert!(rx2.try_recv().unwrap().unwrap().is_err());
        // Plugin B was unaffected by plugin A's completions.
        assert!(rx_b.try_recv().unwrap().is_none());

        // Guard drop removes canceled requests.
        let (id3, _rx3) = state_a1.allocate_request().unwrap();
        {
            let _guard = ColorModeRequestGuard {
                state: Arc::clone(&state_a1),
                request_id: id3,
            };
        }
        assert!(!state_a1
            .pending_color_modes
            .lock()
            .unwrap()
            .contains_key(&id3));

        // AbilityDestroyed fails only plugin_a's in-flight requests and replaces session state.
        let (_id4, mut rx4) = state_a1.allocate_request().unwrap();
        plugin_a
            .on_lifecycle(&PluginLifecycleEvent::AbilityDestroyed)
            .unwrap();
        assert!(rx4.try_recv().unwrap().unwrap().is_err());
        assert!(rx_b.try_recv().unwrap().is_none());
        assert!(state_a1.allocate_request().is_err());

        let state_a2 = plugin_a.current_state();
        assert!(!Arc::ptr_eq(&state_a1, &state_a2));
        let (id_a2, mut rx_a2) = state_a2.allocate_request().unwrap();
        // Dropping a stale guard from state_a1 cannot remove a matching id in state_a2.
        state_a1.remove_request(id_a2);
        state_a2.complete_request(SetColorModeCompletedEvent {
            request_id: id_a2,
            success: true,
            code: 0,
            message: String::new(),
        });
        assert!(rx_a2.try_recv().unwrap().unwrap().is_ok());

        state_b.complete_request(SetColorModeCompletedEvent {
            request_id: id_b,
            success: true,
            code: 0,
            message: String::new(),
        });
        assert!(rx_b.try_recv().unwrap().unwrap().is_ok());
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
    fn session_state_enforces_single_bridge_generation() {
        let plugin = AppControlBridgePlugin::new();
        let state_1 = plugin.current_state();
        assert!(state_1.bind_generation(0).is_err());
        assert!(state_1.bind_generation(31).is_ok());
        assert!(state_1.bind_generation(31).is_ok());
        assert!(state_1.bind_generation(32).is_err());

        plugin
            .on_lifecycle(&PluginLifecycleEvent::AbilityDestroyed)
            .unwrap();
        assert!(state_1.bind_generation(31).is_err());
        let state_2 = plugin.current_state();
        assert!(state_2.bind_generation(32).is_ok());
        assert!(state_2.bind_generation(31).is_err());
    }
}
