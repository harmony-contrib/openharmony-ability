//! WebView plugin facade.
//!
//! The plugin is intentionally named-N-API-value/controller-ID based. Rust never keeps an ArkTS
//! `WebviewController` or `ObjectRef`; the ArkTS HAR mounts its own `FrameNode` into the session
//! root, or under a caller-provided `ohos.node` container handle.
//! Native-tree embedding uses Ability-owned attachment targets. Register native event
//! subscriptions before [`WebviewClient::create_native`]; the target ID also identifies
//! its lifetime, so replacing a retired WebView requires a new attachment.

use std::collections::BTreeMap;
use std::sync::OnceLock;

use crossbeam_channel::{unbounded, Receiver, Sender};
use napi_derive_ohos::napi;
use napi_ohos::{bindgen_prelude::Unknown, Env, Error, Result};
// Re-export Either so downstream crates (e.g. the webview consumer) can construct
// `WebviewStyle` fields without directly depending on `napi-ohos`.
pub use napi_ohos::Either;
use ohos_web_binding::Web;
use openharmony_ability::{
    get_main_thread_env, impl_bridge_napi_type, AsyncBridge, BridgeCallOptions,
    BridgeContextRequirement, BridgeMainThreadEvent, BridgeNapiType, BridgePlugin, BridgeRuntime,
    MainThreadSyncBridge, NativeAttachment, OpenHarmonyApp, PluginLifecycleEvent,
};

mod callbacks;
pub mod controller;
mod js_proxy;
mod native;
mod native_routes;
mod protocol;

pub use callbacks::WebviewCallbacksBuilder;
pub use js_proxy::WebviewJavascriptProxyBuilder;
pub use native::{
    NativeWebviewEvent, NativeWebviewEvents, NativeWebviewKeyEvent, NativeWebviewKeyEvents,
    NativeWebviewSettings,
};
pub use protocol::{
    bind_custom_protocol, bind_custom_protocol_async, WebviewProtocol, WebviewProtocolOptions,
    WebviewProtocolRequest, WebviewProtocolResponder, WebviewProtocolResponse,
};

const BEFORE_ENGINE_INIT_EVENT: &str = "before-engine-init";
const SEAL_ENGINE_SCHEMES_EVENT: &str = "seal-engine-schemes";
const ENGINE_INITIALIZED_EVENT: &str = "engine-initialized";
const CONTROLLER_ATTACHED_EVENT: &str = "controller-attached";

/// Rust facade marker for the built-in `ohos.webview` plugin (async mode).
#[derive(Default)]
pub struct WebviewBridgePlugin {
    native_events: std::sync::Arc<native_routes::NativeEvents<NativeWebviewEvent>>,
    native_key_events: std::sync::Arc<native_routes::NativeEvents<NativeWebviewKeyEvent>>,
}

impl WebviewBridgePlugin {
    pub fn new() -> Self {
        Self::default()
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
        match event_name {
            "native-node-retiring" | "native-controller-removed" => &[],
            SEAL_ENGINE_SCHEMES_EVENT | BEFORE_ENGINE_INIT_EVENT | ENGINE_INITIALIZED_EVENT => {
                &[BridgeContextRequirement::Ability]
            }
            _ => Self::REQUIRED_CONTEXTS,
        }
    }

    fn on_main_thread_event<'env>(
        &self,
        event: BridgeMainThreadEvent<'env>,
    ) -> Result<Unknown<'env>> {
        // Routing only - the per-family handling lives in the associated
        // helpers below so this function stays inside the cyclomatic
        // complexity budget (the inline version carried 48 try operators on
        // top of its match arms). Arm grouping mirrors the helper families;
        // every event name keeps its original handler semantics and order.
        match event.name() {
            SEAL_ENGINE_SCHEMES_EVENT | BEFORE_ENGINE_INIT_EVENT | ENGINE_INITIALIZED_EVENT => {
                Self::on_engine_lifecycle_event(&event)
            }
            CONTROLLER_ATTACHED_EVENT | "controller-removed" => Self::on_controller_event(&event),
            "navigation-request" | "new-window-request" | "download-start" | "https-intercept" => {
                Self::on_callback_decision_event(&event)
            }
            "drag-enter" | "drag-over" | "drag-drop" | "drag-leave" | "page-begin" | "page-end"
            | "download-end" | "title-change" | "print-state" | "scale-change"
            | "fullscreen-change" => Self::on_callback_ack_event(&event),
            "native-node-ready"
            | "native-node-retiring"
            | "native-event"
            | "native-controller-attached"
            | "native-controller-removed" => self.on_native_tree_event(&event),
            _ => Err(unsupported_main_thread_event(&event)),
        }
    }

    fn on_lifecycle(&self, event: &PluginLifecycleEvent) -> Result<()> {
        // The attached controller/protocol/js-proxy state belongs to the primary window's
        // XComponent webview. A spawned UIAbility instance teardown must not clear it
        // (multi-uiability-windows R11); single-instance events all carry window_id 0,
        // so this gate never changes existing behavior.
        if matches!(
            event,
            PluginLifecycleEvent::UiContextDestroyed { window_id: 0, .. }
                | PluginLifecycleEvent::AbilityDestroyed { window_id: 0 }
        ) {
            clear_attached_webview_state()?;
        }
        Ok(())
    }
}

impl WebviewBridgePlugin {
    /// Engine lifecycle family (seal schemes / before-engine-init /
    /// engine-initialized). Arms extracted verbatim from
    /// `on_main_thread_event`'s original match; the trailing wildcard
    /// mirrors the dispatcher and is unreachable through it.
    fn on_engine_lifecycle_event<'env>(
        event: &BridgeMainThreadEvent<'env>,
    ) -> Result<Unknown<'env>> {
        match event.name() {
            SEAL_ENGINE_SCHEMES_EVENT => {
                let lifecycle = event.decode::<WebviewEngineLifecycleEvent>()?;
                expect_engine_phase(&lifecycle, SEAL_ENGINE_SCHEMES_EVENT)?;
                WebviewProtocol::seal_before_engine_init()?;
                event.respond(engine_lifecycle_response()?)
            }
            BEFORE_ENGINE_INIT_EVENT => {
                let lifecycle = event.decode::<WebviewEngineLifecycleEvent>()?;
                expect_engine_phase(&lifecycle, BEFORE_ENGINE_INIT_EVENT)?;
                WebviewProtocol::validate_process_schemes(&engine_scheme_pairs(&lifecycle))?;
                WebviewProtocol::flush_before_engine_init()?;
                event.respond(engine_lifecycle_response()?)
            }
            ENGINE_INITIALIZED_EVENT => {
                let lifecycle = event.decode::<WebviewEngineLifecycleEvent>()?;
                expect_engine_phase(&lifecycle, ENGINE_INITIALIZED_EVENT)?;
                WebviewProtocol::mark_engine_initialized(&engine_scheme_pairs(&lifecycle))?;
                event.respond(engine_lifecycle_response()?)
            }
            _ => Err(unsupported_main_thread_event(event)),
        }
    }

    /// Native tree family (node ready/retiring, native-event fan-out,
    /// native controller attach/remove). Unlike the stateless extracted
    /// families this one takes `&self`: the native-event arm dispatches
    /// through the plugin's `native_events` router. Arms carried verbatim
    /// from his inline `on_main_thread_event`; the trailing wildcard
    /// mirrors the dispatcher and is unreachable through it.
    fn on_native_tree_event<'env>(
        &self,
        event: &BridgeMainThreadEvent<'env>,
    ) -> Result<Unknown<'env>> {
        match event.name() {
            "native-node-ready" => {
                event
                    .decode::<openharmony_ability::NativeNodeReady>()?
                    .attach(event)?;
                event.respond(openharmony_ability::NodeAcknowledgement { accepted: true })
            }
            "native-node-retiring" => {
                let receipt = event.decode::<openharmony_ability::NativeNodeRetiring>()?;
                NativeAttachment::retire(receipt.target_id)?;
                event.respond(openharmony_ability::NodeAcknowledgement { accepted: true })
            }
            "native-event" => {
                let notification = event.decode::<NativeWebviewEvent>()?;
                NativeAttachment::dispatch(notification.target_id, || {
                    self.native_events
                        .dispatch(notification.target_id, notification)
                })?;
                event.respond(WebviewEventAcknowledgement { accepted: true })
            }
            "native-key-event" => {
                let notification = event.decode::<NativeWebviewKeyEvent>()?;
                if controller::is_current(&notification.id, &notification.native_tag)? {
                    if notification.target_id != 0 {
                        let target_id = notification.target_id;
                        let dispatched = notification.clone();
                        NativeAttachment::dispatch(target_id, || {
                            self.native_key_events.dispatch(target_id, dispatched)
                        })?;
                    }
                    callbacks::dispatch_key_event(notification)?;
                }
                event.respond(WebviewEventAcknowledgement { accepted: true })
            }
            "native-controller-attached" | "native-controller-removed" => {
                let receipt = event.decode::<NativeWebviewControllerEvent>()?;
                let (id, tag) = controller_identity(WebviewControllerEvent {
                    id: receipt.id,
                    native_tag: receipt.native_tag,
                })?;
                NativeAttachment::dispatch(receipt.target_id, || {
                    if event.name() == "native-controller-attached" {
                        controller::on_attached(&id, &tag)?;
                        protocol::on_controller_attached(&id, &tag)?;
                        js_proxy::on_controller_attached(&id, &tag)
                    } else {
                        retire_controller(&id, &tag)
                    }
                })??;
                event.respond(WebviewEventAcknowledgement { accepted: true })
            }
            _ => Err(unsupported_main_thread_event(event)),
        }
    }

    /// Controller attach/remove family. Arms extracted verbatim from
    /// `on_main_thread_event`'s original match; the trailing wildcard
    /// mirrors the dispatcher and is unreachable through it.
    fn on_controller_event<'env>(event: &BridgeMainThreadEvent<'env>) -> Result<Unknown<'env>> {
        match event.name() {
            CONTROLLER_ATTACHED_EVENT => {
                let controller = event.decode::<WebviewControllerEvent>()?;
                let (webview_id, native_tag) = controller_identity(controller)?;
                controller::on_attached(&webview_id, &native_tag)?;
                // Both registries own Rust closures only. Flush them on the scoped main-thread
                // event after ArkWeb has created its BrowserContext and before ArkTS begins the
                // first navigation.
                protocol::on_controller_attached(&webview_id, &native_tag)?;
                js_proxy::on_controller_attached(&webview_id, &native_tag)?;
                event.respond(WebviewEventAcknowledgement { accepted: true })
            }
            "controller-removed" => {
                let controller = event.decode::<WebviewControllerEvent>()?;
                let (webview_id, native_tag) = controller_identity(controller)?;
                protocol::on_controller_removed(&webview_id, &native_tag)?;
                js_proxy::on_controller_removed(&webview_id, &native_tag)?;
                controller::on_removed(&webview_id, &native_tag)?;
                event.respond(WebviewEventAcknowledgement { accepted: true })
            }
            _ => Err(unsupported_main_thread_event(event)),
        }
    }

    /// Decision-returning callback family (the bridge replies with the
    /// callback's decision instead of a plain acknowledgement). Arms
    /// extracted verbatim from `on_main_thread_event`'s original match;
    /// the trailing wildcard mirrors the dispatcher and is unreachable
    /// through it.
    fn on_callback_decision_event<'env>(
        event: &BridgeMainThreadEvent<'env>,
    ) -> Result<Unknown<'env>> {
        match event.name() {
            "navigation-request" => {
                let request = event.decode::<WebviewNavigationRequest>()?;
                event.respond(callbacks::navigation_decision(request)?)
            }
            "new-window-request" => {
                let request = event.decode::<WebviewNewWindowRequest>()?;
                event.respond(callbacks::new_window_decision(request)?)
            }
            "pointer-down" => {
                let pointer = event.decode::<WebviewPointerEvent>()?;
                callbacks::dispatch_pointer_down(pointer)?;
                event.respond(WebviewEventAcknowledgement { accepted: true })
            }
            "page-begin" => {
                let page_event = event.decode::<WebviewPageEvent>()?;
                callbacks::dispatch_page_begin(page_event)?;
                event.respond(WebviewEventAcknowledgement { accepted: true })
            }
            "page-end" => {
                let page_event = event.decode::<WebviewPageEvent>()?;
                callbacks::dispatch_page_end(page_event)?;
                event.respond(WebviewEventAcknowledgement { accepted: true })
            }
            "download-start" => {
                let request = event.decode::<WebviewDownloadStartRequest>()?;
                event.respond(callbacks::download_start_decision(request)?)
            }
            "https-intercept" => {
                let request = event.decode::<WebviewHttpsInterceptRequest>()?;
                log::debug!(
                    "[bridge https-intercept] received: id={} native_tag={} url={}",
                    request.id,
                    request.native_tag,
                    request.url
                );
                let result = callbacks::https_intercept_decision(request)?;
                log::debug!(
                    "[bridge https-intercept] decision: handled={} status={}",
                    result.handled,
                    result.status
                );
                event.respond(result)
            }
            _ => Err(unsupported_main_thread_event(event)),
        }
    }

    /// Acknowledgement callback family (dispatch + ack reply). Arms
    /// the trailing wildcard mirrors the dispatcher and is unreachable
    /// through it.
    fn on_callback_ack_event<'env>(event: &BridgeMainThreadEvent<'env>) -> Result<Unknown<'env>> {
        match event.name() {
            "drag-enter" => {
                let drag_event = event.decode::<WebviewDragEvent>()?;
                callbacks::dispatch_drag_enter(drag_event)?;
                event.respond(WebviewEventAcknowledgement { accepted: true })
            }
            "drag-over" => {
                let drag_event = event.decode::<WebviewDragEvent>()?;
                callbacks::dispatch_drag_over(drag_event)?;
                event.respond(WebviewEventAcknowledgement { accepted: true })
            }
            "drag-drop" => {
                let drop_event = event.decode::<WebviewDropEvent>()?;
                callbacks::dispatch_drag_drop(drop_event)?;
                event.respond(WebviewEventAcknowledgement { accepted: true })
            }
            "drag-leave" => {
                let drag_event = event.decode::<WebviewDragEvent>()?;
                callbacks::dispatch_drag_leave(drag_event)?;
                event.respond(WebviewEventAcknowledgement { accepted: true })
            }
            "page-begin" => {
                let page_event = event.decode::<WebviewPageEvent>()?;
                callbacks::dispatch_page_begin(page_event)?;
                event.respond(WebviewEventAcknowledgement { accepted: true })
            }
            "page-end" => {
                let page_event = event.decode::<WebviewPageEvent>()?;
                callbacks::dispatch_page_end(page_event)?;
                event.respond(WebviewEventAcknowledgement { accepted: true })
            }
            "download-end" => {
                let notification = event.decode::<WebviewDownloadEndEvent>()?;
                callbacks::dispatch_download_end(notification)?;
                event.respond(WebviewEventAcknowledgement { accepted: true })
            }
            "title-change" => {
                let notification = event.decode::<WebviewTitleChangeEvent>()?;
                callbacks::dispatch_title_change(notification)?;
                event.respond(WebviewEventAcknowledgement { accepted: true })
            }
            "scale-change" => {
                let notification = event.decode::<WebviewScaleChangeEvent>()?;
                callbacks::dispatch_scale_change(notification)?;
                event.respond(WebviewEventAcknowledgement { accepted: true })
            }
            "fullscreen-change" => {
                let notification = event.decode::<WebviewFullScreenChangeEvent>()?;
                callbacks::dispatch_fullscreen_change(notification)?;
                event.respond(WebviewEventAcknowledgement { accepted: true })
            }
            "print-state" => {
                // Fire-and-forget: non-blocking unbounded send; the consumer polls on a
                // worker thread (never recv on the main thread - deadlock precedent).
                let notification = event.decode::<WebviewPrintStateEvent>()?;
                let _ = print_state_channel().0.send(notification);
                event.respond(WebviewEventAcknowledgement { accepted: true })
            }
            "audio-state-changed" => {
                let notification = event.decode::<WebviewAudioStateEvent>()?;
                callbacks::dispatch_audio_state(notification)?;
                event.respond(WebviewEventAcknowledgement { accepted: true })
            }
            "window-exit" => {
                let notification = event.decode::<WebviewControllerEvent>()?;
                callbacks::dispatch_window_exit(notification)?;
                event.respond(WebviewEventAcknowledgement { accepted: true })
            }
            "render-exited" => {
                let notification = event.decode::<WebviewRenderExitedEvent>()?;
                callbacks::dispatch_render_exited(notification)?;
                event.respond(WebviewEventAcknowledgement { accepted: true })
            }
            "permission-request" => {
                let notification = event.decode::<WebviewPermissionRequestEvent>()?;
                callbacks::dispatch_permission_request(notification)?;
                event.respond(WebviewEventAcknowledgement { accepted: true })
            }
            "http-auth-request" => {
                let notification = event.decode::<WebviewHttpAuthRequestEvent>()?;
                callbacks::dispatch_http_auth_request(notification)?;
                event.respond(WebviewEventAcknowledgement { accepted: true })
            }
            "ssl-error" => {
                let notification = event.decode::<WebviewSslErrorEvent>()?;
                callbacks::dispatch_ssl_error(notification)?;
                event.respond(WebviewEventAcknowledgement { accepted: true })
            }
            "load-error" => {
                let notification = event.decode::<WebviewLoadErrorEvent>()?;
                callbacks::dispatch_load_error(notification)?;
                event.respond(WebviewEventAcknowledgement { accepted: true })
            }
            _ => Err(unsupported_main_thread_event(event)),
        }
    }
}

