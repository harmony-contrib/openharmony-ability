use std::sync::Arc;

use napi_derive_ohos::napi;
use napi_ohos::{
    bindgen_prelude::{FnArgs, Function, FunctionCallContext, JsObjectValue, Object},
    Env, Result,
};

use crate::{
    app::{decode_saved_state, encode_saved_state},
    AvoidArea, AvoidAreaInfo, AvoidAreaType, BridgePluginDeclaration, ContentRect, DisplayPosition,
    Event, MemoryLevel, OpenHarmonyApp, PluginLifecycleEvent, Rect, SaveSaver, Size,
    StageEventType, WantParameterEntry,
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
    pub on_ability_save_state: Function<'a, (), String>,
    pub on_window_stage_event: Function<'a, i32, ()>,
    pub on_window_size_change: Function<'a, Object<'a>, ()>,
    pub on_window_rect_change: Function<'a, Object<'a>, ()>,
    pub on_window_focus_change: Function<'a, Object<'a>, ()>,
    pub on_avoid_area_change: Function<'a, Object<'a>, ()>,
    /// Settles a pending [`OpenHarmonyApp::create_os_window`] entry
    /// (`(windowId, registered, nativeWindowId?)`). Returns `true` when passive
    /// `api-15` native mouse observation is active for `windowId`.
    pub on_float_window_registered: Function<'a, FnArgs<(i64, bool, Option<i32>)>, bool>,
    /// Whether a pre-allocated [`OpenHarmonyApp::create_os_window`] entry is still
    /// awaiting ArkTS `ManagedWindowCreator.createSubWindow` intake.
    pub on_is_window_intake_pending: Function<'a, i64, bool>,
    /// Marks ArkTS `ManagedWindowCreator.createSubWindow` intake complete for `windowId`
    /// without settling full window creation readiness.
    pub on_window_intake_complete: Function<'a, i64, ()>,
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
    /// ArkTS pre-IME key forward with `{ keyCode, action, deviceId }`
    /// (`action`: 0 = Down, 1 = Up).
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

fn window_id_arg(ctx: &FunctionCallContext<'_>, index: usize) -> i64 {
    ctx.get::<Option<i64>>(index).ok().flatten().unwrap_or(0)
}

fn is_empty_rect(rect: Rect) -> bool {
    rect.width <= 0 || rect.height <= 0
}

fn is_empty_avoid_area(area_type: AvoidAreaType, area: &AvoidArea) -> bool {
    // OpenHarmony's CreateJsAvoidArea reports TYPE_CUTOUT with visible=false even when a cutout
    // rect is non-empty, and reports non-cutout types with visible=true even when all four rects
    // are 0x0.
    (area_type != AvoidAreaType::Cutout && !area.visible)
        || (is_empty_rect(area.left_rect)
            && is_empty_rect(area.top_rect)
            && is_empty_rect(area.right_rect)
            && is_empty_rect(area.bottom_rect))
}

fn apply_avoid_area_change(
    avoid_areas: &mut std::collections::HashMap<(i64, AvoidAreaType), AvoidArea>,
    window_id: i64,
    area_type: AvoidAreaType,
    avoid_area: AvoidArea,
) -> bool {
    if is_empty_avoid_area(area_type, &avoid_area) {
        avoid_areas.remove(&(window_id, area_type)).is_some()
    } else {
        avoid_areas.insert((window_id, area_type), avoid_area) != Some(avoid_area)
    }
}

/// Creates the per-session lifecycle callback object returned to ArkTS.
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
        .callee_handled::<false>()
        .build()?;

    {
        let wake = Arc::new(crate::waker::InputWake {
            queue: app.input_queue.clone(),
            callback: Some(tsfn),
            scheduled: std::sync::atomic::AtomicBool::new(false),
        });
        app.waker
            .write()
            .map_err(|_| napi_ohos::Error::from_reason("Failed to write app waker"))?
            .replace(wake);
    }

    let on_memory_level_app = app.clone();
    let on_memory_level: Function<'_, i32, ()> =
        env.create_function_from_closure("memory_level", move |ctx| {
            let level = ctx.first_arg::<i32>()?;
            let _ = on_memory_level_app
                .dispatch_plugin_lifecycle(PluginLifecycleEvent::MemoryLevel { level });
            if MemoryLevel::from(level).is_low_or_critical() {
                on_memory_level_app.emit_event(Event::LowMemory);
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
                configuration_updated_app.emit_event(Event::ConfigChanged(configuration));
            }
            Ok(())
        })?;

    let window_stage_event_app = app.clone();
    let window_stage_event =
        env.create_function_from_closure("window_stage_event", move |ctx| {
            let event_type = ctx.first_arg::<i32>()?;
            let state_event = match StageEventType::try_from(event_type) {
                Ok(event) => event,
                Err(value) => {
                    crate::warn!("[ability] unknown StageEventType value {}, ignoring", value);
                    return Ok(());
                }
            };
            let _ = window_stage_event_app
                .dispatch_plugin_lifecycle(PluginLifecycleEvent::WindowStageEvent { event_type });
            match state_event {
                StageEventType::Shown => window_stage_event_app.emit_event(Event::Start),
                StageEventType::Active => {
                    window_stage_event_app.emit_event(Event::GainedFocus { window_id: 0 });
                }
                StageEventType::Inactive => {
                    window_stage_event_app.emit_event(Event::LostFocus { window_id: 0 });
                }
                StageEventType::Hidden => window_stage_event_app.emit_event(Event::Stop),
                StageEventType::Resumed => window_stage_event_app.emit_event_resume(),
                StageEventType::Paused => window_stage_event_app.emit_event(Event::Pause),
            }
            Ok(())
        })?;

    let window_resize_app = app.clone();
    let window_resize = env.create_function_from_closure("window_resize", move |ctx| {
        let size = ctx.first_arg::<Object>()?;
        let width = size.get_named_property::<i32>("width")?;
        let height = size.get_named_property::<i32>("height")?;
        let window_id = size.get_named_property::<i64>("windowId").unwrap_or(0);

        window_resize_app.emit_event(Event::WindowResize {
            window_id,
            size: Size { width, height },
        });
        Ok(())
    })?;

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
            window_rect_app.set_window_rects(window_id, rect, drawable);

            window_rect_app.emit_event(Event::ContentRectChange(ContentRect {
                reason: reason.into(),
                rect,
                window_id,
            }));
            Ok(())
        })?;

    let window_focus_app = app.clone();
    let window_focus_change =
        env.create_function_from_closure("window_focus_change", move |ctx| {
            let options = ctx.first_arg::<Object>()?;
            let window_id = options.get_named_property::<i64>("windowId")?;
            let focused = options.get_named_property::<bool>("focused")?;
            window_focus_app.emit_event(Event::WindowFocusChanged { window_id, focused });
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

        let changed = {
            let mut inner = avoid_area_change_app.inner.write().unwrap();
            apply_avoid_area_change(&mut inner.avoid_areas, window_id, area_type, avoid_area)
        };

        if changed {
            avoid_area_change_app.emit_event(Event::AvoidAreaChange(AvoidAreaInfo {
                window_id,
                area_type,
                area: avoid_area,
            }));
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
                false
            };
            Ok(native_mouse_tracked)
        })?;

    #[cfg(feature = "window")]
    let is_window_intake_pending_app = app.clone();
    let on_is_window_intake_pending: Function<'_, i64, bool> =
        env.create_function_from_closure("is_window_intake_pending", move |ctx| {
            let window_id = ctx.first_arg::<i64>()?;
            #[cfg(feature = "window")]
            {
                Ok(is_window_intake_pending_app
                    .window_creation
                    .is_intake_pending(window_id))
            }
            #[cfg(not(feature = "window"))]
            {
                let _ = window_id;
                Ok(false)
            }
        })?;

    #[cfg(feature = "window")]
    let window_intake_complete_app = app.clone();
    let on_window_intake_complete: Function<'_, i64, ()> =
        env.create_function_from_closure("window_intake_complete", move |ctx| {
            let window_id = ctx.first_arg::<i64>()?;
            #[cfg(feature = "window")]
            window_intake_complete_app
                .window_creation
                .mark_intake_complete(window_id);
            #[cfg(not(feature = "window"))]
            let _ = window_id;
            Ok(())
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
            on_window_stage_create_app.emit_event(Event::WindowCreate);
            Ok(native_mouse_tracked)
        })?;

    let on_window_stage_destroy_app = app.clone();
    let on_window_stage_destroy =
        env.create_function_from_closure("on_window_stage_destroy", move |ctx| {
            let window_id = window_id_arg(&ctx, 0);
            on_window_stage_destroy_app.dispatch_window_stage_destroyed(window_id);
            Ok(())
        })?;

    let on_ability_create_app = app.clone();
    let on_ability_create: Function<'_, String, ()> =
        env.create_function_from_closure("on_ability_create", move |ctx| {
            let restored_state = ctx.first_arg::<String>().unwrap_or_default();
            if let Some(bytes) = decode_saved_state(&restored_state) {
                on_ability_create_app.save(bytes);
            } else {
                on_ability_create_app.clear_saved_state();
            }
            let _ = on_ability_create_app
                .dispatch_plugin_lifecycle(PluginLifecycleEvent::AbilityCreated { restored_state });
            on_ability_create_app.emit_event(Event::Create);
            if let Some(configuration) = on_ability_create_app.apply_init_context_configuration() {
                let _ = on_ability_create_app
                    .dispatch_plugin_lifecycle(PluginLifecycleEvent::ConfigurationUpdated);
                on_ability_create_app.emit_event(Event::ConfigChanged(configuration));
            }
            Ok(())
        })?;

    let on_ability_destroy_app = app.clone();
    let on_ability_destroy =
        env.create_function_from_closure("on_ability_destroy", move |_ctx| {
            on_ability_destroy_app.clear_all_window_mouse_observers();
            let _ = on_ability_destroy_app
                .dispatch_plugin_lifecycle(PluginLifecycleEvent::AbilityDestroyed);
            on_ability_destroy_app.emit_event(Event::Destroy);
            Ok(())
        })?;

    let on_prepare_to_terminate_app = app.clone();
    let on_prepare_to_terminate: Function<'_, (), bool> =
        env.create_function_from_closure("prepare_to_terminate", move |_ctx| {
            let answer = crate::TerminateAnswer::new();
            on_prepare_to_terminate_app
                .emit_event_sync(Event::PrepareToTerminate { answer: &answer });
            Ok(answer.is_prevented())
        })?;

    let on_ability_save_state_app = app.clone();
    let on_ability_save_state: Function<'_, (), String> =
        env.create_function_from_closure("on_ability_save_state", move |_ctx| {
            let save_saver = SaveSaver {
                app: &on_ability_save_state_app,
            };
            on_ability_save_state_app.emit_event_sync(Event::SaveState(save_saver));
            Ok(encode_saved_state(on_ability_save_state_app.load()))
        })?;

    let keyboard_event_callback_app = app.clone();
    let keyboard_event_callback =
        env.create_function_from_closure("keyboard_event_callback", move |ctx| {
            let event_type = ctx.first_arg::<i32>()?;
            keyboard_event_callback_app.emit_event(Event::KeyboardEvent(event_type));
            Ok(())
        })?;

    let key_event_app = app.clone();
    let key_event = env.create_function_from_closure("key_event", move |ctx| {
        use crate::xcomponent::{Action, EventSource, KeyCode, KeyEventData};
        let data = ctx.first_arg::<Object>()?;
        let key_code = data.get_named_property::<i32>("keyCode")?;
        let action = data.get_named_property::<i32>("action")?;
        let device_id = data.get_named_property::<i64>("deviceId")?;
        let code = KeyCode::try_from_raw(key_code).unwrap_or(KeyCode::Unknown);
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
            timestamp: 0,
        });
        Ok(())
    })?;

    let on_new_want_app = app.clone();
    let on_new_want = env.create_function_from_closure("on_new_want", move |ctx| {
        let data = ctx.first_arg::<Object>()?;
        let uri = data.get_named_property::<String>("uri")?;
        let is_continuation = data
            .get_named_property::<bool>("isContinuation")
            .unwrap_or(false);
        let continuation_data = data
            .get::<String>("continuationData")
            .ok()
            .flatten()
            .unwrap_or_default();
        let parameters = data
            .get::<Vec<WantParameterEntry>>("parameters")
            .ok()
            .flatten()
            .unwrap_or_default();
        on_new_want_app.store_want_parameters(parameters);
        on_new_want_app.store_continuation(is_continuation, &continuation_data);
        on_new_want_app.emit_event(Event::NewWant { uri });
        Ok(())
    })?;

    let on_ability_create_with_want_app = app.clone();
    let on_ability_create_with_want =
        env.create_function_from_closure("on_ability_create_with_want", move |ctx| {
            let data = ctx.first_arg::<Object>()?;
            let uri = data.get_named_property::<String>("uri")?;
            on_ability_create_with_want_app.store_initial_want_uri(&uri);
            let is_continuation = data
                .get_named_property::<bool>("isContinuation")
                .unwrap_or(false);
            let continuation_data = data
                .get::<String>("continuationData")
                .ok()
                .flatten()
                .unwrap_or_default();
            let parameters = data
                .get::<Vec<WantParameterEntry>>("parameters")
                .ok()
                .flatten()
                .unwrap_or_default();
            on_ability_create_with_want_app.store_want_parameters(parameters);
            on_ability_create_with_want_app.store_continuation(is_continuation, &continuation_data);
            Ok(())
        })?;

    Ok(ApplicationLifecycle {
        is_desktop: crate::version::is_desktop_form(),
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
            on_window_rect_change: window_rect_change,
            on_window_focus_change: window_focus_change,
            on_window_size_change: window_resize,
            on_avoid_area_change: avoid_area_change,
            on_float_window_registered: float_registered,
            on_is_window_intake_pending,
            on_window_intake_complete,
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

#[cfg(test)]
mod tests {
    use super::*;
    use std::collections::HashMap;

    #[test]
    fn apply_avoid_area_change_clears_stale_entries_and_suppresses_absent_empty_updates() {
        let mut avoid_areas: HashMap<(i64, AvoidAreaType), AvoidArea> = HashMap::new();
        let system_bar = AvoidArea {
            visible: true,
            top_rect: Rect {
                top: 0,
                left: 0,
                width: 1200,
                height: 48,
            },
            ..Default::default()
        };
        let cutout = AvoidArea {
            visible: false,
            top_rect: Rect {
                top: 0,
                left: 500,
                width: 120,
                height: 36,
            },
            ..Default::default()
        };
        let empty = AvoidArea::default();

        // Seeding active main-window avoid area emits once; identical repeat is a no-op.
        assert!(apply_avoid_area_change(
            &mut avoid_areas,
            0,
            AvoidAreaType::System,
            system_bar
        ));
        assert!(!apply_avoid_area_change(
            &mut avoid_areas,
            0,
            AvoidAreaType::System,
            system_bar
        ));
        // Non-empty rect with visible=false (e.g. cutout) is preserved.
        assert!(apply_avoid_area_change(
            &mut avoid_areas,
            0,
            AvoidAreaType::Cutout,
            cutout
        ));

        // Empty update for an inactive type never present does not insert or emit.
        assert!(!apply_avoid_area_change(
            &mut avoid_areas,
            0,
            AvoidAreaType::Keyboard,
            empty
        ));
        assert!(!avoid_areas.contains_key(&(0, AvoidAreaType::Keyboard)));

        // Component rebind to a sub-window with empty System area clears the stale main entry once.
        assert!(apply_avoid_area_change(
            &mut avoid_areas,
            0,
            AvoidAreaType::System,
            empty
        ));
        assert!(!avoid_areas.contains_key(&(0, AvoidAreaType::System)));
        assert!(!apply_avoid_area_change(
            &mut avoid_areas,
            0,
            AvoidAreaType::System,
            empty
        ));
        // Cutout entry remains untouched until cleared.
        assert_eq!(avoid_areas.get(&(0, AvoidAreaType::Cutout)), Some(&cutout));
    }

    #[test]
    fn apply_avoid_area_change_treats_visible_true_with_zero_rects_as_empty() {
        let mut avoid_areas: HashMap<(i64, AvoidAreaType), AvoidArea> = HashMap::new();
        let visible_empty = AvoidArea {
            visible: true,
            ..Default::default()
        };
        let active_keyboard = AvoidArea {
            visible: true,
            bottom_rect: Rect {
                top: 1800,
                left: 0,
                width: 1200,
                height: 600,
            },
            ..Default::default()
        };
        let hidden_system_with_stale_rect = AvoidArea {
            visible: false,
            top_rect: Rect {
                top: 0,
                left: 0,
                width: 1200,
                height: 48,
            },
            ..Default::default()
        };

        // OHOS 6.0 CreateJsAvoidArea sets visible=true with four 0x0 rects for closed
        // keyboards and empty system bars: must not insert when absent.
        for area_type in [
            AvoidAreaType::System,
            AvoidAreaType::Keyboard,
            AvoidAreaType::NavigationIndicator,
            AvoidAreaType::Cutout,
        ] {
            assert!(!apply_avoid_area_change(
                &mut avoid_areas,
                0,
                area_type,
                visible_empty
            ));
            assert!(!avoid_areas.contains_key(&(0, area_type)));
        }

        // Seed an active keyboard inset, then close it with visible=true and four 0x0 rects:
        // removes the cached entry once, and a repeat is a no-op.
        assert!(apply_avoid_area_change(
            &mut avoid_areas,
            0,
            AvoidAreaType::Keyboard,
            active_keyboard
        ));
        assert_eq!(
            avoid_areas.get(&(0, AvoidAreaType::Keyboard)),
            Some(&active_keyboard)
        );
        assert!(apply_avoid_area_change(
            &mut avoid_areas,
            0,
            AvoidAreaType::Keyboard,
            visible_empty
        ));
        assert!(!avoid_areas.contains_key(&(0, AvoidAreaType::Keyboard)));
        assert!(!apply_avoid_area_change(
            &mut avoid_areas,
            0,
            AvoidAreaType::Keyboard,
            visible_empty
        ));

        // Non-cutout visible=false is treated as empty even if a rect is non-zero.
        assert!(!apply_avoid_area_change(
            &mut avoid_areas,
            0,
            AvoidAreaType::System,
            hidden_system_with_stale_rect
        ));
        assert!(!avoid_areas.contains_key(&(0, AvoidAreaType::System)));
    }
}
