use std::{
    cell::{Cell, RefCell},
    collections::HashMap,
    fmt::Debug,
    rc::Rc,
    sync::{
        atomic::{AtomicBool, AtomicI64, Ordering},
        Arc, RwLock,
    },
};

use napi_derive_ohos::napi;
use napi_ohos::{
    bindgen_prelude::{Object, Unknown},
    Env, Error, Result,
};
use ohos_arkui_binding::component::attribute::ArkUIGesture;
use ohos_arkui_binding::gesture::inner_gesture::Gesture;
use ohos_arkui_binding::XComponent;
use ohos_display_binding::{
    default_display_height, default_display_refresh_rate, default_display_scaled_density,
    default_display_width,
};
use ohos_ime_binding::{EnterKey, InputType, Rect as ImeCursorRect, TextState, IME};
use ohos_xcomponent_binding::{KeyEventData, RawWindow};

use crate::{
    bridge::MainThreadBridgeEndpoint, AbilityInitConfiguration, AvoidArea, AvoidAreaType,
    BridgeMainThread, BridgeMainThreadEvent, BridgePlugin, BridgePluginDeclaration,
    BridgePluginRegistry, BridgeRuntime, Configuration, Event, KeyboardInputDelivery,
    MainThreadScheduler, OpenHarmonyWaker, PluginLifecycleEvent, Rect, TouchInputDelivery,
};

static ID: AtomicI64 = AtomicI64::new(0);

#[derive(Clone, Default)]
struct RenderGestures {
    handles: Rc<RefCell<Vec<Gesture>>>,
}

impl RenderGestures {
    fn replace(&self, gestures: Vec<Gesture>) {
        *self.handles.borrow_mut() = gestures;
    }

    fn release(&self, xcomponent: Option<&XComponent>) {
        for gesture in self.handles.borrow_mut().drain(..) {
            if let Some(xcomponent) = xcomponent {
                let _ = xcomponent.remove_gesture(&gesture);
            }
            let _ = gesture.dispose();
        }
    }
}

#[napi(object)]
#[derive(Clone, Debug, Default)]
pub struct AbilityInitContext {
    pub base_path: Option<String>,
    pub pref_path: Option<String>,
    pub preferred_locales: Option<String>,
    pub module_name: Option<String>,
    /// HAP module name (`currentHapModuleInfo.name`, e.g. `entry_desktop`),
    /// distinct from [`Self::module_name`] (which carries the `.so` library name).
    #[napi(js_name = "hapModuleName")]
    pub hap_module_name: Option<String>,
    pub configuration: Option<AbilityInitConfiguration>,
}

impl AbilityInitContext {
    pub fn from_object(context: Option<&Object<'_>>) -> Result<Self> {
        let Some(context) = context else {
            return Ok(Self::default());
        };
        let mut configuration = context
            .get::<Object>("configuration")?
            .map(|raw| AbilityInitConfiguration::from_object(&raw))
            .transpose()?;
        // Cold-start device configuration: `onConfigurationUpdate` only fires on
        // change, so `context.config` can lag live theme/device values on launch.
        // Merge the authoritative native `ResourceManager::configuration()` snapshot.
        if let Some(raw_manager) = context.get::<Unknown>("resourceManager")? {
            if let Ok(manager) =
                ohos_resource_manager_binding::ResourceManager::from_napi_value(raw_manager)
            {
                if let Ok(device) = manager.configuration() {
                    configuration
                        .get_or_insert_with(AbilityInitConfiguration::default)
                        .apply_device_configuration(&device);
                }
            }
        }

        Ok(Self {
            base_path: context.get("basePath")?,
            pref_path: context.get("prefPath")?,
            preferred_locales: context.get("preferredLocales")?,
            module_name: context.get("moduleName")?,
            hap_module_name: context.get("hapModuleName")?,
            configuration,
        })
    }
}

#[derive(Clone)]
pub struct OpenHarmonyAppInner {
    pub(crate) raw_window: Option<RawWindow>,
    pub(crate) xcomponent: Option<XComponent>,
    /// ArkUI system gesture handles attached to the active render XComponent.
    render_gestures: RenderGestures,
    /// Owner token of this native module's one active DefaultXComponent render.
    render_owner: Option<String>,
    touch_input_delivery: TouchInputDelivery,
    frame_input_delivery: HashMap<i64, crate::render::FrameDeliveryState>,
    keyboard_input_delivery: KeyboardInputDelivery,
    surface_active: bool,
    sub_surfaces: HashMap<i64, SubRenderSurface>,

    state: Vec<u8>,
    save_state: bool,
    id: i64,
    pub(crate) configuration: Configuration,
    pub(crate) rect: Rect,
    /// Per-window outer (WM) rect cache keyed by `windowId` (`0` = main window,
    /// `>0` = sub-window or independent `NativeWindowAbility` window).
    pub(crate) window_rects: HashMap<i64, Rect>,
    /// Per-window drawable (content-area) rect in physical px, pushed alongside
    /// the WM rect by `windowRectChange` (`win.getWindowProperties().drawableRect`,
    /// left/top relative to the window origin).
    pub(crate) inner_rects: HashMap<i64, Rect>,
    pub(crate) avoid_areas: HashMap<(i64, AvoidAreaType), AvoidArea>,
    pub(crate) init_context: AbilityInitContext,
    // ─── Session state (migrated from module-level statics, issue #87 major-9) ───
    // These four carried session semantics while living at module scope, which is
    // only correct under a single UIAbility instance. They now ride the app's
    // inner RwLock, so they follow the app instance like every other field.
    /// Latest `want.parameters` JSON from `onNewWant` (drained on take).
    pub(crate) want_parameters: String,
    /// Initial `want.uri` from cold-start `onCreate` (drained on take).
    pub(crate) initial_want_uri: String,
    /// Whether the current launch is an app-continuation restore (peek-only).
    pub(crate) continuation_restore: bool,
    /// Continuation payload JSON from a continuation-restore launch (drained on take).
    pub(crate) continuation_data: String,
    /// Source-side continuation snapshot pre-registered for `onContinue` (peek-only).
    pub(crate) continuation_snapshot: String,
    /// Logical window ID -> native window ID for active `api-15` passive mouse filters.
    #[cfg(feature = "api-15")]
    pub(crate) observed_native_windows: HashMap<i64, i32>,
}

#[derive(Clone)]
struct SubRenderSurface {
    owner: String,
    raw_window: Option<RawWindow>,
    xcomponent: XComponent,
    gestures: RenderGestures,
    rect: Rect,
    active: bool,
}

impl PartialEq for OpenHarmonyAppInner {
    fn eq(&self, other: &Self) -> bool {
        self.id == other.id
    }
}

impl Eq for OpenHarmonyAppInner {}

impl std::hash::Hash for OpenHarmonyAppInner {
    fn hash<H: std::hash::Hasher>(&self, state: &mut H) {
        self.id.hash(state);
    }
}

impl PartialOrd for OpenHarmonyAppInner {
    fn partial_cmp(&self, other: &Self) -> Option<std::cmp::Ordering> {
        Some(self.cmp(other))
    }
}

impl Ord for OpenHarmonyAppInner {
    fn cmp(&self, other: &Self) -> std::cmp::Ordering {
        self.id.cmp(&other.id)
    }
}

impl Debug for OpenHarmonyAppInner {
    fn fmt(&self, f: &mut std::fmt::Formatter<'_>) -> std::fmt::Result {
        f.debug_struct("OpenHarmonyApp")
            .field("id", &self.id)
            .finish()
    }
}

impl Default for OpenHarmonyAppInner {
    fn default() -> Self {
        Self::new()
    }
}

impl OpenHarmonyAppInner {
    pub fn new() -> Self {
        let id = ID.fetch_add(1, std::sync::atomic::Ordering::SeqCst);
        OpenHarmonyAppInner {
            raw_window: None,
            xcomponent: None,
            render_gestures: RenderGestures::default(),
            render_owner: None,
            touch_input_delivery: TouchInputDelivery::default(),
            frame_input_delivery: HashMap::new(),
            keyboard_input_delivery: KeyboardInputDelivery::default(),
            surface_active: false,
            sub_surfaces: HashMap::new(),
            state: vec![],
            save_state: false,
            id,
            configuration: Default::default(),
            rect: Default::default(),
            window_rects: HashMap::new(),
            inner_rects: HashMap::new(),
            avoid_areas: HashMap::new(),
            init_context: AbilityInitContext::default(),
            want_parameters: String::new(),
            initial_want_uri: String::new(),
            continuation_restore: false,
            continuation_data: String::new(),
            continuation_snapshot: String::new(),
            #[cfg(feature = "api-15")]
            observed_native_windows: HashMap::new(),
        }
    }

    /// load current app state
    ///
    /// Returns `None` until `save()` has been called at least once in this
    /// process (peek-only: repeated loads return the same bytes; nothing is
    /// drained).
    pub fn load(&self) -> Option<Vec<u8>> {
        if self.save_state {
            Some(self.state.clone())
        } else {
            None
        }
    }

    /// save current app state
    pub fn save(&mut self, state: Vec<u8>) {
        self.state = state;
        // Make save/load symmetric (issue #87 major-3): without this, load()
        // gates on a save_state that is never set and always returns None —
        // the write side (ArkTS onSaveState → Event::SaveState → app.save)
        // was live while the read side silently produced nothing.
        self.save_state = true;
    }

