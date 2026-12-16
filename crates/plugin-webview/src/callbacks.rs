//! Rust-owned, session-scoped WebView callback declarations.
//!
//! Callbacks are stored on [`WebviewSessionState`] keyed by module-local WebView ID. ArkTS
//! receives a boolean subscription snapshot at create time and invokes every ArkWeb callback
//! through a scoped named N-API event.

use std::sync::Arc;

use napi_ohos::{Error, Result};
use openharmony_ability::OpenHarmonyApp;

use crate::{
    client::WebviewClient,
    contracts::{
        WebviewAudioStateEvent, WebviewCallbackOptions, WebviewControllerEvent,
        WebviewDownloadEndEvent, WebviewDownloadStartRequest, WebviewDownloadStartResponse,
        WebviewDragEvent, WebviewDropEvent, WebviewFullScreenChangeEvent,
        WebviewHttpAuthRequestEvent, WebviewHttpsInterceptRequest, WebviewHttpsInterceptResponse,
        WebviewLoadErrorEvent, WebviewNavigationRequest, WebviewNavigationResponse,
        WebviewNewWindowRequest, WebviewNewWindowResponse, WebviewPageEvent,
        WebviewPermissionRequestEvent, WebviewPointerEvent, WebviewPrintStateEvent,
        WebviewRenderExitedEvent, WebviewScaleChangeEvent, WebviewSslErrorEvent,
        WebviewTitleChangeEvent,
    },
    native::NativeWebviewKeyEvent,
    session::WebviewSessionState,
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
type PrintStateCallback = Arc<dyn Fn(WebviewPrintStateEvent) + Send + Sync + 'static>;

#[derive(Default, Clone)]
pub(crate) struct WebviewCallbacks {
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
    https_intercept: Option<HttpsInterceptCallback>,
    load_error: Option<LoadErrorCallback>,
    key_event: Option<KeyEventCallback>,
    audio_state: Option<AudioStateCallback>,
    window_exit: Option<WindowExitCallback>,
    render_exited: Option<RenderExitedCallback>,
    permission_request: Option<PermissionRequestCallback>,
    http_auth_request: Option<HttpAuthRequestCallback>,
    ssl_error: Option<SslErrorCallback>,
    print_state: Option<PrintStateCallback>,
}

impl WebviewCallbacks {
    fn options(&self) -> WebviewCallbackOptions {
        WebviewCallbackOptions {
            navigation_intercept: self.navigation.is_some(),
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
            && self.https_intercept.is_none()
            && self.load_error.is_none()
            && self.key_event.is_none()
            && self.audio_state.is_none()
            && self.window_exit.is_none()
            && self.render_exited.is_none()
            && self.permission_request.is_none()
            && self.http_auth_request.is_none()
            && self.ssl_error.is_none()
            && self.print_state.is_none()
    }
}

/// Builder for Rust-owned WebView lifecycle and platform callbacks.
///
/// Build this before [`WebviewClient::create`] using [`Self::build`] (against a `&WebviewClient`)
/// or [`Self::build_for_app`] (against `&OpenHarmonyApp`). Calling build for the same ID replaces
/// the previous declaration within that session, and declarations are cleared automatically when
/// the Ability session ends.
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

    pub fn on_navigation_request<F>(mut self, callback: F) -> Self
    where
        F: Fn(WebviewNavigationRequest) -> bool + Send + Sync + 'static,
    {
        self.callbacks.navigation = Some(Arc::new(callback));
        self
    }

    pub fn on_download_start<F>(mut self, callback: F) -> Self
    where
        F: Fn(WebviewDownloadStartRequest) -> WebviewDownloadStartResponse + Send + Sync + 'static,
    {
        self.callbacks.download_start = Some(Arc::new(callback));
        self
    }

    pub fn on_download_end<F>(mut self, callback: F) -> Self
    where
        F: Fn(WebviewDownloadEndEvent) + Send + Sync + 'static,
    {
        self.callbacks.download_end = Some(Arc::new(callback));
        self
    }

    pub fn on_title_change<F>(mut self, callback: F) -> Self
    where
        F: Fn(WebviewTitleChangeEvent) + Send + Sync + 'static,
    {
        self.callbacks.title_change = Some(Arc::new(callback));
        self
    }

    /// Page-zoom changes reported by ArkWeb. On API 22+ with `zoom_hotkeys`
    /// explicitly `true`, the engine's own keyboard combo zoom is pinned off
    /// (`zoomControlAccess(false)`), so these events come from gestures,
    /// programmatic zoom, or the page's zoom polyfill; on older APIs, or when
    /// the flag is unset, the engine combo path also reports here.
    pub fn on_scale_change<F>(mut self, callback: F) -> Self
    where
        F: Fn(WebviewScaleChangeEvent) + Send + Sync + 'static,
    {
        self.callbacks.scale_change = Some(Arc::new(callback));
        self
    }

    pub fn on_fullscreen_change<F>(mut self, callback: F) -> Self
    where
        F: Fn(WebviewFullScreenChangeEvent) + Send + Sync + 'static,
    {
        self.callbacks.fullscreen_change = Some(Arc::new(callback));
        self
    }

    pub fn on_drag_enter<F>(mut self, callback: F) -> Self
    where
        F: Fn(WebviewDragEvent) + Send + Sync + 'static,
    {
        self.callbacks.drag_enter = Some(Arc::new(callback));
        self
    }

    pub fn on_drag_over<F>(mut self, callback: F) -> Self
    where
        F: Fn(WebviewDragEvent) + Send + Sync + 'static,
    {
        self.callbacks.drag_over = Some(Arc::new(callback));
        self
    }

    pub fn on_drag_drop<F>(mut self, callback: F) -> Self
    where
        F: Fn(WebviewDropEvent) + Send + Sync + 'static,
    {
        self.callbacks.drag_drop = Some(Arc::new(callback));
        self
    }

    pub fn on_drag_leave<F>(mut self, callback: F) -> Self
    where
        F: Fn(WebviewDragEvent) + Send + Sync + 'static,
    {
        self.callbacks.drag_leave = Some(Arc::new(callback));
        self
    }

    pub fn on_new_window_request<F>(mut self, callback: F) -> Self
    where
        F: Fn(WebviewNewWindowRequest) -> bool + Send + Sync + 'static,
    {
        self.callbacks.new_window = Some(Arc::new(callback));
        self
    }

    pub fn on_pointer_down<F>(mut self, callback: F) -> Self
    where
        F: Fn(WebviewPointerEvent) + Send + Sync + 'static,
    {
        self.callbacks.pointer_down = Some(Arc::new(callback));
        self
    }

    pub fn on_page_begin<F>(mut self, callback: F) -> Self
    where
        F: Fn(WebviewPageEvent) + Send + Sync + 'static,
    {
        self.callbacks.page_begin = Some(Arc::new(callback));
        self
    }

    pub fn on_page_end<F>(mut self, callback: F) -> Self
    where
        F: Fn(WebviewPageEvent) + Send + Sync + 'static,
    {
        self.callbacks.page_end = Some(Arc::new(callback));
        self
    }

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

    /// Receives OHOS system print-job terminal states (`succeed`/`fail`/`cancel`/`block`)
    /// initiated by this WebView.
    pub fn on_print_state<F>(mut self, callback: F) -> Self
    where
        F: Fn(WebviewPrintStateEvent) + Send + Sync + 'static,
    {
        self.callbacks.print_state = Some(Arc::new(callback));
        self
    }

    /// Registers all staged callbacks on the session owned by `client`.
    pub fn build(self, client: &WebviewClient) -> Result<()> {
        client.ensure_active()?;
        self.build_in_session(client.session())
    }

    /// Registers all staged callbacks on the `WebviewBridgePlugin` registered on `app`.
    pub fn build_for_app(self, app: &OpenHarmonyApp) -> Result<()> {
        let session = WebviewSessionState::from_app(app)?;
        self.build_in_session(&session)
    }

    pub(crate) fn build_in_session(self, session: &WebviewSessionState) -> Result<()> {
        if self.webview_id.trim().is_empty() {
            return Err(Error::from_reason("WebView callback id must not be empty"));
        }
        if self.callbacks.is_empty() {
            return Err(Error::from_reason(
                "WebView callbacks must declare at least one callback",
            ));
        }
        let mut callbacks = session
            .callbacks
            .write()
            .map_err(|_| Error::from_reason("Failed to lock WebView callback registry"))?;
        session.ensure_active()?;
        callbacks.insert(self.webview_id, self.callbacks);
        Ok(())
    }
}

pub(crate) fn remove(session: &WebviewSessionState, webview_id: &str) -> Result<bool> {
    let mut callbacks = session
        .callbacks
        .write()
        .map_err(|_| Error::from_reason("Failed to lock WebView callback registry"))?;
    session.ensure_active()?;
    let removed = callbacks.remove(webview_id);
    Ok(removed.is_some())
}

pub(crate) fn options_for(
    session: &WebviewSessionState,
    webview_id: &str,
) -> Result<WebviewCallbackOptions> {
    session.ensure_active()?;
    let callbacks = session
        .callbacks
        .read()
        .map_err(|_| Error::from_reason("Failed to lock WebView callback registry"))?;
    Ok(callbacks
        .get(webview_id)
        .map(WebviewCallbacks::options)
        .unwrap_or_default())
}

pub(crate) fn navigation_decision(
    session: &WebviewSessionState,
    request: WebviewNavigationRequest,
) -> Result<WebviewNavigationResponse> {
    if !session.is_current_controller(&request.id, &request.native_tag)? {
        return Ok(WebviewNavigationResponse { intercept: false });
    }
    let callback = session
        .callbacks
        .read()
        .map_err(|_| Error::from_reason("Failed to lock WebView callback registry"))?
        .get(&request.id)
        .and_then(|callbacks| callbacks.navigation.as_ref())
        .cloned();
    Ok(WebviewNavigationResponse {
        intercept: callback.map(|callback| callback(request)).unwrap_or(false),
    })
}

pub(crate) fn download_start_decision(
    session: &WebviewSessionState,
    request: WebviewDownloadStartRequest,
) -> Result<WebviewDownloadStartResponse> {
    if !session.is_current_controller(&request.id, &request.native_tag)? {
        return Ok(WebviewDownloadStartResponse::cancel());
    }
    let callback = session
        .callbacks
        .read()
        .map_err(|_| Error::from_reason("Failed to lock WebView callback registry"))?
        .get(&request.id)
        .and_then(|callbacks| callbacks.download_start.as_ref())
        .cloned();
    Ok(callback
        .map(|callback| callback(request))
        .unwrap_or_else(WebviewDownloadStartResponse::cancel))
}

pub(crate) fn https_intercept_decision(
    session: &WebviewSessionState,
    request: WebviewHttpsInterceptRequest,
) -> Result<WebviewHttpsInterceptResponse> {
    let req_id = request.id.clone();
    if !session.is_current_controller(&request.id, &request.native_tag)? {
        openharmony_ability::warn!(
            "[https-intercept] stale controller: id={} native_tag={}",
            req_id,
            request.native_tag
        );
        return Ok(WebviewHttpsInterceptResponse::passthrough());
    }
    let callback = session
        .callbacks
        .read()
        .map_err(|_| Error::from_reason("Failed to lock WebView callback registry"))?
        .get(&request.id)
        .and_then(|callbacks| callbacks.https_intercept.as_ref())
        .cloned();
    Ok(callback
        .map(|callback| callback(request))
        .unwrap_or_else(|| {
            openharmony_ability::warn!(
                "[https-intercept] no callback registered for id={} — passthrough",
                req_id
            );
            WebviewHttpsInterceptResponse::passthrough()
        }))
}

pub(crate) fn new_window_decision(
    session: &WebviewSessionState,
    request: WebviewNewWindowRequest,
) -> Result<WebviewNewWindowResponse> {
    if !session.is_current_controller(&request.id, &request.native_tag)? {
        return Ok(WebviewNewWindowResponse { allow: false });
    }
    let callback = session
        .callbacks
        .read()
        .map_err(|_| Error::from_reason("Failed to lock WebView callback registry"))?
        .get(&request.id)
        .and_then(|callbacks| callbacks.new_window.as_ref())
        .cloned();
    Ok(WebviewNewWindowResponse {
        allow: callback.map(|callback| callback(request)).unwrap_or(false),
    })
}

fn dispatch_webview_event<E, F>(
    session: &WebviewSessionState,
    id: &str,
    native_tag: &str,
    select: F,
    event: E,
) -> Result<()>
where
    F: FnOnce(&WebviewCallbacks) -> Option<&Arc<dyn Fn(E) + Send + Sync + 'static>>,
{
    if !session.is_current_controller(id, native_tag)? {
        return Ok(());
    }
    let callback = session
        .callbacks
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

pub(crate) fn dispatch_print_state(
    session: &WebviewSessionState,
    event: WebviewPrintStateEvent,
) -> Result<()> {
    if session.is_retired() {
        return Ok(());
    }
    let callback = session
        .callbacks
        .read()
        .map_err(|_| Error::from_reason("Failed to lock WebView callback registry"))?
        .get(&event.id)
        .and_then(|callbacks| callbacks.print_state.as_ref())
        .cloned();
    if let Some(callback) = callback {
        callback(event);
    }
    Ok(())
}

pub(crate) fn dispatch_drag_enter(
    session: &WebviewSessionState,
    event: WebviewDragEvent,
) -> Result<()> {
    let (id, tag) = (event.id.clone(), event.native_tag.clone());
    dispatch_webview_event(session, &id, &tag, |c| c.drag_enter.as_ref(), event)
}

pub(crate) fn dispatch_drag_over(
    session: &WebviewSessionState,
    event: WebviewDragEvent,
) -> Result<()> {
    let (id, tag) = (event.id.clone(), event.native_tag.clone());
    dispatch_webview_event(session, &id, &tag, |c| c.drag_over.as_ref(), event)
}

pub(crate) fn dispatch_drag_drop(
    session: &WebviewSessionState,
    event: WebviewDropEvent,
) -> Result<()> {
    let (id, tag) = (event.id.clone(), event.native_tag.clone());
    dispatch_webview_event(session, &id, &tag, |c| c.drag_drop.as_ref(), event)
}

pub(crate) fn dispatch_drag_leave(
    session: &WebviewSessionState,
    event: WebviewDragEvent,
) -> Result<()> {
    let (id, tag) = (event.id.clone(), event.native_tag.clone());
    dispatch_webview_event(session, &id, &tag, |c| c.drag_leave.as_ref(), event)
}

pub(crate) fn dispatch_pointer_down(
    session: &WebviewSessionState,
    event: WebviewPointerEvent,
) -> Result<()> {
    if !session.is_current_controller(&event.id, &event.native_tag)? {
        return Ok(());
    }
    if !event.x.is_finite()
        || !event.y.is_finite()
        || !(0..=4).contains(&event.button)
        || event.modifiers > 7
    {
        return Err(Error::from_reason("Invalid WebView pointer event"));
    }
    let (id, tag) = (event.id.clone(), event.native_tag.clone());
    dispatch_webview_event(session, &id, &tag, |c| c.pointer_down.as_ref(), event)
}

pub(crate) fn dispatch_page_begin(
    session: &WebviewSessionState,
    event: WebviewPageEvent,
) -> Result<()> {
    let (id, tag) = (event.id.clone(), event.native_tag.clone());
    dispatch_webview_event(session, &id, &tag, |c| c.page_begin.as_ref(), event)
}

pub(crate) fn dispatch_page_end(
    session: &WebviewSessionState,
    event: WebviewPageEvent,
) -> Result<()> {
    let (id, tag) = (event.id.clone(), event.native_tag.clone());
    dispatch_webview_event(session, &id, &tag, |c| c.page_end.as_ref(), event)
}

pub(crate) fn dispatch_download_end(
    session: &WebviewSessionState,
    event: WebviewDownloadEndEvent,
) -> Result<()> {
    let (id, tag) = (event.id.clone(), event.native_tag.clone());
    dispatch_webview_event(session, &id, &tag, |c| c.download_end.as_ref(), event)
}

pub(crate) fn dispatch_title_change(
    session: &WebviewSessionState,
    event: WebviewTitleChangeEvent,
) -> Result<()> {
    let (id, tag) = (event.id.clone(), event.native_tag.clone());
    dispatch_webview_event(session, &id, &tag, |c| c.title_change.as_ref(), event)
}

pub(crate) fn dispatch_load_error(
    session: &WebviewSessionState,
    event: WebviewLoadErrorEvent,
) -> Result<()> {
    let (id, tag) = (event.id.clone(), event.native_tag.clone());
    dispatch_webview_event(session, &id, &tag, |c| c.load_error.as_ref(), event)
}

pub(crate) fn dispatch_key_event(
    session: &WebviewSessionState,
    event: NativeWebviewKeyEvent,
) -> Result<()> {
    let (id, tag) = (event.id.clone(), event.native_tag.clone());
    dispatch_webview_event(session, &id, &tag, |c| c.key_event.as_ref(), event)
}

pub(crate) fn dispatch_audio_state(
    session: &WebviewSessionState,
    event: WebviewAudioStateEvent,
) -> Result<()> {
    let (id, tag) = (event.id.clone(), event.native_tag.clone());
    dispatch_webview_event(session, &id, &tag, |c| c.audio_state.as_ref(), event)
}

pub(crate) fn dispatch_window_exit(
    session: &WebviewSessionState,
    event: WebviewControllerEvent,
) -> Result<()> {
    let (id, tag) = (event.id.clone(), event.native_tag.clone());
    dispatch_webview_event(session, &id, &tag, |c| c.window_exit.as_ref(), event)
}

pub(crate) fn dispatch_render_exited(
    session: &WebviewSessionState,
    event: WebviewRenderExitedEvent,
) -> Result<()> {
    let (id, tag) = (event.id.clone(), event.native_tag.clone());
    dispatch_webview_event(session, &id, &tag, |c| c.render_exited.as_ref(), event)
}

pub(crate) fn dispatch_permission_request(
    session: &WebviewSessionState,
    event: WebviewPermissionRequestEvent,
) -> Result<()> {
    let (id, tag) = (event.id.clone(), event.native_tag.clone());
    dispatch_webview_event(session, &id, &tag, |c| c.permission_request.as_ref(), event)
}

pub(crate) fn dispatch_http_auth_request(
    session: &WebviewSessionState,
    event: WebviewHttpAuthRequestEvent,
) -> Result<()> {
    let (id, tag) = (event.id.clone(), event.native_tag.clone());
    dispatch_webview_event(session, &id, &tag, |c| c.http_auth_request.as_ref(), event)
}

pub(crate) fn dispatch_ssl_error(
    session: &WebviewSessionState,
    event: WebviewSslErrorEvent,
) -> Result<()> {
    let (id, tag) = (event.id.clone(), event.native_tag.clone());
    dispatch_webview_event(session, &id, &tag, |c| c.ssl_error.as_ref(), event)
}

pub(crate) fn dispatch_scale_change(
    session: &WebviewSessionState,
    event: WebviewScaleChangeEvent,
) -> Result<()> {
    let (id, tag) = (event.id.clone(), event.native_tag.clone());
    dispatch_webview_event(session, &id, &tag, |c| c.scale_change.as_ref(), event)
}

pub(crate) fn dispatch_fullscreen_change(
    session: &WebviewSessionState,
    event: WebviewFullScreenChangeEvent,
) -> Result<()> {
    let (id, tag) = (event.id.clone(), event.native_tag.clone());
    dispatch_webview_event(session, &id, &tag, |c| c.fullscreen_change.as_ref(), event)
}

#[cfg(test)]
mod tests {
    use std::sync::{
        atomic::{AtomicUsize, Ordering},
        Arc, Mutex,
    };

    use super::*;

    #[test]
    fn callback_builder_rejects_an_empty_declaration() {
        let session = WebviewSessionState::default();
        assert!(WebviewCallbacksBuilder::new("webview")
            .build_in_session(&session)
            .is_err());
    }

    #[test]
    fn stale_controller_callback_cannot_reach_a_replacement_webview() {
        let session = WebviewSessionState::default();
        let calls = Arc::new(AtomicUsize::new(0));
        let callback_calls = Arc::clone(&calls);
        WebviewCallbacksBuilder::new("stale-callback-test")
            .on_navigation_request(move |_| {
                callback_calls.fetch_add(1, Ordering::Relaxed);
                true
            })
            .build_in_session(&session)
            .unwrap();
        session
            .on_controller_attached("stale-callback-test", "native-new", false)
            .unwrap();

        let stale = navigation_decision(
            &session,
            WebviewNavigationRequest {
                id: "stale-callback-test".to_owned(),
                native_tag: "native-old".to_owned(),
                url: "https://stale.example".to_owned(),
            },
        )
        .unwrap();
        assert!(!stale.intercept);
        assert_eq!(calls.load(Ordering::Relaxed), 0);

        let current = navigation_decision(
            &session,
            WebviewNavigationRequest {
                id: "stale-callback-test".to_owned(),
                native_tag: "native-new".to_owned(),
                url: "https://current.example".to_owned(),
            },
        )
        .unwrap();
        assert!(current.intercept);
        assert_eq!(calls.load(Ordering::Relaxed), 1);
    }

    #[test]
    fn pointer_only_subscription_drops_stale_generations() {
        let session = WebviewSessionState::default();
        let count = Arc::new(AtomicUsize::new(0));
        let observed = Arc::clone(&count);
        WebviewCallbacksBuilder::new("pointer-test")
            .on_pointer_down(move |_| {
                observed.fetch_add(1, Ordering::Relaxed);
            })
            .build_in_session(&session)
            .unwrap();
        session
            .on_controller_attached("pointer-test", "new", false)
            .unwrap();
        let mut event = WebviewPointerEvent {
            id: "pointer-test".into(),
            native_tag: "old".into(),
            x: 1.5,
            y: -2.0,
            button: 0,
            modifiers: 7,
        };
        dispatch_pointer_down(&session, event.clone()).unwrap();
        assert_eq!(count.load(Ordering::Relaxed), 0);
        event.native_tag = "new".into();
        dispatch_pointer_down(&session, event.clone()).unwrap();
        assert_eq!(count.load(Ordering::Relaxed), 1);
        let mut invalid = event.clone();
        invalid.x = f64::NAN;
        assert!(dispatch_pointer_down(&session, invalid).is_err());
        session
            .on_controller_removed("pointer-test", "new")
            .unwrap();
        dispatch_pointer_down(&session, event).unwrap();
        assert_eq!(count.load(Ordering::Relaxed), 1);
        assert!(remove(&session, "pointer-test").unwrap());
    }

    #[test]
    fn options_and_is_empty_derive_from_callback_presence() {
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
            download_start: Some(Arc::new(|_| WebviewDownloadStartResponse::allow(None))),
            drag_enter: Some(Arc::new(|_| ())),
            new_window: Some(Arc::new(|_| false)),
            page_begin: Some(Arc::new(|_| ())),
            page_end: Some(Arc::new(|_| ())),
            title_change: Some(Arc::new(|_| ())),
            scale_change: Some(Arc::new(|_| ())),
            fullscreen_change: Some(Arc::new(|_| ())),
            download_end: Some(Arc::new(|_| ())),
            https_intercept: Some(Arc::new(|_| WebviewHttpsInterceptResponse::passthrough())),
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
        let session = WebviewSessionState::default();
        WebviewCallbacksBuilder::new("https-test")
            .on_navigation_request(|_| false)
            .build_in_session(&session)
            .unwrap();
        session
            .on_controller_attached("https-test", "native-h1", false)
            .unwrap();

        let stale = https_intercept_decision(
            &session,
            WebviewHttpsInterceptRequest {
                id: "https-test".to_owned(),
                native_tag: "native-old".to_owned(),
                url: "https://stale.example".to_owned(),
                ..Default::default()
            },
        )
        .unwrap();
        assert!(!stale.handled);

        let no_callback = https_intercept_decision(
            &session,
            WebviewHttpsInterceptRequest {
                id: "https-test".to_owned(),
                native_tag: "native-h1".to_owned(),
                url: "https://current.example".to_owned(),
                ..Default::default()
            },
        )
        .unwrap();
        assert!(!no_callback.handled);

        WebviewCallbacksBuilder::new("https-handle")
            .on_https_intercept_request(|_| WebviewHttpsInterceptResponse {
                handled: true,
                status: 200,
                mime_type: "text/html".to_owned(),
                body: b"<html>".to_vec(),
                ..Default::default()
            })
            .build_in_session(&session)
            .unwrap();
        session
            .on_controller_attached("https-handle", "native-h2", false)
            .unwrap();

        let handled = https_intercept_decision(
            &session,
            WebviewHttpsInterceptRequest {
                id: "https-handle".to_owned(),
                native_tag: "native-h2".to_owned(),
                url: "https://handled.example".to_owned(),
                ..Default::default()
            },
        )
        .unwrap();
        assert!(handled.handled);
        assert_eq!(handled.status, 200);
        assert_eq!(handled.mime_type, "text/html");
    }

    #[test]
    fn scale_fullscreen_download_new_window_and_key_dispatches_respect_generations() {
        let session = WebviewSessionState::default();
        let scales = Arc::new(Mutex::new(Vec::<(f64, f64)>::new()));
        let fullscreens = Arc::new(Mutex::new(Vec::<bool>::new()));
        let key_count = Arc::new(AtomicUsize::new(0));
        WebviewCallbacksBuilder::new("multi")
            .on_scale_change({
                let scales = Arc::clone(&scales);
                move |e| scales.lock().unwrap().push((e.old_scale, e.new_scale))
            })
            .on_fullscreen_change({
                let fullscreens = Arc::clone(&fullscreens);
                move |e| fullscreens.lock().unwrap().push(e.entering)
            })
            .on_download_start(|_| WebviewDownloadStartResponse::allow(Some("/tmp/dl.bin".into())))
            .on_new_window_request(|_| true)
            .on_key_event({
                let key_count = Arc::clone(&key_count);
                move |_| {
                    key_count.fetch_add(1, Ordering::Relaxed);
                }
            })
            .build_in_session(&session)
            .unwrap();
        session
            .on_controller_attached("multi", "cur", false)
            .unwrap();

        dispatch_scale_change(
            &session,
            WebviewScaleChangeEvent {
                id: "multi".into(),
                native_tag: "old".into(),
                old_scale: 100.0,
                new_scale: 150.0,
            },
        )
        .unwrap();
        dispatch_scale_change(
            &session,
            WebviewScaleChangeEvent {
                id: "multi".into(),
                native_tag: "cur".into(),
                old_scale: 100.0,
                new_scale: 125.0,
            },
        )
        .unwrap();
        assert_eq!(*scales.lock().unwrap(), vec![(100.0, 125.0)]);

        for entering in [true, false] {
            dispatch_fullscreen_change(
                &session,
                WebviewFullScreenChangeEvent {
                    id: "multi".into(),
                    native_tag: "cur".into(),
                    entering,
                },
            )
            .unwrap();
        }
        assert_eq!(*fullscreens.lock().unwrap(), vec![true, false]);

        let dl = download_start_decision(
            &session,
            WebviewDownloadStartRequest {
                id: "multi".into(),
                native_tag: "cur".into(),
                url: "https://dl.example/file".into(),
                temp_path: None,
                suggested_name: None,
                download_id: None,
            },
        )
        .unwrap();
        assert!(dl.allow);
        assert_eq!(dl.temp_path.as_deref(), Some("/tmp/dl.bin"));

        let nw = new_window_decision(
            &session,
            WebviewNewWindowRequest {
                id: "multi".into(),
                native_tag: "cur".into(),
                target_url: "https://popup.example".into(),
                is_alert: false,
                is_user_trigger: true,
            },
        )
        .unwrap();
        assert!(nw.allow);

        let key = NativeWebviewKeyEvent {
            id: "multi".into(),
            native_tag: "cur".into(),
            target_id: 0,
            kind: "key".into(),
            key: "Escape".into(),
            code: "Escape".into(),
            key_code: 27,
            shift: false,
            ctrl: false,
            alt: false,
            meta: false,
            repeat: false,
        };
        dispatch_key_event(&session, key).unwrap();
        assert_eq!(key_count.load(Ordering::Relaxed), 1);
    }
}
