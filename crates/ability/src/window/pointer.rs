//! Pointer (mouse cursor) location, style and visibility via
//! `OH_Input_*` (`@since 20` / `@since 22`), through the crates.io
//! `ohos-multi-modal-input-binding`.
//!
//! Opt-in: `api-20` enables [`pointer_location`] and `api-22` enables
//! [`set_pointer_style`] / [`set_pointer_visible`]. Both features default off
//! because they link `libohinput` and raise the application's minimum API
//! (see `crates/ability/Cargo.toml`). Each function also runtime-gates on
//! `version::sdk_api_version()`, so a build with the feature on still falls
//! back cleanly on older devices via [`PointerError::NotSupported`].
//!
//! Callers on window-scoped APIs must pass the REAL OpenHarmony window id
//! (`win.getWindowProperties().id`), not the tao/plugin placeholder id.

#[cfg(feature = "api-20")]
use crate::version;

/// Typed error for the pointer APIs.
#[derive(Debug, Clone, PartialEq, Eq)]
pub enum PointerError {
    /// System does not support the requested pointer API at its runtime API level.
    NotSupported,
    /// InputKit returned a non-zero native error code.
    OsCode(i32),
    /// Invalid real window id (≤ 0) or a non-code failure from the binding.
    Bridge(String),
}

impl std::fmt::Display for PointerError {
    fn fmt(&self, f: &mut std::fmt::Formatter<'_>) -> std::fmt::Result {
        match self {
            PointerError::NotSupported => write!(f, "pointer API not supported on this device"),
            PointerError::OsCode(code) => write!(f, "input error code {code}"),
            PointerError::Bridge(reason) => write!(f, "pointer API bridge failure: {reason}"),
        }
    }
}

impl std::error::Error for PointerError {}

/// Current mouse pointer location on the display it resides on (`@since 20`).
///
/// Coordinates are display-local physical px — the same frame the input
/// subsystem reports, not a virtual desktop spanning all displays. Pair `x`/`y`
/// with [`display_id`](Self::display_id) to compare against per-display bounds.
#[cfg(feature = "api-20")]
#[derive(Clone, Copy, Debug, PartialEq)]
pub struct GlobalPointerLocation {
    /// Display the pointer currently resides on.
    pub display_id: i32,
    /// X coordinate within that display, in physical px.
    pub x: f64,
    /// Y coordinate within that display, in physical px.
    pub y: f64,
}

/// First API level exporting `OH_Input_GetPointerLocation`.
#[cfg(feature = "api-20")]
const MIN_LOCATION_API_VERSION: i32 = 20;
/// First API level exporting `OH_Input_SetPointerStyle` / `SetPointerVisible`.
#[cfg(feature = "api-22")]
const MIN_CURSOR_EDIT_API_VERSION: i32 = 22;

#[cfg(any(feature = "api-20", feature = "api-22"))]
fn map_input_error(error: ohos_multi_modal_input_binding::InputError) -> PointerError {
    match error.code() {
        // 801 (capability not supported) is a device/feature limitation, not a
        // transport failure; surface it as NotSupported so callers can degrade
        // exactly like they do for the runtime API-level gate.
        Some(801) => PointerError::NotSupported,
        Some(code) => PointerError::OsCode(i32::try_from(code).unwrap_or(i32::MAX)),
        None => PointerError::Bridge(error.to_string()),
    }
}

/// Reads the pointer location on its current display (`OH_Input_GetPointerLocation`, `@since 20`).
#[cfg(feature = "api-20")]
pub fn pointer_location() -> std::result::Result<GlobalPointerLocation, PointerError> {
    if version::sdk_api_version() < MIN_LOCATION_API_VERSION {
        return Err(PointerError::NotSupported);
    }
    let location = ohos_multi_modal_input_binding::pointer_location().map_err(map_input_error)?;
    Ok(GlobalPointerLocation {
        display_id: location.display_id,
        x: location.x,
        y: location.y,
    })
}

/// Sets the pointer style for a window (`OH_Input_SetPointerStyle`, `@since 22`).
///
/// `style` is the raw `PointerStyle` id as used by the ArkTS `@ohos.pointer`
/// API, so callers keep one numeric mapping across the bridge and the NDK path.
#[cfg(feature = "api-22")]
pub fn set_pointer_style(real_window_id: i32, style: i32) -> std::result::Result<(), PointerError> {
    if real_window_id <= 0 {
        return Err(PointerError::Bridge(format!(
            "invalid real window id {real_window_id}"
        )));
    }
    if version::sdk_api_version() < MIN_CURSOR_EDIT_API_VERSION {
        return Err(PointerError::NotSupported);
    }
    let style = ohos_multi_modal_input_binding::PointerStyle::try_from_raw(style)
        .ok_or_else(|| PointerError::Bridge(format!("unknown pointer style {style}")))?;
    ohos_multi_modal_input_binding::set_pointer_style(real_window_id, style)
        .map_err(map_input_error)
}

/// Sets the GLOBAL pointer visibility (`OH_Input_SetPointerVisible`, `@since 22`).
#[cfg(feature = "api-22")]
pub fn set_pointer_visible(visible: bool) -> std::result::Result<(), PointerError> {
    if version::sdk_api_version() < MIN_CURSOR_EDIT_API_VERSION {
        return Err(PointerError::NotSupported);
    }
    ohos_multi_modal_input_binding::set_pointer_visible(visible).map_err(map_input_error)
}

#[cfg(test)]
mod tests {
    // Host builds report sdk_api_version() == 0, so every entry point must
    // reject at the runtime gate before resolving any NDK symbol.
    #[cfg(feature = "api-22")]
    #[test]
    fn host_build_gates_cursor_edits_without_ffi() {
        use super::*;
        if version::sdk_api_version() < MIN_CURSOR_EDIT_API_VERSION {
            assert_eq!(set_pointer_visible(true), Err(PointerError::NotSupported));
            assert_eq!(set_pointer_style(1, 0), Err(PointerError::NotSupported));
        }
        // Invalid ids are rejected before the version gate.
        assert!(matches!(
            set_pointer_style(0, 0),
            Err(PointerError::Bridge(_))
        ));
    }

    #[cfg(feature = "api-20")]
    #[test]
    fn host_build_gates_pointer_location_without_ffi() {
        use super::*;
        if version::sdk_api_version() < MIN_LOCATION_API_VERSION {
            assert_eq!(pointer_location(), Err(PointerError::NotSupported));
        }
    }
}
