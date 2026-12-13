//! Per-session WebView runtime state owned by one [`crate::WebviewBridgePlugin`] instance.
//!
//! All per-WebView registries (attached controller tags & cookie-store modes, Rust callbacks,
//! queued JavaScript proxies, per-WebView protocol handlers, print-state listener, and native
//! target routes) live here instead of process-global statics. Attached controller state is
//! cleared on `UiContextDestroyed`, and the entire session state is cleared on `AbilityDestroyed`.

use std::{
    collections::BTreeMap,
    sync::{
        atomic::{AtomicBool, AtomicU64, Ordering},
        Arc, Mutex, RwLock,
    },
};

use napi_ohos::{Error, Result};
#[cfg(not(test))]
use ohos_web_binding::Web;
use openharmony_ability::{BridgeRuntime, OpenHarmonyApp};

use crate::{
    callbacks::WebviewCallbacks,
    contracts::WebviewPrintStateEvent,
    js_proxy::ProxyState,
    native::{NativeEvents, NativeWebviewEvent, NativeWebviewKeyEvent},
    protocol::SessionProtocolState,
};

pub(crate) type PrintStateCallback = Arc<dyn Fn(WebviewPrintStateEvent) + Send + Sync + 'static>;

struct AttachedController {
    native_tag: String,
    incognito: bool,
}

#[derive(Default)]
struct ControllerState {
    controllers: BTreeMap<String, AttachedController>,
}

impl ControllerState {
    fn attach(&mut self, webview_id: &str, native_tag: &str, incognito: bool) {
        self.controllers.insert(
            webview_id.to_owned(),
            AttachedController {
                native_tag: native_tag.to_owned(),
                incognito,
            },
        );
    }

    fn remove(&mut self, webview_id: &str, native_tag: &str) -> bool {
        if self
            .controllers
            .get(webview_id)
            .map(|controller| controller.native_tag.as_str())
            != Some(native_tag)
        {
            return false;
        }
        self.controllers.remove(webview_id);
        true
    }

    fn native_tag(&self, webview_id: &str) -> Option<String> {
        self.controllers
            .get(webview_id)
            .map(|controller| controller.native_tag.clone())
    }

    fn incognito(&self, webview_id: &str) -> Option<bool> {
        self.controllers
            .get(webview_id)
            .map(|controller| controller.incognito)
    }

    fn is_current(&self, webview_id: &str, native_tag: &str) -> bool {
        self.controllers
            .get(webview_id)
            .map(|controller| controller.native_tag.as_str())
            == Some(native_tag)
    }

    fn clear(&mut self) {
        self.controllers.clear();
    }
}

/// Session-scoped state owned by one [`crate::WebviewBridgePlugin`] instance.
#[derive(Default)]
pub(crate) struct WebviewSessionState {
    retired: AtomicBool,
    session_generation: AtomicU64,
    controllers: RwLock<ControllerState>,
    pub(crate) callbacks: RwLock<BTreeMap<String, WebviewCallbacks>>,
    pub(crate) proxies: Mutex<ProxyState>,
    pub(crate) protocols: Mutex<SessionProtocolState>,
    print_state_handler: RwLock<Option<PrintStateCallback>>,
    native_events: Arc<NativeEvents<NativeWebviewEvent>>,
    native_key_events: Arc<NativeEvents<NativeWebviewKeyEvent>>,
}

impl WebviewSessionState {
    pub(crate) fn from_app(app: &OpenHarmonyApp) -> Result<Arc<Self>> {
        Ok(crate::WebviewClient::new(app)?.session_arc())
    }

    pub(crate) fn is_retired(&self) -> bool {
        self.retired.load(Ordering::Acquire)
    }

    pub(crate) fn mark_retired(&self) {
        self.retired.store(true, Ordering::Release);
    }

    pub(crate) fn ensure_active(&self) -> Result<()> {
        if self.is_retired() {
            return Err(Error::from_reason("WebView session has been destroyed"));
        }
        Ok(())
    }

    pub(crate) fn bind_generation(&self, generation: u64) -> Result<()> {
        if generation == 0 {
            return Err(Error::from_reason(
                "WebView bridge session generation is invalid",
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
                "WebView bridge runtime and plugin state belong to different Ability sessions",
            )),
        }
    }

