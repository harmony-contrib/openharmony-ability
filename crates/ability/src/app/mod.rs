mod geometry;
mod session;
mod surfaces;

use std::{
    collections::{HashMap, VecDeque},
    fmt::Debug,
    sync::{
        atomic::{AtomicBool, AtomicI64, Ordering},
        Arc, Mutex, RwLock,
    },
    thread::{self, ThreadId},
};

use napi_derive_ohos::napi;
use napi_ohos::{
    bindgen_prelude::{Object, Unknown},
    Error, Result,
};
use ohos_ime_binding::IME;
use ohos_resource_manager_binding::ResourceManager as NativeResourceManager;
use ohos_xcomponent_binding::RawWindow;

use crate::{
    bridge::MainThreadBridgeEndpoint, ui_thread::UiThreadState, AbilityInitConfiguration,
    AvoidArea, AvoidAreaType, BridgePluginRegistry, Configuration, Event, KeyboardInputDelivery,
    OpenHarmonyWaker, Rect, TouchInputDelivery,
};

pub(crate) use session::ActiveBridgeSession;
pub(crate) use surfaces::{SubRenderSurface, UiRenderSurface};

static ID: AtomicI64 = AtomicI64::new(0);
const SAVED_STATE_HEX_PREFIX: &str = "ohos.rs.state.hex.v1:";

/// One typed scalar entry extracted from an OpenHarmony `Want.parameters` record.
#[napi(object)]
#[derive(Clone, Debug, Default, PartialEq)]
pub struct WantParameterEntry {
    pub key: String,
    pub string_value: Option<String>,
    pub number_value: Option<f64>,
    pub boolean_value: Option<bool>,
}

#[napi(object)]
#[derive(Clone, Debug, Default)]
pub struct AbilityInitContext {
    /// HAP-module-scoped sandbox files directory (`UIAbilityContext.filesDir`).
    pub base_path: Option<String>,
    /// HAP-module-scoped sandbox cache directory (`UIAbilityContext.cacheDir`).
    pub cache_path: Option<String>,
    /// HAP-module-scoped sandbox temporary directory (`UIAbilityContext.tempDir`).
    pub temp_path: Option<String>,
    /// HAP-module-scoped sandbox preferences directory (`UIAbilityContext.preferencesDir`).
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
        Self::from_object_with_resources(context).map(|(init_context, _)| init_context)
    }

    /// Parses the ArkTS `AbilityInitContext` object and retains its native
    /// `ResourceManager` (if present) so it is immediately available in `Event::Create`.
    #[doc(hidden)]
    pub fn from_object_with_resources(
        context: Option<&Object<'_>>,
    ) -> Result<(Self, Option<Arc<Mutex<NativeResourceManager>>>)> {
        let Some(context) = context else {
            return Ok((Self::default(), None));
        };
        let mut configuration = context
            .get::<Object>("configuration")?
            .map(|raw| AbilityInitConfiguration::from_object(&raw))
            .transpose()?;
        let mut resource_manager = None;
        if let Some(raw_manager) = context.get::<Unknown>("resourceManager")? {
            if let Ok(manager) = NativeResourceManager::from_napi_value(raw_manager) {
                if let Ok(device) = manager.configuration() {
                    configuration
                        .get_or_insert_with(AbilityInitConfiguration::default)
                        .apply_device_configuration(&device);
                }
                resource_manager = Some(Arc::new(Mutex::new(manager)));
            }
        }

        let init_context = Self {
            base_path: context.get::<String>("basePath")?.filter(|s| !s.is_empty()),
            cache_path: context
                .get::<String>("cachePath")?
                .filter(|s| !s.is_empty()),
            temp_path: context.get::<String>("tempPath")?.filter(|s| !s.is_empty()),
            pref_path: context.get::<String>("prefPath")?.filter(|s| !s.is_empty()),
            preferred_locales: context.get("preferredLocales")?,
            module_name: context.get("moduleName")?,
            hap_module_name: context.get("hapModuleName")?,
            configuration,
        };
        Ok((init_context, resource_manager))
    }
}

