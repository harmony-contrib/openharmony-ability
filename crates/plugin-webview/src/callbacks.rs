//! Rust-owned WebView callback declarations.
//!
//! The registry stores only Rust closures keyed by module-local WebView ID. ArkTS receives a boolean
//! subscription snapshot as part of create, then invokes every ArkWeb callback through a scoped
//! named N-API event. No ArkTS Function, ObjectRef, or JSON event payload is kept by Rust.

use std::{
    collections::BTreeMap,
    sync::{Arc, LazyLock, RwLock},
};

use napi_ohos::{Error, Result};

use super::{
    controller, NativeWebviewKeyEvent, WebviewAudioStateEvent, WebviewCallbackOptions,
    WebviewControllerEvent, WebviewDownloadEndEvent, WebviewDownloadStartRequest,
    WebviewDownloadStartResponse, WebviewDragEvent, WebviewDropEvent, WebviewFullScreenChangeEvent,
    WebviewHttpAuthRequestEvent, WebviewHttpsInterceptRequest, WebviewHttpsInterceptResponse,
    WebviewLoadErrorEvent, WebviewNavigationRequest, WebviewNavigationResponse,
    WebviewNewWindowRequest, WebviewNewWindowResponse, WebviewPageEvent,
    WebviewPermissionRequestEvent, WebviewPointerEvent, WebviewRenderExitedEvent,
    WebviewScaleChangeEvent, WebviewSslErrorEvent, WebviewTitleChangeEvent,
};

type NavigationCallback = Arc<dyn Fn(WebviewNavigationRequest) -> bool + Send + Sync + 'static>;
type DownloadStartCallback = Arc<
    dyn Fn(WebviewDownloadStartRequest) -> WebviewDownloadStartResponse + Send + Sync + 'static,
>;
type DownloadEndCallback = Arc<dyn Fn(WebviewDownloadEndEvent) + Send + Sync + 'static>;
type TitleChangeCallback = Arc<dyn Fn(WebviewTitleChangeEvent) + Send + Sync + 'static>;
type ScaleChangeCallback = Arc<dyn Fn(WebviewScaleChangeEvent) + Send + Sync + 'static>;
type FullscreenChangeCallback = Arc<dyn Fn(WebviewFullScreenChangeEvent) + Send + Sync + 'static>;
type DragEnterCallback = Arc<dyn Fn(WebviewDragEvent) + Send + Sync + 'static>;
type DragOverCallback = Arc<dyn Fn(WebviewDragEvent) + Send + Sync + 'static>;
type DragDropCallback = Arc<dyn Fn(WebviewDropEvent) + Send + Sync + 'static>;
type DragLeaveCallback = Arc<dyn Fn(WebviewDragEvent) + Send + Sync + 'static>;
type NewWindowCallback = Arc<dyn Fn(WebviewNewWindowRequest) -> bool + Send + Sync + 'static>;
type PointerDownCallback = Arc<dyn Fn(WebviewPointerEvent) + Send + Sync + 'static>;
type PageBeginCallback = Arc<dyn Fn(WebviewPageEvent) + Send + Sync + 'static>;
type PageEndCallback = Arc<dyn Fn(WebviewPageEvent) + Send + Sync + 'static>;
type CloseWindowCallback = Arc<dyn Fn() + Send + Sync + 'static>;
type HttpsInterceptCallback = Arc<
    dyn Fn(WebviewHttpsInterceptRequest) -> WebviewHttpsInterceptResponse + Send + Sync + 'static,
>;
type LoadErrorCallback = Arc<dyn Fn(WebviewLoadErrorEvent) + Send + Sync + 'static>;
type KeyEventCallback = Arc<dyn Fn(NativeWebviewKeyEvent) + Send + Sync + 'static>;
type AudioStateCallback = Arc<dyn Fn(WebviewAudioStateEvent) + Send + Sync + 'static>;
type WindowExitCallback = Arc<dyn Fn(WebviewControllerEvent) + Send + Sync + 'static>;
type RenderExitedCallback = Arc<dyn Fn(WebviewRenderExitedEvent) + Send + Sync + 'static>;
type PermissionRequestCallback = Arc<dyn Fn(WebviewPermissionRequestEvent) + Send + Sync + 'static>;
type HttpAuthRequestCallback = Arc<dyn Fn(WebviewHttpAuthRequestEvent) + Send + Sync + 'static>;
type SslErrorCallback = Arc<dyn Fn(WebviewSslErrorEvent) + Send + Sync + 'static>;

/// URL prefixes that route to the close-window callback instead of the navigation callback.
const CLOSE_WINDOW_URL_PREFIXES: &[&str] = &["close-window.invalid", "http://close-window.invalid"];

#[derive(Default, Clone)]
struct WebviewCallbacks {
    navigation: Option<NavigationCallback>,
    download_start: Option<DownloadStartCallback>,
    download_end: Option<DownloadEndCallback>,
    title_change: Option<TitleChangeCallback>,
    scale_change: Option<ScaleChangeCallback>,
    fullscreen_change: Option<FullscreenChangeCallback>,
    drag_enter: Option<DragEnterCallback>,
    drag_over: Option<DragOverCallback>,
    drag_drop: Option<DragDropCallback>,
    drag_leave: Option<DragLeaveCallback>,
    new_window: Option<NewWindowCallback>,
    pointer_down: Option<PointerDownCallback>,
    page_begin: Option<PageBeginCallback>,
    page_end: Option<PageEndCallback>,
    close_window: Option<CloseWindowCallback>,
    https_intercept: Option<HttpsInterceptCallback>,
    load_error: Option<LoadErrorCallback>,
    key_event: Option<KeyEventCallback>,
    audio_state: Option<AudioStateCallback>,
    window_exit: Option<WindowExitCallback>,
    render_exited: Option<RenderExitedCallback>,
    permission_request: Option<PermissionRequestCallback>,
    http_auth_request: Option<HttpAuthRequestCallback>,
    ssl_error: Option<SslErrorCallback>,
}