    pub(crate) fn bind_runtime(&self, bridge: &BridgeRuntime) -> Result<()> {
        if bridge.is_closed() {
            return Err(Error::from_reason("WebView bridge session has been closed"));
        }
        self.bind_generation(bridge.session_generation())?;
        if bridge.is_closed() {
            return Err(Error::from_reason("WebView bridge session has been closed"));
        }
        Ok(())
    }

    pub(crate) fn native_events(&self) -> Arc<NativeEvents<NativeWebviewEvent>> {
        Arc::clone(&self.native_events)
    }

    pub(crate) fn native_key_events(&self) -> Arc<NativeEvents<NativeWebviewKeyEvent>> {
        Arc::clone(&self.native_key_events)
    }

    pub(crate) fn on_controller_attached(
        &self,
        webview_id: &str,
        native_tag: &str,
        incognito: bool,
    ) -> Result<()> {
        let mut controllers = self
            .controllers
            .write()
            .map_err(|_| Error::from_reason("Failed to update WebView controller tag registry"))?;
        self.ensure_active()?;
        controllers.attach(webview_id, native_tag, incognito);
        Ok(())
    }

    pub(crate) fn on_controller_removed(&self, webview_id: &str, native_tag: &str) -> Result<()> {
        self.controllers
            .write()
            .map_err(|_| Error::from_reason("Failed to update WebView controller tag registry"))?
            .remove(webview_id, native_tag);
        Ok(())
    }

    pub(crate) fn native_tag_for(&self, webview_id: &str) -> Result<String> {
        self.ensure_active()?;
        self.controllers
            .read()
            .map_err(|_| Error::from_reason("Failed to read WebView controller tag registry"))?
            .native_tag(webview_id)
            .ok_or_else(|| {
                Error::from_reason(format!(
                    "WebView '{webview_id}' has no attached ArkWeb controller"
                ))
            })
    }

    /// Resolves the cookie store mode of the live controller behind `webview_id`.
    ///
    /// Fails when no controller is attached so a stale handle never falls back to the
    /// persistent jar.
    pub(crate) fn incognito_for(&self, webview_id: &str) -> Result<bool> {
        self.ensure_active()?;
        self.controllers
            .read()
            .map_err(|_| Error::from_reason("Failed to read WebView controller tag registry"))?
            .incognito(webview_id)
            .ok_or_else(|| {
                Error::from_reason(format!(
                    "WebView '{webview_id}' has no attached ArkWeb controller"
                ))
            })
    }

    pub(crate) fn is_current_controller(&self, webview_id: &str, native_tag: &str) -> Result<bool> {
        if self.is_retired() {
            return Ok(false);
        }
        Ok(self
            .controllers
            .read()
            .map_err(|_| Error::from_reason("Failed to read WebView controller tag registry"))?
            .is_current(webview_id, native_tag))
    }

    pub(crate) fn retire_controller(&self, id: &str, native_tag: &str) -> Result<()> {
        clear_native_scheme_handlers(native_tag);
        [
            crate::protocol::on_controller_removed(self, id, native_tag),
            crate::js_proxy::on_controller_removed(self, id, native_tag),
            self.on_controller_removed(id, native_tag),
        ]
        .into_iter()
        .find_map(Result::err)
        .map_or(Ok(()), Err)
    }

    pub(crate) fn set_print_state_handler(
        &self,
        callback: impl Fn(WebviewPrintStateEvent) + Send + Sync + 'static,
    ) -> Result<()> {
        let mut slot = self
            .print_state_handler
            .write()
            .map_err(|_| Error::from_reason("Failed to lock WebView print-state handler"))?;
        self.ensure_active()?;
        *slot = Some(Arc::new(callback));
        Ok(())
    }

    pub(crate) fn clear_print_state_handler(&self) -> Result<()> {
        let mut slot = self
            .print_state_handler
            .write()
            .map_err(|_| Error::from_reason("Failed to lock WebView print-state handler"))?;
        self.ensure_active()?;
        *slot = None;
        Ok(())
    }

