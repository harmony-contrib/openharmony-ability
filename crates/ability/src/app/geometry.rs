//! Window geometry, avoid-area caches, display metrics, and cursor tracking.

use std::collections::HashMap;
#[cfg(feature = "api-15")]
use std::sync::Arc;

use ohos_display_binding::{
    default_display_height, default_display_refresh_rate, default_display_scaled_density,
    default_display_width,
};

use crate::{AvoidArea, AvoidAreaType, Rect};

use super::{OpenHarmonyApp, OpenHarmonyAppInner};

impl OpenHarmonyAppInner {
    pub fn content_rect(&self) -> Rect {
        self.rect
    }

    /// Per-window outer-rect lookup. Returns `Rect::default()` before the first
    /// `windowRectChange` callback fires.
    pub fn window_rect_for(&self, window_id: i64) -> Rect {
        self.window_rects
            .get(&window_id)
            .copied()
            .unwrap_or_default()
    }

    /// Per-window outer-rect setter.
    pub fn set_window_rect(&mut self, window_id: i64, rect: Rect) {
        self.window_rects.insert(window_id, rect);
    }

    /// Per-window drawable-rect setter.
    pub fn set_inner_rect(&mut self, window_id: i64, rect: Rect) {
        self.inner_rects.insert(window_id, rect);
    }

    /// Stores one rect-change event's outer and drawable rects under a single
    /// write lock so concurrent [`Self::inner_rect_for`] reads never tear.
    pub fn set_window_rects(&mut self, window_id: i64, outer: Rect, drawable: Option<Rect>) {
        let prev_outer = self.window_rects.insert(window_id, outer);
        match drawable {
            Some(rect) => {
                self.inner_rects.insert(window_id, rect);
            }
            None => {
                let same_dimensions =
                    prev_outer.is_some_and(|p| p.width == outer.width && p.height == outer.height);
                if !same_dimensions {
                    self.inner_rects.remove(&window_id);
                }
            }
        }
    }

    /// Composes the outer WM rect with the window-relative drawable snapshot.
    /// Falls back to the outer rect when no drawable snapshot is present.
    pub fn inner_rect_for(&self, window_id: i64) -> Rect {
        let window = self.window_rect_for(window_id);
        match self.inner_rects.get(&window_id) {
            Some(drawable) => Rect {
                left: window.left + drawable.left,
                top: window.top + drawable.top,
                width: drawable.width,
                height: drawable.height,
            },
            None => window,
        }
    }

    pub(crate) fn clear_window_geometry_caches(&mut self, window_id: i64) {
        self.window_rects.remove(&window_id);
        self.inner_rects.remove(&window_id);
        self.avoid_areas.retain(|(id, _), _| *id != window_id);
    }

    pub(crate) fn clear_all_window_caches(&mut self) {
        self.window_rects.clear();
        self.inner_rects.clear();
        self.avoid_areas.clear();
    }

    pub(crate) fn clear_window_caches(&mut self, window_id: i64) {
        if window_id > 0 {
            self.clear_window_geometry_caches(window_id);
            #[cfg(feature = "api-15")]
            self.unregister_window_mouse_observer(window_id);
        }
    }

    #[cfg(feature = "api-15")]
    pub(crate) fn register_window_mouse_observer(
        &mut self,
        window_id: i64,
        native_window_id: i32,
        tracker: &Arc<crate::cursor::CursorTracker>,
    ) -> bool {
        if let Some(previous) = self.observed_native_windows.remove(&window_id) {
            if previous != native_window_id {
                crate::cursor::unregister_native_mouse_observer(previous);
            }
        }
        if crate::cursor::register_native_mouse_observer(native_window_id, tracker) {
            self.observed_native_windows
                .insert(window_id, native_window_id);
            true
        } else {
            false
        }
    }

    #[cfg(feature = "api-15")]
    pub(crate) fn unregister_window_mouse_observer(&mut self, window_id: i64) {
        if let Some(native_window_id) = self.observed_native_windows.remove(&window_id) {
            crate::cursor::unregister_native_mouse_observer(native_window_id);
        }
    }

