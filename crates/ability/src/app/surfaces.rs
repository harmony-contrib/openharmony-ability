//! Render surface ownership, input delivery policies, ArkUI XComponent handles, and IME controls.

use napi_ohos::{Error, Result};
use ohos_arkui_binding::component::attribute::ArkUIGesture;
use ohos_arkui_binding::gesture::inner_gesture::Gesture;
use ohos_arkui_binding::XComponent;
use ohos_ime_binding::{EnterKey, InputType, Rect as ImeCursorRect, TextState, IME};
use ohos_xcomponent_binding::{KeyEventData, RawWindow};
use raw_window_handle::RawWindowHandle;

use crate::{Event, KeyboardInputDelivery, Rect, TouchInputDelivery};

use super::{OpenHarmonyApp, OpenHarmonyAppInner};

pub(crate) struct RenderSurface {
    pub(crate) owner: String,
    pub(crate) raw_window: Option<RawWindow>,
    pub(crate) rect: Rect,
    pub(crate) active: bool,
    pub(crate) closing: bool,
}

/// UI-thread-affine ArkUI handles for one rendered window (`0` = main, `>0` = sub-window).
pub(crate) struct UiRenderSurface {
    pub(crate) xcomponent: XComponent,
    pub(crate) gestures: Vec<Gesture>,
}

impl UiRenderSurface {
    fn release(&mut self) {
        for gesture in self.gestures.drain(..) {
            let _ = self.xcomponent.remove_gesture(&gesture);
            let _ = gesture.dispose();
        }
        self.xcomponent.native_xcomponent().unregister_callbacks();
    }
}

impl OpenHarmonyAppInner {
    pub(crate) fn claim_render_for(&mut self, window_id: i64, owner: &str) -> Result<()> {
        if self.surfaces.contains_key(&window_id) {
            let message = if window_id == 0 {
                "This native module already has an active DefaultXComponent render owner"
            } else {
                "Window already has an active XComponent render"
            };
            return Err(Error::from_reason(message));
        }
        if self.surfaces.values().any(|surface| surface.owner == owner) {
            return Err(Error::from_reason(
                "Render owner is already bound to another active window",
            ));
        }
        self.surfaces.insert(
            window_id,
            RenderSurface {
                owner: owner.to_owned(),
                raw_window: None,
                rect: Rect::default(),
                active: false,
                closing: false,
            },
        );
        Ok(())
    }

    pub(crate) fn render_window_id(&self, owner: &str) -> Option<i64> {
        self.surfaces
            .iter()
            .find_map(|(&id, surface)| (surface.owner == owner).then_some(id))
    }

    pub(crate) fn frame_owner_is_active(&self, owner: &str) -> bool {
        self.surfaces
            .values()
            .any(|surface| surface.owner == owner && surface.active)
    }

    pub(crate) fn activate_surface(
        &mut self,
        owner: &str,
        raw_window: Option<RawWindow>,
        rect: Rect,
    ) -> bool {
        let Some(surface) = self.surfaces.values_mut().find(|s| s.owner == owner) else {
            return false;
        };
        if surface.active {
            return false;
        }
        surface.raw_window = raw_window;
        surface.rect = rect;
        surface.active = true;
        surface.closing = false;
        true
    }

    pub(crate) fn mark_surface_closing(&mut self, window_id: i64) {
        if let Some(surface) = self.surfaces.get_mut(&window_id) {
            surface.closing = true;
        }
    }

    pub(crate) fn update_surface_rect(&mut self, owner: &str, rect: Rect) -> bool {
        let Some(surface) = self.surfaces.values_mut().find(|s| s.owner == owner) else {
            return false;
        };
        if !surface.active {
            return false;
        }
        surface.rect = rect;
        true
    }

    pub(crate) fn deactivate_surface_by_owner(&mut self, owner: &str) -> Option<i64> {
        let (&window_id, surface) = self
            .surfaces
            .iter_mut()
            .find(|(_, surface)| surface.owner == owner)?;
        if !surface.active {
            return None;
        }
        surface.raw_window = None;
        surface.rect = Rect::default();
        surface.active = false;
        self.frame_input_delivery
            .entry(window_id)
            .or_default()
            .invalidate();
        Some(window_id)
    }