pub struct OpenHarmonyAppInner {
    pub(crate) raw_window: Option<RawWindow>,
    /// Owner token of this native module's one active DefaultXComponent render.
    pub(crate) render_owner: Option<String>,
    pub(crate) touch_input_delivery: TouchInputDelivery,
    pub(crate) frame_input_delivery: HashMap<i64, crate::render::FrameDeliveryState>,
    pub(crate) keyboard_input_delivery: KeyboardInputDelivery,
    pub(crate) surface_active: bool,
    pub(crate) sub_surfaces: HashMap<i64, SubRenderSurface>,

    pub(crate) state: Vec<u8>,
    pub(crate) save_state: bool,
    pub(crate) id: i64,
    pub(crate) configuration: Configuration,
    pub(crate) rect: Rect,
    /// Per-window outer (WM) rect cache keyed by `windowId` (`0` = main window,
    /// `>0` = sub-window or independent `NativeWindowAbility` window).
    pub(crate) window_rects: HashMap<i64, Rect>,
    /// Per-window drawable (content-area) rect in physical px.
    pub(crate) inner_rects: HashMap<i64, Rect>,
    pub(crate) avoid_areas: HashMap<(i64, AvoidAreaType), AvoidArea>,
    pub(crate) init_context: AbilityInitContext,
    /// Synchronized native resource manager seeded during `module.init`.
    pub(crate) init_resource_manager: Option<Arc<Mutex<NativeResourceManager>>>,
    /// Latest typed scalar `want.parameters` entries from `onCreate` / `onNewWant` (drained on take).
    pub(crate) want_parameters: Vec<WantParameterEntry>,
    /// Initial `want.uri` from cold-start `onCreate` (drained on take).
    pub(crate) initial_want_uri: String,
    /// Whether the current launch is an app-continuation restore (peek-only).
    pub(crate) continuation_restore: bool,
    /// Continuation payload from a continuation-restore launch (drained on take).
    pub(crate) continuation_data: String,
    /// Source-side continuation snapshot pre-registered for `onContinue` (peek-only).
    pub(crate) continuation_snapshot: String,
    /// Logical window ID -> native window ID for active `api-15` passive mouse filters.
    #[cfg(feature = "api-15")]
    pub(crate) observed_native_windows: HashMap<i64, i32>,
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
        let id = ID.fetch_add(1, Ordering::SeqCst);
        OpenHarmonyAppInner {
            raw_window: None,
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
            init_resource_manager: None,
            want_parameters: Vec::new(),
            initial_want_uri: String::new(),
            continuation_restore: false,
            continuation_data: String::new(),
            continuation_snapshot: String::new(),
            #[cfg(feature = "api-15")]
            observed_native_windows: HashMap::new(),
        }
    }

    /// Loads saved app state (peek-only; returns `None` until `save()` has run).
    pub fn load(&self) -> Option<Vec<u8>> {
        if self.save_state {
            Some(self.state.clone())
        } else {
            None
        }
    }

    /// Saves app state for `onSaveState` / `SaveLoader`.
    pub fn save(&mut self, state: Vec<u8>) {
        self.state = state;
        self.save_state = true;
    }

    /// Clears saved app state so a fresh Ability launch does not inherit a previous session.
    pub fn clear_saved_state(&mut self) {
        self.state.clear();
        self.save_state = false;
    }

    pub fn config(&self) -> Configuration {
        self.configuration.clone()
    }
}

#[cfg(feature = "api-15")]
impl Drop for OpenHarmonyAppInner {
    fn drop(&mut self) {
        self.clear_all_window_mouse_observers();
    }
}

type DeferredEvent = Box<dyn FnOnce(&mut dyn FnMut(Event))>;

