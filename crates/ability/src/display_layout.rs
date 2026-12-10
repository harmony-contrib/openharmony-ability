//! Multi-display enumeration and layout for the windowing backend (issue
//! Eulogizethesun/tauri#106).
//!
//! Two data sources are merged:
//!
//! 1. **Display list** (id/name/size/refresh/scale) from
//!    [`ohos_display_binding::all_displays`] (`@since 14`, binding crate
//!    `0.2.1`). Callers below API 14 get a single-display fallback built from
//!    the default-display queries (`@since 12`).
//!
//! 2. **Positions** (x/y): the native C API only exposes `display_position`
//!    from API 20 (`@since 20`). On API 14–19 positions come from the ArkTS
//!    `display.getAllDisplays()` + `Display.x`/`Display.y` (@since 19, optional
//!    fields). `NativeAbility.ets` pushes the whole layout through the
//!    `ApplicationLifecycle.environmentCallback.onDisplayLayoutChange`
//!    callback when display listeners are registered and on every
//!    `display.on('add'|'remove'|'change')` event; a missing/absent entry
//!    degrades to (0,0).
//!
//! The high-level NDK entry points are opt-in through this crate's Cargo
//! features: `api-14` compiles in the display enumeration and `api-20` the
//! native position query (the higher window features enable them through the
//! feature ladder). OpenHarmony's
//! musl dynamic loader resolves every `UND` symbol at `dlopen`, so a default
//! build must not reference API 14+ display symbols — without the features
//! the code below takes the API 12 single-display fallback and the ArkTS
//! positions only.
//!
//! The raw binding stays re-exported from the crate root as
//! `openharmony_ability::display`, so downstream users of
//! `openharmony_ability::display::*` keep working; this module's own items
//! (e.g. [`DisplaySnapshot`]) are re-exported at the crate root.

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

#[cfg(feature = "api-14")]
use crate::version::sdk_api_version;

/// First API level with the C display-manager enumeration entry points.
#[cfg(feature = "api-14")]
const MIN_ENUM_API_VERSION: i32 = 14;

/// First API level with `OH_NativeDisplayManager_GetDisplayPosition`.
#[cfg(feature = "api-20")]
const MIN_POSITION_API_VERSION: i32 = 20;

// ─── Position overlay (pushed from ArkTS) ───────────────────────────────────

/// Display positions (id, x, y) in physical pixels, replaced wholesale by
/// `set_display_layout`. `Vec::new()` is const-constructible so a plain
/// `Mutex` static works (same as `PENDING_WINDOW_STATUS`).
static DISPLAY_POSITIONS: Mutex<Vec<(u32, i32, i32)>> = Mutex::new(Vec::new());

/// One display's position, in physical pixels, as pushed by ArkTS.
#[napi(object)]
#[derive(Clone, Copy, Debug)]
pub struct DisplayPosition {
    pub id: u32,
    pub x: i32,
    pub y: i32,
}

/// Called from the `ApplicationLifecycle.environmentCallback`
/// (`onDisplayLayoutChange`) with the full display layout (one
/// [`DisplayPosition`] per display, physical px). Pushed after display
/// listeners are registered and on `display.on('add'|'remove'|'change')`.
/// Replaces the previous layout so unplugged displays disappear. `x`/`y` are
/// 0 when the device is below API 19 (`Display.x`/`y` undefined) — no worse
/// than the pre-fix constant (0,0).
pub(crate) fn set_display_layout(layout: Vec<DisplayPosition>) {
    let next = layout_into_positions(layout);
    match DISPLAY_POSITIONS.lock() {
        Ok(mut positions) => *positions = next,
        Err(poisoned) => *poisoned.into_inner() = next,
    }
}

/// Flatten the ArkTS-pushed [`DisplayPosition`] list into the internal
/// `(id, x, y)` tuples. Split from [`set_display_layout`] so the mapping is
/// UT-able without touching the process-wide mutex.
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

/// Position for one display: the native query on API 20+ when the `api-20`
/// feature is compiled in, the ArkTS-pushed layout otherwise (and as the
/// native query's fallback). Degrades to (0,0).
fn position_for(display_id: u32) -> (i32, i32) {
    #[cfg(feature = "api-20")]
    if sdk_api_version() >= MIN_POSITION_API_VERSION {
        if let Ok(position) = display_position(display_id as u64) {
            return position;
        }
    }
    position_of(display_id).unwrap_or((0, 0))
}

// --- Virtual pixel ratio (openspec ohos-webview-bounds, #198) ---------------

