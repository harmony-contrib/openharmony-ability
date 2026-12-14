//! Named N-API wire contracts and geometry/handle validators for `ohos.window`.

use napi_derive_ohos::napi;
use napi_ohos::{Error, Result};
use openharmony_ability::{impl_bridge_napi_type, AvoidArea, Rect};

#[napi(object)]
#[derive(Clone, Debug)]
pub struct AvoidAreaRequest {
    pub area_type: i32,
    pub window_id: Option<i64>,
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
    pub(crate) fn ensure(self) -> Result<()> {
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
    pub(crate) fn validate(&self) -> Result<()> {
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

pub(crate) const MAX_SAFE_JAVASCRIPT_INTEGER: i64 = 9_007_199_254_740_991;
pub(crate) const MAX_WINDOW_DIMENSION: i64 = i32::MAX as i64;

pub(crate) fn validate_window_id(window_id: i64) -> Result<()> {
    if !(0..=MAX_SAFE_JAVASCRIPT_INTEGER).contains(&window_id) {
        return Err(Error::from_reason(
            "window id must be a non-negative JavaScript-safe integer",
        ));
    }
    Ok(())
}

pub(crate) fn validate_real_window_id(window_id: i64) -> Result<()> {
    if !(1..=MAX_WINDOW_DIMENSION).contains(&window_id) {
        return Err(Error::from_reason(
            "real window id must be a positive 32-bit signed integer",
        ));
    }
    Ok(())
}

pub(crate) fn validate_platform_integer(name: &str, value: i64) -> Result<()> {
    if !(-MAX_SAFE_JAVASCRIPT_INTEGER..=MAX_SAFE_JAVASCRIPT_INTEGER).contains(&value) {
        return Err(Error::from_reason(format!(
            "window {name} must be a JavaScript-safe integer"
        )));
    }
    Ok(())
}

pub(crate) fn validate_resize_args(window_id: i64, width: i64, height: i64) -> Result<()> {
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

pub(crate) fn validate_limits_args(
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

pub(crate) fn validate_client_rects_response(
    response: WindowClientRectsResponse,
) -> Result<(Rect, Rect)> {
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
