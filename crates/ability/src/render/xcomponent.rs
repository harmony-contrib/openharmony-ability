use std::{
    cell::{Cell, RefCell},
    rc::Rc,
    sync::Arc,
};

use super::pan::GestureTrackers;

use napi_ohos::{Env, Error, Result};
#[cfg(any(
    feature = "api-15",
    feature = "keyboard",
    feature = "mouse",
    feature = "stylus"
))]
use ohos_arkui_binding::arkui_input_binding::UIAxisEventAction;
use ohos_arkui_binding::arkui_input_binding::{UIInputSourceType, UIInputToolType};
use ohos_arkui_binding::component::attribute::{
    ArkUIAttributeBasic, ArkUICommonAttribute, ArkUIEvent, ArkUIGesture,
};
use ohos_arkui_binding::gesture::{
    gesture_data::{GestureData, GestureEventData},
    inner_gesture::Gesture,
};
use ohos_arkui_binding::types::{
    gesture_direction::GestureDirection, gesture_event::GestureEventAction,
};
use ohos_arkui_binding::{
    api::node_custom_event::IntOffset, common::node::ArkUINode, types::advanced::LengthMetricUnit,
};
use ohos_arkui_binding::{ArkUIHandle, RootNode, XComponent};
use ohos_xcomponent_binding::{
    EventSource, KeyEventData, TouchEventData, TouchPointTool, XComponentOffset, XComponentSize,
};

#[cfg(feature = "keyboard")]
use crate::KeyboardEventData;
use crate::{
    app::{emit_queued_event, QueuedEvent},
    input::ArkUiMouseMeta,
    ArkUiInputEvent, AxisEventData, Event, GestureEvent, GesturePhase, InputEvent,
    KeyboardInputDelivery, MouseInputData, OpenHarmonyApp, PanGestureEvent, PinchGestureEvent,
    PointerInputData, Rect, RotationGestureEvent, Size, SwipeGestureEvent, TapGestureEvent,
    TouchInputData, XComponentInputEvent,
};

const PAN_GESTURE_DISTANCE: f64 = 8.0;
const SWIPE_GESTURE_MIN_SPEED: f64 = 100.0;

#[cfg(feature = "keyboard")]
pub(crate) fn request_xcomponent_focus(component: &XComponent) -> Result<()> {
    if crate::version::sdk_api_version() >= 15 {
        component
            .raw()
            .request_focus()
            .map_err(|error| Error::from_reason(error.to_string()))
    } else {
        component
            .set_focus_status(true)
            .map_err(|error| Error::from_reason(error.to_string()))
    }
}

struct RenderOwnerGuard {
    app: OpenHarmonyApp,
    owner: String,
    armed: bool,
}

impl RenderOwnerGuard {
    fn new(app: OpenHarmonyApp, owner: String) -> Self {
        Self {
            app,
            owner,
            armed: true,
        }
    }

    fn disarm(&mut self) {
        self.armed = false;
    }
}

impl Drop for RenderOwnerGuard {
    fn drop(&mut self) {
        if self.armed {
            self.app.release_render(&self.owner);
        }
    }
}

fn gesture_phase(action: &GestureEventAction) -> Option<GesturePhase> {
    if action.contains(GestureEventAction::Accept) {
        Some(GesturePhase::Start)
    } else if action.contains(GestureEventAction::Update) {
        Some(GesturePhase::Update)
    } else if action.contains(GestureEventAction::End) {
        Some(GesturePhase::End)
    } else if action.contains(GestureEventAction::Cancel) {
        Some(GesturePhase::Cancel)
    } else {
        None
    }
}

fn dispatch_input(app: &OpenHarmonyApp, owner: &str, event: InputEvent) {
    let requires_surface = match &event {
        InputEvent::Ime(_) => false,
        InputEvent::XComponent(XComponentInputEvent::Key(_)) => false,
        InputEvent::ArkUi(ArkUiInputEvent::FocusChanged(_)) => false,
        #[cfg(feature = "keyboard")]
        InputEvent::ArkUi(ArkUiInputEvent::Key(_)) => false,
        _ => true,
    };
    if requires_surface && !app.is_render_surface_active(owner) {
        return;
    }
    if let Some(callback) = app.input_callback(owner) {
        callback.send_on_ui_thread(app, event);
    }
}

/// Enqueue a key event forwarded from ArkTS `onKeyPreIme` under the primary
/// render surface's input lifetime, so it takes the exact queue path as the
/// NDK XComponent key callback (`on_key_event` above).
pub(crate) fn dispatch_key_input(app: &OpenHarmonyApp, data: KeyEventData) {
    let Some(owner) = app.main_render_owner() else {
        // Nothing rendered yet: the NDK path would have no owner to deliver
        // to either. Dropping is safe -- tao never saw the key.
        crate::debug!("Cannot dispatch ArkTS key event before the main render surface exists");
        return;
    };
    dispatch_input(
        app,
        &owner,
        InputEvent::XComponent(XComponentInputEvent::Key(data)),
    );
}

#[cfg(feature = "drag")]
fn negotiate_drag(app: &OpenHarmonyApp, owner: &str, event: crate::DragInputData) {
    if !app.is_render_surface_active(owner) {
        return;
    }
    app.drain_input();
    // Drop acceptance is an immediate native reply, not deferred foreground work.
    let event = InputEvent::ArkUi(ArkUiInputEvent::Drag(event));
    let dispatched = match app.render_window_id(owner) {
        Some(0) => app.emit_event_sync(Event::Input(event)),
        Some(window_id) => app.emit_event_sync(Event::SubWindowInput { window_id, event }),
        None => return,
    };
    if !dispatched && app.is_dispatching_event() {
        crate::warn!("Cannot negotiate native drop during a nested application callback");
    }
}

