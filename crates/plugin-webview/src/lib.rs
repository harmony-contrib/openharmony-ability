//! WebView bridge plugin facade (`ohos.webview` and `ohos.webview-sync`).
//!
//! All requests, responses, and reverse platform callbacks cross the bridge as named N-API
//! values. Per-WebView controllers, callbacks, JavaScript proxies, custom-protocol handlers,
//! and print-state listeners are session-scoped on [`WebviewBridgePlugin`] and cleared on
//! session teardown; only process-global ArkWeb scheme declarations (`WebviewProtocol::register`)
//! live in a process-global static before `WebviewController.initializeWebEngine()`.

use std::sync::{Arc, RwLock};

pub use napi_ohos::Either;
use napi_ohos::{bindgen_prelude::Unknown, Env, Error, Result};
use openharmony_ability::{
    AsyncBridge, BridgeContextRequirement, BridgeMainThreadEvent, BridgePlugin,
    MainThreadSyncBridge, OpenHarmonyApp, PluginLifecycleEvent,
};

mod callbacks;
mod client;
mod contracts;
mod cookies;
mod events;
mod handle;
mod js_proxy;
mod native;
mod protocol;
mod session;
mod version;

pub use callbacks::WebviewCallbacksBuilder;
pub use client::{WebviewClient, WebviewExt};
pub use contracts::{
    NativeWebviewControllerEvent, WebviewAcknowledgement, WebviewAsyncScriptResponse,
    WebviewAudioMutedRequest, WebviewAudioStateEvent, WebviewBooleanResponse,
    WebviewCallbackOptions, WebviewCaptureResponse, WebviewControllerEvent,
    WebviewControllerRequest, WebviewCookie, WebviewCookiesResponse, WebviewCreateRequest,
    WebviewCreateResponse, WebviewDefaultStoreRequest, WebviewDocumentOptionsRequest,
    WebviewDownloadEndEvent, WebviewDownloadStartRequest, WebviewDownloadStartResponse,
    WebviewDragEvent, WebviewDropEvent, WebviewEngineLifecycleEvent,
    WebviewEngineLifecycleResponse, WebviewEventAcknowledgement, WebviewFullScreenChangeEvent,
    WebviewHttpAuthRequestEvent, WebviewHttpsInterceptRequest, WebviewHttpsInterceptResponse,
    WebviewInitializationScript, WebviewLoadErrorEvent, WebviewNavigationRequest,
    WebviewNavigationResponse, WebviewNewWindowRequest, WebviewNewWindowResponse, WebviewPageEvent,
    WebviewPdfConfig, WebviewPermissionRequestEvent, WebviewPickColorResponse, WebviewPointerEvent,
    WebviewPointerEventsRequest, WebviewPrintRequest, WebviewPrintResponse, WebviewPrintStateEvent,
    WebviewRegion, WebviewRenderExitedEvent, WebviewResolveDownloadRequest,
    WebviewResolveHttpAuthRequest, WebviewResolvePermissionRequest, WebviewResolveSslErrorRequest,
    WebviewRestoreStateRequest, WebviewScaleChangeEvent, WebviewSchemeDeclaration,
    WebviewScriptRequest, WebviewScriptResponse, WebviewSetBoundsRequest, WebviewSslErrorEvent,
    WebviewStateResponse, WebviewStringResponse, WebviewStyle, WebviewSyncGetUrlRequest,
    WebviewSyncGetUrlResponse, WebviewTitleChangeEvent, WebviewUserAgentRequest,
    WebviewViewportRequest,
};
pub use cookies::{fetch_cookies_sync, WebviewDefaultStoreClient};
pub use handle::WebviewHandle;
pub use js_proxy::WebviewJavascriptProxyBuilder;
pub use native::{
    NativeWebviewEvent, NativeWebviewEvents, NativeWebviewKeyEvent, NativeWebviewKeyEvents,
    NativeWebviewSettings, WebviewNativeCreateRequest,
};
pub use protocol::{
    bind_custom_protocol, bind_custom_protocol_async, WebviewProtocol, WebviewProtocolOptions,
    WebviewProtocolRequest, WebviewProtocolResponder, WebviewProtocolResponse,
};
pub use version::arkweb_engine_version;

