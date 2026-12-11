//! Multi-display enumeration and layout for the windowing backend.
//!
//! Two data sources are merged:
//!
//! 1. **Display list** (id/name/size/refresh/scale) from
//!    [`ohos_display_binding::all_displays`] (`@since 14`). Builds without the
//!    `api-14` feature get a single-display fallback built from the
//!    default-display queries (`@since 12`).
//!
//! 2. **Positions** (x/y): the native C API exposes `display_position` from
//!    API 20 (`@since 20`). Builds without `api-20` (or where the query fails)
//!    use the ArkTS `display.getAllDisplays()` + `Display.x`/`Display.y`
//!    (`@since 19`, optional fields) values pushed by `NativeAbility.ets` via
//!    `ApplicationLifecycle.environmentCallback.onDisplayLayoutChange` on
//!    startup and every `display.on('add'|'remove'|'change')` event.
//!
//! OpenHarmony's musl dynamic loader resolves every `UND` symbol eagerly at
//! `dlopen`, so default builds do not reference API 14+ display symbols; opt in
//! via `api-14` / `api-20`. The raw `ohos_display_binding` stays re-exported at
//! `openharmony_ability::display`.

use std::sync::Mutex;

use napi_derive_ohos::napi;
#[cfg(feature = "api-20")]
use ohos_display_binding::display_position;
#[cfg(feature = "api-14")]
use ohos_display_binding::{all_displays as binding_all_displays, DisplayInfo};
use ohos_display_binding::{
    default_display_height, default_display_id, default_display_refresh_rate,
    default_display_scaled_density, default_display_virtual_pixel_ratio, default_display_width,
};

/// Display positions `(id, x, y)` in physical pixels, replaced wholesale by
/// [`set_display_layout`].
static DISPLAY_POSITIONS: Mutex<Vec<(u32, i32, i32)>> = Mutex::new(Vec::new());

/// One display's position in physical pixels, as pushed by ArkTS.
#[napi(object)]
#[derive(Clone, Copy, Debug)]
pub struct DisplayPosition {
    pub id: u32,
    pub x: i32,
    pub y: i32,
}

/// Replaces the cached display position table from ArkTS `onDisplayLayoutChange`.
pub(crate) fn set_display_layout(layout: Vec<DisplayPosition>) {
    let next = layout_into_positions(layout);
    match DISPLAY_POSITIONS.lock() {
        Ok(mut positions) => *positions = next,
        Err(poisoned) => *poisoned.into_inner() = next,
    }
}

fn layout_into_positions(layout: Vec<DisplayPosition>) -> Vec<(u32, i32, i32)> {
    layout.into_iter().map(|p| (p.id, p.x, p.y)).collect()
}

fn position_of(display_id: u32) -> Option<(i32, i32)> {
    DISPLAY_POSITIONS.lock().ok().and_then(|positions| {
        positions
            .iter()
            .find(|(id, _, _)| *id == display_id)
            .map(|&(_, x, y)| (x, y))
    })
}

#[cfg(feature = "api-15")]
pub(crate) fn display_origin(display_id: u32) -> (i32, i32) {
    position_for(display_id)
}

fn position_for(display_id: u32) -> (i32, i32) {
    #[cfg(feature = "api-20")]
    if let Ok(position) = display_position(display_id as u64) {
        return position;
    }
    position_of(display_id).unwrap_or((0, 0))
}

const FALLBACK_VIRTUAL_PIXEL_RATIO: f32 = 1.0;

fn sanitize_vp(vp: f32) -> f32 {
    if vp > 0.0 && vp.is_finite() {
        vp
    } else {
        FALLBACK_VIRTUAL_PIXEL_RATIO
    }
}

/// The default display's virtual pixel ratio (physical px per logical vp).
///
/// Wraps `default_display_virtual_pixel_ratio()` (`@since 12`), degrading
/// query errors or non-positive values to `1.0`. Unlike `scaled_density`, this
/// ratio is purely geometric (`vp -> px`) and is unaffected by system font-size
/// scaling.
pub fn virtual_pixel_ratio() -> f32 {
    sanitize_vp(default_display_virtual_pixel_ratio().unwrap_or(0.0))
}

