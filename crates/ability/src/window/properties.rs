//! Atomic window geometry reads via `OH_WindowManager_GetWindowProperties`
//! (`oh_window.h`, `@since 15`).
//!
//! Pure NDK FFI — safe to call from any thread without N-API `Env` access.
//! Below API 15 the explicit `version::sdk_api_version()` gate returns
//! [`WindowPropertiesError::NotSupported`] without resolving the NDK symbols.
//! The call itself is compiled only under this crate's `api-15` feature; a
//! build without it returns `NotSupported` and leaves the ArkTS
//! `get-window-rects` fallback in charge, so this call site adds no API 15
//! symbol reference in the default build (the pre-existing `snapshot_window`
//! read remains as on main).

use crate::version;
use crate::Rect;

/// First OpenHarmony API level that exports `OH_WindowManager_GetWindowProperties`.
const WINDOW_PROPERTIES_API_LEVEL: i32 = 15;

/// WindowManager C API error code for "capability not supported" (`oh_window_comm.h`).
#[cfg(feature = "api-15")]
const WM_ERRORCODE_DEVICE_NOT_SUPPORTED: i64 = 801;

/// One atomic `getWindowProperties()` snapshot: the WM (outer) rect in display
/// coordinates and the drawable (system-defined content) rect relative to the
/// window's own origin. Both in physical px.
#[derive(Clone, Copy, Debug, PartialEq)]
pub struct WindowRects {
    /// Window-manager rectangle.
    pub window_rect: Rect,
    /// Drawable (content) rectangle.
    pub drawable_rect: Rect,
}

/// Typed error for [`get_window_rects`].
#[derive(Debug, Clone, PartialEq, Eq)]
pub enum WindowPropertiesError {
    /// System does not support native window-property reads: API < 15, the
    /// build lacks the crate's `api-15` feature (the FFI call is compiled out),
    /// or the platform call returned 801.
    NotSupported,
    /// Window manager FFI error code.
    OsCode(i32),
    /// Invalid real window id (≤ 0) or non-code FFI failure.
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

/// Reads the outer (window-manager) and drawable (content) rects of the window
/// identified by its REAL OpenHarmony window id in one atomic call.
///
/// `real_window_id` is the REAL OHOS window instance id
/// (`win.getWindowProperties().id`), not the tao/plugin placeholder id —
/// resolve it through the plugin-window `get-real-window-id` action or reuse
/// the id already held for `set_window_privacy_mode`.
///
/// Use this on API 15+ instead of the ArkTS `get-window-rects` bridge round
/// trip; keep the bridge action as the API 12–14 fallback.
pub fn get_window_rects(
    real_window_id: i32,
) -> std::result::Result<WindowRects, WindowPropertiesError> {
    if real_window_id <= 0 {
        return Err(WindowPropertiesError::Bridge(format!(
            "invalid real window id {real_window_id}"
        )));
    }
    if version::sdk_api_version() < WINDOW_PROPERTIES_API_LEVEL {
        return Err(WindowPropertiesError::NotSupported);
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

    // On the Windows host, sdk_api_version() is 0, so the version gate must
    // reject before any NDK symbol is resolved.
    #[test]
    fn host_build_reports_not_supported_without_ffi() {
        if version::sdk_api_version() < WINDOW_PROPERTIES_API_LEVEL {
            assert_eq!(
                get_window_rects(1),
                Err(WindowPropertiesError::NotSupported)
            );
        }
    }
}