impl WebviewCallbacks {
    fn options(&self) -> WebviewCallbackOptions {
        WebviewCallbackOptions {
            navigation_intercept: self.navigation.is_some() || self.close_window.is_some(),
            download_start: self.download_start.is_some(),
            download_end: self.download_end.is_some(),
            title_change: self.title_change.is_some(),
            scale_change: self.scale_change.is_some(),
            full_screen_change: self.fullscreen_change.is_some(),
            drag_drop: self.drag_enter.is_some()
                || self.drag_over.is_some()
                || self.drag_drop.is_some()
                || self.drag_leave.is_some(),
            new_window: self.new_window.is_some(),
            page_begin: self.page_begin.is_some(),
            page_end: self.page_end.is_some(),
            load_error: self.load_error.is_some(),
            key_event: self.key_event.is_some(),
            audio_state: self.audio_state.is_some(),
            window_exit: self.window_exit.is_some(),
            render_exited: self.render_exited.is_some(),
            permission_request: self.permission_request.is_some(),
            http_auth_request: self.http_auth_request.is_some(),
            ssl_error: self.ssl_error.is_some(),
        }
    }

    fn is_empty(&self) -> bool {
        self.navigation.is_none()
            && self.download_start.is_none()
            && self.download_end.is_none()
            && self.title_change.is_none()
            && self.scale_change.is_none()
            && self.fullscreen_change.is_none()
            && self.drag_enter.is_none()
            && self.drag_over.is_none()
            && self.drag_drop.is_none()
            && self.drag_leave.is_none()
            && self.new_window.is_none()
            && self.pointer_down.is_none()
            && self.page_begin.is_none()
            && self.page_end.is_none()
            && self.close_window.is_none()
            && self.https_intercept.is_none()
            && self.load_error.is_none()
            && self.key_event.is_none()
            && self.audio_state.is_none()
            && self.window_exit.is_none()
            && self.render_exited.is_none()
            && self.permission_request.is_none()
            && self.http_auth_request.is_none()
            && self.ssl_error.is_none()
    }
}

static CALLBACKS: LazyLock<RwLock<BTreeMap<String, WebviewCallbacks>>> =
    LazyLock::new(|| RwLock::new(BTreeMap::new()));

/// Builder for Rust-owned WebView lifecycle and platform callbacks.
///
/// Build this before WebviewClient::create. Calling build for the same ID replaces the previous
/// declaration and callback declarations remain valid across a remove and create cycle.
#[derive(Default)]
pub struct WebviewCallbacksBuilder {
    webview_id: String,
    callbacks: WebviewCallbacks,
}

impl WebviewCallbacksBuilder {
    /// Creates a callback builder scoped to the given module-local WebView id.
    pub fn new(webview_id: impl Into<String>) -> Self {
        Self {
            webview_id: webview_id.into(),
            callbacks: WebviewCallbacks::default(),
        }
    }

    /// Decides whether ArkWeb should intercept a navigation. The callback runs synchronously on
    /// the active N-API main-thread callback and must return promptly.
    pub fn on_navigation_request<F>(mut self, callback: F) -> Self
    where
        F: Fn(WebviewNavigationRequest) -> bool + Send + Sync + 'static,
    {
        self.callbacks.navigation = Some(Arc::new(callback));
        self
    }

    /// Admits, cancels, or redirects a download before ArkWeb starts it. The callback runs
    /// synchronously on the active N-API main-thread callback and must return promptly.
    pub fn on_download_start<F>(mut self, callback: F) -> Self
    where
        F: Fn(WebviewDownloadStartRequest) -> WebviewDownloadStartResponse + Send + Sync + 'static,
    {
        self.callbacks.download_start = Some(Arc::new(callback));
        self
    }

    /// Receives successful and failed download completion notifications on the active N-API
    /// callback. It has no platform decision response, but should still return promptly.
    pub fn on_download_end<F>(mut self, callback: F) -> Self
    where
        F: Fn(WebviewDownloadEndEvent) + Send + Sync + 'static,
    {
        self.callbacks.download_end = Some(Arc::new(callback));
        self
    }

    /// Receives page title updates on the active N-API callback and should return promptly.
    pub fn on_title_change<F>(mut self, callback: F) -> Self
    where
        F: Fn(WebviewTitleChangeEvent) + Send + Sync + 'static,
    {
        self.callbacks.title_change = Some(Arc::new(callback));
        self
    }

    /// Receives page zoom updates (`onScaleChange`: oldScale/newScale) on the active N-API
    /// callback and should return promptly. Fires for every real ArkWeb zoom change source —
    /// programmatic `zoom()`, pinch, engine-native Ctrl+=/- (when the zoom-hotkeys
    /// policy lets the keys through), and Ctrl+mouse-wheel (a default ArkWeb zoom
    /// source; whether the wheel path fires this event on the reference device is
    /// unverified).
    /// This is the only read path for the current zoom level (ArkWeb exposes no getter).
    ///
    /// Invoked synchronously while ArkWeb's `onScaleChange` handler is still
    /// active, so the callback must not make a nested synchronous bridge call
    /// back into this webview (e.g. `set_bounds`) — it re-enters the scale
    /// handler on the same UI thread. Record the value and return; defer work
    /// to the event loop.
    pub fn on_scale_change<F>(mut self, callback: F) -> Self
    where
        F: Fn(WebviewScaleChangeEvent) + Send + Sync + 'static,
    {
        self.callbacks.scale_change = Some(Arc::new(callback));
        self
    }

    /// Receives element-fullscreen notifications (`onFullScreenEnter`/`onFullScreenExit`) on
    /// the active N-API callback and should return promptly. `entering` is `true` on enter,
    /// `false` on exit. The runtime forwards this as an automatic window-fullscreen drive
    /// (Windows `ContainsFullScreenElementChanged` parity).
    pub fn on_fullscreen_change<F>(mut self, callback: F) -> Self
    where
        F: Fn(WebviewFullScreenChangeEvent) + Send + Sync + 'static,
    {
        self.callbacks.fullscreen_change = Some(Arc::new(callback));
        self
    }