/// One display snapshot, consumed by windowing monitor handles.
#[derive(Clone, Debug, PartialEq)]
pub struct DisplaySnapshot {
    /// OHOS display id (`OH_NativeDisplayManager_GetDefaultDisplayId` domain).
    pub id: u32,
    /// Display name reported by the display manager (empty when unknown).
    pub name: String,
    /// Top-left X offset in the global display coordinate space (physical px).
    pub x: i32,
    /// Top-left Y offset in the global display coordinate space (physical px).
    pub y: i32,
    /// Physical width in pixels.
    pub width: u32,
    /// Physical height in pixels.
    pub height: u32,
    /// Screen refresh rate in Hz (0 when not reported).
    pub refresh_rate: u32,
    /// Display scale factor (`scaledDensity`, matching [`crate::OpenHarmonyApp::scale`]).
    pub scale: f64,
}

#[cfg(feature = "api-14")]
fn snapshot_of(info: &DisplayInfo) -> DisplaySnapshot {
    let (x, y) = position_for(info.id);
    DisplaySnapshot {
        id: info.id,
        name: info.name.clone(),
        x,
        y,
        width: info.width.max(0) as u32,
        height: info.height.max(0) as u32,
        refresh_rate: info.refresh_rate,
        scale: info.scaled_density as f64,
    }
}

/// Enumerates all connected displays. Without `api-14` (or when the native
/// query fails), returns a single default-display snapshot built from API 12
/// queries combined with any ArkTS-pushed position.
pub fn all_displays() -> Vec<DisplaySnapshot> {
    #[cfg(feature = "api-14")]
    match binding_all_displays() {
        Ok(displays) => {
            let snapshots: Vec<DisplaySnapshot> = displays.iter().map(snapshot_of).collect();
            if !snapshots.is_empty() {
                return snapshots;
            }
        }
        Err(error) => {
            crate::warn!(
                "[ohos-display] all_displays failed ({error:?}) — single-display fallback"
            );
        }
    }
    default_display_fallback()
}

fn default_display_fallback() -> Vec<DisplaySnapshot> {
    let id = default_display_id().unwrap_or(0) as u32;
    let (x, y) = position_for(id);
    vec![DisplaySnapshot {
        id,
        name: "OpenHarmony Device".to_string(),
        x,
        y,
        width: default_display_width().unwrap_or(0).max(0) as u32,
        height: default_display_height().unwrap_or(0).max(0) as u32,
        refresh_rate: default_display_refresh_rate().unwrap_or(0),
        scale: default_display_scaled_density().unwrap_or(0.0) as f64,
    }]
}

/// The default (primary) display id.
pub fn default_display() -> u32 {
    default_display_id().unwrap_or(0) as u32
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn ut_sanitize_vp_keeps_positive_finite() {
        assert_eq!(sanitize_vp(1.0), 1.0);
        assert_eq!(sanitize_vp(2.5), 2.5);
    }

    #[test]
    fn ut_sanitize_vp_falls_back_to_one() {
        assert_eq!(sanitize_vp(0.0), 1.0);
        assert_eq!(sanitize_vp(-1.5), 1.0);
        assert_eq!(sanitize_vp(f32::NAN), 1.0);
        assert_eq!(sanitize_vp(f32::INFINITY), 1.0);
        assert_eq!(sanitize_vp(f32::NEG_INFINITY), 1.0);
    }

    #[test]
    fn ut_layout_into_positions_preserves_order_and_offsets() {
        let layout = vec![
            DisplayPosition { id: 0, x: 0, y: 0 },
            DisplayPosition {
                id: 7,
                x: -1920,
                y: 120,
            },
        ];
        assert_eq!(
            layout_into_positions(layout),
            vec![(0, 0, 0), (7, -1920, 120)]
        );
    }
}
