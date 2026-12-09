use std::{
    cell::{Cell, RefCell},
    collections::HashMap,
    fmt::Debug,
    rc::Rc,
    sync::{
        atomic::{AtomicBool, AtomicI64, Ordering},
        Arc, LazyLock, Mutex, RwLock,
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
/// Initialization context pushed by the ArkTS entry during `openharmony()`.
pub struct AbilityInitContext {
    /// Ability-scoped base directory (ArkTS `context.filesDir` domain).
    pub base_path: Option<String>,
    /// Preferences directory for key-value stores (ArkTS `preferences` domain).
    pub pref_path: Option<String>,
    /// Comma-separated preferred locale list from the system.
    pub preferred_locales: Option<String>,
    /// HAP module name the ability belongs to.
    pub module_name: Option<String>,
    /// HAP module name (`currentHapModuleInfo.name`, e.g. `entry_desktop`) --
    /// distinct from [`Self::module_name`], which carries the `.so` library name.
    #[napi(js_name = "hapModuleName")]
    pub hap_module_name: Option<String>,
    pub configuration: Option<AbilityInitConfiguration>,
}

impl AbilityInitContext {
    /// Decodes the init context from the ArkTS options object; missing keys
    /// yield `None` fields.
    ///
    /// # Errors
    /// Returns an error when a present property cannot be read as its expected type.
    pub fn from_object(context: Option<&Object<'_>>) -> Result<Self> {
        let Some(context) = context else {
            return Ok(Self::default());
        };
        let mut configuration = context
            .get::<Object>("configuration")?
            .map(|raw| AbilityInitConfiguration::from_object(&raw))
            .transpose()?;
        // Cold-start device configuration (#181): the system only fires
        // onConfigurationUpdate on CHANGE, so the per-Ability
        // `context.config` snapshot can lag the live theme/device values.
        // Read them straight from the ResourceManager instead — the ArkTS
        // object is only valid inside this N-API callback, and the read must
        // never fail the session: a missing/unsupported manager just keeps
        // the ArkTS-provided fields.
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
/// Per-process shared application state (the inner half of `OpenHarmonyApp`).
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
    /// Per-window rect cache keyed by windowId (0 = primary main window, >0 =
    /// sub-window or spawned UIAbility instance).
    /// Written by the `window_rect_change` lifecycle closure (lifecycle.rs) from ArkTS
    /// windowRectChange callbacks; read by tao's inner_size/outer_position/etc via
    /// `window_rect_for(window_id)`. See design.md D1/D4 (openspec change
    /// p1-window-state-per-window-rect).
    pub(crate) window_rects: HashMap<i64, Rect>,
    /// Per-window drawable (content-area) rect, physical px, pushed by the ArkTS
    /// `windowRectChange` handlers alongside the WM rect (issue Eulogizethesun/
    /// tauri#97). Source: `win.getWindowProperties().drawableRect` -- the system's
    /// own inner-rect snapshot (left/top relative to the window, size = drawable
    /// area), read synchronously inside the event handler so the two rects in one
    /// wrap can never tear. This replaced the former `decor_height` latched
    /// window-rect - content-rect diff, whose async-update races produced garbage
    /// decor (observed 824/770/292 instead of the real 146) and compounded
    /// through save/restore cycles into the shrinking-window bug. Consumers read
    /// it through `inner_rect_for(window_id)` -- never hand-roll the conversion.
    pub(crate) inner_rects: HashMap<i64, Rect>,
    pub(crate) avoid_areas: HashMap<(i64, AvoidAreaType), AvoidArea>,
    pub(crate) init_context: AbilityInitContext,
    // --- Session state (issue #87 major-9) ---
    // want.parameters / initial want.uri are PER-UIABILITY-INSTANCE state
    // (design.md D9) keyed by tauri window id, scoped to THIS app handle
    // (one per native module). The lifecycle closures and the deep-link
    // facade share the same clone, so a lifecycle write is read through
    // either path. App scoping keeps modules isolated: a launch in one
    // module must not surface as another module's deep link.
    /// Latest `want.parameters` JSON per UIAbility instance, keyed by tauri
    /// window id (0 = the process's first instance). `onNewWant` stores with
    /// the originating instance's id so a spawned instance's deep link never
    /// overwrites the primary's.
    pub(crate) want_parameters: HashMap<i64, String>,
    /// Initial `want.uri` from cold-start `onCreate`, keyed by tauri window id.
    pub(crate) initial_want_uris: HashMap<i64, String>,
    // Continuation state is deliberately module-level (not here): it is
    // launch-scoped (primary instance only, NG5) and read by both the lifecycle
    // closures and the `plugin-continuation` facade.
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
    /// Creates a zero-initialized inner state with a fresh app id.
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
            want_parameters: HashMap::new(),
            initial_want_uris: HashMap::new(),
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
        // gates on a save_state that is never set and always returns None --
        // the write side (ArkTS onSaveState -> Event::SaveState -> app.save)
        // was live while the read side silently produced nothing.
        self.save_state = true;
    }

    pub fn create_waker(&self) -> OpenHarmonyWaker {
        // Read `WAKER` live at `wake()` time, not here. See `waker.rs` for the
        // snapshot-timing rationale: `WAKER` is populated by `create_lifecycle_handle`,
        // which runs after the embedding runtime's entry that constructs the event-loop proxy.
        OpenHarmonyWaker::new()
    }

    /// Returns the latest device configuration snapshot.
    pub fn config(&self) -> Configuration {
        self.configuration.clone()
    }

    /// Sets the XComponent frame rate range (min/max/expected FPS).
    ///
    /// No-op when no XComponent is mounted; failures are logged, not fatal.
    pub fn set_frame_rate(&self, min: i32, max: i32, expected: i32) {
        if let Some(xcomponent) = self.xcomponent.as_ref() {
            // Callable from embedding apps; a failure here must not abort the
            // process (issue #87 minor-2 -- this used to .expect).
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
        // Clear only the main-window (key 0) rects: release_render_owner tears down the
        // main window's DefaultXComponent render surface. Two families share the
        // key >0 space, with different lifecycles:
        // - Spawned UIAbility instances (NativeAbility onCreate reads a non-zero
        //   window-id want parameter) ARE cleaned up: their
        //   onAbilityDestroy path reaches unregister_ui_ability_state, which
        //   removes this id's entries from window_rects and inner_rects.
        // - True sub-window entries (key >0, WindowKind.SubWindow) are
        //   cleaned when the window's render surface is released
        //   (`release_render`'s sub-surface path removes both tables'
        //   entries as a pair); a window whose render is never released
        //   keeps its entries -- that residual leak is the known
        //   cross-repo limitation.
        // NOTE: deactivate_surface intentionally does NOT reset either rect table
        // (neither window_rects nor inner_rects). That preserves the asymmetric
        // teardown semantics: surface deactivation clears no entries - the rect
        // tables are emptied only along their own lifecycles. The main-window
        // (id 0) entries are cleared by the full release below (the two
        // remove(&0) lines), the spawned UIAbility id entries by
        // unregister_ui_ability_state (see the bullet above), and the true
        // sub-window entries by `release_render`'s sub-surface pair-out (see
        // the bullet above).
        self.window_rects.remove(&0);
        self.inner_rects.remove(&0);
        // Only the main-window (key 0) entries belong to the surface released
        // here; spawned-UIAbility and sub-window avoid areas follow their own
        // window lifetimes and are cleared on their own destroy paths.
        self.avoid_areas.retain(|(window_id, _), _| *window_id != 0);
        Some(surface_was_active)
    }

    /// Returns the primary window's content (safe-area-adjusted) rect.
    pub fn content_rect(&self) -> Rect {
        self.rect
    }

    /// Per-window rect lookup. Returns Rect::default() for an unregistered window id
    /// (e.g. before the first windowRectChange callback fires) -- same fallback semantics
    /// as the old single-field window_rect (design.md D4).
    pub fn window_rect_for(&self, window_id: i64) -> Rect {
        self.window_rects
            .get(&window_id)
            .copied()
            .unwrap_or_default()
    }

    /// Per-window outer-rect setter. Reached through `set_window_rects`; the
    /// drawable snapshot is pair-in/pair-out (review R14), while the outer rect
    /// is always recorded even when the event carried no drawable; kept public
    /// for direct snapshot manipulation in tests.
    pub fn set_window_rect(&mut self, window_id: i64, rect: Rect) {
        self.window_rects.insert(window_id, rect);
    }

    /// Per-window drawable-rect setter (issue Eulogizethesun/tauri#97). Called by
    /// the same `window_rect_change` lifecycle closure with the `drawable` field
    /// of the ArkTS wrap (`getWindowProperties().drawableRect`, pushed whenever
    /// the system reports a rect change). A missing/failed read never reaches
    /// this setter -- see `set_window_rects` for the pair-in/pair-out contract.
    pub fn set_inner_rect(&mut self, window_id: i64, rect: Rect) {
        self.inner_rects.insert(window_id, rect);
    }

    /// Store one rect-change event's outer AND drawable rects under the single
    /// `&mut self` borrow the caller already holds (issue Eulogizethesun/tauri#97
    /// review: two separate lock acquisitions could let a concurrent
    /// `inner_rect_for` read compose a NEW outer with a STALE/absent drawable).
    ///
    /// `drawable = None` (the wrap's drawableRect read failed -- see
    /// `set_inner_rect`) still updates the outer rect: the window moved or
    /// resized, so keeping the previous outer would report a stale position and
    /// size. The previous drawable snapshot stays in place until the next
    /// readable event composes with the new outer.
    pub fn set_window_rects(&mut self, window_id: i64, outer: Rect, drawable: Option<Rect>) {
        self.set_window_rect(window_id, outer);
        if let Some(rect) = drawable {
            self.set_inner_rect(window_id, rect);
        }
    }

    /// Inner (content-area) rect for the given window, physical px. Composes the
    /// WM rect with the pushed drawable snapshot -- see
    /// [`OpenHarmonyApp::inner_rect_for`] (the public wrapper) for the full
    /// semantics/fallback contract.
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

    /// Returns the primary window's latest avoid area of the given type, if reported.
    pub fn avoid_area(&self, area_type: AvoidAreaType) -> Option<AvoidArea> {
        self.avoid_area_for(0, area_type)
    }

    /// Returns the latest avoid area of the given type for one window, if reported.
    pub fn avoid_area_for(&self, window_id: i64, area_type: AvoidAreaType) -> Option<AvoidArea> {
        self.avoid_areas.get(&(window_id, area_type)).copied()
    }

    /// Returns a snapshot of the primary window's avoid areas by type.
    pub fn avoid_areas(&self) -> HashMap<AvoidAreaType, AvoidArea> {
        self.avoid_areas
            .iter()
            .filter_map(|(&(window_id, kind), &area)| (window_id == 0).then_some((kind, area)))
            .collect()
    }

    /// Returns the raw native window handle, if the surface is mounted.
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

    /// Returns the default display's scaled density (font scale basis).
    pub fn scale(&self) -> f32 {
        default_display_scaled_density().unwrap_or_else(|e| {
            crate::warn!("default_display_scaled_density() failed: {e:?}");
            1.0
        })
    }

    /// Physical dimensions of the default display, in pixels.
    ///
    /// This is the real screen size -- as opposed to `content_rect()`/`window_rect_for()`,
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

    /// Returns the init context pushed by the ArkTS entry.
    pub fn init_context(&self) -> AbilityInitContext {
        self.init_context.clone()
    }

    /// Overwrites the init context (ArkTS entry may refresh it during setup).
    pub fn set_init_context(&mut self, context: AbilityInitContext) {
        self.init_context = context;
    }

    // --- Session-state accessors ---
    //
    // want.parameters / initial want.uri are per-UIAbility-instance state
    // (design.md D9) stored on this app handle's inner state and keyed by the
    // originating instance's tauri window id. The lifecycle closures and the
    // deep-link facade operate on the same app clone, so writes and reads
    // observe one store per module. The accessors below also expose the
    // primary instance (window id 0) for the pre-multi-instance API.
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

/// Cloneable handle to one NativeAbility/module session's application state.
///
/// Clones share the same inner state (compared by `Arc` pointer identity);
/// this is the primary facade embedding apps use (`app.updater()`,
/// `app.bridge()`, `app.node()`, ...).
#[derive(Clone)]
pub struct OpenHarmonyApp {
    pub(crate) inner: Arc<RwLock<OpenHarmonyAppInner>>,
    pub(crate) event_loop: EventLoop,
    /// Per-app latch replacing the old process-global `HAS_EVENT` (design.md
    /// D10, openspec multi-uiability-windows): `run_loop` installs the event
    /// handler at most once per app. Shared through `Arc` so every clone of
    /// the app observes the same latch.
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
    /// Creates a fresh app handle with no session state attached yet.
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

    /// Stores the app state saved via the ArkTS `onSaveState` chain.
    pub fn save(&self, state: Vec<u8>) {
        self.inner.write().unwrap().save(state);
    }

    /// Loads the previously saved app state (peek-only; `None` before first save).
    pub fn load(&self) -> Option<Vec<u8>> {
        self.inner.read().unwrap().load()
    }

    /// Sets the XComponent frame rate range (min/max/expected FPS).
    pub fn set_frame_rate(&self, min: i32, max: i32, expected: i32) {
        self.inner
            .read()
            .unwrap()
            .set_frame_rate(min, max, expected);
    }

    /// Overwrites the init context pushed by the ArkTS entry (test hook).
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

    /// Returns the init context pushed by the ArkTS entry.
    pub fn init_context(&self) -> AbilityInitContext {
        self.inner.read().unwrap().init_context()
    }

    /// Applies the merged cold-start configuration carried by the current init context onto the
    /// cached app configuration, returning the new snapshot when it changed.
    ///
    /// `set_init_context` seeds this only while no event loop is installed; a same-process
    /// Ability rebuild leaves the cache untouched so the caller can diff here and emit
    /// `Event::ConfigChanged` after the new session is active. The ArkTS side no longer pushes
    /// its `context.config` snapshot, which would overwrite the authoritative
    /// `ResourceManager::configuration()` values with stale fields.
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

    /// Returns the HAP module name, when the ArkTS entry provided one.
    pub fn module_name(&self) -> Option<String> {
        self.init_context().module_name
    }

    /// HAP module name (e.g. `entry_desktop`), as opposed to the `.so` library
    /// name returned by [`Self::module_name`].
    pub fn hap_module_name(&self) -> Option<String> {
        self.init_context().hap_module_name
    }

    /// Returns the ability-scoped base directory, when provided.
    pub fn base_path(&self) -> Option<String> {
        self.init_context().base_path
    }

    /// Returns the preferences directory, when provided.
    pub fn pref_path(&self) -> Option<String> {
        self.init_context().pref_path
    }

    /// Returns the system's preferred locale list, when provided.
    pub fn preferred_locales(&self) -> Option<String> {
        self.init_context().preferred_locales
    }

    // --- Session-state facades (issue #87 major-9) ---

    /// Stores the latest `want.parameters` JSON from `onNewWant`.
    /// Compatibility facade: writes the primary instance's entry (window id 0).
    pub fn store_want_parameters(&self, json: &str) {
        self.store_want_parameters_for_window(0, json);
    }

    /// Stores the latest `want.parameters` JSON for the UIAbility instance that
    /// owns `window_id`. Called by the `on_new_want` lifecycle closure.
    pub fn store_want_parameters_for_window(&self, window_id: i64, json: &str) {
        match self.inner.write() {
            Ok(mut inner) => {
                inner.want_parameters.insert(window_id, json.to_string());
            }
            Err(e) => crate::error!(
                "OpenHarmonyApp lock poisoned in store_want_parameters: {}",
                e
            ),
        }
    }

    /// Takes the `want.parameters` JSON stored for `window_id` (draining that
    /// entry). A second call for the same instance returns `""` until the next
    /// `onNewWant` stores a fresh value. Consumed by the `plugin-deep-link`
    /// facade (`DeepLinkClient`).
    pub fn take_want_parameters_for_window(&self, window_id: i64) -> String {
        self.inner
            .write()
            .map(|mut inner| inner.want_parameters.remove(&window_id).unwrap_or_default())
            .unwrap_or_default()
    }

    /// Primary-instance (window id 0) variant of
    /// [`take_want_parameters_for_window`](Self::take_want_parameters_for_window).
    pub fn take_want_parameters(&self) -> String {
        self.take_want_parameters_for_window(0)
    }

    /// Stores the initial `want.uri` from `onCreate` (cold start).
    /// Compatibility facade: writes the primary instance's entry (window id 0).
    pub fn store_initial_want_uri(&self, uri: &str) {
        self.store_initial_want_uri_for_window(0, uri);
    }

    /// Stores the initial `want.uri` for the UIAbility instance that owns
    /// `window_id`. Called by the `onAbilityCreateWithWant` lifecycle closure.
    pub fn store_initial_want_uri_for_window(&self, window_id: i64, uri: &str) {
        match self.inner.write() {
            Ok(mut inner) => {
                inner.initial_want_uris.insert(window_id, uri.to_string());
            }
            Err(e) => {
                crate::error!(
                    "OpenHarmonyApp lock poisoned in store_initial_want_uri: {}",
                    e
                )
            }
        }
    }

    /// Takes the initial `want.uri` stored for `window_id` (draining that
    /// entry). Consumed by the `plugin-deep-link` facade to surface the
    /// cold-start deep link of the calling window.
    pub fn take_initial_want_uri_for_window(&self, window_id: i64) -> String {
        self.inner
            .write()
            .map(|mut inner| {
                inner
                    .initial_want_uris
                    .remove(&window_id)
                    .unwrap_or_default()
            })
            .unwrap_or_default()
    }

    /// Primary-instance (window id 0) variant of
    /// [`take_initial_want_uri_for_window`](Self::take_initial_want_uri_for_window).
    pub fn take_initial_want_uri(&self) -> String {
        self.take_initial_want_uri_for_window(0)
    }

    /// Stores the continuation signal from a lifecycle callback.
    ///
    /// Thin delegate to the module-level [`store_continuation`] so the app
    /// handle and the `plugin-continuation` facade observe the SAME launch
    /// state (see the free function for the clear-on-false contract). Retained
    /// for API compatibility with the pre-multi-UIIAbility facade.
    pub fn store_continuation(&self, is_continuation: bool, parameters_json: &str) {
        store_continuation(is_continuation, parameters_json);
    }

    /// Returns whether the current launch is an app-continuation restore.
    /// Peek-only. Delegates to the module-level [`is_continuation_restore`].
    pub fn is_continuation_restore(&self) -> bool {
        is_continuation_restore()
    }

    /// Takes the continuation payload JSON (draining the stored value).
    /// Delegates to the module-level [`take_continuation_data`].
    pub fn take_continuation_data(&self) -> String {
        take_continuation_data()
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
                // Pair-out with `set_window_rects` (review R14): the outer,
                // drawable and avoid-area entries leave together when the
                // sub-window's render surface is released.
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

    #[doc(hidden)]
    pub fn dispatch_sub_window_closed(&self, window_id: i64) {
        if let Some(ref mut handler) = *self.event_loop.borrow_mut() {
            handler(Event::SubWindowClosed(window_id));
        }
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

    /// Dispatches a synchronous ArkTS platform callback into the bridge
    /// main-thread endpoint (generated-code port; see `on_bridge_sync_event`).
    #[doc(hidden)]
    pub fn dispatch_bridge_main_thread_event<'env>(
        &self,
        event: BridgeMainThreadEvent<'env>,
    ) -> Result<napi_ohos::bindgen_prelude::Unknown<'env>> {
        self.bridge_plugins.dispatch_main_thread_event(event)
    }

    /// Forwards an ArkTS-only lifecycle transition (UI-context readiness) to
    /// the registered plugins (generated-code port; see `on_bridge_lifecycle`).
    #[doc(hidden)]
    pub fn dispatch_plugin_lifecycle(&self, event: PluginLifecycleEvent) -> Result<()> {
        self.bridge_plugins.dispatch_lifecycle(event)
    }

    /// Tears down every per-window registry entry for a destroyed UIAbility
    /// instance (design.md D13): the D7 handshake entry, the D9 want-URI
    /// storage, the label -> id registry and the cached window rects. Called
    /// from the `on_ability_destroy` lifecycle callback after
    /// `AbilityDestroyed` has been dispatched to bridge plugins (which drop
    /// the session partition themselves).
    ///
    /// Sub-windows never reach this path -- they are torn down through
    /// `notify_window_close` -> the downstream runtime's `Destroyed` --
    /// and window ids are monotonic (never reused), so removing by id
    /// cannot touch a live window. The primary (id 0) also passes
    /// through on process exit: harmless, its handshake entry never
    /// existed and `release_render_owner` already cleared its rect.
    ///
    /// The rect teardown removes both tables together: the outer
    /// (`window_rects`) and drawable (`inner_rects`) snapshots for this id leave
    /// with the id, and because ids are monotonic and never reused the paired
    /// removal cannot touch a live window.
    pub fn unregister_ui_ability_state(&self, window_id: i64) {
        // The D7 handshake registry lives behind the `window` feature.
        #[cfg(feature = "window")]
        let pending_len = crate::window::unregister_pending_ui_ability(window_id);
        #[cfg(not(feature = "window"))]
        let pending_len = 0;
        unregister_window_label(window_id);
        let mut want_params_len = 0;
        let mut want_uris_len = 0;
        if let Ok(mut inner) = self.inner.write() {
            inner.window_rects.remove(&window_id);
            inner.inner_rects.remove(&window_id);
            inner.avoid_areas.retain(|(id, _), _| *id != window_id);
            // D13: drop launch state the instance never drained (the
            // lazy-take accessors only clear on read). Ids are never
            // reused, so this cannot race a live instance.
            inner.want_parameters.remove(&window_id);
            inner.initial_want_uris.remove(&window_id);
            want_params_len = inner.want_parameters.len();
            want_uris_len = inner.initial_want_uris.len();
        }
        // Registry-size observability for the teardown path: log AFTER the
        // mutations and outside any lock (lock discipline -- see
        // set_ui_ability_waker). Debug level: per-window teardown is routine.
        crate::debug!(
            "unregister_ui_ability_state id={} — pending={} want_params={} want_uris={}",
            window_id,
            pending_len,
            want_params_len,
            want_uris_len
        );
    }

    pub(crate) fn begin_bridge_session(
        &self,
        owner: &str,
        runtime: BridgeRuntime,
        main_thread_endpoint: MainThreadBridgeEndpoint,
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
            if let Ok(mut inner) = self.inner.write() {
                inner.set_init_context(AbilityInitContext::default());
            }
        }
    }

    /// Shows the soft keyboard for the focused text input.
    ///
    /// Guards against re-entrant invocation with the `is_keyboard_show`
    /// mutex and is a no-op when no IME has been attached to this module
    /// (no `attach_ime` call from the generated entry or tests).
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

    /// Hides the soft keyboard.
    ///
    /// Same re-entrancy guard and no-IME no-op behavior as
    /// [`OpenHarmonyApp::show_keyboard`].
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
    /// Creates a [`OpenHarmonyWaker`] bound to this app's waker slot.
    ///
    /// The slot lives on the app wrapper rather than the inner state so
    /// that `wake()` always reads the *current* TSFN (live-read rationale
    /// in `waker.rs`); the returned handle stays valid across UIAbility
    /// restarts that swap the underlying `ThreadsafeFunction`.
    pub fn create_waker(&self) -> OpenHarmonyWaker {
        // The waker slot lives on the app (wrapper), not the inner state --
        // see `waker.rs` for the live-read rationale.
        OpenHarmonyWaker::from_slot(self.waker.clone())
    }
    /// Returns the current UI configuration snapshot (color mode, direction,
    /// screen density, font scale).
    ///
    /// The snapshot is refreshed by the ArkTS `onConfigurationUpdate`
    /// callback; callers see the values from the most recent callback.
    pub fn config(&self) -> Configuration {
        self.inner.read().unwrap().config()
    }
    /// Returns the content rect of the primary window in physical px.
    ///
    /// Empty (`0,0,0,0`) until the first `windowRectChange` callback fires;
    /// per-window variants: [`OpenHarmonyApp::window_rect_for`].
    pub fn content_rect(&self) -> Rect {
        self.inner.read().unwrap().content_rect()
    }

    /// Per-window rect lookup (key = windowId; 0 = main window). See
    /// OpenHarmonyAppInner::window_rect_for. Used by tao's inner_size/outer_position/etc
    /// so each window reads its own rect instead of sharing a single field.
    pub fn window_rect_for(&self, window_id: i64) -> Rect {
        self.inner.read().unwrap().window_rect_for(window_id)
    }

    /// Store one rect-change event's outer rect AND drawable-rect snapshot for a
    /// window under ONE RwLock write acquisition (issue Eulogizethesun/tauri#97)
    /// -- the pair from a single event can never be observed torn by a concurrent
    /// `inner_rect_for`. `drawable = None` (the wrap's drawableRect read failed)
    /// still stores the outer rect -- an older HAR host never pushes a drawable,
    /// and skipping the outer kept its rects at (0,0,0,0) -- while the previous
    /// drawable snapshot stays until the next readable event (pair-in/pair-out
    /// applies to the drawable table only, review R14). Called from the
    /// `window_rect_change` lifecycle closure with the windowId parsed from the
    /// ArkTS-wrapped options.
    pub fn set_window_rects(&self, window_id: i64, outer: Rect, drawable: Option<Rect>) {
        self.inner
            .write()
            .unwrap()
            .set_window_rects(window_id, outer, drawable);
    }

    /// Last known cursor position in physical px (screen-global vp fed by the
    /// ArkTS `onMouse` handlers x current scale -- ohos-cursor-passthrough D1).
    /// Issue #87 major-10: the f64-bit-packed `CURSOR_POSITION_X/Y` statics are
    /// an implementation detail -- consumers read them through this method
    /// instead of unpacking the bits by hand.
    ///
    /// Untracked fail-safe contract (ohos-cursor-passthrough D3; spec
    /// "cold start, never fed -> reject"): when NO feed was ever recorded the
    /// read is the typed
    /// [`CursorUntracked`] error -- NOT the (0,0) zero-init sentinel, which is
    /// indistinguishable from a real screen-origin feed and would let a
    /// hit-test "succeed" on garbage. `Ok` therefore always equals a real fed
    /// screen-global coordinate. tao maps the error to
    /// `ExternalError::NotSupported`; runtime-wry turns that into
    /// `FailedToGetCursorPosition`, so the tauri command -- and the JS
    /// `cursorPosition()` promise -- reject.
    pub fn cursor_position(&self) -> std::result::Result<(f64, f64), CursorUntracked> {
        // Memory-order discipline (task 2.1, mandatory): the Acquire load of
        // EVER_FED must precede the X/Y loads. Paired with the feed-side
        // ordering (X.store(Relaxed) -> Y.store(Relaxed) -> EVER_FED
        // .store(true, Release)) this guarantees: observing ever_fed=true
        // makes that feed's (and any earlier feed's) X/Y values visible to
        // this reader. Without it a concurrent first feed could yield
        // ever_fed=true with stale (0,0) X/Y -- returning the very sentinel
        // `Ok((0,0))` this contract removes.
        let ever_fed = EVER_FED.load(std::sync::atomic::Ordering::Acquire);
        // Explicit `std::result::Result` (same pattern as `set_cursor_grab`):
        // the napi `Result` alias in scope would wrap the error in
        // `napi::Error<CursorUntracked>` and demand an `AsRef<str>` bound --
        // this error stays a typed value for tao to map, it never crosses
        // the NAPI boundary itself.
        cursor_position_with(
            ever_fed,
            f64::from_bits(CURSOR_POSITION_X.load(std::sync::atomic::Ordering::Relaxed)),
            f64::from_bits(CURSOR_POSITION_Y.load(std::sync::atomic::Ordering::Relaxed)),
            self.scale(),
        )
    }

    /// Inner (content-area) rect for the given window, in physical px (issue
    /// Eulogizethesun/tauri#97). Composed from two system snapshots pushed by the
    /// same `windowRectChange` event -- the WM rect (outer) and the drawable rect
    /// (system-defined inner, position relative to the window) -- read under ONE lock so
    /// they can't tear. The former hand-rolled `window_rect - latched decor`
    /// conversion (and its estimate) is gone: the size/offset comes from the
    /// system's own drawableRect.
    ///
    /// Semantics:
    /// - `left/top` = window position + drawable offset (below the title bar on
    ///   decorated windows; (0,0) for sub-windows)
    /// - `width`/`height` = drawable (content) area size
    ///
    /// Fallback: the ArkTS side seeds both snapshots right after content load
    /// (review R13), but `set_window_rects` stores the outer even when an event
    /// carried no drawable (`drawable = None`, e.g. an older HAR host that never
    /// pushes drawableRect), so "outer present, drawable absent" IS reachable in
    /// production -- the `None` arm below returns the outer rect as-is (decor
    /// assumed 0) until the first readable drawable event. Before the first
    /// readable event both lookups return `(0,0,0,0)`. A
    /// runtime decor change that fires no windowRectChange leaves the snapshot
    /// stale until the next rect change; re-reading/re-setting inner size after
    /// such changes is the caller's responsibility (per issue #97, compensation
    /// duty belongs to the app).
    pub fn inner_rect_for(&self, window_id: i64) -> Rect {
        self.inner
            .read()
            .map(|inner| inner.inner_rect_for(window_id))
            .unwrap_or_default()
    }

    /// Outer (WM) rect for the given window, in physical px -- the raw
    /// `windowRectChange` payload; `(0,0,0,0)` before the first callback fires.
    pub fn outer_rect_for(&self, window_id: i64) -> Rect {
        self.window_rect_for(window_id)
    }

    /// Returns the primary window's latest system avoid-area snapshot for one area type.
    ///
    /// `None` before the ArkTS side has delivered any `onAvoidAreaChange`
    /// payload for `area_type`. Per-window accessor:
    /// [`OpenHarmonyApp::avoid_area_for`].
    pub fn avoid_area(&self, area_type: AvoidAreaType) -> Option<AvoidArea> {
        self.inner.read().unwrap().avoid_area(area_type)
    }

    /// Returns one window's latest system avoid-area snapshot for one area type.
    ///
    /// `None` before the ArkTS side has delivered any `onAvoidAreaChange`
    /// payload for that `(window_id, area_type)` pair.
    pub fn avoid_area_for(&self, window_id: i64, area_type: AvoidAreaType) -> Option<AvoidArea> {
        self.inner
            .read()
            .unwrap()
            .avoid_area_for(window_id, area_type)
    }

    /// Returns the primary window's latest avoid-area map (all known area types).
    ///
    /// Populated by ArkTS `onAvoidAreaChange` callbacks; see
    /// [`OpenHarmonyApp::avoid_area`] for the per-type accessor and
    /// [`OpenHarmonyApp::avoid_area_for`] for other windows.
    pub fn avoid_areas(&self) -> HashMap<AvoidAreaType, AvoidArea> {
        self.inner.read().unwrap().avoid_areas()
    }
    /// Returns the raw native window handle registered by the render node.
    ///
    /// `None` before the XComponent surface is created (and after it is
    /// destroyed). The handle is only valid for use on the main thread.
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

    /// Installs the app-wide event loop handler and enters the loop.
    ///
    /// All UIAbility instances of one app share a single event loop by
    /// design (multi-UIAbility NG4): the first `run_loop` call wins and
    /// installs the handler; a second call on the same app logs an error
    /// and keeps the original handler (per-app latch, design.md D10 --
    /// replaces the old process-global silent no-op).
    ///
    /// The handler must be `'static` because it is stored in the
    /// `Box<dyn FnMut(Event)>` slot without lifetime erasure, so it cannot
    /// borrow from `self` or any non-`'static` data.
    pub fn run_loop<F: FnMut(Event) + 'static>(&self, event_handle: F) {
        // Per-app latch (design.md D10, openspec multi-uiability-windows --
        // replaces the old process-global HAS_EVENT silent no-op). All
        // UIAbility instances of one app share ONE event loop by design
        // (NG4): a second run_loop call means a caller mis-assumed one loop
        // per instance. Keep the first handler (the shared loop stays
        // coherent) but make the anomaly visible instead of silent.
        if self.event_loop_installed.load(Ordering::SeqCst) {
            crate::error!(
                "run_loop called twice on the same OpenHarmonyApp — keeping the first \
                 handler (multi-UIAbility instances share one app/event loop, NG4)"
            );
            return;
        }

        // The handler is required to be `'static` (no borrows of `self` or other
        // non-'static data), so it can be stored in the `Box<dyn FnMut(Event)>`
        // slot without any lifetime erasure. The latch ensures `run_loop`
        // installs exactly one handler and the app outlives all event
        // dispatch.
        let static_handler: Box<dyn FnMut(Event) + 'static> = Box::new(event_handle);
        self.event_loop.replace(Some(static_handler));
        self.event_loop_installed.store(true, Ordering::SeqCst);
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
// `attached_ime: Arc<Cell<Option<i64>>>`. `Cell` is not thread-safe, so its
// main-thread-only access is load-bearing: every `attached_ime` read/write sits
// on a path that starts with `ensure_input_main_thread()`. Soundness invariants
// upheld:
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
//    `Arc<Mutex>` guards -- there is no `&mut` aliasing of `OpenHarmonyAppInner`.
//
// This impl cannot be removed yet: `tauri/crates/tauri/src/ohos.rs:33` holds a
// `static APP: Mutex<Option<OpenHarmonyApp>>` (requires `Send`), and
// `crates/derive/src/lib.rs:98-99` constructs a `LazyLock<OpenHarmonyApp>` (requires
// `Send + Sync`). Fully eliminating the unsafe impl would require splitting the
// native handles out of `OpenHarmonyAppInner` into a main-thread-only /
// thread-local structure -- tracked as future work.
unsafe impl Send for OpenHarmonyApp {}
unsafe impl Sync for OpenHarmonyApp {}

/// `true` when the host device is a 2-in-1 / PC-class OHOS device (as opposed
/// to a phone/tablet). The generated entry uses this to gate desktop-only
/// behaviors (e.g. tray-style window chrome); see the `#[ability]` derive.
///
/// Delegates to [`crate::is_desktop_form`] so the Rust-side and ArkTS-side
/// probes share one definition (build-time `cfg(desktop)` OR runtime
/// 2in1/pc device type).
#[napi]
pub fn is_desktop_device() -> bool {
    crate::is_desktop_form()
}

// ─── Native-module globals (NAPI-entry-point state) ────────────────────────────
// SINGLE-SESSION PER NATIVE MODULE (issue #87 major-9): every static in
// this section is written by a `#[napi]` free function — an entry point with no
// receiver, so the state must live at module scope. The NAPI writer receives no
// app handle from ArkTS, which is why these CANNOT migrate into
// `OpenHarmonyAppInner` like the want/continuation session state did without
// extending the ABI. Each loaded native module owns its queue and app instance.
// Multiple windows of that app share the queue and route by logical window ID;
// independent sessions cannot share the same module concurrently. This is a
// framework ownership constraint, not a one-UIAbility-per-process platform limit.
// Do not add new statics here without an equivalent NAPI constraint.

/// Global queue for pending window close requests from ArkTS.
/// When ArkTS intercepts a close-window URL, it pushes the OHOS window ID here
/// instead of directly destroying the window. The runtime event loop drains this
/// queue and processes closes through the proper Rust lifecycle
/// (close-requested -> destroyed lifecycle, defined by the embedding runtime).
static PENDING_WINDOW_CLOSES: Mutex<Vec<i32>> = Mutex::new(Vec::new());

/// NAPI function called from ArkTS to request a window close.
/// This queues the OHOS window ID for processing by the Rust event loop,
/// ensuring proper lifecycle events (close-requested, destroyed) are emitted.
///
/// Timing: ArkTS calls this synchronously before `destroyWindow()` (async).
/// The Rust event loop drains the queue at the start of the next iteration,
/// processing window IDs before the async OHOS destruction completes.
/// The Rust side only uses the ID to look up the matching window --
/// it never accesses the OHOS window object directly, so destroyed windows are safe.
#[napi]
pub fn notify_window_close(window_id: i32) {
    match PENDING_WINDOW_CLOSES.lock() {
        Ok(mut queue) => queue.push(window_id),
        Err(poisoned) => {
            crate::warn!(
                "[OHOS] PENDING_WINDOW_CLOSES mutex poisoned, recovering. window_id={}",
                window_id
            );
            poisoned.into_inner().push(window_id);
        }
    }
    // Wake the embedding runtime's event loop so it drains the queue promptly.
    // Without this, a sub-window close produces no `MainEvent` to drive the next
    // iteration, so the queued close (and the downstream `CloseRequested` ->
    // `Destroyed` events) would sit undrained indefinitely. The main-window
    // path wakes via `tao::EventLoopProxy::send_event` → `waker.wake()`; this
    // mirrors that for the NAPI-driven sub-window path. `OpenHarmonyWaker::new()`
    // reads the global `WAKER` live at `wake()` time (see `waker.rs`), so it is
    // safe even though `create_lifecycle_handle` may not have run yet — a no-op
    // wake leaves the close queued for a later iteration.
    OpenHarmonyWaker::new().wake();
}

/// Drain all pending window close requests.
/// Called by the runtime event loop to process queued closes.
///
/// OHOS close-window events carry the real OS window ID via this queue,
/// because the event system does not propagate window identity through the
/// normal event channel. The runtime drains this queue each iteration and
/// matches the IDs to its internal window registry.
pub fn drain_pending_window_closes() -> Vec<i32> {
    PENDING_WINDOW_CLOSES
        .lock()
        .map(|mut q| q.drain(..).collect())
        .unwrap_or_default()
}

// --- Cursor position tracking ---------------------------------------------
// ArkTS `onMouse` handlers (MainPage AND SubWindowPage -- ohos-cursor-passthrough
// D2) call `update_cursor_position` via NAPI because the NDK
// `DispatchMouseEvent` path does not fire while the cursor is over the
// WebView (which covers the window). tao's `cursor_position()` reads these
// atomics. Dropped during the pluginize refactor (restored from 5941dfb).

/// Last known cursor X position, in **screen-global vp** (f64 stored as u64
/// bits; ohos-cursor-passthrough D1 -- the fed value is the ArkUI event's
/// `displayX`/`globalDisplayX`, i.e. device-screen-frame, NOT
/// component-relative). Read through [`OpenHarmonyApp::cursor_position`].
pub(crate) static CURSOR_POSITION_X: std::sync::atomic::AtomicU64 =
    std::sync::atomic::AtomicU64::new(0);

/// Last known cursor Y position, in **screen-global vp** (f64 stored as u64
/// bits). Read through [`OpenHarmonyApp::cursor_position`].
pub(crate) static CURSOR_POSITION_Y: std::sync::atomic::AtomicU64 =
    std::sync::atomic::AtomicU64::new(0);

/// Whether ANY feed was ever recorded (ohos-cursor-passthrough D3). The
/// (0,0) zero-init of the X/Y statics is indistinguishable from a real
/// screen-origin feed, so "untracked" is carried by this flag instead: until
/// it is set, `cursor_position` fails with [`CursorUntracked`].
pub(crate) static EVER_FED: std::sync::atomic::AtomicBool =
    std::sync::atomic::AtomicBool::new(false);

/// NAPI function called from the ArkTS `onMouse` handlers (Move/Press) to
/// update the tracked cursor position. Coordinates are **screen-global vp**
/// (the event's `displayX`/`globalDisplayX` -- ohos-cursor-passthrough D1;
/// the NAPI signature is unchanged, only the value semantics were upgraded
/// from MainPage-component-relative to screen-global).
///
/// Memory-order discipline (task 2.1, mandatory): X -> Y -> EVER_FED(Release).
/// The Release store is placed AFTER the X/Y stores so a reader that
/// observes `ever_fed=true` (Acquire) also sees this feed's X/Y values --
/// without the ordering, a concurrent first feed could produce
/// `Ok((0,0))`, the exact sentinel the untracked contract removes. The X/Y
/// pair itself can still tear under concurrent feeds (new X with old Y);
/// that is a pre-existing property of the two-statics layout, the hit-test
/// tolerance absorbs it, and collapsing into a single packed atomic is the
/// documented alternative (not taken here).
#[napi]
pub fn update_cursor_position(x: f64, y: f64) {
    CURSOR_POSITION_X.store(x.to_bits(), std::sync::atomic::Ordering::Relaxed);
    CURSOR_POSITION_Y.store(y.to_bits(), std::sync::atomic::Ordering::Relaxed);
    EVER_FED.store(true, std::sync::atomic::Ordering::Release);
}

/// Typed "no feed ever recorded" error for [`OpenHarmonyApp::cursor_position`]
/// (ohos-cursor-passthrough D3). Unit-like by design: it carries no payload --
/// the only fact it encodes is "untracked" -- and tao maps it 1:1 onto
/// `ExternalError::NotSupported` (the section 1.5 error-conversion constraint: one
/// variant, no wrapping).
#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub struct CursorUntracked;

/// Pure cursor read-out (ohos-cursor-passthrough 2.1): tracked feed ->
/// screen-global vp x scale = global physical px (the tao upstream semantic,
/// Windows `GetCursorPos`); never-fed -> typed [`CursorUntracked`] error.
/// Split from [`OpenHarmonyApp::cursor_position`] so both branches are UT-able
/// without touching the process statics (device UT constraint: OHOS UTs can
/// only exercise pure functions). `pub(crate)` -- the only cross-crate consumer
/// (tao) reads through `OpenHarmonyApp::cursor_position` and only needs
/// [`CursorUntracked`] public (audit round 1 suggestion).
pub(crate) fn cursor_position_with(
    ever_fed: bool,
    x_vp: f64,
    y_vp: f64,
    scale: f32,
) -> std::result::Result<(f64, f64), CursorUntracked> {
    if !ever_fed {
        return Err(CursorUntracked);
    }
    let s = scale as f64;
    Ok((x_vp * s, y_vp * s))
}

/// Global queue for pending window status changes from ArkTS
/// (`windowStatusChange` callbacks -- maximize/minimize/fullscreen/floating).
/// The runtime event loop drains this queue and feeds each (window_id, status)
/// into tao's `apply_window_status` mirror bits.
/// Ported from upstream PR#45 (fc8c3cf/a052d3f): status sync via NAPI direct call
/// (not the old ArkHelper channel), so the port is verbatim.
static PENDING_WINDOW_STATUS: Mutex<Vec<(i32, i32)>> = Mutex::new(Vec::new());

/// NAPI function called from ArkTS `windowStatusChange` callbacks to report a
/// window status change. Queues (window_id, status) for the Rust event loop.
///
/// `status` is the raw OHOS `WindowStatusType` value (transparently forwarded):
/// FULL_SCREEN=1, MAXIMIZE=2, MINIMIZE=3, FLOATING=4, SPLIT_SCREEN=5.
/// Semantic decoding happens on the tao side (`apply_window_status`); this layer
/// only transports the integer.
#[napi]
pub fn notify_window_status(window_id: i32, status: i32) {
    match PENDING_WINDOW_STATUS.lock() {
        Ok(mut queue) => queue.push((window_id, status)),
        Err(poisoned) => {
            crate::warn!(
                "[OHOS] PENDING_WINDOW_STATUS mutex poisoned, recovering. window_id={} status={}",
                window_id,
                status
            );
            poisoned.into_inner().push((window_id, status));
        }
    }
    // Wake the embedding runtime's event loop so the queued status drains on the
    // next pass instead of sitting until an unrelated event — same discipline as
    // `notify_window_close` (whose comment explains the waker aliasing); tao only
    // drains at the start of an iteration, so a sub-window status edge arriving
    // while the loop is idle would otherwise be delayed indefinitely.
    OpenHarmonyWaker::new().wake();
}

/// Drain all pending window status changes.
/// Called by tao's OHOS event loop (alongside `drain_pending_window_closes`)
/// to feed system window status back into tao mirror bits.
pub fn drain_pending_window_status() -> Vec<(i32, i32)> {
    PENDING_WINDOW_STATUS
        .lock()
        .map(|mut q| q.drain(..).collect())
        .unwrap_or_default()
}

/// Global queue for pending window focus transitions from ArkTS (#180(1):
/// `win.on('windowEvent')` WINDOW_ACTIVE/WINDOW_INACTIVE collection --
/// `windowFocusChange` is absent from the local DevEco SDK `@ohos.window.d.ts`
/// overload table, so the `WindowEventType` enum behind the `'windowEvent'`
/// event (@since 10; @since 11 crossplatform/atomicservice) is the equivalent
/// signal). The runtime event loop drains this queue and feeds each
/// (window_id, focused) transition into tao's `LAST_FOCUSED_WINDOW_ID`
/// change-edge guard, which forwards to the existing focus paths and the
/// WindowStateMirror focused bit (p2 #173 write face).
/// Bound on the focus-transition queue. A non-Tauri consumer can run without
/// an event loop draining this queue; without a cap it would grow forever.
/// Focus states are level signals: if the cap is hit, keep the newest
/// transition of each window and drop older duplicates.
const MAX_PENDING_WINDOW_FOCUS: usize = 256;

static PENDING_WINDOW_FOCUS: Mutex<Vec<(i64, bool)>> = Mutex::new(Vec::new());

/// Push a focus transition into `queue`, preserving order while keeping the
/// newest state for each window when the cap is reached. Split from the NAPI
/// entry so the bounding contract is unit-testable.
fn push_pending_window_focus(queue: &mut Vec<(i64, bool)>, window_id: i64, focused: bool) {
    if queue.len() >= MAX_PENDING_WINDOW_FOCUS {
        // Focus is state, not an event stream: drop every queued transition
        // for this window (the new value supersedes them) before appending.
        queue.retain(|(id, _)| *id != window_id);
        // Still full of distinct windows: drop the oldest entry so the newest
        // state always lands.
        if queue.len() >= MAX_PENDING_WINDOW_FOCUS {
            let overflow = queue.len() + 1 - MAX_PENDING_WINDOW_FOCUS;
            queue.drain(..overflow);
        }
    }
    queue.push((window_id, focused));
}

/// NAPI function called from ArkTS `windowEvent` handlers to report a window
/// focus transition (wire name `notifyWindowFocus` -- `#[napi]` camelCase,
/// mirroring `notify_window_status`). Queues (window_id, focused) for the Rust
/// event loop; de-duplication happens on the tao side (edge guard), this layer
/// only transports the raw transition.
#[napi]
pub fn notify_window_focus(window_id: i64, focused: bool) {
    match PENDING_WINDOW_FOCUS.lock() {
        Ok(mut queue) => push_pending_window_focus(&mut queue, window_id, focused),
        Err(poisoned) => {
            crate::warn!(
                "[OHOS] PENDING_WINDOW_FOCUS mutex poisoned, recovering. window_id={} focused={}",
                window_id,
                focused
            );
            push_pending_window_focus(&mut poisoned.into_inner(), window_id, focused);
        }
    }
    // Wake the embedding runtime's event loop so the queued focus transition
    // drains promptly (see `notify_window_status` above) — otherwise a
    // sub-window focus edge arriving while the loop is idle leaves a stale
    // focused mirror until the next unrelated event.
    crate::waker::wake_installed_app();
}

/// Drain all pending window focus transitions.
/// Called by the tao OHOS event loop (alongside `drain_pending_window_status`)
/// so sub-window focus edges reach the same mirror bits the stage path
/// uses (spec ohos-window-focus-state: both paths share one de-dup guard).
pub fn drain_pending_window_focus() -> Vec<(i64, bool)> {
    PENDING_WINDOW_FOCUS
        .lock()
        .map(|mut q| q.drain(..).collect())
        .unwrap_or_default()
}

/// Save-side handle passed with [`Event::SaveState`]; the handler stores the
/// state bytes the system should persist for this ability instance.
#[derive(Clone)]
pub struct SaveSaver<'a> {
    pub(crate) app: &'a OpenHarmonyApp,
}

impl<'a> SaveSaver<'a> {
    /// Stores the state bytes to persist for this ability instance.
    pub fn save(&self, state: Vec<u8>) {
        self.app.save(state);
    }
}

/// Load-side handle passed with [`Event::Resume`]; the handler reads the state
/// bytes persisted by a previous session (when restoring).
#[derive(Clone)]
pub struct SaveLoader<'a> {
    pub(crate) app: &'a OpenHarmonyApp,
}

impl<'a> SaveLoader<'a> {
    /// Loads the persisted state bytes, or `None` when nothing was saved.
    pub fn load(&self) -> Option<Vec<u8>> {
        self.app.load()
    }
}

// --- want.parameters / initial want.uri storage ---
// Stored on `OpenHarmonyAppInner` (see its fields); no module-level maps: the
// lifecycle closures and the deep-link facade share one app clone, and app
// scoping keeps native modules isolated from each other's launches.

// --- window label -> id registry (deep-link per-instance resolution, D9) ---

/// Maps tauri window labels to their pre-allocated UIAbility window ids.
///
/// `start_ui_ability` records every label it spawns so the deep-link facade can
/// resolve a calling `Window`'s label back to its instance's want-URI storage.
/// The primary window is never inserted at runtime: `window_id_for_label`
/// resolves unknown labels to id 0 (`unwrap_or(0)`), which doubles as the
/// fallback for the un-spawned "main" label -- matching single-instance
/// behavior.
static WINDOW_ID_BY_LABEL: LazyLock<Mutex<HashMap<String, i64>>> =
    LazyLock::new(|| Mutex::new(HashMap::new()));

/// Records (or overwrites) the window id owned by `label`, returning the id the
/// label previously resolved to (if any).
///
/// The label map holds one binding per label, so a caller spawning a window
/// with an already-live label overwrites the live window's binding; the
/// returned value lets it restore that binding if the spawn fails (#137 review:
/// a failed rollback must not orphan a same-label live window).
pub fn register_window_label(label: &str, window_id: i64) -> Option<i64> {
    match WINDOW_ID_BY_LABEL.lock() {
        Ok(mut labels) => labels.insert(label.to_owned(), window_id),
        Err(e) => {
            crate::error!("WINDOW_ID_BY_LABEL mutex poisoned in store: {}", e);
            None
        }
    }
}

/// Resolves the window id previously registered for `label` (primary = 0 when
/// the label was never registered, matching single-instance behavior).
pub fn window_id_for_label(label: &str) -> i64 {
    WINDOW_ID_BY_LABEL
        .lock()
        .map(|labels| labels.get(label).copied().unwrap_or(0))
        .unwrap_or(0)
}

/// Rolls back a failed spawn's label binding in one critical section.
///
/// The binding is undone only while `window_id` is still the label's current
/// owner (compare-and-swap): a newer spawn of the same label must not be
/// orphaned by a late rollback. On a match, the label is removed when
/// `previous_id` is `None` (fresh label — otherwise the dead id would leak
/// until process exit) or restored to `previous_id` when a different,
/// still-live window owned it before this spawn. Compare and write happen under
/// the same lock, closing the check-then-write race between concurrent
/// spawn/rollback threads. Returns `true` when the binding was rolled back.
pub fn rollback_window_label(label: &str, window_id: i64, previous_id: Option<i64>) -> bool {
    let mut labels = match WINDOW_ID_BY_LABEL.lock() {
        Ok(labels) => labels,
        Err(e) => {
            crate::error!("WINDOW_ID_BY_LABEL mutex poisoned in rollback: {}", e);
            return false;
        }
    };
    if labels.get(label).copied() != Some(window_id) {
        return false;
    }
    match previous_id.filter(|previous| *previous != window_id) {
        Some(previous) => {
            labels.insert(label.to_owned(), previous);
        }
        None => {
            labels.remove(label);
        }
    }
    true
}

/// Removes the label -> id entry for a destroyed UIAbility instance (design.md
/// D13). The map is keyed by label, so scan for our id -- the registry holds at
/// most one entry per live spawned window.
///
/// Direction note (audit of the E4 plan): after removal, a late
/// `window_id_for_label` for the dead label resolves to 0 and would read the
/// primary's memo. A call arriving from a destroyed window's webview is
/// unreachable in practice, and keeping stale entries breaks the leak check.
pub fn unregister_window_label(window_id: i64) {
    if let Ok(mut labels) = WINDOW_ID_BY_LABEL.lock() {
        labels.retain(|_, id| *id != window_id);
    }
}

// --- app-continuation storage (launchReason === CONTINUATION restore) ---

/// Marks whether the current launch is an app-continuation restore.
///
/// Peek-only (never drained): queries are idempotent and can be repeated
/// without consuming the continuation payload.
pub(crate) static CONTINUATION_RESTORE: Mutex<bool> = Mutex::new(false);

/// Stores the continuation payload JSON (`want.parameters`) from a
/// continuation-restore launch (cold start `onCreate` or warm `onNewWant`).
pub(crate) static CONTINUATION_DATA: Mutex<String> = Mutex::new(String::new());

/// Stores the continuation signal from a lifecycle callback.
///
/// `is_continuation == true` writes both the flag and the payload (passed
/// through verbatim -- the wantParam schema is an application-level contract).
/// `is_continuation == false` clears both: the statics survive across Ability
/// instances, so a plain relaunch must not observe the previous session's
/// continuation payload.
///
/// Public (not `pub(crate)`) because the `OpenHarmonyApp` methods of the same
/// name delegate here and the `plugin-continuation` crate's unit tests drive
/// the statics directly; production callers are the lifecycle closures.
pub fn store_continuation(is_continuation: bool, parameters_json: &str) {
    if let (Ok(mut flag), Ok(mut data)) = (CONTINUATION_RESTORE.lock(), CONTINUATION_DATA.lock()) {
        *flag = is_continuation;
        *data = if is_continuation {
            parameters_json.to_string()
        } else {
            String::new()
        };
    } else {
        crate::error!("continuation mutex poisoned in store");
    }
}

/// Returns whether the current launch is an app-continuation restore.
///
/// Peek-only: does not consume [`take_continuation_data`], safe to call
/// repeatedly. Consumed by the `plugin-continuation` facade
/// (`ContinuationClient`).
pub fn is_continuation_restore() -> bool {
    CONTINUATION_RESTORE.lock().map(|f| *f).unwrap_or(false)
}

/// Takes the continuation payload JSON (draining the stored value).
///
/// Safe to call from any thread. The value is consumed (replaced with an empty
/// `String`), so a second call returns `""` -- empty also means the launch was
/// not a continuation restore. Consumed by the `plugin-continuation` facade
/// (`ContinuationClient`).
pub fn take_continuation_data() -> String {
    CONTINUATION_DATA
        .lock()
        .map(|mut d| std::mem::take(&mut *d))
        .unwrap_or_default()
}

// --- app-continuation source-side snapshot (onContinue save) ---

/// Source-side continuation snapshot, pre-registered by the application via
/// `setContinuationData` and read synchronously by the ArkTS `onContinue`
/// lifecycle callback when the system initiates a migration.
///
/// Peek-only: a cancelled migration must leave it intact so a retry reads the
/// same value. A fresh `set` overwrites.
pub(crate) static CONTINUATION_SNAPSHOT: Mutex<String> = Mutex::new(String::new());

/// Stores the source-side continuation snapshot (overwrite semantics).
///
/// `""` clears the snapshot (an empty snapshot makes `onContinue` refuse the
/// migration with MISMATCH). The production caller is the `plugin-continuation`
/// facade's `ContinuationClient::set_continuation_data`.
pub fn store_continue_snapshot(snapshot: &str) {
    if let Ok(mut snap) = CONTINUATION_SNAPSHOT.lock() {
        *snap = snapshot.to_string();
    } else {
        crate::error!("continuation snapshot mutex poisoned in store");
    }
}

/// Returns the source-side continuation snapshot without consuming it
/// (peek-only). Read by the ArkTS `onContinue` callback via the
/// `read_continue_snapshot` NAPI export below.
pub fn peek_continue_snapshot() -> String {
    CONTINUATION_SNAPSHOT
        .lock()
        .map(|s| s.clone())
        .unwrap_or_default()
}

/// NAPI function called from the ArkTS `onContinue` lifecycle callback to
/// synchronously read the source-side continuation snapshot (pre-registered
/// via `setContinuationData`). `onContinue` is a synchronous callback, so the
/// read must be a plain NAPI call -- no Promise, no bridge round-trip. Empty
/// string means "nothing registered" (the caller refuses with MISMATCH).
#[napi]
pub fn read_continue_snapshot() -> String {
    peek_continue_snapshot()
}

/// Tests for the app-continuation global statics.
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
        let _guard = lock();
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
        app.store_continuation(false, "");
    }

    #[test]
    fn test_non_continuation_launch_clears_stale_payload() {
        let _guard = lock();
        let app = OpenHarmonyApp::new();
        app.store_continuation(true, r#"{"stale":true}"#);
        // A plain relaunch stores isContinuation=false -- must clear both.
        app.store_continuation(false, r#"{}"#);
        assert!(!app.is_continuation_restore());
        assert_eq!(app.take_continuation_data(), "");
    }

    #[test]
    fn test_is_continuation_restore_idempotent() {
        let _guard = lock();
        let app = OpenHarmonyApp::new();
        app.store_continuation(true, r#"{"a":1}"#);
        assert!(app.is_continuation_restore());
        assert!(app.is_continuation_restore());
        assert!(app.is_continuation_restore());
        // Data still intact after repeated peeks.
        assert_eq!(app.take_continuation_data(), r#"{"a":1}"#);
        app.store_continuation(false, "");
    }

    #[test]
    fn test_app_facade_shares_process_continuation_state() {
        // Continuation is launch-scoped (primary instance only, NG5): the app
        // handle and the module-level free functions (which the
        // plugin-continuation facade calls) must observe ONE store, so a
        // lifecycle-written signal is readable through either path.
        let _guard = lock();
        let app = OpenHarmonyApp::new();
        store_continuation(true, r#"{"probe":"process"}"#);
        assert!(app.is_continuation_restore());
        assert_eq!(app.take_continuation_data(), r#"{"probe":"process"}"#);
        // And the app-handle write is visible to the free functions.
        app.store_continuation(true, r#"{"probe":"app"}"#);
        assert!(is_continuation_restore());
        assert_eq!(take_continuation_data(), r#"{"probe":"app"}"#);
        app.store_continuation(false, "");
    }

    // --- CONTINUATION_SNAPSHOT stays process-level (NAPI reader) ---
    // These tests share the one static, so serialize them explicitly.
    static SERIALIZE: std::sync::Mutex<()> = std::sync::Mutex::new(());

    fn lock() -> std::sync::MutexGuard<'static, ()> {
        SERIALIZE
            .lock()
            .unwrap_or_else(|poisoned| poisoned.into_inner())
    }

    #[test]
    fn test_continue_snapshot_peek_does_not_drain() {
        let _guard = lock();
        store_continue_snapshot(r#"{"route":"/editor","draft":42}"#);
        // Repeated peeks (a cancelled migration retried) read the same value.
        assert_eq!(
            peek_continue_snapshot(),
            r#"{"route":"/editor","draft":42}"#
        );
        assert_eq!(
            peek_continue_snapshot(),
            r#"{"route":"/editor","draft":42}"#
        );
        // Clean up for other tests sharing the static.
        store_continue_snapshot("");
    }

    #[test]
    fn test_continue_snapshot_overwrites() {
        let _guard = lock();
        store_continue_snapshot("first");
        store_continue_snapshot("second");
        assert_eq!(peek_continue_snapshot(), "second");
        // Clean up for other tests sharing the static.
        store_continue_snapshot("");
    }

    #[test]
    fn test_continue_snapshot_empty_clears() {
        let _guard = lock();
        store_continue_snapshot("value");
        // Empty string clears (onContinue refuses with MISMATCH on empty).
        store_continue_snapshot("");
        assert_eq!(peek_continue_snapshot(), "");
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

    #[test]
    fn test_want_state_is_app_scoped_and_per_instance() {
        // Design.md D9 + multi-module isolation: want.parameters / initial
        // want.uri live on the app handle (one per native module) and are keyed
        // by UIAbility instance (tauri window id), so two modules sharing the
        // process observe separate stores.
        let app_a = OpenHarmonyApp::new();
        let app_b = OpenHarmonyApp::new();
        app_a.store_want_parameters(r#"{"app":"a"}"#);
        app_b.store_want_parameters(r#"{"app":"b"}"#);
        app_a.store_initial_want_uri("myapp://a");
        app_b.store_initial_want_uri("myapp://b");
        assert_eq!(app_a.take_want_parameters(), r#"{"app":"a"}"#);
        assert_eq!(app_a.take_initial_want_uri(), "myapp://a");
        assert_eq!(app_b.take_want_parameters(), r#"{"app":"b"}"#);
        assert_eq!(app_b.take_initial_want_uri(), "myapp://b");
        // Per-instance isolation within one handle.
        app_a.store_want_parameters_for_window(5, r#"{"window":5}"#);
        app_a.store_initial_want_uri_for_window(5, "myapp://spawned");
        assert_eq!(app_a.take_want_parameters_for_window(5), r#"{"window":5}"#);
        assert_eq!(app_a.take_initial_want_uri_for_window(5), "myapp://spawned");
        assert_eq!(app_a.take_want_parameters_for_window(0), "");
        assert_eq!(app_a.take_initial_want_uri_for_window(0), "");
    }
}

#[cfg(test)]
mod tests {
    use super::{OpenHarmonyApp, OpenHarmonyAppInner};
    use crate::{
        cursor_position_with, update_cursor_position, AvoidArea, AvoidAreaType, CursorUntracked,
        Rect, TouchInputDelivery, CURSOR_POSITION_X, CURSOR_POSITION_Y,
    };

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
    #[cfg(feature = "window")]
    fn d13_teardown_drops_per_window_registry_entries() {
        let _guard = crate::window::lock_window_registry_test();
        use crate::window::{
            is_ui_ability_stage_ready, register_pending_ui_ability, unregister_pending_ui_ability,
        };
        use crate::{register_window_label, window_id_for_label};

        // Pending-ability handshake: once torn down the id reads as unknown, and
        // unknown ids read as "ready" (see is_ui_ability_stage_ready) -- a future
        // spawn opens a fresh entry via register_pending_ui_ability.
        register_pending_ui_ability(11);
        assert!(!is_ui_ability_stage_ready(11));
        assert_eq!(unregister_pending_ui_ability(11), 0);
        assert!(is_ui_ability_stage_ready(11));
        // Tearing down an id that never existed is a no-op.
        assert_eq!(unregister_pending_ui_ability(404), 0);

        // Want storage: the D13 teardown drains entries the instance never read
        // (the lazy-take accessors only clear on read).
        let app = OpenHarmonyApp::new();
        app.store_want_parameters_for_window(11, "{}");
        app.store_initial_want_uri_for_window(11, "tauri://never-read");
        app.unregister_ui_ability_state(11);
        assert_eq!(app.take_want_parameters_for_window(11), "");
        assert_eq!(app.take_initial_want_uri_for_window(11), "");

        // Label registry: removing our id leaves other labels untouched, and the
        // dead label resolves back to 0 (primary) -- see the direction note on
        // unregister_window_label.
        register_window_label("d13-spawned", 11);
        register_window_label("d13-other", 12);
        super::unregister_window_label(11);
        assert_eq!(window_id_for_label("d13-spawned"), 0);
        assert_eq!(window_id_for_label("d13-other"), 12);
    }

    #[test]
    fn rollback_window_label_replaces_or_clears_only_the_failed_binding() {
        use super::{register_window_label, rollback_window_label, unregister_window_label};
        use crate::window_id_for_label;

        // Fresh label: the failed spawn's binding is removed, not leaked.
        assert_eq!(register_window_label("rb-fresh", 41), None);
        assert!(rollback_window_label("rb-fresh", 41, None));
        assert_eq!(window_id_for_label("rb-fresh"), 0);

        // Displaced binding: the surviving predecessor is restored.
        register_window_label("rb-restore", 41);
        register_window_label("rb-restore", 42);
        assert!(rollback_window_label("rb-restore", 42, Some(41)));
        assert_eq!(window_id_for_label("rb-restore"), 41);

        // A newer spawn owns the label now: a stale rollback is a no-op.
        register_window_label("rb-restore", 43);
        assert!(!rollback_window_label("rb-restore", 42, Some(41)));
        assert_eq!(window_id_for_label("rb-restore"), 43);

        unregister_window_label(41);
        unregister_window_label(43);
    }

    #[test]
    fn ui_ability_teardown_pair_out_removes_both_rect_table_entries() {
        // Contract (release_render_owner note + unregister_ui_ability_state doc):
        // a spawned UIAbility instance's onAbilityDestroy path reaches
        // unregister_ui_ability_state, which removes that id's entries from the
        // per-window rect caches -- BOTH tables go out together regardless of
        // whether the last event carried a drawable. The rect entries are seeded through the
        // registry directly (same style as
        // releasing_a_component_clears_its_window_scoped_cache) because the
        // production writer is the windowRectChange lifecycle closure, which no
        // host test can drive.
        let app = super::OpenHarmonyApp::new();
        let spawned_id = 33;
        {
            let mut inner = app.inner.write().unwrap();
            inner.window_rects.insert(
                spawned_id,
                Rect {
                    top: 12,
                    left: 34,
                    width: 560,
                    height: 320,
                },
            );
            inner.inner_rects.insert(
                spawned_id,
                Rect {
                    top: 14,
                    left: 3,
                    width: 560,
                    height: 306,
                },
            );
            // A different spawned window's entries must survive this teardown
            // in BOTH tables (window ids are monotonic and removal is by id
            // only). Seeded as a near-miss pair (top/left transposed) and
            // pinned at value level, not presence-only.
            inner.window_rects.insert(
                34,
                Rect {
                    top: 1,
                    left: 2,
                    width: 3,
                    height: 4,
                },
            );
            inner.inner_rects.insert(
                34,
                Rect {
                    top: 2,
                    left: 1,
                    width: 3,
                    height: 4,
                },
            );
        }

        app.unregister_ui_ability_state(spawned_id);

        let inner = app.inner.read().unwrap();
        assert!(
            !inner.window_rects.contains_key(&spawned_id),
            "unregister_ui_ability_state must remove the destroyed UIAbility's \
             window_rects entry (id {})",
            spawned_id
        );
        assert!(
            !inner.inner_rects.contains_key(&spawned_id),
            "unregister_ui_ability_state must also remove the destroyed \
             UIAbility's inner_rects entry (id {}): set_window_rects writes \
             the outer+drawable pair into both tables together, so teardown \
             must clear them as a pair too (no bounded-leak dead entries)",
            spawned_id
        );
        assert_eq!(
            inner.window_rects.get(&34),
            Some(&Rect {
                top: 1,
                left: 2,
                width: 3,
                height: 4,
            }),
            "unregister_ui_ability_state must not touch other windows' \
             window_rects entries"
        );
        assert_eq!(
            inner.inner_rects.get(&34),
            Some(&Rect {
                top: 2,
                left: 1,
                width: 3,
                height: 4,
            }),
            "unregister_ui_ability_state must not touch other windows' \
             inner_rects entries"
        );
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
    fn deactivating_a_surface_keeps_both_rect_tables() {
        // Pin for the release_render_owner NOTE: deactivate_surface clears the
        // surface-level fields only (raw_window/rect/surface_active) and
        // intentionally does NOT reset either rect table - window_rects and
        // inner_rects entries are emptied only along their own lifecycles
        // (release_render_owner for the main-window key 0,
        // unregister_ui_ability_state for spawned UIAbility ids). Seeded the
        // same way as ui_ability_teardown_pair_out_removes_both_rect_table_entries
        // because the production writer is the windowRectChange lifecycle
        // closure, which no host test can drive.
        let mut inner = OpenHarmonyAppInner::new();
        inner.claim_render_owner("owner").unwrap();
        assert!(inner.activate_surface("owner", None, Rect::default()));

        // Seed both tables with the main window (0) and a second window (2):
        // four entries total, all of which must survive deactivation.
        inner.window_rects.insert(
            0,
            Rect {
                top: 1,
                left: 2,
                width: 3,
                height: 4,
            },
        );
        inner.inner_rects.insert(
            0,
            Rect {
                top: 5,
                left: 6,
                width: 7,
                height: 8,
            },
        );
        inner.window_rects.insert(
            2,
            Rect {
                top: 11,
                left: 12,
                width: 13,
                height: 14,
            },
        );
        inner.inner_rects.insert(
            2,
            Rect {
                top: 15,
                left: 16,
                width: 17,
                height: 18,
            },
        );

        assert!(inner.deactivate_surface("owner"));

        // All four entries survive untouched in BOTH tables - pinned at value
        // level, not presence-only: deactivation must not remove, replace, or
        // overwrite any seeded entry.
        assert_eq!(
            inner.window_rects.get(&0),
            Some(&Rect {
                top: 1,
                left: 2,
                width: 3,
                height: 4,
            }),
            "deactivate_surface must not touch window_rects: the main-window \
             (id 0) entry is emptied only by release_render_owner"
        );
        assert_eq!(
            inner.inner_rects.get(&0),
            Some(&Rect {
                top: 5,
                left: 6,
                width: 7,
                height: 8,
            }),
            "deactivate_surface must not touch inner_rects: the main-window \
             (id 0) entry is emptied only by release_render_owner"
        );
        assert_eq!(
            inner.window_rects.get(&2),
            Some(&Rect {
                top: 11,
                left: 12,
                width: 13,
                height: 14,
            }),
            "deactivate_surface must not touch window_rects: the id 2 entry \
             is emptied only along its own teardown lifecycle"
        );
        assert_eq!(
            inner.inner_rects.get(&2),
            Some(&Rect {
                top: 15,
                left: 16,
                width: 17,
                height: 18,
            }),
            "deactivate_surface must not touch inner_rects: the id 2 entry \
             is emptied only along its own teardown lifecycle"
        );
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
        // release_render_owner clears key 0 (main window) only; sub-window
        // entries are not touched by it - spawned UIAbility ids are removed
        // only by unregister_ui_ability_state (their onAbilityDestroy path),
        // and true sub-window entries have no destroy-notification path in
        // this registry at all (see the NOTE above release_render_owner).
        // Assert key 0 is gone.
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
        // Issue Eulogizethesun/tauri#97: inner reads come from the system's
        // drawableRect snapshot (pushed alongside the WM rect by the same
        // windowRectChange event), NOT from a window_rect - decor estimate.
        let mut inner = OpenHarmonyAppInner::new();
        inner.window_rects.insert(
            0,
            Rect {
                top: 76,
                left: 76,
                width: 2090,
                height: 1394,
            },
        );
        // Real reference-device shape: title bar 146px, content below it.
        inner.inner_rects.insert(
            0,
            Rect {
                top: 146,
                left: 0,
                width: 2090,
                height: 1248,
            },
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
        // Pins the fallback arm of inner_rect_for (None => outer), which IS
        // reachable in production: set_window_rects stores the outer rect even
        // when the event carried no drawable (older HAR host / failed read).
        // Seeds window_rects directly to pin the arm without a full event. Never
        // a guessed decor value.
        let mut inner = OpenHarmonyAppInner::new();
        inner.window_rects.insert(
            3,
            Rect {
                top: 10,
                left: 20,
                width: 800,
                height: 600,
            },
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
        // And (0,0,0,0) for an entirely unobserved window, like the old default.
        assert_eq!(inner.inner_rect_for(7), Rect::default());
    }

    #[test]
    fn set_window_rects_with_missing_drawable_updates_outer_and_keeps_drawable() {
        // A rect-change event whose drawableRect read failed (drawable = None --
        // getWindowProperties threw, or the rect was degenerate: minimized /
        // content not loaded / abnormal state). The outer rect is still the
        // authoritative WM geometry and must be recorded: an older native_ability
        // HAR never pushes drawableRect at all, and skipping the outer here kept
        // window_rect_for/outer_rect_for pinned at (0,0,0,0) for those hosts.
        // Only the drawable table is pair-in/pair-out (R14): the stale drawable
        // snapshot stays, so inner_rect_for composes the NEW origin with the
        // last readable offset/size until the next readable event.
        let mut inner = OpenHarmonyAppInner::new();
        // Reference-device shape (title bar 146px): a good pair first.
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
        // Next event reports a moved+resized outer, but its drawableRect read
        // failed. Outer moves; the drawable offset/size stay.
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
            inner.window_rect_for(2),
            Rect {
                top: 100,
                left: 200,
                width: 640,
                height: 480,
            }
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
    }

    #[test]
    fn inner_rects_are_per_window_and_survive_main_surface_release_for_subwindows() {
        let mut inner = OpenHarmonyAppInner::new();
        inner.claim_render_owner("owner").unwrap();
        inner.set_inner_rect(
            0,
            Rect {
                top: 146,
                left: 0,
                width: 2090,
                height: 1248,
            },
        );
        inner.set_inner_rect(
            2,
            Rect {
                top: 0,
                left: 0,
                width: 760,
                height: 1100,
            },
        );
        // Seed the sub-window's outer rect too, with values distinct from the
        // drawable seed: a table swap would flip the two and the pins below
        // would catch it. width/height of the composed read come from the
        // drawable, so the pre-release composed asserts still hold.
        inner.set_window_rect(
            2,
            Rect {
                top: 40,
                left: 30,
                width: 800,
                height: 1200,
            },
        );
        assert_eq!(inner.inner_rect_for(2).width, 760_i32);
        assert_eq!(inner.inner_rect_for(2).height, 1_100_i32);
        // release_render_owner tears down the MAIN window surface: key 0's
        // cached rects go with it; sub-window snapshots are unaffected. Both
        // tables' sub-window entries are pinned at value level here, mirroring
        // the sibling survival tests.
        assert_eq!(inner.release_render_owner("owner"), Some(false));
        assert!(!inner.inner_rects.contains_key(&0));
        assert_eq!(
            inner.window_rects.get(&2),
            Some(&Rect {
                top: 40,
                left: 30,
                width: 800,
                height: 1_200,
            }),
            "release_render_owner must not touch sub-window window_rects entries"
        );
        assert_eq!(
            inner.inner_rects.get(&2),
            Some(&Rect {
                top: 0,
                left: 0,
                width: 760,
                height: 1_100,
            }),
            "release_render_owner must not touch sub-window inner_rects entries"
        );
        // Composed read pinned end-to-end: inner_rect_for offsets the drawable
        // origin by the outer rect (window {40,30} + drawable {0,0}) and takes
        // width/height from the drawable.
        assert_eq!(
            inner.inner_rect_for(2),
            Rect {
                top: 40,
                left: 30,
                width: 760,
                height: 1_100,
            }
        );
    }

    #[test]
    fn inner_rect_read_is_exactly_the_pushed_snapshot_no_estimate_arithmetic() {
        // Zero-drift guarantee for save/restore (issue #97 test requirement 3):
        // inner reads must reproduce the pushed system snapshot exactly -- there
        // is no estimate arithmetic between the snapshot and the read that
        // could accumulate error across cycles.
        let mut inner = OpenHarmonyAppInner::new();
        for cycle in 0_i32..8_i32 {
            let (w, h) = (1_000_i32 + cycle, 700_i32 - cycle);
            inner.window_rects.insert(
                0,
                Rect {
                    top: 76,
                    left: 76,
                    width: w,
                    height: h,
                },
            );
            inner.set_inner_rect(
                0,
                Rect {
                    top: 146,
                    left: 0,
                    width: w,
                    height: h - 146,
                },
            );
            let read = inner.inner_rect_for(0);
            assert_eq!((read.width, read.height), (w, h - 146_i32));
            // save->restore would push the same drawable back next cycle; the
            // read never feeds arithmetic that could shift it.
        }
    }

    #[test]
    fn update_cursor_position_stores_vp_coordinates() {
        use std::sync::atomic::Ordering;
        update_cursor_position(10.5, 20.25);
        assert_eq!(
            f64::from_bits(CURSOR_POSITION_X.load(Ordering::Relaxed)),
            10.5_f64
        );
        assert_eq!(
            f64::from_bits(CURSOR_POSITION_Y.load(Ordering::Relaxed)),
            20.25_f64
        );
    }

    /// UT for the tracked read-out branch (ohos-cursor-passthrough D1/D3, spec
    /// "main-window Move feed"): a fed screen-global vp coordinate x scale must
    /// come out as global physical px -- the tao upstream `cursor_position`
    /// semantic (Windows `GetCursorPos`). `ever_fed=true` -> `Ok`.
    #[test]
    fn cursor_position_with_tracked_feed_multiplies_scale_by_scale() {
        assert_eq!(
            cursor_position_with(true, 100.5, 50.25, 2.0),
            Ok((201.0_f64, 100.5_f64))
        );
    }

    /// UT for the untracked fail-safe contract (ohos-cursor-passthrough D3,
    /// spec "cold start, never fed -> reject"): with no feed ever recorded the
    /// read-out
    /// must be the typed `CursorUntracked` error -- NOT the (0,0) zero-init
    /// sentinel, which is indistinguishable from a real screen-origin feed
    /// and would let a hit-test "succeed" on garbage. Authoritative
    /// verification for the cold-start reject contract (the suite has no
    /// cold-start face: mouse interaction always precedes a suite run).
    #[test]
    fn cursor_position_with_untracked_feed_returns_untracked_error() {
        assert_eq!(
            cursor_position_with(false, 0.0, 0.0, 2.0),
            Err(CursorUntracked)
        );
    }

    /// UT guard-matrix negative bits (ohos-cursor-passthrough 1.1): the
    /// scale=1.0 identity branch, and a fed (0.0, 0.0) -- after a real feed
    /// the screen origin is a legal coordinate, not "untracked".
    #[test]
    fn cursor_position_with_scale_one_identity_and_fed_zero_is_legal() {
        assert_eq!(
            cursor_position_with(true, 100.5, 50.25, 1.0),
            Ok((100.5_f64, 50.25_f64))
        );
        assert_eq!(
            cursor_position_with(true, 0.0, 0.0, 2.0),
            Ok((0.0_f64, 0.0_f64))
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

        // After an Ability rebuild the merged init-context configuration is applied on the
        // primary AbilityCreated (Rust), not by an ArkTS `context.config` push.
        let changed = app
            .apply_init_context_configuration()
            .expect("rebuild applies the merged init-context configuration");
        assert_eq!(changed.color_mode, crate::ColorMode::Dark);
        assert_eq!(app.config().color_mode, crate::ColorMode::Dark);
        assert!(
            app.apply_init_context_configuration().is_none(),
            "a second apply must not report a change"
        );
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
        // Cold start already seeded the cache in `set_init_context`; the AbilityCreated
        // hook must not emit a synthetic ConfigChanged for unchanged values.
        assert!(app.apply_init_context_configuration().is_none());
    }
}
