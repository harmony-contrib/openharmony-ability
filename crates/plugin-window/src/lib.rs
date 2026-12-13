//! Asynchronous window plugin facade.
//!
//! Capabilities: `get-avoid-area` and multi-window operations (create OS sub-windows,
//! decorations, focus, move/resize/minimize/maximize, background color, blur and destruction).

use std::{
    cell::{Cell, RefCell},
    collections::HashMap,
    rc::Rc,
};

use napi_derive_ohos::napi;
use napi_ohos::{bindgen_prelude::Unknown, Error, Result};
use openharmony_ability::{
    impl_bridge_napi_type, AsyncBridge, AvoidArea, AvoidAreaType, BridgeCallOptions,
    BridgeContextRequirement, BridgeMainThreadEvent, BridgeNapiType, BridgePlugin, BridgeRuntime,
    OpenHarmonyApp, Rect,
};

mod cursor;
pub use cursor::{CustomCursorRequest, WindowIconRequest};

mod stack;
pub use stack::{WindowStackRequest, WindowStackResponse};

mod prompt;
pub use prompt::{
    WindowPromptChoiceRequest, WindowPromptChoiceResponse, WindowPromptRequest,
    WindowPromptResponse,
};

mod system_bars;
pub use system_bars::WindowStatusBarRequest;

pub struct WindowBridgePlugin;

impl BridgePlugin for WindowBridgePlugin {
    type Mode = AsyncBridge;

    const ID: &'static str = "ohos.window";
    const REQUIRED_CONTEXTS: &'static [BridgeContextRequirement] =
        &[BridgeContextRequirement::UiContext];

    fn on_main_thread_event<'env>(
        &self,
        event: BridgeMainThreadEvent<'env>,
    ) -> Result<Unknown<'env>> {
        match event.name() {
            "move-requested" => {
                let request: WindowMoveRequested = event.decode()?;
                validate_window_id(request.window_id)?;
                event.respond(WindowMoveResponse {
                    start_moving: take_window_move_request(request.window_id),
                })
            }
            "close-requested" => {
                let request: WindowCloseRequested = event.decode()?;
                if request.window_id < 0 {
                    return Err(Error::from_reason("window id must not be negative"));
                }
                event.respond(WindowCloseResponse {
                    prevent_close: request_window_close(request.window_id),
                })
            }
            name => Err(Error::from_reason(format!(
                "Unsupported ohos.window event '{name}'"
            ))),
        }
    }
}

#[napi(object)]
#[derive(Clone, Debug)]
pub struct WindowMoveRequested {
    pub window_id: i64,
}
impl_bridge_napi_type!(WindowMoveRequested, "ohos.window.MoveRequested");

#[napi(object)]
#[derive(Clone, Debug)]
pub struct WindowMoveResponse {
    pub start_moving: bool,
}
impl_bridge_napi_type!(WindowMoveResponse, "ohos.window.MoveResponse");

thread_local! {
    static MOVE_REQUESTS: RefCell<HashMap<i64, Rc<Cell<bool>>>> = RefCell::new(HashMap::new());
}

/// Defers a move decision only until the enclosing ArkUI touch callback.
pub struct WindowMoveSubscription {
    window_id: i64,
    pending: Rc<Cell<bool>>,
}

impl WindowMoveSubscription {
    pub fn new(window_id: i64) -> Self {
        let pending = Rc::new(Cell::new(false));
        MOVE_REQUESTS.with(|requests| requests.borrow_mut().insert(window_id, pending.clone()));
        Self { window_id, pending }
    }

    pub fn request(&self) {
        self.pending.set(true);
    }

    pub fn cancel(&self) {
        self.pending.set(false);
    }
}

impl Drop for WindowMoveSubscription {
    fn drop(&mut self) {
        MOVE_REQUESTS.with(|requests| {
            let mut requests = requests.borrow_mut();
            if requests
                .get(&self.window_id)
                .is_some_and(|pending| Rc::ptr_eq(pending, &self.pending))
            {
                requests.remove(&self.window_id);
            }
        });
    }
}

fn take_window_move_request(window_id: i64) -> bool {
    MOVE_REQUESTS.with(|requests| {
        requests
            .borrow()
            .get(&window_id)
            .is_some_and(|pending| pending.replace(false))
    })
}

#[napi(object)]
#[derive(Clone, Debug)]
pub struct WindowCloseRequested {
    pub window_id: i64,
}
impl_bridge_napi_type!(WindowCloseRequested, "ohos.window.CloseRequested");

#[napi(object)]
#[derive(Clone, Debug)]
pub struct WindowCloseResponse {
    pub prevent_close: bool,
}
impl_bridge_napi_type!(WindowCloseResponse, "ohos.window.CloseResponse");

type CloseHandler = Rc<dyn Fn() -> bool>;
thread_local! {
    static CLOSE_HANDLERS: RefCell<HashMap<i64, CloseHandler>> = RefCell::new(HashMap::new());
}

/// Keeps a native close interceptor alive on the UI thread.
pub struct WindowCloseSubscription {
    window_id: i64,
    handler: CloseHandler,
}

impl Drop for WindowCloseSubscription {
    fn drop(&mut self) {
        CLOSE_HANDLERS.with(|handlers| {
            let mut handlers = handlers.borrow_mut();
            if handlers
                .get(&self.window_id)
                .is_some_and(|handler| Rc::ptr_eq(handler, &self.handler))
            {
                handlers.remove(&self.window_id);
            }
        });
    }
}

/// Return true to defer destruction until the application finishes its close workflow.
pub fn on_window_close_requested(
    window_id: i64,
    handler: impl Fn() -> bool + 'static,
) -> WindowCloseSubscription {
    let handler: CloseHandler = Rc::new(handler);
    CLOSE_HANDLERS.with(|handlers| handlers.borrow_mut().insert(window_id, handler.clone()));
    WindowCloseSubscription { window_id, handler }
}

fn request_window_close(window_id: i64) -> bool {
    let handler = CLOSE_HANDLERS.with(|handlers| handlers.borrow().get(&window_id).cloned());
    handler.is_some_and(|handler| handler())
}

#[napi(object)]
#[derive(Clone, Debug)]
pub struct AvoidAreaRequest {
    pub area_type: i32,
}

impl_bridge_napi_type!(AvoidAreaRequest, "ohos.window.AvoidAreaRequest");

#[napi(object)]
#[derive(Clone, Debug)]
pub struct AvoidAreaResponse {
    pub area: RawAvoidArea,
}

impl_bridge_napi_type!(AvoidAreaResponse, "ohos.window.AvoidAreaResponse");

#[napi(object)]
#[derive(Clone, Debug)]
pub struct RawAvoidArea {
    pub visible: bool,
    pub left_rect: RawRect,
    pub top_rect: RawRect,
    pub right_rect: RawRect,
    pub bottom_rect: RawRect,
}

#[napi(object)]
#[derive(Clone, Debug)]
pub struct RawRect {
    pub top: i32,
    pub left: i32,
    pub width: i32,
    pub height: i32,
}

impl From<RawRect> for Rect {
    fn from(rect: RawRect) -> Self {
        Self {
            top: rect.top,
            left: rect.left,
            width: rect.width,
            height: rect.height,
        }
    }
}

impl From<RawAvoidArea> for AvoidArea {
    fn from(area: RawAvoidArea) -> Self {
        Self {
            visible: area.visible,
            left_rect: area.left_rect.into(),
            top_rect: area.top_rect.into(),
            right_rect: area.right_rect.into(),
            bottom_rect: area.bottom_rect.into(),
        }
    }
}

// ── Multi-window operations ────────────────────────────────────────────────────

#[napi(object)]
#[derive(Clone, Debug)]
pub struct WindowCreateRequest {
    pub name: String,
    pub width: i32,
    pub height: i32,
    pub x: i32,
    pub y: i32,
    /// Whether to show window decorations (title bar, drag area, close button).
    pub decorations: bool,
    /// Fully transparent window background.
    pub transparent: bool,
    /// Window background color in 0xAARRGGBB format; ignored when `transparent` is true.
    pub background_color: Option<u32>,
}