    /// Receives drag-enter notifications. `getData()` is not valid in this callback; paths are
    /// empty.
    pub fn on_drag_enter<F>(mut self, callback: F) -> Self
    where
        F: Fn(WebviewDragEvent) + Send + Sync + 'static,
    {
        self.callbacks.drag_enter = Some(Arc::new(callback));
        self
    }

    /// Receives drag-move (over) notifications.
    pub fn on_drag_over<F>(mut self, callback: F) -> Self
    where
        F: Fn(WebviewDragEvent) + Send + Sync + 'static,
    {
        self.callbacks.drag_over = Some(Arc::new(callback));
        self
    }

    /// Receives drag-drop notifications. `getData()` is valid; paths are extracted from UDMF
    /// records.
    pub fn on_drag_drop<F>(mut self, callback: F) -> Self
    where
        F: Fn(WebviewDropEvent) + Send + Sync + 'static,
    {
        self.callbacks.drag_drop = Some(Arc::new(callback));
        self
    }

    /// Receives drag-leave notifications.
    pub fn on_drag_leave<F>(mut self, callback: F) -> Self
    where
        F: Fn(WebviewDragEvent) + Send + Sync + 'static,
    {
        self.callbacks.drag_leave = Some(Arc::new(callback));
        self
    }

    /// Decides whether ArkWeb should allow a new window. Returns `true` to allow, `false` to deny.
    /// When no callback is registered, the default is deny.
    pub fn on_new_window_request<F>(mut self, callback: F) -> Self
    where
        F: Fn(WebviewNewWindowRequest) -> bool + Send + Sync + 'static,
    {
        self.callbacks.new_window = Some(Arc::new(callback));
        self
    }

    /// Receives passive pointer-down notifications after `set_pointer_events(true)`.
    pub fn on_pointer_down<F>(mut self, callback: F) -> Self
    where
        F: Fn(WebviewPointerEvent) + Send + Sync + 'static,
    {
        self.callbacks.pointer_down = Some(Arc::new(callback));
        self
    }

    /// Receives page-begin (navigation started) notifications.
    pub fn on_page_begin<F>(mut self, callback: F) -> Self
    where
        F: Fn(WebviewPageEvent) + Send + Sync + 'static,
    {
        self.callbacks.page_begin = Some(Arc::new(callback));
        self
    }

    /// Receives page-end (navigation completed) notifications.
    pub fn on_page_end<F>(mut self, callback: F) -> Self
    where
        F: Fn(WebviewPageEvent) + Send + Sync + 'static,
    {
        self.callbacks.page_end = Some(Arc::new(callback));
        self
    }

    /// Called when a `close-window.invalid` URL is intercepted, requesting the host window to
    /// close. The callback signature is `Fn() + Send + Sync + 'static` (not FnMut).
    pub fn on_close_window<F>(mut self, callback: F) -> Self
    where
        F: Fn() + Send + Sync + 'static,
    {
        self.callbacks.close_window = Some(Arc::new(callback));
        self
    }

    /// Synchronously handles an https intercept request from ArkWeb's `onInterceptRequest`.
    ///
    /// The callback runs on the active N-API main-thread callback and must return promptly, before
    /// the `Env` is released. Returning `handled: false` lets ArkWeb fall through to its default
    /// network stack; returning `handled: true` delivers the embedded response to ArkWeb.
    pub fn on_https_intercept_request<F>(mut self, callback: F) -> Self
    where
        F: Fn(WebviewHttpsInterceptRequest) -> WebviewHttpsInterceptResponse
            + Send
            + Sync
            + 'static,
    {
        self.callbacks.https_intercept = Some(Arc::new(callback));
        self
    }

    pub fn on_load_error<F>(mut self, callback: F) -> Self
    where
        F: Fn(WebviewLoadErrorEvent) + Send + Sync + 'static,
    {
        self.callbacks.load_error = Some(Arc::new(callback));
        self
    }

    pub fn on_key_event<F>(mut self, callback: F) -> Self
    where
        F: Fn(NativeWebviewKeyEvent) + Send + Sync + 'static,
    {
        self.callbacks.key_event = Some(Arc::new(callback));
        self
    }

    pub fn on_audio_state<F>(mut self, callback: F) -> Self
    where
        F: Fn(WebviewAudioStateEvent) + Send + Sync + 'static,
    {
        self.callbacks.audio_state = Some(Arc::new(callback));
        self
    }

    pub fn on_window_exit<F>(mut self, callback: F) -> Self
    where
        F: Fn(WebviewControllerEvent) + Send + Sync + 'static,
    {
        self.callbacks.window_exit = Some(Arc::new(callback));
        self
    }

    pub fn on_render_exited<F>(mut self, callback: F) -> Self
    where
        F: Fn(WebviewRenderExitedEvent) + Send + Sync + 'static,
    {
        self.callbacks.render_exited = Some(Arc::new(callback));
        self
    }

    pub fn on_permission_request<F>(mut self, callback: F) -> Self
    where
        F: Fn(WebviewPermissionRequestEvent) + Send + Sync + 'static,
    {
        self.callbacks.permission_request = Some(Arc::new(callback));
        self
    }

    pub fn on_http_auth_request<F>(mut self, callback: F) -> Self
    where
        F: Fn(WebviewHttpAuthRequestEvent) + Send + Sync + 'static,
    {
        self.callbacks.http_auth_request = Some(Arc::new(callback));
        self
    }

    pub fn on_ssl_error<F>(mut self, callback: F) -> Self
    where
        F: Fn(WebviewSslErrorEvent) + Send + Sync + 'static,
    {
        self.callbacks.ssl_error = Some(Arc::new(callback));
        self
    }