    #[cfg(feature = "api-15")]
    pub(crate) fn clear_all_window_mouse_observers(&mut self) {
        for (_, native_window_id) in self.observed_native_windows.drain() {
            crate::cursor::unregister_native_mouse_observer(native_window_id);
        }
    }

    pub fn avoid_area(&self, area_type: AvoidAreaType) -> Option<AvoidArea> {
        self.avoid_area_for(0, area_type)
    }

    pub fn avoid_area_for(&self, window_id: i64, area_type: AvoidAreaType) -> Option<AvoidArea> {
        self.avoid_areas.get(&(window_id, area_type)).copied()
    }

    pub fn avoid_areas_for(&self, window_id: i64) -> HashMap<AvoidAreaType, AvoidArea> {
        self.avoid_areas
            .iter()
            .filter_map(|(&(id, kind), &area)| (id == window_id).then_some((kind, area)))
            .collect()
    }

    pub fn avoid_areas(&self) -> HashMap<AvoidAreaType, AvoidArea> {
        self.avoid_areas_for(0)
    }

    pub fn content_rect_for(&self, window_id: i64) -> Rect {
        if window_id == 0 {
            self.rect
        } else {
            self.sub_surfaces
                .get(&window_id)
                .map(|s| s.rect)
                .unwrap_or_default()
        }
    }

    pub fn scale(&self) -> f32 {
        default_display_scaled_density().unwrap_or_else(|e| {
            crate::warn!("default_display_scaled_density() failed: {e:?}");
            1.0
        })
    }

    /// Physical dimensions of the default display, in pixels.
    pub fn display_size(&self) -> (u32, u32) {
        (self.display_width(), self.display_height())
    }

    /// Default display refresh rate (Hz) from OHOS DisplayManager.
    pub fn refresh_rate(&self) -> u32 {
        default_display_refresh_rate().unwrap_or_else(|e| {
            crate::warn!("default_display_refresh_rate() failed: {e:?}");
            0
        })
    }

    /// Default display physical width (px) from OHOS DisplayManager.
    pub fn display_width(&self) -> u32 {
        default_display_width()
            .unwrap_or_else(|e| {
                crate::warn!("default_display_width() failed: {e:?}");
                0
            })
            .max(0) as u32
    }

    /// Default display physical height (px) from OHOS DisplayManager.
    pub fn display_height(&self) -> u32 {
        default_display_height()
            .unwrap_or_else(|e| {
                crate::warn!("default_display_height() failed: {e:?}");
                0
            })
            .max(0) as u32
    }
}

impl OpenHarmonyApp {
    pub(crate) fn clear_window_geometry_caches(&self, window_id: i64) {
        if let Ok(mut inner) = self.inner.write() {
            inner.clear_window_geometry_caches(window_id);
        }
    }

    pub(crate) fn clear_window_caches(&self, window_id: i64) {
        if let Ok(mut inner) = self.inner.write() {
            inner.clear_window_caches(window_id);
        }
    }

    pub(crate) fn observe_window_mouse(&self, window_id: i64, native_window_id: i32) -> bool {
        #[cfg(feature = "api-15")]
        {
            if let Ok(mut inner) = self.inner.write() {
                return inner.register_window_mouse_observer(
                    window_id,
                    native_window_id,
                    &self.cursor_tracker,
                );
            }
            false
        }
        #[cfg(not(feature = "api-15"))]
        {
            let _ = (window_id, native_window_id);
            false
        }
    }

    pub(crate) fn unobserve_window_mouse(&self, window_id: i64) {
        #[cfg(feature = "api-15")]
        if let Ok(mut inner) = self.inner.write() {
            inner.unregister_window_mouse_observer(window_id);
        }
        #[cfg(not(feature = "api-15"))]
        let _ = window_id;
    }

    pub(crate) fn clear_all_window_mouse_observers(&self) {
        #[cfg(feature = "api-15")]
        if let Ok(mut inner) = self.inner.write() {
            inner.clear_all_window_mouse_observers();
        }
    }

    pub(crate) fn record_cursor_vp(&self, x_vp: f64, y_vp: f64) {
        self.cursor_tracker.record_vp(x_vp, y_vp);
    }

    pub fn content_rect(&self) -> Rect {
        self.inner.read().unwrap().content_rect()
    }

