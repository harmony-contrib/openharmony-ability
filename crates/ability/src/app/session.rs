//! Bridge session lifecycle, init-context configuration, want/continuation state, and OS window creation.

use std::sync::{
    atomic::{AtomicU64, Ordering},
    Arc, Mutex,
};

use napi_ohos::{bindgen_prelude::Object, Env, Error, Result};
use ohos_resource_manager_binding::ResourceManager as NativeResourceManager;

#[cfg(feature = "window")]
use crate::OpenHarmonyWaker;
use crate::{
    bridge::MainThreadBridgeEndpoint, AbilityInitContext, BridgeMainThread, BridgeMainThreadEvent,
    BridgePlugin, BridgePluginDeclaration, BridgeRuntime, Configuration, Event,
    MainThreadScheduler, PluginLifecycleEvent,
};

use super::{OpenHarmonyApp, OpenHarmonyAppInner, WantParameterEntry};

static NEXT_BRIDGE_SESSION_GENERATION: AtomicU64 = AtomicU64::new(1);

/// Worker-safe transport owned by one NativeAbility/module session.
/// The UI-thread-affine `MainThreadBridgeEndpoint` lives separately inside `UiThreadState`.
pub(crate) struct ActiveBridgeSession {
    owner: String,
    runtime: BridgeRuntime,
}

impl OpenHarmonyAppInner {
    pub fn init_context(&self) -> AbilityInitContext {
        self.init_context.clone()
    }

    pub fn set_init_context(&mut self, context: AbilityInitContext) {
        self.init_context = context;
    }
}

impl OpenHarmonyApp {
    #[doc(hidden)]
    pub fn set_init_context(&self, context: AbilityInitContext) {
        let seed_configuration = !self
            .event_loop_installed
            .load(std::sync::atomic::Ordering::SeqCst);
        let mut inner = self.inner.write().unwrap();
        if seed_configuration {
            if let Some(configuration) = &context.configuration {
                inner.configuration = configuration.apply_to(&inner.configuration);
            }
        }
        inner.set_init_context(context);
    }

    /// Stores the synchronized native `ResourceManager` parsed from `AbilityInitContext`
    /// during `module.init`, making it available immediately in `Event::Create`.
    #[doc(hidden)]
    pub fn set_init_resource_manager(
        &self,
        resource_manager: Option<Arc<Mutex<NativeResourceManager>>>,
    ) {
        if let Ok(mut inner) = self.inner.write() {
            inner.init_resource_manager = resource_manager;
        }
    }

    /// Returns the synchronized native `ResourceManager` seeded during `module.init`
    /// (if provided by `AbilityInitContext`).
    pub fn init_resource_manager(&self) -> Option<Arc<Mutex<NativeResourceManager>>> {
        self.inner
            .read()
            .ok()
            .and_then(|inner| inner.init_resource_manager.clone())
    }

    pub fn init_context(&self) -> AbilityInitContext {
        self.inner.read().unwrap().init_context()
    }

    /// Applies the merged init-context configuration onto the cached app configuration
    /// on a same-process Ability rebuild, returning the updated snapshot when it changed.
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

    /// HAP module name (e.g. `entry_desktop`), distinct from the `.so` library name.
    pub fn hap_module_name(&self) -> Option<String> {
        self.init_context().hap_module_name
    }

    /// HAP-module-scoped sandbox files directory (`UIAbilityContext.filesDir`).
    pub fn base_path(&self) -> Option<String> {
        self.init_context().base_path
    }

    /// HAP-module-scoped sandbox cache directory (`UIAbilityContext.cacheDir`).
    pub fn cache_path(&self) -> Option<String> {
        self.init_context().cache_path
    }

    /// HAP-module-scoped sandbox temporary directory (`UIAbilityContext.tempDir`).
    pub fn temp_path(&self) -> Option<String> {
        self.init_context().temp_path
    }

    /// HAP-module-scoped sandbox preferences directory (`UIAbilityContext.preferencesDir`).
    pub fn pref_path(&self) -> Option<String> {
        self.init_context().pref_path
    }

    pub fn preferred_locales(&self) -> Option<String> {
        self.init_context().preferred_locales
    }

    // ─── Want / continuation session state ───────────────────────────────────

    pub fn store_want_parameters(&self, data: Vec<WantParameterEntry>) {
        if let Ok(mut inner) = self.inner.write() {
            inner.want_parameters = data;
        }
    }