pub(crate) enum QueuedEvent {
    Owned(Event<'static>),
    Deferred(DeferredEvent),
}

type EventHandler = Box<dyn FnMut(Event)>;

#[derive(Default)]
pub(crate) struct EventLoopState {
    handler: Option<EventHandler>,
    dispatching: bool,
    pending: VecDeque<QueuedEvent>,
}

struct HandlerRestoreGuard<'a> {
    slot: &'a UiThreadState<EventLoopState>,
    handler: Option<EventHandler>,
}

impl Drop for HandlerRestoreGuard<'_> {
    fn drop(&mut self) {
        if let Some(handler) = self.handler.take() {
            let _ = self.slot.with_mut(|state| {
                state.handler = Some(handler);
                state.dispatching = false;
            });
        }
    }
}

fn drain_pending_events(slot: &UiThreadState<EventLoopState>, handler: &mut EventHandler) {
    loop {
        let next = match slot.with_mut(|state| state.pending.pop_front()) {
            Ok(Some(event)) => event,
            Ok(None) | Err(_) => break,
        };
        match next {
            QueuedEvent::Owned(event) => (handler)(event),
            QueuedEvent::Deferred(deliver) => deliver(handler.as_mut()),
        }
    }
}

pub(crate) fn emit_queued_event(slot: &UiThreadState<EventLoopState>, queued: QueuedEvent) {
    let acquired = match slot.with_mut(|state| {
        if state.dispatching {
            state.pending.push_back(queued);
            None
        } else if let Some(handler) = state.handler.take() {
            state.dispatching = true;
            Some((handler, queued))
        } else {
            None
        }
    }) {
        Ok(acquired) => acquired,
        Err(error) => {
            crate::warn!("Cannot deliver OpenHarmonyApp event: {error}");
            return;
        }
    };

    let Some((handler, initial)) = acquired else {
        return;
    };

    let mut guard = HandlerRestoreGuard {
        slot,
        handler: Some(handler),
    };
    if let Some(handler) = guard.handler.as_mut() {
        match initial {
            QueuedEvent::Owned(event) => (handler)(event),
            QueuedEvent::Deferred(deliver) => deliver(handler.as_mut()),
        }
        drain_pending_events(slot, handler);
    }
}

#[derive(Default)]
pub(crate) struct ImeUiState {
    pub(crate) editors: HashMap<i64, IME>,
    pub(crate) sources: HashMap<i64, crate::input::ImeCallbackSource>,
    pub(crate) attached_window: Option<i64>,
}

type PostInputQueue = UiThreadState<Vec<Box<dyn FnOnce()>>>;
type BackPressInterceptor = UiThreadState<Option<Box<dyn FnMut() -> bool>>>;