    /// Per-window outer-rect lookup (`key = windowId`, `0` = main window).
    pub fn window_rect_for(&self, window_id: i64) -> Rect {
        self.inner.read().unwrap().window_rect_for(window_id)
    }

    /// Stores one rect-change event's outer and drawable-rect snapshots for a
    /// window atomically under a single `RwLock` write acquisition.
    pub fn set_window_rects(&self, window_id: i64, outer: Rect, drawable: Option<Rect>) {
        self.inner
            .write()
            .unwrap()
            .set_window_rects(window_id, outer, drawable);
    }

    /// Last known cursor position in global physical `px`.
    pub fn cursor_position(&self) -> std::result::Result<(f64, f64), crate::CursorUntracked> {
        #[cfg(feature = "api-20")]
        if let Ok(location) = crate::window::pointer_location() {
            let (ox, oy) = u32::try_from(location.display_id)
                .map(crate::display_layout::display_origin)
                .unwrap_or((0, 0));
            let gx = f64::from(ox) + location.x;
            let gy = f64::from(oy) + location.y;
            self.cursor_tracker.record_px(gx, gy);
            return Ok((gx, gy));
        }
        self.cursor_tracker.read_px(crate::virtual_pixel_ratio())
    }

    /// Inner (content-area) rect for `window_id` in physical px, composed from
    /// the outer WM rect and the system `drawableRect` snapshot under one lock.
    pub fn inner_rect_for(&self, window_id: i64) -> Rect {
        self.inner
            .read()
            .map(|inner| inner.inner_rect_for(window_id))
            .unwrap_or_default()
    }

    /// Outer (WM) rect for the given window, in physical px.
    pub fn outer_rect_for(&self, window_id: i64) -> Rect {
        self.window_rect_for(window_id)
    }

    pub fn avoid_area(&self, area_type: AvoidAreaType) -> Option<AvoidArea> {
        self.inner.read().unwrap().avoid_area(area_type)
    }

    pub fn avoid_area_for(&self, window_id: i64, area_type: AvoidAreaType) -> Option<AvoidArea> {
        self.inner
            .read()
            .unwrap()
            .avoid_area_for(window_id, area_type)
    }

    pub fn avoid_areas_for(&self, window_id: i64) -> HashMap<AvoidAreaType, AvoidArea> {
        self.inner.read().unwrap().avoid_areas_for(window_id)
    }

    pub fn avoid_areas(&self) -> HashMap<AvoidAreaType, AvoidArea> {
        self.avoid_areas_for(0)
    }

    pub fn content_rect_for(&self, window_id: i64) -> Rect {
        self.inner.read().unwrap().content_rect_for(window_id)
    }

    /// Get current app scale.
    pub fn scale(&self) -> f32 {
        self.inner.read().unwrap().scale()
    }

    /// Physical dimensions of the default display, in pixels.
    pub fn display_size(&self) -> (u32, u32) {
        self.inner.read().unwrap().display_size()
    }

    /// Default display refresh rate (Hz) from OHOS DisplayManager.
    pub fn refresh_rate(&self) -> u32 {
        self.inner.read().unwrap().refresh_rate()
    }

    /// Default display physical width (px) from OHOS DisplayManager.
    pub fn display_width(&self) -> u32 {
        self.inner.read().unwrap().display_width()
    }

    /// Default display physical height (px) from OHOS DisplayManager.
    pub fn display_height(&self) -> u32 {
        self.inner.read().unwrap().display_height()
    }
}

#[cfg(test)]
mod tests {
    use super::OpenHarmonyAppInner;
    use crate::{AvoidArea, AvoidAreaType, Rect};