    pub fn take_want_parameters(&self) -> Vec<WantParameterEntry> {
        self.inner
            .write()
            .ok()
            .map(|mut inner| std::mem::take(&mut inner.want_parameters))
            .unwrap_or_default()
    }

    pub fn store_initial_want_uri(&self, uri: &str) {
        if let Ok(mut inner) = self.inner.write() {
            inner.initial_want_uri = uri.to_string();
        }
    }

    pub fn take_initial_want_uri(&self) -> String {
        self.inner
            .write()
            .ok()
            .map(|mut inner| std::mem::take(&mut inner.initial_want_uri))
            .unwrap_or_default()
    }

    pub fn store_continuation(&self, is_continuation: bool, data: &str) {
        if let Ok(mut inner) = self.inner.write() {
            inner.continuation_restore = is_continuation;
            inner.continuation_data = if is_continuation {
                data.to_string()
            } else {
                String::new()
            };
        }
    }

    /// Returns whether the current launch is an app-continuation restore (peek-only).
    pub fn is_continuation_restore(&self) -> bool {
        self.inner
            .read()
            .ok()
            .map(|inner| inner.continuation_restore)
            .unwrap_or(false)
    }

    /// Takes the continuation payload (draining the stored value).
    pub fn take_continuation_data(&self) -> String {
        self.inner
            .write()
            .ok()
            .map(|mut inner| std::mem::take(&mut inner.continuation_data))
            .unwrap_or_default()
    }

    /// Pre-registers the source-side continuation snapshot (overwrite semantics).
    pub fn set_continue_snapshot(&self, snapshot: &str) {
        if let Ok(mut inner) = self.inner.write() {
            inner.continuation_snapshot = snapshot.to_string();
        }
    }

    /// Reads the source-side continuation snapshot without consuming it (peek-only).
    pub fn continue_snapshot(&self) -> String {
        self.inner
            .read()
            .ok()
            .map(|inner| inner.continuation_snapshot.clone())
            .unwrap_or_default()
    }

    // ─── Window lifecycle notifications & creation facades ───────────────────

    pub(crate) fn dispatch_window_stage_destroyed(&self, window_id: i64) {
        self.unobserve_window_mouse(window_id);
        if window_id == 0 {
            self.clear_window_geometry_caches(0);
        }
        let _ = self.dispatch_plugin_lifecycle(PluginLifecycleEvent::WindowStageDestroyed);
        self.emit_event(Event::WindowDestroy { window_id });
    }

    /// Dispatches [`Event::WindowCloseRequested`] through this app's event loop.
    ///
    /// Embedding runtimes invoke this from a close interceptor; `emit_event` delivers
    /// synchronously when the event loop is idle and queues in FIFO order during active
    /// re-entrant dispatch.
    #[doc(hidden)]
    pub fn dispatch_window_close_requested(&self, window_id: i64) {
        self.emit_event(Event::WindowCloseRequested { window_id });
    }

    pub(crate) fn dispatch_window_status_changed(&self, window_id: i64, status: i32) {
        self.emit_event(Event::WindowStatusChanged { window_id, status });
    }

    #[doc(hidden)]
    pub fn dispatch_sub_window_closed(&self, window_id: i64) {
        self.clear_window_caches(window_id);
        self.emit_event(Event::SubWindowClosed(window_id));
    }

    /// Creates a new OS-level window (floating sub-window or independent
    /// `NativeWindowAbility` window) through this session's window-creation TSFN.
    ///
    /// Returns the reserved ID before ArkTS finishes creation. Omit `size` or
    /// `position` to leave that choice to the system.
    #[cfg(feature = "window")]
    pub fn create_os_window(&self, params: crate::window::WindowCreateParams) -> Result<i64> {
        self.window_creation.create_os_window(params)
    }

    /// Whether window `id` is neither awaiting ArkTS creation settlement nor in
    /// the terminal failed-creation state (`registered = false`) on this app.
    ///
    /// Note that this is a creation-gate query, not a live-window existence
    /// check: the main window (`0`), unknown ids, and ids cleared on session
    /// `reset` also read `true`. A `registered = false` settlement (including a
    /// platform creation failure or a deferred window canceled before show)
    /// keeps `is_window_ready(id)` `false` until a later `registered = true`
    /// settlement for the same id or a session `reset`.
    #[cfg(feature = "window")]
    pub fn is_window_ready(&self, id: i64) -> bool {
        self.window_creation.is_ready(id)
    }