fn unsupported_main_thread_event(event: &BridgeMainThreadEvent<'_>) -> Error {
    Error::from_reason(format!(
        "Unsupported ohos.webview main-thread event '{}'",
        event.name()
    ))
}

fn clear_attached_webview_state() -> Result<()> {
    let mut first_error = None;
    for result in [
        controller::clear_attached(),
        protocol::clear_attached(),
        js_proxy::clear_attached(),
    ] {
        if let Err(error) = result {
            if first_error.is_none() {
                first_error = Some(error);
            }
        }
    }
    first_error.map_or(Ok(()), Err)
}

fn retire_controller(id: &str, native_tag: &str) -> Result<()> {
    [
        protocol::on_controller_removed(id, native_tag),
        js_proxy::on_controller_removed(id, native_tag),
        controller::on_removed(id, native_tag),
    ]
    .into_iter()
    .find_map(Result::err)
    .map_or(Ok(()), Err)
}

fn expect_engine_phase(event: &WebviewEngineLifecycleEvent, expected: &str) -> Result<()> {
    if event.phase == expected {
        Ok(())
    } else {
        Err(Error::from_reason(format!(
            "Invalid WebView engine lifecycle phase '{}', expected '{expected}'",
            event.phase
        )))
    }
}

fn engine_scheme_pairs(event: &WebviewEngineLifecycleEvent) -> Vec<(String, u32)> {
    event
        .schemes
        .iter()
        .map(|declaration| (declaration.scheme.clone(), declaration.options))
        .collect()
}

fn engine_lifecycle_response() -> Result<WebviewEngineLifecycleResponse> {
    Ok(WebviewEngineLifecycleResponse {
        accepted: true,
        schemes: WebviewProtocol::declared_schemes()?
            .into_iter()
            .map(|(scheme, options)| WebviewSchemeDeclaration { scheme, options })
            .collect(),
    })
}

fn controller_identity(event: WebviewControllerEvent) -> Result<(String, String)> {
    if event.id.trim().is_empty() {
        return Err(Error::from_reason(
            "WebView controller event id must not be empty",
        ));
    }
    if event.native_tag.trim().is_empty() {
        return Err(Error::from_reason(
            "WebView controller event nativeTag must not be empty",
        ));
    }
    Ok((event.id, event.native_tag))
}

#[napi(object)]
#[derive(Clone, Debug, Default)]
/// Layout and appearance options for one WebView surface.
pub struct WebviewStyle {
    /// Optional x position. Numbers are vp, strings are ArkUI length expressions (e.g. "10%").
    pub x: Option<Either<f64, String>>,
    /// Optional y position. Numbers are vp, strings are ArkUI length expressions (e.g. "70%").
    pub y: Option<Either<f64, String>>,
    /// Optional width override. Defaults to the full container size; numbers are vp, strings are
    /// ArkUI length expressions (for example "30%").
    pub width: Option<Either<f64, String>>,
    /// Optional height override. Defaults to the full container size; numbers are vp, strings are
    /// ArkUI length expressions. Combined with `y` (for example y = "70%", height = "30%") a
    /// WebView can be rendered in a corner or along one edge instead of full-screen.
    pub height: Option<Either<f64, String>>,
    /// Optional initial visibility of the Web component.
    pub visible: Option<bool>,
    /// Optional background color (CSS color string, e.g. `#RRGGBB`).
    pub background_color: Option<String>,
    /// Run the Web component in incognito mode (`WebOptions.incognitoMode`,
    /// @since 11; @since 18 crossplatform/atomicservice): cookies/records/geolocation
    /// permissions stay out of persistent storage. Absent (or
    /// false) keeps the default non-incognito behavior byte-identical to the previous wire.
    pub incognito: Option<bool>,
}

/// Engine lifecycle signal delivered directly from the ArkTS WebView host.
#[napi(object)]
#[derive(Clone, Debug)]
pub struct WebviewEngineLifecycleEvent {
    /// Lifecycle phase name (`"engine-started"` or `"engine-sealed"`).
    pub phase: String,
    /// Process-global scheme set sealed before ArkWeb initialization. A module activated after
    /// the engine started may join only when every local declaration already exists in this set
    /// with identical options.
    pub schemes: Vec<WebviewSchemeDeclaration>,
}

impl_bridge_napi_type!(
    WebviewEngineLifecycleEvent,
    "ohos.webview.EngineLifecycleEvent"
);

#[napi(object)]
#[derive(Clone, Debug)]
/// One custom-scheme declaration registered with the ArkWeb engine.
pub struct WebviewSchemeDeclaration {
    /// Scheme name (the `<protocol>` of `https://<protocol>.localhost`).
    pub scheme: String,
    /// Raw OHOS `WebSchemeOption` flag bits (`isSupportFetch`, ...).
    pub options: u32,
}

impl_bridge_napi_type!(WebviewSchemeDeclaration, "ohos.webview.SchemeDeclaration");

#[napi(object)]
#[derive(Clone, Debug)]
/// Acknowledgement for the engine-lifecycle handshake: whether a late module
/// may join the already-initialized engine, plus the live scheme set.
pub struct WebviewEngineLifecycleResponse {
    /// `true` when the module's scheme declarations were accepted.
    pub accepted: bool,
    /// The engine's process-global scheme set at the time of the handshake.
    pub schemes: Vec<WebviewSchemeDeclaration>,
}

impl_bridge_napi_type!(
    WebviewEngineLifecycleResponse,
    "ohos.webview.EngineLifecycleResponse"
);

/// Controller lifecycle signal delivered directly from the ArkTS WebView host.
#[napi(object)]
#[derive(Clone, Debug)]
pub struct WebviewControllerEvent {
    /// Module-local WebView id that the event belongs to.
    pub id: String,
    /// Process-unique ArkWeb controller tag generated by the ArkTS host. The public WebView ID
    /// remains module-local and is never used as a process-global platform key.
    pub native_tag: String,
}

impl_bridge_napi_type!(WebviewControllerEvent, "ohos.webview.ControllerEvent");

/// Installs or removes native controller declarations before navigation or target retirement.
#[napi(object)]
#[derive(Clone, Debug)]
pub struct NativeWebviewControllerEvent {
    pub id: String,
    pub target_id: u32,
    pub native_tag: String,
}
impl_bridge_napi_type!(
    NativeWebviewControllerEvent,
    "ohos.webview.NativeControllerEvent"
);

/// Event subscriptions derived from Rust callback declarations before a WebView is created.
///
/// This is transport state, not an ArkTS callback reference. The ArkTS host uses it only to bind
/// the corresponding ArkWeb delegate/event hooks for the new controller.
#[napi(object)]
#[derive(Clone, Debug, Default)]
pub struct WebviewCallbackOptions {
    /// An `onNavigationRequest`-style intercept callback is registered.
    pub navigation_intercept: bool,
    /// A download-start callback is registered.
    pub download_start: bool,
    /// A download-end callback is registered.
    pub download_end: bool,
    /// A title-change callback is registered.
    pub title_change: bool,
    /// A scale-change (`onScaleChange`) callback is registered.
    pub scale_change: bool,
    /// True when any drag callback (enter/over/drop/leave) is registered.
    pub drag_drop: bool,
    /// True when a new-window callback is registered.
    pub new_window: bool,
    /// True when a page-begin callback is registered.
    pub page_begin: bool,
    /// True when a page-end callback is registered.
    pub page_end: bool,
    pub load_error: bool,
    pub key_event: bool,
    pub audio_state: bool,
    pub window_exit: bool,
    pub render_exited: bool,
    pub permission_request: bool,
    pub http_auth_request: bool,
    pub ssl_error: bool,
    /// True when a fullscreen-change (`onFullScreenEnter`/`onFullScreenExit`) callback is registered.
    pub full_screen_change: bool,
}

/// A document-start script and the URL rules for pages where ArkWeb may inject it.
#[napi(object)]
#[derive(Clone, Debug)]
pub struct WebviewInitializationScript {
    /// JavaScript source injected at document start.
    pub script: String,
    /// URL match rules selecting the pages where ArkWeb may inject it.
    pub script_rules: Vec<String>,
}

#[napi(object)]
#[derive(Clone, Debug)]
/// Request to create one WebView bound to this module's component tree.
pub struct WebviewCreateRequest {
    /// Module-local WebView id (public facade key for later handle calls).
    pub id: String,
    /// Optional opaque container handle issued by the built-in `ohos.node` plugin. When provided,
    /// the ArkTS host appends the WebView FrameNode under that container instead of this native
    /// module's DefaultXComponent root.
    pub parent_handle: Option<u32>,
    /// OHOS window ID for sub-window webview mounting. When non-zero, the webview's FrameNode
    /// is mounted into the specified window's component root (from WindowManager) instead of
    /// this module's DefaultXComponent root.
    pub window_id: Option<i64>,
    /// Initial URL to load; `None` defers to a later `load-url`/`load-html`.
    pub url: Option<String>,
    /// Initial HTML document; mutually exclusive with `url`.
    pub html: Option<String>,
    /// Layout and appearance options (see [`WebviewStyle`]).
    pub style: WebviewStyle,
    /// Whether JavaScript executes in this WebView (defaults to enabled).
    pub javascript_enabled: Option<bool>,
    /// Whether remote debugging (devtools) is enabled for this WebView.
    pub devtools: Option<bool>,
    /// Enables ArkWeb DOM storage (localStorage/sessionStorage). ArkWeb disables it by
    /// default; when unset, DOM storage stays disabled, so callers opt in with `true`.
    pub dom_storage_access: Option<bool>,
    /// Custom user-agent string overriding the platform default.
    pub user_agent: Option<String>,
    /// Whether media autoplay is allowed without a user gesture.
    pub autoplay: Option<bool>,
    /// Document-start scripts injected into matching pages.
    pub initialization_scripts: Option<Vec<WebviewInitializationScript>>,
    /// Extra HTTP headers sent with the initial `url` request.
    pub headers: Option<BTreeMap<String, String>>,
    /// Restores the legacy creation-time transparent-background policy. An explicit style
    /// background color takes precedence.
    pub transparent: Option<bool>,
    /// Enable ArkWeb native clipboard (Ctrl+C/V/X/A/Z/Y). Defaults to true (ArkWeb default).
    /// false disables native clipboard so accelerator_matcher can intercept clipboard shortcuts.
    pub clipboard: Option<bool>,
    /// Zoom-hotkey policy (Ctrl+/-/0), keyboard ONLY. The Rust caller (wry's
    /// `zoom_hotkeys_enabled` attribute) always sends an explicit value,
    /// defaulting to FALSE — the ArkTS accelerator matcher then consumes the
    /// shortcuts before the page. `true` only makes the matcher stop blocking:
    /// Ctrl+=/- page zoom is ArkWeb-ENGINE-native (M27-08 device probe —
    /// Chromium ships those accelerators inside the web engine, which ArkWeb
    /// DOES include), so unblocked keys zoom the engine directly; Ctrl+0 has
    /// no native engine binding and reaches the page as a plain key event.
    /// This flag does NOT control gesture (pinch) or programmatic zoom:
    /// ArkWeb `zoomAccess` is pinned `true` at webview build (8e32424d, the
    /// 1125 M36-36/42/45 regression fix), so those are always enabled.
    /// See the ETS side (`isZoomHotkeysEnabled`) for the absent-field
    /// (map-miss) default.
    pub zoom_hotkeys: Option<bool>,
    /// Use a transparent Stack overlay to receive drag events (instead of binding directly on the
    /// Web component). Defaults to false. Use when ArkWeb drag events are unreliable.
    pub drag_drop_overlay: Option<bool>,
    /// Mounts the WebView into the component underlay root (behind the native XComponent surface)
    /// and reports hit-test exclusions to `DefaultXComponent`. Defaults to false (overlay).
    ///
    /// Visual alpha-blending and pointer hole-punching require a host module backed by a
    /// `TEXTURE`-mode XComponent (`ARKUI_NODE_XCOMPONENT_TEXTURE`, API 18+) that exports
    /// `setSurfaceResponseRegions` (for example `openharmony-ability-c` with
    /// `OHAbility_SetSurfaceTexture(true)`). Standard `SURFACE`-mode XComponents (including the
    /// current Rust `openharmony-ability` default) render opaquely over underlay content.
    pub underlay: Option<bool>,
    /// https-scheme protocols to intercept at create time. Seeds the ArkTS
    /// `httpsInterceptProtocols` Set before the first `loadUrl`, fixing the
    /// create-vs-register race that left the Set empty and caused `onInterceptRequest`
    /// to early-return null → ArkWeb fetched the consumer-registered custom protocol for real →
    /// `arkweb-error://webdata/` → `isSecureContext=false`. Late `register_https_intercept`
    /// remains as a runtime add path (Set.add is idempotent).
    pub https_intercept_protocol_list: Option<Vec<String>>,
    /// Enables ArkWeb ephemeral/incognito browsing mode (`incognitoMode: true`).
    pub incognito: Option<bool>,
    /// Uses ArkWeb's native keyboard input directly instead of MainPage's legacy
    /// pre-IME synthetic key shim. Custom hosts without MainPage's synthesizer
    /// should set this to `true`.
    pub native_keyboard: Option<bool>,
    #[doc(hidden)]
    pub event_options: WebviewCallbackOptions,
}

impl_bridge_napi_type!(WebviewCreateRequest, "ohos.webview.CreateRequest");

/// Creates a WebView under an Ability-owned native attachment target.
#[napi(object)]
#[derive(Clone, Debug)]
pub struct WebviewNativeCreateRequest {
    pub target_id: u32,
    pub webview: WebviewCreateRequest,
    pub settings: NativeWebviewSettings,
}
impl_bridge_napi_type!(
    WebviewNativeCreateRequest,
    "ohos.webview.NativeCreateRequest"
);

impl WebviewCreateRequest {
    /// Starts a create request with defaults for the given module-local id.
    pub fn new(id: impl Into<String>) -> Self {
        Self {
            id: id.into(),
            parent_handle: None,
            window_id: None,
            url: None,
            html: None,
            style: WebviewStyle::default(),
            javascript_enabled: None,
            devtools: None,
            dom_storage_access: None,
            user_agent: None,
            autoplay: None,
            initialization_scripts: None,
            headers: None,
            transparent: None,
            clipboard: None,
            zoom_hotkeys: None,
            drag_drop_overlay: None,
            underlay: None,
            https_intercept_protocol_list: None,
            incognito: None,
            native_keyboard: None,
            event_options: WebviewCallbackOptions::default(),
        }
    }

    /// Mounts the WebView into the underlay layer behind the native XComponent surface,
    /// allowing native UI transparent hole-punching and overlay composition when the host
    /// renders on a `TEXTURE`-mode XComponent and exports `setSurfaceResponseRegions`.
    pub fn underlay(mut self, underlay: bool) -> Self {
        self.underlay = Some(underlay);
        self
    }

    /// Mounts the WebView FrameNode under the given `ohos.node` container handle instead of the
    /// component root, so an RS-layer node tree can adopt WebViews as children.
    pub fn parent_node(mut self, handle: u32) -> Self {
        self.parent_handle = Some(handle);
        self
    }

    /// Sets the initial URL to load.
    pub fn url(mut self, url: impl Into<String>) -> Self {
        self.url = Some(url.into());
        self
    }

    /// Sets the initial HTML document instead of a URL.
    pub fn html(mut self, html: impl Into<String>) -> Self {
        self.html = Some(html.into());
        self
    }

    /// Sets the layout and appearance options.
    pub fn style(mut self, style: WebviewStyle) -> Self {
        self.style = style;
        self
    }

    /// Uses a transparent background when no explicit style background color was supplied.
    pub fn transparent(mut self, transparent: bool) -> Self {
        self.transparent = Some(transparent);
        self
    }

    /// Enables ArkWeb DOM storage (localStorage/sessionStorage).
    pub fn dom_storage_access(mut self, enabled: bool) -> Self {
        self.dom_storage_access = Some(enabled);
        self
    }

    pub fn incognito(mut self, incognito: bool) -> Self {
        self.incognito = Some(incognito);
        self
    }

    pub fn native_keyboard(mut self, enabled: bool) -> Self {
        self.native_keyboard = Some(enabled);
        self
    }

    /// Sets the document-start scripts and their URL match rules.
    pub fn initialization_scripts(
        mut self,
        scripts: impl IntoIterator<Item = WebviewInitializationScript>,
    ) -> Self {
        self.initialization_scripts = Some(scripts.into_iter().collect());
        self
    }

    fn validate(&self) -> Result<()> {
        if self.id.trim().is_empty() {
            return Err(Error::from_reason("WebView id must not be empty"));
        }
        if self.url.is_some() == self.html.is_some() {
            return Err(Error::from_reason(
                "WebView requires exactly one source: url or html",
            ));
        }
        Ok(())
    }
}

/// Request delivered synchronously when ArkWeb asks whether a navigation should be intercepted.
#[napi(object)]
#[derive(Clone, Debug)]
pub struct WebviewNavigationRequest {
    /// Module-local WebView id that triggered the navigation.
    pub id: String,
    /// Process-unique controller generation used to reject callbacks from a replaced WebView.
    pub native_tag: String,
    /// URL about to be loaded.
    pub url: String,
}

