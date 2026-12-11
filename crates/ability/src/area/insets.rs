use std::collections::HashMap;
use std::sync::{Arc, RwLock};

use super::Rect;

/// Four-sided inward edge insets in physical pixels.
///
/// Negative components are clamped to `0` whenever applied to a rectangle.
#[derive(Debug, Clone, Copy, PartialEq, Eq, Default)]
pub struct EdgeInsets {
    pub top: i32,
    pub right: i32,
    pub bottom: i32,
    pub left: i32,
}

impl EdgeInsets {
    pub const ZERO: Self = Self {
        top: 0,
        right: 0,
        bottom: 0,
        left: 0,
    };

    /// Clamps every edge to a non-negative pixel count.
    pub const fn clamped(self) -> Self {
        Self {
            top: if self.top > 0 { self.top } else { 0 },
            right: if self.right > 0 { self.right } else { 0 },
            bottom: if self.bottom > 0 { self.bottom } else { 0 },
            left: if self.left > 0 { self.left } else { 0 },
        }
    }

    pub const fn is_zero(&self) -> bool {
        self.top <= 0 && self.right <= 0 && self.bottom <= 0 && self.left <= 0
    }

    pub fn horizontal(&self) -> i32 {
        let c = self.clamped();
        c.left.saturating_add(c.right)
    }

    pub fn vertical(&self) -> i32 {
        let c = self.clamped();
        c.top.saturating_add(c.bottom)
    }

    /// Applies this inward inset to a window-relative drawable rectangle,
    /// clamping resulting dimensions to `>= 0`.
    pub fn apply_to_drawable(&self, drawable: Rect) -> Rect {
        let c = self.clamped();
        if c.is_zero() {
            return drawable;
        }
        let h_inset = c.left.saturating_add(c.right);
        let v_inset = c.top.saturating_add(c.bottom);
        Rect {
            left: drawable.left.saturating_add(c.left),
            top: drawable.top.saturating_add(c.top),
            width: drawable.width.saturating_sub(h_inset).max(0),
            height: drawable.height.saturating_sub(v_inset).max(0),
        }
    }
}

#[derive(Default)]
struct WindowGeometryMaps {
    csd_by_window: HashMap<i64, EdgeInsets>,
    csd_by_real_id: HashMap<i32, EdgeInsets>,
    real_id_by_window: HashMap<i64, i32>,
}

impl WindowGeometryMaps {
    fn is_real_id_referenced_elsewhere(&self, excluding_window_id: i64, real_id: i32) -> bool {
        self.real_id_by_window
            .iter()
            .any(|(&wid, &rid)| wid != excluding_window_id && rid == real_id)
    }

    fn bind_real_id(&mut self, window_id: i64, real_window_id: i32) {
        if real_window_id <= 0 {
            return;
        }
        if let Some(prev_rid) = self.real_id_by_window.insert(window_id, real_window_id) {
            if prev_rid != real_window_id
                && !self.is_real_id_referenced_elsewhere(window_id, prev_rid)
            {
                self.csd_by_real_id.remove(&prev_rid);
            }
        }
        if let Some(&insets) = self.csd_by_window.get(&window_id) {
            self.csd_by_real_id.insert(real_window_id, insets);
        }
    }

    fn update_from_rect_event(
        &mut self,
        window_id: i64,
        csd_insets: Option<EdgeInsets>,
        real_window_id: Option<i32>,
    ) {
        if let Some(rid) = real_window_id.filter(|&rid| rid > 0) {
            self.bind_real_id(window_id, rid);
        }
        let effective_real_id = self.real_id_by_window.get(&window_id).copied();
        if let Some(raw_insets) = csd_insets {
            let normalized = raw_insets.clamped();
            if normalized.is_zero() {
                self.csd_by_window.remove(&window_id);
                if let Some(rid) = effective_real_id {
                    self.csd_by_real_id.remove(&rid);
                }
            } else {
                self.csd_by_window.insert(window_id, normalized);
                if let Some(rid) = effective_real_id {
                    self.csd_by_real_id.insert(rid, normalized);
                }
            }
        }
    }

    fn remove_window(&mut self, window_id: i64) {
        self.csd_by_window.remove(&window_id);
        if let Some(rid) = self.real_id_by_window.remove(&window_id) {
            if !self.is_real_id_referenced_elsewhere(window_id, rid) {
                self.csd_by_real_id.remove(&rid);
            }
        }
    }

    fn clear(&mut self) {
        self.csd_by_window.clear();
        self.csd_by_real_id.clear();
        self.real_id_by_window.clear();
    }
}