    #[test]
    fn avoid_areas_are_isolated_by_window_id() {
        let mut inner = OpenHarmonyAppInner::new();
        let main = AvoidArea {
            visible: true,
            ..Default::default()
        };
        let child = AvoidArea::default();
        inner.avoid_areas.insert((0, AvoidAreaType::Keyboard), main);
        inner
            .avoid_areas
            .insert((7, AvoidAreaType::Keyboard), child);

        assert_eq!(inner.avoid_area(AvoidAreaType::Keyboard), Some(main));
        assert_eq!(
            inner.avoid_area_for(7, AvoidAreaType::Keyboard),
            Some(child)
        );
        let system = AvoidArea {
            visible: true,
            top_rect: Rect {
                top: 0,
                left: 0,
                width: 1200,
                height: 48,
            },
            ..Default::default()
        };
        inner.avoid_areas.insert((7, AvoidAreaType::System), system);

        assert_eq!(inner.avoid_areas(), inner.avoid_areas_for(0));
        assert_eq!(
            inner.avoid_areas_for(0),
            [(AvoidAreaType::Keyboard, main)].into()
        );
        assert_eq!(
            inner.avoid_areas_for(7),
            [
                (AvoidAreaType::Keyboard, child),
                (AvoidAreaType::System, system),
            ]
            .into()
        );
        assert!(inner.avoid_areas_for(99).is_empty());
    }

    #[test]
    fn inner_rect_for_composes_outer_position_with_drawable_offset() {
        let mut inner = OpenHarmonyAppInner::new();
        inner.set_window_rects(
            0,
            Rect {
                top: 76,
                left: 76,
                width: 2090,
                height: 1394,
            },
            Some(Rect {
                top: 146,
                left: 0,
                width: 2090,
                height: 1248,
            }),
        );
        assert_eq!(
            inner.inner_rect_for(0),
            Rect {
                top: 76 + 146,
                left: 76,
                width: 2090,
                height: 1248,
            }
        );
    }

    #[test]
    fn inner_rect_for_falls_back_to_outer_rect_before_first_drawable() {
        let mut inner = OpenHarmonyAppInner::new();
        inner.set_window_rects(
            3,
            Rect {
                top: 10,
                left: 20,
                width: 800,
                height: 600,
            },
            None,
        );
        assert_eq!(
            inner.inner_rect_for(3),
            Rect {
                top: 10,
                left: 20,
                width: 800,
                height: 600,
            }
        );
        assert_eq!(inner.inner_rect_for(7), Rect::default());
    }

    #[test]
    fn set_window_rects_with_missing_drawable_preserves_move_and_drops_on_resize() {
        let mut inner = OpenHarmonyAppInner::new();
        inner.set_window_rects(
            2,
            Rect {
                top: 76,
                left: 76,
                width: 2090,
                height: 1394,
            },
            Some(Rect {
                top: 146,
                left: 0,
                width: 2090,
                height: 1248,
            }),
        );

        inner.set_window_rects(
            2,
            Rect {
                top: 100,
                left: 200,
                width: 2090,
                height: 1394,
            },
            None,
        );
        assert_eq!(
            inner.inner_rect_for(2),
            Rect {
                top: 100 + 146,
                left: 200,
                width: 2090,
                height: 1248,
            }
        );

        inner.set_window_rects(
            2,
            Rect {
                top: 100,
                left: 200,
                width: 640,
                height: 480,
            },
            None,
        );
        assert!(!inner.inner_rects.contains_key(&2));
        assert_eq!(
            inner.inner_rect_for(2),
            Rect {
                top: 100,
                left: 200,
                width: 640,
                height: 480,
            }
        );
    }

    #[test]
    fn clear_window_caches_prunes_non_main_rects_and_avoid_areas() {
        let mut inner = OpenHarmonyAppInner::new();
        inner.set_window_rects(
            0,
            Rect {
                top: 0,
                left: 0,
                width: 1000,
                height: 800,
            },
            Some(Rect {
                top: 40,
                left: 0,
                width: 1000,
                height: 760,
            }),
        );
        inner.set_window_rects(
            5,
            Rect {
                top: 20,
                left: 30,
                width: 600,
                height: 400,
            },
            Some(Rect {
                top: 0,
                left: 0,
                width: 600,
                height: 400,
            }),
        );
        inner
            .avoid_areas
            .insert((5, AvoidAreaType::Keyboard), AvoidArea::default());

        inner.clear_window_caches(0);
        assert!(inner.window_rects.contains_key(&0));
        inner.clear_window_caches(5);
        assert!(!inner.window_rects.contains_key(&5));
        assert!(!inner.inner_rects.contains_key(&5));
        assert!(inner.avoid_area_for(5, AvoidAreaType::Keyboard).is_none());
        assert!(inner.window_rects.contains_key(&0));
        assert!(inner.inner_rects.contains_key(&0));
    }
}
