use std::sync::Arc;

use napi_derive_ohos::napi;
use napi_ohos::{
    bindgen_prelude::{FnArgs, Function, FunctionCallContext, JsObjectValue, Object},
    Env, Result,
};

use crate::{
    AvoidArea, AvoidAreaInfo, AvoidAreaType, BridgePluginDeclaration, ContentRect, DisplayPosition,
    EdgeInsets, Event, OpenHarmonyApp, PluginLifecycleEvent, Rect, SaveLoader, SaveSaver, Size,
    StageEventType, WAKER,
};

#[napi(object)]
pub struct EnvironmentCallback<'a> {
    pub on_configuration_updated: Function<'a, (), ()>,
    pub on_memory_level: Function<'a, i32, ()>,
    /// Invoked with the current multi-display layout (`[{ id, x, y }]`) when
    /// display listeners are registered and on display `add`/`remove`/`change`.
    pub on_display_layout_change: Function<'a, Vec<DisplayPosition>, ()>,
}

#[napi(object)]
pub struct WindowStageEventCallback<'a> {
    pub on_window_stage_create: Function<'a, Option<i32>, bool>,
    pub on_window_stage_destroy: Function<'a, (), ()>,
    pub on_ability_create: Function<'a, String, ()>,
    pub on_ability_destroy: Function<'a, (), ()>,
    pub on_ability_save_state: Function<'a, (), ()>,
    pub on_ability_restore_state: Function<'a, (), ()>,
    pub on_window_stage_event: Function<'a, i32, ()>,
    pub on_window_size_change: Function<'a, Object<'a>, ()>,
    pub on_window_rect_change: Function<'a, Object<'a>, ()>,
    pub on_window_focus_change: Function<'a, Object<'a>, ()>,
    pub on_avoid_area_change: Function<'a, Object<'a>, ()>,
    /// Settles a pending [`crate::window::create_os_window`] entry
    /// (`(windowId, registered, nativeWindowId?)`). Returns `true` when passive
    /// `api-15` native mouse observation is active for `windowId`.
    pub on_float_window_registered: Function<'a, FnArgs<(i64, bool, Option<i32>)>, bool>,
    /// Prunes per-window caches and emits [`Event::SubWindowClosed`] when a
    /// non-main window (`windowId > 0`) closes.
    pub on_sub_window_closed: Function<'a, i64, ()>,
    /// Dispatches [`Event::WindowCloseRequested`] before ArkTS destroys a window.
    pub on_window_close_requested: Function<'a, i64, ()>,
    /// Dispatches [`Event::WindowStatusChanged`] (`(windowId, status)`).
    pub on_window_status_change: Function<'a, FnArgs<(i64, i32)>, ()>,
    /// Feeds screen-global `vp` cursor position on API 12 fallback paths.
    pub on_cursor_move: Function<'a, FnArgs<(f64, f64)>, ()>,
    /// Reads the pre-registered source-side continuation snapshot for `onContinue`.
    pub on_read_continue_snapshot: Function<'a, (), String>,
    pub on_new_want: Function<'a, Object<'a>, ()>,
    pub on_ability_create_with_want: Function<'a, Object<'a>, ()>,
    /// PC/2in1 pre-close probe (`UIAbility.onPrepareToTerminateAsync`). Returns
    /// `true` to cancel termination, `false` to allow it.
    pub on_prepare_to_terminate: Function<'a, (), bool>,
}

#[napi(object)]
pub struct KeyboardCallback<'a> {
    pub on_keyboard_height_change: Function<'a, i32, ()>,
    /// ArkTS pre-IME key forward (issue Eulogizethesun/tauri#109) with the
    /// payload `{ keyCode, action, deviceId }` (`action`: 0 = Down, 1 = Up).
    /// Named-object payload so later fields can be added without changing the
    /// callback signature.
    pub on_key_event: Function<'a, Object<'a>, ()>,
}

#[napi(object)]
pub struct ApplicationLifecycle<'a> {
    pub is_desktop: bool,
    pub bridge_plugins: Vec<BridgePluginDeclaration>,
    pub environment_callback: EnvironmentCallback<'a>,
    pub window_stage_event_callback: WindowStageEventCallback<'a>,
    pub keyboard_event_callback: KeyboardCallback<'a>,
}