    pub fn create_waker(&self) -> OpenHarmonyWaker {
        // Read `WAKER` live at `wake()` time, not here. See `waker.rs` for the
        // snapshot-timing rationale: `WAKER` is populated by `create_lifecycle_handle`,
        // which runs after the embedding runtime's entry that constructs the event-loop proxy.
        OpenHarmonyWaker::new()
    }

    pub fn config(&self) -> Configuration {
        self.configuration.clone()
    }

    pub fn set_frame_rate(&self, min: i32, max: i32, expected: i32) {
        if let Some(xcomponent) = self.xcomponent.as_ref() {
            // Callable from embedding apps; a failure here must not abort the
            // process (issue #87 minor-2 — this used to .expect).
            if let Err(e) = xcomponent
                .native_xcomponent()
                .set_frame_rate(min, max, expected)
            {
                crate::warn!("set_frame_rate({min}, {max}, {expected}) failed: {e:?}");
            }
        }
    }

    fn claim_render_owner(&mut self, owner: &str) -> Result<()> {
        if self.render_owner.is_some() {
            return Err(Error::from_reason(
                "This native module already has an active DefaultXComponent render owner",
            ));
        }
        self.render_owner = Some(owner.to_owned());
        self.surface_active = false;
        Ok(())
    }

    pub(crate) fn frame_owner_is_active(&self, owner: &str) -> bool {
        if self.owns_render(owner) {
            self.surface_active
        } else {
            self.sub_surfaces
                .values()
                .any(|surface| surface.owner == owner && surface.active)
        }
    }

    fn owns_render(&self, owner: &str) -> bool {
        self.render_owner.as_deref() == Some(owner)
    }

    fn activate_surface(&mut self, owner: &str, raw_window: Option<RawWindow>, rect: Rect) -> bool {
        if !self.owns_render(owner) || self.surface_active {
            return false;
        }
        self.raw_window = raw_window;
        self.rect = rect;
        self.surface_active = true;
        true
    }

    fn update_surface_rect(&mut self, owner: &str, rect: Rect) -> bool {
        if !self.owns_render(owner) || !self.surface_active {
            return false;
        }
        self.rect = rect;
        true
    }

    fn deactivate_surface(&mut self, owner: &str) -> bool {
        if !self.owns_render(owner) || !self.surface_active {
            return false;
        }
        self.raw_window = None;
        self.rect = Rect::default();
        self.surface_active = false;
        self.frame_input_delivery.entry(0).or_default().invalidate();
        true
    }