/// One native window-geometry sample with framework client-side decorations (CSD)
/// applied, in physical px.
///
/// `window_rect` and `os_drawable_rect` come from one atomic
/// `OH_WindowManager_GetWindowProperties` call. `csd_insets` is the last value
/// ArkTS published for this window through its rect events (FloatPage title bar
/// visibility and measured height live in ArkUI on the main thread), so it is
/// *eventually consistent*: right after a decoration / fullscreen toggle, or before
/// the first rect event of a new window, it may lag the native rects by one
/// event. `client_rect` is `os_drawable_rect` inset by `csd_insets`.
#[derive(Clone, Copy, Debug, PartialEq)]
pub struct WindowClientRects {
    /// Window-manager outer rectangle in display coordinates.
    pub window_rect: Rect,
    /// Raw OS drawable rectangle (window-relative; deducts only system SSD chrome).
    pub os_drawable_rect: Rect,
    /// Normalized client rectangle (window-relative; deducts SSD and CSD chrome).
    pub client_rect: Rect,
    /// Cached CSD chrome insets applied to `os_drawable_rect`.
    pub csd_insets: EdgeInsets,
}

/// Worker-safe (`Send + Sync`) per-session cache of client-side decoration (CSD)
/// chrome insets, correlating logical `window_id` values with native OHOS window IDs
/// so synchronous NDK `OH_WindowManager_GetWindowProperties` reads can be normalized
/// like ArkTS client rectangles.
///
/// The cache is fed exclusively by the ArkTS rect-event path of this session; the
/// public surface is read-only.
#[derive(Clone, Default)]
pub struct WindowGeometryCache {
    inner: Arc<RwLock<WindowGeometryMaps>>,
}

impl std::fmt::Debug for WindowGeometryCache {
    fn fmt(&self, f: &mut std::fmt::Formatter<'_>) -> std::fmt::Result {
        f.debug_struct("WindowGeometryCache")
            .finish_non_exhaustive()
    }
}

impl WindowGeometryCache {
    pub(crate) fn new() -> Self {
        Self::default()
    }

    /// Active client-side decoration insets for logical `window_id` (`0` = main/component window).
    pub fn csd_insets_for(&self, window_id: i64) -> EdgeInsets {
        self.inner
            .read()
            .ok()
            .and_then(|maps| maps.csd_by_window.get(&window_id).copied())
            .unwrap_or(EdgeInsets::ZERO)
    }

    /// Active client-side decoration insets for native OHOS `real_window_id` (`getWindowProperties().id`).
    pub fn csd_insets_for_real_window(&self, real_window_id: i32) -> EdgeInsets {
        if real_window_id <= 0 {
            return EdgeInsets::ZERO;
        }
        self.inner
            .read()
            .ok()
            .and_then(|maps| maps.csd_by_real_id.get(&real_window_id).copied())
            .unwrap_or(EdgeInsets::ZERO)
    }

    /// Known native OHOS window ID (`getWindowProperties().id`) for logical `window_id`.
    pub fn real_window_id_for(&self, window_id: i64) -> Option<i32> {
        self.inner
            .read()
            .ok()
            .and_then(|maps| maps.real_id_by_window.get(&window_id).copied())
    }

    /// Records CSD insets and/or native window ID correlation from a window-rect update.
    pub(crate) fn record_rect_metadata(
        &self,
        window_id: i64,
        csd_insets: Option<EdgeInsets>,
        real_window_id: Option<i32>,
    ) {
        if let Ok(mut maps) = self.inner.write() {
            maps.update_from_rect_event(window_id, csd_insets, real_window_id);
        }
    }

    /// Associates logical `window_id` with its native OHOS `real_window_id`.
    pub(crate) fn bind_real_window_id(&self, window_id: i64, real_window_id: i32) {
        if let Ok(mut maps) = self.inner.write() {
            maps.bind_real_id(window_id, real_window_id);
        }
    }

    /// Prunes cached CSD metadata for a closed window.
    pub(crate) fn remove_window(&self, window_id: i64) {
        if let Ok(mut maps) = self.inner.write() {
            maps.remove_window(window_id);
        }
    }

    /// Clears all cached window geometry metadata for this session.
    pub(crate) fn clear(&self) {
        if let Ok(mut maps) = self.inner.write() {
            maps.clear();
        }
    }

    /// Queries the native OHOS window properties via `OH_WindowManager_GetWindowProperties`
    /// and normalizes them with the cached framework client-side decoration (CSD) insets.
    ///
    /// See [`WindowClientRects`] for the consistency guarantees of each field.
    #[cfg(feature = "window")]
    pub fn get_effective_window_rects(
        &self,
        real_window_id: i32,
    ) -> std::result::Result<WindowClientRects, crate::window::WindowPropertiesError> {
        let raw = crate::window::get_window_rects(real_window_id)?;
        Ok(self.apply_csd_to_raw_rects(real_window_id, raw))
    }