impl_bridge_napi_type!(WebviewNavigationRequest, "ohos.webview.NavigationRequest");

/// Synchronous navigation decision. A true value retains ArkWeb's existing intercept semantics.
#[napi(object)]
#[derive(Clone, Debug)]
pub struct WebviewNavigationResponse {
    /// `true` blocks the navigation (Rust takes over); `false` lets ArkWeb proceed.
    pub intercept: bool,
}

impl_bridge_napi_type!(WebviewNavigationResponse, "ohos.webview.NavigationResponse");

/// Request delivered synchronously before ArkWeb starts a download.
#[napi(object)]
#[derive(Clone, Debug)]
pub struct WebviewDownloadStartRequest {
    /// Module-local WebView id that triggered the download.
    pub id: String,
    /// Process-unique controller generation used to reject callbacks from a replaced WebView.
    pub native_tag: String,
    /// URL being downloaded.
    pub url: String,
    /// Suggested temporary destination path chosen by the system, when known.
    pub temp_path: Option<String>,
    pub suggested_name: Option<String>,
    pub download_id: Option<String>,
}

impl_bridge_napi_type!(
    WebviewDownloadStartRequest,
    "ohos.webview.DownloadStartRequest"
);

/// Immediate download admission and optional replacement destination.
#[napi(object)]
#[derive(Clone, Debug)]
pub struct WebviewDownloadStartResponse {
    /// `true` allows the download to proceed; `false` cancels it.
    pub allow: bool,
    /// Replacement destination path overriding the system suggestion.
    pub temp_path: Option<String>,
    pub defer_start: Option<bool>,
}

impl_bridge_napi_type!(
    WebviewDownloadStartResponse,
    "ohos.webview.DownloadStartResponse"
);

impl WebviewDownloadStartResponse {
    /// Builds an admitting response, optionally redirecting the destination.
    pub fn allow(temp_path: Option<String>) -> Self {
        Self {
            allow: true,
            temp_path,
            defer_start: None,
        }
    }

    /// Builds a cancelling response (the download never starts).
    pub fn cancel() -> Self {
        Self {
            allow: false,
            temp_path: None,
            defer_start: None,
        }
    }

    pub fn defer() -> Self {
        Self {
            allow: true,
            temp_path: None,
            defer_start: Some(true),
        }
    }
}

#[napi(object)]
#[derive(Clone, Debug)]
pub struct WebviewResolveDownloadRequest {
    pub id: String,
    pub download_id: String,
    pub allow: bool,
    pub path: Option<String>,
}

impl_bridge_napi_type!(
    WebviewResolveDownloadRequest,
    "ohos.webview.ResolveDownloadRequest"
);

// ── https-intercept ─────────────────────────────────────────────────────────────

/// Synchronous https intercept request delivered from ArkWeb `onInterceptRequest`.
///
/// When the request URL matches `https://<protocol>.localhost/<path>` and `<protocol>` is in the
/// WebView's live protocol set, ArkTS dispatches this event synchronously through
/// `context.invokeNativeSync`. The Rust handler must produce a response before the NAPI environment
/// is released, because `onInterceptRequest` is a synchronous ArkWeb callback.
#[napi(object)]
#[derive(Clone, Debug)]
pub struct WebviewHttpsInterceptRequest {
    /// Module-local WebView id that issued the intercepted request.
    pub id: String,
    /// Process-unique controller generation used to reject callbacks from a replaced WebView.
    pub native_tag: String,
    /// Full intercepted URL (`https://<protocol>.localhost/<path>` form).
    pub url: String,
    /// HTTP method of the intercepted request (e.g. "GET"/"POST"), captured by the ArkTS
    /// interceptor via `WebResourceRequest.getRequestMethod()`. Absent in payloads from
    /// older ArkTS plugins - consumers fall back to the current default (GET).
    pub method: Option<String>,
    /// Request header names captured by the ArkTS interceptor
    /// (`WebResourceRequest.getRequestHeader()`), same order as [`Self::header_values`].
    /// Parallel-array wire form (`Vec<String>` - the established `protocols` precedent;
    /// no nested-map wire exists in this crate). Absent in payloads from older ArkTS
    /// plugins - consumers fall back to no headers.
    pub header_names: Option<Vec<String>>,
    /// Request header values, same order as [`Self::header_names`].
    pub header_values: Option<Vec<String>>,
}

impl_bridge_napi_type!(
    WebviewHttpsInterceptRequest,
    "ohos.webview.HttpsInterceptRequest"
);

/// Synchronous https intercept response. `handled: false` lets ArkWeb fall through to its default
/// network stack; `handled: true` returns the embedded response to ArkWeb.
#[napi(object)]
#[derive(Clone, Debug)]
pub struct WebviewHttpsInterceptResponse {
    /// `true` returns the embedded response; `false` falls through to ArkWeb's
    /// default network stack.
    pub handled: bool,
    /// HTTP status code of the embedded response.
    pub status: u16,
    /// MIME type of the embedded response (travels outside `header_names`).
    pub mime_type: String,
    /// Raw response body bytes transported as `Uint8Array` across the NAPI boundary.
    pub body: Vec<u8>,
    /// #186 (fix-variant M1): response header names the protocol handler attached,
    /// same order as [`Self::header_values`] (parallel-array wire form - the
    /// established request-side precedent; no nested-map wire exists in this
    /// crate). Content-Type travels via [`Self::mime_type`] and is never
    /// duplicated here. `None` when the handler set no other headers - keeps the
    /// wire identical to the pre-M1 shape (D9 byte-identical default).
    pub header_names: Option<Vec<String>>,
    /// Response header values, same order as [`Self::header_names`].
    pub header_values: Option<Vec<String>>,
}

impl_bridge_napi_type!(
    WebviewHttpsInterceptResponse,
    "ohos.webview.HttpsInterceptResponse"
);

impl WebviewHttpsInterceptResponse {
    /// Returns the passthrough response: ArkWeb continues with its default network stack.
    pub fn passthrough() -> Self {
        Self {
            handled: false,
            status: 0,
            mime_type: String::new(),
            body: Vec::new(),
            header_names: None,
            header_values: None,
        }
    }
}

/// Outbound request that registers custom-protocol names for https interception on a WebView.
///
/// Rust (typically the webview consumer's `with_webview` hook) sends this async action so ArkTS merges the protocol
/// names into the WebView's live protocol set. Subsequent `onInterceptRequest` callbacks check this
/// set before dispatching through the bridge.
#[napi(object)]
#[derive(Clone, Debug)]
pub struct WebviewRegisterHttpsInterceptRequest {
    /// Module-local WebView id whose live protocol set is extended.
    pub id: String,
    /// Scheme names to merge into the WebView's live protocol set.
    pub protocols: Vec<String>,
}

impl_bridge_napi_type!(
    WebviewRegisterHttpsInterceptRequest,
    "ohos.webview.RegisterHttpsInterceptRequest"
);

/// Completion notification delivered directly through a named N-API callback.
#[napi(object)]
#[derive(Clone, Debug)]
pub struct WebviewDownloadEndEvent {
    /// Module-local WebView id that initiated the download.
    pub id: String,
    /// Process-unique controller generation used to reject callbacks from a replaced WebView.
    pub native_tag: String,
    /// URL that was downloaded.
    pub url: String,
    /// Final file path, when the download produced one.
    pub temp_path: Option<String>,
    /// `true` when the download completed successfully.
    pub success: bool,
}

/// Title-change notification delivered directly through a named N-API callback.
#[napi(object)]
#[derive(Clone, Debug)]
pub struct WebviewTitleChangeEvent {
    /// Module-local WebView id whose document title changed.
    pub id: String,
    /// Process-unique controller generation used to reject callbacks from a replaced WebView.
    pub native_tag: String,
    /// New document title.
    pub title: String,
}

/// Page-zoom notification delivered directly through a named N-API callback.
///
/// ArkWeb's `Web` component fires `onScaleChange` for every real zoom change
/// source (programmatic `zoom()`, pinch, engine-native Ctrl+=/- when the
/// `zoom_hotkeys` policy lets the keys through, and Ctrl+mouse-wheel — a
/// default ArkWeb zoom source; whether the wheel path fires this event on
/// the reference device is unverified) and exposes no getter, so this
/// event is the only way to observe the actual zoom level.
#[napi(object)]
#[derive(Clone, Debug)]
pub struct WebviewScaleChangeEvent {
    /// Module-local WebView id whose page zoom changed.
    pub id: String,
    /// Process-unique controller generation used to reject callbacks from a replaced WebView.
    pub native_tag: String,
    /// Scale before the change (percent units as reported by ArkWeb: 100 = 1×).
    pub old_scale: f64,
    /// Scale after the change (percent units as reported by ArkWeb: 100 = 1×).
    pub new_scale: f64,
}

/// Element-fullscreen notification delivered directly through a named N-API callback.
///
/// The page requested `requestFullscreen()` (ArkWeb `onFullScreenEnter`/
/// `onFullScreenExit`); the runtime uses it to drive window fullscreen with the
/// same automatic chain as the Windows backend
/// (`ContainsFullScreenElementChanged` → window set_fullscreen).
#[napi(object)]
#[derive(Clone, Debug)]
pub struct WebviewFullScreenChangeEvent {
    /// Module-local WebView id whose page entered/exited element fullscreen.
    pub id: String,
    /// Process-unique controller generation used to reject callbacks from a replaced WebView.
    pub native_tag: String,
    /// `true` on enter (ArkWeb `onFullScreenEnter`), `false` on exit
    /// (ArkWeb `onFullScreenExit`).
    pub entering: bool,
}

impl_bridge_napi_type!(WebviewDownloadEndEvent, "ohos.webview.DownloadEndEvent");
impl_bridge_napi_type!(WebviewTitleChangeEvent, "ohos.webview.TitleChangeEvent");
impl_bridge_napi_type!(WebviewScaleChangeEvent, "ohos.webview.ScaleChangeEvent");
impl_bridge_napi_type!(
    WebviewFullScreenChangeEvent,
    "ohos.webview.FullScreenChangeEvent"
);

#[napi(object)]
#[derive(Clone, Debug)]
pub struct WebviewLoadErrorEvent {
    pub id: String,
    pub native_tag: String,
    pub url: String,
    pub code: i32,
    pub description: String,
}
impl_bridge_napi_type!(WebviewLoadErrorEvent, "ohos.webview.LoadErrorEvent");

#[napi(object)]
#[derive(Clone, Debug)]
pub struct WebviewAudioStateEvent {
    pub id: String,
    pub native_tag: String,
    pub playing: bool,
}
impl_bridge_napi_type!(WebviewAudioStateEvent, "ohos.webview.AudioStateEvent");

#[napi(object)]
#[derive(Clone, Debug)]
pub struct WebviewRenderExitedEvent {
    pub id: String,
    pub native_tag: String,
    pub reason: String,
    pub reason_code: i32,
}
impl_bridge_napi_type!(WebviewRenderExitedEvent, "ohos.webview.RenderExitedEvent");

#[napi(object)]
#[derive(Clone, Debug)]
pub struct WebviewPermissionRequestEvent {
    pub id: String,
    pub native_tag: String,
    pub request_id: String,
    pub origin: String,
    pub resources: Vec<String>,
}
impl_bridge_napi_type!(
    WebviewPermissionRequestEvent,
    "ohos.webview.PermissionRequestEvent"
);

#[napi(object)]
#[derive(Clone, Debug)]
pub struct WebviewResolvePermissionRequest {
    pub id: String,
    pub request_id: String,
    pub allow: bool,
    pub resources: Vec<String>,
}
impl_bridge_napi_type!(
    WebviewResolvePermissionRequest,
    "ohos.webview.ResolvePermissionRequest"
);

#[napi(object)]
#[derive(Clone, Debug)]
pub struct WebviewHttpAuthRequestEvent {
    pub id: String,
    pub native_tag: String,
    pub request_id: String,
    pub host: String,
    pub realm: String,
}
impl_bridge_napi_type!(
    WebviewHttpAuthRequestEvent,
    "ohos.webview.HttpAuthRequestEvent"
);

#[napi(object)]
#[derive(Clone, Debug)]
pub struct WebviewResolveHttpAuthRequest {
    pub id: String,
    pub request_id: String,
    pub action: String,
    pub username: Option<String>,
    pub password: Option<String>,
}
impl_bridge_napi_type!(
    WebviewResolveHttpAuthRequest,
    "ohos.webview.ResolveHttpAuthRequest"
);

#[napi(object)]
#[derive(Clone, Debug)]
pub struct WebviewSslErrorEvent {
    pub id: String,
    pub native_tag: String,
    pub request_id: String,
    pub url: String,
    pub error_code: i32,
    pub error_name: String,
    pub is_main_frame: bool,
    pub cert_der_base64: Option<String>,
}
impl_bridge_napi_type!(WebviewSslErrorEvent, "ohos.webview.SslErrorEvent");

#[napi(object)]
#[derive(Clone, Debug)]
pub struct WebviewResolveSslErrorRequest {
    pub id: String,
    pub request_id: String,
    pub allow: bool,
}
impl_bridge_napi_type!(
    WebviewResolveSslErrorRequest,
    "ohos.webview.ResolveSslErrorRequest"
);

/// Response used by one-way named N-API notifications sent directly from ArkTS.
#[napi(object)]
#[derive(Clone, Debug)]
pub struct WebviewEventAcknowledgement {
    /// `true` when the Rust side accepted the one-way notification.
    pub accepted: bool,
}

impl_bridge_napi_type!(
    WebviewEventAcknowledgement,
    "ohos.webview.EventAcknowledgement"
);

/// Rectangle in logical vp units, relative to the WebView viewport.
#[napi(object)]
#[derive(Clone, Debug)]
pub struct WebviewRegion {
    pub x: f64,
    pub y: f64,
    pub width: f64,
    pub height: f64,
}
#[napi(object)]
#[derive(Clone, Debug)]
pub struct WebviewViewportRequest {
    pub id: String,
    pub frame: WebviewRegion,
    pub clip: WebviewRegion,
    /// Non-overlapping input regions after subtracting framework overlays.
    pub input_regions: Vec<WebviewRegion>,
}
impl_bridge_napi_type!(WebviewViewportRequest, "ohos.webview.ViewportRequest");
impl WebviewViewportRequest {
    fn validate(&self) -> Result<()> {
        let valid = |r: &WebviewRegion| {
            r.x.is_finite()
                && r.y.is_finite()
                && r.width.is_finite()
                && r.height.is_finite()
                && r.width >= 0.0
                && r.height >= 0.0
                && r.width <= 16384.0
                && r.height <= 16384.0
        };
        if self.id.trim().is_empty()
            || !valid(&self.frame)
            || self.frame.width == 0.0
            || self.frame.height == 0.0
            || !valid(&self.clip)
            || self.input_regions.len() > 256
            || !self.input_regions.iter().all(valid)
        {
            return Err(Error::from_reason("invalid WebView viewport"));
        }
        Ok(())
    }
}

/// A cookie copied from ArkWeb's cookie store (API 23+).
#[napi(object)]
#[derive(Clone, Debug)]
pub struct WebviewCookie {
    pub name: String,
    pub value: String,
    pub domain: String,
    pub path: String,
    pub secure: bool,
    pub http_only: bool,
    pub same_site: String,
    /// Unix milliseconds; absent for session cookies.
    pub expires: Option<f64>,
}
#[napi(object)]
#[derive(Clone, Debug)]
pub struct WebviewCookiesResponse {
    pub cookies: Vec<WebviewCookie>,
}
impl_bridge_napi_type!(WebviewCookiesResponse, "ohos.webview.CookiesResponse");

// ── create-pdf ──────────────────────────────────────────────────────────────────

/// Optional PDF generation configuration, mirroring `webview.PdfConfiguration`.
/// Every field is optional - when `None`, the ArkTS side falls back to its
/// defaults (A4 8.27×11.69in, zero margins, background printing on).
#[napi(object)]
#[derive(Clone, Debug, Default)]
pub struct WebviewPdfConfig {
    /// Page width in inches.
    pub width: Option<f64>,
    /// Page height in inches.
    pub height: Option<f64>,
    /// Top page margin in inches.
    pub margin_top: Option<f64>,
    /// Bottom page margin in inches.
    pub margin_bottom: Option<f64>,
    /// Left page margin in inches.
    pub margin_left: Option<f64>,
    /// Right page margin in inches.
    pub margin_right: Option<f64>,
    /// Page scale factor (e.g. 1.0).
    pub scale: Option<f64>,
    /// Whether to print background colors/images.
    pub should_print_background: Option<bool>,
}

/// Request to generate a PDF file from the current WebView page.
#[napi(object)]
#[derive(Clone, Debug)]
pub struct WebviewPrintRequest {
    /// Module-local WebView id whose page is printed.
    pub id: String,
    /// Target PDF file absolute path on the device filesystem.
    pub path: String,
    /// Optional PDF layout configuration. When absent the ArkTS side uses
    /// fixed A4 defaults; when present the provided values override per-field.
    pub pdf_config: Option<WebviewPdfConfig>,
}

impl_bridge_napi_type!(WebviewPrintRequest, "ohos.webview.PrintRequest");

/// Response for create-pdf. `success` indicates the PDF was written to `path`.
#[napi(object)]
#[derive(Clone, Debug)]
pub struct WebviewPrintResponse {
    /// `true` when the PDF was written to the requested path.
    pub success: bool,
}

