//! Pointer (mouse cursor) location, style and visibility via `OH_Input_*`
//! (`@since 20` / `@since 22`), backed by `ohos-multi-modal-input-binding`.
//!
//! Opt-in via `api-20` ([`pointer_location`]) and `api-22`
//! ([`set_pointer_style`], [`set_pointer_visible`]) because they link
//! `libohinput` and raise the minimum API level (OpenHarmony's musl loader
//! resolves `UND` symbols eagerly at load time).

/// Typed error for the native pointer APIs.
#[derive(Debug, Clone, PartialEq, Eq)]
pub enum PointerError {
    /// The platform does not support the requested pointer API (`801`), or the
    /// build lacks the corresponding `api-*` feature.
    NotSupported,
    /// InputKit returned a non-zero native error code.
    OsCode(i32),
    /// Invalid real window id (`<= 0`) or a non-code failure from the binding.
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
/// Coordinates are display-local physical px — pair `x`/`y` with
/// [`Self::display_id`] when mapping into a multi-display virtual desktop.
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

#[cfg(feature = "api-20")]
fn map_input_error(error: ohos_multi_modal_input_binding::InputError) -> PointerError {
    match error.code() {
        Some(801) => PointerError::NotSupported,
        Some(code) => PointerError::OsCode(i32::try_from(code).unwrap_or(i32::MAX)),
        None => PointerError::Bridge(error.to_string()),
    }
}

/// Reads the pointer location on its current display (`OH_Input_GetPointerLocation`, `@since 20`).
#[cfg(feature = "api-20")]
pub fn pointer_location() -> std::result::Result<GlobalPointerLocation, PointerError> {
    let location = ohos_multi_modal_input_binding::pointer_location().map_err(map_input_error)?;
    Ok(GlobalPointerLocation {
        display_id: location.display_id,
        x: location.x,
        y: location.y,
    })
}

/// Sets the pointer style for a window (`OH_Input_SetPointerStyle`, `@since 22`).
///
/// `real_window_id` is the native OpenHarmony window id (`getWindowProperties().id`),
/// and `style` uses the same numeric `PointerStyle` ids as ArkTS `@ohos.pointer`.
#[cfg(feature = "api-22")]
pub fn set_pointer_style(real_window_id: i32, style: i32) -> std::result::Result<(), PointerError> {
    if real_window_id <= 0 {
        return Err(PointerError::Bridge(format!(
            "invalid real window id {real_window_id}"
        )));
    }
    let style = ohos_multi_modal_input_binding::PointerStyle::try_from_raw(style)
        .ok_or_else(|| PointerError::Bridge(format!("unknown pointer style {style}")))?;
    ohos_multi_modal_input_binding::set_pointer_style(real_window_id, style)
        .map_err(map_input_error)
}

/// Sets the global pointer visibility (`OH_Input_SetPointerVisible`, `@since 22`).
#[cfg(feature = "api-22")]
pub fn set_pointer_visible(visible: bool) -> std::result::Result<(), PointerError> {
    ohos_multi_modal_input_binding::set_pointer_visible(visible).map_err(map_input_error)
}

#[cfg(test)]
mod tests {
    #[cfg(feature = "api-22")]
    #[test]
    fn cursor_edits_validate_parameters_before_ffi() {
        use super::*;
        assert!(matches!(
            set_pointer_style(0, 0),
            Err(PointerError::Bridge(_))
        ));
        assert!(matches!(
            set_pointer_style(1, i32::MAX),
            Err(PointerError::Bridge(_))
        ));
    }
}