use session::WebviewSessionState;

/// Rust facade for the built-in `ohos.webview` plugin (async mode).
///
/// Owns the per-session [`WebviewSessionState`] for this module's Ability session.
/// On [`PluginLifecycleEvent::AbilityDestroyed`], the previous session state is marked
/// retired, cleared, and replaced with a fresh `Arc` so handles retained from a destroyed
/// Ability can never mutate or query the replacement session.
pub struct WebviewBridgePlugin {
    session: RwLock<Arc<WebviewSessionState>>,
}

impl Default for WebviewBridgePlugin {
    fn default() -> Self {
        Self {
            session: RwLock::new(Arc::new(WebviewSessionState::default())),
        }
    }
}

impl WebviewBridgePlugin {
    pub fn new() -> Self {
        Self::default()
    }

    pub(crate) fn session(&self) -> Arc<WebviewSessionState> {
        self.session
            .read()
            .unwrap_or_else(|poisoned| poisoned.into_inner())
            .clone()
    }
}

impl BridgePlugin for WebviewBridgePlugin {
    type Mode = AsyncBridge;

    const ID: &'static str = "ohos.webview";
    const REQUIRED_CONTEXTS: &'static [BridgeContextRequirement] =
        &[BridgeContextRequirement::UiContext];

    fn required_contexts_for_main_thread_event(
        &self,
        event_name: &str,
    ) -> &'static [BridgeContextRequirement] {
        events::required_contexts_for_event(event_name, Self::REQUIRED_CONTEXTS)
    }

    fn on_main_thread_event<'env>(
        &self,
        event: BridgeMainThreadEvent<'env>,
    ) -> Result<Unknown<'env>> {
        let session = self.session();
        events::dispatch_main_thread_event(&session, event)
    }

    fn on_lifecycle(&self, event: &PluginLifecycleEvent) -> Result<()> {
        match event {
            PluginLifecycleEvent::UiContextDestroyed => self.session().clear_attached()?,
            PluginLifecycleEvent::AbilityDestroyed => {
                let previous = {
                    let mut guard = self
                        .session
                        .write()
                        .unwrap_or_else(|poisoned| poisoned.into_inner());
                    guard.mark_retired();
                    std::mem::replace(&mut *guard, Arc::new(WebviewSessionState::default()))
                };
                previous.clear_all()?;
            }
            _ => {}
        }
        Ok(())
    }
}

/// `MainThreadSync` companion plugin for WebView reads that only ArkTS exposes synchronously.
///
/// Scoped to `UiContext` so live controller lookup resolves against this host module's own
/// component root (`WebviewSyncPlugin.ets`) without cross-module ID collisions.
pub struct WebviewSyncBridgePlugin;

impl BridgePlugin for WebviewSyncBridgePlugin {
    type Mode = MainThreadSyncBridge;

    const ID: &'static str = "ohos.webview-sync";
    const REQUIRED_CONTEXTS: &'static [BridgeContextRequirement] =
        &[BridgeContextRequirement::UiContext];
}

/// Synchronous WebView reads scoped to an N-API `Env` on the main thread.
pub trait WebviewSyncExt {
    /// Reads the live URL synchronously on the main thread.
    fn get_url_sync(&self, env: &Env, id: &str) -> Result<String>;
}

fn validate_webview_id(id: &str) -> Result<()> {
    if id.trim().is_empty() {
        return Err(Error::from_reason("webview id must be a non-empty string"));
    }
    Ok(())
}

impl WebviewSyncExt for OpenHarmonyApp {
    fn get_url_sync(&self, env: &Env, id: &str) -> Result<String> {
        validate_webview_id(id)?;
        self.with_main_thread_bridge(env, |bridge| {
            let response = bridge.call_sync::<
                WebviewSyncBridgePlugin,
                WebviewSyncGetUrlRequest,
                WebviewSyncGetUrlResponse,
            >(
                "get-url",
                WebviewSyncGetUrlRequest { id: id.to_string() },
            )?;
            Ok(response.url)
        })
    }
}