    fn clear_print_state_handler_unchecked(&self) -> Result<()> {
        let mut slot = self
            .print_state_handler
            .write()
            .map_err(|_| Error::from_reason("Failed to lock WebView print-state handler"))?;
        *slot = None;
        Ok(())
    }

    pub(crate) fn dispatch_print_state(&self, event: WebviewPrintStateEvent) -> Result<()> {
        if self.is_retired() {
            return Ok(());
        }
        crate::callbacks::dispatch_print_state(self, event.clone())?;
        let handler = self
            .print_state_handler
            .read()
            .map_err(|_| Error::from_reason("Failed to lock WebView print-state handler"))?
            .clone();
        if let Some(handler) = handler {
            handler(event);
        }
        Ok(())
    }

    /// Clears live controller-generation state when the UI component detaches
    /// (`UiContextDestroyed`), retaining declarations for a later UI mount in the same session.
    pub(crate) fn clear_attached(&self) -> Result<()> {
        let mut first_error = None;
        let controller_res = self
            .controllers
            .write()
            .map_err(|_| Error::from_reason("Failed to clear WebView controller tag registry"))
            .map(|mut state| state.clear());
        for result in [
            controller_res,
            crate::protocol::clear_attached(self),
            crate::js_proxy::clear_attached(self),
        ] {
            if let Err(error) = result {
                first_error.get_or_insert(error);
            }
        }
        first_error.map_or(Ok(()), Err)
    }

    /// Clears every session-scoped WebView registry when the Ability session ends
    /// (`AbilityDestroyed`). Process-global ArkWeb scheme declarations (`WebviewProtocol::register`)
    /// are intentionally untouched.
    pub(crate) fn clear_all(&self) -> Result<()> {
        let mut first_error = self.clear_attached().err();
        if let Err(error) = self
            .callbacks
            .write()
            .map_err(|_| Error::from_reason("Failed to clear WebView callback registry"))
            .map(|mut map| map.clear())
        {
            first_error.get_or_insert(error);
        }
        if let Err(error) = crate::js_proxy::clear_all(self) {
            first_error.get_or_insert(error);
        }
        if let Err(error) = crate::protocol::clear_all(self) {
            first_error.get_or_insert(error);
        }
        if let Err(error) = self.clear_print_state_handler_unchecked() {
            first_error.get_or_insert(error);
        }
        self.native_events.clear();
        self.native_key_events.clear();
        first_error.map_or(Ok(()), Err)
    }
}

/// Drops the custom-protocol scheme handlers ArkWeb still holds for this controller generation.
pub(crate) fn clear_native_scheme_handlers(native_tag: &str) {
    #[cfg(not(test))]
    if let Err(error) = Web::new(native_tag.to_owned()).clear_scheme_handlers() {
        log::debug!("[webview] clearSchemeHandlers failed for {native_tag}: {error}");
    }
    #[cfg(test)]
    let _ = native_tag;
}

#[cfg(test)]
mod tests {
    use std::sync::{Arc, Mutex};

    use super::*;
    use crate::{callbacks::WebviewCallbacksBuilder, WebviewBridgePlugin};

    #[test]
    fn stale_controller_removal_cannot_clear_a_replacement_tag() {
        let mut state = ControllerState::default();
        state.attach("detail", "native-a", false);
        state.attach("detail", "native-b", true);
        assert!(!state.is_current("detail", "native-a"));
        assert!(state.is_current("detail", "native-b"));
        assert!(!state.remove("detail", "native-a"));
        assert_eq!(state.native_tag("detail").as_deref(), Some("native-b"));
        assert_eq!(state.incognito("detail"), Some(true));
        assert!(state.remove("detail", "native-b"));
        assert!(state.native_tag("detail").is_none());
        assert!(state.incognito("detail").is_none());

        state.attach("detail", "native-c", false);
        assert_eq!(state.incognito("detail"), Some(false));
        state.clear();
        assert!(state.native_tag("detail").is_none());
    }