    /// Registers all staged callbacks for this WebView id with the bridge.
    ///
    /// # Errors
    /// Fails when the id is empty or no callback was staged.
    pub fn build(self) -> Result<()> {
        if self.webview_id.trim().is_empty() {
            return Err(Error::from_reason("WebView callback id must not be empty"));
        }
        if self.callbacks.is_empty() {
            return Err(Error::from_reason(
                "WebView callbacks must declare at least one callback",
            ));
        }
        CALLBACKS
            .write()
            .map_err(|_| Error::from_reason("Failed to lock WebView callback registry"))?
            .insert(self.webview_id, self.callbacks);
        Ok(())
    }
}

/// Removes the callback bundle registered for `webview_id`, if any.
///
/// Create-failure rollback path: wry registers callbacks before spawning the
/// bridge `create`; when that create fails, the entry would otherwise stay in
/// the registry forever (wry ids are per-attempt, so nothing reuses it).
/// Returns whether an entry was removed.
pub fn remove(webview_id: &str) -> Result<bool> {
    let removed = CALLBACKS
        .write()
        .map_err(|_| Error::from_reason("Failed to lock WebView callback registry"))?
        .remove(webview_id);
    Ok(removed.is_some())
}

pub(crate) fn options_for(webview_id: &str) -> Result<WebviewCallbackOptions> {
    let callbacks = CALLBACKS
        .read()
        .map_err(|_| Error::from_reason("Failed to lock WebView callback registry"))?;
    Ok(callbacks
        .get(webview_id)
        .map(WebviewCallbacks::options)
        .unwrap_or_default())
}

pub(crate) fn navigation_decision(
    request: WebviewNavigationRequest,
) -> Result<WebviewNavigationResponse> {
    if !controller::is_current(&request.id, &request.native_tag)? {
        return Ok(WebviewNavigationResponse { intercept: false });
    }
    // Route close-window URLs to the dedicated close_window callback before the generic
    // navigation callback, so both can coexist without double-firing.
    if is_close_window_url(&request.url) {
        let close_callback = CALLBACKS
            .read()
            .map_err(|_| Error::from_reason("Failed to lock WebView callback registry"))?
            .get(&request.id)
            .and_then(|callbacks| callbacks.close_window.as_ref())
            .cloned();
        if let Some(close_callback) = close_callback {
            close_callback();
        }
        return Ok(WebviewNavigationResponse { intercept: true });
    }
    let callback = CALLBACKS
        .read()
        .map_err(|_| Error::from_reason("Failed to lock WebView callback registry"))?
        .get(&request.id)
        .and_then(|callbacks| callbacks.navigation.as_ref())
        .cloned();
    Ok(WebviewNavigationResponse {
        intercept: callback.map(|callback| callback(request)).unwrap_or(false),
    })
}

/// Returns true if the URL matches a close-window route prefix.
fn is_close_window_url(url: &str) -> bool {
    CLOSE_WINDOW_URL_PREFIXES
        .iter()
        .any(|prefix| url.starts_with(prefix))
}

pub(crate) fn download_start_decision(
    request: WebviewDownloadStartRequest,
) -> Result<WebviewDownloadStartResponse> {
    if !controller::is_current(&request.id, &request.native_tag)? {
        return Ok(WebviewDownloadStartResponse::cancel());
    }
    let callback = CALLBACKS
        .read()
        .map_err(|_| Error::from_reason("Failed to lock WebView callback registry"))?
        .get(&request.id)
        .and_then(|callbacks| callbacks.download_start.as_ref())
        .cloned();
    Ok(callback
        .map(|callback| callback(request))
        .unwrap_or_else(WebviewDownloadStartResponse::cancel))
}

/// Synchronously resolves an https intercept request by invoking the registered Rust handler.
///
/// Returns `handled: false` when no handler is registered, the controller generation is stale,
/// or the handler declines. The caller (ArkTS `onInterceptRequest`) translates `handled: false`
/// into a `null` return so ArkWeb uses its default network stack.
pub(crate) fn https_intercept_decision(
    request: WebviewHttpsInterceptRequest,
) -> Result<WebviewHttpsInterceptResponse> {
    let req_id = request.id.clone();
    if !controller::is_current(&request.id, &request.native_tag)? {
        log::warn!(
            "[https-intercept] stale controller: id={} native_tag={}",
            req_id,
            request.native_tag
        );
        return Ok(WebviewHttpsInterceptResponse::passthrough());
    }
    let callback = CALLBACKS
        .read()
        .map_err(|_| Error::from_reason("Failed to lock WebView callback registry"))?
        .get(&request.id)
        .and_then(|callbacks| callbacks.https_intercept.as_ref())
        .cloned();
    Ok(callback
        .map(|callback| callback(request))
        .unwrap_or_else(|| {
            log::warn!(
                "[https-intercept] no callback registered for id={} — passthrough",
                req_id
            );
            WebviewHttpsInterceptResponse::passthrough()
        }))
}

fn dispatch_webview_event<E, F>(id: &str, native_tag: &str, select: F, event: E) -> Result<()>
where
    F: FnOnce(&WebviewCallbacks) -> Option<&Arc<dyn Fn(E) + Send + Sync + 'static>>,
{
    if !controller::is_current(id, native_tag)? {
        return Ok(());
    }
    let callback = CALLBACKS
        .read()
        .map_err(|_| Error::from_reason("Failed to lock WebView callback registry"))?
        .get(id)
        .and_then(select)
        .cloned();
    if let Some(callback) = callback {
        callback(event);
    }
    Ok(())
}

pub(crate) fn dispatch_drag_enter(event: WebviewDragEvent) -> Result<()> {
    let id = event.id.clone();
    let tag = event.native_tag.clone();
    dispatch_webview_event(&id, &tag, |c| c.drag_enter.as_ref(), event)
}

pub(crate) fn dispatch_drag_over(event: WebviewDragEvent) -> Result<()> {
    let id = event.id.clone();
    let tag = event.native_tag.clone();
    dispatch_webview_event(&id, &tag, |c| c.drag_over.as_ref(), event)
}

