//! Application-control plugin facade: main-thread synchronous actions plus a
//! worker-safe [`AppControlClient`] for `restart` and `set_color_mode`.

use std::collections::HashMap;
use std::sync::atomic::{AtomicI64, Ordering};
use std::sync::{LazyLock, Mutex};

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

static NEXT_COLOR_MODE_REQUEST_ID: AtomicI64 = AtomicI64::new(1);

static PENDING_COLOR_MODES: LazyLock<Mutex<HashMap<i64, oneshot::Sender<Result<()>>>>> =
    LazyLock::new(|| Mutex::new(HashMap::new()));

fn pending_color_modes() -> std::sync::MutexGuard<'static, HashMap<i64, oneshot::Sender<Result<()>>>>
{
    PENDING_COLOR_MODES
        .lock()
        .unwrap_or_else(|poisoned| poisoned.into_inner())
}

struct ColorModeRequestGuard(i64);

impl Drop for ColorModeRequestGuard {
    fn drop(&mut self) {
        pending_color_modes().remove(&self.0);
    }
}

fn complete_color_mode_request(event: SetColorModeCompletedEvent) {
    if let Some(sender) = pending_color_modes().remove(&event.request_id) {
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

pub struct AppControlBridgePlugin;

impl BridgePlugin for AppControlBridgePlugin {
    type Mode = MainThreadSyncBridge;

    const ID: &'static str = "ohos.app-control";
    const REQUIRED_CONTEXTS: &'static [BridgeContextRequirement] =
        &[BridgeContextRequirement::Ability];

    fn on_main_thread_event<'env>(
        &self,
        event: BridgeMainThreadEvent<'env>,
    ) -> Result<Unknown<'env>> {
        match event.name() {
            "set-color-mode-completed" => {
                let completed: SetColorModeCompletedEvent = event.decode()?;
                complete_color_mode_request(completed);
                event.respond(true)
            }
            other => Err(Error::from_reason(format!(
                "Unsupported ohos.app-control main-thread event '{other}'"
            ))),
        }
    }

    fn on_lifecycle(&self, event: &PluginLifecycleEvent) -> Result<()> {
        if matches!(event, PluginLifecycleEvent::AbilityDestroyed) {
            let drained: Vec<_> = pending_color_modes().drain().collect();
            for (_, sender) in drained {
                let _ = sender.send(Err(Error::from_reason(
                    "Ability destroyed before deferred setColorMode completed",
                )));
            }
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

    /// Sets the application color mode (`0 = Dark`, `1 = Light`, `2 = NoSet`)
    /// from a worker thread and awaits the deferred ArkTS execution outcome.
    ///
    /// Unlike [`ColorModeExt::set_color_mode`], which returns as soon as the
    /// request is queued on the main thread, this method correlates the
    /// deferred `applicationContext.setColorMode` tick by `request_id` and
    /// surfaces late platform errors (such as a destroyed context) directly as
    /// `Err`. Must be awaited off the N-API main thread.
    pub async fn set_color_mode(&self, color_mode: i32) -> Result<()> {
        let request_id = NEXT_COLOR_MODE_REQUEST_ID.fetch_add(1, Ordering::Relaxed);
        let (tx, rx) = oneshot::channel();
        pending_color_modes().insert(request_id, tx);
        let _guard = ColorModeRequestGuard(request_id);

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

/// A synchronous capability must be invoked in an exported N-API callback that owns `Env`.
pub trait AppControlExt {
    /// Requests graceful termination of the calling Ability.
    fn terminate(&self, env: &Env, code: i32) -> Result<()>;
    fn restart_application(&self, env: &Env) -> Result<()>;
    fn hide_ability(&self, env: &Env) -> Result<()>;
    fn show_ability(&self, env: &Env) -> Result<()>;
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
pub trait ColorModeExt {
    fn set_color_mode(&self, env: &Env, color_mode: i32) -> Result<()>;
}

impl ColorModeExt for OpenHarmonyApp {
    fn set_color_mode(&self, env: &Env, color_mode: i32) -> Result<()> {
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
    use super::{
        complete_color_mode_request, pending_color_modes, AppControlBridgePlugin, AppControlClient,
        ColorModeRequestGuard, HideAbilityRequest, HideAbilityResponse, RestartRequest,
        RestartResponse, SetColorModeCompletedEvent, SetColorModeRequest, SetColorModeResponse,
        ShowAbilityRequest, ShowAbilityResponse, TerminateRequest, TerminateResponse,
    };
    use futures_channel::oneshot;
    use openharmony_ability::{BridgeNapiType, BridgePlugin, PluginLifecycleEvent};

    #[test]
    fn app_control_client_is_send_for_worker_use() {
        fn assert_send<T: Send>() {}
        fn assert_sync<T: Sync>() {}
        assert_send::<AppControlClient>();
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
    fn color_mode_request_correlates_by_request_id_and_cleans_up_on_drop_or_destroy() {
        // Out-of-order completion pairs strictly by request_id (no FIFO skew).
        let (tx1, mut rx1) = oneshot::channel();
        let (tx2, mut rx2) = oneshot::channel();
        pending_color_modes().insert(101, tx1);
        pending_color_modes().insert(102, tx2);

        complete_color_mode_request(SetColorModeCompletedEvent {
            request_id: 102,
            success: false,
            code: 16000011,
            message: "context does not exist".to_string(),
        });
        complete_color_mode_request(SetColorModeCompletedEvent {
            request_id: 101,
            success: true,
            code: 0,
            message: String::new(),
        });

        assert!(rx1.try_recv().unwrap().unwrap().is_ok());
        assert!(rx2.try_recv().unwrap().unwrap().is_err());

        // Guard drop removes canceled requests.
        let (tx3, _rx3) = oneshot::channel();
        pending_color_modes().insert(103, tx3);
        {
            let _guard = ColorModeRequestGuard(103);
        }
        assert!(!pending_color_modes().contains_key(&103));

        // AbilityDestroyed fails any in-flight request immediately.
        let (tx4, mut rx4) = oneshot::channel();
        pending_color_modes().insert(104, tx4);
        AppControlBridgePlugin
            .on_lifecycle(&PluginLifecycleEvent::AbilityDestroyed)
            .unwrap();
        assert!(rx4.try_recv().unwrap().unwrap().is_err());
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
}