    /// Whether window `id`'s creation chain settled without a registered OS
    /// window (`registered = false`, including platform creation rejection or a
    /// deferred window canceled before show).
    ///
    /// Idempotent query: does not consume the once-only report marker. The
    /// failed state stays terminal until a later successful settlement for the
    /// same id or a session `reset`.
    #[cfg(feature = "window")]
    pub fn is_window_failed(&self, id: i64) -> bool {
        self.window_creation.is_failed(id)
    }

    /// Consumes the once-only failure-report marker for window `id` atomically,
    /// returning `true` on the first report (`take_window_failed` or
    /// [`Self::take_failed_window_ids`]) while keeping the failed state itself
    /// terminal.
    #[cfg(feature = "window")]
    pub fn take_window_failed(&self, id: i64) -> bool {
        self.window_creation.take_failed(id)
    }

    /// Consumes the once-only failure-report marker for every unreported failed
    /// window-creation id atomically, returning the newly reported ids while
    /// keeping their failed state terminal.
    #[cfg(feature = "window")]
    pub fn take_failed_window_ids(&self) -> Vec<i64> {
        self.window_creation.take_all_failed()
    }

    /// Attaches an event-loop waker to a pending window creation on this app.
    #[cfg(feature = "window")]
    pub fn set_window_waker(&self, id: i64, waker: OpenHarmonyWaker) {
        self.window_creation.set_waker(id, waker);
    }

    /// Detaches the creation waker when its observer goes away. Creation stays
    /// pending so an immediate `WindowClient::destroy_window` can wait for ArkTS
    /// to receive the request. Clearing the waker does not close the window.
    #[cfg(feature = "window")]
    pub fn clear_window_waker(&self, id: i64) {
        self.window_creation.clear_waker(id);
    }

    // ─── Bridge runtime & plugin registry ────────────────────────────────────

    /// Returns the generic ArkTS bridge for this native module.
    pub fn bridge(&self) -> Result<BridgeRuntime> {
        self.with_active_bridge_session(Ok)
    }

    /// Atomically acquires the active open [`BridgeRuntime`] and invokes `bind` while holding
    /// the session read lock so `AbilityDestroyed` cannot interleave between obtaining the
    /// runtime and capturing a plugin's session state.
    pub fn with_active_bridge_session<T>(
        &self,
        bind: impl FnOnce(BridgeRuntime) -> Result<T>,
    ) -> Result<T> {
        let guard = self
            .bridge_session
            .read()
            .map_err(|_| Error::from_reason("Failed to read bridge runtime"))?;
        let session = guard.as_ref().ok_or_else(|| {
            Error::from_reason(
                "Bridge runtime is not ready. Call it during an active NativeAbility session.",
            )
        })?;
        if session.runtime.is_closed() {
            return Err(Error::from_reason(
                "Bridge runtime has been closed. Re-obtain it during the next active NativeAbility session.",
            ));
        }
        bind(session.runtime.clone())
    }

    fn close_active_bridge_runtime(&self) {
        if let Ok(session) = self.bridge_session.write() {
            if let Some(active) = session.as_ref() {
                active.runtime.close();
            }
        }
    }

    /// Schedules a Rust closure onto the ArkTS/N-API main thread.
    pub fn main_thread(&self) -> Result<MainThreadScheduler> {
        Ok(self.bridge()?.main_thread())
    }

    /// Queues an operation on the N-API/UI thread with this module's component UIContext.
    /// Call from any thread after the component attaches. This selects logical
    /// window zero, even when the component is hosted in a subwindow.
    /// See [`Self::with_ui_context_for`] for managed windows and callback lifetime.
    pub async fn with_ui_context<F, T>(&self, operation: F) -> Result<T>
    where
        F: for<'env> FnOnce(&'env Env, Object<'env>) -> Result<T> + Send + 'static,
        T: Send + 'static,
    {
        self.with_ui_context_for(0, operation).await
    }