fn dispatch_focus(app: &OpenHarmonyApp, owner: &str, focused: bool) {
    let event = InputEvent::ArkUi(ArkUiInputEvent::FocusChanged(focused));
    dispatch_input(app, owner, event);
}

fn screen_origin(node: *mut std::ffi::c_void) -> Option<IntOffset> {
    // SAFETY: `node` is the non-owning `ArkUI_NodeHandle` borrowed for the duration of this native callback.
    unsafe { ArkUINode::from_raw_handle(node.cast()) }?
        .layout_position_in_screen()
        .ok()
}

fn content_offset_in_window(node: *mut std::ffi::c_void) -> Option<IntOffset> {
    // SAFETY: `node` is the non-owning `ArkUI_NodeHandle` of the live XComponent in this callback.
    unsafe { ArkUINode::from_raw_handle(node.cast()) }?
        .layout_position_in_window()
        .ok()
}

fn release_gestures(xcomponent: &XComponent, gestures: &mut Vec<Gesture>) {
    for gesture in gestures.drain(..) {
        let _ = xcomponent.remove_gesture(&gesture);
        let _ = gesture.dispose();
    }
}

fn is_mouse_pointer(pointer: &PointerInputData) -> bool {
    pointer.source_type == UIInputSourceType::Mouse || pointer.tool_type == UIInputToolType::Mouse
}

fn filter_mouse_generated_touch(mut data: TouchEventData) -> Option<TouchEventData> {
    if data.source == EventSource::Mouse {
        return None;
    }
    let trigger_is_mouse = data
        .touch_points
        .iter()
        .find(|point| point.id == data.id)
        .map(|point| point.event_tool_type == TouchPointTool::Mouse);
    if trigger_is_mouse == Some(true) {
        return None;
    }
    if !data.touch_points.is_empty() {
        let trigger_in_points = trigger_is_mouse.is_some();
        data.touch_points
            .retain(|point| point.event_tool_type != TouchPointTool::Mouse);
        data.num_points = data.touch_points.len() as u32;
        if data.touch_points.is_empty() && trigger_in_points {
            return None;
        }
    }
    Some(data)
}

fn attach_gesture<F, E>(
    xcomponent: &XComponent,
    gestures: &mut Vec<Gesture>,
    gesture: std::result::Result<Gesture, E>,
    actions: GestureEventAction,
    callback: F,
) -> Result<()>
where
    F: Fn(GestureEventData) + 'static,
    E: std::fmt::Display,
{
    let gesture = match gesture {
        Ok(gesture) => gesture,
        Err(error) => {
            release_gestures(xcomponent, gestures);
            return Err(Error::from_reason(error.to_string()));
        }
    };
    if let Err(error) = gesture.on_gesture(actions, callback) {
        let _ = gesture.dispose();
        release_gestures(xcomponent, gestures);
        return Err(Error::from_reason(error.reason.to_string()));
    }
    if let Err(error) = xcomponent.add_gesture_ref(&gesture, None, None) {
        let _ = gesture.dispose();
        release_gestures(xcomponent, gestures);
        return Err(Error::from_reason(error.reason.to_string()));
    }
    gestures.push(gesture);
    Ok(())
}