#[derive(Clone)]
pub struct OpenHarmonyApp {
    pub(crate) main_thread_id: ThreadId,
    pub(crate) inner: Arc<RwLock<OpenHarmonyAppInner>>,
    pub(crate) event_loop: Arc<UiThreadState<EventLoopState>>,
    pub(crate) event_loop_installed: Arc<AtomicBool>,
    post_input: Arc<PostInputQueue>,
    pub(crate) input_queue: Arc<crate::input::queue::InputQueue<crate::InputEvent>>,
    pub(crate) waker: Arc<RwLock<Option<Arc<crate::waker::InputWake>>>>,
    pub(crate) ime_state: Arc<UiThreadState<ImeUiState>>,
    pub(crate) ui_surfaces: Arc<UiThreadState<HashMap<i64, UiRenderSurface>>>,
    pub(crate) back_press_interceptor: Arc<BackPressInterceptor>,
    pub(crate) bridge_session: Arc<RwLock<Option<ActiveBridgeSession>>>,
    pub(crate) main_thread_endpoint: Arc<UiThreadState<Option<MainThreadBridgeEndpoint>>>,
    pub(crate) bridge_plugins: Arc<BridgePluginRegistry>,
    pub(crate) cursor_tracker: Arc<crate::cursor::CursorTracker>,
    #[cfg(feature = "window")]
    pub(crate) window_creation: Arc<crate::window::WindowCreationRegistry>,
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
        let main_thread_id = thread::current().id();
        Self {
            main_thread_id,
            inner: Arc::new(RwLock::new(OpenHarmonyAppInner::new())),
            event_loop: Arc::new(UiThreadState::new_for_thread(
                main_thread_id,
                EventLoopState::default(),
            )),
            event_loop_installed: Arc::new(AtomicBool::new(false)),
            post_input: Arc::new(UiThreadState::new_for_thread(main_thread_id, Vec::new())),
            input_queue: Arc::default(),
            waker: Arc::new(RwLock::new(None)),
            ime_state: Arc::new(UiThreadState::new_for_thread(
                main_thread_id,
                ImeUiState::default(),
            )),
            ui_surfaces: Arc::new(UiThreadState::new_for_thread(
                main_thread_id,
                HashMap::new(),
            )),
            back_press_interceptor: Arc::new(UiThreadState::new_for_thread(main_thread_id, None)),
            bridge_session: Arc::new(RwLock::new(None)),
            main_thread_endpoint: Arc::new(UiThreadState::new_for_thread(main_thread_id, None)),
            bridge_plugins: Arc::new(BridgePluginRegistry::default()),
            cursor_tracker: Arc::new(crate::cursor::CursorTracker::new()),
            #[cfg(feature = "window")]
            window_creation: Arc::new(crate::window::WindowCreationRegistry::new()),
        }
    }

    /// Returns whether the calling thread is the bound N-API/UI thread.
    #[inline]
    pub fn is_main_thread(&self) -> bool {
        thread::current().id() == self.main_thread_id
    }

    pub(crate) fn ensure_input_main_thread(&self) -> Result<()> {
        if !self.is_main_thread() {
            return Err(Error::from_reason(
                "Native input requires the N-API/UI thread",
            ));
        }
        Ok(())
    }

    /// Delivers an owned event through the single re-entrancy-safe FIFO dispatcher.
    ///
    /// If the `run_loop` handler is already active on the call stack, `event` is queued in
    /// FIFO order and drained as soon as the outer handler invocation returns.
    pub(crate) fn emit_event(&self, event: Event<'static>) {
        emit_queued_event(&self.event_loop, QueuedEvent::Owned(event));
    }

    /// Delivers `Event::Resume(SaveLoader)` through the unified re-entrant FIFO dispatcher.
    pub(crate) fn emit_event_resume(&self) {
        let app = self.clone();
        emit_queued_event(
            &self.event_loop,
            QueuedEvent::Deferred(Box::new(move |handler| {
                handler(Event::Resume(SaveLoader { app: &app }));
            })),
        );
    }

    /// Delivers a borrowed synchronous event that must produce an immediate answer before
    /// returning to ArkTS/ArkUI (e.g. `PrepareToTerminate`, `SaveState`, drag negotiation).
    /// Returns `false` if called off the UI thread, if no handler is installed, or if
    /// another event dispatch is already active on the call stack.
    pub(crate) fn emit_event_sync(&self, event: Event<'_>) -> bool {
        let acquired = match self.event_loop.with_mut(|state| {
            if state.dispatching {
                None
            } else if let Some(handler) = state.handler.take() {
                state.dispatching = true;
                Some(handler)
            } else {
                None
            }
        }) {
            Ok(acquired) => acquired,
            Err(error) => {
                crate::warn!("Cannot deliver synchronous OpenHarmonyApp event: {error}");
                return false;
            }
        };

        let Some(handler) = acquired else {
            return false;
        };

        let mut guard = HandlerRestoreGuard {
            slot: &self.event_loop,
            handler: Some(handler),
        };
        if let Some(handler) = guard.handler.as_mut() {
            (handler)(event);
            drain_pending_events(&self.event_loop, handler);
        }
        true
    }

    pub(crate) fn is_dispatching_event(&self) -> bool {
        self.event_loop
            .with(|state| state.dispatching)
            .unwrap_or(true)
    }

    /// Runs native actions after the current input handler or on the next queued wake.
    /// This queue is only accessed on the N-API UI thread.
    pub fn queue_after_input(&self, action: impl FnOnce() + 'static) {
        if let Err(error) = self
            .post_input
            .with_mut(|queue| queue.push(Box::new(action)))
        {
            crate::warn!("Cannot queue post-input action: {error}");
            return;
        }
        self.create_waker().wake();
    }

    pub(crate) fn drain_after_input(&self) {
        let actions = match self.post_input.with_mut(std::mem::take) {
            Ok(actions) => actions,
            Err(error) => {
                crate::warn!("Cannot drain post-input actions: {error}");
                return;
            }
        };
        for action in actions {
            action();
        }
    }

    pub fn save(&self, state: Vec<u8>) {
        self.inner.write().unwrap().save(state);
    }

    pub fn clear_saved_state(&self) {
        if let Ok(mut inner) = self.inner.write() {
            inner.clear_saved_state();
        }
    }

    pub fn load(&self) -> Option<Vec<u8>> {
        self.inner.read().unwrap().load()
    }

    pub fn create_waker(&self) -> OpenHarmonyWaker {
        OpenHarmonyWaker::from_slot(self.waker.clone())
    }

    pub fn config(&self) -> Configuration {
        self.inner.read().unwrap().config()
    }

    pub fn run_loop<F: FnMut(Event) + 'static>(&self, event_handle: F) {
        if self.event_loop_installed.swap(true, Ordering::SeqCst) {
            crate::error!(
                "run_loop called twice on the same OpenHarmonyApp — keeping the first handler"
            );
            return;
        }

        let static_handler: EventHandler = Box::new(event_handle);
        if let Err(error) = self
            .event_loop
            .with_mut(|state| state.handler = Some(static_handler))
        {
            self.event_loop_installed.store(false, Ordering::SeqCst);
            crate::error!("run_loop must be registered on the N-API/UI thread: {error}");
        }
    }

    /// Register back press interceptor. Return `true` to intercept back action, `false` to pass through.
    pub fn on_back_press_intercept<F: FnMut() -> bool + 'static>(&self, interceptor: F) {
        if let Err(error) = self
            .back_press_interceptor
            .with_mut(|slot| *slot = Some(Box::new(interceptor)))
        {
            crate::warn!("Cannot register back press interceptor: {error}");
        }
    }

    /// Get back press interceptor result.
    /// Returns `true` to intercept back press, `false` to pass through (default when unregistered).
    pub fn get_back_press_interceptor(&self) -> bool {
        self.back_press_interceptor
            .with_mut(|slot| slot.as_mut().map(|h| h()).unwrap_or(false))
            .unwrap_or(false)
    }
}

