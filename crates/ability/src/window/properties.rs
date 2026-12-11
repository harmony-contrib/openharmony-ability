//! Atomic window geometry reads via `OH_WindowManager_GetWindowProperties`
//! (`oh_window.h`, `@since 15`).
//!
//! Pure NDK FFI — safe to call from any thread without N-API `Env` access.
//! Compiled only under this crate's `api-15` feature; builds without it return
//! [`WindowPropertiesError::NotSupported`] so ArkTS `get-window-rects` stays in
//! charge.

use crate::Rect;

#[cfg(feature = "api-15")]
const WM_ERRORCODE_DEVICE_NOT_SUPPORTED: i64 = 801;

/// One atomic `getWindowProperties()` snapshot: the WM (outer) rect in display
/// coordinates and the drawable (content) rect relative to the window's origin,
/// both in physical px.
#[derive(Clone, Copy, Debug, PartialEq)]
pub struct WindowRects {
    /// Window-manager outer rectangle.
    pub window_rect: Rect,
    /// Drawable (content) rectangle.
    pub drawable_rect: Rect,
}

/// Typed error for [`get_window_rects`].
#[derive(Debug, Clone, PartialEq, Eq)]
pub enum WindowPropertiesError {
    /// System does not support native window-property reads (missing `api-15`
    /// feature or error code `801`).
    NotSupported,
    /// Window manager FFI error code.
    OsCode(i32),
    /// Invalid real window id (`<= 0`) or non-code FFI failure.
    Bridge(String),
}

impl std::fmt::Display for WindowPropertiesError {
    fn fmt(&self, f: &mut std::fmt::Formatter<'_>) -> std::fmt::Result {
        match self {
            WindowPropertiesError::NotSupported => {
                write!(f, "window properties not supported on this device")
            }
            WindowPropertiesError::OsCode(code) => {
                write!(f, "window manager error code {code}")
            }
            WindowPropertiesError::Bridge(reason) => {
                write!(f, "window properties bridge failure: {reason}")
            }
        }
    }
}

impl std::error::Error for WindowPropertiesError {}

/// Reads the raw OS WindowManager outer and drawable rects of `real_window_id`
/// (`getWindowProperties().id`) in one atomic native call.
///
/// Note: this low-level NDK wrapper returns the raw OS `drawable_rect` (which only
/// deducts system container-modal decorations). To also deduct active framework
/// client-side decorations (CSD, such as `FloatPage`'s in-page title bar), use
/// [`crate::WindowGeometryCache::get_effective_window_rects`] (returns
/// [`crate::WindowClientRects`]) or `WindowClient::get_window_rects_sync` /
/// `WindowClient::get_window_geometry_sync`.
pub fn get_window_rects(
    real_window_id: i32,
) -> std::result::Result<WindowRects, WindowPropertiesError> {
    if real_window_id <= 0 {
        return Err(WindowPropertiesError::Bridge(format!(
            "invalid real window id {real_window_id}"
        )));
    }
    #[cfg(not(feature = "api-15"))]
    {
        Err(WindowPropertiesError::NotSupported)
    }
    #[cfg(feature = "api-15")]
    {
        let props = ohos_window_manager_binding::Window::from_id(real_window_id)
            .properties()
            .map_err(|error| match error.code() {
                Some(WM_ERRORCODE_DEVICE_NOT_SUPPORTED) => WindowPropertiesError::NotSupported,
                Some(code) => {
                    WindowPropertiesError::OsCode(i32::try_from(code).unwrap_or(i32::MAX))
                }
                None => WindowPropertiesError::Bridge(error.to_string()),
            })?;
        Ok(WindowRects {
            window_rect: Rect {
                top: props.window_rect.y,
                left: props.window_rect.x,
                width: i32::try_from(props.window_rect.width).unwrap_or(i32::MAX),
                height: i32::try_from(props.window_rect.height).unwrap_or(i32::MAX),
            },
            drawable_rect: Rect {
                top: props.drawable_rect.y,
                left: props.drawable_rect.x,
                width: i32::try_from(props.drawable_rect.width).unwrap_or(i32::MAX),
                height: i32::try_from(props.drawable_rect.height).unwrap_or(i32::MAX),
            },
        })
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn invalid_real_window_id_is_rejected_before_ffi() {
        assert!(matches!(
            get_window_rects(0),
            Err(WindowPropertiesError::Bridge(_))
        ));
        assert!(matches!(
            get_window_rects(-3),
            Err(WindowPropertiesError::Bridge(_))
        ));
    }

    #[cfg(not(feature = "api-15"))]
    #[test]
    fn build_without_api_15_reports_not_supported_without_ffi() {
        assert_eq!(
            get_window_rects(1),
            Err(WindowPropertiesError::NotSupported)
        );
    }
}