    pub(crate) fn release_render_by_owner(&mut self, owner: &str) -> Option<(i64, bool)> {
        let window_id = self.render_window_id(owner)?;
        let surface = self.surfaces.remove(&window_id)?;
        self.clear_window_geometry_caches(window_id);
        if window_id == 0 {
            self.frame_input_delivery.entry(0).or_default().invalidate();
        } else {
            self.frame_input_delivery.remove(&window_id);
        }
        Some((window_id, surface.active))
    }

    pub fn native_window(&self) -> Option<RawWindow> {
        self.native_window_for(0)
    }

    pub fn native_window_for(&self, window_id: i64) -> Option<RawWindow> {
        self.surfaces
            .get(&window_id)
            .and_then(|surface| surface.raw_window)
    }
}

impl OpenHarmonyApp {
    pub fn set_frame_rate(&self, min: i32, max: i32, expected: i32) {
        let result = self.ui_surfaces.with(|surfaces| {
            if let Some(surface) = surfaces.get(&0) {
                if let Err(e) = surface
                    .xcomponent
                    .native_xcomponent()
                    .set_frame_rate(min, max, expected)
                {
                    crate::warn!("set_frame_rate({min}, {max}, {expected}) failed: {e:?}");
                }
            }
        });
        if let Err(error) = result {
            crate::warn!("set_frame_rate({min}, {max}, {expected}) ignored: {error}");
        }
    }

    /// Chooses continuous display callbacks or external, on-demand frame scheduling.
    /// Active render changes must be made on the N-API/UI thread. No input callbacks are removed.
    pub fn set_frame_input_delivery_for(
        &self,
        window_id: i64,
        delivery: crate::FrameInputDelivery,
    ) -> Result<()> {
        if self
            .inner
            .read()
            .map_err(|_| Error::from_reason("Cannot read frame delivery"))?
            .frame_input_delivery
            .get(&window_id)
            .is_some_and(|state| state.is_applied(delivery))
        {
            return Ok(());
        }
        let active_owner = {
            let mut inner = self
                .inner
                .write()
                .map_err(|_| Error::from_reason("Cannot update frame delivery"))?;
            if inner
                .frame_input_delivery
                .get(&window_id)
                .is_some_and(|state| state.is_applied(delivery))
            {
                return Ok(());
            }
            let active_owner = inner
                .surfaces
                .get(&window_id)
                .filter(|surface| surface.active)
                .map(|surface| surface.owner.clone());
            if active_owner.is_some() && !self.is_main_thread() {
                return Err(Error::from_reason(
                    "Active frame delivery must change on the UI thread",
                ));
            }
            if !inner
                .frame_input_delivery
                .entry(window_id)
                .or_default()
                .request(delivery)
            {
                return Ok(());
            }
            active_owner
        };
        if let Some(owner) = active_owner {
            let native = self
                .with_xcomponent_for(window_id, |xc| xc.native_xcomponent())
                .ok_or_else(|| Error::from_reason("The render surface is not mounted"))?;
            self.configure_frame_callback(&native, window_id, &owner, delivery)?;
            let mut inner = self
                .inner
                .write()
                .map_err(|_| Error::from_reason("Cannot store frame delivery"))?;
            if inner.frame_owner_is_active(&owner) {
                inner
                    .frame_input_delivery
                    .entry(window_id)
                    .or_default()
                    .applied(delivery);
            }
        }
        Ok(())
    }

    pub fn frame_input_delivery_for(&self, window_id: i64) -> crate::FrameInputDelivery {
        self.inner
            .read()
            .ok()
            .and_then(|inner| {
                inner
                    .frame_input_delivery
                    .get(&window_id)
                    .map(|state| state.requested)
            })
            .unwrap_or_default()
    }

    /// Selects the touch representation delivered by future XComponent renders.
    ///
    /// Delivery is frozen while any main or sub-window render surface is active.
    pub fn set_touch_input_delivery(&self, delivery: TouchInputDelivery) -> Result<()> {
        let mut inner = self
            .inner
            .write()
            .map_err(|_| Error::from_reason("Failed to configure touch input delivery"))?;
        if !inner.surfaces.is_empty() {
            return Err(Error::from_reason(
                "Touch input delivery cannot change while a DefaultXComponent render is active",
            ));
        }
        inner.touch_input_delivery = delivery;
        Ok(())
    }