impl_bridge_napi_type!(WebviewPrintResponse, "ohos.webview.PrintResponse");

// ── print-state ─────────────────────────────────────────────────────────────────

/// Terminal state of an OHOS system print job (PrintTask event).
///
/// Pushed from ArkTS `WebviewPlugin.ets` PrintTask `.on("succeed"|"fail"|"cancel"|"block")`
/// handlers through the `print-state` main-thread event. Decoded on the NAPI main thread and
/// forwarded through a process-wide crossbeam channel - never blocked on from the main
/// thread (the consumer polls on a worker thread, see `print_state_receiver`).
#[napi(object)]
#[derive(Clone, Debug)]
pub struct WebviewPrintStateEvent {
    /// The WebView id that initiated `printPdf` (correlation key for the consumer).
    pub id: String,
    /// One of: `"succeed"`, `"fail"`, `"cancel"`, `"block"`.
    pub state: String,
    /// Error message for `state == "fail"` (absent otherwise).
    pub error: Option<String>,
}

impl_bridge_napi_type!(WebviewPrintStateEvent, "ohos.webview.PrintStateEvent");

static PRINT_STATE_CHANNEL: OnceLock<(
    Sender<WebviewPrintStateEvent>,
    Receiver<WebviewPrintStateEvent>,
)> = OnceLock::new();

fn print_state_channel() -> &'static (
    Sender<WebviewPrintStateEvent>,
    Receiver<WebviewPrintStateEvent>,
) {
    PRINT_STATE_CHANNEL.get_or_init(unbounded)
}

/// Returns the process-wide receiver for OHOS print-job terminal-state events.
///
/// Each `printPdf` terminal state (`succeed`/`fail`/`cancel`/`block`) produces one event
/// carrying the originating WebView `id`. The receiver is `'static` and safe to poll on a
/// worker thread (do NOT `recv` on the NAPI main thread - that would deadlock). Consumer
/// pattern: spawn a thread, `while let Ok(event) = receiver.recv() { ... }`, then emit an
/// event to the embedding runtime via the app handle.
pub fn print_state_receiver() -> &'static Receiver<WebviewPrintStateEvent> {
    &print_state_channel().1
}

// ── web-page-snapshot ──────────────────────────────────────────────────────────

/// Request to capture a WebView snapshot (RGBA pixel data).
#[napi(object)]
#[derive(Clone, Debug)]
pub struct WebviewSnapshotRequest {
    /// Module-local WebView id to snapshot.
    pub id: String,
}

impl_bridge_napi_type!(WebviewSnapshotRequest, "ohos.webview.SnapshotRequest");

/// Response for web-page-snapshot. `rgba_len` is the byte count of the RGBA
/// pixel buffer (width * height * 4), verified without transferring the full buffer.
/// The full RGBA is NOT sent across the bridge for efficiency (1.9MB for 800×600).
#[napi(object)]
#[derive(Clone, Debug)]
pub struct WebviewSnapshotResponse {
    /// `true` when the snapshot was captured.
    pub success: bool,
    /// Snapshot width in px.
    pub width: u32,
    /// Snapshot height in px.
    pub height: u32,
    /// Byte count of the RGBA buffer (`width * height * 4`).
    pub rgba_len: u32,
}

impl_bridge_napi_type!(WebviewSnapshotResponse, "ohos.webview.SnapshotResponse");

// ── capture-webview / pick-color ────────────────────────────────────────────────

/// Response for `capture-webview`: the viewport snapshot (the on-screen area, not the
/// full scrollable page) encoded as a base64 PNG string plus its pixel dimensions.
/// base64 (not raw bytes) - a `Vec<u8>` in a napi object would
/// serialize as `Array<number>`, inflating a multi-hundred-KB PNG ~8x in memory.
/// Requests reuse [`WebviewControllerRequest`].
#[napi(object)]
#[derive(Clone, Debug)]
pub struct WebviewCaptureResponse {
    /// Viewport snapshot encoded as base64 PNG.
    pub png_base64: String,
    /// Image width in px.
    pub width: u32,
    /// Image height in px.
    pub height: u32,
}

impl_bridge_napi_type!(WebviewCaptureResponse, "ohos.webview.CaptureResponse");

/// Response for `pick-color`: the pixel at snapshot coordinates (x, y). The ArkTS side
/// reads a 1px region via `readPixels` (which always outputs BGRA_8888 bytes regardless
/// of the PixelMap format) and converts the channels to RGBA before crossing the bridge.
#[napi(object)]
#[derive(Clone, Debug)]
pub struct WebviewPickColorResponse {
    /// Red channel (0-255), converted from the BGRA read-out.
    pub r: u32,
    /// Green channel (0-255).
    pub g: u32,
    /// Blue channel (0-255).
    pub b: u32,
    /// Alpha channel (0-255).
    pub a: u32,
}

impl_bridge_napi_type!(WebviewPickColorResponse, "ohos.webview.PickColorResponse");

/// Process-default cookies are independent of a controller; named isolated stores
/// are not implied by this facade.
#[napi(object)]
#[derive(Clone, Debug, Default)]
pub struct WebviewDefaultStoreRequest {
    pub incognito: Option<bool>,
}
impl_bridge_napi_type!(
    WebviewDefaultStoreRequest,
    "ohos.webview.DefaultStoreRequest"
);
#[napi(object)]
#[derive(Clone, Debug)]
pub struct WebviewDefaultSetCookieRequest {
    pub url: String,
    pub value: String,
    pub incognito: Option<bool>,
}
impl_bridge_napi_type!(
    WebviewDefaultSetCookieRequest,
    "ohos.webview.DefaultSetCookieRequest"
);
#[derive(Clone)]
pub struct WebviewDefaultStoreClient {
    bridge: BridgeRuntime,
    incognito: bool,
}
impl WebviewDefaultStoreClient {
    pub fn new(app: &OpenHarmonyApp) -> Result<Self> {
        Ok(Self {
            bridge: app.bridge()?,
            incognito: false,
        })
    }

    /// Targets ArkWeb's incognito cookie and web-storage store when `true`.
    pub fn incognito(mut self, incognito: bool) -> Self {
        self.incognito = incognito;
        self
    }

    pub fn is_incognito(&self) -> bool {
        self.incognito
    }

    fn store_request(&self) -> WebviewDefaultStoreRequest {
        WebviewDefaultStoreRequest {
            incognito: self.incognito.then_some(true),
        }
    }

    pub async fn cookies(&self) -> Result<Vec<WebviewCookie>> {
        let response = self
            .bridge
            .call_async::<WebviewBridgePlugin, WebviewDefaultStoreRequest, WebviewCookiesResponse>(
                "default-cookies",
                self.store_request(),
                BridgeCallOptions::default(),
            )
            .await?;
        Ok(response.cookies)
    }

    pub async fn clear_cookies(&self) -> Result<bool> {
        let response = self
            .bridge
            .call_async::<WebviewBridgePlugin, WebviewDefaultStoreRequest, WebviewAcknowledgement>(
                "default-clear-cookies",
                self.store_request(),
                BridgeCallOptions::default(),
            )
            .await?;
        Ok(response.accepted)
    }

    /// Deletes the default resource cache in RAM and on disk (API 18+).
    /// Does not promise CacheStorage, service worker registrations or HSTS deletion.
    /// Rejects when targeting an incognito store because ArkWeb does not expose
    /// separate incognito resource cache deletion.
    pub async fn clear_resource_cache(&self) -> Result<bool> {
        if self.incognito {
            return Err(Error::from_reason(
                "Incognito resource cache deletion is not supported separately by ArkWeb",
            ));
        }
        let response = self
            .bridge
            .call_async::<WebviewBridgePlugin, WebviewDefaultStoreRequest, WebviewAcknowledgement>(
                "default-clear-resource-cache",
                self.store_request(),
                BridgeCallOptions::default(),
            )
            .await?;
        Ok(response.accepted)
    }

    /// Deletes JavaScript storage using WebStorage.deleteAllData(incognito).
    /// This is one platform-wide operation, not a selective per-storage-type mask.
    pub async fn clear_web_storage(&self) -> Result<bool> {
        let response = self
            .bridge
            .call_async::<WebviewBridgePlugin, WebviewDefaultStoreRequest, WebviewAcknowledgement>(
                "default-clear-web-storage",
                self.store_request(),
                BridgeCallOptions::default(),
            )
            .await?;
        Ok(response.accepted)
    }

    /// Deletes saved HTTP authentication credentials, without deleting cookies.
    /// Rejects when targeting an incognito store because ArkWeb does not expose
    /// separate incognito HTTP auth credential deletion.
    pub async fn clear_http_auth(&self) -> Result<bool> {
        if self.incognito {
            return Err(Error::from_reason(
                "Incognito HTTP auth deletion is not supported separately by ArkWeb",
            ));
        }
        let response = self
            .bridge
            .call_async::<WebviewBridgePlugin, WebviewDefaultStoreRequest, WebviewAcknowledgement>(
                "default-clear-http-auth",
                self.store_request(),
                BridgeCallOptions::default(),
            )
            .await?;
        Ok(response.accepted)
    }

    pub async fn set_cookie(&self, url: String, value: String) -> Result<bool> {
        if url.trim().is_empty()
            || url.chars().any(char::is_control)
            || value.chars().any(char::is_control)
        {
            return Err(Error::from_reason("Invalid default-store cookie"));
        }
        let response = self
            .bridge
            .call_async::<WebviewBridgePlugin, WebviewDefaultSetCookieRequest, WebviewAcknowledgement>(
                "default-set-cookie",
                WebviewDefaultSetCookieRequest {
                    url,
                    value,
                    incognito: self.incognito.then_some(true),
                },
                BridgeCallOptions::default(),
            )
            .await?;
        Ok(response.accepted)
    }
}

// ── set-cookie ──────────────────────────────────────────────────────────────────

/// Request to set a cookie for a specific URL via `WebCookieManager.configCookieSync`.
#[napi(object)]
#[derive(Clone, Debug)]
pub struct WebviewSetCookieRequest {
    /// Module-local WebView id scoping the cookie operation.
    pub id: String,
    /// URL whose cookie store receives the value.
    pub url: String,
    /// Set-Cookie formatted value string (RFC 6265).
    pub value: String,
}

impl_bridge_napi_type!(WebviewSetCookieRequest, "ohos.webview.SetCookieRequest");

// ── set-user-agent ──────────────────────────────────────────────────────────────

/// Request to set the WebView's custom user agent string.
#[napi(object)]
#[derive(Clone, Debug)]
pub struct WebviewUserAgentRequest {
    /// Module-local WebView id whose user agent is replaced.
    pub id: String,
    /// New user-agent string.
    pub user_agent: String,
}

impl_bridge_napi_type!(WebviewUserAgentRequest, "ohos.webview.UserAgentRequest");

/// Changes document preferences on an existing controller without navigating.
#[napi(object)]
#[derive(Clone, Debug, Default)]
pub struct WebviewDocumentOptionsRequest {
    /// Controller ID; an empty value selects the receiving handle.
    pub id: String,
    /// JavaScript access; omitted values preserve the current preference.
    pub javascript_enabled: Option<bool>,
    /// Document-start scripts; an empty list clears application scripts.
    pub initialization_scripts: Option<Vec<WebviewInitializationScript>>,
}

impl_bridge_napi_type!(
    WebviewDocumentOptionsRequest,
    "ohos.webview.DocumentOptionsRequest"
);

impl WebviewDocumentOptionsRequest {
    fn for_controller(mut self, id: &str) -> Result<Self> {
        if !self.id.is_empty() && self.id != id {
            return Err(Error::from_reason(
                "document options controller ID mismatch",
            ));
        }
        self.id = id.to_owned();
        Ok(self)
    }
}

// ── drag events ─────────────────────────────────────────────────────────────────

/// Drag enter/over/leave event (no file paths; `getData()` is only valid in onDrop).
#[napi(object)]
#[derive(Clone, Debug)]
pub struct WebviewDragEvent {
    /// Module-local WebView id receiving the drag.
    pub id: String,
    /// Process-unique controller generation (stale-callback rejection key).
    pub native_tag: String,
    /// Pointer x in vp at the drag moment.
    pub x: f64,
    /// Pointer y in vp at the drag moment.
    pub y: f64,
}

impl_bridge_napi_type!(WebviewDragEvent, "ohos.webview.DragEvent");

/// Drop event carrying extracted file paths from UDMF records.
#[napi(object)]
#[derive(Clone, Debug)]
pub struct WebviewDropEvent {
    /// Module-local WebView id receiving the drop.
    pub id: String,
    /// Process-unique controller generation (stale-callback rejection key).
    pub native_tag: String,
    /// Pointer x in vp at the drop point.
    pub x: f64,
    /// Pointer y in vp at the drop point.
    pub y: f64,
    /// Extracted absolute file paths. Empty for enter/over/leave.
    pub paths: Vec<String>,
}

impl_bridge_napi_type!(WebviewDropEvent, "ohos.webview.DropEvent");

// ── new-window-request ──────────────────────────────────────────────────────────

/// Request delivered when ArkWeb asks to open a new window.
#[napi(object)]
#[derive(Clone, Debug)]
pub struct WebviewNewWindowRequest {
    /// Module-local WebView id that asked for the new window.
    pub id: String,
    /// Process-unique controller generation (stale-callback rejection key).
    pub native_tag: String,
    /// URL the new window would load.
    pub target_url: String,
    /// `true` when the request originates from a JS `alert()`-style dialog.
    pub is_alert: bool,
    /// `true` when the request was triggered by an explicit user gesture.
    pub is_user_trigger: bool,
}

impl_bridge_napi_type!(WebviewNewWindowRequest, "ohos.webview.NewWindowRequest");

/// Synchronous new-window decision.
#[napi(object)]
#[derive(Clone, Debug)]
pub struct WebviewNewWindowResponse {
    /// `true` allows the new window; `false` blocks it.
    pub allow: bool,
}

impl_bridge_napi_type!(WebviewNewWindowResponse, "ohos.webview.NewWindowResponse");

// ── page-begin / page-end ───────────────────────────────────────────────────────

/// Page navigation event (begin or end) carrying the page URL.
#[napi(object)]
#[derive(Clone, Debug)]
pub struct WebviewPageEvent {
    /// Module-local WebView id whose page navigation fired.
    pub id: String,
    /// Process-unique controller generation (stale-callback rejection key).
    pub native_tag: String,
    /// URL of the page the event refers to.
    pub url: String,
}

impl_bridge_napi_type!(WebviewPageEvent, "ohos.webview.PageEvent");

/// Enables passive pointer-down notifications without changing the create/callback ABI.
#[napi(object)]
#[derive(Clone, Debug)]
pub struct WebviewPointerEventsRequest {
    pub id: String,
    pub enabled: bool,
}
impl_bridge_napi_type!(
    WebviewPointerEventsRequest,
    "ohos.webview.PointerEventsRequest"
);

/// Pointer position in component-local vp; buttons: primary=0, secondary=1,
/// middle=2, back=3, forward=4. Modifiers: Shift=1, Ctrl=2, Alt=4.
/// ArkUI's public pointer callback does not expose the Super modifier.
#[napi(object)]
#[derive(Clone, Debug)]
pub struct WebviewPointerEvent {
    pub id: String,
    pub native_tag: String,
    pub x: f64,
    pub y: f64,
    pub button: i32,
    pub modifiers: u32,
}
impl_bridge_napi_type!(WebviewPointerEvent, "ohos.webview.PointerEvent");

#[derive(Clone)]
/// Worker-safe facade for creating and driving this module's WebViews.
pub struct WebviewClient {
    bridge: BridgeRuntime,
}

impl WebviewClient {
    /// Creates an ArkTS-owned WebView under a live native target.
    /// The initial request remains the authority for document-start preferences.
    pub async fn create_native(
        &self,
        target_id: u32,
        mut request: WebviewCreateRequest,
        settings: NativeWebviewSettings,
    ) -> Result<WebviewHandle> {
        if target_id == 0 || request.parent_handle.is_some() || request.window_id.is_some() {
            return Err(Error::from_reason(
                "native WebView requires a target and no ArkTS parent/window override",
            ));
        }
        request.validate()?;
        if request.id != settings.id {
            return Err(Error::from_reason("native settings controller ID mismatch"));
        }
        request.event_options = callbacks::options_for(&request.id)?;
        let id = request.id.clone();
        let response: WebviewCreateResponse = self
            .call(
                "create-native",
                WebviewNativeCreateRequest {
                    target_id,
                    webview: request,
                    settings,
                },
            )
            .await?;
        if response.id != id {
            return Err(Error::from_reason(
                "WebView plugin returned a mismatched controller ID",
            ));
        }
        Ok(WebviewHandle {
            client: self.clone(),
            id,
        })
    }

    /// Builds a webview client bound to the app's bridge session.
    ///
    /// # Errors
    /// Fails when the app has no active bridge session yet.
    pub fn new(app: &OpenHarmonyApp) -> Result<Self> {
        Ok(Self {
            bridge: app.bridge()?,
        })
    }

    /// Constructs a `WebviewClient` from an existing `BridgeRuntime` without requiring
    /// an `OpenHarmonyApp`. Used by the webview consumer's bridge-based webview backend where the runtime
    /// is passed through `PlatformSpecificWebViewAttributes::bridge_runtime`.
    pub fn from_bridge(bridge: BridgeRuntime) -> Self {
        Self { bridge }
    }