impl_bridge_napi_type!(WindowCreateRequest, "ohos.window.CreateRequest");

impl WindowCreateRequest {
    fn validate(&self) -> Result<()> {
        if self.name.trim().is_empty() {
            return Err(Error::from_reason("window name must not be empty"));
        }
        if self.width <= 0 || self.height <= 0 {
            return Err(Error::from_reason(
                "window width and height must be positive",
            ));
        }
        Ok(())
    }
}

#[napi(object)]
#[derive(Clone, Debug)]
pub struct WindowCreateResponse {
    pub window_id: i64,
}

impl_bridge_napi_type!(WindowCreateResponse, "ohos.window.CreateResponse");

#[napi(object)]
#[derive(Clone, Debug)]
pub struct WindowIdRequest {
    pub window_id: i64,
}

impl_bridge_napi_type!(WindowIdRequest, "ohos.window.WindowIdRequest");

#[napi(object)]
#[derive(Clone, Debug)]
pub struct WindowDecorationsRequest {
    pub window_id: i64,
    pub decorations: bool,
}

impl_bridge_napi_type!(WindowDecorationsRequest, "ohos.window.DecorationsRequest");

#[napi(object)]
#[derive(Clone, Debug)]
pub struct WindowFullscreenRequest {
    pub window_id: i64,
    pub on: bool,
}

impl_bridge_napi_type!(WindowFullscreenRequest, "ohos.window.FullscreenRequest");

#[napi(object)]
#[derive(Clone, Debug)]
pub struct WindowColorRequest {
    pub window_id: i64,
    pub color: u32,
}

impl_bridge_napi_type!(WindowColorRequest, "ohos.window.ColorRequest");

#[napi(object)]
#[derive(Clone, Debug)]
pub struct WindowBlurRequest {
    pub window_id: i64,
    pub radius: f64,
}

impl_bridge_napi_type!(WindowBlurRequest, "ohos.window.BlurRequest");

#[napi(object)]
#[derive(Clone, Debug)]
pub struct WindowMoveRequest {
    pub window_id: i64,
    pub x: i64,
    pub y: i64,
}

impl_bridge_napi_type!(WindowMoveRequest, "ohos.window.MoveRequest");

#[napi(object)]
#[derive(Clone, Debug)]
pub struct WindowResizeRequest {
    pub window_id: i64,
    pub width: i64,
    pub height: i64,
}

impl_bridge_napi_type!(WindowResizeRequest, "ohos.window.ResizeRequest");

#[napi(object)]
#[derive(Clone, Debug)]
pub struct WindowFocusableRequest {
    pub window_id: i64,
    pub focusable: bool,
}

impl_bridge_napi_type!(WindowFocusableRequest, "ohos.window.FocusableRequest");

#[napi(object)]
#[derive(Clone, Debug)]
pub struct WindowTouchableRequest {
    pub window_id: i64,
    pub touchable: bool,
}

impl_bridge_napi_type!(WindowTouchableRequest, "ohos.window.TouchableRequest");

#[napi(object)]
#[derive(Clone, Debug)]
pub struct WindowTopmostRequest {
    pub window_id: i64,
    pub topmost: bool,
}

impl_bridge_napi_type!(WindowTopmostRequest, "ohos.window.TopmostRequest");

#[napi(object)]
#[derive(Clone, Debug)]
pub struct WindowTitleRequest {
    pub window_id: i64,
    pub title: String,
}

impl_bridge_napi_type!(WindowTitleRequest, "ohos.window.TitleRequest");

#[napi(object)]
#[derive(Clone, Debug)]
pub struct WindowLimitsRequest {
    pub window_id: i64,
    pub min_width: i64,
    pub min_height: i64,
    pub max_width: i64,
    pub max_height: i64,
}

impl_bridge_napi_type!(WindowLimitsRequest, "ohos.window.LimitsRequest");

#[napi(object)]
#[derive(Clone, Debug)]
pub struct ImePositionRequest {
    pub window_id: i64,
    pub x: i64,
    pub y: i64,
}

impl_bridge_napi_type!(ImePositionRequest, "ohos.window.ImePositionRequest");

#[napi(object)]
#[derive(Clone, Debug)]
pub struct ImePositionResponse {
    pub ok: bool,
    pub code: i32,
    pub message: String,
}

impl_bridge_napi_type!(ImePositionResponse, "ohos.window.ImePositionResponse");

#[napi(object)]
#[derive(Clone, Debug)]
pub struct WindowDraggableRequest {
    pub window_id: i64,
    pub enable: bool,
}

impl_bridge_napi_type!(WindowDraggableRequest, "ohos.window.DraggableRequest");

#[napi(object)]
#[derive(Clone, Debug)]
pub struct WindowKeepScreenOnRequest {
    pub window_id: i64,
    pub on: bool,
}

impl_bridge_napi_type!(WindowKeepScreenOnRequest, "ohos.window.KeepScreenOnRequest");

#[napi(object)]
#[derive(Clone, Debug)]
pub struct CursorIconRequest {
    pub window_id: i64,
    /// PointerStyle id as understood by WindowManager.setPointerStyle.
    pub style: i32,
}

impl_bridge_napi_type!(CursorIconRequest, "ohos.window.CursorIconRequest");

#[napi(object)]
#[derive(Clone, Debug)]
pub struct CursorVisibleRequest {
    /// Global pointer visibility. `pointer.setPointerVisible` is process-wide
    /// (not per-window), so this request deliberately carries no window id.
    pub visible: bool,
}

impl_bridge_napi_type!(CursorVisibleRequest, "ohos.window.CursorVisibleRequest");

#[napi(object)]
#[derive(Clone, Debug)]
pub struct DecorationFlagsRequest {
    pub window_id: i64,
    /// FLAG bit-field (closable=1, maximizable=2, minimizable=4, resizable=8).
    pub flags: i32,
}

impl_bridge_napi_type!(DecorationFlagsRequest, "ohos.window.DecorationFlagsRequest");

#[napi(object)]
#[derive(Clone, Debug)]
pub struct WindowPrivacyRequest {
    pub window_id: i64,
    pub enabled: bool,
}

impl_bridge_napi_type!(WindowPrivacyRequest, "ohos.window.PrivacyRequest");

#[napi(object)]
#[derive(Clone, Debug)]
pub struct WindowShadowRequest {
    pub window_id: i64,
    pub enabled: bool,
    pub radius: f64,
}

impl_bridge_napi_type!(WindowShadowRequest, "ohos.window.ShadowRequest");

/// Title-bar button cluster rectangle in virtual pixels (`vp`).
///
/// `right` is the distance from the window's right edge (per OHOS `TitleButtonRect`).
/// When `available` is `false`, the device or window type does not expose title buttons
/// and the geometry fields are zero.
#[napi(object)]
#[derive(Clone, Debug)]
pub struct WindowTitleButtonRectResponse {
    pub available: bool,
    pub right: i32,
    pub top: i32,
    pub width: i32,
    pub height: i32,
}

impl_bridge_napi_type!(
    WindowTitleButtonRectResponse,
    "ohos.window.TitleButtonRectResponse"
);

#[napi(object)]
#[derive(Clone, Debug)]
pub struct WindowInputRegionRequest {
    pub window_id: i64,
    pub rects: Vec<RawRect>,
    pub reset: bool,
}

impl_bridge_napi_type!(WindowInputRegionRequest, "ohos.window.InputRegionRequest");

#[napi(object)]
#[derive(Clone, Debug)]
pub struct RealWindowIdResponse {
    pub window_id: i64,
}

impl_bridge_napi_type!(RealWindowIdResponse, "ohos.window.RealWindowIdResponse");

/// Atomic geometry snapshot for one window from `win.getWindowProperties()`:
/// `window_rect` (WM outer rect) and `drawable_rect` (raw OS window-relative
/// drawable rect, deducting system container-modal decorations only), both in
/// physical px.
#[napi(object)]
#[derive(Clone, Debug)]
pub struct WindowRectsResponse {
    pub window_rect: RawRect,
    pub drawable_rect: RawRect,
}

impl_bridge_napi_type!(WindowRectsResponse, "ohos.window.RectsResponse");