    pub fn touch_input_delivery(&self) -> TouchInputDelivery {
        self.inner
            .read()
            .map(|inner| inner.touch_input_delivery)
            .unwrap_or_default()
    }

    /// Selects the keyboard stream before any main or child render starts.
    pub fn set_keyboard_input_delivery(&self, delivery: KeyboardInputDelivery) -> Result<()> {
        #[cfg(feature = "keyboard")]
        delivery.validate_runtime(crate::version::sdk_api_version())?;
        let mut inner = self
            .inner
            .write()
            .map_err(|_| Error::from_reason("Failed to configure keyboard input delivery"))?;
        if !inner.surfaces.is_empty() {
            return Err(Error::from_reason(
                "Keyboard input delivery cannot change during an active render",
            ));
        }
        inner.keyboard_input_delivery = delivery;
        Ok(())
    }

    pub fn keyboard_input_delivery(&self) -> KeyboardInputDelivery {
        self.inner
            .read()
            .map(|inner| inner.keyboard_input_delivery)
            .unwrap_or_default()
    }

    pub(crate) fn begin_render(
        &self,
        owner: &str,
        window_id: i64,
        xcomponent: XComponent,
    ) -> Result<TouchInputDelivery> {
        {
            let session = self
                .bridge_session
                .read()
                .map_err(|_| Error::from_reason("Failed to read native module bridge session"))?;
            if session.is_none() {
                return Err(Error::from_reason(
                    "A DefaultXComponent cannot render outside an active NativeAbility module session",
                ));
            }
            if !self.is_main_thread() {
                return Err(Error::from_reason(
                    "A DefaultXComponent must render on the N-API/UI thread",
                ));
            }
        }
        let delivery = {
            let mut inner = self
                .inner
                .write()
                .map_err(|_| Error::from_reason("Failed to claim native render owner"))?;
            inner.claim_render_for(window_id, owner)?;
            inner.touch_input_delivery
        };
        self.ui_surfaces
            .with_mut(|surfaces| {
                surfaces.insert(
                    window_id,
                    UiRenderSurface {
                        xcomponent,
                        gestures: Vec::new(),
                    },
                );
            })
            .map_err(|error| Error::from_reason(error.to_string()))?;
        Ok(delivery)
    }

    pub(crate) fn set_render_gestures(&self, owner: &str, gestures: Vec<Gesture>) -> Result<()> {
        let Some(window_id) = self.render_window_id(owner) else {
            return Err(Error::from_reason(
                "Cannot attach gestures to a stale render owner",
            ));
        };
        self.ui_surfaces
            .with_mut(|surfaces| {
                let surface = surfaces.get_mut(&window_id).ok_or_else(|| {
                    Error::from_reason("Cannot attach gestures to a stale render owner")
                })?;
                surface.gestures = gestures;
                Ok(())
            })
            .map_err(|error| Error::from_reason(error.to_string()))?
    }

    pub(crate) fn activate_render_surface(
        &self,
        owner: &str,
        raw_window: Option<RawWindow>,
        rect: Rect,
    ) -> bool {
        let id = self.inner.write().ok().and_then(|mut inner| {
            if inner.activate_surface(owner, raw_window, rect) {
                inner.render_window_id(owner)
            } else {
                None
            }
        });
        if let Some(id) = id {
            self.notify_surface(id, true);
        }
        id.is_some()
    }

    pub(crate) fn update_render_surface_rect(&self, owner: &str, rect: Rect) -> bool {
        self.inner
            .write()
            .map(|mut inner| inner.update_surface_rect(owner, rect))
            .unwrap_or(false)
    }

    pub(crate) fn is_render_surface_active(&self, owner: &str) -> bool {
        self.inner
            .read()
            .map(|inner| inner.frame_owner_is_active(owner))
            .unwrap_or(false)
    }