    /// Creates the WebView described by `request` and returns its handle.
    ///
    /// Callbacks staged through [`WebviewCallbacksBuilder`] are attached
    /// automatically; the response controller id is verified against the request id.
    ///
    /// # Errors
    /// Fails on bridge transport errors, request validation failure, or a
    /// mismatched controller id in the response.
    pub async fn create(&self, mut request: WebviewCreateRequest) -> Result<WebviewHandle> {
        request.validate()?;
        // Callback declarations live solely in Rust. Snapshot their event subscriptions into the
        // named create request so ArkTS can bind ArkWeb hooks without retaining Rust closures.
        request.event_options = callbacks::options_for(&request.id)?;
        let request_id = request.id.clone();
        let response: WebviewCreateResponse = self
            .call::<WebviewCreateRequest, WebviewCreateResponse>("create", request)
            .await?;
        if response.id != request_id {
            return Err(Error::from_reason(
                "WebView plugin returned a mismatched controller ID",
            ));
        }
        Ok(WebviewHandle {
            client: self.clone(),
            id: response.id,
        })
    }

    /// Creates a WebView using ArkWeb's native keyboard input, without the
    /// MainPage-only synthetic DOM event shim. Custom hosts must use this path
    /// (or set [`WebviewCreateRequest::native_keyboard`]) because they do not
    /// provide MainPage's paired pre-IME synthesizer.
    pub async fn create_with_native_keyboard(
        &self,
        request: WebviewCreateRequest,
    ) -> Result<WebviewHandle> {
        self.create(request.native_keyboard(true)).await
    }

    /// Reopens a controller-ID facade for a WebView already created in this module/session.
    pub fn handle(&self, id: impl Into<String>) -> WebviewHandle {
        WebviewHandle {
            client: self.clone(),
            id: id.into(),
        }
    }

    /// Declares a custom-scheme handler by module-local WebView ID before the ArkTS node is created.
    ///
    /// The Rust closure is queued and attached from the controller-attached main-thread event,
    /// before the initial URL is loaded. This is the preferred route when the first URL uses that
    /// scheme.
    pub fn custom_protocol<S, F>(
        &self,
        webview_id: impl Into<String>,
        scheme: S,
        callback: F,
    ) -> Result<()>
    where
        S: AsRef<str>,
        F: Fn(&str, WebviewProtocolRequest, bool) -> Option<WebviewProtocolResponse>
            + Send
            + Sync
            + 'static,
    {
        bind_custom_protocol(webview_id, scheme, callback)
    }

    /// Async custom-scheme handler variant. The responder may be moved to a Rust worker.
    pub fn custom_protocol_async<S, F>(
        &self,
        webview_id: impl Into<String>,
        scheme: S,
        callback: F,
    ) -> Result<()>
    where
        S: AsRef<str>,
        F: Fn(&str, WebviewProtocolRequest, bool, WebviewProtocolResponder) + Send + Sync + 'static,
    {
        bind_custom_protocol_async(webview_id, scheme, callback)
    }

    /// Registers custom-protocol names for https interception on the given WebView.
    ///
    /// This is the outbound companion to `WebviewCallbacksBuilder::on_https_intercept_request`.
    /// Typically called from the webview consumer's `with_webview` hook after the WebView has been created.
    pub async fn register_https_intercept(
        &self,
        webview_id: impl Into<String>,
        protocols: Vec<String>,
    ) -> Result<()> {
        let id = webview_id.into();
        self.bridge
            .call_async::<WebviewBridgePlugin, WebviewRegisterHttpsInterceptRequest, WebviewAcknowledgement>(
                "register-https-intercept",
                WebviewRegisterHttpsInterceptRequest { id, protocols },
                BridgeCallOptions::default(),
            )
            .await?
            .ensure()
    }

    pub async fn resolve_download(&self, request: WebviewResolveDownloadRequest) -> Result<()> {
        self.call::<WebviewResolveDownloadRequest, WebviewAcknowledgement>(
            "resolve-download",
            request,
        )
        .await?
        .ensure()
    }

    pub async fn resolve_permission_request(
        &self,
        request: WebviewResolvePermissionRequest,
    ) -> Result<()> {
        self.call::<WebviewResolvePermissionRequest, WebviewAcknowledgement>(
            "resolve-permission-request",
            request,
        )
        .await?
        .ensure()
    }

    pub async fn resolve_http_auth(&self, request: WebviewResolveHttpAuthRequest) -> Result<()> {
        self.call::<WebviewResolveHttpAuthRequest, WebviewAcknowledgement>(
            "resolve-http-auth",
            request,
        )
        .await?
        .ensure()
    }

    pub async fn resolve_ssl_error(&self, request: WebviewResolveSslErrorRequest) -> Result<()> {
        self.call::<WebviewResolveSslErrorRequest, WebviewAcknowledgement>(
            "resolve-ssl-error",
            request,
        )
        .await?
        .ensure()
    }

    /// Rolls back the per-WebView registry entries installed while preparing a
    /// `create` that ended up failing: the callback bundle
    /// ([`WebviewCallbacksBuilder`]), the queued JavaScript proxy
    /// declarations ([`WebviewJavascriptProxyBuilder`]), and the per-WebView
    /// custom-scheme handler declarations (`custom_protocol_async`).
    ///
    /// wry registers all of these BEFORE spawning the async bridge `create`;
    /// on failure the entries would otherwise stay in the process-global
    /// registries forever, because wry webview ids are per-attempt. A failed
    /// create attached no ArkTS controller, so nothing was installed on the
    /// ArkWeb side - dropping the queued Rust entries is the complete cleanup.
    ///
    /// The PROCESS-GLOBAL scheme declarations (`WebviewProtocol::register`)
    /// are intentionally retained: they are shared across webviews, idempotent
    /// to re-declare, and bounded by the app's scheme list, not by create
    /// attempts.
    pub fn rollback_registrations(&self, webview_id: &str) -> Result<()> {
        let callbacks_removed = callbacks::remove(webview_id)?;
        let proxies_dropped = js_proxy::remove_declarations(webview_id)?;
        let schemes_dropped = protocol::remove_declarations(webview_id)?;
        log::debug!(
            "[webview] rolled back registrations for failed create of '{}': \
             callbacks={}, proxy declarations={}, protocol schemes={}",
            webview_id,
            callbacks_removed,
            proxies_dropped,
            schemes_dropped
        );
        Ok(())
    }

    async fn call<Request, Response>(&self, action: &str, request: Request) -> Result<Response>
    where
        Request: BridgeNapiType,
        Response: BridgeNapiType,
    {
        self.call_with_options(action, request, BridgeCallOptions::default())
            .await
    }

    /// Like [`call`] with an explicit per-call policy - heavy actions override the
    /// 15s default timeout via `snapshot_call_options`.
    async fn call_with_options<Request, Response>(
        &self,
        action: &str,
        request: Request,
        options: BridgeCallOptions,
    ) -> Result<Response>
    where
        Request: BridgeNapiType,
        Response: BridgeNapiType,
    {
        self.bridge
            .call_async::<WebviewBridgePlugin, Request, Response>(action, request, options)
            .await
    }
}

/// Snapshot and page-output actions run a 10s-capped ArkWeb capture (up to 3 retries)
/// plus, for `capture-webview`, PNG packing of a potentially multi-MB image. The two
/// page-output paths differ: `create-pdf` renders the full page ArkTS-side
/// (`controller.createPdf`, no built-in duration cap), while `print` only calls the
/// framework's `print.print()` and reports via PrintTask events. Give these heavy
/// actions a wider budget than the 15s bridge default (aligned with the
/// plugin-files/plugin-permission precedent of 60s for heavy actions).
fn snapshot_call_options() -> BridgeCallOptions {
    BridgeCallOptions::default().with_timeout_ms(60_000)
}

fn async_script_call_options(js_timeout_ms: u32) -> BridgeCallOptions {
    BridgeCallOptions::default().with_timeout_ms(js_timeout_ms.saturating_add(5_000))
}

/// Returns the active ArkWeb engine version, e.g. `"M132"` / `"M132 (evergreen)"`.
///
/// ArkWeb identifies its engine by kernel generation rather than a semantic
/// version string - there is no `getWebVersion()`-style API; the public native
/// surface is `OH_NativeArkWeb_GetActiveWebEngineVersion` (API 20+) from
/// `libohweb.so`, resolved lazily via dlopen+dlsym (same pattern as the
/// cursor-lock C API in the window module) so systems below API 20 degrade to
/// an error instead of a load-time link failure. No ArkTS round-trip is
/// involved: consumers may call this during app bootstrap, while the Rust
/// main thread is still inside the NAPI `openharmony()` entry and the ArkTS
/// loop cannot answer a bridge call.
pub fn arkweb_engine_version() -> Result<String> {
    arkweb_version_capi::engine_version().map_err(Error::from_reason)
}

/// `ArkWebEngineVersion` values from `native_interface_arkweb.h`.
mod arkweb_version_capi {
    use std::ffi::{c_char, c_int, c_void};
    use std::sync::OnceLock;

    const ENGINE_VERSION_M114: i32 = 1;
    const ENGINE_VERSION_M132: i32 = 2;
    const ENGINE_VERSION_M144: i32 = 3;
    const ENGINE_VERSION_EVERGREEN: i32 = 99999;

    type GetActiveWebEngineVersionFn = unsafe extern "C" fn() -> i32;
    type IsActiveWebEngineEvergreenFn = unsafe extern "C" fn() -> bool;

    struct ArkWebVersionApi {
        get_active_web_engine_version: GetActiveWebEngineVersionFn,
        // API 23+; `None` on older systems (the flag is informational only).
        is_active_web_engine_evergreen: Option<IsActiveWebEngineEvergreenFn>,
    }

    static ARKWEB_VERSION_API: OnceLock<Result<ArkWebVersionApi, &'static str>> = OnceLock::new();

    extern "C" {
        fn dlopen(filename: *const c_char, flags: c_int) -> *mut c_void;
        fn dlsym(handle: *mut c_void, symbol: *const c_char) -> *mut c_void;
    }

    /// Resolves the ArkWeb version C API once per process; `Err` carries the
    /// specific reason (dlopen failure vs symbol not exported - the caller
    /// surfaces it, the log warns once). The handle is intentionally never
    /// closed - the library stays loaded for the process lifetime.
    fn api() -> Result<&'static ArkWebVersionApi, &'static str> {
        ARKWEB_VERSION_API
            .get_or_init(|| unsafe {
                // RTLD_NOW | RTLD_LOCAL = 2 on OHOS musl.
                let handle = dlopen(c"libohweb.so".as_ptr(), 2);
                if handle.is_null() {
                    log::warn!("[webview] dlopen libohweb.so failed — ArkWeb version unavailable");
                    return Err("dlopen libohweb.so failed (library missing or broken)");
                }
                let get_version = dlsym(
                    handle,
                    c"OH_NativeArkWeb_GetActiveWebEngineVersion".as_ptr(),
                );
                if get_version.is_null() {
                    log::warn!(
                        "[webview] OH_NativeArkWeb_GetActiveWebEngineVersion not exported \
                         (API < 20) — ArkWeb version unavailable"
                    );
                    return Err(
                        "libohweb.so does not export OH_NativeArkWeb_GetActiveWebEngineVersion \
                         (device below API 20)",
                    );
                }
                let is_evergreen = dlsym(
                    handle,
                    c"OH_NativeArkWeb_IsActiveWebEngineEvergreen".as_ptr(),
                );
                Ok(ArkWebVersionApi {
                    get_active_web_engine_version: std::mem::transmute::<
                        *mut c_void,
                        GetActiveWebEngineVersionFn,
                    >(get_version),
                    is_active_web_engine_evergreen: (!is_evergreen.is_null()).then(|| {
                        std::mem::transmute::<*mut c_void, IsActiveWebEngineEvergreenFn>(
                            is_evergreen,
                        )
                    }),
                })
            })
            .as_ref()
            .map_err(|&reason| reason)
    }

    /// Maps an `ArkWebEngineVersion` enum value to its kernel-generation label.
    ///
    /// Values per `native_interface_arkweb.h` / the API 26 reference:
    /// 0 = SYSTEM_DEFAULT, 1 = ARKWEB_M114, 2 = ARKWEB_M132, 3 = ARKWEB_M144
    /// (API 26+), 99999 = ARKWEB_EVERGREEN; anything else is a future
    /// generation, reported losslessly as the raw enum number.
    pub(super) fn version_name(version: i32) -> String {
        match version {
            ENGINE_VERSION_M114 => "M114".to_string(),
            ENGINE_VERSION_M132 => "M132".to_string(),
            ENGINE_VERSION_M144 => "M144".to_string(),
            ENGINE_VERSION_EVERGREEN => "ARKWEB_EVERGREEN".to_string(),
            // 0 (SYSTEM_DEFAULT): the app never pinned an engine, so the
            // system default applies (M132 on 6.0, M144 on 7.0).
            0 => "SYSTEM_DEFAULT".to_string(),
            other => format!("ArkWebEngineVersion({other})"),
        }
    }

    pub fn engine_version() -> Result<String, String> {
        let api = api()?;
        let version = unsafe { (api.get_active_web_engine_version)() };
        let mut name = version_name(version);
        if let Some(is_evergreen) = api.is_active_web_engine_evergreen {
            if unsafe { is_evergreen() } {
                name.push_str(" (evergreen)");
            }
        }
        Ok(name)
    }
}

/// Extension trait that adds [`WebviewClient`] access to the app handle.
pub trait WebviewExt {
    /// Returns the webview client bound to this app's bridge session.
    ///
    /// # Errors
    /// Fails when the app has no active bridge session yet.
    fn webview(&self) -> Result<WebviewClient>;
}

impl WebviewExt for OpenHarmonyApp {
    fn webview(&self) -> Result<WebviewClient> {
        WebviewClient::new(self)
    }
}

// ── Synchronous cookie fetch (ohos.webview-cookie) ──────────────────────────────

/// `MainThreadSync` companion plugin for the static ArkWeb cookie manager.
///
/// `WebCookieManager.fetchCookieSync` is a UI-thread-only static API. The async
/// [`WebviewBridgePlugin`] cannot serve it to a main-thread caller: its TSFN
/// round-trip needs that same main thread to pump, i.e. a deadlock. This sync
/// plugin carries the fetch instead - invoked through
/// [`OpenHarmonyApp::with_main_thread_bridge`], the call always executes on the
/// UI thread, exactly where the official API requires it.
///
/// The ArkTS counterpart is `WebviewCookiePlugin` (plugin id
/// `ohos.webview-cookie`, no context requirements - the cookie manager is
/// process-global, not per-webview).
pub struct WebviewCookieBridgePlugin;

impl BridgePlugin for WebviewCookieBridgePlugin {
    type Mode = MainThreadSyncBridge;

    const ID: &'static str = "ohos.webview-cookie";
    const REQUIRED_CONTEXTS: &'static [BridgeContextRequirement] = &[];
}

/// Request for the `fetch-cookies` action: the URL whose cookies to fetch.
/// #188: `incognito` optionally selects the incognito cookie store
/// (`fetchCookieSync(url, incognito)` - local SDK
/// @ohos.web.webview.d.ts:1642). `None` keeps the previous default-store
/// behavior byte-identical; the caller (wry) forwards its creation-time
/// incognito flag because the sync request is id-less.
#[napi(object)]
#[derive(Clone, Debug)]
pub struct WebviewCookieFetchRequest {
    /// URL whose cookies are fetched.
    pub url: String,
    /// `Some(true)` reads the incognito cookie store instead of the default one.
    pub incognito: Option<bool>,
}

impl_bridge_napi_type!(WebviewCookieFetchRequest, "ohos.webview.CookieFetchRequest");

/// Response for the `fetch-cookies` action: the raw `fetchCookieSync` string
/// (`"k=v; k2=v2"`), parsed by the caller.
#[napi(object)]
#[derive(Clone, Debug)]
pub struct WebviewCookieFetchResponse {
    /// Raw `fetchCookieSync` string (`"k=v; k2=v2"`), parsed by the caller.
    pub cookies: String,
}

impl_bridge_napi_type!(
    WebviewCookieFetchResponse,
    "ohos.webview.CookieFetchResponse"
);

/// Synchronous cookie fetch scoped to an N-API `Env` on the main thread.
pub trait WebviewCookieSyncExt {
    /// Fetches cookies synchronously on the main thread (`fetchCookieSync`).
    ///
    /// # Errors
    /// Fails when no main-thread bridge session is active or the plugin rejects
    /// the fetch.
    fn fetch_cookies_sync(&self, env: &Env, url: &str, incognito: Option<bool>) -> Result<String>;
}

impl WebviewCookieSyncExt for OpenHarmonyApp {
    fn fetch_cookies_sync(&self, env: &Env, url: &str, incognito: Option<bool>) -> Result<String> {
        self.with_main_thread_bridge(env, |bridge| {
            let response = bridge.call_sync::<
                WebviewCookieBridgePlugin,
                WebviewCookieFetchRequest,
                WebviewCookieFetchResponse,
            >(
                "fetch-cookies",
                WebviewCookieFetchRequest {
                    url: url.to_string(),
                    incognito,
                },
            )?;
            Ok(response.cookies)
        })
    }
}

/// Process-global app handle backing [`cookies_for_url_on_main_thread`].
///
/// Synchronous wry-style APIs have no `Env` parameter to carry the bridge
/// capability, so the app must be registered once during runtime setup
/// ([`set_cookie_sync_app`]) and recovered here on the main thread.
static COOKIE_SYNC_APP: OnceLock<OpenHarmonyApp> = OnceLock::new();