/// On-demand client-area geometry snapshot for one window in physical px:
/// `window_rect` (WM outer rect) and `client_rect` (window-relative client area
/// deducting both OS system decorations and any currently visible framework
/// `FloatPage` title bar, while keeping client-area shell slots inside).
#[napi(object)]
#[derive(Clone, Debug)]
pub struct WindowClientRectsResponse {
    pub window_rect: RawRect,
    pub client_rect: RawRect,
}

impl_bridge_napi_type!(WindowClientRectsResponse, "ohos.window.ClientRectsResponse");

#[napi(object)]
#[derive(Clone, Debug)]
pub struct WindowAcknowledgement {
    pub accepted: bool,
}

impl_bridge_napi_type!(WindowAcknowledgement, "ohos.window.Acknowledgement");

impl WindowAcknowledgement {
    fn ensure(self) -> Result<()> {
        if self.accepted {
            Ok(())
        } else {
            Err(Error::from_reason(
                "Window plugin rejected the requested operation",
            ))
        }
    }
}

#[napi(object)]
#[derive(Clone, Debug)]
pub struct WindowStateResponse {
    pub value: bool,
}

impl_bridge_napi_type!(WindowStateResponse, "ohos.window.StateResponse");

/// Physical pixels relative to the owning display, including native decorations.
#[napi(object)]
#[derive(Clone, Debug)]
pub struct WindowDisplayGeometry {
    pub display_id: i64,
    pub bounds: RawRect,
    pub content_bounds: RawRect,
    pub component_bounds: Option<RawRect>,
}
impl_bridge_napi_type!(WindowDisplayGeometry, "ohos.window.DisplayGeometry");

#[napi(object)]
#[derive(Clone, Debug)]
pub struct WindowDisplayBoundsRequest {
    pub window_id: i64,
    pub display_id: i64,
    pub x: i64,
    pub y: i64,
    pub width: i64,
    pub height: i64,
}
impl_bridge_napi_type!(
    WindowDisplayBoundsRequest,
    "ohos.window.DisplayBoundsRequest"
);

impl WindowDisplayBoundsRequest {
    fn validate(&self) -> Result<()> {
        validate_window_id(self.window_id)?;
        validate_window_id(self.display_id)?;
        if i32::try_from(self.x).is_err()
            || i32::try_from(self.y).is_err()
            || !(1..=i64::from(i32::MAX)).contains(&self.width)
            || !(1..=i64::from(i32::MAX)).contains(&self.height)
        {
            return Err(Error::from_reason(
                "display bounds require signed 32-bit coordinates and positive sizes",
            ));
        }
        Ok(())
    }
}

const MAX_SAFE_JAVASCRIPT_INTEGER: i64 = 9_007_199_254_740_991;
const MAX_WINDOW_DIMENSION: i64 = i32::MAX as i64;

fn validate_window_id(window_id: i64) -> Result<()> {
    if !(0..=MAX_SAFE_JAVASCRIPT_INTEGER).contains(&window_id) {
        return Err(Error::from_reason(
            "window id must be a non-negative JavaScript-safe integer",
        ));
    }
    Ok(())
}

fn validate_created_window_id(window_id: i64) -> Result<()> {
    if !(1..=MAX_WINDOW_DIMENSION).contains(&window_id) {
        return Err(Error::from_reason(
            "create-os-window returned invalid native window id (must be a positive 32-bit signed integer)",
        ));
    }
    Ok(())
}

fn validate_real_window_id(window_id: i64) -> Result<()> {
    if !(1..=MAX_WINDOW_DIMENSION).contains(&window_id) {
        return Err(Error::from_reason(
            "real window id must be a positive 32-bit signed integer",
        ));
    }
    Ok(())
}

fn validate_platform_integer(name: &str, value: i64) -> Result<()> {
    if !(-MAX_SAFE_JAVASCRIPT_INTEGER..=MAX_SAFE_JAVASCRIPT_INTEGER).contains(&value) {
        return Err(Error::from_reason(format!(
            "window {name} must be a JavaScript-safe integer"
        )));
    }
    Ok(())
}

fn validate_resize_args(window_id: i64, width: i64, height: i64) -> Result<()> {
    validate_window_id(window_id)?;
    if width <= 0 || height <= 0 {
        return Err(Error::from_reason(
            "window width and height must be positive",
        ));
    }
    if width > MAX_WINDOW_DIMENSION || height > MAX_WINDOW_DIMENSION {
        return Err(Error::from_reason(
            "window width and height must not exceed i32::MAX",
        ));
    }
    Ok(())
}

fn validate_limits_args(
    window_id: i64,
    min_width: i64,
    min_height: i64,
    max_width: i64,
    max_height: i64,
) -> Result<()> {
    validate_window_id(window_id)?;
    for (name, value) in [
        ("minWidth", min_width),
        ("minHeight", min_height),
        ("maxWidth", max_width),
        ("maxHeight", max_height),
    ] {
        if value < 0 {
            return Err(Error::from_reason(format!(
                "window limit {name} must be non-negative"
            )));
        }
        if value > MAX_WINDOW_DIMENSION {
            return Err(Error::from_reason(format!(
                "window limit {name} must not exceed i32::MAX"
            )));
        }
    }
    if min_width > 0 && max_width > 0 && min_width > max_width {
        return Err(Error::from_reason(
            "window minWidth must not exceed maxWidth",
        ));
    }
    if min_height > 0 && max_height > 0 && min_height > max_height {
        return Err(Error::from_reason(
            "window minHeight must not exceed maxHeight",
        ));
    }
    Ok(())
}

fn validate_client_rects_response(response: WindowClientRectsResponse) -> Result<(Rect, Rect)> {
    let outer = response.window_rect;
    let client = response.client_rect;
    if outer.width <= 0 || outer.height <= 0 {
        return Err(Error::from_reason(
            "window client rects returned non-positive window dimensions",
        ));
    }
    if i64::from(outer.left) + i64::from(outer.width) > MAX_WINDOW_DIMENSION
        || i64::from(outer.top) + i64::from(outer.height) > MAX_WINDOW_DIMENSION
    {
        return Err(Error::from_reason(
            "window client rects returned overflowing window bounds",
        ));
    }
    if client.width <= 0 || client.height <= 0 {
        return Err(Error::from_reason(
            "window client rects returned non-positive client dimensions",
        ));
    }
    if client.left < 0 || client.top < 0 {
        return Err(Error::from_reason(
            "window client rects returned negative client origin",
        ));
    }
    if i64::from(client.left) + i64::from(client.width) > i64::from(outer.width)
        || i64::from(client.top) + i64::from(client.height) > i64::from(outer.height)
    {
        return Err(Error::from_reason(
            "window client rect extends outside window rect",
        ));
    }
    Ok((outer.into(), client.into()))
}

/// Worker-safe facade for component-window queries and OS sub-window management.
#[derive(Clone)]
pub struct WindowClient {
    bridge: BridgeRuntime,
}

#[cfg(feature = "api-15")]
fn window_native_error(context: &str, error: impl std::fmt::Display) -> Error {
    Error::from_reason(format!("{context}: {error}"))
}