fn parse_rect(rect: Object<'_>) -> Result<Rect> {
    let top = rect.get_named_property::<i32>("top")?;
    let left = rect.get_named_property::<i32>("left")?;
    let width = rect.get_named_property::<i32>("width")?;
    let height = rect.get_named_property::<i32>("height")?;
    Ok(Rect {
        top,
        left,
        width,
        height,
    })
}

fn parse_edge_insets(insets: Object<'_>) -> Result<EdgeInsets> {
    let top = insets.get_named_property::<i32>("top")?;
    let right = insets.get_named_property::<i32>("right")?;
    let bottom = insets.get_named_property::<i32>("bottom")?;
    let left = insets.get_named_property::<i32>("left")?;
    Ok(EdgeInsets {
        top,
        right,
        bottom,
        left,
    })
}

fn window_id_arg(ctx: &FunctionCallContext<'_>, index: usize) -> i64 {
    ctx.get::<Option<i64>>(index).ok().flatten().unwrap_or(0)
}

/// create lifecycle object and return to arkts
pub fn create_lifecycle_handle<'a>(
    env: &'a Env,
    app: OpenHarmonyApp,
) -> Result<ApplicationLifecycle<'a>> {
    let bridge_plugins = app.bridge_plugin_declarations()?;
    let waker_app = app.clone();
    let waker: Function<'_, (), ()> = env.create_function_from_closure("waker", move |_ctx| {
        waker_app.drain_input();
        Ok(())
    })?;

    let tsfn = waker
        .build_threadsafe_function()
        // false matches every other TSFN in this crate (issue #87 minor-1);
        // the closure always returns Ok(()) so the callee-handled error-first
        // argument was never observed.
        .callee_handled::<false>()
        .build()?;

    {
        let wake = Arc::new(crate::waker::InputWake {
            queue: app.input_queue.clone(),
            callback: tsfn,
            scheduled: std::sync::atomic::AtomicBool::new(false),
        });
        app.waker
            .write()
            .map_err(|_| napi_ohos::Error::from_reason("Failed to write app waker"))?
            .replace(wake.clone());
        let mut guard = (*WAKER)
            .write()
            .map_err(|_| napi_ohos::Error::from_reason("Failed to write WAKER"))?;

        guard.replace(wake);
    }

    let on_memory_level_app = app.clone();
    let on_memory_level: Function<'_, i32, ()> =
        env.create_function_from_closure("memory_level", move |ctx| {
            let level = ctx.first_arg::<i32>()?;
            let _ = on_memory_level_app
                .dispatch_plugin_lifecycle(PluginLifecycleEvent::MemoryLevel { level });
            if let Some(ref mut h) = *on_memory_level_app.event_loop.borrow_mut() {
                h(Event::LowMemory)
            }
            Ok(())
        })?;

    let configuration_updated_app = app.clone();
    let on_configuration_updated =
        env.create_function_from_closure("configuration_updated", move |ctx| {
            let raw = ctx.first_arg::<Object>()?;
            let update = crate::AbilityInitConfiguration::from_object(&raw)?;
            let (configuration, changed) = {
                let mut inner = configuration_updated_app.inner.write().map_err(|_| {
                    napi_ohos::Error::from_reason("Failed to write app configuration")
                })?;
                let next = update.apply_to(&inner.configuration);
                let changed = inner.configuration != next;
                if changed {
                    inner.configuration = next.clone();
                }
                (next, changed)
            };
            if changed {
                let _ = configuration_updated_app
                    .dispatch_plugin_lifecycle(PluginLifecycleEvent::ConfigurationUpdated);
                if let Some(ref mut h) = *configuration_updated_app.event_loop.borrow_mut() {
                    h(Event::ConfigChanged(configuration))
                }
            }
            Ok(())
        })?;

    let window_stage_event_app = app.clone();
    let window_stage_event =
        env.create_function_from_closure("window_stage_event", move |ctx| {
            let event_type = ctx.first_arg::<i32>()?;

            // Unknown codes (a future system event kind) are warned and dropped
            // instead of panicking the bridge thread. Validate before the plugin
            // fan-out so "drop the event" covers plugin lifecycle observers too,
            // not just the tao event loop.
            let state_event = match StageEventType::try_from(event_type) {
                Ok(event) => event,
                Err(value) => {
                    crate::warn!("[ability] unknown StageEventType value {}, ignoring", value);
                    return Ok(());
                }
            };
            let _ = window_stage_event_app
                .dispatch_plugin_lifecycle(PluginLifecycleEvent::WindowStageEvent { event_type });
            if let Some(ref mut h) = *window_stage_event_app.event_loop.borrow_mut() {
                let e = match state_event {
                    StageEventType::Shown => Event::Start,
                    StageEventType::Active => Event::GainedFocus { window_id: 0 },
                    StageEventType::Inactive => Event::LostFocus { window_id: 0 },
                    StageEventType::Hidden => Event::Stop,
                    StageEventType::Resumed => Event::Resume(SaveLoader {
                        app: &window_stage_event_app,
                    }),
                    StageEventType::Paused => Event::Pause,
                };
                h(e)
            }
            Ok(())
        })?;

    // Phase 3 (design.md D6 / task 3.5): ArkTS wraps onWindowSizeChange options as
    // { windowId, width, height }. We read windowId here so tao's run_loop can route
    // WindowResize to the originating window instead of always the main window.
    // windowId is read with a fallback to 0 (main window): a registration path that
    // does not yet wrap the options degrades to the old main-window behavior rather
    // than failing the callback (same tolerance as window_rect_change above).
    let window_resize_app = app.clone();
    let window_resize = env.create_function_from_closure("window_resize", move |ctx| {
        let size = ctx.first_arg::<Object>()?;
        let width = size.get_named_property::<i32>("width")?;
        let height = size.get_named_property::<i32>("height")?;
        let window_id = size.get_named_property::<i64>("windowId").unwrap_or(0);

        if let Some(ref mut h) = *window_resize_app.event_loop.borrow_mut() {
            h(Event::WindowResize {
                window_id,
                size: Size { width, height },
            })
        }
        Ok(())
    })?;

    // ArkTS wraps windowRectChange options as `{ windowId, reason, rect, drawable? }`.
    // Both outer and drawable rects are stored atomically under one lock via
    // `set_window_rects` so concurrent `inner_rect_for` reads never tear.
    let window_rect_app = app.clone();
    let window_rect_change =
        env.create_function_from_closure("window_rect_change", move |ctx| {
            let options = ctx.first_arg::<Object>()?;
            let reason = options.get_named_property::<i32>("reason")?;
            let rect = parse_rect(options.get_named_property::<Object>("rect")?)?;
            let window_id = options.get_named_property::<i64>("windowId").unwrap_or(0);
            let drawable = options
                .get_named_property::<Object>("drawable")
                .ok()
                .and_then(|drawable| parse_rect(drawable).ok());
            let csd_insets = options
                .get_named_property::<Object>("csdInsets")
                .ok()
                .and_then(|insets| parse_edge_insets(insets).ok());
            let real_window_id = options
                .get_named_property::<i32>("realWindowId")
                .ok()
                .filter(|&id| id > 0);
            window_rect_app.set_window_rects_with_csd(
                window_id,
                rect,
                drawable,
                csd_insets,
                real_window_id,
            );

            if let Some(ref mut h) = *window_rect_app.event_loop.borrow_mut() {
                h(Event::ContentRectChange(ContentRect {
                    reason: reason.into(),
                    rect,
                    window_id,
                }))
            }
            Ok(())
        })?;

    let window_focus_app = app.clone();
    let window_focus_change =
        env.create_function_from_closure("window_focus_change", move |ctx| {
            let options = ctx.first_arg::<Object>()?;
            let window_id = options.get_named_property::<i64>("windowId")?;
            let focused = options.get_named_property::<bool>("focused")?;
            if let Some(ref mut handler) = *window_focus_app.event_loop.borrow_mut() {
                handler(Event::WindowFocusChanged { window_id, focused });
            }
            Ok(())
        })?;

    let avoid_area_change_app = app.clone();
    let avoid_area_change = env.create_function_from_closure("avoid_area_change", move |ctx| {
        let options = ctx.first_arg::<Object>()?;
        let window_id = options
            .get_named_property::<i64>("windowId")
            .unwrap_or_else(|_| window_id_arg(&ctx, 1));
        let area_type = AvoidAreaType::from(options.get_named_property::<i32>("type")?);
        let area = options.get_named_property::<Object>("area")?;
        let visible = area.get_named_property::<bool>("visible")?;
        let avoid_area = AvoidArea {
            visible,
            left_rect: parse_rect(area.get_named_property::<Object>("leftRect")?)?,
            top_rect: parse_rect(area.get_named_property::<Object>("topRect")?)?,
            right_rect: parse_rect(area.get_named_property::<Object>("rightRect")?)?,
            bottom_rect: parse_rect(area.get_named_property::<Object>("bottomRect")?)?,
        };

        {
            let mut inner = avoid_area_change_app.inner.write().unwrap();
            inner.avoid_areas.insert((window_id, area_type), avoid_area);
        }

        if let Some(ref mut h) = *avoid_area_change_app.event_loop.borrow_mut() {
            h(Event::AvoidAreaChange(AvoidAreaInfo {
                window_id,
                area_type,
                area: avoid_area,
            }))
        }
        Ok(())
    })?;

    let display_layout = env.create_function_from_closure("display_layout", move |ctx| {
        let layout = ctx.first_arg::<Vec<DisplayPosition>>()?;
        crate::display_layout::set_display_layout(layout);
        Ok(())
    })?;

    let float_registered_app = app.clone();
    let float_registered: Function<'_, FnArgs<(i64, bool, Option<i32>)>, bool> = env
        .create_function_from_closure("float_window_registered", move |ctx| {
            let window_id = ctx.first_arg::<i64>()?;
            let registered = ctx.get::<Option<bool>>(1).ok().flatten().unwrap_or(false);
            let native_window_id = ctx.get::<Option<i32>>(2).ok().flatten().unwrap_or(0);
            #[cfg(feature = "window")]
            float_registered_app
                .window_creation
                .settle(window_id, registered);
            #[cfg(not(feature = "window"))]
            let _ = (window_id, registered);
            let native_mouse_tracked = if registered && native_window_id > 0 {
                float_registered_app.observe_window_mouse(window_id, native_window_id)
            } else {
                if !registered && window_id > 0 {
                    float_registered_app
                        .window_geometry
                        .remove_window(window_id);
                }
                false
            };
            Ok(native_mouse_tracked)
        })?;

    let sub_window_closed_app = app.clone();
    let on_sub_window_closed: Function<'_, i64, ()> =
        env.create_function_from_closure("sub_window_closed", move |ctx| {
            let window_id = ctx.first_arg::<i64>()?;
            sub_window_closed_app.dispatch_sub_window_closed(window_id);
            Ok(())
        })?;

    let window_close_requested_app = app.clone();
    let on_window_close_requested: Function<'_, i64, ()> =
        env.create_function_from_closure("window_close_requested", move |ctx| {
            let window_id = ctx.first_arg::<i64>()?;
            window_close_requested_app.dispatch_window_close_requested(window_id);
            Ok(())
        })?;

    let window_status_change_app = app.clone();
    let on_window_status_change: Function<'_, FnArgs<(i64, i32)>, ()> = env
        .create_function_from_closure("window_status_change", move |ctx| {
            let window_id = ctx.first_arg::<i64>()?;
            let status = ctx.get::<i32>(1)?;
            window_status_change_app.dispatch_window_status_changed(window_id, status);
            Ok(())
        })?;

    let cursor_move_app = app.clone();
    let on_cursor_move: Function<'_, FnArgs<(f64, f64)>, ()> =
        env.create_function_from_closure("cursor_move", move |ctx| {
            let x = ctx.first_arg::<f64>()?;
            let y = ctx.get::<f64>(1)?;
            cursor_move_app.record_cursor_vp(x, y);
            Ok(())
        })?;

    let read_continue_snapshot_app = app.clone();
    let on_read_continue_snapshot: Function<'_, (), String> = env
        .create_function_from_closure("read_continue_snapshot", move |_ctx| {
            Ok(read_continue_snapshot_app.continue_snapshot())
        })?;

    let on_window_stage_create_app = app.clone();
    let on_window_stage_create: Function<'_, Option<i32>, bool> = env
        .create_function_from_closure("on_window_stage_create", move |ctx| {
            let native_window_id = ctx.get::<Option<i32>>(0).ok().flatten().unwrap_or(0);
            let native_mouse_tracked = if native_window_id > 0 {
                on_window_stage_create_app.observe_window_mouse(0, native_window_id)
            } else {
                false
            };
            let _ = on_window_stage_create_app
                .dispatch_plugin_lifecycle(PluginLifecycleEvent::WindowStageCreated);
            if let Some(ref mut h) = *on_window_stage_create_app.event_loop.borrow_mut() {
                h(Event::WindowCreate)
            }
            Ok(native_mouse_tracked)
        })?;

    let on_window_stage_destroy_app = app.clone();
    let on_window_stage_destroy =
        env.create_function_from_closure("on_window_stage_destroy", move |ctx| {
            let window_id = window_id_arg(&ctx, 0);
            on_window_stage_destroy_app.unobserve_window_mouse(window_id);
            let _ = on_window_stage_destroy_app
                .dispatch_plugin_lifecycle(PluginLifecycleEvent::WindowStageDestroyed);
            if let Some(ref mut h) = *on_window_stage_destroy_app.event_loop.borrow_mut() {
                h(Event::WindowDestroy { window_id })
            }
            Ok(())
        })?;

    let on_ability_create_app = app.clone();
    let on_ability_create: Function<'_, String, ()> =
        env.create_function_from_closure("on_ability_create", move |ctx| {
            let restored_state = ctx.first_arg::<String>().unwrap_or_default();
            let _ = on_ability_create_app
                .dispatch_plugin_lifecycle(PluginLifecycleEvent::AbilityCreated { restored_state });
            if let Some(ref mut h) = *on_ability_create_app.event_loop.borrow_mut() {
                h(Event::Create)
            }
            // Apply merged init-context configuration (seeded with ResourceManager values)
            // when a same-process Ability rebuild differs from the previous session.
            if let Some(configuration) = on_ability_create_app.apply_init_context_configuration() {
                let _ = on_ability_create_app
                    .dispatch_plugin_lifecycle(PluginLifecycleEvent::ConfigurationUpdated);
                if let Some(ref mut h) = *on_ability_create_app.event_loop.borrow_mut() {
                    h(Event::ConfigChanged(configuration))
                }
            }
            Ok(())
        })?;

    let on_ability_destroy_app = app.clone();
    let on_ability_destroy =
        env.create_function_from_closure("on_ability_destroy", move |_ctx| {
            on_ability_destroy_app.clear_all_window_mouse_observers();
            let _ = on_ability_destroy_app
                .dispatch_plugin_lifecycle(PluginLifecycleEvent::AbilityDestroyed);
            if let Some(ref mut h) = *on_ability_destroy_app.event_loop.borrow_mut() {
                h(Event::Destroy)
            }
            Ok(())
        })?;

    let on_prepare_to_terminate_app = app.clone();
    let on_prepare_to_terminate: Function<'_, (), bool> =
        env.create_function_from_closure("prepare_to_terminate", move |_ctx| {
            let answer = crate::TerminateAnswer::new();
            if let Ok(mut handler) = on_prepare_to_terminate_app.event_loop.try_borrow_mut() {
                if let Some(h) = handler.as_mut() {
                    h(Event::PrepareToTerminate { answer: &answer })
                }
            }
            Ok(answer.is_prevented())
        })?;

    let on_ability_restore_state_app = app.clone();

    let on_ability_restore_state =
        env.create_function_from_closure("on_ability_restore_state", move |_ctx| {
            let save_loader = SaveLoader {
                app: &on_ability_restore_state_app,
            };

            if let Some(ref mut h) = *on_ability_restore_state_app.event_loop.borrow_mut() {
                h(Event::Resume(save_loader))
            }
            Ok(())
        })?;

    let on_ability_save_state_app = app.clone();
    let on_ability_save_state =
        env.create_function_from_closure("on_ability_save_state", move |_ctx| {
            let save_saver = SaveSaver {
                app: &on_ability_save_state_app,
            };

            if let Some(ref mut h) = *on_ability_save_state_app.event_loop.borrow_mut() {
                h(Event::SaveState(save_saver))
            }
            Ok(())
        })?;

    let keyboard_event_callback_app = app.clone();
    let keyboard_event_callback =
        env.create_function_from_closure("keyboard_event_callback", move |ctx| {
            let event_type = ctx.first_arg::<i32>()?;
            if let Some(ref mut h) = *keyboard_event_callback_app.event_loop.borrow_mut() {
                h(Event::KeyboardEvent(event_type))
            }
            Ok(())
        })?;

    // ArkTS pre-IME key forward (issue Eulogizethesun/tauri#109): MainPage
    // hands keys to BridgeHostRegistry, whose host invokes this closure with
    // `{ keyCode, action, deviceId }`. Mapping and main-thread/input-queue
    // dispatch stay in `OpenHarmonyApp::dispatch_key_event`.
    let key_event_app = app.clone();
    let key_event = env.create_function_from_closure("key_event", move |ctx| {
        use crate::xcomponent::{Action, EventSource, KeyCode, KeyEventData};
        let data = ctx.first_arg::<Object>()?;
        let key_code = data.get_named_property::<i32>("keyCode")?;
        let action = data.get_named_property::<i32>("action")?;
        let device_id = data.get_named_property::<i64>("deviceId")?;
        // try_from_raw, NOT From: EnumFrom's generated From hits unreachable!()
        // on key codes absent from the binding's enum, and the ArkTS InputKit
        // keycode table may be newer — a panic here would cross the NAPI
        // boundary. The raw type is i32 (OH_NativeXComponent_KeyCode;
        // KEY_UNKNOWN = -1).
        let code = KeyCode::try_from_raw(key_code).unwrap_or(KeyCode::Unknown);
        // `action`: 0 = Down, 1 = Up (KeyType only has Down/Up); any other
        // value has no NDK counterpart and is reported as Unknown.
        let action = match action {
            0 => Action::Down,
            1 => Action::Up,
            _ => Action::Unknown,
        };
        key_event_app.dispatch_key_event(KeyEventData {
            code,
            action,
            device_id,
            source: EventSource::Keyboard,
            // `timestamp: 0` is a placeholder, harmless today: tao's
            // OHOS backend never reads this field — repeat detection is
            // keycode-based (pressed-keys set), and the winit-level KeyEvent
            // it dispatches carries no time. (The ArkTS KeyEvent does expose
            // `timestamp` — ns since boot, same unit as the NDK field — so
            // forward it here if a consumer ever appears.)
            timestamp: 0,
        });
        Ok(())
    })?;

    let on_new_want_app = app.clone();
    let on_new_want = env.create_function_from_closure("on_new_want", move |ctx| {
        let data = ctx.first_arg::<Object>()?;
        let uri = data.get_named_property::<String>("uri")?;
        let parameters_json = data.get_named_property::<String>("parametersJson")?;
        // Session state rides the app instance now (issue #87 major-9).
        on_new_want_app.store_want_parameters(&parameters_json);
        // isContinuation is optional-with-fallback: missing or wrong type
        // (older HAR payload) degrades to false rather than failing the callback.
        let is_continuation = data
            .get_named_property::<bool>("isContinuation")
            .unwrap_or(false);
        on_new_want_app.store_continuation(is_continuation, &parameters_json);
        if let Some(ref mut h) = *on_new_want_app.event_loop.borrow_mut() {
            h(Event::NewWant { uri })
        }
        Ok(())
    })?;

    let on_ability_create_with_want_app = app.clone();
    let on_ability_create_with_want =
        env.create_function_from_closure("on_ability_create_with_want", move |ctx| {
            let data = ctx.first_arg::<Object>()?;
            let uri = data.get_named_property::<String>("uri")?;
            on_ability_create_with_want_app.store_initial_want_uri(&uri);
            // Continuation fields are optional-with-fallback: missing or wrong
            // type (older HAR payload) degrades to false / empty rather than
            // failing the callback.
            let is_continuation = data
                .get_named_property::<bool>("isContinuation")
                .unwrap_or(false);
            let parameters_json = data
                .get_named_property::<String>("parametersJson")
                .unwrap_or_default();
            on_ability_create_with_want_app.store_continuation(is_continuation, &parameters_json);
            Ok(())
        })?;

    Ok(ApplicationLifecycle {
        is_desktop: crate::is_desktop_form(),
        bridge_plugins,
        environment_callback: EnvironmentCallback {
            on_configuration_updated,
            on_memory_level,
            on_display_layout_change: display_layout,
        },
        window_stage_event_callback: WindowStageEventCallback {
            on_window_stage_create,
            on_window_stage_destroy,
            on_ability_create,
            on_ability_destroy,
            on_ability_save_state,
            on_ability_restore_state,
            on_window_rect_change: window_rect_change,
            on_window_focus_change: window_focus_change,
            on_window_size_change: window_resize,
            on_avoid_area_change: avoid_area_change,
            on_float_window_registered: float_registered,
            on_sub_window_closed,
            on_window_close_requested,
            on_window_status_change,
            on_cursor_move,
            on_read_continue_snapshot,
            on_window_stage_event: window_stage_event,
            on_new_want,
            on_ability_create_with_want,
            on_prepare_to_terminate,
        },
        keyboard_event_callback: KeyboardCallback {
            on_keyboard_height_change: keyboard_event_callback,
            on_key_event: key_event,
        },
    })
}