#[cfg(test)]
mod tests {
    use super::*;
    use openharmony_ability::{BridgeExecution, BridgeNapiType, BridgePluginMode};

    #[test]
    fn engine_events_are_ability_scoped_but_controller_events_require_ui() {
        let plugin = WebviewBridgePlugin::new();
        assert_eq!(
            plugin.required_contexts_for_main_thread_event(events::SEAL_ENGINE_SCHEMES_EVENT),
            &[BridgeContextRequirement::Ability]
        );
        assert_eq!(
            plugin.required_contexts_for_main_thread_event(events::BEFORE_ENGINE_INIT_EVENT),
            &[BridgeContextRequirement::Ability]
        );
        assert_eq!(
            plugin.required_contexts_for_main_thread_event(events::ENGINE_INITIALIZED_EVENT),
            &[BridgeContextRequirement::Ability]
        );
        assert_eq!(
            plugin.required_contexts_for_main_thread_event(events::CONTROLLER_ATTACHED_EVENT),
            &[BridgeContextRequirement::UiContext]
        );
        for event in [
            "native-node-ready",
            "native-controller-attached",
            "native-event",
        ] {
            assert_eq!(
                plugin.required_contexts_for_main_thread_event(event),
                &[BridgeContextRequirement::UiContext]
            );
        }
        for event in ["native-node-retiring", "native-controller-removed"] {
            assert!(plugin
                .required_contexts_for_main_thread_event(event)
                .is_empty());
        }
    }

    #[test]
    fn url_sync_plugin_uses_ui_context_and_aligned_named_napi_contracts() {
        assert_eq!(
            <<WebviewSyncBridgePlugin as BridgePlugin>::Mode as BridgePluginMode>::EXECUTION,
            BridgeExecution::MainThreadSync
        );
        assert_eq!(WebviewSyncBridgePlugin::ID, "ohos.webview-sync");
        assert_eq!(
            <WebviewSyncBridgePlugin as BridgePlugin>::REQUIRED_CONTEXTS,
            &[BridgeContextRequirement::UiContext]
        );
        assert_eq!(
            WebviewSyncGetUrlRequest::TYPE_NAME,
            "ohos.webview-sync.UrlGetRequest"
        );
        assert_eq!(
            WebviewSyncGetUrlResponse::TYPE_NAME,
            "ohos.webview-sync.UrlGetResponse"
        );
    }

    #[test]
    fn url_sync_rejects_an_empty_webview_id() {
        assert!(validate_webview_id("").is_err());
        assert!(validate_webview_id("   ").is_err());
        assert!(validate_webview_id("article").is_ok());
    }

    #[test]
    fn lifecycle_clears_attached_on_ui_destroy_and_all_on_ability_destroy() {
        let plugin = WebviewBridgePlugin::new();
        let session = plugin.session();

        WebviewCallbacksBuilder::new("page")
            .on_navigation_request(|_| true)
            .build_in_session(&session)
            .unwrap();
        session
            .on_controller_attached("page", "tag-1", true)
            .unwrap();
        assert_eq!(session.native_tag_for("page").unwrap(), "tag-1");

        plugin
            .on_lifecycle(&PluginLifecycleEvent::UiContextDestroyed)
            .unwrap();
        assert!(session.native_tag_for("page").is_err());
        // Declarations survive a UI re-mount within the same Ability session.
        assert!(
            callbacks::options_for(&session, "page")
                .unwrap()
                .navigation_intercept
        );

        plugin
            .on_lifecycle(&PluginLifecycleEvent::AbilityDestroyed)
            .unwrap();
        assert!(session.is_retired());
        assert!(callbacks::options_for(&session, "page").is_err());
        assert!(callbacks::remove(&session, "page").is_err());

        let replacement = plugin.session();
        assert!(!Arc::ptr_eq(&session, &replacement));
        assert!(!replacement.is_retired());
        assert!(
            !callbacks::options_for(&replacement, "page")
                .unwrap()
                .navigation_intercept
        );

        // Registering on the replacement session cannot be disrupted by the retired session.
        WebviewCallbacksBuilder::new("page")
            .on_navigation_request(|_| true)
            .build_in_session(&replacement)
            .unwrap();
        replacement
            .on_controller_attached("page", "tag-2", true)
            .unwrap();
        assert!(callbacks::remove(&session, "page").is_err());
        assert!(session.incognito_for("page").is_err());
        assert!(
            callbacks::options_for(&replacement, "page")
                .unwrap()
                .navigation_intercept
        );
        assert!(replacement.incognito_for("page").unwrap());
    }