impl WindowClient {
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
            .call_async::<WindowBridgePlugin, Request, Response>(
                action,
                request,
                BridgeCallOptions::default(),
            )
            .await
    }

    /// Queries the avoid area of the Window that owns the attached DefaultXComponent.
    pub async fn query_avoid_area(&self, area_type: AvoidAreaType) -> Result<AvoidArea> {
        let response = self
            .call::<AvoidAreaRequest, AvoidAreaResponse>(
                "get-avoid-area",
                AvoidAreaRequest {
                    area_type: area_type.into(),
                },
            )
            .await?;
        Ok(response.area.into())
    }

    /// Creates and fully configures an OS sub-window before returning its platform window id.
    ///
    /// NOTE: no production callers — window creation goes through the core path
    /// (`openharmony_ability::window::create_os_window`, NEXT_WINDOW_ID + TSFN →
    /// WindowManager.createSubWindow), which tao's `Window::new` invokes. This
    /// bridge-path variant returns an OHOS-assigned id disconnected from the
    /// NEXT_WINDOW_ID registry (no tao Window, no per-window rect registration,
    /// not tracked by window-state). See openspec change
    /// p1-window-state-per-window-rect design.md Non-Goals, and
    /// docs/decoupling-plan-v2.md N12 — if that migration ever routes window
    /// creation through this client, id-registry alignment + rect registration
    /// must be designed as part of it.
    pub async fn create_os_window(&self, request: WindowCreateRequest) -> Result<i64> {
        request.validate()?;
        let window_id = self
            .call::<WindowCreateRequest, WindowCreateResponse>("create-os-window", request)
            .await?
            .window_id;
        validate_created_window_id(window_id)?;
        Ok(window_id)
    }

    pub async fn set_window_decorations(&self, window_id: i64, decorations: bool) -> Result<()> {
        validate_window_id(window_id)?;
        self.call::<WindowDecorationsRequest, WindowAcknowledgement>(
            "set-decorations",
            WindowDecorationsRequest {
                window_id,
                decorations,
            },
        )
        .await?
        .ensure()
    }

    /// Toggles immersive fullscreen layout. `on=true` enters fullscreen
    /// (`setWindowLayoutFullScreen(true)` + hide system bars); `on=false`
    /// reverses it. Replaces the legacy top-level `set_fullscreen` which went
    /// through the dead `get_helper()` transport.
    pub async fn set_fullscreen(&self, window_id: i64, on: bool) -> Result<()> {
        validate_window_id(window_id)?;
        self.call::<WindowFullscreenRequest, WindowAcknowledgement>(
            "set-fullscreen",
            WindowFullscreenRequest { window_id, on },
        )
        .await?
        .ensure()
    }

    pub async fn set_window_background_color(&self, window_id: i64, color: u32) -> Result<()> {
        validate_window_id(window_id)?;
        self.call::<WindowColorRequest, WindowAcknowledgement>(
            "set-background-color",
            WindowColorRequest { window_id, color },
        )
        .await?
        .ensure()
    }

    /// Sets the background blur radius for a window's WebView and native render surface.
    pub async fn set_window_blur(&self, window_id: i64, radius: f64) -> Result<()> {
        validate_window_id(window_id)?;
        if !radius.is_finite() || radius < 0.0 {
            return Err(Error::from_reason(
                "window backdrop blur radius must be a non-negative finite number",
            ));
        }
        self.call::<WindowBlurRequest, WindowAcknowledgement>(
            "set-blur",
            WindowBlurRequest { window_id, radius },
        )
        .await?
        .ensure()
    }

    pub async fn focus_window(&self, window_id: i64) -> Result<()> {
        self.window_command("focus", window_id).await
    }

    pub async fn set_window_focusable(&self, window_id: i64, focusable: bool) -> Result<()> {
        validate_window_id(window_id)?;
        self.call::<WindowFocusableRequest, WindowAcknowledgement>(
            "set-focusable",
            WindowFocusableRequest {
                window_id,
                focusable,
            },
        )
        .await?
        .ensure()
    }

    /// Sets whether a window consumes touch/mouse events.
    ///
    /// `touchable = false` makes the window pass-through (maps to the consumer's
    /// ignore-cursor-events API). The negation is applied by the windowing backend caller.
    pub async fn set_window_touchable(&self, window_id: i64, touchable: bool) -> Result<()> {
        validate_window_id(window_id)?;
        self.call::<WindowTouchableRequest, WindowAcknowledgement>(
            "set-touchable",
            WindowTouchableRequest {
                window_id,
                touchable,
            },
        )
        .await?
        .ensure()
    }

    pub async fn move_window_to(&self, window_id: i64, x: i64, y: i64) -> Result<()> {
        validate_window_id(window_id)?;
        validate_platform_integer("x coordinate", x)?;
        validate_platform_integer("y coordinate", y)?;
        self.call::<WindowMoveRequest, WindowAcknowledgement>(
            "move-to",
            WindowMoveRequest { window_id, x, y },
        )
        .await?
        .ensure()
    }

    /// Query the window and drawable content in physical display-local pixels.
    pub async fn get_geometry_on_display(&self, window_id: i64) -> Result<WindowDisplayGeometry> {
        validate_window_id(window_id)?;
        let result = self
            .call::<WindowIdRequest, WindowDisplayGeometry>(
                "get-geometry-on-display",
                WindowIdRequest { window_id },
            )
            .await?;
        validate_window_id(result.display_id)?;
        if result.bounds.width <= 0
            || result.bounds.height <= 0
            || result.content_bounds.width < 0
            || result.content_bounds.height < 0
        {
            return Err(Error::from_reason(
                "window returned invalid display geometry",
            ));
        }
        Ok(result)
    }

    /// Place a floating window on an explicit display (API 15+). Coordinates and
    /// dimensions are physical pixels relative to that display's origin.
    pub async fn set_bounds_on_display(&self, request: WindowDisplayBoundsRequest) -> Result<()> {
        request.validate()?;
        self.call::<WindowDisplayBoundsRequest, WindowAcknowledgement>(
            "set-bounds-on-display",
            request,
        )
        .await?
        .ensure()
    }

    pub async fn resize_window(&self, window_id: i64, width: i64, height: i64) -> Result<()> {
        validate_resize_args(window_id, width, height)?;
        self.call::<WindowResizeRequest, WindowAcknowledgement>(
            "resize",
            WindowResizeRequest {
                window_id,
                width,
                height,
            },
        )
        .await?
        .ensure()
    }

    /// Resizes the window so its exact client area (deducting both OS system
    /// decorations and any currently visible `FloatPage` CSD title bar) becomes
    /// `width` x `height` px, computed on demand in ArkTS from one
    /// `getWindowProperties()` read. Paired with [`Self::get_client_rects`].
    pub async fn resize_inner_window(&self, window_id: i64, width: i64, height: i64) -> Result<()> {
        validate_resize_args(window_id, width, height)?;
        self.call::<WindowResizeRequest, WindowAcknowledgement>(
            "resize-inner",
            WindowResizeRequest {
                window_id,
                width,
                height,
            },
        )
        .await?
        .ensure()
    }

    /// Queries the outer (WM) rect and the exact window-relative client rect for
    /// one window in physical px.
    ///
    /// Computed on demand in ArkTS: deducts both OS system decorations (SSD) and
    /// any currently visible `FloatPage` title bar (CSD), while keeping client-area
    /// shell slots (menubar, navigation bars) inside `client_rect`. Paired with
    /// [`Self::resize_inner_window`] and [`Self::set_client_limits`].
    pub async fn get_client_rects(&self, window_id: i64) -> Result<(Rect, Rect)> {
        validate_window_id(window_id)?;
        let response = self
            .call::<WindowIdRequest, WindowClientRectsResponse>(
                "get-client-rects",
                WindowIdRequest { window_id },
            )
            .await?;
        validate_client_rects_response(response)
    }

    /// Queries the outer (WM) rect and the raw OS window-relative `drawableRect`
    /// for one window from a single atomic `getWindowProperties()` snapshot
    /// (physical px).
    ///
    /// Returns raw OS `drawableRect` (system container-modal decorations only;
    /// does not deduct ArkTS `FloatPage` CSD title bars). Use
    /// [`Self::get_client_rects`] when saving or restoring client-area dimensions.
    pub async fn get_window_rects(&self, window_id: i64) -> Result<(Rect, Rect)> {
        validate_window_id(window_id)?;
        let response = self
            .call::<WindowIdRequest, WindowRectsResponse>(
                "get-window-rects",
                WindowIdRequest { window_id },
            )
            .await?;
        Ok((response.window_rect.into(), response.drawable_rect.into()))
    }

    /// Synchronous API 15+ fast path for [`Self::get_window_rects`] via
    /// `OH_WindowManager_GetWindowProperties`. `real_window_id` is the native
    /// OHOS window id (`getWindowProperties().id`).
    ///
    /// Returns raw OS `(window_rect, drawable_rect)` from one atomic native call
    /// (does not deduct ArkTS `FloatPage` CSD title bars).
    #[cfg(feature = "api-15")]
    pub fn get_window_rects_sync(&self, real_window_id: i64) -> Result<(Rect, Rect)> {
        let real_window_id = i32::try_from(real_window_id)
            .map_err(|_| Error::from_reason("real window id out of i32 range"))?;
        let rects = openharmony_ability::get_window_rects(real_window_id)
            .map_err(|error| window_native_error("get-window-rects", error))?;
        Ok((rects.window_rect, rects.drawable_rect))
    }

    pub async fn minimize_window(&self, window_id: i64) -> Result<()> {
        self.window_command("minimize", window_id).await
    }

    pub async fn maximize_window(&self, window_id: i64) -> Result<()> {
        self.window_command("maximize", window_id).await
    }

    pub async fn restore_window(&self, window_id: i64) -> Result<()> {
        self.window_command("restore", window_id).await
    }

    pub async fn recover_window(&self, window_id: i64) -> Result<()> {
        self.window_command("recover", window_id).await
    }

    pub async fn show_window(&self, window_id: i64) -> Result<()> {
        self.window_command("show", window_id).await
    }

    /// Destroys one OS sub-window and releases its plugin-local handle.
    pub async fn destroy_window(&self, window_id: i64) -> Result<()> {
        self.window_command("destroy-window", window_id).await
    }

    pub async fn is_window_maximized(&self, window_id: i64) -> Result<bool> {
        self.window_state("is-maximized", window_id).await
    }

    pub async fn is_window_minimized(&self, window_id: i64) -> Result<bool> {
        self.window_state("is-minimized", window_id).await
    }

    /// Keeps the window above all others. On API 14+, requires the
    /// `ohos.permission.WINDOW_TOPMOST` permission (platform errors propagate).
    /// On API < 14, the ArkTS side logs a warning and returns as a no-op.
    pub async fn set_window_topmost(&self, window_id: i64, topmost: bool) -> Result<()> {
        validate_window_id(window_id)?;
        self.call::<WindowTopmostRequest, WindowAcknowledgement>(
            "set-topmost",
            WindowTopmostRequest { window_id, topmost },
        )
        .await?
        .ensure()
    }

    pub async fn set_window_title(&self, window_id: i64, title: String) -> Result<()> {
        validate_window_id(window_id)?;
        if title.chars().count() > 1024 {
            return Err(Error::from_reason(
                "window title must be at most 1024 characters",
            ));
        }
        self.call::<WindowTitleRequest, WindowAcknowledgement>(
            "set-title",
            WindowTitleRequest { window_id, title },
        )
        .await?
        .ensure()
    }

    /// Sets min/max outer-frame window size limits in physical pixels; 0 means no
    /// limit (system default). Requires API11+.
    ///
    /// Use [`Self::set_client_limits`] when specifying client-area size limits
    /// excluding OS system decorations and visible `FloatPage` CSD title bars.
    pub async fn set_window_limits(
        &self,
        window_id: i64,
        min_width: i64,
        min_height: i64,
        max_width: i64,
        max_height: i64,
    ) -> Result<()> {
        validate_limits_args(window_id, min_width, min_height, max_width, max_height)?;
        self.call::<WindowLimitsRequest, WindowAcknowledgement>(
            "set-limits",
            WindowLimitsRequest {
                window_id,
                min_width,
                min_height,
                max_width,
                max_height,
            },
        )
        .await?
        .ensure()
    }

    /// Sets min/max client-area window size limits in physical pixels; 0 means no
    /// limit (system default). ArkTS compensates on demand for both OS system
    /// decorations (SSD) and any currently visible `FloatPage` CSD title bar, and
    /// skips geometry reads when all four limits are 0. OS `setWindowLimits`
    /// requires API 11+, while exact Float CSD `WindowTitleBar` measurement uses
    /// ArkUI `FrameNode` inspection (API 12+).
    pub async fn set_client_limits(
        &self,
        window_id: i64,
        min_width: i64,
        min_height: i64,
        max_width: i64,
        max_height: i64,
    ) -> Result<()> {
        validate_limits_args(window_id, min_width, min_height, max_width, max_height)?;
        self.call::<WindowLimitsRequest, WindowAcknowledgement>(
            "set-client-limits",
            WindowLimitsRequest {
                window_id,
                min_width,
                min_height,
                max_width,
                max_height,
            },
        )
        .await?
        .ensure()
    }

    /// Emulates user attention via a system notification. Fire-and-forget on the
    /// ArkTS side: publish failures (including the 1600004 enable-notification
    /// retry path) are logged, not propagated — attention is best-effort.
    pub async fn request_user_attention(&self, window_id: i64) -> Result<()> {
        self.window_command("request-user-attention", window_id)
            .await
    }

    /// Notifies the IME of the cursor rect (physical pixels). Requires a focused
    /// editor; `ok=false, code=12800009` means none was focused, which is normal.
    pub async fn set_ime_position(
        &self,
        window_id: i64,
        x: i64,
        y: i64,
    ) -> Result<ImePositionResponse> {
        validate_window_id(window_id)?;
        validate_platform_integer("x coordinate", x)?;
        validate_platform_integer("y coordinate", y)?;
        self.call::<ImePositionRequest, ImePositionResponse>(
            "set-ime-position",
            ImePositionRequest { window_id, x, y },
        )
        .await
    }

    /// Allows/forbids edge-drag resizing. Requires API20+.
    pub async fn set_window_draggable(&self, window_id: i64, enable: bool) -> Result<()> {
        validate_window_id(window_id)?;
        self.call::<WindowDraggableRequest, WindowAcknowledgement>(
            "set-draggable",
            WindowDraggableRequest { window_id, enable },
        )
        .await?
        .ensure()
    }

    /// Allows/forbids user-initiated edge-drag resizing, routed by window kind:
    /// UIAbility windows (`setResizeByDragEnabled`, API 14+) vs sub-windows
    /// (`enableDrag`, API 20+).
    pub async fn set_resize_by_drag(&self, window_id: i64, enable: bool) -> Result<()> {
        validate_window_id(window_id)?;
        self.call::<WindowDraggableRequest, WindowAcknowledgement>(
            "set-resize-by-drag",
            WindowDraggableRequest { window_id, enable },
        )
        .await?
        .ensure()
    }

    pub async fn set_keep_screen_on(&self, window_id: i64, on: bool) -> Result<()> {
        validate_window_id(window_id)?;
        self.call::<WindowKeepScreenOnRequest, WindowAcknowledgement>(
            "set-keep-screen-on",
            WindowKeepScreenOnRequest { window_id, on },
        )
        .await?
        .ensure()
    }

    /// Sets the pointer cursor style for one window (PointerStyle id, resolved
    /// by the caller from `window::CursorIcon`; ArkTS validates the range).
    pub async fn set_cursor_icon(&self, window_id: i64, style: i32) -> Result<()> {
        validate_window_id(window_id)?;
        self.call::<CursorIconRequest, WindowAcknowledgement>(
            "set-cursor-icon",
            CursorIconRequest { window_id, style },
        )
        .await?
        .ensure()
    }

    /// Synchronous API 22+ fast path for [`Self::set_cursor_icon`] via
    /// `OH_Input_SetPointerStyle`. `real_window_id` is the native OHOS window id.
    #[cfg(feature = "api-22")]
    pub fn set_cursor_icon_sync(&self, real_window_id: i64, style: i32) -> Result<()> {
        let real_window_id = i32::try_from(real_window_id)
            .map_err(|_| Error::from_reason("real window id out of i32 range"))?;
        openharmony_ability::set_pointer_style(real_window_id, style)
            .map_err(|error| window_native_error("set-cursor-icon", error))
    }

    /// Synchronous API 20+ query for the current pointer location `(display_id, x, y)`
    /// in display-local physical px.
    #[cfg(feature = "api-20")]
    pub fn pointer_location_sync(&self) -> Result<(i32, f64, f64)> {
        let location = openharmony_ability::pointer_location()
            .map_err(|error| window_native_error("pointer-location", error))?;
        Ok((location.display_id, location.x, location.y))
    }

    /// Sets the GLOBAL pointer visibility (`pointer.setPointerVisible`).
    ///
    /// When `api-22` is enabled, tries `OH_Input_SetPointerVisible` first and
    /// falls back to the ArkTS bridge action on `801` (`NotSupported`).
    pub async fn set_cursor_visible(&self, visible: bool) -> Result<()> {
        #[cfg(feature = "api-22")]
        match openharmony_ability::set_pointer_visible(visible) {
            Ok(()) => return Ok(()),
            Err(openharmony_ability::PointerError::NotSupported) => {}
            Err(error) => return Err(window_native_error("set-cursor-visible", error)),
        }
        self.call::<CursorVisibleRequest, WindowAcknowledgement>(
            "set-cursor-visible",
            CursorVisibleRequest { visible },
        )
        .await?
        .ensure()
    }

    /// Returns `false` when the device cannot control pointer visibility.
    pub async fn try_set_cursor_visible(&self, visible: bool) -> Result<bool> {
        #[cfg(feature = "api-22")]
        match openharmony_ability::set_pointer_visible(visible) {
            Ok(()) => return Ok(true),
            Err(openharmony_ability::PointerError::NotSupported) => {}
            Err(error) => return Err(window_native_error("set-cursor-visible", error)),
        }
        Ok(self
            .call::<CursorVisibleRequest, WindowAcknowledgement>(
                "set-cursor-visible",
                CursorVisibleRequest { visible },
            )
            .await?
            .accepted)
    }

    /// Applies the decoration flag bit-field (closable=1, maximizable=2,
    /// minimizable=4, resizable=8) that gates the matching window operations
    /// on the ArkTS side.
    pub async fn set_window_decoration_flags(&self, window_id: i64, flags: i32) -> Result<()> {
        validate_window_id(window_id)?;
        self.call::<DecorationFlagsRequest, WindowAcknowledgement>(
            "set-decoration-flags",
            DecorationFlagsRequest { window_id, flags },
        )
        .await?
        .ensure()
    }

    /// Resolves a logical window id (`0` = the calling module's component window,
    /// which is the Ability main window only when mounted there) to the real
    /// OHOS window id (`getWindowProperties().id`) required by native
    /// `OH_WindowManager_*` C APIs.
    pub async fn get_real_window_id(&self, window_id: i64) -> Result<i64> {
        validate_window_id(window_id)?;
        let real_id = self
            .call::<WindowIdRequest, RealWindowIdResponse>(
                "get-real-window-id",
                WindowIdRequest { window_id },
            )
            .await?
            .window_id;
        validate_real_window_id(real_id)?;
        Ok(real_id)
    }

    pub async fn set_window_privacy_mode(&self, window_id: i64, enabled: bool) -> Result<()> {
        validate_window_id(window_id)?;
        self.call::<WindowPrivacyRequest, WindowAcknowledgement>(
            "set-privacy-mode",
            WindowPrivacyRequest { window_id, enabled },
        )
        .await?
        .ensure()
    }

    /// Configures the window shadow.
    ///
    /// Main windows use `setWindowShadowEnabled(enabled)` (API 20+, requires
    /// `ohos.permission.SET_WINDOW_TRANSPARENT`; `radius` is ignored). Sub-windows
    /// and floating windows use `setWindowShadowRadius(enabled ? radius : 0.0)`
    /// (API 17+). Returns an error when rejected as unsupported or unpermitted;
    /// use [`Self::try_set_window_shadow`] when graceful degradation is desired.
    pub async fn set_window_shadow(
        &self,
        window_id: i64,
        enabled: bool,
        radius: f64,
    ) -> Result<()> {
        if self
            .try_set_window_shadow(window_id, enabled, radius)
            .await?
        {
            Ok(())
        } else {
            Err(Error::from_reason(
                "Window plugin rejected the requested operation",
            ))
        }
    }

    /// Best-effort variant of [`Self::set_window_shadow`]. Returns `Ok(false)` when
    /// the device, API level, window type, or permissions do not support window
    /// shadow configuration.
    pub async fn try_set_window_shadow(
        &self,
        window_id: i64,
        enabled: bool,
        radius: f64,
    ) -> Result<bool> {
        validate_window_id(window_id)?;
        if !radius.is_finite() || radius < 0.0 {
            return Err(Error::from_reason(
                "window shadow radius must be a non-negative finite number",
            ));
        }
        Ok(self
            .call::<WindowShadowRequest, WindowAcknowledgement>(
                "set-shadow",
                WindowShadowRequest {
                    window_id,
                    enabled,
                    radius,
                },
            )
            .await?
            .accepted)
    }

    pub async fn title_button_rect(&self, window_id: i64) -> Result<WindowTitleButtonRectResponse> {
        validate_window_id(window_id)?;
        self.call::<WindowIdRequest, WindowTitleButtonRectResponse>(
            "get-title-button-rect",
            WindowIdRequest { window_id },
        )
        .await
    }

    /// Restricts pointer/touch input on a window to `rects` (physical pixels `px`
    /// relative to the window). Passing `reset = false` with an empty `rects`
    /// makes the window pass-through (`setWindowTouchable(false)`). Passing
    /// `reset = true` restores full-window hit testing.
    ///
    /// On API 26+ with `ohos.permission.SET_WINDOW_TOUCH_AREAS` (and `<= 10`
    /// rectangles), applies window-level `setTouchableAreas`; otherwise converts
    /// `px` to `vp` and applies ArkUI `responseRegion` / `mouseResponseRegion` on
    /// the window's root frame node.
    pub async fn set_window_input_region(
        &self,
        window_id: i64,
        rects: Vec<RawRect>,
        reset: bool,
    ) -> Result<()> {
        if self
            .try_set_window_input_region(window_id, rects, reset)
            .await?
        {
            Ok(())
        } else {
            Err(Error::from_reason(
                "Window plugin rejected the requested operation",
            ))
        }
    }

    /// Best-effort variant of [`Self::set_window_input_region`]. Returns `Ok(false)`
    /// when neither window-level touchable areas nor a root ArkUI frame node are
    /// available to apply non-empty rectangles.
    pub async fn try_set_window_input_region(
        &self,
        window_id: i64,
        rects: Vec<RawRect>,
        reset: bool,
    ) -> Result<bool> {
        validate_window_id(window_id)?;
        if rects.len() > 256 {
            return Err(Error::from_reason("too many input region rectangles"));
        }
        for rect in &rects {
            if rect.width < 0 || rect.height < 0 {
                return Err(Error::from_reason(
                    "input region rectangle width and height must be non-negative",
                ));
            }
        }
        Ok(self
            .call::<WindowInputRegionRequest, WindowAcknowledgement>(
                "set-input-region",
                WindowInputRegionRequest {
                    window_id,
                    rects,
                    reset,
                },
            )
            .await?
            .accepted)
    }

    async fn window_command(&self, action: &str, window_id: i64) -> Result<()> {
        validate_window_id(window_id)?;
        self.call::<WindowIdRequest, WindowAcknowledgement>(action, WindowIdRequest { window_id })
            .await?
            .ensure()
    }

    async fn window_state(&self, action: &str, window_id: i64) -> Result<bool> {
        validate_window_id(window_id)?;
        Ok(self
            .call::<WindowIdRequest, WindowStateResponse>(action, WindowIdRequest { window_id })
            .await?
            .value)
    }
}