pub(crate) fn dispatch_drag_drop(event: WebviewDropEvent) -> Result<()> {
    let id = event.id.clone();
    let tag = event.native_tag.clone();
    dispatch_webview_event(&id, &tag, |c| c.drag_drop.as_ref(), event)
}

pub(crate) fn dispatch_drag_leave(event: WebviewDragEvent) -> Result<()> {
    let id = event.id.clone();
    let tag = event.native_tag.clone();
    dispatch_webview_event(&id, &tag, |c| c.drag_leave.as_ref(), event)
}

pub(crate) fn new_window_decision(
    request: WebviewNewWindowRequest,
) -> Result<WebviewNewWindowResponse> {
    if !controller::is_current(&request.id, &request.native_tag)? {
        return Ok(WebviewNewWindowResponse { allow: false });
    }
    let callback = CALLBACKS
        .read()
        .map_err(|_| Error::from_reason("Failed to lock WebView callback registry"))?
        .get(&request.id)
        .and_then(|callbacks| callbacks.new_window.as_ref())
        .cloned();
    Ok(WebviewNewWindowResponse {
        allow: callback.map(|callback| callback(request)).unwrap_or(false),
    })
}

pub(crate) fn dispatch_pointer_down(event: WebviewPointerEvent) -> Result<()> {
    if !controller::is_current(&event.id, &event.native_tag)? {
        return Ok(());
    }
    if !event.x.is_finite()
        || !event.y.is_finite()
        || !(0..=4).contains(&event.button)
        || event.modifiers > 7
    {
        return Err(Error::from_reason("Invalid WebView pointer event"));
    }
    let id = event.id.clone();
    let tag = event.native_tag.clone();
    dispatch_webview_event(&id, &tag, |c| c.pointer_down.as_ref(), event)
}

pub(crate) fn dispatch_page_begin(event: WebviewPageEvent) -> Result<()> {
    let id = event.id.clone();
    let tag = event.native_tag.clone();
    dispatch_webview_event(&id, &tag, |c| c.page_begin.as_ref(), event)
}

pub(crate) fn dispatch_page_end(event: WebviewPageEvent) -> Result<()> {
    let id = event.id.clone();
    let tag = event.native_tag.clone();
    dispatch_webview_event(&id, &tag, |c| c.page_end.as_ref(), event)
}

pub(crate) fn dispatch_download_end(event: WebviewDownloadEndEvent) -> Result<()> {
    let id = event.id.clone();
    let tag = event.native_tag.clone();
    dispatch_webview_event(&id, &tag, |c| c.download_end.as_ref(), event)
}

pub(crate) fn dispatch_title_change(event: WebviewTitleChangeEvent) -> Result<()> {
    let id = event.id.clone();
    let tag = event.native_tag.clone();
    dispatch_webview_event(&id, &tag, |c| c.title_change.as_ref(), event)
}

pub(crate) fn dispatch_load_error(event: WebviewLoadErrorEvent) -> Result<()> {
    let id = event.id.clone();
    let tag = event.native_tag.clone();
    dispatch_webview_event(&id, &tag, |c| c.load_error.as_ref(), event)
}

pub(crate) fn dispatch_key_event(event: NativeWebviewKeyEvent) -> Result<()> {
    let id = event.id.clone();
    let tag = event.native_tag.clone();
    dispatch_webview_event(&id, &tag, |c| c.key_event.as_ref(), event)
}

pub(crate) fn dispatch_audio_state(event: WebviewAudioStateEvent) -> Result<()> {
    let id = event.id.clone();
    let tag = event.native_tag.clone();
    dispatch_webview_event(&id, &tag, |c| c.audio_state.as_ref(), event)
}

pub(crate) fn dispatch_window_exit(event: WebviewControllerEvent) -> Result<()> {
    let id = event.id.clone();
    let tag = event.native_tag.clone();
    dispatch_webview_event(&id, &tag, |c| c.window_exit.as_ref(), event)
}

pub(crate) fn dispatch_render_exited(event: WebviewRenderExitedEvent) -> Result<()> {
    let id = event.id.clone();
    let tag = event.native_tag.clone();
    dispatch_webview_event(&id, &tag, |c| c.render_exited.as_ref(), event)
}

pub(crate) fn dispatch_permission_request(event: WebviewPermissionRequestEvent) -> Result<()> {
    let id = event.id.clone();
    let tag = event.native_tag.clone();
    dispatch_webview_event(&id, &tag, |c| c.permission_request.as_ref(), event)
}

pub(crate) fn dispatch_http_auth_request(event: WebviewHttpAuthRequestEvent) -> Result<()> {
    let id = event.id.clone();
    let tag = event.native_tag.clone();
    dispatch_webview_event(&id, &tag, |c| c.http_auth_request.as_ref(), event)
}

pub(crate) fn dispatch_ssl_error(event: WebviewSslErrorEvent) -> Result<()> {
    let id = event.id.clone();
    let tag = event.native_tag.clone();
    dispatch_webview_event(&id, &tag, |c| c.ssl_error.as_ref(), event)
}

pub(crate) fn dispatch_scale_change(event: WebviewScaleChangeEvent) -> Result<()> {
    let id = event.id.clone();
    let tag = event.native_tag.clone();
    dispatch_webview_event(&id, &tag, |c| c.scale_change.as_ref(), event)
}

pub(crate) fn dispatch_fullscreen_change(event: WebviewFullScreenChangeEvent) -> Result<()> {
    let id = event.id.clone();
    let tag = event.native_tag.clone();
    dispatch_webview_event(&id, &tag, |c| c.fullscreen_change.as_ref(), event)
}

#[cfg(test)]
mod tests {
    use std::sync::{
        atomic::{AtomicUsize, Ordering},
        Arc,
    };

    use super::{is_close_window_url, navigation_decision, WebviewCallbacksBuilder};
    use crate::{controller, WebviewNavigationRequest};

    #[test]
    fn callback_builder_rejects_an_empty_declaration() {
        assert!(WebviewCallbacksBuilder::new("webview").build().is_err());
    }