fn register_gestures(
    xcomponent: &XComponent,
    render_owner: &str,
    app: &OpenHarmonyApp,
    trackers: Rc<RefCell<GestureTrackers>>,
) -> Result<Vec<Gesture>> {
    let mut gestures = Vec::with_capacity(7);
    let continuous_actions = GestureEventAction::Accept
        | GestureEventAction::Update
        | GestureEventAction::End
        | GestureEventAction::Cancel;

    let tap_app = app.clone();
    let tap_owner = render_owner.to_owned();
    let tap = Gesture::create_tap_gesture_with_distance_threshold(1, 1, PAN_GESTURE_DISTANCE)
        .or_else(|_| Gesture::create_tap_gesture(1, 1));
    attach_gesture(
        xcomponent,
        &mut gestures,
        tap,
        GestureEventAction::Accept,
        move |event| {
            let Some(pointer) = event.input.map(PointerInputData::from) else {
                return;
            };
            if is_mouse_pointer(&pointer) {
                return;
            }
            dispatch_input(
                &tap_app,
                &tap_owner,
                InputEvent::ArkUi(ArkUiInputEvent::Gesture(GestureEvent::Tap(
                    TapGestureEvent { pointer },
                ))),
            );
        },
    )?;

    let double_tap_app = app.clone();
    let double_tap_owner = render_owner.to_owned();
    let double_tap =
        Gesture::create_tap_gesture_with_distance_threshold(1, 2, PAN_GESTURE_DISTANCE)
            .or_else(|_| Gesture::create_tap_gesture(1, 2));
    attach_gesture(
        xcomponent,
        &mut gestures,
        double_tap,
        GestureEventAction::Accept,
        move |event| {
            let Some(pointer) = event.input.map(PointerInputData::from) else {
                return;
            };
            if is_mouse_pointer(&pointer) {
                return;
            }
            dispatch_input(
                &double_tap_app,
                &double_tap_owner,
                InputEvent::ArkUi(ArkUiInputEvent::Gesture(GestureEvent::DoubleTap(
                    TapGestureEvent { pointer },
                ))),
            );
        },
    )?;

    let long_press_app = app.clone();
    let long_press_owner = render_owner.to_owned();
    let long_press_trackers = trackers.clone();
    attach_gesture(
        xcomponent,
        &mut gestures,
        Gesture::create_long_gesture(1, false, 500),
        GestureEventAction::Accept | GestureEventAction::End | GestureEventAction::Cancel,
        move |event| {
            if !long_press_app.is_render_surface_active(&long_press_owner) {
                long_press_trackers.borrow_mut().reset();
                return;
            }
            let Some(phase) = gesture_phase(&event.event_action_type) else {
                return;
            };
            let pointer = event.input.map(PointerInputData::from);
            if pointer.as_ref().is_some_and(is_mouse_pointer) {
                return;
            }
            let long_press_event = match phase {
                GesturePhase::Cancel => long_press_trackers.borrow_mut().long_press.cancel(pointer),
                GesturePhase::End => long_press_trackers
                    .borrow_mut()
                    .long_press
                    .update(phase, pointer, false),
                GesturePhase::Start => {
                    let GestureData::LongPress(data) = event.event_action_data else {
                        return;
                    };
                    long_press_trackers.borrow_mut().long_press.update(
                        phase,
                        pointer,
                        data.repeat != 0,
                    )
                }
                GesturePhase::Update => None,
            };
            if let Some(event) = long_press_event {
                dispatch_input(
                    &long_press_app,
                    &long_press_owner,
                    InputEvent::ArkUi(ArkUiInputEvent::Gesture(GestureEvent::LongPress(event))),
                );
            }
        },
    )?;

    let pan_app = app.clone();
    let pan_owner = render_owner.to_owned();
    let pan_trackers = trackers.clone();
    attach_gesture(
        xcomponent,
        &mut gestures,
        Gesture::create_pan_gesture(1, GestureDirection::All, PAN_GESTURE_DISTANCE),
        continuous_actions,
        move |event| {
            if !pan_app.is_render_surface_active(&pan_owner) {
                pan_trackers.borrow_mut().reset();
                return;
            }
            let Some(phase) = gesture_phase(&event.event_action_type) else {
                return;
            };
            let pointer = event.input.map(PointerInputData::from);
            if pointer.as_ref().is_some_and(is_mouse_pointer) {
                return;
            }
            let pan_event = if phase == GesturePhase::Cancel {
                pan_trackers.borrow_mut().pan.cancel(pointer)
            } else {
                let Some(pointer) = pointer else { return };
                let GestureData::Pan(data) = event.event_action_data else {
                    return;
                };
                pan_trackers.borrow_mut().pan.update(PanGestureEvent {
                    pointer,
                    phase,
                    delta_x: 0.0,
                    delta_y: 0.0,
                    offset_x: data.offset_x,
                    offset_y: data.offset_y,
                    velocity: data.velocity,
                    velocity_x: data.velocity_x,
                    velocity_y: data.velocity_y,
                })
            };
            if let Some(event) = pan_event {
                dispatch_input(
                    &pan_app,
                    &pan_owner,
                    InputEvent::ArkUi(ArkUiInputEvent::Gesture(GestureEvent::Pan(event))),
                );
            }
        },
    )?;

    let pinch_app = app.clone();
    let pinch_owner = render_owner.to_owned();
    let pinch_trackers = trackers.clone();
    attach_gesture(
        xcomponent,
        &mut gestures,
        Gesture::create_pinch_gesture(2, PAN_GESTURE_DISTANCE),
        continuous_actions,
        move |event| {
            if !pinch_app.is_render_surface_active(&pinch_owner) {
                pinch_trackers.borrow_mut().reset();
                return;
            }
            let Some(phase) = gesture_phase(&event.event_action_type) else {
                return;
            };
            let pointer = event.input.map(PointerInputData::from);
            if pointer.as_ref().is_some_and(is_mouse_pointer) {
                return;
            }
            let pinch_event = if phase == GesturePhase::Cancel {
                pinch_trackers.borrow_mut().pinch.cancel(pointer)
            } else {
                let Some(pointer) = pointer else { return };
                let GestureData::Pinch(data) = event.event_action_data else {
                    return;
                };
                pinch_trackers.borrow_mut().pinch.update(PinchGestureEvent {
                    pointer,
                    phase,
                    scale: data.scale,
                    delta_scale: 0.0,
                    center_x: data.center_x,
                    center_y: data.center_y,
                })
            };
            if let Some(event) = pinch_event {
                dispatch_input(
                    &pinch_app,
                    &pinch_owner,
                    InputEvent::ArkUi(ArkUiInputEvent::Gesture(GestureEvent::Pinch(event))),
                );
            }
        },
    )?;

    let rotation_app = app.clone();
    let rotation_owner = render_owner.to_owned();
    let rotation_trackers = trackers;
    attach_gesture(
        xcomponent,
        &mut gestures,
        Gesture::create_rotation_gesture(2, 1.0),
        continuous_actions,
        move |event| {
            if !rotation_app.is_render_surface_active(&rotation_owner) {
                rotation_trackers.borrow_mut().reset();
                return;
            }
            let Some(phase) = gesture_phase(&event.event_action_type) else {
                return;
            };
            let pointer = event.input.map(PointerInputData::from);
            if pointer.as_ref().is_some_and(is_mouse_pointer) {
                return;
            }
            let rotation_event = if phase == GesturePhase::Cancel {
                rotation_trackers.borrow_mut().rotation.cancel(pointer)
            } else {
                let Some(pointer) = pointer else { return };
                let GestureData::Rotation(data) = event.event_action_data else {
                    return;
                };
                rotation_trackers
                    .borrow_mut()
                    .rotation
                    .update(RotationGestureEvent {
                        pointer,
                        phase,
                        angle: data.angle,
                        delta_angle: 0.0,
                    })
            };
            if let Some(event) = rotation_event {
                dispatch_input(
                    &rotation_app,
                    &rotation_owner,
                    InputEvent::ArkUi(ArkUiInputEvent::Gesture(GestureEvent::Rotation(event))),
                );
            }
        },
    )?;

    let swipe_app = app.clone();
    let swipe_owner = render_owner.to_owned();
    attach_gesture(
        xcomponent,
        &mut gestures,
        Gesture::create_swipe_gesture(1, GestureDirection::All, SWIPE_GESTURE_MIN_SPEED),
        continuous_actions,
        move |event| {
            let Some(phase) = gesture_phase(&event.event_action_type) else {
                return;
            };
            let Some(pointer) = event.input.map(PointerInputData::from) else {
                return;
            };
            if is_mouse_pointer(&pointer) {
                return;
            }
            let GestureData::Swipe(data) = event.event_action_data else {
                return;
            };
            dispatch_input(
                &swipe_app,
                &swipe_owner,
                InputEvent::ArkUi(ArkUiInputEvent::Gesture(GestureEvent::Swipe(
                    SwipeGestureEvent {
                        pointer,
                        phase,
                        angle: data.angle,
                        velocity: data.velocity,
                    },
                ))),
            );
        },
    )?;

    Ok(gestures)
}