    /// Queues the operation on the N-API/UI thread, even when called there.
    /// Use zero for this module's component or a logical ID from `create_os_window`
    /// or `Event::SubWindowSurfaceCreate`. The context is resolved at execution time.
    /// Missing, detached or foreign windows return an error.
    /// Use `Env` and `Object` only inside the synchronous callback. Return owned
    /// Rust data and avoid blocking the UI thread while awaiting this future.
    pub async fn with_ui_context_for<F, T>(&self, window_id: i64, operation: F) -> Result<T>
    where
        F: for<'env> FnOnce(&'env Env, Object<'env>) -> Result<T> + Send + 'static,
        T: Send + 'static,
    {
        if !(0..=i64::from(i32::MAX)).contains(&window_id) {
            return Err(Error::from_reason("Invalid logical window ID"));
        }
        let endpoint = Arc::clone(&self.main_thread_endpoint);
        self.main_thread()?
            .run_napi(move |env| {
                let context = endpoint
                    .with(|slot| {
                        slot.as_ref()
                            .ok_or_else(|| Error::from_reason("UIContext session ended"))?
                            .ui_context(env, window_id)
                    })
                    .map_err(|error| Error::from_reason(error.to_string()))??;
                operation(env, context)
            })
            .await
    }

    /// Runs a synchronous bridge call while the caller owns the current N-API main-thread `Env`.
    pub fn with_main_thread_bridge<T>(
        &self,
        env: &Env,
        operation: impl FnOnce(BridgeMainThread<'_>) -> Result<T>,
    ) -> Result<T> {
        self.main_thread_endpoint
            .with(|slot| {
                let endpoint = slot.as_ref().ok_or_else(|| {
                    Error::from_reason(
                        "Synchronous bridge is not ready. Call it during an active NativeAbility session.",
                    )
                })?;
                operation(BridgeMainThread::new(env, endpoint))
            })
            .map_err(|error| Error::from_reason(error.to_string()))?
    }

    /// Registers a Rust facade for ArkTS-originated events and lifecycle notifications.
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
        if matches!(event, PluginLifecycleEvent::AbilityDestroyed) {
            self.close_active_bridge_runtime();
        }
        self.bridge_plugins.dispatch_lifecycle(event)
    }

    pub(crate) fn begin_bridge_session(
        &self,
        owner: &str,
        mut runtime: BridgeRuntime,
        main_thread_endpoint: MainThreadBridgeEndpoint,
        #[cfg(feature = "window")] create_sub_window_tsfn: Option<
            crate::window::CreateSubWindowTsfn,
        >,
        #[cfg(feature = "window")] window_id_base: Option<i64>,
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
        self.main_thread_endpoint
            .with_mut(|slot| *slot = Some(main_thread_endpoint))
            .map_err(|error| Error::from_reason(error.to_string()))?;
        #[cfg(feature = "window")]
        self.window_creation
            .set_tsfn(create_sub_window_tsfn, window_id_base);
        runtime
            .set_session_generation(NEXT_BRIDGE_SESSION_GENERATION.fetch_add(1, Ordering::AcqRel));
        *session = Some(ActiveBridgeSession {
            owner: owner.to_owned(),
            runtime,
        });
        self.bridge_plugins.mark_session_claimed();
        Ok(())
    }

    /// Releases only the matching Ability/module transport. Stale owners are ignored.
    #[doc(hidden)]
    pub fn release_bridge_session(&self, env: Option<&Env>, owner: &str) {
        let released = self.bridge_session.write().ok().and_then(|mut session| {
            if session.as_ref().map(|active| active.owner.as_str()) != Some(owner) {
                return None;
            }
            session.take()
        });
        if let Some(released) = released {
            released.runtime.close();
            let _ = self
                .bridge_plugins
                .dispatch_lifecycle(PluginLifecycleEvent::AbilityDestroyed);
            if let Ok(Some(endpoint)) = self.main_thread_endpoint.with_mut(Option::take) {
                endpoint.dispose(env);
            }
            #[cfg(feature = "window")]
            self.window_creation.reset();
            if let Ok(mut waker) = self.waker.write() {
                *waker = None;
            }
            self.clear_all_window_mouse_observers();
            if let Ok(mut inner) = self.inner.write() {
                inner.clear_all_window_caches();
                inner.set_init_context(AbilityInitContext::default());
                inner.init_resource_manager = None;
                inner.clear_saved_state();
                inner.initial_want_uri.clear();
                inner.want_parameters.clear();
                inner.continuation_restore = false;
                inner.continuation_data.clear();
                inner.continuation_snapshot.clear();
            }
        }
    }
}

#[cfg(test)]
mod tests {
    use super::{AbilityInitContext, OpenHarmonyApp, WantParameterEntry};
    use crate::{
        AbilityInitConfiguration, AvoidArea, AvoidAreaType, ColorMode, CursorUntracked, Event, Rect,
    };