    #[test]
    fn stale_controller_callback_cannot_reach_a_replacement_webview() {
        let calls = Arc::new(AtomicUsize::new(0));
        let callback_calls = Arc::clone(&calls);
        WebviewCallbacksBuilder::new("stale-callback-test")
            .on_navigation_request(move |_| {
                callback_calls.fetch_add(1, Ordering::Relaxed);
                true
            })
            .build()
            .unwrap();
        controller::on_attached("stale-callback-test", "native-new", false).unwrap();

        let stale = navigation_decision(WebviewNavigationRequest {
            id: "stale-callback-test".to_owned(),
            native_tag: "native-old".to_owned(),
            url: "https://stale.example".to_owned(),
        })
        .unwrap();
        assert!(!stale.intercept);
        assert_eq!(calls.load(Ordering::Relaxed), 0);

        let current = navigation_decision(WebviewNavigationRequest {
            id: "stale-callback-test".to_owned(),
            native_tag: "native-new".to_owned(),
            url: "https://current.example".to_owned(),
        })
        .unwrap();
        assert!(current.intercept);
        assert_eq!(calls.load(Ordering::Relaxed), 1);
        controller::on_removed("stale-callback-test", "native-new").unwrap();
    }

    #[test]
    fn close_window_url_prefix_is_detected() {
        assert!(is_close_window_url("close-window.invalid"));
        assert!(is_close_window_url("http://close-window.invalid"));
        assert!(is_close_window_url("close-window.invalid/some/path"));
        assert!(is_close_window_url("http://close-window.invalid/foo"));
        assert!(!is_close_window_url("https://example.com"));
        assert!(!is_close_window_url(
            "http://example.com/close-window.invalid"
        ));
    }

    #[test]
    fn close_window_callback_routes_and_intercepts_navigation() {
        let close_calls = Arc::new(AtomicUsize::new(0));
        let close_callback_calls = Arc::clone(&close_calls);
        WebviewCallbacksBuilder::new("close-window-test")
            .on_close_window(move || {
                close_callback_calls.fetch_add(1, Ordering::Relaxed);
            })
            .build()
            .unwrap();
        controller::on_attached("close-window-test", "native-cw", false).unwrap();

        let response = navigation_decision(WebviewNavigationRequest {
            id: "close-window-test".to_owned(),
            native_tag: "native-cw".to_owned(),
            url: "http://close-window.invalid".to_owned(),
        })
        .unwrap();
        assert!(response.intercept);
        assert_eq!(close_calls.load(Ordering::Relaxed), 1);

        // Normal URL does not trigger close-window.
        let normal = navigation_decision(WebviewNavigationRequest {
            id: "close-window-test".to_owned(),
            native_tag: "native-cw".to_owned(),
            url: "https://example.com".to_owned(),
        })
        .unwrap();
        assert!(!normal.intercept);
        assert_eq!(close_calls.load(Ordering::Relaxed), 1);

        controller::on_removed("close-window-test", "native-cw").unwrap();
    }

    // ─── S7 纯变换批：options 派生 + 三个 decision 函数的全分支 ─────────────────

    #[test]
    fn pointer_only_subscription_drops_stale_generations() {
        use super::{dispatch_pointer_down, remove};
        use crate::WebviewPointerEvent;
        let count = Arc::new(AtomicUsize::new(0));
        let observed = Arc::clone(&count);
        WebviewCallbacksBuilder::new("pointer-test")
            .on_pointer_down(move |_| {
                observed.fetch_add(1, Ordering::Relaxed);
            })
            .build()
            .unwrap();
        controller::on_attached("pointer-test", "new", false).unwrap();
        let mut event = WebviewPointerEvent {
            id: "pointer-test".into(),
            native_tag: "old".into(),
            x: 1.5,
            y: -2.0,
            button: 0,
            modifiers: 7,
        };
        dispatch_pointer_down(event.clone()).unwrap();
        assert_eq!(count.load(Ordering::Relaxed), 0);
        event.native_tag = "new".into();
        dispatch_pointer_down(event.clone()).unwrap();
        assert_eq!(count.load(Ordering::Relaxed), 1);
        let mut invalid = event.clone();
        invalid.x = f64::NAN;
        assert!(dispatch_pointer_down(invalid).is_err());
        controller::on_removed("pointer-test", "new").unwrap();
        dispatch_pointer_down(event).unwrap();
        assert_eq!(count.load(Ordering::Relaxed), 1);
        remove("pointer-test").unwrap();
    }

    #[test]
    fn options_and_is_empty_derive_from_callback_presence() {
        use super::WebviewCallbacks;

        let empty = WebviewCallbacks::default();
        assert!(empty.is_empty());
        let empty_opts = empty.options();
        assert!(!empty_opts.navigation_intercept);
        assert!(!empty_opts.download_start);
        assert!(!empty_opts.drag_drop);
        assert!(!empty_opts.new_window);
        assert!(!empty_opts.page_begin);
        assert!(!empty_opts.page_end);
        assert!(!empty_opts.title_change);
        assert!(!empty_opts.download_end);
        assert!(!empty_opts.scale_change);
        assert!(!empty_opts.full_screen_change);

        let full = WebviewCallbacks {
            navigation: Some(Arc::new(|_| true)),
            download_start: Some(Arc::new(|_| {
                crate::WebviewDownloadStartResponse::allow(None)
            })),
            drag_enter: Some(Arc::new(|_| ())),
            new_window: Some(Arc::new(|_| false)),
            page_begin: Some(Arc::new(|_| ())),
            page_end: Some(Arc::new(|_| ())),
            title_change: Some(Arc::new(|_| ())),
            scale_change: Some(Arc::new(|_| ())),
            fullscreen_change: Some(Arc::new(|_| ())),
            download_end: Some(Arc::new(|_| ())),
            close_window: Some(Arc::new(|| ())),
            https_intercept: Some(Arc::new(|_| {
                crate::WebviewHttpsInterceptResponse::passthrough()
            })),
            ..Default::default()
        };
        assert!(!full.is_empty());
        let opts = full.options();
        assert!(opts.navigation_intercept);
        assert!(opts.download_start);
        assert!(opts.drag_drop);
        assert!(opts.new_window);
        assert!(opts.page_begin);
        assert!(opts.page_end);
        assert!(opts.title_change);
        assert!(opts.download_end);
        assert!(opts.scale_change);
        assert!(opts.full_screen_change);
    }