/// Ratio returned when the display binding is unavailable or reports nothing
/// usable -- the "physical px == vp" identity the desktop baseline and the
/// previous `to_logical::<f64>(1.0)` behavior are calibrated against.
const FALLBACK_VIRTUAL_PIXEL_RATIO: f32 = 1.0;

/// Value guard for the binding's raw virtual pixel ratio: keeps a positive
/// finite ratio, degrades everything else (query errors, 0, non-finite
/// garbage) to the 1.0 fallback. Split from [`virtual_pixel_ratio`] so the
/// degradation contract is UT-able without touching the display C API
/// (device-only).
fn sanitize_vp(vp: f32) -> f32 {
    if vp > 0.0 && vp.is_finite() {
        vp
    } else {
        FALLBACK_VIRTUAL_PIXEL_RATIO
    }
}

/// The default display's virtual pixel ratio (physical px per logical vp) for
/// the bounds logical<->physical conversion (openspec ohos-webview-bounds, #198).
///
/// Thin wrapper over the binding's
/// `default_display_virtual_pixel_ratio()` (`@since 12`). A query error or a
/// value <= 0 (early calls / unsupported device) degrades to the 1.0 identity
/// fallback via [`sanitize_vp`]. Never blocks; the binding's own error
/// signaling is a return code, not a blocking call.
pub fn virtual_pixel_ratio() -> f32 {
    sanitize_vp(default_display_virtual_pixel_ratio().unwrap_or(0.0))
}

// ─── Public API ─────────────────────────────────────────────────────────────

/// One display snapshot, consumed by tao's `MonitorHandle` accessors.
#[derive(Clone, Debug, PartialEq)]
pub struct DisplaySnapshot {
    /// OHOS display id (`OH_NativeDisplayManager_GetDefaultDisplayId` domain).
    pub id: u32,
    /// Display name reported by the display manager (empty when unknown).
    pub name: String,
    /// Top-left offset in the global display coordinate space (native query on
    /// API 20+, ArkTS `Display.x`/`y` on API 19, (0,0) when unknown).
    pub x: i32,
    /// Top-left Y offset in the global display coordinate space.
    pub y: i32,
    /// Physical size in pixels.
    pub width: u32,
    /// Physical height in pixels (0 when not reported by the display API).
    pub height: u32,
    /// Screen refresh rate in Hz (0 when not reported).
    pub refresh_rate: u32,
    /// `scaledDensity` — the same source `OpenHarmonyApp::scale()` uses for
    /// the default display.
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

/// Enumerate all displays. Without the `api-14` feature (or on devices below
/// API 14 / when the query fails) this is a single (default) display snapshot
/// built from the API 12 queries; the fallback can still carry an
/// ArkTS-pushed position for the default display.
pub fn all_displays() -> Vec<DisplaySnapshot> {
    #[cfg(feature = "api-14")]
    if sdk_api_version() >= MIN_ENUM_API_VERSION {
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
    }
    default_display_fallback()
}

/// Single-snapshot fallback built from the default-display queries (API 12).
/// Width/height may be 0 when even those fail — tao's `MonitorHandle::size()`
/// then degrades to the content-rect fallback (pre-fix behavior).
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

    /// UT for #198: a positive finite binding value passes through unchanged.
    /// # Brief: sanitize 1.0 and 2.5 and assert identity.
    #[test]
    fn ut_sanitize_vp_keeps_positive_finite() {
        assert_eq!(sanitize_vp(1.0), 1.0);
        assert_eq!(sanitize_vp(2.5), 2.5);
    }

    /// UT for #198: a binding value <= 0 (early call / unsupported device)
    /// degrades to the 1.0 identity fallback, per the spec's fallback
    /// scenario ("virtual_pixel_ratio() SHALL return 1.0, no panic").
    /// # Brief: sanitize 0.0, negative, NaN and +/-inf and assert 1.0.
    #[test]
    fn ut_sanitize_vp_falls_back_to_one() {
        assert_eq!(sanitize_vp(0.0), 1.0);
        assert_eq!(sanitize_vp(-1.5), 1.0);
        assert_eq!(sanitize_vp(f32::NAN), 1.0);
        assert_eq!(sanitize_vp(f32::INFINITY), 1.0);
        assert_eq!(sanitize_vp(f32::NEG_INFINITY), 1.0);
    }

    /// UT for #198: the layout pushed from ArkTS maps field-for-field onto the
    /// internal (id, x, y) tuples, preserving order and negative offsets
    /// (a display can sit left of / above the primary).
    /// # Brief: convert two DisplayPosition entries and assert the tuples.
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