/// Registers the `ohos.webview-cookie` sync bridge plugin on the app and caches
/// the app handle for [`cookies_for_url_on_main_thread`].
///
/// Call once during runtime setup. Mirrors `tray_icon::set_ohos_app`, which
/// registers its own bridge plugins the same way. wry embedders don't call
/// this directly - `wry::set_ohos_app` forwards here, and tauri calls that
/// automatically during app initialization. The ArkTS counterpart
/// (`WebviewCookiePlugin`) must be present in the host Ability's
/// `bridgePlugins` list.
pub fn set_cookie_sync_app(app: &OpenHarmonyApp) -> Result<()> {
    app.register_plugin(WebviewCookieBridgePlugin)?;
    // #192: the get-url sync plugin rides the same registration point and the
    // same COOKIE_SYNC_APP app handle - the sync bridge addresses plugins by
    // ID, so no second OnceLock is needed.
    app.register_plugin(WebviewUrlBridgePlugin)?;
    if COOKIE_SYNC_APP.set(app.clone()).is_err() {
        return Err(Error::from_reason(
            "webview cookie sync app already initialized",
        ));
    }
    Ok(())
}

/// Synchronously fetches the cookies for `url` (ArkTS `fetchCookieSync`).
///
/// **Must be called from the N-API main thread** - the `MainThreadSync` bridge
/// contract. The main-thread `Env` is recovered from the thread-local set by
/// the XComponent render entry, the same recovery tao's terminate path uses.
///
/// This is the main-thread alternative to the async bridge: a main-thread
/// caller cannot block on the async round-trip (the TSFN response needs this
/// very thread to pump), so it goes through the dedicated sync plugin instead.
pub fn cookies_for_url_on_main_thread(url: &str, incognito: bool) -> Result<String> {
    let app = COOKIE_SYNC_APP.get().ok_or_else(|| {
        Error::from_reason(
            "webview cookie sync app not set — the embedding runtime must call \
             wry::set_ohos_app during setup",
        )
    })?;
    let env_cell = get_main_thread_env();
    let env_ref = env_cell.borrow();
    let env = env_ref
        .as_ref()
        .ok_or_else(|| Error::from_reason("main-thread N-API Env not available"))?;
    // Only `true` reaches the wire: a non-incognito webview keeps the
    // request byte-identical to the pre-#188 shape (design D9 convention).
    let incognito_wire = if incognito { Some(true) } else { None };
    app.fetch_cookies_sync(env, url, incognito_wire)
}

// -- Synchronous URL read (ohos.webview-url, #192) ------------------------------

/// `MainThreadSync` companion plugin for reading a webview's live URL.
///
/// `WebviewController.getUrl()` is a synchronous ArkTS API, but the async
/// bridge cannot serve it to a main-thread caller (its TSFN round-trip needs
/// that same thread to pump - deadlock). This sync plugin carries the read
/// instead - invoked through [`OpenHarmonyApp::with_main_thread_bridge`], the
/// call always executes on the UI thread. Mirrors [`WebviewCookieBridgePlugin`]
/// in every mechanical respect; the ArkTS counterpart (`getUrlSync` handler,
/// action `get-url`) is registered in the same bridge plugin list as the
/// cookie sync plugin (openspec ohos-webview-bridge-fidelity, #192).
pub struct WebviewUrlBridgePlugin;

impl BridgePlugin for WebviewUrlBridgePlugin {
    type Mode = MainThreadSyncBridge;

    const ID: &'static str = "ohos.webview-url";
    const REQUIRED_CONTEXTS: &'static [BridgeContextRequirement] = &[];
}

/// Request for the `get-url` action: the public webview id whose live URL to
/// read (the ArkTS handler resolves the controller from it, same keying as the
/// event callbacks).
#[napi(object)]
#[derive(Clone, Debug)]
pub struct WebviewUrlGetRequest {
    /// Module-local WebView id whose live URL is read.
    pub id: String,
}

impl_bridge_napi_type!(WebviewUrlGetRequest, "ohos.webview.UrlGetRequest");

/// Response for the `get-url` action: the controller's current URL, exactly as
/// `WebviewController.getUrl()` reports it.
#[napi(object)]
#[derive(Clone, Debug)]
pub struct WebviewUrlGetResponse {
    /// Current URL as `WebviewController.getUrl()` reports it.
    pub url: String,
}

impl_bridge_napi_type!(WebviewUrlGetResponse, "ohos.webview.UrlGetResponse");

/// Synchronous URL read scoped to an N-API `Env` on the main thread.
pub trait WebviewUrlSyncExt {
    /// Reads the live URL synchronously on the main thread.
    ///
    /// # Errors
    /// Fails when no main-thread bridge session is active or the plugin rejects
    /// the read.
    fn get_url_sync(&self, env: &Env, id: &str) -> Result<String>;
}

impl WebviewUrlSyncExt for OpenHarmonyApp {
    fn get_url_sync(&self, env: &Env, id: &str) -> Result<String> {
        self.with_main_thread_bridge(env, |bridge| {
            let response = bridge
                .call_sync::<WebviewUrlBridgePlugin, WebviewUrlGetRequest, WebviewUrlGetResponse>(
                    "get-url",
                    WebviewUrlGetRequest { id: id.to_string() },
                )?;
            Ok(response.url)
        })
    }
}

/// Synchronously reads the live URL of webview `id` (ArkTS `getUrlSync`).
///
/// **Must be called from the N-API main thread** - same `MainThreadSync`
/// contract as [`cookies_for_url_on_main_thread`], and the same re-entrant
/// direct-call shape: no recv_timeout, no block_on anywhere on the path.
/// Reuses the `COOKIE_SYNC_APP` app handle - the sync bridge addresses the
/// plugin by [`WebviewUrlBridgePlugin::ID`], so no second OnceLock exists.
pub fn webview_url_on_main_thread(id: &str) -> Result<String> {
    let app = COOKIE_SYNC_APP.get().ok_or_else(|| {
        Error::from_reason(
            "webview url sync app not set - the embedding runtime must call \
             wry::set_ohos_app during setup",
        )
    })?;
    let env_cell = get_main_thread_env();
    let env_ref = env_cell.borrow();
    let env = env_ref
        .as_ref()
        .ok_or_else(|| Error::from_reason("main-thread N-API Env not available"))?;
    app.get_url_sync(env, id)
}

#[derive(Clone)]
/// Per-WebView handle: pairs the module-local id with a client clone for
/// controller-scoped calls (visibility, navigation, snapshot, ...).
pub struct WebviewHandle {
    client: WebviewClient,
    id: String,
}

impl WebviewHandle {
    /// Returns the module-local WebView id this handle drives.
    pub fn id(&self) -> &str {
        &self.id
    }

    fn controller_request(&self) -> WebviewControllerRequest {
        WebviewControllerRequest {
            id: self.id.clone(),
            visible: None,
            color: None,
            url: None,
            html: None,
            headers: None,
            zoom: None,
            x: None,
            y: None,
            width: None,
            height: None,
        }
    }

    async fn acknowledge(&self, action: &str, request: WebviewControllerRequest) -> Result<()> {
        self.client
            .call::<_, WebviewAcknowledgement>(action, request)
            .await?
            .ensure()
    }

    async fn string_value(
        &self,
        action: &str,
        request: WebviewControllerRequest,
    ) -> Result<Option<String>> {
        Ok(self
            .client
            .call::<_, WebviewStringResponse>(action, request)
            .await?
            .value)
    }

    /// Declares a handler for this controller ID. For a first custom-scheme load, prefer
    /// [`WebviewClient::custom_protocol`] before calling [`WebviewClient::create`].
    pub fn custom_protocol<S, F>(&self, scheme: S, callback: F) -> Result<()>
    where
        S: AsRef<str>,
        F: Fn(&str, WebviewProtocolRequest, bool) -> Option<WebviewProtocolResponse>
            + Send
            + Sync
            + 'static,
    {
        self.client.custom_protocol(&self.id, scheme, callback)
    }

    /// Declares an async custom-scheme handler for this controller id.
    ///
    /// # Errors
    /// Fails when the handler could not be queued for the scheme.
    pub fn custom_protocol_async<S, F>(&self, scheme: S, callback: F) -> Result<()>
    where
        S: AsRef<str>,
        F: Fn(&str, WebviewProtocolRequest, bool, WebviewProtocolResponder) + Send + Sync + 'static,
    {
        self.client
            .custom_protocol_async(&self.id, scheme, callback)
    }

    /// Registers custom-protocol names for https interception on this WebView.
    ///
    /// The protocols are merged into the ArkTS-side live protocol set. Subsequent
    /// `onInterceptRequest` callbacks matching `https://<protocol>.localhost/<path>` will be
    /// dispatched synchronously through the `https-intercept` bridge event. This is the outbound
    /// companion to the `WebviewCallbacksBuilder::on_https_intercept_request` Rust handler.
    pub async fn register_https_intercept(&self, protocols: Vec<String>) -> Result<()> {
        self.client
            .call::<_, WebviewAcknowledgement>(
                "register-https-intercept",
                WebviewRegisterHttpsInterceptRequest {
                    id: self.id.clone(),
                    protocols,
                },
            )
            .await?
            .ensure()
    }

    /// Registers a native ArkWeb controller-attached callback for the currently attached
    /// controller. The public ID is resolved to the process-unique native tag first.
    pub fn on_controller_attach<F>(&self, callback: F) -> Result<()>
    where
        F: FnMut() + 'static,
    {
        Web::new(controller::native_tag_for(&self.id)?)
            .on_controller_attach(callback)
            .map_err(|error| {
                Error::from_reason(format!(
                    "Failed to register WebView controller callback: {error}"
                ))
            })
    }