    #[test]
    fn https_intercept_decision_stale_current_and_callback_paths() {
        use super::{https_intercept_decision, WebviewCallbacksBuilder};
        use crate::{controller, WebviewHttpsInterceptRequest};

        WebviewCallbacksBuilder::new("https-decision-test")
            .on_navigation_request(|_| false)
            .build()
            .unwrap();
        controller::on_attached("https-decision-test", "native-h1", false).unwrap();

        // stale controller → passthrough，callback 不被触达
        let stale = https_intercept_decision(WebviewHttpsInterceptRequest {
            id: "https-decision-test".to_owned(),
            native_tag: "native-old".to_owned(),
            url: "https://stale.example".to_owned(),
            method: None,
            header_names: None,
            header_values: None,
        })
        .unwrap();
        assert!(!stale.handled);

        // current controller 但未注册 https_intercept callback → passthrough
        let no_callback = https_intercept_decision(WebviewHttpsInterceptRequest {
            id: "https-decision-test".to_owned(),
            native_tag: "native-h1".to_owned(),
            url: "https://current.example".to_owned(),
            method: None,
            header_names: None,
            header_values: None,
        })
        .unwrap();
        assert!(!no_callback.handled);

        controller::on_removed("https-decision-test", "native-h1").unwrap();
    }

    #[test]
    fn https_intercept_decision_callback_can_handle() {
        use super::{https_intercept_decision, WebviewCallbacksBuilder};
        use crate::{controller, WebviewHttpsInterceptRequest, WebviewHttpsInterceptResponse};

        WebviewCallbacksBuilder::new("https-handle-test")
            .on_https_intercept_request(|_req| WebviewHttpsInterceptResponse {
                handled: true,
                status: 200,
                mime_type: "text/html".to_owned(),
                body: b"<html>".to_vec(),
                header_names: None,
                header_values: None,
            })
            .build()
            .unwrap();
        controller::on_attached("https-handle-test", "native-h2", false).unwrap();

        let handled = https_intercept_decision(WebviewHttpsInterceptRequest {
            id: "https-handle-test".to_owned(),
            native_tag: "native-h2".to_owned(),
            url: "https://handled.example".to_owned(),
            method: None,
            header_names: None,
            header_values: None,
        })
        .unwrap();
        assert!(handled.handled);
        assert_eq!(handled.status, 200);
        assert_eq!(handled.mime_type, "text/html");

        controller::on_removed("https-handle-test", "native-h2").unwrap();
    }

    #[test]
    fn https_intercept_response_defaults_without_headers() {
        // Issue #186: the response gained optional parallel header arrays. A
        // headerless response keeps both as None and passthrough stays
        // handled=false with an empty payload. (Field construction/defaults
        // only - the N-API encoding itself needs an Env and is exercised by
        // the device suite.)
        let pt = crate::WebviewHttpsInterceptResponse::passthrough();
        assert!(!pt.handled);
        assert_eq!(pt.status, 0);
        assert!(pt.body.is_empty());
        assert!(pt.header_names.is_none() && pt.header_values.is_none());

        let explicit = crate::WebviewHttpsInterceptResponse {
            handled: true,
            status: 200,
            mime_type: "text/html".to_owned(),
            body: Vec::new(),
            header_names: Some(vec!["Access-Control-Allow-Origin".to_owned()]),
            header_values: Some(vec!["*".to_owned()]),
        };
        assert_eq!(
            explicit.header_names.as_deref(),
            Some(&["Access-Control-Allow-Origin".to_owned()][..])
        );
        assert_eq!(
            explicit.header_values.as_deref(),
            Some(&["*".to_owned()][..])
        );
    }

    #[test]
    fn scale_change_dispatch_routes_only_to_the_current_controller() {
        use crate::WebviewScaleChangeEvent;
        use std::sync::Mutex;

        let seen = Arc::new(Mutex::new(Vec::<(f64, f64)>::new()));
        let callback_seen = Arc::clone(&seen);
        WebviewCallbacksBuilder::new("scale-dispatch-test")
            .on_scale_change(move |event| {
                assert_eq!(event.id, "scale-dispatch-test");
                callback_seen
                    .lock()
                    .unwrap()
                    .push((event.old_scale, event.new_scale));
            })
            .build()
            .unwrap();
        controller::on_attached("scale-dispatch-test", "native-s-new").unwrap();

        super::dispatch_scale_change(WebviewScaleChangeEvent {
            id: "scale-dispatch-test".to_owned(),
            native_tag: "native-s-old".to_owned(),
            old_scale: 100.0,
            new_scale: 150.0,
        })
        .unwrap();
        assert!(seen.lock().unwrap().is_empty());

        super::dispatch_scale_change(WebviewScaleChangeEvent {
            id: "scale-dispatch-test".to_owned(),
            native_tag: "native-s-new".to_owned(),
            old_scale: 100.0,
            new_scale: 125.0,
        })
        .unwrap();
        assert_eq!(*seen.lock().unwrap(), vec![(100.0, 125.0)]);
        controller::on_removed("scale-dispatch-test", "native-s-new").unwrap();
    }