/// create lifecycle object and return to arkts
pub fn render(
    env: &Env,
    slot: ArkUIHandle,
    render_owner: String,
    app: OpenHarmonyApp,
    native_window_id: i32,
) -> Result<RootNode> {
    render_for_window(env, slot, render_owner, app, 0, native_window_id)
}

pub fn render_for_window(
    _env: &Env,
    slot: ArkUIHandle,
    render_owner: String,
    app: OpenHarmonyApp,
    window_id: i64,
    native_window_id: i32,
) -> Result<RootNode> {
    if native_window_id < 0 {
        return Err(Error::from_reason(
            "Native render requires a nonnegative platform Window ID (0 = main)",
        ));
    }

    // All eager `get_helper()` TSFN inits (statusbar tray, vibrancy, clipboard image,
    // updater, account, autostart, opener) have been removed. They were all dead
    // paths: `set_helper` is never called after the #[ability] derive refactor, so
    // every `get_helper()` returned None and these inits logged "ArkHelper not
    // initialized" on every startup (noise, not functional bugs). Consumers have
    // migrated to typed bridge facades (WindowClient / ClipboardClient /
    // AutostartClient / plugin-statusbar / plugin-menu) or still call legacy
    // top-level fns directly (opener::reveal_in_dir — see decoupling task #6
    // B-group; the updater / account facades live in the dedicated
    // plugin-updater / plugin-account crates). Do NOT re-add eager `get_helper()`
    // TSFN inits here — new capability goes through bridge plugins.

    let mut root = RootNode::new(slot);
    let mut xcomponent_native =
        XComponent::new().map_err(|e| Error::from_reason(e.reason.to_string()))?;
    // GPUI and the native surface use physical pixels. ArkUI node callbacks otherwise
    // inherit VP units, even though UIInputEvent getters are documented as pixels.
    xcomponent_native
        .raw()
        .set_length_metric_unit(LengthMetricUnit::Px)
        .map_err(|e| Error::from_reason(e.to_string()))?;
    xcomponent_native
        .background_color(0x0000_0000)
        .map_err(|e| Error::from_reason(e.reason.to_string()))?;
    xcomponent_native
        .set_focusable(true)
        .map_err(|e| Error::from_reason(e.reason.to_string()))?;
    // Window activation does not focus a newly mounted native node. Keyboard
    // shortcuts must reach this surface before the first pointer interaction.
    xcomponent_native
        .set_default_focus(true)
        .map_err(|e| Error::from_reason(e.reason.to_string()))?;
    xcomponent_native
        .set_focus_on_touch(true)
        .map_err(|e| Error::from_reason(e.reason.to_string()))?;

    let content_node = xcomponent_native.raw().raw_handle();
    let xcomponent = xcomponent_native.native_xcomponent();

    let touch_input_delivery =
        app.begin_render(&render_owner, window_id, xcomponent_native.clone())?;
    let mut render_guard = RenderOwnerGuard::new(app.clone(), render_owner.clone());

    let xc = xcomponent.clone();
    let gesture_trackers = Rc::new(RefCell::new(GestureTrackers::default()));
    let created_trackers = gesture_trackers.clone();
    let known_mouse_device_id = Rc::new(Cell::new(None));
    let created_mouse_device_id = known_mouse_device_id.clone();

    let on_surface_created_app = app.clone();
    let on_surface_created_owner = render_owner.clone();

    xcomponent.on_surface_created(move |xc_raw, win| {
        // NDK callback boundary: a panic here aborts the process (no unwinding
        // across "extern C"). Degrade to 0x0 + warn instead (issue #87 minor-2);
        // a subsequent on_surface_changed carries the real geometry.
        let size = xc_raw.size(win).unwrap_or_else(|e| {
            crate::warn!("on_surface_created: size() failed: {e:?}, degrading to 0x0");
            XComponentSize {
                width: 0,
                height: 0,
            }
        });
        let offset = xc_raw.offset(win).unwrap_or_else(|e| {
            crate::warn!("on_surface_created: offset() failed: {e:?}, degrading to 0,0");
            XComponentOffset { x: 0.0, y: 0.0 }
        });
        let origin = content_offset_in_window(content_node.cast());
        let rect = Rect {
            top: origin.map_or(offset.y as i32, |origin| origin.y),
            left: origin.map_or(offset.x as i32, |origin| origin.x),
            width: size.width as _,
            height: size.height as _,
        };
        if !on_surface_created_app.activate_render_surface(
            &on_surface_created_owner,
            xc.native_window(),
            rect,
        ) {
            return Ok(());
        }

        created_trackers.borrow_mut().reset();
        created_mouse_device_id.set(None);
        on_surface_created_app
            .initialize_render_input(&on_surface_created_owner, native_window_id)?;

        if window_id == 0 {
            on_surface_created_app.emit_event(Event::SurfaceCreate);
        } else {
            on_surface_created_app.emit_event(Event::SubWindowSurfaceCreate(window_id));
        }

        // Surface lifetime is valid independently of frame callback registration.
        // The handler may already have selected on-demand scheduling. Reconcile
        // afterwards; failure remains retryable and must never swallow SurfaceCreate.
        if let Err(error) = on_surface_created_app.set_frame_input_delivery_for(
            window_id,
            on_surface_created_app.frame_input_delivery_for(window_id),
        ) {
            crate::warn!("Cannot configure native surface frames: {error}");
        }

        Ok(())
    });

    let on_surface_destroyed_app = app.clone();
    let on_surface_destroyed_owner = render_owner.clone();
    let destroyed_trackers = gesture_trackers.clone();
    let destroyed_mouse_device_id = known_mouse_device_id.clone();
    xcomponent.on_surface_destroyed(move |_, _| {
        destroyed_trackers.borrow_mut().reset();
        destroyed_mouse_device_id.set(None);
        if on_surface_destroyed_app.deactivate_render_surface(&on_surface_destroyed_owner) {
            if window_id == 0 {
                on_surface_destroyed_app.emit_event(Event::SurfaceDestroy);
            } else {
                on_surface_destroyed_app.emit_event(Event::SubWindowSurfaceDestroy(window_id));
            }
        }
        Ok(())
    });

    let on_surface_changed_app = app.clone();
    let on_surface_changed_owner = render_owner.clone();
    xcomponent.on_surface_changed(move |xc, win| {
        // NDK callback boundary: never panic (issue #87 minor-2). If the geometry
        // can't be read, skip this change event rather than dispatching a bogus
        // 0x0 WindowResize into tao — the next surface-changed callback carries
        // the real values.
        let size = match xc.size(win) {
            Ok(size) => size,
            Err(e) => {
                crate::warn!("on_surface_changed: size() failed: {e:?}, skipping rect update");
                return Ok(());
            }
        };
        let offset = match xc.offset(win) {
            Ok(offset) => offset,
            Err(e) => {
                crate::warn!("on_surface_changed: offset() failed: {e:?}, skipping rect update");
                return Ok(());
            }
        };
        let origin = content_offset_in_window(content_node.cast());
        if on_surface_changed_app.update_render_surface_rect(
            &on_surface_changed_owner,
            Rect {
                top: origin.map_or(offset.y as i32, |origin| origin.y),
                left: origin.map_or(offset.x as i32, |origin| origin.x),
                width: size.width as _,
                height: size.height as _,
            },
        ) {
            on_surface_changed_app.emit_event(Event::WindowResize {
                window_id,
                size: Size {
                    width: size.width as _,
                    height: size.height as _,
                },
            });
        }
        Ok(())
    });

    if touch_input_delivery.delivers_raw_touch() {
        let on_touch_event_app = app.clone();
        let on_touch_event_owner = render_owner.clone();
        xcomponent.on_touch_event(move |_, _, data| {
            if !on_touch_event_app.is_render_surface_active(&on_touch_event_owner) {
                return Ok(());
            }
            let Some(data) = filter_mouse_generated_touch(data) else {
                return Ok(());
            };
            let touch = TouchInputData::from_xcomponent(
                data,
                screen_origin(content_node.cast()).map(|o| (o.x as f32, o.y as f32)),
            );
            if let Some(callback) = on_touch_event_app.input_callback(&on_touch_event_owner) {
                callback
                    .defer_on_ui_thread(InputEvent::XComponent(XComponentInputEvent::Touch(touch)));
            }
            Ok(())
        });

        let touch_meta_app = app.clone();
        let touch_meta_owner = render_owner.clone();
        xcomponent_native.on_touch_event(move |event| {
            if !touch_meta_app.is_render_surface_active(&touch_meta_owner) {
                return;
            }
            if let Some(input) = event.input_event() {
                if let Some(callback) = touch_meta_app.input_callback(&touch_meta_owner) {
                    callback.complete_touch_on_ui_thread(&touch_meta_app, &input);
                }
            }
        });
    }

    let focus_app = app.clone();
    let focus_owner = render_owner.clone();
    xcomponent_native.on_focus(move || {
        dispatch_focus(&focus_app, &focus_owner, true);
    });
    let blur_app = app.clone();
    let blur_owner = render_owner.clone();
    xcomponent_native.on_blur(move || {
        dispatch_focus(&blur_app, &blur_owner, false);
    });

    let on_key_event_app = app.clone();
    let on_key_event_owner = render_owner.clone();
    match app.keyboard_input_delivery() {
        #[cfg(feature = "keyboard")]
        KeyboardInputDelivery::ArkUi => {
            let pre_ime_app = app.clone();
            let pre_ime_owner = render_owner.clone();
            let pending_response = Rc::new(RefCell::new(None));
            let pre_ime_response = pending_response.clone();
            xcomponent_native.on_key_pre_ime(move |event| {
                if let Some(data) = KeyboardEventData::from_node_callback(event) {
                    if let Some(callback) = pre_ime_app.input_callback(&pre_ime_owner) {
                        *pre_ime_response.borrow_mut() = Some(data.response.clone());
                        callback.key(data);
                    }
                }
                None
            });
            xcomponent_native.on_key_event(move |event| {
                if let Some(input) = event.key_event() {
                    if let Some(callback) = on_key_event_app.input_callback(&on_key_event_owner) {
                        callback.after_ime();
                        on_key_event_app.drain_input();
                        if pending_response
                            .borrow_mut()
                            .take()
                            .is_some_and(|response| response.is_consumed())
                        {
                            input.set_consumed(true);
                            input.stop_propagation(true);
                        }
                    }
                }
            });
        }
        KeyboardInputDelivery::RawXComponent => {
            if let Err(error) = xcomponent.on_key_event(move |_, _, data| {
                dispatch_input(
                    &on_key_event_app,
                    &on_key_event_owner,
                    InputEvent::XComponent(XComponentInputEvent::Key(data)),
                );
                Ok(())
            }) {
                crate::warn!("Failed to register XComponent key events: {error:?}");
            }
        }
    }

    let on_mouse_event_app = app.clone();
    let on_mouse_event_owner = render_owner.clone();
    let mouse_device_id = known_mouse_device_id.clone();
    xcomponent.on_mouse_event(move |_, _, data| {
        if !on_mouse_event_app.is_render_surface_active(&on_mouse_event_owner) {
            return Ok(());
        }
        let mouse = MouseInputData::from_xcomponent(
            data,
            screen_origin(content_node.cast()).map(|o| (o.x as f32, o.y as f32)),
            mouse_device_id.get(),
        );
        if let Some(callback) = on_mouse_event_app.input_callback(&on_mouse_event_owner) {
            callback.defer_on_ui_thread(InputEvent::XComponent(XComponentInputEvent::Mouse(mouse)));
        }
        Ok(())
    })?;
    let on_hover_event_app = app.clone();
    let on_hover_event_owner = render_owner.clone();
    xcomponent.on_hover_event(move |_, hovered| {
        dispatch_input(
            &on_hover_event_app,
            &on_hover_event_owner,
            InputEvent::XComponent(XComponentInputEvent::Hover(hovered)),
        );
        Ok(())
    })?;
    xcomponent.register_mouse_event_callback()?;

    let on_axis_event_app = app.clone();
    let on_axis_event_owner = render_owner.clone();
    xcomponent.on_ui_input_event(move |_, data| {
        let pointer = PointerInputData::from_arkui_event(&data);
        let delta_x = data.get_scroll_delta_x().unwrap_or_default();
        let delta_y = data.get_scroll_delta_y().unwrap_or_default();
        #[cfg(feature = "mouse")]
        let scroll_step = data.axis_scroll_step();
        #[cfg(not(feature = "mouse"))]
        let scroll_step = 0;
        #[cfg(any(
            feature = "api-15",
            feature = "keyboard",
            feature = "mouse",
            feature = "stylus"
        ))]
        let raw_phase = match data.axis_action() {
            UIAxisEventAction::Begin => Some(GesturePhase::Start),
            UIAxisEventAction::Update => Some(GesturePhase::Update),
            UIAxisEventAction::End => Some(GesturePhase::End),
            UIAxisEventAction::Cancel => Some(GesturePhase::Cancel),
            UIAxisEventAction::None => None,
        };
        #[cfg(not(any(
            feature = "api-15",
            feature = "keyboard",
            feature = "mouse",
            feature = "stylus"
        )))]
        let raw_phase = None;
        let raw_scale = data.axis_pinch_scale_value();
        #[cfg(feature = "api-22")]
        let present = data.axis_has(2);
        #[cfg(not(feature = "api-22"))]
        let present = raw_scale != 1.0 || (delta_x == 0.0 && delta_y == 0.0 && scroll_step == 0);
        let pinch_scale =
            (raw_scale.is_finite() && raw_scale > 0.0 && present).then_some(raw_scale);
        let discrete_mouse_wheel = scroll_step != 0
            || (pinch_scale.is_none()
                && (pointer.tool_type == UIInputToolType::Mouse
                    || (pointer.source_type == UIInputSourceType::Mouse
                        && !matches!(
                            pointer.tool_type,
                            UIInputToolType::Touchpad | UIInputToolType::Finger
                        ))));
        let phase = if discrete_mouse_wheel {
            None
        } else {
            raw_phase
        };
        let event = AxisEventData {
            pointer,
            delta_x,
            delta_y,
            scroll_step,
            phase,
            pinch_scale,
        };
        dispatch_input(
            &on_axis_event_app,
            &on_axis_event_owner,
            InputEvent::ArkUi(ArkUiInputEvent::Axis(event)),
        );
        Ok(())
    })?;

    // Enrich XComponent mouse events with ArkUI pointer identity, device ID, button state, and raw deltas.
    let mouse_meta_app = app.clone();
    let mouse_meta_owner = render_owner.clone();
    let mouse_meta_device_id = known_mouse_device_id;
    xcomponent_native.on_mouse(move |event| {
        if !mouse_meta_app.is_render_surface_active(&mouse_meta_owner) {
            return;
        }
        if let Some(input) = event.input_event() {
            let meta = ArkUiMouseMeta::from_arkui_event(
                &input,
                screen_origin(content_node.cast()).map(|o| (o.x as f32, o.y as f32)),
            );
            if meta.device_id.is_some() {
                mouse_meta_device_id.set(meta.device_id);
            }
            if let Some(callback) = mouse_meta_app.input_callback(&mouse_meta_owner) {
                callback.complete_mouse_on_ui_thread(&mouse_meta_app, meta);
            }
        }
    });

    #[cfg(feature = "drag")]
    {
        let drag_app = app.clone();
        let drag_owner = render_owner.clone();
        xcomponent_native.on_drag_enter(move |event| {
            if let Some(drag) = event.drag_event() {
                let snapshot = crate::DragInputData::from_event(&drag, crate::DragPhase::Enter);
                let response = snapshot.response.clone();
                negotiate_drag(&drag_app, &drag_owner, snapshot);
                if let Some(operation) = response.operation() {
                    if let Err(error) = drag.set_suggested_drop_operation(operation.native()) {
                        crate::warn!("Failed to suggest drop operation: {error}");
                    }
                }
            }
        });
        let drag_app = app.clone();
        let drag_owner = render_owner.clone();
        xcomponent_native.on_drag_move(move |event| {
            if let Some(drag) = event.drag_event() {
                let snapshot = crate::DragInputData::from_event(&drag, crate::DragPhase::Move);
                let response = snapshot.response.clone();
                negotiate_drag(&drag_app, &drag_owner, snapshot);
                if let Some(operation) = response.operation() {
                    if let Err(error) = drag.set_suggested_drop_operation(operation.native()) {
                        crate::warn!("Failed to suggest drop operation: {error}");
                    }
                }
            }
        });
        let drag_app = app.clone();
        let drag_owner = render_owner.clone();
        xcomponent_native.on_drag_leave(move |event| {
            if let Some(drag) = event.drag_event() {
                let snapshot = crate::DragInputData::from_event(&drag, crate::DragPhase::Leave);
                negotiate_drag(&drag_app, &drag_owner, snapshot);
            }
        });
        let drag_app = app.clone();
        let drag_owner = render_owner.clone();
        xcomponent_native.on_drop(move |event| {
            if let Some(drag) = event.drag_event() {
                let snapshot = crate::DragInputData::from_event(&drag, crate::DragPhase::Drop);
                let response = snapshot.response.clone();
                negotiate_drag(&drag_app, &drag_owner, snapshot);
                use ohos_arkui_binding::types::drag::DragResult;
                let result = if let Some(operation) = response.operation() {
                    if let Err(error) = drag.set_suggested_drop_operation(operation.native()) {
                        crate::warn!("Failed to set drop operation: {error}");
                        DragResult::Failed
                    } else {
                        DragResult::Successful
                    }
                } else {
                    DragResult::Failed
                };
                if let Err(error) = drag.set_drag_result(result) {
                    crate::warn!("Failed to set drag result: {error}");
                }
            }
        });
    }

    if touch_input_delivery.delivers_arkui_gestures() {
        let gestures =
            register_gestures(&xcomponent_native, &render_owner, &app, gesture_trackers)?;
        app.set_render_gestures(&render_owner, gestures)?;
    }

    xcomponent.register_callback()?;

    root.mount(xcomponent_native)
        .map_err(|error| Error::from_reason(error.reason.to_string()))?;
    // Node callbacks and the window ID are usable before native surface creation.
    // Replacing this editor on the first SurfaceCreate would cancel in-flight composition.
    app.initialize_render_input(&render_owner, native_window_id)?;
    render_guard.disarm();

    Ok(root)
}