    /// Registers a page-begin callback via the ArkWeb C-API binding path.
    ///
    /// **Deprecated**: use `WebviewCallbacksBuilder::on_page_begin` instead. The bridge
    /// `page-begin` reverse event path is the unified route; both paths active will fire the
    /// callback twice. This C-API path will be removed in the B2 webview consumer rewrite.
    #[deprecated(
        since = "1.0.0-beta.0",
        note = "use WebviewCallbacksBuilder::on_page_begin via the bridge reverse-event path"
    )]
    pub fn on_page_begin<F>(&self, callback: F) -> Result<()>
    where
        F: FnMut() + 'static,
    {
        Web::new(controller::native_tag_for(&self.id)?)
            .on_page_begin(callback)
            .map_err(|error| {
                Error::from_reason(format!(
                    "Failed to register WebView page-begin callback: {error}"
                ))
            })
    }

    /// Registers a page-end callback via the ArkWeb C-API binding path.
    ///
    /// **Deprecated**: use `WebviewCallbacksBuilder::on_page_end` instead. The bridge
    /// `page-end` reverse event path is the unified route; both paths active will fire the
    /// callback twice. This C-API path will be removed in the B2 webview consumer rewrite.
    #[deprecated(
        since = "1.0.0-beta.0",
        note = "use WebviewCallbacksBuilder::on_page_end via the bridge reverse-event path"
    )]
    pub fn on_page_end<F>(&self, callback: F) -> Result<()>
    where
        F: FnMut() + 'static,
    {
        Web::new(controller::native_tag_for(&self.id)?)
            .on_page_end(callback)
            .map_err(|error| {
                Error::from_reason(format!(
                    "Failed to register WebView page-end callback: {error}"
                ))
            })
    }

    /// Subscribes a callback fired when the WebView is destroyed.
    ///
    /// # Errors
    /// Fails when the bridge rejects the subscription.
    pub fn on_destroy<F>(&self, callback: F) -> Result<()>
    where
        F: FnMut() + 'static,
    {
        Web::new(controller::native_tag_for(&self.id)?)
            .on_destroy(callback)
            .map_err(|error| {
                Error::from_reason(format!(
                    "Failed to register WebView destroy callback: {error}"
                ))
            })
    }

    /// Shows or hides this WebView.
    ///
    /// # Errors
    /// Fails when the bridge rejects the operation.
    pub async fn set_visible(&self, visible: bool) -> Result<()> {
        self.acknowledge(
            "set-visible",
            WebviewControllerRequest {
                visible: Some(visible),
                ..self.controller_request()
            },
        )
        .await
    }

    /// Sets the WebView background color (CSS color string).
    ///
    /// # Errors
    /// Fails when the bridge rejects the operation.
    pub async fn set_background_color(&self, color: impl Into<String>) -> Result<()> {
        self.acknowledge(
            "set-background-color",
            WebviewControllerRequest {
                color: Some(color.into()),
                ..self.controller_request()
            },
        )
        .await
    }

    /// Removes this WebView from the component tree.
    ///
    /// # Errors
    /// Fails when the bridge rejects the operation.
    pub async fn remove(&self) -> Result<()> {
        self.acknowledge("remove", self.controller_request()).await
    }

    /// Returns the URL currently owned by this WebView controller.
    pub async fn url(&self) -> Result<String> {
        self.string_value("get-url", self.controller_request())
            .await?
            .ok_or_else(|| Error::from_reason("WebView controller returned no current URL"))
    }

    /// Loads `url` in this WebView.
    ///
    /// # Errors
    /// Fails when the bridge rejects the navigation.
    pub async fn load_url(&self, url: impl Into<String>) -> Result<()> {
        self.acknowledge(
            "load-url",
            WebviewControllerRequest {
                url: Some(url.into()),
                ..self.controller_request()
            },
        )
        .await
    }

    /// Loads `url` with extra HTTP headers attached to the request.
    ///
    /// # Errors
    /// Fails when the bridge rejects the navigation.
    pub async fn load_url_with_headers(
        &self,
        url: impl Into<String>,
        headers: BTreeMap<String, String>,
    ) -> Result<()> {
        self.acknowledge(
            "load-url",
            WebviewControllerRequest {
                url: Some(url.into()),
                headers: Some(headers),
                ..self.controller_request()
            },
        )
        .await
    }

    /// Loads an HTML document directly into this WebView.
    ///
    /// # Errors
    /// Fails when the bridge rejects the navigation.
    pub async fn load_html(&self, html: impl Into<String>) -> Result<()> {
        self.acknowledge(
            "load-html",
            WebviewControllerRequest {
                html: Some(html.into()),
                ..self.controller_request()
            },
        )
        .await
    }

    /// Sets the page zoom factor.
    ///
    /// # Errors
    /// Fails when the bridge rejects the operation.
    pub async fn set_zoom(&self, zoom: f64) -> Result<()> {
        if !zoom.is_finite() {
            return Err(Error::from_reason("WebView zoom must be finite"));
        }
        self.acknowledge(
            "set-zoom",
            WebviewControllerRequest {
                zoom: Some(zoom),
                ..self.controller_request()
            },
        )
        .await
    }

    /// Reloads the current page.
    ///
    /// # Errors
    /// Fails when the bridge rejects the operation.
    pub async fn reload(&self) -> Result<()> {
        self.acknowledge("reload", self.controller_request()).await
    }

    /// Opts into passive mouse/primary-touch notifications. Register
    /// `WebviewCallbacksBuilder::on_pointer_down` before enabling.
    pub async fn set_pointer_events(&self, enabled: bool) -> Result<()> {
        self.client
            .call::<WebviewPointerEventsRequest, WebviewAcknowledgement>(
                "set-pointer-events",
                WebviewPointerEventsRequest {
                    id: self.id.clone(),
                    enabled,
                },
            )
            .await?
            .ensure()
    }

    /// Moves input focus to this WebView.
    ///
    /// # Errors
    /// Fails when the bridge rejects the operation.
    pub async fn focus(&self) -> Result<()> {
        self.acknowledge("focus", self.controller_request()).await
    }

    /// Fetches cookies for `url` from this WebView's cookie store.
    ///
    /// # Errors
    /// Fails when the bridge rejects the read.
    pub async fn cookies_with_url(&self, url: impl Into<String>) -> Result<String> {
        self.string_value(
            "cookies-with-url",
            WebviewControllerRequest {
                url: Some(url.into()),
                ..self.controller_request()
            },
        )
        .await?
        .ok_or_else(|| Error::from_reason("WebView cookie manager returned no cookie string"))
    }

    /// Places a page without resizing its document when the visible clip changes.
    pub async fn set_viewport(&self, request: WebviewViewportRequest) -> Result<()> {
        request.validate()?;
        if request.id != self.id {
            return Err(Error::from_reason("viewport targets another WebView"));
        }
        let response: WebviewAcknowledgement = self
            .client
            .call::<WebviewViewportRequest, WebviewAcknowledgement>("set-viewport", request)
            .await?;
        response.ensure()
    }

    /// Returns full cookie attributes, including HttpOnly and session cookies.
    pub async fn cookies_details(&self) -> Result<Vec<WebviewCookie>> {
        let response: WebviewCookiesResponse = self
            .client
            .call::<WebviewControllerRequest, WebviewCookiesResponse>(
                "cookies-details",
                self.controller_request(),
            )
            .await?;
        Ok(response.cookies)
    }

    /// Deletes cookies without deleting storage, caches, credentials or history.
    pub async fn clear_cookies(&self) -> Result<()> {
        self.acknowledge("clear-cookies", self.controller_request())
            .await
    }

    /// Clears this WebView's browsing data (cache, records, ...).
    ///
    /// # Errors
    /// Fails when the bridge rejects the operation.
    pub async fn clear_all_browsing_data(&self) -> Result<()> {
        self.acknowledge("clear-all-browsing-data", self.controller_request())
            .await
    }

    /// Updates the WebView bounds (position + size) in vp units.
    pub async fn set_bounds(&self, x: f64, y: f64, width: f64, height: f64) -> Result<()> {
        self.acknowledge(
            "set-bounds",
            WebviewControllerRequest {
                x: Some(x),
                y: Some(y),
                width: Some(width),
                height: Some(height),
                ..self.controller_request()
            },
        )
        .await
    }

    /// Sets a cookie for the given URL using `WebCookieManager.configCookieSync`.
    /// `value` should be a Set-Cookie formatted string (RFC 6265).
    pub async fn set_cookie(&self, url: impl Into<String>, value: impl Into<String>) -> Result<()> {
        self.client
            .call::<_, WebviewAcknowledgement>(
                "set-cookie",
                WebviewSetCookieRequest {
                    id: self.id.clone(),
                    url: url.into(),
                    value: value.into(),
                },
            )
            .await?
            .ensure()
    }

    /// Prints a previously generated PDF file at `path` using `@ohos.print`.
    ///
    /// `print` does not render anything: it calls the framework's `print.print()`
    /// to bring up the system preview / create the print task and then report
    /// via PrintTask events — the ArkTS side returns as soon as it has the
    /// `PrintTask` object, and the spooler runs asynchronously after that (the
    /// two-path split is documented on `snapshot_call_options`). The call
    /// uses the heavy-action 60s budget; the 15s default has been observed to
    /// bite successful slow actions on this stack. (`PRINT` itself is
    /// `system_grant` - no runtime dialog - so the budget is for the bring-up
    /// round-trip, not a permission round-trip.)
    pub async fn print(&self, path: impl Into<String>) -> Result<()> {
        self.client
            .call_with_options::<_, WebviewAcknowledgement>(
                "print",
                WebviewPrintRequest {
                    id: self.id.clone(),
                    path: path.into(),
                    pdf_config: None,
                },
                snapshot_call_options(),
            )
            .await?
            .ensure()
    }

    /// Toggles `WebviewController.setWebDebuggingAccess` (process-global static).
    /// This is a bridge action because the old ArkTS ObjectRef path is no longer
    /// available in the bridge architecture.
    pub async fn set_web_debugging_access(&self, enabled: bool) -> Result<()> {
        self.acknowledge(
            "set-web-debugging-access",
            WebviewControllerRequest {
                visible: Some(enabled),
                ..self.controller_request()
            },
        )
        .await
    }

    /// Named replacement for the old `dispose` controller operation.
    pub async fn dispose(&self) -> Result<()> {
        self.remove().await
    }

    /// Generates a PDF from the currently loaded page and writes it to `path`.
    ///
    /// When `pdf_config` is provided, its values override the ArkTS-side defaults
    /// (A4 8.27×11.69in, zero margins, background printing on) per-field.
    /// The ArkTS side guards `createPdf()` with an API 14+ version check; on older
    /// devices it returns `success: false`. Callers should invoke this after
    /// `page-end` to ensure the page is fully loaded.
    ///
    /// Uses the heavy-action 60s budget (see `snapshot_call_options`): the ArkTS
    /// `createPdf` renders the whole page with no duration cap, so a long page on a
    /// slow device can legitimately exceed the 15s bridge default.
    pub async fn create_pdf(
        &self,
        path: impl Into<String>,
        pdf_config: Option<WebviewPdfConfig>,
    ) -> Result<()> {
        let response = self
            .client
            .call_with_options::<_, WebviewPrintResponse>(
                "create-pdf",
                WebviewPrintRequest {
                    id: self.id.clone(),
                    path: path.into(),
                    pdf_config,
                },
                snapshot_call_options(),
            )
            .await?;
        if response.success {
            Ok(())
        } else {
            Err(Error::from_reason(
                "WebView create-pdf failed (API 14+ required or page not loaded)",
            ))
        }
    }

    /// Captures a snapshot of the current WebView page as RGBA pixel data.
    ///
    /// The ArkTS side uses `WebviewController.webPageSnapshot()` with up to 3 retries
    /// and a 10s overall timeout. Returns the raw RGBA bytes and dimensions.
    /// Note: `rgba` is serialized as `Array<number>` via NAPI - callers must convert
    /// to `Uint8Array` on the JS side if needed.
    pub async fn web_page_snapshot(&self) -> Result<WebviewSnapshotResponse> {
        let response = self
            .client
            .call_with_options::<_, WebviewSnapshotResponse>(
                "web-page-snapshot",
                WebviewSnapshotRequest {
                    id: self.id.clone(),
                },
                snapshot_call_options(),
            )
            .await?;
        if response.success {
            Ok(response)
        } else {
            Err(Error::from_reason(
                "WebView web-page-snapshot failed (page not loaded or snapshot error)",
            ))
        }
    }

    /// Captures the current page as a base64-encoded PNG image with its dimensions.
    ///
    /// The ArkTS side uses the same `webPageSnapshot` retry+timeout wrapper as
    /// [`WebviewHandle::web_page_snapshot`], then packs the PixelMap as PNG via
    /// `image.ImagePacker`. The PixelMap and ImagePacker are released on the ArkTS side.
    pub async fn capture_webview(&self) -> Result<WebviewCaptureResponse> {
        self.client
            .call_with_options::<_, WebviewCaptureResponse>(
                "capture-webview",
                self.controller_request(),
                snapshot_call_options(),
            )
            .await
    }

    /// Reads the color of a single pixel at snapshot coordinates (x, y).
    ///
    /// Both coordinates are pixel offsets into the snapshot, i.e. the same coordinate
    /// system as the width/height returned by [`WebviewHandle::capture_webview`].
    /// Coordinates outside the snapshot surface reject with a structured error.
    pub async fn pick_color(&self, x: u32, y: u32) -> Result<WebviewPickColorResponse> {
        let mut request = self.controller_request();
        request.x = Some(x as f64);
        request.y = Some(y as f64);
        self.client
            .call_with_options::<_, WebviewPickColorResponse>(
                "pick-color",
                request,
                snapshot_call_options(),
            )
            .await
    }
    ///
    /// OHOS recommends setting the user agent in `onControllerAttached`; runtime dynamic
    /// setting is supported but may probabilistically fail. The ArkTS side wraps this in
    /// try-catch.
    pub async fn set_user_agent(&self, user_agent: impl Into<String>) -> Result<()> {
        self.client
            .call::<_, WebviewAcknowledgement>(
                "set-user-agent",
                WebviewUserAgentRequest {
                    id: self.id.clone(),
                    user_agent: user_agent.into(),
                },
            )
            .await?
            .ensure()
    }

    /// Updates document preferences in place; await this before the next navigation.
    /// Use [`Self::set_user_agent`] to change the user agent independently.
    pub async fn update_document_options(
        &self,
        options: WebviewDocumentOptionsRequest,
    ) -> Result<()> {
        self.client
            .call::<_, WebviewAcknowledgement>(
                "update-document-options",
                options.for_controller(&self.id)?,
            )
            .await?
            .ensure()
    }

    /// Evaluates JavaScript in the currently loaded page and returns its string result.
    ///
    /// This is asynchronous because ArkWeb runs `runJavaScript` and its completion callback on
    /// the UI thread. `None` is the platform representation of a script with no return value.
    pub async fn evaluate_script(&self, script: impl Into<String>) -> Result<Option<String>> {
        let response = self
            .client
            .call::<_, WebviewScriptResponse>(
                "evaluate-script",
                WebviewScriptRequest {
                    id: self.id.clone(),
                    script: script.into(),
                    timeout_ms: None,
                },
            )
            .await?;
        Ok(response.result)
    }

    /// Callback-shaped convenience for callers migrating from the former controller API.
    pub async fn evaluate_script_with_callback<F>(
        &self,
        script: impl Into<String>,
        callback: F,
    ) -> Result<()>
    where
        F: FnOnce(Option<String>) + Send,
    {
        callback(self.evaluate_script(script).await?);
        Ok(())
    }

    pub async fn evaluate_async_script(
        &self,
        script: impl Into<String>,
    ) -> Result<WebviewAsyncScriptResponse> {
        self.evaluate_async_script_with_timeout(script, 55_000)
            .await
    }

    pub async fn evaluate_async_script_with_timeout(
        &self,
        script: impl Into<String>,
        timeout_ms: u32,
    ) -> Result<WebviewAsyncScriptResponse> {
        if timeout_ms == 0 {
            return Err(Error::from_reason(
                "WebView async script timeout must be positive",
            ));
        }
        let clamped = timeout_ms.clamp(100, 300_000);
        self.client
            .call_with_options::<WebviewScriptRequest, WebviewAsyncScriptResponse>(
                "evaluate-async-script",
                WebviewScriptRequest {
                    id: self.id.clone(),
                    script: script.into(),
                    timeout_ms: Some(clamped),
                },
                async_script_call_options(clamped),
            )
            .await
    }

    pub async fn reload_ignore_cache(&self) -> Result<()> {
        self.acknowledge("reload-ignore-cache", self.controller_request())
            .await
    }

    pub async fn serialize_state(&self) -> Result<Option<String>> {
        Ok(self
            .client
            .call::<WebviewControllerRequest, WebviewStateResponse>(
                "serialize-state",
                self.controller_request(),
            )
            .await?
            .state_base64)
    }

    pub async fn restore_state(&self, state_base64: impl Into<String>) -> Result<bool> {
        Ok(self
            .client
            .call::<WebviewRestoreStateRequest, WebviewBooleanResponse>(
                "restore-state",
                WebviewRestoreStateRequest {
                    id: self.id.clone(),
                    state_base64: state_base64.into(),
                },
            )
            .await?
            .value)
    }

    pub async fn set_audio_muted(&self, muted: bool) -> Result<()> {
        self.client
            .call::<WebviewAudioMutedRequest, WebviewAcknowledgement>(
                "set-audio-muted",
                WebviewAudioMutedRequest {
                    id: self.id.clone(),
                    muted,
                },
            )
            .await?
            .ensure()
    }
}

#[napi(object)]
#[derive(Clone, Debug)]
/// Response carrying the created controller's module-local id.
pub struct WebviewCreateResponse {
    /// Echo of the request id (verified by the caller).
    pub id: String,
}

impl_bridge_napi_type!(WebviewCreateResponse, "ohos.webview.CreateResponse");

#[napi(object)]
#[derive(Clone, Debug)]
/// Request to evaluate one JavaScript snippet in a WebView.
pub struct WebviewScriptRequest {
    /// Module-local WebView id that evaluates the script.
    pub id: String,
    /// JavaScript source to evaluate.
    pub script: String,
    /// Optional execution timeout in milliseconds (used by `evaluate-async-script`).
    pub timeout_ms: Option<u32>,
}

impl_bridge_napi_type!(WebviewScriptRequest, "ohos.webview.ScriptRequest");

#[napi(object)]
#[derive(Clone, Debug)]
/// Result of one JavaScript evaluation.
pub struct WebviewScriptResponse {
    /// Stringified evaluation result; `None` when the script produced no value.
    pub result: Option<String>,
}

impl_bridge_napi_type!(WebviewScriptResponse, "ohos.webview.ScriptResponse");

#[napi(object)]
#[derive(Clone, Debug)]
pub struct WebviewAsyncScriptResponse {
    pub ok: bool,
    pub value: Option<String>,
    pub error: Option<String>,
    pub is_syntax_error: bool,
}

impl_bridge_napi_type!(
    WebviewAsyncScriptResponse,
    "ohos.webview.AsyncScriptResponse"
);

#[napi(object)]
#[derive(Clone, Debug)]
pub struct WebviewStateResponse {
    pub state_base64: Option<String>,
}

impl_bridge_napi_type!(WebviewStateResponse, "ohos.webview.StateResponse");

#[napi(object)]
#[derive(Clone, Debug)]
pub struct WebviewRestoreStateRequest {
    pub id: String,
    pub state_base64: String,
}

impl_bridge_napi_type!(
    WebviewRestoreStateRequest,
    "ohos.webview.RestoreStateRequest"
);

#[napi(object)]
#[derive(Clone, Debug)]
pub struct WebviewAudioMutedRequest {
    pub id: String,
    pub muted: bool,
}

impl_bridge_napi_type!(WebviewAudioMutedRequest, "ohos.webview.AudioMutedRequest");

#[napi(object)]
#[derive(Clone, Debug)]
/// Multi-purpose controller request; each action reads only the fields it
/// needs (`None` fields are ignored), so one wire shape serves all actions.
pub struct WebviewControllerRequest {
    /// Module-local WebView id the action targets.
    pub id: String,
    /// Visibility override used by `set-visible`.
    pub visible: Option<bool>,
    /// Background color used by `set-background-color`.
    pub color: Option<String>,
    /// Target URL used by `load-url` / `load-url-with-headers`.
    pub url: Option<String>,
    /// HTML document used by `load-html`.
    pub html: Option<String>,
    /// Extra HTTP headers used by `load-url-with-headers`.
    pub headers: Option<BTreeMap<String, String>>,
    /// Zoom factor used by `set-zoom`.
    pub zoom: Option<f64>,
    /// Optional bounds x position (vp). Used by the `set-bounds` action.
    pub x: Option<f64>,
    /// Optional bounds y position (vp). Used by the `set-bounds` action.
    pub y: Option<f64>,
    /// Optional bounds width (vp). Used by the `set-bounds` action.
    pub width: Option<f64>,
    /// Optional bounds height (vp). Used by the `set-bounds` action.
    pub height: Option<f64>,
}

impl_bridge_napi_type!(WebviewControllerRequest, "ohos.webview.ControllerRequest");

#[napi(object)]
#[derive(Clone, Debug)]
/// String payload response for controller reads.
pub struct WebviewStringResponse {
    /// String value of the action result (URL read, script result, ...).
    pub value: Option<String>,
}

impl_bridge_napi_type!(WebviewStringResponse, "ohos.webview.StringResponse");

#[napi(object)]
#[derive(Clone, Debug)]
pub struct WebviewBooleanResponse {
    pub value: bool,
}

impl_bridge_napi_type!(WebviewBooleanResponse, "ohos.webview.BooleanResponse");

#[napi(object)]
#[derive(Clone, Debug)]
/// Generic acknowledgement for controller actions.
pub struct WebviewAcknowledgement {
    /// `true` when the ArkTS side accepted the operation.
    pub accepted: bool,
}

impl_bridge_napi_type!(WebviewAcknowledgement, "ohos.webview.Acknowledgement");

impl WebviewAcknowledgement {
    fn ensure(self) -> Result<()> {
        if self.accepted {
            Ok(())
        } else {
            Err(Error::from_reason(
                "WebView plugin rejected the requested operation",
            ))
        }
    }
}

#[cfg(test)]
mod tests {
    use super::*;
    use openharmony_ability::BridgeNapiType;

    #[test]
    fn viewport_rejects_invalid_geometry_and_accepts_occlusion() {
        let r = WebviewRegion {
            x: 0.0,
            y: 0.0,
            width: 100.0,
            height: 50.0,
        };
        let mut request = WebviewViewportRequest {
            id: "view".into(),
            frame: r.clone(),
            clip: r,
            input_regions: vec![],
        };
        assert!(request.validate().is_ok());
        request.frame.width = 0.0;
        assert!(request.validate().is_err());
        request.frame.width = 100.0;
        request.clip.x = f64::NAN;
        assert!(request.validate().is_err());
        request.clip.x = 0.0;
        request.input_regions = vec![request.clip.clone(); 257];
        assert!(request.validate().is_err());
    }

    #[test]
    fn cookie_sync_plugin_uses_a_stable_named_napi_contract() {
        assert_eq!(
            <WebviewCookieFetchRequest as BridgeNapiType>::TYPE_NAME,
            "ohos.webview.CookieFetchRequest"
        );
        assert_eq!(
            <WebviewCookieFetchResponse as BridgeNapiType>::TYPE_NAME,
            "ohos.webview.CookieFetchResponse"
        );
        assert_eq!(
            <WebviewCookieBridgePlugin as BridgePlugin>::ID,
            "ohos.webview-cookie"
        );
        assert!(<WebviewCookieBridgePlugin as BridgePlugin>::REQUIRED_CONTEXTS.is_empty());
        assert_eq!(
            WebviewCookieFetchRequest {
                url: "https://example.test".to_owned(),
                incognito: None,
            }
            .url,
            "https://example.test"
        );
        // #188: the optional store selector rides on the request; Some(true)
        // is the only wire-observed value (wry forwards its creation flag).
        let incognito_request = WebviewCookieFetchRequest {
            url: "https://example.test".to_owned(),
            incognito: Some(true),
        };
        assert_eq!(incognito_request.incognito, Some(true));
    }

    #[test]
    fn native_webview_uses_named_target_contracts() {
        assert_eq!(
            WebviewCookiesResponse::TYPE_NAME,
            "ohos.webview.CookiesResponse"
        );
        assert_eq!(
            WebviewNativeCreateRequest::TYPE_NAME,
            "ohos.webview.NativeCreateRequest"
        );
        assert_eq!(
            NativeWebviewSettings::TYPE_NAME,
            "ohos.webview.NativeSettings"
        );
        assert_eq!(NativeWebviewEvent::TYPE_NAME, "ohos.webview.NativeEvent");
        assert_eq!(
            NativeWebviewControllerEvent::TYPE_NAME,
            "ohos.webview.NativeControllerEvent"
        );
        assert_eq!(
            WebviewEventAcknowledgement::TYPE_NAME,
            "ohos.webview.EventAcknowledgement"
        );
    }