    pub(crate) fn render_window_id(&self, owner: &str) -> Option<i64> {
        self.inner
            .read()
            .ok()
            .and_then(|inner| inner.render_window_id(owner))
    }

    pub(crate) fn main_render_owner(&self) -> Option<String> {
        self.inner
            .read()
            .ok()
            .and_then(|inner| inner.surfaces.get(&0).map(|surface| surface.owner.clone()))
    }

    pub(crate) fn deactivate_render_surface(&self, owner: &str) -> bool {
        let deactivated_window = self
            .inner
            .write()
            .ok()
            .and_then(|mut inner| inner.deactivate_surface_by_owner(owner));
        if let Some(window_id) = deactivated_window {
            self.retire_render_input(owner, window_id);
            true
        } else {
            false
        }
    }

    /// Releases one generated `#[ability]` render. Stale owners are ignored.
    #[doc(hidden)]
    pub fn release_render(&self, owner: &str) {
        let released = self
            .inner
            .write()
            .ok()
            .and_then(|mut inner| inner.release_render_by_owner(owner));
        let Some((window_id, surface_was_active)) = released else {
            return;
        };
        self.notify_surface(window_id, false);
        if let Err(error) = self.ui_surfaces.with_mut(|surfaces| {
            if let Some(mut ui_surface) = surfaces.remove(&window_id) {
                ui_surface.release();
            }
        }) {
            crate::warn!("Cannot release UI render surface for window {window_id}: {error}");
        }
        self.retire_render_input(owner, window_id);
        if surface_was_active {
            if window_id == 0 {
                self.emit_event(Event::SurfaceDestroy);
            } else {
                self.emit_event(Event::SubWindowSurfaceDestroy(window_id));
            }
        }
    }

    pub fn native_window(&self) -> Option<RawWindow> {
        self.inner.read().unwrap().native_window()
    }

    pub fn native_window_for(&self, window_id: i64) -> Option<RawWindow> {
        self.inner.read().unwrap().native_window_for(window_id)
    }

    /// Returns the logical ID of a currently mounted native window from this app.
    /// The lookup compares handles without dereferencing the platform pointer.
    pub fn window_id_for_handle(&self, handle: RawWindowHandle) -> Option<i64> {
        self.inner
            .read()
            .ok()?
            .surfaces
            .iter()
            .find_map(|(&id, surface)| {
                (surface.active
                    && !surface.closing
                    && surface.raw_window?.raw_window_handle()? == handle)
                    .then_some(id)
            })
    }

    pub(crate) fn mark_surface_closing(&self, window_id: i64) {
        if let Ok(mut inner) = self.inner.write() {
            inner.mark_surface_closing(window_id);
        }
    }

    pub(crate) fn notify_surface(&self, window_id: i64, ready: bool) {
        if let Ok(bridge) = self.bridge() {
            bridge.waiters.surface(window_id, ready);
        }
    }

    /// Waits for an active render surface on this session. ID zero may be used
    /// before attachment. A managed ID may be used immediately after creation.
    /// Failure, render release or session teardown cancels pending observers.
    pub async fn wait_for_surface(&self, window_id: i64) -> Result<()> {
        super::validate_window_id(window_id)?;
        let wait = self.with_active_bridge_session(|runtime| {
            // Subscribe before reading state so an intervening activation cannot be lost.
            let pending = runtime.waiters.subscribe(Some(window_id))?;
            let inner = self
                .inner
                .read()
                .map_err(|_| Error::from_reason("Cannot read surfaces"))?;
            if let Some(surface) = inner.surfaces.get(&window_id) {
                if surface.closing {
                    return Err(Error::from_reason(
                        "Unknown, closed, or non-rendering window",
                    ));
                }
                if surface.active {
                    return Ok(None);
                }
            } else if window_id != 0 {
                #[cfg(feature = "window")]
                let known = self.window_creation.is_live_or_pending(window_id);
                #[cfg(not(feature = "window"))]
                let known = false;
                if !known {
                    return Err(Error::from_reason(
                        "Unknown, closed, or non-rendering window",
                    ));
                }
            }
            Ok(Some(pending))
        })?;
        if let Some(pending) = wait {
            pending.ready().await?;
        }
        Ok(())
    }