    #[test]
    fn fullscreen_change_dispatch_forwards_entering_flag() {
        use crate::WebviewFullScreenChangeEvent;
        use std::sync::Mutex;

        let seen = Arc::new(Mutex::new(Vec::<bool>::new()));
        let callback_seen = Arc::clone(&seen);
        WebviewCallbacksBuilder::new("fullscreen-dispatch-test")
            .on_fullscreen_change(move |event| {
                callback_seen.lock().unwrap().push(event.entering);
            })
            .build()
            .unwrap();
        controller::on_attached("fullscreen-dispatch-test", "native-f").unwrap();

        for entering in [true, false] {
            super::dispatch_fullscreen_change(WebviewFullScreenChangeEvent {
                id: "fullscreen-dispatch-test".to_owned(),
                native_tag: "native-f".to_owned(),
                entering,
            })
            .unwrap();
        }
        assert_eq!(*seen.lock().unwrap(), vec![true, false]);
        controller::on_removed("fullscreen-dispatch-test", "native-f").unwrap();
    }

    #[test]
    fn download_start_decision_stale_no_callback_and_allow() {
        use super::{download_start_decision, WebviewCallbacksBuilder};
        use crate::{controller, WebviewDownloadStartRequest, WebviewDownloadStartResponse};

        // 仅注册 navigation（builder 拒绝空声明）→ download_start 无 callback
        WebviewCallbacksBuilder::new("dl-decision-test")
            .on_navigation_request(|_| false)
            .build()
            .unwrap();
        controller::on_attached("dl-decision-test", "native-d1", false).unwrap();

        // stale → cancel
        let stale = download_start_decision(WebviewDownloadStartRequest {
            id: "dl-decision-test".to_owned(),
            native_tag: "native-old".to_owned(),
            url: "https://stale.example".to_owned(),
            temp_path: None,
            suggested_name: None,
            download_id: None,
        })
        .unwrap();
        assert!(!stale.allow);

        // current 但无 download_start callback → cancel
        let no_cb = download_start_decision(WebviewDownloadStartRequest {
            id: "dl-decision-test".to_owned(),
            native_tag: "native-d1".to_owned(),
            url: "https://current.example".to_owned(),
            temp_path: None,
            suggested_name: None,
            download_id: None,
        })
        .unwrap();
        assert!(!no_cb.allow);

        controller::on_removed("dl-decision-test", "native-d1").unwrap();

        // 注册 callback → allow 透传
        WebviewCallbacksBuilder::new("dl-allow-test")
            .on_download_start(|_| {
                WebviewDownloadStartResponse::allow(Some("/tmp/dl.bin".to_owned()))
            })
            .build()
            .unwrap();
        controller::on_attached("dl-allow-test", "native-d2", false).unwrap();
        let allowed = download_start_decision(WebviewDownloadStartRequest {
            id: "dl-allow-test".to_owned(),
            native_tag: "native-d2".to_owned(),
            url: "https://dl.example/file".to_owned(),
            temp_path: None,
            suggested_name: None,
            download_id: None,
        })
        .unwrap();
        assert!(allowed.allow);
        assert_eq!(allowed.temp_path.as_deref(), Some("/tmp/dl.bin"));
        controller::on_removed("dl-allow-test", "native-d2").unwrap();
    }

    #[test]
    fn new_window_decision_stale_no_callback_and_allow() {
        use super::{new_window_decision, WebviewCallbacksBuilder};
        use crate::{controller, WebviewNewWindowRequest};

        WebviewCallbacksBuilder::new("nw-decision-test")
            .on_navigation_request(|_| false)
            .build()
            .unwrap();
        controller::on_attached("nw-decision-test", "native-n1", false).unwrap();

        let mk = |tag: &str| WebviewNewWindowRequest {
            id: "nw-decision-test".to_owned(),
            native_tag: tag.to_owned(),
            target_url: "https://popup.example".to_owned(),
            is_alert: false,
            is_user_trigger: true,
        };

        // stale → 拒绝
        assert!(!new_window_decision(mk("native-old")).unwrap().allow);
        // current 但无 new_window callback → 拒绝
        assert!(!new_window_decision(mk("native-n1")).unwrap().allow);
        controller::on_removed("nw-decision-test", "native-n1").unwrap();

        // 注册 callback → 放行
        WebviewCallbacksBuilder::new("nw-allow-test")
            .on_new_window_request(|_| true)
            .build()
            .unwrap();
        controller::on_attached("nw-allow-test", "native-n2", false).unwrap();
        let req = WebviewNewWindowRequest {
            id: "nw-allow-test".to_owned(),
            native_tag: "native-n2".to_owned(),
            target_url: "https://popup.example".to_owned(),
            is_alert: false,
            is_user_trigger: true,
        };
        assert!(new_window_decision(req).unwrap().allow);
        controller::on_removed("nw-allow-test", "native-n2").unwrap();
    }

    #[test]
    fn key_event_dispatch_rejects_stale_generations() {
        use super::{dispatch_key_event, remove};
        use crate::NativeWebviewKeyEvent;
        let count = Arc::new(AtomicUsize::new(0));
        let observed = Arc::clone(&count);
        WebviewCallbacksBuilder::new("key-event-test")
            .on_key_event(move |_| {
                observed.fetch_add(1, Ordering::Relaxed);
            })
            .build()
            .unwrap();
        controller::on_attached("key-event-test", "tag-current", false).unwrap();

        let make = |tag: &str| NativeWebviewKeyEvent {
            id: "key-event-test".to_owned(),
            native_tag: tag.to_owned(),
            target_id: 0,
            kind: "key".to_owned(),
            key: "Escape".to_owned(),
            code: "Escape".to_owned(),
            key_code: 27,
            shift: false,
            ctrl: false,
            alt: false,
            meta: false,
            repeat: false,
        };

        dispatch_key_event(make("tag-stale")).unwrap();
        assert_eq!(count.load(Ordering::Relaxed), 0);

        dispatch_key_event(make("tag-current")).unwrap();
        assert_eq!(count.load(Ordering::Relaxed), 1);

        controller::on_removed("key-event-test", "tag-current").unwrap();
        dispatch_key_event(make("tag-current")).unwrap();
        assert_eq!(count.load(Ordering::Relaxed), 1);
        remove("key-event-test").unwrap();
    }
}