impl Default for OpenHarmonyApp {
    fn default() -> Self {
        Self::new()
    }
}

pub fn is_desktop_device() -> bool {
    crate::version::is_desktop_form()
}

pub(crate) fn encode_saved_state(state: Option<Vec<u8>>) -> String {
    let Some(bytes) = state else {
        return String::new();
    };
    const HEX: &[u8; 16] = b"0123456789abcdef";
    let mut encoded = String::with_capacity(SAVED_STATE_HEX_PREFIX.len() + bytes.len() * 2);
    encoded.push_str(SAVED_STATE_HEX_PREFIX);
    for byte in bytes {
        encoded.push(HEX[(byte >> 4) as usize] as char);
        encoded.push(HEX[(byte & 0x0f) as usize] as char);
    }
    encoded
}

pub(crate) fn decode_saved_state(raw: &str) -> Option<Vec<u8>> {
    if raw.is_empty() {
        return None;
    }
    let Some(hex) = raw.strip_prefix(SAVED_STATE_HEX_PREFIX) else {
        return Some(raw.as_bytes().to_vec());
    };
    if !hex.len().is_multiple_of(2) {
        return Some(raw.as_bytes().to_vec());
    }
    let mut out = Vec::with_capacity(hex.len() / 2);
    let bytes = hex.as_bytes();
    for pair in bytes.as_chunks::<2>().0 {
        let hi = (pair[0] as char).to_digit(16)?;
        let lo = (pair[1] as char).to_digit(16)?;
        out.push(((hi << 4) | lo) as u8);
    }
    Some(out)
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

#[cfg(test)]
mod tests {
    use std::sync::{Arc, Mutex};

    use super::{decode_saved_state, encode_saved_state, OpenHarmonyApp, OpenHarmonyAppInner};
    use crate::Event;

    #[test]
    fn openharmony_app_is_naturally_send_and_sync() {
        fn assert_send_sync<T: Send + Sync>() {}
        assert_send_sync::<OpenHarmonyApp>();
        assert_send_sync::<OpenHarmonyAppInner>();
    }

    #[test]
    fn back_press_interceptor_defaults_to_false() {
        let app = OpenHarmonyApp::new();
        assert!(!app.get_back_press_interceptor());
        app.on_back_press_intercept(|| true);
        assert!(app.get_back_press_interceptor());
        app.on_back_press_intercept(|| false);
        assert!(!app.get_back_press_interceptor());
    }

    #[test]
    fn ensure_input_main_thread_checks_thread_id_without_bridge() {
        let app = OpenHarmonyApp::new();
        assert!(app.ensure_input_main_thread().is_ok());
        let worker_app = app.clone();
        let res = std::thread::spawn(move || worker_app.ensure_input_main_thread())
            .join()
            .unwrap();
        assert!(res.is_err());
    }

    #[test]
    fn emit_event_delivers_reentrant_events_in_fifo_order() {
        let app = OpenHarmonyApp::new();
        let log = Arc::new(Mutex::new(Vec::new()));
        let log_clone = Arc::clone(&log);
        let app_clone = app.clone();

        app.run_loop(move |event| match event {
            Event::Start => {
                log_clone.lock().unwrap().push("start");
                app_clone.emit_event(Event::GainedFocus { window_id: 0 });
                app_clone.emit_event(Event::Pause);
            }
            Event::GainedFocus { .. } => {
                log_clone.lock().unwrap().push("focus");
                app_clone.emit_event(Event::Stop);
            }
            Event::Pause => {
                log_clone.lock().unwrap().push("pause");
            }
            Event::Stop => {
                log_clone.lock().unwrap().push("stop");
            }
            _ => {}
        });

        app.emit_event(Event::Start);
        assert_eq!(
            *log.lock().unwrap(),
            vec!["start", "focus", "pause", "stop"]
        );
    }

    #[test]
    fn save_then_load_and_string_codec_round_trip() {
        let mut inner = OpenHarmonyAppInner::new();
        assert_eq!(inner.load(), None);
        assert_eq!(encode_saved_state(None), "");
        assert_eq!(decode_saved_state(""), None);

        inner.save(vec![]);
        let empty_encoded = encode_saved_state(inner.load());
        assert_eq!(decode_saved_state(&empty_encoded), Some(vec![]));

        let binary: Vec<u8> = (0u8..=255).collect();
        inner.save(binary.clone());
        assert_eq!(inner.load(), Some(binary.clone()));
        assert_eq!(inner.load(), Some(binary.clone()));
        let encoded = encode_saved_state(inner.load());
        assert_eq!(decode_saved_state(&encoded), Some(binary));

        // Legacy unprefixed strings still restore verbatim.
        assert_eq!(decode_saved_state("legacy"), Some(b"legacy".to_vec()));

        inner.clear_saved_state();
        assert_eq!(inner.load(), None);
        assert_eq!(encode_saved_state(inner.load()), "");
    }
}