    /// Request focus for a mounted render surface on the N-API/UI thread.
    #[cfg(feature = "keyboard")]
    pub fn request_xcomponent_focus_for(&self, window_id: i64) -> Result<()> {
        if !self.is_main_thread() {
            return Err(Error::from_reason(
                "Render surface focus must be requested on the N-API/UI thread",
            ));
        }
        let component = self
            .with_xcomponent_for(window_id, Clone::clone)
            .ok_or_else(|| Error::from_reason("The render surface is not mounted"))?;
        crate::render::request_xcomponent_focus(&component)
    }

    /// Runs `callback` while the render XComponent for `window_id` is retained.
    /// Must be called on the N-API/UI thread; returns `None` off-thread or when unmounted.
    pub fn with_xcomponent_for<R>(
        &self,
        window_id: i64,
        callback: impl FnOnce(&XComponent) -> R,
    ) -> Option<R> {
        self.ui_surfaces
            .with(|surfaces| surfaces.get(&window_id).map(|s| callback(&s.xcomponent)))
            .ok()
            .flatten()
    }

    pub(crate) fn dispatch_key_event(&self, data: KeyEventData) {
        if let Err(error) = self.ensure_input_main_thread() {
            crate::warn!("Cannot dispatch ArkTS key event: {error}");
            return;
        }
        crate::dispatch_key_input(self, data);
    }

    // ─── Native IME controls (unified editors: HashMap<i64, IME>) ────────────

    pub fn show_keyboard(&self) {
        self.show_keyboard_for(0);
    }

    pub fn show_keyboard_for(&self, window_id: i64) {
        if let Err(error) = self.try_show_keyboard_for(window_id) {
            crate::warn!("Cannot show native keyboard for window {window_id}: {error}");
        }
    }

    /// Attach/show the editor belonging to this window on the N-API main thread.
    pub fn try_show_keyboard_for(&self, window_id: i64) -> Result<()> {
        self.try_attach_ime_for(window_id)?;
        self.with_ime_for(window_id, |ime| ime.show_attached())?
            .map_err(|error| Error::from_reason(error.to_string()))
    }

    /// Attach without opening the soft keyboard. Ownership transfer is serialized
    /// on the UI thread, and a failed detach prevents attachment to another window.
    pub fn try_attach_ime_for(&self, window_id: i64) -> Result<()> {
        self.ensure_input_main_thread()?;
        let previous = self
            .ime_state
            .with(|state| state.attached_window)
            .map_err(|error| Error::from_reason(error.to_string()))?;
        if let Some(previous) = previous.filter(|id| *id != window_id) {
            self.try_detach_ime_for(previous)?;
        }
        self.with_ime_for(window_id, |ime| ime.try_attach())?
            .map_err(|error| Error::from_reason(error.to_string()))?;
        self.ime_state
            .with_mut(|state| state.attached_window = Some(window_id))
            .map_err(|error| Error::from_reason(error.to_string()))?;
        Ok(())
    }

    /// Release native editor focus without destroying its retained configuration.
    pub fn try_detach_ime_for(&self, window_id: i64) -> Result<()> {
        self.ensure_input_main_thread()?;
        let is_attached = self
            .ime_state
            .with(|state| state.attached_window == Some(window_id))
            .map_err(|error| Error::from_reason(error.to_string()))?;
        if is_attached {
            self.with_ime_for(window_id, |ime| ime.try_detach())?
                .map_err(|error| Error::from_reason(error.to_string()))?;
            self.ime_state
                .with_mut(|state| state.attached_window = None)
                .map_err(|error| Error::from_reason(error.to_string()))?;
        }
        Ok(())
    }

    /// Logical editor focus is independent of soft-keyboard visibility.
    pub fn set_text_input_active_for(&self, window_id: i64, active: bool) -> Result<()> {
        self.ensure_input_main_thread()?;
        let component = self
            .with_xcomponent_for(window_id, Clone::clone)
            .ok_or_else(|| {
                Error::from_reason(format!(
                    "Native input surface is not ready for window {window_id}"
                ))
            })?;
        component.native_xcomponent().set_need_soft_keyboard(active)
    }