/// Extension trait supplied by the capability package, never by framework core.
pub trait WindowExt {
    fn window(&self) -> Result<WindowClient>;
}

impl WindowExt for OpenHarmonyApp {
    fn window(&self) -> Result<WindowClient> {
        WindowClient::new(self)
    }
}

#[cfg(test)]
mod tests {
    #[test]
    fn display_geometry_contracts_and_bounds() {
        use super::*;
        assert_eq!(
            WindowDisplayGeometry::TYPE_NAME,
            "ohos.window.DisplayGeometry"
        );
        assert_eq!(
            WindowDisplayBoundsRequest::TYPE_NAME,
            "ohos.window.DisplayBoundsRequest"
        );
        let valid = WindowDisplayBoundsRequest {
            window_id: 0,
            display_id: 1_i64 << 32,
            x: -300,
            y: 10,
            width: 1000,
            height: 800,
        };
        assert!(valid.validate().is_ok());
        for invalid in [
            WindowDisplayBoundsRequest {
                display_id: -1,
                ..valid.clone()
            },
            WindowDisplayBoundsRequest {
                x: i64::from(i32::MAX) + 1,
                ..valid.clone()
            },
            WindowDisplayBoundsRequest {
                width: 0,
                ..valid.clone()
            },
            WindowDisplayBoundsRequest {
                height: -1,
                ..valid.clone()
            },
        ] {
            assert!(invalid.validate().is_err());
        }
    }
    #[test]
    fn move_requests_are_one_shot_and_preserve_replacements() {
        use super::{take_window_move_request, WindowMoveSubscription};
        let old = WindowMoveSubscription::new(987);
        old.request();
        assert!(!take_window_move_request(988));
        assert!(take_window_move_request(987));
        assert!(!take_window_move_request(987));
        old.request();
        old.cancel();
        assert!(!take_window_move_request(987));
        let current = WindowMoveSubscription::new(987);
        current.request();
        drop(old);
        assert!(take_window_move_request(987));
        current.request();
        drop(current);
        assert!(!take_window_move_request(987));
    }