    /// Applies cached CSD insets for `real_window_id` onto a raw OS `WindowRects` snapshot.
    #[cfg(feature = "window")]
    pub fn apply_csd_to_raw_rects(
        &self,
        real_window_id: i32,
        raw: crate::window::WindowRects,
    ) -> WindowClientRects {
        let csd = self.csd_insets_for_real_window(real_window_id).clamped();
        WindowClientRects {
            window_rect: raw.window_rect,
            os_drawable_rect: raw.drawable_rect,
            client_rect: csd.apply_to_drawable(raw.drawable_rect),
            csd_insets: csd,
        }
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn edge_insets_apply_to_drawable_and_clamp_degenerate_boxes() {
        let raw = Rect {
            top: 0,
            left: 0,
            width: 600,
            height: 524,
        };
        let csd = EdgeInsets {
            top: 74,
            right: 0,
            bottom: 0,
            left: 0,
        };
        assert_eq!(
            csd.apply_to_drawable(raw),
            Rect {
                top: 74,
                left: 0,
                width: 600,
                height: 450,
            }
        );

        // Collapsed window smaller than CSD bar never underflows below 0.
        let tiny = Rect {
            top: 0,
            left: 0,
            width: 300,
            height: 40,
        };
        assert_eq!(
            csd.apply_to_drawable(tiny),
            Rect {
                top: 74,
                left: 0,
                width: 300,
                height: 0,
            }
        );

        // Negative components are clamped to 0.
        let negative = EdgeInsets {
            top: -10,
            right: -5,
            bottom: 0,
            left: 0,
        };
        assert!(negative.is_zero());
        assert_eq!(negative.apply_to_drawable(raw), raw);
    }

    #[test]
    fn geometry_cache_correlates_logical_and_real_window_ids_in_either_order() {
        let cache = WindowGeometryCache::new();
        let csd = EdgeInsets {
            top: 56,
            right: 0,
            bottom: 0,
            left: 0,
        };

        // Order A: initial rect seed arrives before float_window_registered binds real_window_id.
        cache.record_rect_metadata(1, Some(csd), None);
        assert_eq!(cache.csd_insets_for(1), csd);
        assert_eq!(cache.csd_insets_for_real_window(42), EdgeInsets::ZERO);

        cache.bind_real_window_id(1, 42);
        assert_eq!(cache.real_window_id_for(1), Some(42));
        assert_eq!(cache.csd_insets_for_real_window(42), csd);

        // Toggling decorations/fullscreen off (zero insets) clears both indices.
        cache.record_rect_metadata(1, Some(EdgeInsets::ZERO), None);
        assert_eq!(cache.csd_insets_for(1), EdgeInsets::ZERO);
        assert_eq!(cache.csd_insets_for_real_window(42), EdgeInsets::ZERO);

        // Order B: rect event carries realWindowId inline and later prunes on window close.
        cache.record_rect_metadata(2, Some(csd), Some(99));
        assert_eq!(cache.csd_insets_for(2), csd);
        assert_eq!(cache.csd_insets_for_real_window(99), csd);

        cache.remove_window(2);
        assert_eq!(cache.csd_insets_for(2), EdgeInsets::ZERO);
        assert_eq!(cache.csd_insets_for_real_window(99), EdgeInsets::ZERO);
        assert_eq!(cache.real_window_id_for(2), None);
    }

    #[cfg(feature = "window")]
    #[test]
    fn apply_csd_to_raw_ndk_rects_matches_normalized_client_rect() {
        let cache = WindowGeometryCache::new();
        cache.record_rect_metadata(
            3,
            Some(EdgeInsets {
                top: 74,
                right: 0,
                bottom: 0,
                left: 0,
            }),
            Some(108),
        );

        let raw = crate::window::WindowRects {
            window_rect: Rect {
                top: 120,
                left: 240,
                width: 600,
                height: 524,
            },
            drawable_rect: Rect {
                top: 0,
                left: 0,
                width: 600,
                height: 524,
            },
        };
        let effective = cache.apply_csd_to_raw_rects(108, raw);
        assert_eq!(effective.window_rect, raw.window_rect);
        assert_eq!(effective.os_drawable_rect, raw.drawable_rect);
        assert_eq!(
            effective.client_rect,
            Rect {
                top: 74,
                left: 0,
                width: 600,
                height: 450,
            }
        );
        assert_eq!(effective.csd_insets.top, 74);

        // Unregistered / SSD window keeps raw OS drawable rect untouched.
        let ssd = cache.apply_csd_to_raw_rects(109, raw);
        assert_eq!(ssd.client_rect, raw.drawable_rect);
        assert_eq!(ssd.os_drawable_rect, raw.drawable_rect);
        assert_eq!(ssd.csd_insets, EdgeInsets::ZERO);
    }
}