    /// Retain and apply native editor attributes. Call only on the N-API main thread.
    pub fn configure_ime_for(
        &self,
        window_id: i64,
        enter_key: EnterKey,
        input_type: InputType,
    ) -> Result<()> {
        self.with_ime_for(window_id, |ime| {
            ime.try_update_configuration(enter_key, input_type)
        })?
        .map_err(|error| Error::from_reason(error.to_string()))
    }

    /// Update the native IME cursor using absolute physical screen coordinates.
    pub fn update_ime_cursor_for(&self, window_id: i64, rect: ImeCursorRect) -> Result<()> {
        self.with_ime_for(window_id, |ime| ime.try_update_cursor(rect))?
            .map_err(|error| Error::from_reason(error.to_string()))
    }

    /// Retain text and selection for this window's native editor. Main thread only.
    pub fn update_ime_text_state_for(&self, window_id: i64, state: TextState) -> Result<()> {
        self.with_ime_for(window_id, |ime| ime.try_update_text_state(state))?
            .map_err(|error| Error::from_reason(error.to_string()))
    }

    /// Access a window's native editor on the N-API main thread.
    pub fn with_ime_for<T>(&self, window_id: i64, callback: impl FnOnce(&IME) -> T) -> Result<T> {
        self.ensure_input_main_thread()?;
        let ime = self
            .ime_state
            .with(|state| state.editors.get(&window_id).cloned())
            .map_err(|error| Error::from_reason(error.to_string()))?
            .ok_or_else(|| {
                Error::from_reason(format!("Native IME is not ready for window {window_id}"))
            })?;
        Ok(callback(&ime))
    }

    pub fn hide_keyboard(&self) {
        self.hide_keyboard_for(0);
    }

    pub fn hide_keyboard_for(&self, window_id: i64) {
        if let Err(error) = self.ensure_input_main_thread() {
            crate::warn!("Cannot hide native keyboard for window {window_id}: {error}");
            return;
        }
        let is_attached = self
            .ime_state
            .with(|state| state.attached_window == Some(window_id))
            .unwrap_or(false);
        if !is_attached {
            return;
        }
        match self.with_ime_for(window_id, |ime| ime.try_hide_keyboard()) {
            Ok(Ok(())) => {}
            Ok(Err(error)) => {
                crate::warn!("Cannot hide native keyboard for window {window_id}: {error}")
            }
            Err(error) => {
                crate::warn!("Cannot hide native keyboard for window {window_id}: {error}")
            }
        }
    }
}

#[cfg(test)]
mod tests {
    use super::{OpenHarmonyApp, OpenHarmonyAppInner};
    use crate::{AvoidArea, AvoidAreaType, Rect, TouchInputDelivery};

    #[test]
    fn native_handle_lookup_only_matches_current_surfaces() {
        use ohos_xcomponent_binding::RawWindow;
        let app = OpenHarmonyApp::new();
        let mut storage = [0u8; 2];
        let main = RawWindow::new(std::ptr::from_mut(&mut storage[0]).cast());
        let child = RawWindow::new(std::ptr::from_mut(&mut storage[1]).cast());
        let handle = child.raw_window_handle().unwrap();
        {
            let mut inner = app.inner.write().unwrap();
            inner.claim_render_for(0, "main").unwrap();
            inner.claim_render_for(41, "child").unwrap();
            assert!(inner.activate_surface("main", Some(main), Rect::default()));
        }
        assert_eq!(
            app.window_id_for_handle(main.raw_window_handle().unwrap()),
            Some(0)
        );
        assert_eq!(app.window_id_for_handle(handle), None);
        assert!(app.activate_render_surface("child", Some(child), Rect::default()));
        assert_eq!(app.window_id_for_handle(handle), Some(41));
        assert!(app
            .inner
            .write()
            .unwrap()
            .deactivate_surface_by_owner("child")
            .is_some());
        assert_eq!(app.window_id_for_handle(handle), None);
        assert_eq!(OpenHarmonyApp::new().window_id_for_handle(handle), None);
    }