    #[test]
    fn create_request_retains_optional_value_semantics() {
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
        assert!(request.headers.is_none());
        assert_eq!(request.transparent, Some(true));
        assert_eq!(request.dom_storage_access, Some(true));
        assert_eq!(request.incognito, Some(true));
        assert_eq!(request.native_keyboard, Some(true));
    }

    #[test]
    fn create_request_defaults_to_session_root_mount() {
        let request = WebviewCreateRequest::new("webview").html("<p>hi</p>");
        assert!(request.parent_handle.is_none());
    }

    #[test]
    fn create_request_accepts_optional_clipboard_and_drag_fields() {
        let request = WebviewCreateRequest::new("webview").url("https://example.test");
        assert!(request.clipboard.is_none());
        assert!(request.zoom_hotkeys.is_none());
        assert!(request.drag_drop_overlay.is_none());
        assert!(request.underlay.is_none());
        let underlay = request.underlay(true);
        assert_eq!(underlay.underlay, Some(true));
    }

    #[test]
    fn webview_id_remains_an_opaque_business_identifier() {
        let request = WebviewCreateRequest::new("window 2 / detail#1").html("<p>hi</p>");
        assert!(request.validate().is_ok());
    }

    #[test]
    fn controller_event_separates_business_id_from_process_native_tag() {
        let identity = controller_identity(WebviewControllerEvent {
            id: "detail".to_owned(),
            native_tag: "ohos.webview.bridge-1.demo-native.7".to_owned(),
        })
        .unwrap();
        assert_eq!(identity.0, "detail");
        assert_eq!(identity.1, "ohos.webview.bridge-1.demo-native.7");
        assert!(controller_identity(WebviewControllerEvent {
            id: "detail".to_owned(),
            native_tag: " ".to_owned(),
        })
        .is_err());
    }

    // ─── arkweb_engine_version (issue Eulogizethesun/tauri#116) ────────────────────

    #[test]
    fn arkweb_version_name_maps_official_enum_values() {
        // native_interface_arkweb.h: SYSTEM_DEFAULT=0, ARKWEB_M114=1,
        // ARKWEB_M132=2, ARKWEB_EVERGREEN=99999; ARKWEB_M144=3 per the API 26
        // reference (not yet in the local sysroot header - forward-compatible).
        assert_eq!(arkweb_version_capi::version_name(0), "SYSTEM_DEFAULT");
        assert_eq!(arkweb_version_capi::version_name(1), "M114");
        assert_eq!(arkweb_version_capi::version_name(2), "M132");
        assert_eq!(arkweb_version_capi::version_name(3), "M144");
        assert_eq!(arkweb_version_capi::version_name(99999), "ARKWEB_EVERGREEN");
    }

    #[test]
    fn arkweb_version_name_reports_future_generations_losslessly() {
        assert_eq!(
            arkweb_version_capi::version_name(4),
            "ArkWebEngineVersion(4)"
        );
        assert_eq!(
            arkweb_version_capi::version_name(-1),
            "ArkWebEngineVersion(-1)"
        );
    }

    /// Device-side assertion (issue #116's requested test): the live query
    /// must return a known kernel-generation label, optionally suffixed with
    /// " (evergreen)". Deliberately a set-membership check, NOT a literal
    /// "M132" - the label is firmware-scoped (an unpinned engine reports
    /// SYSTEM_DEFAULT; API 26 systems report M144/evergreen variants), so a
    /// literal assert would fail on exactly the devices the issue expects to
    /// pass. Runs via the ohos-rust-ut device harness (PACKAGE=
    /// openharmony-ability-plugin-webview); on systems below API 20 the C API
    /// is absent by design and this returns Err.
    #[test]
    fn arkweb_engine_version_returns_a_known_generation_label() {
        let Ok(version) = arkweb_engine_version() else {
            // Below API 20: dlopen/dlsym degrades to Err (see api()). The
            // error reason must still name the actual cause.
            let err = arkweb_engine_version().unwrap_err();
            assert!(
                err.to_string().contains("libohweb.so"),
                "unexpected error: {err}"
            );
            return;
        };
        let base = version.strip_suffix(" (evergreen)").unwrap_or(&version);
        let known = matches!(
            base,
            "M114" | "M132" | "M144" | "ARKWEB_EVERGREEN" | "SYSTEM_DEFAULT"
        ) || base.starts_with("ArkWebEngineVersion(");
        assert!(
            known,
            "arkweb_engine_version returned an unrecognized label: {version}"
        );
    }

    #[test]
    fn document_options_select_only_the_receiving_controller() {
        assert_eq!(
            WebviewDocumentOptionsRequest::default()
                .for_controller("same")
                .unwrap()
                .id,
            "same"
        );
        let matching = WebviewDocumentOptionsRequest {
            id: "same".into(),
            ..Default::default()
        };
        assert!(matching.for_controller("same").is_ok());
        let conflicting = WebviewDocumentOptionsRequest {
            id: "other".into(),
            ..Default::default()
        };
        assert!(conflicting.for_controller("same").is_err());
    }

    #[test]
    fn webview_actions_have_named_napi_contracts() {
        assert_eq!(
            <WebviewPointerEventsRequest as BridgeNapiType>::TYPE_NAME,
            "ohos.webview.PointerEventsRequest"
        );
        assert_eq!(
            <WebviewPointerEvent as BridgeNapiType>::TYPE_NAME,
            "ohos.webview.PointerEvent"
        );
        assert_eq!(
            WebviewDocumentOptionsRequest::TYPE_NAME,
            "ohos.webview.DocumentOptionsRequest"
        );
        assert_eq!(
            <WebviewCreateRequest as BridgeNapiType>::TYPE_NAME,
            "ohos.webview.CreateRequest"
        );
        assert_eq!(
            <WebviewCreateResponse as BridgeNapiType>::TYPE_NAME,
            "ohos.webview.CreateResponse"
        );
        assert_eq!(
            <WebviewControllerRequest as BridgeNapiType>::TYPE_NAME,
            "ohos.webview.ControllerRequest"
        );
        assert_eq!(
            <WebviewAcknowledgement as BridgeNapiType>::TYPE_NAME,
            "ohos.webview.Acknowledgement"
        );
        assert_eq!(
            <WebviewScriptRequest as BridgeNapiType>::TYPE_NAME,
            "ohos.webview.ScriptRequest"
        );
        assert_eq!(
            <WebviewScriptResponse as BridgeNapiType>::TYPE_NAME,
            "ohos.webview.ScriptResponse"
        );
        assert_eq!(
            <WebviewStringResponse as BridgeNapiType>::TYPE_NAME,
            "ohos.webview.StringResponse"
        );
        assert_eq!(
            <WebviewBooleanResponse as BridgeNapiType>::TYPE_NAME,
            "ohos.webview.BooleanResponse"
        );
        assert_eq!(
            <WebviewEngineLifecycleEvent as BridgeNapiType>::TYPE_NAME,
            "ohos.webview.EngineLifecycleEvent"
        );
        assert_eq!(
            <WebviewSchemeDeclaration as BridgeNapiType>::TYPE_NAME,
            "ohos.webview.SchemeDeclaration"
        );
        assert_eq!(
            <WebviewEngineLifecycleResponse as BridgeNapiType>::TYPE_NAME,
            "ohos.webview.EngineLifecycleResponse"
        );
        assert_eq!(
            <WebviewControllerEvent as BridgeNapiType>::TYPE_NAME,
            "ohos.webview.ControllerEvent"
        );
        assert_eq!(
            <WebviewNavigationRequest as BridgeNapiType>::TYPE_NAME,
            "ohos.webview.NavigationRequest"
        );
        assert_eq!(
            <WebviewNavigationResponse as BridgeNapiType>::TYPE_NAME,
            "ohos.webview.NavigationResponse"
        );
        assert_eq!(
            <WebviewDownloadStartRequest as BridgeNapiType>::TYPE_NAME,
            "ohos.webview.DownloadStartRequest"
        );
        assert_eq!(
            <WebviewDownloadStartResponse as BridgeNapiType>::TYPE_NAME,
            "ohos.webview.DownloadStartResponse"
        );
        assert_eq!(
            <WebviewDownloadEndEvent as BridgeNapiType>::TYPE_NAME,
            "ohos.webview.DownloadEndEvent"
        );
        assert_eq!(
            <WebviewTitleChangeEvent as BridgeNapiType>::TYPE_NAME,
            "ohos.webview.TitleChangeEvent"
        );
        assert_eq!(
            <WebviewScaleChangeEvent as BridgeNapiType>::TYPE_NAME,
            "ohos.webview.ScaleChangeEvent"
        );
        assert_eq!(
            <WebviewFullScreenChangeEvent as BridgeNapiType>::TYPE_NAME,
            "ohos.webview.FullScreenChangeEvent"
        );
        assert_eq!(
            <WebviewEventAcknowledgement as BridgeNapiType>::TYPE_NAME,
            "ohos.webview.EventAcknowledgement"
        );
        assert_eq!(
            <WebviewPrintRequest as BridgeNapiType>::TYPE_NAME,
            "ohos.webview.PrintRequest"
        );
        assert_eq!(
            <WebviewPrintResponse as BridgeNapiType>::TYPE_NAME,
            "ohos.webview.PrintResponse"
        );
        assert_eq!(
            <WebviewUserAgentRequest as BridgeNapiType>::TYPE_NAME,
            "ohos.webview.UserAgentRequest"
        );
        assert_eq!(
            <WebviewDragEvent as BridgeNapiType>::TYPE_NAME,
            "ohos.webview.DragEvent"
        );
        assert_eq!(
            <WebviewDropEvent as BridgeNapiType>::TYPE_NAME,
            "ohos.webview.DropEvent"
        );
        assert_eq!(
            <WebviewNewWindowRequest as BridgeNapiType>::TYPE_NAME,
            "ohos.webview.NewWindowRequest"
        );
        assert_eq!(
            <WebviewNewWindowResponse as BridgeNapiType>::TYPE_NAME,
            "ohos.webview.NewWindowResponse"
        );
        assert_eq!(
            <WebviewPageEvent as BridgeNapiType>::TYPE_NAME,
            "ohos.webview.PageEvent"
        );
        assert_eq!(
            <WebviewHttpsInterceptRequest as BridgeNapiType>::TYPE_NAME,
            "ohos.webview.HttpsInterceptRequest"
        );
        assert_eq!(
            <WebviewHttpsInterceptResponse as BridgeNapiType>::TYPE_NAME,
            "ohos.webview.HttpsInterceptResponse"
        );
        assert_eq!(
            <WebviewRegisterHttpsInterceptRequest as BridgeNapiType>::TYPE_NAME,
            "ohos.webview.RegisterHttpsInterceptRequest"
        );
        assert_eq!(
            <WebviewAsyncScriptResponse as BridgeNapiType>::TYPE_NAME,
            "ohos.webview.AsyncScriptResponse"
        );
        assert_eq!(
            <WebviewStateResponse as BridgeNapiType>::TYPE_NAME,
            "ohos.webview.StateResponse"
        );
        assert_eq!(
            <WebviewRestoreStateRequest as BridgeNapiType>::TYPE_NAME,
            "ohos.webview.RestoreStateRequest"
        );
        assert_eq!(
            <WebviewAudioMutedRequest as BridgeNapiType>::TYPE_NAME,
            "ohos.webview.AudioMutedRequest"
        );
        assert_eq!(
            <WebviewLoadErrorEvent as BridgeNapiType>::TYPE_NAME,
            "ohos.webview.LoadErrorEvent"
        );
        assert_eq!(
            <NativeWebviewKeyEvent as BridgeNapiType>::TYPE_NAME,
            "ohos.webview.NativeKeyEvent"
        );
        assert_eq!(
            <WebviewAudioStateEvent as BridgeNapiType>::TYPE_NAME,
            "ohos.webview.AudioStateEvent"
        );
        assert_eq!(
            <WebviewRenderExitedEvent as BridgeNapiType>::TYPE_NAME,
            "ohos.webview.RenderExitedEvent"
        );
        assert_eq!(
            <WebviewPermissionRequestEvent as BridgeNapiType>::TYPE_NAME,
            "ohos.webview.PermissionRequestEvent"
        );
        assert_eq!(
            <WebviewResolvePermissionRequest as BridgeNapiType>::TYPE_NAME,
            "ohos.webview.ResolvePermissionRequest"
        );
        assert_eq!(
            <WebviewHttpAuthRequestEvent as BridgeNapiType>::TYPE_NAME,
            "ohos.webview.HttpAuthRequestEvent"
        );
        assert_eq!(
            <WebviewResolveHttpAuthRequest as BridgeNapiType>::TYPE_NAME,
            "ohos.webview.ResolveHttpAuthRequest"
        );
        assert_eq!(
            <WebviewSslErrorEvent as BridgeNapiType>::TYPE_NAME,
            "ohos.webview.SslErrorEvent"
        );
        assert_eq!(
            <WebviewResolveSslErrorRequest as BridgeNapiType>::TYPE_NAME,
            "ohos.webview.ResolveSslErrorRequest"
        );
        assert_eq!(
            <WebviewResolveDownloadRequest as BridgeNapiType>::TYPE_NAME,
            "ohos.webview.ResolveDownloadRequest"
        );
    }

    #[test]
    fn engine_events_are_ability_scoped_but_controller_events_require_ui() {
        let plugin = WebviewBridgePlugin::new();
        assert_eq!(
            plugin.required_contexts_for_main_thread_event(SEAL_ENGINE_SCHEMES_EVENT),
            &[BridgeContextRequirement::Ability]
        );
        assert_eq!(
            plugin.required_contexts_for_main_thread_event(BEFORE_ENGINE_INIT_EVENT),
            &[BridgeContextRequirement::Ability]
        );
        assert_eq!(
            plugin.required_contexts_for_main_thread_event(ENGINE_INITIALIZED_EVENT),
            &[BridgeContextRequirement::Ability]
        );
        assert_eq!(
            plugin.required_contexts_for_main_thread_event(CONTROLLER_ATTACHED_EVENT),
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

    // ── expect_engine_phase ───────────────────────────────────────────────

    #[test]
    fn expect_engine_phase_matches() {
        let event = WebviewEngineLifecycleEvent {
            phase: "before-init".to_string(),
            schemes: vec![],
        };
        assert!(expect_engine_phase(&event, "before-init").is_ok());
    }

    #[test]
    fn expect_engine_phase_mismatch_returns_error() {
        let event = WebviewEngineLifecycleEvent {
            phase: "initialized".to_string(),
            schemes: vec![],
        };
        assert!(expect_engine_phase(&event, "before-init").is_err());
    }

    // ── engine_scheme_pairs ──────────────────────────────────────────────

    #[test]
    fn engine_scheme_pairs_extracts_scheme_and_options() {
        let event = WebviewEngineLifecycleEvent {
            phase: "before-init".to_string(),
            schemes: vec![
                WebviewSchemeDeclaration {
                    scheme: "tauri".to_string(),
                    options: 1,
                },
                WebviewSchemeDeclaration {
                    scheme: "myapp".to_string(),
                    options: 2,
                },
            ],
        };
        let pairs = engine_scheme_pairs(&event);
        assert_eq!(pairs.len(), 2);
        assert_eq!(pairs[0], ("tauri".to_string(), 1u32));
        assert_eq!(pairs[1], ("myapp".to_string(), 2u32));
    }

    #[test]
    fn engine_scheme_pairs_empty_schemes() {
        let event = WebviewEngineLifecycleEvent {
            phase: "before-init".to_string(),
            schemes: vec![],
        };
        assert!(engine_scheme_pairs(&event).is_empty());
    }

    // -- #192 get-url sync plugin (ohos.webview-url) ---------------------

    /// UT for #192: the get-url sync plugin keeps the cookie-sync contract -
    /// MainThreadSync mode, no context requirements, and its own plugin ID so
    /// the sync bridge can address it independently of the cookie plugin.
    /// # Brief: assert ID, REQUIRED_CONTEXTS parity, and the new wire type names.
    #[test]
    fn url_sync_plugin_contract_matches_cookie_sync_precedent() {
        assert_eq!(WebviewUrlBridgePlugin::ID, "ohos.webview-url");
        assert_eq!(WebviewCookieBridgePlugin::ID, "ohos.webview-cookie");
        assert_eq!(
            <WebviewUrlBridgePlugin as BridgePlugin>::REQUIRED_CONTEXTS,
            <WebviewCookieBridgePlugin as BridgePlugin>::REQUIRED_CONTEXTS,
        );
        assert_eq!(
            <WebviewUrlGetRequest as BridgeNapiType>::TYPE_NAME,
            "ohos.webview.UrlGetRequest"
        );
        assert_eq!(
            <WebviewUrlGetResponse as BridgeNapiType>::TYPE_NAME,
            "ohos.webview.UrlGetResponse"
        );
    }
}

#[cfg(test)]
mod default_store_contract_tests {
    use super::*;
    #[test]
    fn named_default_store_contracts() {
        assert_eq!(
            WebviewDefaultStoreRequest::TYPE_NAME,
            "ohos.webview.DefaultStoreRequest"
        );
        assert_eq!(
            WebviewDefaultSetCookieRequest::TYPE_NAME,
            "ohos.webview.DefaultSetCookieRequest"
        );
    }
}