/// Continuous callbacks remain the default for existing consumers.
#[derive(Clone, Copy, Debug, Default, PartialEq, Eq)]
pub enum FrameInputDelivery {
    #[default]
    Continuous,
    OnDemand,
}

impl OpenHarmonyApp {
    pub(crate) fn configure_frame_callback(
        &self,
        native: &ohos_xcomponent_binding::NativeXComponent,
        window_id: i64,
        owner: &str,
        delivery: FrameInputDelivery,
    ) -> Result<()> {
        if delivery == FrameInputDelivery::OnDemand {
            return native.unregister_frame_callback();
        }
        let inner = Arc::downgrade(&self.inner);
        let event_loop = Arc::downgrade(&self.event_loop);
        let owner = owner.to_owned();
        native.on_frame_callback(move |_, time, time_stamp| {
            let Some(inner) = inner.upgrade() else {
                return Ok(());
            };
            if !inner
                .read()
                .map(|inner| inner.frame_owner_is_active(&owner))
                .unwrap_or(false)
            {
                return Ok(());
            }
            let Some(event_loop) = event_loop.upgrade() else {
                return Ok(());
            };
            let interval = crate::IntervalInfo {
                time_stamp: time_stamp as _,
                target_time_stamp: time as _,
            };
            let event = if window_id == 0 {
                Event::WindowRedraw(interval)
            } else {
                Event::SubWindowRedraw {
                    window_id,
                    interval,
                }
            };
            emit_queued_event(&event_loop, QueuedEvent::Owned(event));
            Ok(())
        })
    }
}