    #[test]
    fn ui_context_rejects_invalid_ids_and_missing_sessions_before_dispatch() {
        use std::{
            future::Future,
            task::{Context, Poll, Waker},
        };

        let app = OpenHarmonyApp::new();
        let mut cx = Context::from_waker(Waker::noop());
        for id in [-1, i64::from(i32::MAX) + 1, i64::MAX] {
            let mut request =
                std::pin::pin!(app.with_ui_context_for::<_, ()>(id, |_, _| unreachable!()));
            let Poll::Ready(Err(error)) = request.as_mut().poll(&mut cx) else {
                panic!("invalid window ID should fail before queueing");
            };
            assert!(error.reason.contains("Invalid logical window ID"));
        }
        let mut request = std::pin::pin!(app.with_ui_context::<_, ()>(|_, _| unreachable!()));
        let Poll::Ready(Err(error)) = request.as_mut().poll(&mut cx) else {
            panic!("the app has no active session");
        };
        assert!(error.reason.contains("Bridge runtime is not ready"));
    }

    #[test]
    fn continuation_and_want_session_state_is_isolated_per_app() {
        let app_a = OpenHarmonyApp::new();
        let app_b = OpenHarmonyApp::new();

        app_a.store_continuation(true, r#"{"scrollOffset":120}"#);
        assert!(app_a.is_continuation_restore());
        assert!(!app_b.is_continuation_restore());
        assert_eq!(app_a.take_continuation_data(), r#"{"scrollOffset":120}"#);
        assert_eq!(app_a.take_continuation_data(), "");
        assert!(app_a.is_continuation_restore());

        app_a.store_continuation(false, "");
        assert!(!app_a.is_continuation_restore());
        assert_eq!(app_a.take_continuation_data(), "");

        app_a.set_continue_snapshot("snap-1");
        assert_eq!(app_a.continue_snapshot(), "snap-1");
        assert_eq!(app_a.continue_snapshot(), "snap-1");
        assert_eq!(app_b.continue_snapshot(), "");
        app_a.set_continue_snapshot("");
        assert_eq!(app_a.continue_snapshot(), "");

        let params_b = vec![
            WantParameterEntry {
                key: "itemId".into(),
                string_value: Some("42".into()),
                ..Default::default()
            },
            WantParameterEntry {
                key: "count".into(),
                number_value: Some(3.0),
                ..Default::default()
            },
            WantParameterEntry {
                key: "draft".into(),
                boolean_value: Some(true),
                ..Default::default()
            },
        ];
        app_b.store_want_parameters(params_b.clone());
        assert_eq!(app_b.take_want_parameters(), params_b);
        assert!(app_b.take_want_parameters().is_empty());
        assert!(app_a.take_want_parameters().is_empty());

        app_a.store_initial_want_uri("myapp://cold-start");
        assert_eq!(app_a.take_initial_want_uri(), "myapp://cold-start");
        assert_eq!(app_a.take_initial_want_uri(), "");
    }

    #[test]
    fn window_stage_destroy_clears_main_window_geometry_and_avoid_areas() {
        let app = OpenHarmonyApp::new();

        let main_outer = Rect {
            top: 10,
            left: 20,
            width: 1200,
            height: 800,
        };
        let main_drawable = Rect {
            top: 40,
            left: 0,
            width: 1200,
            height: 760,
        };
        let sub_outer = Rect {
            top: 50,
            left: 60,
            width: 500,
            height: 400,
        };
        let sub_drawable = Rect {
            top: 24,
            left: 0,
            width: 500,
            height: 376,
        };
        let main_avoid = AvoidArea {
            visible: true,
            top_rect: Rect {
                top: 0,
                left: 0,
                width: 1200,
                height: 40,
            },
            ..Default::default()
        };
        let sub_avoid = AvoidArea {
            visible: true,
            bottom_rect: Rect {
                top: 300,
                left: 0,
                width: 500,
                height: 100,
            },
            ..Default::default()
        };

        app.set_window_rects(0, main_outer, Some(main_drawable));
        app.set_window_rects(7, sub_outer, Some(sub_drawable));
        {
            let mut inner = app.inner.write().unwrap();
            inner
                .avoid_areas
                .insert((0, AvoidAreaType::System), main_avoid);
            inner
                .avoid_areas
                .insert((7, AvoidAreaType::Keyboard), sub_avoid);
        }

        app.dispatch_window_stage_destroyed(0);
        assert_eq!(app.window_rect_for(0), Rect::default());
        assert_eq!(app.inner_rect_for(0), Rect::default());
        assert_eq!(app.avoid_area(AvoidAreaType::System), None);
        assert!(app.avoid_areas().is_empty());
        assert_eq!(app.window_rect_for(7), sub_outer);
        assert_eq!(
            app.avoid_area_for(7, AvoidAreaType::Keyboard),
            Some(sub_avoid)
        );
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
    fn dispatch_window_close_requested_delivers_reentrant_events_in_fifo_order() {
        let app = OpenHarmonyApp::new();
        let observed = std::sync::Arc::new(std::sync::Mutex::new(Vec::new()));
        let observed_clone = observed.clone();
        let app_clone = app.clone();

        app.run_loop(move |event| match event {
            Event::WindowStatusChanged { window_id, .. } => {
                observed_clone.lock().unwrap().push(("status", window_id));
                app_clone.dispatch_window_close_requested(1);
                app_clone.dispatch_window_close_requested(2);
            }
            Event::WindowCloseRequested { window_id } => {
                observed_clone.lock().unwrap().push(("close", window_id));
                if window_id == 1 {
                    app_clone.dispatch_window_close_requested(3);
                }
            }
            _ => {}
        });

        app.dispatch_window_status_changed(1, 2);
        app.dispatch_window_close_requested(0);

        assert_eq!(
            *observed.lock().unwrap(),
            vec![
                ("status", 1),
                ("close", 1),
                ("close", 2),
                ("close", 3),
                ("close", 0),
            ]
        );
    }

    #[test]
    fn set_init_context_seeds_configuration_before_event_loop_registration() {
        let app = OpenHarmonyApp::new();
        assert_eq!(app.config().color_mode, ColorMode::NoSet);

        app.set_init_context(AbilityInitContext {
            preferred_locales: Some("zh-Hans".to_string()),
            configuration: Some(AbilityInitConfiguration {
                language: Some("zh-Hans".to_string()),
                color_mode: Some(1),
                display_id: Some(3),
                ..Default::default()
            }),
            ..Default::default()
        });

        let seeded = app.config();
        assert_eq!(seeded.language, "zh-Hans");
        assert_eq!(seeded.color_mode, ColorMode::Light);
        assert_eq!(seeded.display_id, 3);
        assert!(app.apply_init_context_configuration().is_none());

        app.run_loop(|_| {});
        app.set_init_context(AbilityInitContext {
            configuration: Some(AbilityInitConfiguration {
                color_mode: Some(0),
                ..Default::default()
            }),
            ..Default::default()
        });
        assert_eq!(app.config().color_mode, ColorMode::Light);

        let changed = app
            .apply_init_context_configuration()
            .expect("rebuild applies the merged init-context configuration");
        assert_eq!(changed.color_mode, ColorMode::Dark);
        assert_eq!(app.config().color_mode, ColorMode::Dark);
        assert!(app.apply_init_context_configuration().is_none());
    }

    #[test]
    fn set_init_context_exposes_sandbox_directories() {
        let app = OpenHarmonyApp::new();
        assert_eq!(app.base_path(), None);
        assert_eq!(app.cache_path(), None);
        assert_eq!(app.temp_path(), None);
        assert_eq!(app.pref_path(), None);

        app.set_init_context(AbilityInitContext {
            base_path: Some("/data/storage/el2/base/haps/entry/files".to_string()),
            cache_path: Some("/data/storage/el2/base/haps/entry/cache".to_string()),
            temp_path: Some("/data/storage/el2/base/haps/entry/temp".to_string()),
            pref_path: Some("/data/storage/el2/base/haps/entry/preferences".to_string()),
            ..Default::default()
        });

        assert_eq!(
            app.base_path().as_deref(),
            Some("/data/storage/el2/base/haps/entry/files")
        );
        assert_eq!(
            app.cache_path().as_deref(),
            Some("/data/storage/el2/base/haps/entry/cache")
        );
        assert_eq!(
            app.temp_path().as_deref(),
            Some("/data/storage/el2/base/haps/entry/temp")
        );
        assert_eq!(
            app.pref_path().as_deref(),
            Some("/data/storage/el2/base/haps/entry/preferences")
        );
    }
}