    #[test]
    fn move_requests_use_named_contracts() {
        use super::{WindowMoveRequested, WindowMoveResponse};
        assert_eq!(WindowMoveRequested::TYPE_NAME, "ohos.window.MoveRequested");
        assert_eq!(WindowMoveResponse::TYPE_NAME, "ohos.window.MoveResponse");
    }

    #[test]
    fn close_requests_preserve_replacements_and_allow_reentrant_removal() {
        use super::{on_window_close_requested, request_window_close};
        use std::{cell::RefCell, rc::Rc};
        assert!(!request_window_close(123));
        let old = on_window_close_requested(123, || false);
        let current = on_window_close_requested(123, || true);
        drop(old);
        assert!(request_window_close(123));
        drop(current);
        assert!(!request_window_close(123));

        let subscription = Rc::new(RefCell::new(None));
        let callback_subscription = subscription.clone();
        *subscription.borrow_mut() = Some(on_window_close_requested(123, move || {
            callback_subscription.borrow_mut().take();
            true
        }));
        assert!(request_window_close(123));
        assert!(!request_window_close(123));
    }

    #[test]
    fn close_requests_use_named_contracts() {
        use super::{WindowCloseRequested, WindowCloseResponse};
        assert_eq!(
            WindowCloseRequested::TYPE_NAME,
            "ohos.window.CloseRequested"
        );
        assert_eq!(WindowCloseResponse::TYPE_NAME, "ohos.window.CloseResponse");
    }