    #[test]
    fn incognito_lookup_is_isolated_per_session_and_requires_attachment() {
        let session_a = WebviewSessionState::default();
        let session_b = WebviewSessionState::default();

        let error = session_a.incognito_for("missing").unwrap_err();
        assert!(error.reason.contains("no attached ArkWeb controller"));

        session_a
            .on_controller_attached("shared-id", "tag-a", true)
            .unwrap();
        assert!(session_a.incognito_for("shared-id").unwrap());
        assert!(session_b.incognito_for("shared-id").is_err());

        session_a
            .on_controller_removed("shared-id", "tag-a")
            .unwrap();
        assert!(session_a.incognito_for("shared-id").is_err());
    }

    #[test]
    fn print_state_dispatches_to_both_per_webview_and_session_handlers_and_clears() {
        let session = WebviewSessionState::default();
        let seen = Arc::new(Mutex::new(Vec::<String>::new()));

        let seen_webview = Arc::clone(&seen);
        WebviewCallbacksBuilder::new("doc")
            .on_print_state(move |ev| {
                seen_webview
                    .lock()
                    .unwrap()
                    .push(format!("view:{}:{}", ev.id, ev.state));
            })
            .build_in_session(&session)
            .unwrap();

        let seen_session = Arc::clone(&seen);
        session
            .set_print_state_handler(move |ev| {
                seen_session
                    .lock()
                    .unwrap()
                    .push(format!("session:{}:{}", ev.id, ev.state));
            })
            .unwrap();

        session
            .dispatch_print_state(WebviewPrintStateEvent {
                id: "doc".into(),
                state: "succeed".into(),
                error: None,
            })
            .unwrap();
        assert_eq!(
            *seen.lock().unwrap(),
            vec!["view:doc:succeed", "session:doc:succeed"]
        );

        session.clear_all().unwrap();
        session
            .dispatch_print_state(WebviewPrintStateEvent {
                id: "doc".into(),
                state: "cancel".into(),
                error: None,
            })
            .unwrap();
        assert_eq!(seen.lock().unwrap().len(), 2);
    }

    #[test]
    fn session_state_enforces_single_bridge_generation() {
        let plugin = WebviewBridgePlugin::new();
        let session_1 = plugin.session();
        assert!(session_1.bind_generation(0).is_err());
        assert!(session_1.bind_generation(41).is_ok());
        assert!(session_1.bind_generation(41).is_ok());
        assert!(session_1.bind_generation(42).is_err());

        session_1.mark_retired();
        assert!(session_1.bind_generation(41).is_err());
    }

    #[test]
    fn app_registration_helpers_reject_after_ability_destroyed_without_populating_replacement() {
        let app = OpenHarmonyApp::new();
        app.register_plugin(WebviewBridgePlugin::new()).unwrap();
        let plugin = app
            .registered_plugin::<WebviewBridgePlugin>()
            .unwrap()
            .unwrap();
        let before = plugin.session();

        app.dispatch_plugin_lifecycle(openharmony_ability::PluginLifecycleEvent::AbilityCreated {
            restored_state: String::new(),
        })
        .unwrap();
        app.dispatch_plugin_lifecycle(openharmony_ability::PluginLifecycleEvent::AbilityDestroyed)
            .unwrap();

        let replacement = plugin.session();
        assert!(before.is_retired());
        assert!(!Arc::ptr_eq(&before, &replacement));

        assert!(WebviewCallbacksBuilder::new("page")
            .on_navigation_request(|_| true)
            .build_for_app(&app)
            .is_err());
        assert!(crate::WebviewJavascriptProxyBuilder::new("page", "bridge")
            .add_method("ping", |_, _| {})
            .build_for_app(&app)
            .is_err());
        assert!(crate::bind_custom_protocol(&app, "page", "app", |_, _, _| None).is_err());
        assert!(crate::bind_custom_protocol_async(&app, "page", "app", |_, _, _, _| {}).is_err());

        assert!(
            !crate::callbacks::options_for(&replacement, "page")
                .unwrap()
                .navigation_intercept
        );
        assert_eq!(
            crate::js_proxy::remove_declarations(&replacement, "page").unwrap(),
            0
        );
        assert_eq!(
            crate::protocol::remove_declarations(&replacement, "page").unwrap(),
            0
        );
    }
}