#[cfg(test)]
mod tests {
    use ohos_xcomponent_binding::{TouchEvent, TouchPointData};

    use super::*;

    fn touch_point(id: i32, tool: TouchPointTool) -> TouchPointData {
        TouchPointData {
            id,
            event_tool_type: tool,
            ..Default::default()
        }
    }

    #[test]
    fn mouse_source_touch_is_filtered_even_with_unknown_tool() {
        let data = TouchEventData {
            source: EventSource::Mouse,
            id: 1001,
            touch_points: vec![touch_point(1001, TouchPointTool::Unknown)],
            num_points: 1,
            ..Default::default()
        };
        assert!(filter_mouse_generated_touch(data).is_none());
    }

    #[test]
    fn touchscreen_and_touchpad_touches_are_preserved() {
        for source in [EventSource::Touchscreen, EventSource::Touchpad] {
            for tool in [TouchPointTool::Finger, TouchPointTool::Unknown] {
                let data = TouchEventData {
                    source,
                    id: 1001,
                    touch_points: vec![touch_point(1001, tool)],
                    num_points: 1,
                    ..Default::default()
                };
                let preserved = filter_mouse_generated_touch(data).expect("touch preserved");
                assert_eq!(preserved.num_points, 1);
                assert_eq!(preserved.touch_points.len(), 1);
            }
        }
    }