    use super::{
        validate_platform_integer, validate_window_id, AvoidAreaRequest, AvoidAreaResponse,
        RawAvoidArea, RawRect, WindowBridgePlugin, MAX_SAFE_JAVASCRIPT_INTEGER,
    };
    use openharmony_ability::{
        AvoidArea, BridgeContextRequirement, BridgeNapiType, BridgePlugin, Rect,
    };

    #[test]
    fn window_plugin_targets_the_component_window() {
        assert_eq!(WindowBridgePlugin::ID, "ohos.window");
        assert_eq!(
            WindowBridgePlugin::REQUIRED_CONTEXTS,
            &[BridgeContextRequirement::UiContext]
        );
    }

    #[test]
    fn avoid_area_uses_stable_named_napi_contracts() {
        assert_eq!(
            <AvoidAreaRequest as BridgeNapiType>::TYPE_NAME,
            "ohos.window.AvoidAreaRequest"
        );
        assert_eq!(
            <AvoidAreaResponse as BridgeNapiType>::TYPE_NAME,
            "ohos.window.AvoidAreaResponse"
        );
    }

    #[test]
    fn cursor_visibility_uses_stable_named_napi_contracts() {
        assert_eq!(
            <super::CursorVisibleRequest as BridgeNapiType>::TYPE_NAME,
            "ohos.window.CursorVisibleRequest"
        );
        assert_eq!(
            <super::WindowAcknowledgement as BridgeNapiType>::TYPE_NAME,
            "ohos.window.Acknowledgement"
        );
        assert!(super::WindowAcknowledgement { accepted: true }
            .ensure()
            .is_ok());
        assert!(super::WindowAcknowledgement { accepted: false }
            .ensure()
            .is_err());
    }

    #[test]
    fn avoid_area_response_keeps_all_rectangles() {
        let area: AvoidArea = RawAvoidArea {
            visible: true,
            left_rect: RawRect {
                top: 1,
                left: 2,
                width: 3,
                height: 4,
            },
            top_rect: RawRect {
                top: 5,
                left: 6,
                width: 7,
                height: 8,
            },
            right_rect: RawRect {
                top: 9,
                left: 10,
                width: 11,
                height: 12,
            },
            bottom_rect: RawRect {
                top: 13,
                left: 14,
                width: 15,
                height: 16,
            },
        }
        .into();

        assert!(area.visible);
        assert_eq!(
            area.left_rect,
            Rect {
                top: 1,
                left: 2,
                width: 3,
                height: 4,
            }
        );
        assert_eq!(
            area.top_rect,
            Rect {
                top: 5,
                left: 6,
                width: 7,
                height: 8,
            }
        );
        assert_eq!(
            area.right_rect,
            Rect {
                top: 9,
                left: 10,
                width: 11,
                height: 12,
            }
        );
        assert_eq!(
            area.bottom_rect,
            Rect {
                top: 13,
                left: 14,
                width: 15,
                height: 16,
            }
        );
    }

    #[test]
    fn window_handles_and_geometry_stay_javascript_safe() {
        assert!(validate_window_id(0).is_ok());
        assert!(validate_window_id(MAX_SAFE_JAVASCRIPT_INTEGER).is_ok());
        assert!(validate_window_id(-1).is_err());
        assert!(validate_window_id(MAX_SAFE_JAVASCRIPT_INTEGER + 1).is_err());
        assert!(super::validate_created_window_id(1).is_ok());
        assert!(super::validate_created_window_id(i64::from(i32::MAX)).is_ok());
        assert!(super::validate_created_window_id(0).is_err());
        assert!(super::validate_created_window_id(-1).is_err());
        assert!(super::validate_created_window_id(i64::from(i32::MAX) + 1).is_err());
        assert!(super::validate_created_window_id(MAX_SAFE_JAVASCRIPT_INTEGER).is_err());
        assert!(super::validate_created_window_id(MAX_SAFE_JAVASCRIPT_INTEGER + 1).is_err());
        assert!(validate_platform_integer("x", -MAX_SAFE_JAVASCRIPT_INTEGER).is_ok());
        assert!(validate_platform_integer("x", MAX_SAFE_JAVASCRIPT_INTEGER + 1).is_err());
    }

    #[test]
    fn privacy_shadow_title_button_and_input_region_contracts_are_named() {
        assert_eq!(
            <super::WindowPrivacyRequest as BridgeNapiType>::TYPE_NAME,
            "ohos.window.PrivacyRequest"
        );
        assert_eq!(
            <super::WindowShadowRequest as BridgeNapiType>::TYPE_NAME,
            "ohos.window.ShadowRequest"
        );
        assert_eq!(
            <super::WindowTitleButtonRectResponse as BridgeNapiType>::TYPE_NAME,
            "ohos.window.TitleButtonRectResponse"
        );
        assert_eq!(
            <super::WindowInputRegionRequest as BridgeNapiType>::TYPE_NAME,
            "ohos.window.InputRegionRequest"
        );
    }