    fn release_render_owner(&mut self, owner: &str) -> Option<bool> {
        if !self.owns_render(owner) {
            return None;
        }
        let surface_was_active = self.surface_active;
        self.render_gestures.release(self.xcomponent.as_ref());
        if let Some(xcomponent) = self.xcomponent.as_ref() {
            xcomponent.native_xcomponent().unregister_callbacks();
        }
        self.render_owner = None;
        self.frame_input_delivery.entry(0).or_default().invalidate();
        self.surface_active = false;
        self.raw_window = None;
        self.xcomponent = None;
        self.rect = Rect::default();
        // Clear only the main-window (key 0) rect: release_render_owner tears down the
        // main window's DefaultXComponent render surface. Sub-window rects (key >0) are
        // owned by their own Float sub-window lifetimes and cleared via separate paths.
        // NOTE: deactivate_surface intentionally does NOT reset window_rects — that
        // preserves the asymmetric semantics (only full release clears the rect cache).
        self.window_rects.remove(&0);
        self.inner_rects.remove(&0);
        self.avoid_areas.retain(|(window_id, _), _| *window_id != 0);
        Some(surface_was_active)
    }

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
    ///
    /// When `drawable` is `None` (unreadable or omitted by an older HAR host),
    /// `window_rects` is still updated. If a previous drawable snapshot exists
    /// and the outer dimensions changed, the cached drawable size is adjusted
    /// by the last observed chrome inset (`prev_outer - prev_drawable`) — or
    /// dropped if the new outer rect is smaller than that chrome — so
    /// [`Self::inner_rect_for`] can never report an inner area larger than the
    /// outer window.
    pub fn set_window_rects(&mut self, window_id: i64, outer: Rect, drawable: Option<Rect>) {
        let prev_outer = self.window_rects.insert(window_id, outer);
        match drawable {
            Some(rect) => {
                self.inner_rects.insert(window_id, rect);
            }
            None => {
                if let (Some(prev_outer), Some(prev_drawable)) =
                    (prev_outer, self.inner_rects.get(&window_id).copied())
                {
                    if prev_outer.width != outer.width || prev_outer.height != outer.height {
                        let chrome_w = prev_outer.width - prev_drawable.width;
                        let chrome_h = prev_outer.height - prev_drawable.height;
                        if chrome_w >= 0
                            && chrome_h >= 0
                            && outer.width > chrome_w
                            && outer.height > chrome_h
                        {
                            self.inner_rects.insert(
                                window_id,
                                Rect {
                                    left: prev_drawable.left,
                                    top: prev_drawable.top,
                                    width: outer.width - chrome_w,
                                    height: outer.height - chrome_h,
                                },
                            );
                        } else {
                            self.inner_rects.remove(&window_id);
                        }
                    }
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

    pub(crate) fn clear_window_caches(&mut self, window_id: i64) {
        if window_id > 0 {
            self.window_rects.remove(&window_id);
            self.inner_rects.remove(&window_id);
            self.avoid_areas.retain(|(id, _), _| *id != window_id);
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

    pub fn avoid_areas(&self) -> HashMap<AvoidAreaType, AvoidArea> {
        self.avoid_areas
            .iter()
            .filter_map(|(&(window_id, kind), &area)| (window_id == 0).then_some((kind, area)))
            .collect()
    }

    pub fn native_window(&self) -> Option<RawWindow> {
        self.raw_window
    }

    pub fn native_window_for(&self, window_id: i64) -> Option<RawWindow> {
        if window_id == 0 {
            self.raw_window
        } else {
            self.sub_surfaces
                .get(&window_id)
                .and_then(|surface| surface.raw_window)
        }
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
    ///
    /// This is the real screen size — as opposed to `content_rect()`/`window_rect_for()`,
    /// which return the *window's own* rect. Consumers that need the screen size
    /// (e.g. the windowing backend's `MonitorHandle::size()` for window centering) must use this,
    /// otherwise computations like positioner `Center` collapse to ~(0,0) because
    /// the window rect is smaller than itself.
    pub fn display_size(&self) -> (u32, u32) {
        (self.display_width(), self.display_height())
    }

    /// Default display refresh rate (Hz) from OHOS DisplayManager.
    /// See openspec ohos-monitor-real-values.
    pub fn refresh_rate(&self) -> u32 {
        default_display_refresh_rate().unwrap_or_else(|e| {
            crate::warn!("default_display_refresh_rate() failed: {e:?}");
            0
        })
    }

    /// Default display physical width (px) from OHOS DisplayManager.
    /// Returns 0 if the query fails (callers should fall back to content_rect).
    pub fn display_width(&self) -> u32 {
        default_display_width()
            .unwrap_or_else(|e| {
                crate::warn!("default_display_width() failed: {e:?}");
                0
            })
            .max(0) as u32
    }

    /// Default display physical height (px) from OHOS DisplayManager.
    /// Returns 0 if the query fails (callers should fall back to content_rect).
    pub fn display_height(&self) -> u32 {
        default_display_height()
            .unwrap_or_else(|e| {
                crate::warn!("default_display_height() failed: {e:?}");
                0
            })
            .max(0) as u32
    }

    pub fn init_context(&self) -> AbilityInitContext {
        self.init_context.clone()
    }

    pub fn set_init_context(&mut self, context: AbilityInitContext) {
        self.init_context = context;
    }

    // ─── Session-state accessors (issue #87 major-9; migrated from module statics) ───

    pub(crate) fn store_want_parameters(&mut self, json: &str) {
        self.want_parameters = json.to_string();
    }

    pub(crate) fn take_want_parameters(&mut self) -> String {
        std::mem::take(&mut self.want_parameters)
    }

    pub(crate) fn store_initial_want_uri(&mut self, uri: &str) {
        self.initial_want_uri = uri.to_string();
    }

    pub(crate) fn take_initial_want_uri(&mut self) -> String {
        std::mem::take(&mut self.initial_want_uri)
    }

    /// `is_continuation == true` writes both the flag and the payload (passed
    /// through verbatim — the wantParam schema is an application-level contract).
    /// `is_continuation == false` clears both: a plain relaunch must not observe
    /// the previous session's continuation payload.
    pub(crate) fn store_continuation(&mut self, is_continuation: bool, parameters_json: &str) {
        self.continuation_restore = is_continuation;
        self.continuation_data = if is_continuation {
            parameters_json.to_string()
        } else {
            String::new()
        };
    }

    pub(crate) fn is_continuation_restore(&self) -> bool {
        self.continuation_restore
    }

    pub(crate) fn take_continuation_data(&mut self) -> String {
        std::mem::take(&mut self.continuation_data)
    }

    pub(crate) fn set_continue_snapshot(&mut self, snapshot: &str) {
        self.continuation_snapshot = snapshot.to_string();
    }

    pub(crate) fn continue_snapshot(&self) -> String {
        self.continuation_snapshot.clone()
    }
}

#[cfg(feature = "api-15")]
impl Drop for OpenHarmonyAppInner {
    fn drop(&mut self) {
        self.clear_all_window_mouse_observers();
    }
}

type EventLoop = Arc<RefCell<Option<Box<dyn FnMut(Event)>>>>;
type PostInputQueue = Arc<RefCell<Vec<Box<dyn FnOnce()>>>>;
type BackPressInterceptor = Arc<RefCell<Option<Box<dyn FnMut() -> bool>>>>;

/// Transport endpoints owned by one NativeAbility/module session. This lifetime is deliberately
/// independent from the module's optional DefaultXComponent render surface.
struct ActiveBridgeSession {
    owner: String,
    runtime: BridgeRuntime,
    main_thread_endpoint: MainThreadBridgeEndpoint,
}

#[derive(Clone)]
pub struct OpenHarmonyApp {
    pub(crate) inner: Arc<RwLock<OpenHarmonyAppInner>>,
    pub(crate) event_loop: EventLoop,
    pub(crate) event_loop_installed: Arc<AtomicBool>,
    post_input: PostInputQueue,
    pub(crate) input_queue: Arc<crate::input::queue::InputQueue<crate::InputEvent>>,
    pub(crate) waker: Arc<RwLock<Option<Arc<crate::waker::InputWake>>>>,
    pub(crate) ime_sources: Arc<RefCell<HashMap<i64, crate::input::ImeCallbackSource>>>,
    pub(crate) back_press_interceptor: BackPressInterceptor,
    pub(crate) ime: Arc<RefCell<Option<IME>>>,
    pub(crate) sub_ime: Arc<RefCell<HashMap<i64, IME>>>,
    bridge_session: Arc<RwLock<Option<ActiveBridgeSession>>>,
    bridge_plugins: Arc<BridgePluginRegistry>,
    pub(crate) cursor_tracker: Arc<crate::cursor::CursorTracker>,
    pub(crate) window_geometry: crate::WindowGeometryCache,
    #[cfg(feature = "window")]
    pub(crate) window_creation: Arc<crate::window::WindowCreationRegistry>,
    pub(crate) attached_ime: Arc<Cell<Option<i64>>>,
}

impl Debug for OpenHarmonyApp {
    fn fmt(&self, f: &mut std::fmt::Formatter<'_>) -> std::fmt::Result {
        f.debug_struct("OpenHarmonyApp")
            .field("id", &self.inner.read().unwrap().id)
            .finish()
    }
}

impl PartialEq for OpenHarmonyApp {
    fn eq(&self, other: &Self) -> bool {
        Arc::ptr_eq(&self.inner, &other.inner)
    }
}

impl Eq for OpenHarmonyApp {}

impl std::hash::Hash for OpenHarmonyApp {
    fn hash<H: std::hash::Hasher>(&self, state: &mut H) {
        Arc::as_ptr(&self.inner).hash(state);
    }
}

impl PartialOrd for OpenHarmonyApp {
    fn partial_cmp(&self, other: &Self) -> Option<std::cmp::Ordering> {
        Some(self.cmp(other))
    }
}

impl Ord for OpenHarmonyApp {
    fn cmp(&self, other: &Self) -> std::cmp::Ordering {
        let self_id = self.inner.read().unwrap().id;
        let other_id = other.inner.read().unwrap().id;
        self_id.cmp(&other_id)
    }
}

impl OpenHarmonyApp {
    pub fn new() -> Self {
        Self {
            #[allow(clippy::arc_with_non_send_sync)]
            inner: Arc::new(RwLock::new(OpenHarmonyAppInner::new())),
            #[allow(clippy::arc_with_non_send_sync)]
            event_loop: Arc::new(RefCell::new(None)),
            event_loop_installed: Arc::new(AtomicBool::new(false)),
            // Native drag can reenter XComponent input synchronously. Run it
            // only after the current event-loop handler releases its borrow.
            #[allow(clippy::arc_with_non_send_sync)]
            post_input: Arc::new(RefCell::new(Vec::new())),
            input_queue: Arc::default(),
            waker: Arc::new(RwLock::new(None)),
            ime_sources: Arc::default(),
            #[allow(clippy::arc_with_non_send_sync)]
            back_press_interceptor: Arc::new(RefCell::new(None)),
            #[allow(clippy::arc_with_non_send_sync)]
            ime: Arc::new(RefCell::new(None)),
            // IME access stays on the UI thread; app clones share its ownership.
            #[allow(clippy::arc_with_non_send_sync)]
            sub_ime: Arc::new(RefCell::new(HashMap::new())),
            bridge_session: Arc::new(RwLock::new(None)),
            bridge_plugins: Arc::new(BridgePluginRegistry::default()),
            cursor_tracker: Arc::new(crate::cursor::CursorTracker::new()),
            window_geometry: crate::WindowGeometryCache::new(),
            #[cfg(feature = "window")]
            window_creation: Arc::new(crate::window::WindowCreationRegistry::new()),
            #[allow(clippy::arc_with_non_send_sync)]
            attached_ime: Arc::new(Cell::new(None)),
        }
    }

    /// Runs native actions after the current input handler or on the next queued wake.
    /// This queue is only accessed on the N-API UI thread.
    pub fn queue_after_input(&self, action: impl FnOnce() + 'static) {
        self.post_input.borrow_mut().push(Box::new(action));
        self.create_waker().wake();
    }

    pub(crate) fn drain_after_input(&self) {
        let actions = std::mem::take(&mut *self.post_input.borrow_mut());
        for action in actions {
            action();
        }
    }

    pub fn save(&self, state: Vec<u8>) {
        self.inner.write().unwrap().save(state);
    }

    pub fn load(&self) -> Option<Vec<u8>> {
        self.inner.read().unwrap().load()
    }

    pub fn set_frame_rate(&self, min: i32, max: i32, expected: i32) {
        self.inner
            .read()
            .unwrap()
            .set_frame_rate(min, max, expected);
    }

    #[doc(hidden)]
    pub fn set_init_context(&self, context: AbilityInitContext) {
        // Seed `inner.configuration` synchronously during cold-start `module.init`, before the
        // user `#[ability]` entrypoint runs and registers its event loop (`app.config()` must
        // already observe the real `color_mode`, `language`, `display_id`, etc. during window /
        // event-loop creation). On subsequent Ability sessions in the same process (`event_loop`
        // already installed), leave `inner.configuration` untouched here so the post-`AbilityCreate`
        // `onConfigurationUpdated` callback can diff against the previous session's configuration
        // and emit `Event::ConfigChanged` while the bridge session is active.
        let seed_configuration = self.event_loop.borrow().is_none();
        let mut inner = self.inner.write().unwrap();
        if seed_configuration {
            if let Some(configuration) = &context.configuration {
                inner.configuration = configuration.apply_to(&inner.configuration);
            }
        }
        inner.set_init_context(context);
    }

    pub fn init_context(&self) -> AbilityInitContext {
        self.inner.read().unwrap().init_context()
    }

    /// Applies the merged init-context configuration onto the cached app
    /// configuration on a same-process Ability rebuild, returning the updated
    /// snapshot when it changed.
    pub(crate) fn apply_init_context_configuration(&self) -> Option<Configuration> {
        let update = self.init_context().configuration?;
        let mut inner = self.inner.write().ok()?;
        let next = update.apply_to(&inner.configuration);
        if inner.configuration == next {
            return None;
        }
        inner.configuration = next.clone();
        Some(next)
    }

    pub fn module_name(&self) -> Option<String> {
        self.init_context().module_name
    }

    /// HAP module name (e.g. `entry_desktop`), distinct from the `.so` library
    /// name returned by [`Self::module_name`].
    pub fn hap_module_name(&self) -> Option<String> {
        self.init_context().hap_module_name
    }

    pub fn base_path(&self) -> Option<String> {
        self.init_context().base_path
    }

    pub fn pref_path(&self) -> Option<String> {
        self.init_context().pref_path
    }

    pub fn preferred_locales(&self) -> Option<String> {
        self.init_context().preferred_locales
    }

    // ─── Session-state facades (issue #87 major-9) ───
    // Mirror the old module-static free functions (lock-poisoning degrades to a
    // default instead of unwinding; the NAPI/lifecycle writers call these from
    // inside already-tolerant callback contexts).

    /// Stores the latest `want.parameters` JSON from `onNewWant`.
    pub fn store_want_parameters(&self, json: &str) {
        if let Ok(mut inner) = self.inner.write() {
            inner.store_want_parameters(json);
        }
    }

    /// Takes the latest `want.parameters` JSON (draining the stored value).
    /// Consumed by the `plugin-deep-link` facade (`DeepLinkClient`).
    pub fn take_want_parameters(&self) -> String {
        self.inner
            .write()
            .ok()
            .map(|mut inner| inner.take_want_parameters())
            .unwrap_or_default()
    }

    /// Stores the initial `want.uri` from `onCreate` (cold start).
    pub fn store_initial_want_uri(&self, uri: &str) {
        if let Ok(mut inner) = self.inner.write() {
            inner.store_initial_want_uri(uri);
        }
    }

    /// Takes the initial `want.uri` from `onCreate` (draining the stored value).
    /// Consumed by the `plugin-deep-link` facade to surface the cold-start deep link.
    pub fn take_initial_want_uri(&self) -> String {
        self.inner
            .write()
            .ok()
            .map(|mut inner| inner.take_initial_want_uri())
            .unwrap_or_default()
    }

    /// Stores the continuation signal from a lifecycle callback
    /// (see `OpenHarmonyAppInner::store_continuation` for the clear-on-false contract).
    pub fn store_continuation(&self, is_continuation: bool, parameters_json: &str) {
        if let Ok(mut inner) = self.inner.write() {
            inner.store_continuation(is_continuation, parameters_json);
        }
    }

    /// Returns whether the current launch is an app-continuation restore.
    /// Peek-only. Consumed by the `plugin-continuation` facade (`ContinuationClient`).
    pub fn is_continuation_restore(&self) -> bool {
        self.inner
            .read()
            .ok()
            .map(|inner| inner.is_continuation_restore())
            .unwrap_or(false)
    }

    /// Takes the continuation payload JSON (draining the stored value).
    /// Consumed by the `plugin-continuation` facade (`ContinuationClient`).
    pub fn take_continuation_data(&self) -> String {
        self.inner
            .write()
            .ok()
            .map(|mut inner| inner.take_continuation_data())
            .unwrap_or_default()
    }

    /// Pre-registers the source-side continuation snapshot (overwrite semantics).
    /// Passing `""` clears the snapshot (`onContinue` then refuses with `MISMATCH`).
    pub fn set_continue_snapshot(&self, snapshot: &str) {
        if let Ok(mut inner) = self.inner.write() {
            inner.set_continue_snapshot(snapshot);
        }
    }

    /// Reads the source-side continuation snapshot without consuming it (peek-only).
    pub fn continue_snapshot(&self) -> String {
        self.inner
            .read()
            .ok()
            .map(|inner| inner.continue_snapshot())
            .unwrap_or_default()
    }

    /// Chooses continuous display callbacks or external, on-demand frame scheduling.
    /// Active render changes must be made on the N-API/UI thread. No input callbacks are removed.
    pub fn set_frame_input_delivery_for(
        &self,
        window_id: i64,
        delivery: crate::FrameInputDelivery,
    ) -> Result<()> {
        // Repeated frame scheduling needs neither the session lock nor a write lock.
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
        let target = {
            // Keep the session -> render lock order used by bridge callbacks.
            let session = self
                .bridge_session
                .read()
                .map_err(|_| Error::from_reason("Failed to read native module bridge session"))?;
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
            let target = if window_id == 0 {
                inner
                    .xcomponent
                    .as_ref()
                    .zip(inner.render_owner.as_ref())
                    .filter(|_| inner.surface_active)
                    .map(|(node, owner)| (node.native_xcomponent(), owner.clone()))
            } else {
                inner
                    .sub_surfaces
                    .get(&window_id)
                    .filter(|surface| surface.active)
                    .map(|surface| {
                        (
                            surface.xcomponent.native_xcomponent(),
                            surface.owner.clone(),
                        )
                    })
            };
            if target.is_some()
                && !session
                    .as_ref()
                    .is_some_and(|session| session.runtime.is_main_thread())
            {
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
            target
        };
        if let Some((native, owner)) = target {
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
    /// Delivery is frozen for an active render so one physical pointer sequence cannot switch
    /// representations between its start and end events.
    pub fn set_touch_input_delivery(&self, delivery: TouchInputDelivery) -> Result<()> {
        let mut inner = self
            .inner
            .write()
            .map_err(|_| Error::from_reason("Failed to configure touch input delivery"))?;
        if inner.render_owner.is_some() {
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
        if inner.render_owner.is_some() || !inner.sub_surfaces.is_empty() {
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
            let session = session.as_ref().ok_or_else(|| {
                Error::from_reason(
                    "A DefaultXComponent cannot render outside an active NativeAbility module session",
                )
            })?;
            if !session.runtime.is_main_thread() {
                return Err(Error::from_reason(
                    "A DefaultXComponent must render on the N-API/UI thread",
                ));
            }
        }
        let mut inner = self
            .inner
            .write()
            .map_err(|_| Error::from_reason("Failed to claim native render owner"))?;
        if window_id == 0 {
            inner.claim_render_owner(owner)?;
            inner.xcomponent = Some(xcomponent);
        } else {
            if inner.sub_surfaces.contains_key(&window_id) {
                return Err(Error::from_reason(
                    "Window already has an active XComponent render",
                ));
            }
            inner.sub_surfaces.insert(
                window_id,
                SubRenderSurface {
                    owner: owner.to_owned(),
                    raw_window: None,
                    xcomponent,
                    gestures: RenderGestures::default(),
                    rect: Rect::default(),
                    active: false,
                },
            );
        }
        Ok(inner.touch_input_delivery)
    }

    pub(crate) fn set_render_gestures(&self, owner: &str, gestures: Vec<Gesture>) -> Result<()> {
        let inner = self
            .inner
            .write()
            .map_err(|_| Error::from_reason("Failed to store native render gestures"))?;
        if inner.owns_render(owner) {
            inner.render_gestures.replace(gestures);
        } else if let Some(surface) = inner.sub_surfaces.values().find(|s| s.owner == owner) {
            surface.gestures.replace(gestures);
        } else {
            return Err(Error::from_reason(
                "Cannot attach gestures to a stale render owner",
            ));
        }
        Ok(())
    }

    pub(crate) fn activate_render_surface(
        &self,
        owner: &str,
        raw_window: Option<RawWindow>,
        rect: Rect,
    ) -> bool {
        self.inner
            .write()
            .map(|mut inner| {
                if inner.owns_render(owner) {
                    inner.activate_surface(owner, raw_window, rect)
                } else if let Some(surface) =
                    inner.sub_surfaces.values_mut().find(|s| s.owner == owner)
                {
                    if surface.active {
                        return false;
                    }
                    surface.raw_window = raw_window;
                    surface.rect = rect;
                    surface.active = true;
                    true
                } else {
                    false
                }
            })
            .unwrap_or(false)
    }

    pub(crate) fn update_render_surface_rect(&self, owner: &str, rect: Rect) -> bool {
        self.inner
            .write()
            .map(|mut inner| {
                if inner.owns_render(owner) {
                    inner.update_surface_rect(owner, rect)
                } else if let Some(surface) =
                    inner.sub_surfaces.values_mut().find(|s| s.owner == owner)
                {
                    if !surface.active {
                        return false;
                    }
                    surface.rect = rect;
                    true
                } else {
                    false
                }
            })
            .unwrap_or(false)
    }

    pub(crate) fn is_render_surface_active(&self, owner: &str) -> bool {
        self.inner
            .read()
            .map(|inner| {
                (inner.owns_render(owner) && inner.surface_active)
                    || inner
                        .sub_surfaces
                        .values()
                        .any(|s| s.owner == owner && s.active)
            })
            .unwrap_or(false)
    }

    pub(crate) fn render_window_id(&self, owner: &str) -> Option<i64> {
        self.inner.read().ok().and_then(|inner| {
            if inner.owns_render(owner) {
                Some(0)
            } else {
                inner
                    .sub_surfaces
                    .iter()
                    .find_map(|(id, surface)| (surface.owner == owner).then_some(*id))
            }
        })
    }

    /// Owner of the primary DefaultXComponent render surface, when one has
    /// rendered. The ArkTS key-forward path uses it to find the input-queue
    /// lifetime it must enqueue under.
    pub(crate) fn main_render_owner(&self) -> Option<String> {
        self.inner
            .read()
            .ok()
            .and_then(|inner| inner.render_owner.clone())
    }

    pub(crate) fn deactivate_render_surface(&self, owner: &str) -> bool {
        let window_id = self.render_window_id(owner);
        let deactivated = self
            .inner
            .write()
            .map(|mut inner| {
                if inner.owns_render(owner) {
                    inner.deactivate_surface(owner)
                } else if let Some(surface) =
                    inner.sub_surfaces.values_mut().find(|s| s.owner == owner)
                {
                    let active = surface.active;
                    surface.active = false;
                    surface.raw_window = None;
                    surface.rect = Rect::default();
                    active
                } else {
                    false
                }
            })
            .unwrap_or(false);
        if deactivated {
            if let Some(window_id) = window_id {
                if let Ok(mut inner) = self.inner.write() {
                    inner
                        .frame_input_delivery
                        .entry(window_id)
                        .or_default()
                        .invalidate();
                }
            }
            if let Some(window_id) = window_id {
                self.retire_render_input(owner, window_id);
            }
        }
        deactivated
    }

    /// Releases one generated `#[ability]` render. A stale owner is ignored, so delayed cleanup
    /// from an old DefaultXComponent cannot clear a replacement component's native state.
    #[doc(hidden)]
    pub fn release_render(&self, owner: &str) {
        let released = self.inner.write().ok().and_then(|mut inner| {
            if inner.owns_render(owner) {
                inner.release_render_owner(owner).map(|active| (0, active))
            } else {
                let id = inner
                    .sub_surfaces
                    .iter()
                    .find_map(|(id, surface)| (surface.owner == owner).then_some(*id))?;
                let surface = inner.sub_surfaces.remove(&id)?;
                surface.gestures.release(Some(&surface.xcomponent));
                surface
                    .xcomponent
                    .native_xcomponent()
                    .unregister_callbacks();
                inner.window_rects.remove(&id);
                inner.inner_rects.remove(&id);
                inner
                    .avoid_areas
                    .retain(|(window_id, _), _| *window_id != id);
                inner.frame_input_delivery.remove(&id);
                Some((id, surface.active))
            }
        });
        let Some((window_id, surface_was_active)) = released else {
            return;
        };
        self.retire_render_input(owner, window_id);
        if surface_was_active {
            if window_id == 0 {
                self.dispatch_surface_destroy();
            } else if let Some(ref mut handler) = *self.event_loop.borrow_mut() {
                handler(Event::SubWindowSurfaceDestroy(window_id));
            }
        }
    }

    pub(crate) fn dispatch_surface_destroy(&self) {
        if let Some(ref mut handler) = *self.event_loop.borrow_mut() {
            handler(Event::SurfaceDestroy);
        }
    }

    pub(crate) fn clear_window_caches(&self, window_id: i64) {
        if window_id > 0 {
            self.window_geometry.remove_window(window_id);
        }
        if let Ok(mut inner) = self.inner.write() {
            inner.clear_window_caches(window_id);
        }
    }

    pub(crate) fn observe_window_mouse(&self, window_id: i64, native_window_id: i32) -> bool {
        if native_window_id > 0 {
            self.window_geometry
                .bind_real_window_id(window_id, native_window_id);
        }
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

    fn dispatch_or_defer_event(&self, event: Event<'static>) {
        if let Ok(mut handler) = self.event_loop.try_borrow_mut() {
            if let Some(handler) = handler.as_mut() {
                handler(event);
            }
        } else {
            let app = self.clone();
            self.queue_after_input(move || app.dispatch_or_defer_event(event));
        }
    }

    pub(crate) fn dispatch_window_close_requested(&self, window_id: i64) {
        self.dispatch_or_defer_event(Event::WindowCloseRequested { window_id });
    }

    pub(crate) fn dispatch_window_status_changed(&self, window_id: i64, status: i32) {
        self.dispatch_or_defer_event(Event::WindowStatusChanged { window_id, status });
    }

    #[doc(hidden)]
    pub fn dispatch_sub_window_closed(&self, window_id: i64) {
        self.clear_window_caches(window_id);
        self.dispatch_or_defer_event(Event::SubWindowClosed(window_id));
    }

    /// Returns the generic ArkTS bridge for this native module.
    ///
    /// The runtime is initialized with the NativeAbility/module session, before any
    /// DefaultXComponent is required. Calls can be made from a worker thread; they are always
    /// marshalled back to ArkTS through a ThreadsafeFunction. Individual plugins still enforce
    /// their declared Ability, WindowStage, or UIContext readiness.
    pub fn bridge(&self) -> Result<BridgeRuntime> {
        self.bridge_session
            .read()
            .map_err(|_| Error::from_reason("Failed to read bridge runtime"))?
            .as_ref()
            .map(|session| session.runtime.clone())
            .ok_or_else(|| {
                Error::from_reason(
                    "Bridge runtime is not ready. Call it during an active NativeAbility session.",
                )
            })
    }

    /// Schedules a Rust closure onto the ArkTS/N-API main thread.
    ///
    /// UI and ArkTS work should normally use [`Self::bridge`]'s typed plugin calls. This helper
    /// is for a small Rust-side state transition that must observe main-thread affinity.
    pub fn main_thread(&self) -> Result<MainThreadScheduler> {
        Ok(self.bridge()?.main_thread())
    }

    /// Runs a synchronous bridge call while the caller owns the current N-API main-thread `Env`.
    ///
    /// A `BridgeMainThread` cannot be cloned or sent to a worker. In particular,
    /// `MainThreadScheduler::run` does not provide this capability because it does not carry a
    /// scoped N-API environment.
    pub fn with_main_thread_bridge<T>(
        &self,
        env: &Env,
        operation: impl FnOnce(BridgeMainThread<'_>) -> Result<T>,
    ) -> Result<T> {
        let bridge = self
            .bridge_session
            .read()
            .map_err(|_| Error::from_reason("Failed to read main-thread bridge"))?;
        let endpoint = bridge
            .as_ref()
            .map(|session| &session.main_thread_endpoint)
            .ok_or_else(|| {
                Error::from_reason(
                "Synchronous bridge is not ready. Call it during an active NativeAbility session.",
            )
            })?;
        operation(BridgeMainThread::new(env, endpoint))
    }

    /// Registers a Rust facade for ArkTS-originated events and lifecycle notifications.
    ///
    /// Register during the `#[ability]` initializer, before UI rendering starts. Registration is
    /// keyed by `BridgePlugin::ID`, so duplicate contracts fail deterministically.
    pub fn register_plugin<P>(&self, plugin: P) -> Result<()>
    where
        P: BridgePlugin,
    {
        self.bridge_plugins.register(plugin)
    }

    /// Returns the concrete Rust plugin instance registered for this native module.
    pub fn registered_plugin<P>(&self) -> Result<Option<Arc<P>>>
    where
        P: BridgePlugin,
    {
        self.bridge_plugins.registered::<P>()
    }

    /// Structural plugin contracts configured by this native module. Used by generated startup
    /// code so ArkTS can select matching factories without exposing module routing to plugins or
    /// application registration.
    #[doc(hidden)]
    pub fn bridge_plugin_declarations(&self) -> Result<Vec<BridgePluginDeclaration>> {
        self.bridge_plugins.declarations()
    }

    #[doc(hidden)]
    pub fn dispatch_bridge_main_thread_event<'env>(
        &self,
        event: BridgeMainThreadEvent<'env>,
    ) -> Result<napi_ohos::bindgen_prelude::Unknown<'env>> {
        self.bridge_plugins.dispatch_main_thread_event(event)
    }

    #[doc(hidden)]
    pub fn dispatch_plugin_lifecycle(&self, event: PluginLifecycleEvent) -> Result<()> {
        self.bridge_plugins.dispatch_lifecycle(event)
    }

    pub(crate) fn begin_bridge_session(
        &self,
        owner: &str,
        runtime: BridgeRuntime,
        main_thread_endpoint: MainThreadBridgeEndpoint,
        #[cfg(feature = "window")] create_sub_window_tsfn: Option<
            crate::window::CreateSubWindowTsfn,
        >,
    ) -> Result<()> {
        if owner.is_empty() {
            return Err(Error::from_reason("Bridge session owner must not be empty"));
        }
        let mut session = self
            .bridge_session
            .write()
            .map_err(|_| Error::from_reason("Failed to claim bridge session"))?;
        if session.is_some() {
            return Err(Error::from_reason(
                "This native module already belongs to an active NativeAbility bridge session",
            ));
        }
        #[cfg(feature = "window")]
        {
            self.window_creation.set_tsfn(create_sub_window_tsfn);
            crate::window::set_active_window_creation(&self.window_creation);
        }
        *session = Some(ActiveBridgeSession {
            owner: owner.to_owned(),
            runtime,
            main_thread_endpoint,
        });
        Ok(())
    }

    /// Releases only the matching Ability/module transport. A delayed stale teardown cannot
    /// clear endpoints installed for a later session.
    #[doc(hidden)]
    pub fn release_bridge_session(&self, owner: &str) {
        let released = self.bridge_session.write().ok().and_then(|mut session| {
            if session.as_ref().map(|active| active.owner.as_str()) != Some(owner) {
                return None;
            }
            session.take()
        });
        if released.is_some() {
            #[cfg(feature = "window")]
            {
                self.window_creation.set_tsfn(None);
                crate::window::clear_active_window_creation(&self.window_creation);
            }
            self.clear_all_window_mouse_observers();
            self.window_geometry.clear();
            if let Ok(mut inner) = self.inner.write() {
                inner.set_init_context(AbilityInitContext::default());
            }
        }
    }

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
        if let Some(previous) = self.attached_ime.get().filter(|id| *id != window_id) {
            self.try_detach_ime_for(previous)?;
        }
        self.with_ime_for(window_id, |ime| ime.try_attach())?
            .map_err(|error| Error::from_reason(error.to_string()))?;
        self.attached_ime.set(Some(window_id));
        Ok(())
    }

    /// Release native editor focus without destroying its retained configuration.
    pub fn try_detach_ime_for(&self, window_id: i64) -> Result<()> {
        self.ensure_input_main_thread()?;
        if self.attached_ime.get() == Some(window_id) {
            self.with_ime_for(window_id, |ime| ime.try_detach())?
                .map_err(|error| Error::from_reason(error.to_string()))?;
            self.attached_ime.set(None);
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

    pub(crate) fn ensure_input_main_thread(&self) -> Result<()> {
        if !self.bridge()?.is_main_thread() {
            return Err(Error::from_reason(
                "Native input requires the N-API/UI thread",
            ));
        }
        Ok(())
    }

    /// Retain and apply native editor attributes. Call only on the N-API main thread.
    /// Inactive editors retain the hint without changing another window's session.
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
    /// Call only on the N-API main thread.
    pub fn update_ime_cursor_for(&self, window_id: i64, rect: ImeCursorRect) -> Result<()> {
        self.with_ime_for(window_id, |ime| ime.try_update_cursor(rect))?
            .map_err(|error| Error::from_reason(error.to_string()))
    }

    /// Retain text and selection for this window's native editor. Main thread only.
    pub fn update_ime_text_state_for(&self, window_id: i64, state: TextState) -> Result<()> {
        self.with_ime_for(window_id, |ime| ime.try_update_text_state(state))?
            .map_err(|error| Error::from_reason(error.to_string()))
    }

    /// Access a window's native editor on the N-API main thread. The callback's
    /// result retains native error codes so callers can recover stale sessions.
    pub fn with_ime_for<T>(&self, window_id: i64, callback: impl FnOnce(&IME) -> T) -> Result<T> {
        self.ensure_input_main_thread()?;
        let ime = if window_id == 0 {
            self.ime.borrow().clone()
        } else {
            self.sub_ime.borrow().get(&window_id).cloned()
        }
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
        if self.attached_ime.get() != Some(window_id) {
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
    pub fn create_waker(&self) -> OpenHarmonyWaker {
        OpenHarmonyWaker::from_slot(self.waker.clone())
    }
    pub fn config(&self) -> Configuration {
        self.inner.read().unwrap().config()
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

    /// Stores one rect-change event's outer and normalized client-rect snapshots
    /// alongside any client-side decoration (CSD) chrome insets and native window ID.
    ///
    /// Crate-private: only the ArkTS rect-event path may feed the CSD cache.
    pub(crate) fn set_window_rects_with_csd(
        &self,
        window_id: i64,
        outer: Rect,
        drawable: Option<Rect>,
        csd_insets: Option<crate::EdgeInsets>,
        real_window_id: Option<i32>,
    ) {
        self.window_geometry
            .record_rect_metadata(window_id, csd_insets, real_window_id);
        self.set_window_rects(window_id, outer, drawable);
    }

    /// Returns a read-only, worker-safe (`Send + Sync`) handle to this session's
    /// window-geometry CSD cache (used by synchronous NDK geometry reads).
    pub fn window_geometry_cache(&self) -> crate::WindowGeometryCache {
        self.window_geometry.clone()
    }

    /// Active client-side decoration (CSD) chrome insets in physical `px` for `window_id`.
    pub fn csd_insets_for(&self, window_id: i64) -> crate::EdgeInsets {
        self.window_geometry.csd_insets_for(window_id)
    }

    /// Last known cursor position in global physical `px`.
    ///
    /// - With `api-20`, queries `OH_Input_GetPointerLocation` synchronously on
    ///   read and maps display-local `px` into virtual-desktop global `px` via
    ///   the multi-display layout, caching the sample and falling back to the
    ///   per-session cache when unfocused (`INPUT_APP_NOT_FOCUSED`) or
    ///   unsupported (`801`).
    /// - With `api-15`, the passive `OH_NativeWindowManager_RegisterMouseEventFilter`
    ///   keeps the per-session cache updated in physical `px` without per-frame
    ///   ArkTS → Rust N-API calls.
    /// - On API 12 default builds, scales screen-global `vp` samples pushed
    ///   through `ApplicationLifecycle` by [`crate::virtual_pixel_ratio`].
    ///
    /// Returns [`crate::CursorUntracked`] until at least one pointer sample has
    /// been observed for this app session.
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

    /// Creates a new OS-level window (floating sub-window or independent
    /// `NativeWindowAbility` window) through this session's window-creation TSFN.
    #[cfg(feature = "window")]
    pub fn create_os_window(&self, params: crate::window::WindowCreateParams) -> Result<i64> {
        self.window_creation.create_os_window(params)
    }

    /// Creates a new OS-level window interpreting `params.width` and `params.height`
    /// in `size_space` (`Outer` WM frame vs `Client` inner area).
    #[cfg(feature = "window")]
    pub fn create_os_window_with_size_space(
        &self,
        params: crate::window::WindowCreateParams,
        size_space: crate::window::WindowSizeSpace,
    ) -> Result<i64> {
        self.window_creation
            .create_os_window_with_size_space(params, size_space)
    }

    /// Whether the ArkTS creation chain for window `id` has settled on this app.
    #[cfg(feature = "window")]
    pub fn is_window_ready(&self, id: i64) -> bool {
        self.window_creation.is_ready(id)
    }

    /// Attaches a waker to a pending window creation on this app.
    #[cfg(feature = "window")]
    pub fn set_float_window_waker(&self, id: i64, waker: OpenHarmonyWaker) {
        self.window_creation.set_waker(id, waker);
    }

    /// Removes a pending window creation entry on this app.
    #[cfg(feature = "window")]
    pub fn unregister_pending_float(&self, id: i64) {
        self.window_creation.unregister_pending(id);
    }

    /// Inner (client-area) rect for `window_id` in physical px, composed from the
    /// outer WM rect and the normalized client-rect snapshot under one lock.
    ///
    /// The client rect deducts window-level frame chrome regardless of who draws
    /// it: system container-modal decorations (SSD) and the framework `FloatPage`
    /// title bar (CSD). Client-area shell slots (menubar, navigation bars) stay
    /// inside; see [`Self::content_rect_for`] for the render surface itself.
    pub fn inner_rect_for(&self, window_id: i64) -> Rect {
        self.inner
            .read()
            .map(|inner| inner.inner_rect_for(window_id))
            .unwrap_or_default()
    }

    /// Outer (WM) rect for the given window, in physical px — the raw
    /// `windowRectChange` payload; `(0,0,0,0)` before the first callback fires.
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

    pub fn avoid_areas(&self) -> HashMap<AvoidAreaType, AvoidArea> {
        self.inner.read().unwrap().avoid_areas()
    }
    pub fn native_window(&self) -> Option<RawWindow> {
        self.inner.read().unwrap().native_window()
    }

    pub fn native_window_for(&self, window_id: i64) -> Option<RawWindow> {
        self.inner.read().unwrap().native_window_for(window_id)
    }

    pub fn content_rect_for(&self, window_id: i64) -> Rect {
        self.inner.read().unwrap().content_rect_for(window_id)
    }

    /// Request focus for a mounted render surface on the N-API/UI thread.
    /// API 15+ applies focus synchronously; older images use FocusStatus.
    #[cfg(feature = "keyboard")]
    pub fn request_xcomponent_focus_for(&self, window_id: i64) -> Result<()> {
        {
            let session = self
                .bridge_session
                .read()
                .map_err(|_| Error::from_reason("Cannot read the render surface session"))?;
            if !session
                .as_ref()
                .is_some_and(|session| session.runtime.is_main_thread())
            {
                return Err(Error::from_reason(
                    "Render surface focus must be requested on the N-API/UI thread",
                ));
            }
        }
        // Native focus callbacks can reenter the app. Release the render lock
        // before applying focus, while retaining the component's ownership.
        let component = self
            .with_xcomponent_for(window_id, Clone::clone)
            .ok_or_else(|| Error::from_reason("The render surface is not mounted"))?;
        crate::render::request_xcomponent_focus(&component)
    }

    /// Runs `callback` while the render XComponent for `window_id` is retained.
    /// The component may be absent before its surface is mounted or after teardown.
    pub fn with_xcomponent_for<R>(
        &self,
        window_id: i64,
        callback: impl FnOnce(&XComponent) -> R,
    ) -> Option<R> {
        let inner = self.inner.read().ok()?;
        if window_id == 0 {
            inner.xcomponent.as_ref().map(callback)
        } else {
            inner
                .sub_surfaces
                .get(&window_id)
                .map(|surface| callback(&surface.xcomponent))
        }
    }

    /// Get current app scale
    pub fn scale(&self) -> f32 {
        self.inner.read().unwrap().scale()
    }

    /// Physical dimensions of the default display, in pixels (real screen size,
    /// not the window's own rect). See `OpenHarmonyAppInner::display_size`.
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

    pub fn run_loop<F: FnMut(Event) + 'static>(&self, event_handle: F) {
        if self.event_loop_installed.swap(true, Ordering::SeqCst) {
            crate::error!(
                "run_loop called twice on the same OpenHarmonyApp — keeping the first handler"
            );
            return;
        }

        let static_handler: Box<dyn FnMut(Event) + 'static> = Box::new(event_handle);
        self.event_loop.replace(Some(static_handler));
    }

    /// Dispatch a key event into the tao event loop from the ArkTS pre-IME
    /// handler (issue Eulogizethesun/tauri#109).
    ///
    /// The NDK XComponent key callback never sees web keys: the render node
    /// created by `render()` is focusable (it sets `set_focusable` /
    /// `set_default_focus` / `set_focus_on_touch` in `render/xcomponent.rs`),
    /// but the `Web` component mounted above it takes focus on load, and ArkUI
    /// bubbles its keys up through the parent `MainPage` instead of delivering
    /// them to the sibling `ContentSlot(XComponent)` node — so
    /// `WindowEvent::KeyboardInput` never fired. ArkTS `onKeyPreIme` sees every
    /// key the web sees; this entry (reached through
    /// `ApplicationLifecycle::keyboard_event_callback.on_key_event`) feeds them
    /// to the exact same `Event::Input` dispatch the NDK path uses
    /// (xcomponent.rs `on_key_event`), so tao's repeat detection, modifier
    /// tracking and keycode mapping all apply unchanged.
    pub(crate) fn dispatch_key_event(&self, data: KeyEventData) {
        // ArkTS `onKeyPreIme` runs on the N-API/UI thread; anything else would
        // touch the non-`Send` event loop and input-callback state, so refuse
        // instead of risking UB through the `unsafe impl Send + Sync`.
        if let Err(error) = self.ensure_input_main_thread() {
            crate::warn!("Cannot dispatch ArkTS key event: {error}");
            return;
        }
        // Route through the same InputQueue the NDK key path uses instead of
        // calling the handler directly: a nested key callback re-entering this
        // path must not lose the event (direct dispatch hit
        // `try_borrow_mut` and silently returned, potentially leaving tao's
        // modifier set stuck), and queue order keeps KeyDown/KeyUp pairs from
        // jumping ahead of other queued input. MainPage.onKeyPreIme forwards
        // pre-IME keys only for the main window -- sub-UIAbility instances are
        // gated out upstream (no suppression shim -> double dispatch) -- so the
        // owner lookup always resolves to the primary instance's render surface.
        crate::dispatch_key_input(self, data);
    }

    /// Register back press interceptor. Return `true` to intercept back action, `false` to pass through.
    pub fn on_back_press_intercept<F: FnMut() -> bool + 'static>(&self, interceptor: F) {
        self.back_press_interceptor
            .replace(Some(Box::new(interceptor)));
    }

    /// Get back press interceptor result
    /// Returns true to intercept back press, false to pass through
    pub fn get_back_press_interceptor(&self) -> bool {
        self.back_press_interceptor
            .borrow_mut()
            .as_mut()
            .map(|h| h())
            .unwrap_or(true)
    }
}

impl Default for OpenHarmonyApp {
    fn default() -> Self {
        Self::new()
    }
}

// SAFETY: `OpenHarmonyApp` is logically main-thread-affine. The `!Send`/`!Sync`
// auto-derivation comes solely from `OpenHarmonyAppInner`'s native handle fields
// (`raw_window: Option<RawWindow>`, `xcomponent: Option<XComponent>`) and the
// input/IME state: the `RefCell` maps (`ime`, `sub_ime`, `ime_sources`) and
// `attached_ime: Arc<Cell<Option<i64>>>` (every `attached_ime` access runs only
// after `ensure_input_main_thread()`). Soundness invariants upheld:
//
// 1. The `OpenHarmonyApp` is wrapped in an `Arc`; clones may be moved to and
//    shared across threads, but the native handle fields are only ever
//    dereferenced on the NAPI main thread (where the XComponent/surface
//    callbacks and IME are valid).
// 2. Worker threads that resolve async bridge commands are marshalled back to
//    the main thread via TSFN callbacks; `get_main_thread_env()` is a
//    thread-local that returns `None` off the main thread, so worker contexts
//    never touch native handles directly.
// 3. All interior mutability is provided by `Arc<RwLock>`/`Arc<RefCell>`/
//    `Arc<Mutex>` guards — there is no `&mut` aliasing of `OpenHarmonyAppInner`.
unsafe impl Send for OpenHarmonyApp {}
unsafe impl Sync for OpenHarmonyApp {}

pub fn is_desktop_device() -> bool {
    crate::is_desktop_form()
}

#[derive(Clone)]
pub struct SaveSaver<'a> {
    pub(crate) app: &'a OpenHarmonyApp,
}

impl<'a> SaveSaver<'a> {
    pub fn save(&self, state: Vec<u8>) {
        self.app.save(state);
    }
}

#[derive(Clone)]
pub struct SaveLoader<'a> {
    pub(crate) app: &'a OpenHarmonyApp,
}

impl<'a> SaveLoader<'a> {
    pub fn load(&self) -> Option<Vec<u8>> {
        self.app.load()
    }
}

/// Tests for the app-continuation session state.
#[cfg(test)]
mod continuation_tests {
    use super::*;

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
    fn test_take_continuation_data_drains() {
        let app = OpenHarmonyApp::new();
        app.store_continuation(true, r#"{"scrollOffset":120,"route":"/article/42"}"#);
        assert_eq!(
            app.take_continuation_data(),
            r#"{"scrollOffset":120,"route":"/article/42"}"#
        );
        // Second take is empty (draining semantics).
        assert_eq!(app.take_continuation_data(), "");
        // Flag survives the data take (peek does not drain).
        assert!(app.is_continuation_restore());
    }

    #[test]
    fn test_non_continuation_launch_clears_stale_payload() {
        let app = OpenHarmonyApp::new();
        app.store_continuation(true, r#"{"stale":true}"#);
        // A plain relaunch stores isContinuation=false — must clear both.
        app.store_continuation(false, r#"{}"#);
        assert!(!app.is_continuation_restore());
        assert_eq!(app.take_continuation_data(), "");
    }

    #[test]
    fn test_is_continuation_restore_idempotent() {
        let app = OpenHarmonyApp::new();
        app.store_continuation(true, r#"{"a":1}"#);
        assert!(app.is_continuation_restore());
        assert!(app.is_continuation_restore());
        assert!(app.is_continuation_restore());
        // Data still intact after repeated peeks.
        assert_eq!(app.take_continuation_data(), r#"{"a":1}"#);
    }

    #[test]
    fn test_session_state_is_per_app_instance() {
        // Issue #87 major-9: the migrated state rides the app instance, so two
        // app handles no longer share one process-level slot.
        let app_a = OpenHarmonyApp::new();
        let app_b = OpenHarmonyApp::new();
        app_a.store_continuation(true, r#"{"app":"a"}"#);
        app_b.store_want_parameters(r#"{"app":"b"}"#);
        assert!(app_a.is_continuation_restore());
        assert!(!app_b.is_continuation_restore());
        assert_eq!(app_a.take_continuation_data(), r#"{"app":"a"}"#);
        assert_eq!(app_b.take_continuation_data(), "");
        assert_eq!(app_b.take_want_parameters(), r#"{"app":"b"}"#);
        assert_eq!(app_a.take_want_parameters(), "");
    }

    #[test]
    fn test_continue_snapshot_peek_overwrite_clear_and_isolation() {
        let app_a = OpenHarmonyApp::new();
        let app_b = OpenHarmonyApp::new();

        app_a.set_continue_snapshot(r#"{"route":"/editor","draft":42}"#);
        // Repeated peeks (a cancelled migration retried) read the same value,
        // and sibling app instances remain empty.
        assert_eq!(
            app_a.continue_snapshot(),
            r#"{"route":"/editor","draft":42}"#
        );
        assert_eq!(
            app_a.continue_snapshot(),
            r#"{"route":"/editor","draft":42}"#
        );
        assert_eq!(app_b.continue_snapshot(), "");

        app_a.set_continue_snapshot("second");
        assert_eq!(app_a.continue_snapshot(), "second");

        // Empty string clears (onContinue refuses with MISMATCH on empty).
        app_a.set_continue_snapshot("");
        assert_eq!(app_a.continue_snapshot(), "");
    }
}

/// Tests for the want.parameters / initial want.uri session state
/// (migrated from module statics, issue #87 major-9).
#[cfg(test)]
mod want_parameters_tests {
    use super::*;

    #[test]
    fn test_want_parameters_store_take_overwrite() {
        let app = OpenHarmonyApp::new();
        app.store_want_parameters(r#"{"key":"value","num":42}"#);
        assert_eq!(app.take_want_parameters(), r#"{"key":"value","num":42}"#);

        app.store_want_parameters(r#"{"source":"widget"}"#);
        assert_eq!(app.take_want_parameters(), r#"{"source":"widget"}"#);
        assert_eq!(app.take_want_parameters(), "");

        assert_eq!(app.take_want_parameters(), "");

        app.store_want_parameters(r#"{"first":1}"#);
        app.store_want_parameters(r#"{"second":2}"#);
        assert_eq!(app.take_want_parameters(), r#"{"second":2}"#);
    }

    #[test]
    fn test_initial_want_uri_store_take() {
        let app = OpenHarmonyApp::new();
        app.store_initial_want_uri("myapp://cold-start");
        assert_eq!(app.take_initial_want_uri(), "myapp://cold-start");
        // Draining: second take is empty.
        assert_eq!(app.take_initial_want_uri(), "");
    }
}

#[cfg(test)]
mod tests {
    use super::{OpenHarmonyApp, OpenHarmonyAppInner};
    use crate::{AvoidArea, AvoidAreaType, CursorUntracked, Event, Rect, TouchInputDelivery};

    #[test]
    fn touch_input_delivery_is_frozen_during_render() {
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
            .claim_render_owner("owner")
            .unwrap();

        assert!(app
            .set_touch_input_delivery(TouchInputDelivery::Both)
            .is_err());
        assert_eq!(
            app.touch_input_delivery(),
            TouchInputDelivery::ArkUiGestures
        );

        let _ = app.inner.write().unwrap().release_render_owner("owner");
        app.set_touch_input_delivery(TouchInputDelivery::Both)
            .unwrap();
        assert_eq!(app.touch_input_delivery(), TouchInputDelivery::Both);
    }

    #[test]
    fn render_owner_rejects_overlap_and_ignores_stale_surface_callbacks() {
        let mut inner = OpenHarmonyAppInner::new();
        inner.claim_render_owner("owner-a").unwrap();
        assert!(inner.claim_render_owner("owner-b").is_err());
        assert!(!inner.activate_surface("owner-b", None, Rect::default()));
        assert!(inner.activate_surface("owner-a", None, Rect::default()));
        assert_eq!(inner.release_render_owner("owner-b"), None);
        assert_eq!(inner.release_render_owner("owner-a"), Some(true));

        inner.claim_render_owner("owner-b").unwrap();
        assert!(inner.activate_surface("owner-b", None, Rect::default()));
        assert!(!inner.deactivate_surface("owner-a"));
        assert_eq!(inner.release_render_owner("owner-a"), None);
        assert!(inner.owns_render("owner-b"));
        assert!(inner.surface_active);
    }

    #[test]
    fn save_then_load_round_trips() {
        // Issue #87 major-3 regression: load() used to always return None because
        // save_state was never set true by save().
        let mut inner = OpenHarmonyAppInner::new();
        assert_eq!(inner.load(), None);
        inner.save(vec![1, 2, 3]);
        assert_eq!(inner.load(), Some(vec![1, 2, 3]));
        // load is peek-only: repeated loads return the same bytes.
        assert_eq!(inner.load(), Some(vec![1, 2, 3]));
        inner.save(vec![4]);
        assert_eq!(inner.load(), Some(vec![4]));
    }

    #[test]
    fn surface_recreation_keeps_the_same_render_owner() {
        let mut inner = OpenHarmonyAppInner::new();
        inner.claim_render_owner("owner").unwrap();
        assert!(inner.activate_surface("owner", None, Rect::default()));
        assert!(inner.deactivate_surface("owner"));
        assert!(inner.owns_render("owner"));
        assert!(inner.activate_surface("owner", None, Rect::default()));
        assert_eq!(inner.release_render_owner("owner"), Some(true));
    }

    #[test]
    fn releasing_a_component_clears_its_window_scoped_cache() {
        let mut inner = OpenHarmonyAppInner::new();
        inner.claim_render_owner("owner").unwrap();
        // Per-window rect cache is keyed by windowId; 0 = main window. The main window's
        // surface is torn down by release_render_owner, so key 0 must be cleared by it.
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

        assert_eq!(inner.release_render_owner("owner"), Some(false));
        // release_render_owner clears key 0 (main window); sub-window rects would persist
        // until their own destruction path runs. Assert key 0 is gone.
        assert!(!inner.window_rects.contains_key(&0));
        assert!(inner.avoid_areas.is_empty());
    }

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
        assert_eq!(
            inner.avoid_areas(),
            [(AvoidAreaType::Keyboard, main)].into()
        );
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
    fn set_window_rects_with_missing_drawable_preserves_chrome_and_never_exceeds_outer() {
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

        // Pure move without drawable: keeps exact drawable size and updates origin.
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

        // Resize shrink without drawable: adjusts inner size by last known chrome (146px)
        // so inner never exceeds outer.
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
        assert_eq!(
            inner.inner_rect_for(2),
            Rect {
                top: 100 + 146,
                left: 200,
                width: 640,
                height: 480 - 146,
            }
        );

        // Collapsed outer smaller than previous chrome: drops stale drawable and falls back to outer.
        inner.set_window_rects(
            2,
            Rect {
                top: 100,
                left: 200,
                width: 120,
                height: 100,
            },
            None,
        );
        assert_eq!(
            inner.inner_rect_for(2),
            Rect {
                top: 100,
                left: 200,
                width: 120,
                height: 100,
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

        // Main window (id 0) is untouched by clear_window_caches; non-main id 5 is removed.
        inner.clear_window_caches(0);
        assert!(inner.window_rects.contains_key(&0));
        inner.clear_window_caches(5);
        assert!(!inner.window_rects.contains_key(&5));
        assert!(!inner.inner_rects.contains_key(&5));
        assert!(inner.avoid_area_for(5, AvoidAreaType::Keyboard).is_none());
        assert!(inner.window_rects.contains_key(&0));
        assert!(inner.inner_rects.contains_key(&0));
    }

    #[test]
    fn cursor_tracking_and_window_lifecycle_events_are_per_app_instance() {
        let app_a = OpenHarmonyApp::new();
        let app_b = OpenHarmonyApp::new();
        assert_eq!(app_a.cursor_position(), Err(CursorUntracked));
        assert_eq!(app_b.cursor_position(), Err(CursorUntracked));

        app_a.record_cursor_vp(10.5, 20.25);
        assert_eq!(app_b.cursor_position(), Err(CursorUntracked));
        assert_eq!(app_a.cursor_tracker.read_px(2.0), Ok((21.0, 40.5)));

        let observed = std::sync::Arc::new(std::sync::Mutex::new(Vec::new()));
        let observed_clone = observed.clone();
        app_a.run_loop(move |event| match event {
            Event::WindowCloseRequested { window_id } => {
                observed_clone.lock().unwrap().push(("close", window_id, 0));
            }
            Event::WindowStatusChanged { window_id, status } => {
                observed_clone
                    .lock()
                    .unwrap()
                    .push(("status", window_id, status));
            }
            Event::SubWindowClosed(window_id) => {
                observed_clone
                    .lock()
                    .unwrap()
                    .push(("closed", window_id, 0));
            }
            _ => {}
        });

        app_a.dispatch_window_status_changed(2, 4);
        app_a.dispatch_window_close_requested(2);
        app_a.dispatch_sub_window_closed(2);

        assert_eq!(
            *observed.lock().unwrap(),
            vec![("status", 2, 4), ("close", 2, 0), ("closed", 2, 0)]
        );
    }

    #[test]
    fn set_init_context_seeds_configuration_before_event_loop_registration() {
        let app = OpenHarmonyApp::new();
        assert_eq!(app.config().color_mode, crate::ColorMode::NoSet);

        app.set_init_context(super::AbilityInitContext {
            preferred_locales: Some("zh-Hans".to_string()),
            configuration: Some(super::AbilityInitConfiguration {
                language: Some("zh-Hans".to_string()),
                color_mode: Some(1),
                display_id: Some(3),
                ..Default::default()
            }),
            ..Default::default()
        });

        let seeded = app.config();
        assert_eq!(seeded.language, "zh-Hans");
        assert_eq!(seeded.color_mode, crate::ColorMode::Light);
        assert_eq!(seeded.display_id, 3);

        // Once an event-loop handler is installed (subsequent Ability session in the same
        // process), `set_init_context` must keep the previous `configuration` snapshot so
        // `on_configuration_updated` can diff and emit `Event::ConfigChanged`.
        *app.event_loop.borrow_mut() = Some(Box::new(|_| {}));
        app.set_init_context(super::AbilityInitContext {
            configuration: Some(super::AbilityInitConfiguration {
                color_mode: Some(0),
                ..Default::default()
            }),
            ..Default::default()
        });
        assert_eq!(app.config().color_mode, crate::ColorMode::Light);

        let changed = app
            .apply_init_context_configuration()
            .expect("rebuild applies the merged init-context configuration");
        assert_eq!(changed.color_mode, crate::ColorMode::Dark);
        assert_eq!(app.config().color_mode, crate::ColorMode::Dark);
        assert!(app.apply_init_context_configuration().is_none());
    }

    #[test]
    fn apply_init_context_configuration_is_a_noop_after_cold_start_seeding() {
        let app = OpenHarmonyApp::new();
        app.set_init_context(super::AbilityInitContext {
            configuration: Some(super::AbilityInitConfiguration {
                color_mode: Some(1),
                ..Default::default()
            }),
            ..Default::default()
        });
        assert_eq!(app.config().color_mode, crate::ColorMode::Light);
        assert!(app.apply_init_context_configuration().is_none());
    }

    #[test]
    fn set_window_rects_with_csd_synchronizes_inner_rect_and_prunes_on_close() {
        let app_a = OpenHarmonyApp::new();
        let app_b = OpenHarmonyApp::new();
        let csd = crate::EdgeInsets {
            top: 74,
            right: 0,
            bottom: 0,
            left: 0,
        };

        // Decorated Float sub-window: outer=600x524, normalized client=600x450 at top+74.
        app_a.set_window_rects_with_csd(
            2,
            Rect {
                top: 100,
                left: 200,
                width: 600,
                height: 524,
            },
            Some(Rect {
                top: 74,
                left: 0,
                width: 600,
                height: 450,
            }),
            Some(csd),
            Some(502),
        );

        assert_eq!(
            app_a.inner_rect_for(2),
            Rect {
                top: 174,
                left: 200,
                width: 600,
                height: 450,
            }
        );
        assert_eq!(app_a.csd_insets_for(2), csd);
        assert_eq!(
            app_a
                .window_geometry_cache()
                .csd_insets_for_real_window(502),
            csd
        );
        // Sibling app instance stays completely isolated.
        assert_eq!(app_b.csd_insets_for(2), crate::EdgeInsets::ZERO);

        // Subsequent resize event without drawable preserves the 74px CSD chrome inset.
        app_a.set_window_rects(
            2,
            Rect {
                top: 100,
                left: 200,
                width: 800,
                height: 674,
            },
            None,
        );
        assert_eq!(
            app_a.inner_rect_for(2),
            Rect {
                top: 174,
                left: 200,
                width: 800,
                height: 600,
            }
        );

        // Closing the sub-window prunes both inner rects and CSD cache entries.
        app_a.dispatch_sub_window_closed(2);
        assert_eq!(app_a.inner_rect_for(2), Rect::default());
        assert_eq!(app_a.csd_insets_for(2), crate::EdgeInsets::ZERO);
        assert_eq!(
            app_a
                .window_geometry_cache()
                .csd_insets_for_real_window(502),
            crate::EdgeInsets::ZERO
        );
    }
}