    #[test]
    fn viewport_and_set_bounds_validate_geometry_without_sentinels() {
        let r = WebviewRegion {
            x: 0.0,
            y: 0.0,
            width: 100.0,
            height: 50.0,
        };
        let mut viewport = WebviewViewportRequest {
            id: "view".into(),
            frame: r.clone(),
            clip: r,
            input_regions: vec![],
        };
        assert!(viewport.validate().is_ok());
        viewport.frame.width = 0.0;
        assert!(viewport.validate().is_err());
        viewport.frame.width = 100.0;
        viewport.clip.x = f64::NAN;
        assert!(viewport.validate().is_err());
        viewport.clip.x = 0.0;
        viewport.input_regions = vec![viewport.clip.clone(); 257];
        assert!(viewport.validate().is_err());

        assert!(WebviewSetBoundsRequest {
            id: "view".into(),
            x: Some(-10.0),
            y: None,
            width: Some(320.0),
            height: None,
        }
        .validate()
        .is_ok());
        assert!(WebviewSetBoundsRequest {
            id: " ".into(),
            ..Default::default()
        }
        .validate()
        .is_err());
        assert!(WebviewSetBoundsRequest {
            id: "view".into(),
            x: Some(f64::NAN),
            ..Default::default()
        }
        .validate()
        .is_err());
        assert!(WebviewSetBoundsRequest {
            id: "view".into(),
            width: Some(-1.0),
            ..Default::default()
        }
        .validate()
        .is_err());
    }

    #[test]
    fn create_and_document_option_requests_validate_strictly() {
        let request = WebviewCreateRequest::new("webview")
            .parent_node(7)
            .transparent(true)
            .dom_storage_access(true)
            .incognito(true)
            .native_keyboard(true)
            .url("https://example.test");
        assert_eq!(request.id, "webview");
        assert_eq!(request.parent_handle, Some(7));
        assert_eq!(request.url.as_deref(), Some("https://example.test"));
        assert!(request.html.is_none());
        assert_eq!(request.transparent, Some(true));
        assert_eq!(request.incognito, Some(true));
        assert_eq!(request.native_keyboard, Some(true));
        assert!(request.validate().is_ok());

        let html_only = WebviewCreateRequest::new("window 2 / detail#1").html("<p>hi</p>");
        assert!(html_only.validate().is_ok());
        assert!(WebviewCreateRequest::new("v").validate().is_err());
        assert!(WebviewCreateRequest::new("v")
            .url("https://a.test")
            .html("<p/>")
            .validate()
            .is_err());

        assert_eq!(
            WebviewDocumentOptionsRequest::default()
                .for_controller("same")
                .unwrap()
                .id,
            "same"
        );
        assert!(WebviewDocumentOptionsRequest {
            id: "other".into(),
            ..Default::default()
        }
        .for_controller("same")
        .is_err());
    }