    #[test]
    fn rects_response_and_resize_validation_contracts() {
        use super::{
            validate_resize_args, RealWindowIdResponse, WindowIdRequest, WindowRectsResponse,
            WindowResizeRequest,
        };

        assert_eq!(
            <WindowIdRequest as BridgeNapiType>::TYPE_NAME,
            "ohos.window.WindowIdRequest"
        );
        assert_eq!(
            <WindowResizeRequest as BridgeNapiType>::TYPE_NAME,
            "ohos.window.ResizeRequest"
        );
        assert_eq!(
            <RealWindowIdResponse as BridgeNapiType>::TYPE_NAME,
            "ohos.window.RealWindowIdResponse"
        );
        assert_eq!(
            <WindowRectsResponse as BridgeNapiType>::TYPE_NAME,
            "ohos.window.RectsResponse"
        );
        let response = WindowRectsResponse {
            window_rect: RawRect {
                top: 76,
                left: 113,
                width: 2090,
                height: 1394,
            },
            drawable_rect: RawRect {
                top: 146,
                left: 7,
                width: 2083,
                height: 1248,
            },
        };
        let outer: Rect = response.window_rect.into();
        let drawable: Rect = response.drawable_rect.into();
        assert_eq!((outer.top, outer.left), (76, 113));
        assert_eq!((drawable.top, drawable.left), (146, 7));
        assert_eq!(outer.height - drawable.height, 146);
        assert_eq!(outer.width - drawable.width, 7);

        assert!(validate_resize_args(0, 800, 600).is_ok());
        assert!(validate_resize_args(0, 0, 600).is_err());
        assert!(validate_resize_args(0, 800, -1).is_err());
        assert!(validate_resize_args(-1, 800, 600).is_err());
        assert!(validate_resize_args(0, MAX_SAFE_JAVASCRIPT_INTEGER + 1, 600).is_err());
    }

    #[test]
    fn client_rects_and_limits_validation_contracts() {
        use super::{
            validate_client_rects_response, validate_limits_args, validate_resize_args,
            WindowClientRectsResponse, WindowLimitsRequest, MAX_WINDOW_DIMENSION,
        };

        assert_eq!(
            <WindowLimitsRequest as BridgeNapiType>::TYPE_NAME,
            "ohos.window.LimitsRequest"
        );
        assert_eq!(
            <WindowClientRectsResponse as BridgeNapiType>::TYPE_NAME,
            "ohos.window.ClientRectsResponse"
        );
        let response = WindowClientRectsResponse {
            window_rect: RawRect {
                top: 100,
                left: 200,
                width: 600,
                height: 524,
            },
            client_rect: RawRect {
                top: 74,
                left: 0,
                width: 600,
                height: 450,
            },
        };
        let (outer, client) =
            validate_client_rects_response(response).expect("valid client rects should pass");
        assert_eq!((outer.width, outer.height), (600, 524));
        assert_eq!(
            (client.top, client.left, client.width, client.height),
            (74, 0, 600, 450)
        );
        assert_eq!(outer.height - client.height, 74);

        // R9-18: Client extending past outer bounds must be rejected.
        assert!(validate_client_rects_response(WindowClientRectsResponse {
            window_rect: RawRect {
                top: 100,
                left: 200,
                width: 600,
                height: 524,
            },
            client_rect: RawRect {
                top: 74,
                left: 0,
                width: 600,
                height: 524,
            },
        })
        .is_err());
        assert!(validate_client_rects_response(WindowClientRectsResponse {
            window_rect: RawRect {
                top: 0,
                left: 0,
                width: 600,
                height: 524,
            },
            client_rect: RawRect {
                top: 0,
                left: 10,
                width: 591,
                height: 450,
            },
        })
        .is_err());
        // R9-18: Negative local origins and non-positive dimensions must be rejected.
        assert!(validate_client_rects_response(WindowClientRectsResponse {
            window_rect: RawRect {
                top: 0,
                left: 0,
                width: 600,
                height: 524,
            },
            client_rect: RawRect {
                top: -1,
                left: 0,
                width: 600,
                height: 450,
            },
        })
        .is_err());
        assert!(validate_client_rects_response(WindowClientRectsResponse {
            window_rect: RawRect {
                top: 0,
                left: 0,
                width: 600,
                height: 524,
            },
            client_rect: RawRect {
                top: 0,
                left: -1,
                width: 600,
                height: 450,
            },
        })
        .is_err());
        assert!(validate_client_rects_response(WindowClientRectsResponse {
            window_rect: RawRect {
                top: 0,
                left: 0,
                width: 0,
                height: 524,
            },
            client_rect: RawRect {
                top: 0,
                left: 0,
                width: 600,
                height: 450,
            },
        })
        .is_err());
        assert!(validate_client_rects_response(WindowClientRectsResponse {
            window_rect: RawRect {
                top: 0,
                left: 0,
                width: 600,
                height: 524,
            },
            client_rect: RawRect {
                top: 0,
                left: 0,
                width: 600,
                height: 0,
            },
        })
        .is_err());
        assert!(validate_client_rects_response(WindowClientRectsResponse {
            window_rect: RawRect {
                top: 0,
                left: 0,
                width: 600,
                height: 524,
            },
            client_rect: RawRect {
                top: 0,
                left: 0,
                width: -10,
                height: 450,
            },
        })
        .is_err());
        // Overflowing outer edge in i32 space must be rejected.
        assert!(validate_client_rects_response(WindowClientRectsResponse {
            window_rect: RawRect {
                top: 0,
                left: i32::MAX,
                width: 10,
                height: 524,
            },
            client_rect: RawRect {
                top: 0,
                left: 0,
                width: 10,
                height: 450,
            },
        })
        .is_err());

        // R9-18: Resize and limit bounds up to i32::MAX, rejecting > i32::MAX and inverted nonzero limits.
        assert!(validate_resize_args(0, MAX_WINDOW_DIMENSION, MAX_WINDOW_DIMENSION).is_ok());
        assert!(validate_resize_args(0, MAX_WINDOW_DIMENSION + 1, 600).is_err());
        assert!(validate_resize_args(0, 4_294_967_297, 600).is_err());
        assert!(validate_resize_args(0, 600, 4_294_967_297).is_err());

        assert!(validate_limits_args(0, 0, 0, 0, 0).is_ok());
        assert!(validate_limits_args(2, 200, 100, 1200, 900).is_ok());
        assert!(validate_limits_args(2, 200, 200, 0, 0).is_ok());
        assert!(validate_limits_args(2, 0, 200, 400, 0).is_ok());
        assert!(validate_limits_args(2, 200, 200, 200, 200).is_ok());
        assert!(validate_limits_args(0, MAX_WINDOW_DIMENSION, 0, MAX_WINDOW_DIMENSION, 0).is_ok());
        assert!(validate_limits_args(-1, 0, 0, 0, 0).is_err());
        assert!(validate_limits_args(0, -1, 0, 0, 0).is_err());
        assert!(validate_limits_args(0, 0, -1, 0, 0).is_err());
        assert!(validate_limits_args(0, 0, 0, -1, 0).is_err());
        assert!(validate_limits_args(0, 0, 0, 0, -1).is_err());
        assert!(validate_limits_args(0, MAX_SAFE_JAVASCRIPT_INTEGER + 1, 0, 0, 0).is_err());
        assert!(validate_limits_args(0, 4_294_967_297, 0, 0, 0).is_err());
        assert!(validate_limits_args(0, 0, 0, MAX_WINDOW_DIMENSION + 1, 0).is_err());
        assert!(validate_limits_args(0, 300, 0, 200, 0).is_err());
        assert!(validate_limits_args(0, 0, 200, 0, 100).is_err());
    }

    #[test]
    fn real_window_id_validation_requires_positive_i32() {
        use super::{validate_real_window_id, MAX_WINDOW_DIMENSION};

        assert!(validate_real_window_id(0).is_err());
        assert!(validate_real_window_id(-1).is_err());
        assert!(validate_real_window_id(i64::MIN).is_err());
        assert!(validate_real_window_id(MAX_WINDOW_DIMENSION + 1).is_err());
        assert!(validate_real_window_id(i64::from(i32::MAX) + 1).is_err());

        assert!(validate_real_window_id(1).is_ok());
        assert!(validate_real_window_id(101).is_ok());
        assert!(validate_real_window_id(MAX_WINDOW_DIMENSION).is_ok());
    }

    #[test]
    fn window_client_remains_worker_safe_send_and_sync() {
        fn assert_send_sync<T: Send + Sync>() {}
        assert_send_sync::<super::WindowClient>();
    }
}