    #[test]
    fn pen_touches_are_preserved() {
        for source in [EventSource::Touchscreen, EventSource::Unknown] {
            let data = TouchEventData {
                source,
                id: 7,
                touch_points: vec![touch_point(7, TouchPointTool::Pen)],
                num_points: 1,
                ..Default::default()
            };
            let preserved = filter_mouse_generated_touch(data).expect("pen preserved");
            assert_eq!(preserved.num_points, 1);
            assert_eq!(
                preserved.touch_points[0].event_tool_type,
                TouchPointTool::Pen
            );
        }
    }

    #[test]
    fn unknown_source_filters_only_mouse_tool_points() {
        let mouse_only = TouchEventData {
            source: EventSource::Unknown,
            id: 0,
            touch_points: vec![touch_point(0, TouchPointTool::Mouse)],
            num_points: 1,
            ..Default::default()
        };
        assert!(filter_mouse_generated_touch(mouse_only).is_none());

        let mixed = TouchEventData {
            source: EventSource::Unknown,
            id: 1,
            touch_points: vec![
                touch_point(0, TouchPointTool::Mouse),
                touch_point(1, TouchPointTool::Finger),
                touch_point(2, TouchPointTool::Pen),
            ],
            num_points: 3,
            ..Default::default()
        };
        let filtered = filter_mouse_generated_touch(mixed).expect("non-mouse contacts preserved");
        assert_eq!(filtered.num_points, 2);
        assert_eq!(filtered.touch_points.len(), 2);
        assert_eq!(
            filtered.touch_points[0].event_tool_type,
            TouchPointTool::Finger
        );
        assert_eq!(
            filtered.touch_points[1].event_tool_type,
            TouchPointTool::Pen
        );
    }