    #[test]
    fn webview_actions_have_stable_named_napi_contracts() {
        macro_rules! check {
            ($ty:ty, $suffix:literal) => {
                assert_eq!(<$ty>::TYPE_NAME, concat!("ohos.webview.", $suffix));
            };
        }
        check!(WebviewSetBoundsRequest, "SetBoundsRequest");
        check!(WebviewPointerEventsRequest, "PointerEventsRequest");
        check!(WebviewPointerEvent, "PointerEvent");
        check!(WebviewDocumentOptionsRequest, "DocumentOptionsRequest");
        check!(WebviewCreateRequest, "CreateRequest");
        check!(WebviewCreateResponse, "CreateResponse");
        check!(WebviewControllerRequest, "ControllerRequest");
        check!(WebviewAcknowledgement, "Acknowledgement");
        check!(WebviewScriptRequest, "ScriptRequest");
        check!(WebviewScriptResponse, "ScriptResponse");
        check!(WebviewStringResponse, "StringResponse");
        check!(WebviewBooleanResponse, "BooleanResponse");
        check!(WebviewEngineLifecycleEvent, "EngineLifecycleEvent");
        check!(WebviewSchemeDeclaration, "SchemeDeclaration");
        check!(WebviewEngineLifecycleResponse, "EngineLifecycleResponse");
        check!(WebviewControllerEvent, "ControllerEvent");
        check!(WebviewNavigationRequest, "NavigationRequest");
        check!(WebviewNavigationResponse, "NavigationResponse");
        check!(WebviewDownloadStartRequest, "DownloadStartRequest");
        check!(WebviewDownloadStartResponse, "DownloadStartResponse");
        check!(WebviewDownloadEndEvent, "DownloadEndEvent");
        check!(WebviewTitleChangeEvent, "TitleChangeEvent");
        check!(WebviewScaleChangeEvent, "ScaleChangeEvent");
        check!(WebviewFullScreenChangeEvent, "FullScreenChangeEvent");
        check!(WebviewEventAcknowledgement, "EventAcknowledgement");
        check!(WebviewPrintRequest, "PrintRequest");
        check!(WebviewPrintResponse, "PrintResponse");
        check!(WebviewPrintStateEvent, "PrintStateEvent");
        check!(WebviewCaptureResponse, "CaptureBytesResponse");
        check!(WebviewPickColorResponse, "PickColorResponse");
        check!(WebviewDefaultStoreRequest, "DefaultStoreRequest");
        check!(WebviewUserAgentRequest, "UserAgentRequest");
        check!(WebviewDragEvent, "DragEvent");
        check!(WebviewDropEvent, "DropEvent");
        check!(WebviewNewWindowRequest, "NewWindowRequest");
        check!(WebviewNewWindowResponse, "NewWindowResponse");
        check!(WebviewPageEvent, "PageEvent");
        check!(WebviewAsyncScriptResponse, "AsyncScriptResponse");
        check!(WebviewStateResponse, "StateBytesResponse");
        check!(WebviewRestoreStateRequest, "RestoreStateBytesRequest");
        check!(WebviewAudioMutedRequest, "AudioMutedRequest");
        check!(WebviewLoadErrorEvent, "LoadErrorEvent");
        check!(NativeWebviewKeyEvent, "NativeKeyEvent");
        check!(WebviewAudioStateEvent, "AudioStateEvent");
        check!(WebviewRenderExitedEvent, "RenderExitedEvent");
        check!(WebviewPermissionRequestEvent, "PermissionRequestEvent");
        check!(WebviewResolvePermissionRequest, "ResolvePermissionRequest");
        check!(WebviewHttpAuthRequestEvent, "HttpAuthRequestEvent");
        check!(WebviewResolveHttpAuthRequest, "ResolveHttpAuthRequest");
        check!(WebviewSslErrorEvent, "SslErrorBytesEvent");
        check!(WebviewResolveSslErrorRequest, "ResolveSslErrorRequest");
        check!(WebviewResolveDownloadRequest, "ResolveDownloadRequest");
        check!(WebviewCookiesResponse, "CookiesResponse");
        check!(WebviewNativeCreateRequest, "NativeCreateRequest");
        check!(NativeWebviewSettings, "NativeSettings");
        check!(NativeWebviewEvent, "NativeEvent");
        check!(NativeWebviewControllerEvent, "NativeControllerEvent");
        assert_eq!(
            WebviewSyncGetUrlRequest::TYPE_NAME,
            "ohos.webview-sync.UrlGetRequest"
        );
        assert_eq!(
            WebviewSyncGetUrlResponse::TYPE_NAME,
            "ohos.webview-sync.UrlGetResponse"
        );
    }
}