    #[test]
    fn closing_surface_hides_handle_while_preserving_surface_destroy_event() {
        use crate::Event;
        use ohos_xcomponent_binding::RawWindow;
        use std::sync::{Arc, Mutex};

        let app = OpenHarmonyApp::new();
        let mut storage = [0u8; 2];
        let main = RawWindow::new(std::ptr::from_mut(&mut storage[0]).cast());
        let child = RawWindow::new(std::ptr::from_mut(&mut storage[1]).cast());
        let main_handle = main.raw_window_handle().unwrap();
        let child_handle = child.raw_window_handle().unwrap();

        {
            let mut inner = app.inner.write().unwrap();
            inner.claim_render_for(0, "main").unwrap();
            inner.claim_render_for(41, "child").unwrap();
            assert!(inner.activate_surface("main", Some(main), Rect::default()));
            assert!(inner.activate_surface("child", Some(child), Rect::default()));
        }
        assert_eq!(app.window_id_for_handle(main_handle), Some(0));
        assert_eq!(app.window_id_for_handle(child_handle), Some(41));

        let observed = Arc::new(Mutex::new(Vec::<String>::new()));
        let observed_clone = Arc::clone(&observed);
        let app_clone = app.clone();
        app.run_loop(move |event| match event {
            Event::SubWindowClosed(id) => {
                // Handle must already be hidden inside the synchronous close callback.
                assert_eq!(app_clone.window_id_for_handle(child_handle), None);
                observed_clone.lock().unwrap().push(format!("closed:{id}"));
            }
            Event::SubWindowSurfaceDestroy(id) => {
                observed_clone
                    .lock()
                    .unwrap()
                    .push(format!("sub-surface-destroy:{id}"));
            }
            Event::WindowDestroy { window_id } => {
                assert_eq!(app_clone.window_id_for_handle(main_handle), None);
                observed_clone
                    .lock()
                    .unwrap()
                    .push(format!("window-destroy:{window_id}"));
            }
            Event::SurfaceDestroy => {
                observed_clone
                    .lock()
                    .unwrap()
                    .push("surface-destroy".to_owned());
            }
            _ => {}
        });

        app.dispatch_sub_window_closed(41);
        assert_eq!(app.window_id_for_handle(child_handle), None);
        assert!(app.inner.read().unwrap().surfaces.get(&41).unwrap().closing);
        assert!(app.inner.read().unwrap().surfaces.get(&41).unwrap().active);
        app.release_render("child");

        app.dispatch_window_stage_destroyed(0);
        assert_eq!(app.window_id_for_handle(main_handle), None);
        assert!(app.inner.read().unwrap().surfaces.get(&0).unwrap().closing);
        assert!(app.inner.read().unwrap().surfaces.get(&0).unwrap().active);
        app.release_render("main");

        assert_eq!(
            *observed.lock().unwrap(),
            vec![
                "closed:41",
                "sub-surface-destroy:41",
                "window-destroy:0",
                "surface-destroy",
            ]
        );
    }

    #[test]
    fn frame_delivery_is_per_window_and_defaults_to_continuous() {
        let app = OpenHarmonyApp::default();
        assert_eq!(
            app.frame_input_delivery_for(0),
            crate::FrameInputDelivery::Continuous
        );
        app.set_frame_input_delivery_for(0, crate::FrameInputDelivery::OnDemand)
            .unwrap();
        assert_eq!(
            app.frame_input_delivery_for(0),
            crate::FrameInputDelivery::OnDemand
        );
        assert_eq!(
            app.frame_input_delivery_for(1),
            crate::FrameInputDelivery::Continuous
        );
        app.set_frame_input_delivery_for(1, crate::FrameInputDelivery::OnDemand)
            .unwrap();
        app.set_frame_input_delivery_for(0, crate::FrameInputDelivery::Continuous)
            .unwrap();
        assert_eq!(
            app.frame_input_delivery_for(1),
            crate::FrameInputDelivery::OnDemand
        );
    }