    #[test]
    fn mouse_triggering_contact_drops_entire_event_even_with_resting_finger() {
        let data = TouchEventData {
            source: EventSource::Touchscreen,
            id: 0,
            touch_points: vec![
                touch_point(0, TouchPointTool::Mouse),
                touch_point(1, TouchPointTool::Finger),
            ],
            num_points: 2,
            ..Default::default()
        };
        assert!(filter_mouse_generated_touch(data).is_none());
    }

    #[test]
    fn touchscreen_source_strips_secondary_mouse_points() {
        let data = TouchEventData {
            source: EventSource::Touchscreen,
            id: 1,
            touch_points: vec![
                touch_point(0, TouchPointTool::Mouse),
                touch_point(1, TouchPointTool::Finger),
            ],
            num_points: 2,
            ..Default::default()
        };
        let filtered = filter_mouse_generated_touch(data).expect("finger contact preserved");
        assert_eq!(filtered.num_points, 1);
        assert_eq!(filtered.touch_points.len(), 1);
        assert_eq!(filtered.touch_points[0].id, 1);
    }

    #[test]
    fn lifted_finger_omitted_from_touch_points_is_preserved_while_mouse_remains() {
        let data = TouchEventData {
            source: EventSource::Touchscreen,
            id: 3,
            event_type: TouchEvent::Up,
            touch_points: vec![touch_point(0, TouchPointTool::Mouse)],
            num_points: 1,
            ..Default::default()
        };
        let filtered = filter_mouse_generated_touch(data).expect("lifted finger preserved");
        assert_eq!(filtered.id, 3);
        assert!(filtered.touch_points.is_empty());
        assert_eq!(filtered.num_points, 0);
    }

    #[test]
    fn lifted_contact_omitted_from_touch_points_is_preserved_with_unknown_source() {
        let omitted_trigger = TouchEventData {
            source: EventSource::Unknown,
            id: 3,
            event_type: TouchEvent::Up,
            touch_points: vec![touch_point(0, TouchPointTool::Mouse)],
            num_points: 1,
            ..Default::default()
        };
        let filtered =
            filter_mouse_generated_touch(omitted_trigger).expect("lifted contact preserved");
        assert_eq!(filtered.id, 3);
        assert!(filtered.touch_points.is_empty());
        assert_eq!(filtered.num_points, 0);

        let present_mouse_trigger = TouchEventData {
            source: EventSource::Unknown,
            id: 0,
            event_type: TouchEvent::Up,
            touch_points: vec![touch_point(0, TouchPointTool::Mouse)],
            num_points: 1,
            ..Default::default()
        };
        assert!(filter_mouse_generated_touch(present_mouse_trigger).is_none());
    }
}
