//! Per-session cursor position tracking with three-tier platform resolution:
//!
//! 1. **API 12 baseline**: ArkTS `MainPage` / `FloatPage` `.onMouse` forwards
//!    screen-global `vp` coordinates over
//!    `ApplicationLifecycle.windowStageEventCallback.onCursorMove` into
//!    [`CursorTracker`], which scales by [`crate::virtual_pixel_ratio`] on read.
//! 2. **`api-15` native window observer**: registers a safe
//!    `ohos_window_manager_binding::Window::on_mouse_event` closure per native
//!    window ID so mouse moves/presses (including over WebViews) update
//!    [`CursorTracker`] directly in physical `px` without per-frame ArkTS → Rust
//!    N-API calls.
//! 3. **`api-20` on-demand pointer query**:
//!    [`crate::OpenHarmonyApp::cursor_position`] queries
//!    `ohos_multi_modal_input_binding::pointer_location` synchronously on read
//!    and maps display-local physical `px` into global virtual-desktop `px` via
//!    [`crate::display_layout::display_origin`], falling back to the cached
//!    [`CursorTracker`] sample when the app is unfocused
//!    (`INPUT_APP_NOT_FOCUSED`) or the device lacks pointer support (`801`).

use std::sync::atomic::{AtomicU64, AtomicU8, Ordering};
#[cfg(feature = "api-15")]
use std::sync::Arc;

const UNIT_UNTRACKED: u8 = 0;
const UNIT_LOGICAL_VP: u8 = 1;
#[cfg(feature = "api-15")]
const UNIT_PHYSICAL_PX: u8 = 2;

/// Typed "no mouse feed ever recorded" error for [`crate::OpenHarmonyApp::cursor_position`].
#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub struct CursorUntracked;

impl std::fmt::Display for CursorUntracked {
    fn fmt(&self, f: &mut std::fmt::Formatter<'_>) -> std::fmt::Result {
        write!(f, "cursor position is untracked (no mouse event observed)")
    }
}

impl std::error::Error for CursorUntracked {}

/// Lock-free per-[`crate::OpenHarmonyApp`] cursor position cache.
#[derive(Debug, Default)]
pub(crate) struct CursorTracker {
    x_bits: AtomicU64,
    y_bits: AtomicU64,
    unit: AtomicU8,
}

impl CursorTracker {
    pub(crate) fn new() -> Self {
        Self::default()
    }

    pub(crate) fn record_vp(&self, x_vp: f64, y_vp: f64) {
        if !x_vp.is_finite() || !y_vp.is_finite() {
            return;
        }
        self.x_bits.store(x_vp.to_bits(), Ordering::Relaxed);
        self.y_bits.store(y_vp.to_bits(), Ordering::Relaxed);
        self.unit.store(UNIT_LOGICAL_VP, Ordering::Release);
    }

    #[cfg(feature = "api-15")]
    pub(crate) fn record_px(&self, x_px: f64, y_px: f64) {
        if !x_px.is_finite() || !y_px.is_finite() {
            return;
        }
        self.x_bits.store(x_px.to_bits(), Ordering::Relaxed);
        self.y_bits.store(y_px.to_bits(), Ordering::Relaxed);
        self.unit.store(UNIT_PHYSICAL_PX, Ordering::Release);
    }

    pub(crate) fn read_px(&self, vp_ratio: f32) -> Result<(f64, f64), CursorUntracked> {
        let unit = self.unit.load(Ordering::Acquire);
        if unit == UNIT_UNTRACKED {
            return Err(CursorUntracked);
        }
        let x = f64::from_bits(self.x_bits.load(Ordering::Relaxed));
        let y = f64::from_bits(self.y_bits.load(Ordering::Relaxed));
        match unit {
            UNIT_LOGICAL_VP => {
                let ratio = f64::from(vp_ratio);
                Ok((x * ratio, y * ratio))
            }
            #[cfg(feature = "api-15")]
            UNIT_PHYSICAL_PX => Ok((x, y)),
            _ => Err(CursorUntracked),
        }
    }
}

/// Registers the passive native mouse observer on `native_window_id` (`@since 15`).
///
/// Returns `true` when native observation is active so ArkTS can skip `.onMouse`
/// N-API cursor forwarding for that window.
#[cfg(feature = "api-15")]
pub(crate) fn register_native_mouse_observer(
    native_window_id: i32,
    tracker: &Arc<CursorTracker>,
) -> bool {
    if native_window_id <= 0 {
        return false;
    }
    use ohos_window_manager_binding::{MouseAction, Window};
    let weak = Arc::downgrade(tracker);
    match Window::from_id(native_window_id).on_mouse_event(move |event| {
        if !matches!(event.action(), MouseAction::Move | MouseAction::ButtonDown) {
            return false;
        }
        if let Some(tracker) = weak.upgrade() {
            #[cfg(feature = "api-20")]
            let (gx, gy) = (f64::from(event.global_x()), f64::from(event.global_y()));

            #[cfg(not(feature = "api-20"))]
            let (gx, gy) = {
                let (ox, oy) = u32::try_from(event.display_id())
                    .map(crate::display_layout::display_origin)
                    .unwrap_or((0, 0));
                (
                    f64::from(ox) + f64::from(event.display_x()),
                    f64::from(oy) + f64::from(event.display_y()),
                )
            };

            tracker.record_px(gx, gy);
            // Debug-only trace of the native feed path. The ArkTS helper's
            // `cursor_feed` log is skipped whenever native tracking owns the
            // window, so this is the observable proof that a system mouse
            // event actually reached the native chain (manual suite M38-02 ③).
            crate::debug!("native cursor feed window={native_window_id} x={gx} y={gy}");
        }
        false
    }) {
        Ok(()) => true,
        Err(error) => {
            crate::debug!(
                "Native mouse filter unavailable for window {native_window_id}, using ArkTS fallback: {error}"
            );
            false
        }
    }
}

/// Detaches the passive native mouse observer from `native_window_id`.
#[cfg(feature = "api-15")]
pub(crate) fn unregister_native_mouse_observer(native_window_id: i32) {
    if native_window_id <= 0 {
        return;
    }
    let _ =
        ohos_window_manager_binding::Window::from_id(native_window_id).clear_mouse_event_filter();
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn tracker_distinguishes_untracked_from_zero_origin_scales_vp_and_ignores_non_finite() {
        let tracker = CursorTracker::new();
        assert_eq!(tracker.read_px(2.0), Err(CursorUntracked));

        tracker.record_vp(0.0, 0.0);
        assert_eq!(tracker.read_px(2.0), Ok((0.0, 0.0)));

        tracker.record_vp(100.5, 50.25);
        assert_eq!(tracker.read_px(2.0), Ok((201.0, 100.5)));

        tracker.record_vp(f64::NAN, 10.0);
        tracker.record_vp(10.0, f64::INFINITY);
        assert_eq!(tracker.read_px(2.0), Ok((201.0, 100.5)));
    }

    #[cfg(feature = "api-15")]
    #[test]
    fn tracker_preserves_physical_px_without_double_scaling() {
        let tracker = CursorTracker::new();
        tracker.record_px(320.0, 240.0);
        assert_eq!(tracker.read_px(3.5), Ok((320.0, 240.0)));

        tracker.record_px(10.0, f64::INFINITY);
        assert_eq!(tracker.read_px(3.5), Ok((320.0, 240.0)));
    }
}