    #[test]
    fn touch_input_delivery_is_frozen_during_main_or_sub_render() {
        let app = OpenHarmonyApp::new();
        assert_eq!(
            app.touch_input_delivery(),
            TouchInputDelivery::RawXComponent
        );
        app.set_touch_input_delivery(TouchInputDelivery::ArkUiGestures)
            .unwrap();
        app.inner
            .write()
            .unwrap()
            .claim_render_for(0, "owner")
            .unwrap();

        assert!(app
            .set_touch_input_delivery(TouchInputDelivery::Both)
            .is_err());
        assert_eq!(
            app.touch_input_delivery(),
            TouchInputDelivery::ArkUiGestures
        );

        let _ = app.inner.write().unwrap().release_render_by_owner("owner");

        // Sub-surface alone must also freeze touch_input_delivery.
        app.inner
            .write()
            .unwrap()
            .claim_render_for(2, "sub-owner")
            .unwrap();
        assert!(app
            .set_touch_input_delivery(TouchInputDelivery::Both)
            .is_err());
        app.inner.write().unwrap().surfaces.remove(&2);

        app.set_touch_input_delivery(TouchInputDelivery::Both)
            .unwrap();
        assert_eq!(app.touch_input_delivery(), TouchInputDelivery::Both);
    }

    #[test]
    fn render_owner_rejects_overlap_and_ignores_stale_surface_callbacks() {
        let mut inner = OpenHarmonyAppInner::new();
        inner.claim_render_for(0, "owner-a").unwrap();
        assert!(inner.claim_render_for(0, "owner-b").is_err());
        assert!(!inner.activate_surface("owner-b", None, Rect::default()));
        assert!(inner.activate_surface("owner-a", None, Rect::default()));
        assert_eq!(inner.release_render_by_owner("owner-b"), None);
        assert_eq!(inner.release_render_by_owner("owner-a"), Some((0, true)));

        inner.claim_render_for(0, "owner-b").unwrap();
        assert!(inner.activate_surface("owner-b", None, Rect::default()));
        assert!(inner.deactivate_surface_by_owner("owner-a").is_none());
        assert_eq!(inner.release_render_by_owner("owner-a"), None);
        assert_eq!(inner.render_window_id("owner-b"), Some(0));
        assert!(inner.frame_owner_is_active("owner-b"));
    }

    #[test]
    fn render_owner_cannot_be_bound_to_multiple_windows() {
        let mut inner = OpenHarmonyAppInner::new();
        inner.claim_render_for(0, "owner-a").unwrap();

        let err = inner.claim_render_for(1, "owner-a").unwrap_err();
        assert_eq!(
            err.reason,
            "Render owner is already bound to another active window"
        );
        assert!(!inner.surfaces.contains_key(&1));

        inner.claim_render_for(1, "owner-b").unwrap();
        assert_eq!(inner.render_window_id("owner-a"), Some(0));
        assert_eq!(inner.render_window_id("owner-b"), Some(1));

        assert_eq!(inner.release_render_by_owner("owner-a"), Some((0, false)));
        assert!(!inner.surfaces.contains_key(&0));
        assert_eq!(inner.render_window_id("owner-a"), None);
        assert_eq!(inner.render_window_id("owner-b"), Some(1));
        assert!(inner.surfaces.contains_key(&1));
    }

    #[test]
    fn surface_recreation_keeps_the_same_render_owner() {
        let mut inner = OpenHarmonyAppInner::new();
        inner.claim_render_for(0, "owner").unwrap();
        assert!(inner.activate_surface("owner", None, Rect::default()));
        assert_eq!(inner.deactivate_surface_by_owner("owner"), Some(0));
        assert_eq!(inner.render_window_id("owner"), Some(0));
        assert!(inner.activate_surface("owner", None, Rect::default()));
        assert_eq!(inner.release_render_by_owner("owner"), Some((0, true)));
    }

    #[test]
    fn releasing_a_component_clears_its_window_scoped_cache() {
        let mut inner = OpenHarmonyAppInner::new();
        inner.claim_render_for(0, "owner").unwrap();
        inner.window_rects.insert(
            0,
            Rect {
                top: 1,
                left: 2,
                width: 3,
                height: 4,
            },
        );
        inner
            .avoid_areas
            .insert((0, AvoidAreaType::Keyboard), AvoidArea::default());

        assert_eq!(inner.release_render_by_owner("owner"), Some((0, false)));
        assert!(!inner.window_rects.contains_key(&0));
        assert!(inner.avoid_areas.is_empty());
    }
}
