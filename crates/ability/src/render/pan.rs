use ohos_arkui_binding::{
    arkui_input_binding::{UIInputEvent, UIInputToolType},
    gesture::gesture_data::{GestureData, GestureEventData},
    types::gesture_event::GestureEventAction,
};

use crate::{
    GestureEvent, GesturePhase, LongPressGestureEvent, PanGestureEvent, PinchGestureEvent,
    PointerInputData, RotationGestureEvent, SwipeGestureEvent, TapGestureEvent,
};

pub(crate) fn gesture_phase(action: &GestureEventAction) -> Option<GesturePhase> {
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

enum ContinuousEndResolution {
    /// Deliver `GesturePhase::End` with this resolved non-mouse pointer.
    DeliverEnd(PointerInputData),
    /// An explicit mouse pointer interrupted an active non-mouse gesture on `End`:
    /// close the active gesture via `Cancel` without applying the mouse payload.
    CancelInterrupted,
    /// No active non-mouse gesture to close.
    Ignore,
}

fn resolve_continuous_pointer(
    phase: GesturePhase,
    pointer: Option<PointerInputData>,
    active_pointer: Option<PointerInputData>,
) -> Option<PointerInputData> {
    if pointer
        .as_ref()
        .is_some_and(PointerInputData::is_mouse_pointer)
    {
        return None;
    }
    match phase {
        GesturePhase::Start => pointer,
        GesturePhase::Update => pointer.or(active_pointer),
        GesturePhase::End | GesturePhase::Cancel => None,
    }
}

fn resolve_continuous_end(
    pointer: Option<PointerInputData>,
    active_pointer: Option<PointerInputData>,
    multi_finger: bool,
) -> ContinuousEndResolution {
    let Some(active) = active_pointer else {
        return ContinuousEndResolution::Ignore;
    };
    match pointer {
        None => ContinuousEndResolution::DeliverEnd(active),
        Some(p) if !p.is_mouse_pointer() => ContinuousEndResolution::DeliverEnd(p),
        Some(mut p) => {
            let same_device = !matches!(
                (active.device_id, p.device_id),
                (Some(a), Some(b)) if a != b
            );
            let same_pointer = multi_finger
                || active.pointer_count > 1
                || p.pointer_count > 1
                || !matches!(
                    (active.pointer_id, p.pointer_id),
                    (Some(a), Some(b)) if a != b
                );
            if p.event_type != UIInputEvent::Mouse
                && p.tool_type == UIInputToolType::Unknown
                && p.event_type == active.event_type
                && p.source_type == active.source_type
                && same_device
                && same_pointer
            {
                // Degraded tool metadata on terminal lift of the same touchpad/axis stream:
                // preserve terminal timestamp, action, and coordinates while restoring accepted tool_type.
                p.tool_type = active.tool_type;
                ContinuousEndResolution::DeliverEnd(p)
            } else {
                // Explicit mouse pointer (or conflicting device/pointer identity) interrupted an
                // active non-mouse gesture at terminal callback: close via Cancel so mouse
                // payload (offsets/scale/angle) is never applied.
                ContinuousEndResolution::CancelInterrupted
            }
        }
    }
}

pub(crate) fn route_tap_gesture(
    event: &GestureEventData,
    double_tap: bool,
) -> Option<GestureEvent> {
    if !event.event_action_type.contains(GestureEventAction::Accept) {
        return None;
    }
    let pointer = event.input.map(PointerInputData::from)?;
    if pointer.is_mouse_pointer() {
        return None;
    }
    let tap = TapGestureEvent { pointer };
    Some(if double_tap {
        GestureEvent::DoubleTap(tap)
    } else {
        GestureEvent::Tap(tap)
    })
}

pub(crate) fn route_swipe_gesture(event: &GestureEventData) -> Option<GestureEvent> {
    let phase = gesture_phase(&event.event_action_type)?;
    let pointer = event.input.map(PointerInputData::from)?;
    if pointer.is_mouse_pointer() {
        return None;
    }
    let GestureData::Swipe(data) = &event.event_action_data else {
        return None;
    };
    Some(GestureEvent::Swipe(SwipeGestureEvent {
        pointer,
        phase,
        angle: data.angle,
        velocity: data.velocity,
    }))
}

/// Owns the cumulative native Pan offset for one live surface and gesture.
#[derive(Default)]
pub(crate) struct PanTracker {
    previous: Option<PanGestureEvent>,
}

impl PanTracker {
    pub(crate) fn reset(&mut self) {
        self.previous = None;
    }

    pub(crate) fn active_pointer(&self) -> Option<PointerInputData> {
        self.previous.map(|event| event.pointer)
    }

    pub(crate) fn update(&mut self, mut event: PanGestureEvent) -> Option<PanGestureEvent> {
        let (x, y) = match event.phase {
            // Accept already includes the movement through the native recognizer's
            // threshold. Deliver it immediately, including on a restarted gesture.
            GesturePhase::Start => (0.0, 0.0),
            GesturePhase::Update | GesturePhase::End => {
                let previous = self.previous?;
                (previous.offset_x, previous.offset_y)
            }
            GesturePhase::Cancel => return self.cancel(Some(event.pointer)),
        };
        event.delta_x = event.offset_x - x;
        event.delta_y = event.offset_y - y;
        self.previous = (event.phase != GesturePhase::End).then_some(event);
        Some(event)
    }

    pub(crate) fn cancel(&mut self, pointer: Option<PointerInputData>) -> Option<PanGestureEvent> {
        // Some system versions deliver Cancel without an input pointer or Pan data.
        let mut event = self.previous.take()?;
        event.pointer = pointer.unwrap_or(event.pointer);
        event.phase = GesturePhase::Cancel;
        event.delta_x = 0.0;
        event.delta_y = 0.0;
        event.velocity = 0.0;
        event.velocity_x = 0.0;
        event.velocity_y = 0.0;
        Some(event)
    }
}

/// Owns the cumulative native Pinch scale for one live surface and gesture.
#[derive(Default)]
pub(crate) struct PinchTracker {
    previous: Option<PinchGestureEvent>,
}

impl PinchTracker {
    pub(crate) fn reset(&mut self) {
        self.previous = None;
    }

    pub(crate) fn active_pointer(&self) -> Option<PointerInputData> {
        self.previous.map(|event| event.pointer)
    }

    pub(crate) fn update(&mut self, mut event: PinchGestureEvent) -> Option<PinchGestureEvent> {
        let base_scale = match event.phase {
            GesturePhase::Start => 1.0,
            GesturePhase::Update | GesturePhase::End => self.previous?.scale,
            GesturePhase::Cancel => return self.cancel(Some(event.pointer)),
        };
        event.delta_scale = event.scale - base_scale;
        self.previous = (event.phase != GesturePhase::End).then_some(event);
        Some(event)
    }

    pub(crate) fn cancel(
        &mut self,
        pointer: Option<PointerInputData>,
    ) -> Option<PinchGestureEvent> {
        let mut event = self.previous.take()?;
        event.pointer = pointer.unwrap_or(event.pointer);
        event.phase = GesturePhase::Cancel;
        event.delta_scale = 0.0;
        Some(event)
    }
}

fn shortest_angle_delta_deg(current: f32, previous: f32) -> f32 {
    let mut delta = (current - previous) % 360.0;
    if delta > 180.0 {
        delta -= 360.0;
    } else if delta <= -180.0 {
        delta += 360.0;
    }
    delta
}

/// Owns the cumulative native Rotation angle for one live surface and gesture.
#[derive(Default)]
pub(crate) struct RotationTracker {
    previous: Option<RotationGestureEvent>,
}

impl RotationTracker {
    pub(crate) fn reset(&mut self) {
        self.previous = None;
    }

    pub(crate) fn active_pointer(&self) -> Option<PointerInputData> {
        self.previous.map(|event| event.pointer)
    }

    pub(crate) fn update(
        &mut self,
        mut event: RotationGestureEvent,
    ) -> Option<RotationGestureEvent> {
        let base_angle = match event.phase {
            GesturePhase::Start => 0.0,
            GesturePhase::Update | GesturePhase::End => self.previous?.angle,
            GesturePhase::Cancel => return self.cancel(Some(event.pointer)),
        };
        event.delta_angle = shortest_angle_delta_deg(event.angle, base_angle);
        self.previous = (event.phase != GesturePhase::End).then_some(event);
        Some(event)
    }

    pub(crate) fn cancel(
        &mut self,
        pointer: Option<PointerInputData>,
    ) -> Option<RotationGestureEvent> {
        let mut event = self.previous.take()?;
        event.pointer = pointer.unwrap_or(event.pointer);
        event.phase = GesturePhase::Cancel;
        event.delta_angle = 0.0;
        Some(event)
    }
}

/// Tracks active LongPress state so terminal `End`/`Cancel` callbacks without raw input still emit cleanly.
#[derive(Default)]
pub(crate) struct LongPressTracker {
    active_pointer: Option<PointerInputData>,
}

impl LongPressTracker {
    pub(crate) fn reset(&mut self) {
        self.active_pointer = None;
    }

    pub(crate) fn active_pointer(&self) -> Option<PointerInputData> {
        self.active_pointer
    }

    pub(crate) fn update(
        &mut self,
        phase: GesturePhase,
        pointer: Option<PointerInputData>,
        repeat: bool,
    ) -> Option<LongPressGestureEvent> {
        match phase {
            GesturePhase::Start => {
                self.active_pointer = None;
                let pointer = pointer?;
                self.active_pointer = Some(pointer);
                Some(LongPressGestureEvent {
                    pointer,
                    phase: GesturePhase::Start,
                    repeat,
                })
            }
            GesturePhase::Update => None,
            GesturePhase::End => {
                let previous = self.active_pointer.take()?;
                Some(LongPressGestureEvent {
                    pointer: pointer.unwrap_or(previous),
                    phase: GesturePhase::End,
                    repeat: false,
                })
            }
            GesturePhase::Cancel => self.cancel(pointer),
        }
    }

    pub(crate) fn cancel(
        &mut self,
        pointer: Option<PointerInputData>,
    ) -> Option<LongPressGestureEvent> {
        let previous = self.active_pointer.take()?;
        Some(LongPressGestureEvent {
            pointer: pointer.unwrap_or(previous),
            phase: GesturePhase::Cancel,
            repeat: false,
        })
    }
}

/// Per-surface stateful trackers for continuous ArkUI gestures.
#[derive(Default)]
pub(crate) struct GestureTrackers {
    pub(crate) pan: PanTracker,
    pub(crate) pinch: PinchTracker,
    pub(crate) rotation: RotationTracker,
    pub(crate) long_press: LongPressTracker,
}

impl GestureTrackers {
    pub(crate) fn reset(&mut self) {
        self.pan.reset();
        self.pinch.reset();
        self.rotation.reset();
        self.long_press.reset();
    }

    pub(crate) fn route_long_press(&mut self, event: &GestureEventData) -> Option<GestureEvent> {
        let phase = gesture_phase(&event.event_action_type)?;
        let pointer = event.input.map(PointerInputData::from);
        let long_press_event = match phase {
            GesturePhase::Cancel => self
                .long_press
                .cancel(pointer.filter(|p| !p.is_mouse_pointer())),
            GesturePhase::Update => None,
            GesturePhase::End => {
                match resolve_continuous_end(pointer, self.long_press.active_pointer(), false) {
                    ContinuousEndResolution::DeliverEnd(pointer) => {
                        self.long_press.update(phase, Some(pointer), false)
                    }
                    ContinuousEndResolution::CancelInterrupted => self.long_press.cancel(None),
                    ContinuousEndResolution::Ignore => None,
                }
            }
            GesturePhase::Start => {
                // Invalidate any stale state from an unclosed prior gesture even if this Start is rejected.
                self.long_press.reset();
                let pointer = resolve_continuous_pointer(phase, pointer, None)?;
                let GestureData::LongPress(data) = &event.event_action_data else {
                    return None;
                };
                self.long_press
                    .update(phase, Some(pointer), data.repeat != 0)
            }
        }?;
        Some(GestureEvent::LongPress(long_press_event))
    }

    pub(crate) fn route_pan(&mut self, event: &GestureEventData) -> Option<GestureEvent> {
        let phase = gesture_phase(&event.event_action_type)?;
        let pointer = event.input.map(PointerInputData::from);
        let pan_event = match phase {
            GesturePhase::Cancel => self.pan.cancel(pointer.filter(|p| !p.is_mouse_pointer())),
            GesturePhase::End => {
                match resolve_continuous_end(pointer, self.pan.active_pointer(), false) {
                    ContinuousEndResolution::DeliverEnd(pointer) => {
                        let GestureData::Pan(data) = &event.event_action_data else {
                            self.pan.reset();
                            return None;
                        };
                        self.pan.update(PanGestureEvent {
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
                    }
                    ContinuousEndResolution::CancelInterrupted => self.pan.cancel(None),
                    ContinuousEndResolution::Ignore => None,
                }
            }
            GesturePhase::Start | GesturePhase::Update => {
                if phase == GesturePhase::Start {
                    // Invalidate any stale state from an unclosed prior gesture even if this Start is rejected.
                    self.pan.reset();
                }
                let pointer =
                    resolve_continuous_pointer(phase, pointer, self.pan.active_pointer())?;
                let GestureData::Pan(data) = &event.event_action_data else {
                    return None;
                };
                self.pan.update(PanGestureEvent {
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
            }
        }?;
        Some(GestureEvent::Pan(pan_event))
    }

    pub(crate) fn route_pinch(&mut self, event: &GestureEventData) -> Option<GestureEvent> {
        let phase = gesture_phase(&event.event_action_type)?;
        let pointer = event.input.map(PointerInputData::from);
        let pinch_event = match phase {
            GesturePhase::Cancel => self.pinch.cancel(pointer.filter(|p| !p.is_mouse_pointer())),
            GesturePhase::End => {
                match resolve_continuous_end(pointer, self.pinch.active_pointer(), true) {
                    ContinuousEndResolution::DeliverEnd(pointer) => {
                        let GestureData::Pinch(data) = &event.event_action_data else {
                            self.pinch.reset();
                            return None;
                        };
                        self.pinch.update(PinchGestureEvent {
                            pointer,
                            phase,
                            scale: data.scale,
                            delta_scale: 0.0,
                            center_x: data.center_x,
                            center_y: data.center_y,
                        })
                    }
                    ContinuousEndResolution::CancelInterrupted => self.pinch.cancel(None),
                    ContinuousEndResolution::Ignore => None,
                }
            }
            GesturePhase::Start | GesturePhase::Update => {
                if phase == GesturePhase::Start {
                    // Invalidate any stale state from an unclosed prior gesture even if this Start is rejected.
                    self.pinch.reset();
                }
                let pointer =
                    resolve_continuous_pointer(phase, pointer, self.pinch.active_pointer())?;
                let GestureData::Pinch(data) = &event.event_action_data else {
                    return None;
                };
                self.pinch.update(PinchGestureEvent {
                    pointer,
                    phase,
                    scale: data.scale,
                    delta_scale: 0.0,
                    center_x: data.center_x,
                    center_y: data.center_y,
                })
            }
        }?;
        Some(GestureEvent::Pinch(pinch_event))
    }

    pub(crate) fn route_rotation(&mut self, event: &GestureEventData) -> Option<GestureEvent> {
        let phase = gesture_phase(&event.event_action_type)?;
        let pointer = event.input.map(PointerInputData::from);
        let rotation_event = match phase {
            GesturePhase::Cancel => self
                .rotation
                .cancel(pointer.filter(|p| !p.is_mouse_pointer())),
            GesturePhase::End => {
                match resolve_continuous_end(pointer, self.rotation.active_pointer(), true) {
                    ContinuousEndResolution::DeliverEnd(pointer) => {
                        let GestureData::Rotation(data) = &event.event_action_data else {
                            self.rotation.reset();
                            return None;
                        };
                        self.rotation.update(RotationGestureEvent {
                            pointer,
                            phase,
                            angle: data.angle,
                            delta_angle: 0.0,
                        })
                    }
                    ContinuousEndResolution::CancelInterrupted => self.rotation.cancel(None),
                    ContinuousEndResolution::Ignore => None,
                }
            }
            GesturePhase::Start | GesturePhase::Update => {
                if phase == GesturePhase::Start {
                    // Invalidate any stale state from an unclosed prior gesture even if this Start is rejected.
                    self.rotation.reset();
                }
                let pointer =
                    resolve_continuous_pointer(phase, pointer, self.rotation.active_pointer())?;
                let GestureData::Rotation(data) = &event.event_action_data else {
                    return None;
                };
                self.rotation.update(RotationGestureEvent {
                    pointer,
                    phase,
                    angle: data.angle,
                    delta_angle: 0.0,
                })
            }
        }?;
        Some(GestureEvent::Rotation(rotation_event))
    }
}

#[cfg(test)]
mod tests {
    use super::*;
    use ohos_arkui_binding::arkui_input_binding::{
        UIInputAction, UIInputEvent, UIInputSourceType, UIInputToolType,
    };

    fn event(phase: GesturePhase, x: f32, y: f32) -> PanGestureEvent {
        PanGestureEvent {
            pointer: PointerInputData {
                event_type: UIInputEvent::Touch,
                action: UIInputAction::Move,
                source_type: UIInputSourceType::TouchScreen,
                tool_type: UIInputToolType::Finger,
                x: 10.0,
                y: 20.0,
                window_x: 10.0,
                window_y: 20.0,
                display_x: 10.0,
                display_y: 20.0,
                timestamp: 42,
                pointer_count: 1,
                pointer_id: Some(0),
                device_id: None,
            },
            phase,
            delta_x: 0.0,
            delta_y: 0.0,
            offset_x: x,
            offset_y: y,
            velocity: 100.0,
            velocity_x: 0.0,
            velocity_y: -100.0,
        }
    }

    #[test]
    fn native_start_keeps_threshold_movement_and_restarts_missing_terminal() {
        let mut tracker = PanTracker::default();
        let first = tracker
            .update(event(GesturePhase::Start, 3.0, -12.0))
            .unwrap();
        assert_eq!((first.delta_x, first.delta_y), (3.0, -12.0));
        let moved = tracker
            .update(event(GesturePhase::Update, 7.0, -240.0))
            .unwrap();
        assert_eq!((moved.delta_x, moved.delta_y), (4.0, -228.0));
        let restarted = tracker
            .update(event(GesturePhase::Start, 0.0, -12.0))
            .unwrap();
        assert_eq!((restarted.delta_x, restarted.delta_y), (0.0, -12.0));
        let end = tracker
            .update(event(GesturePhase::End, 0.0, -20.0))
            .unwrap();
        assert_eq!(end.delta_y, -8.0);
        assert!(tracker
            .update(event(GesturePhase::Update, 0.0, -40.0))
            .is_none());
    }

    #[test]
    fn cancel_without_raw_input_uses_last_pointer_and_clears_velocity() {
        let mut tracker = PanTracker::default();
        let initial = event(GesturePhase::Start, 0.0, -12.0);
        tracker.update(initial);
        let cancelled = tracker.cancel(None).unwrap();
        assert_eq!(cancelled.pointer, initial.pointer);
        assert_eq!(cancelled.phase, GesturePhase::Cancel);
        assert_eq!(
            (cancelled.delta_x, cancelled.delta_y, cancelled.velocity_y),
            (0.0, 0.0, 0.0)
        );
        assert!(tracker.cancel(None).is_none());
        assert!(tracker
            .update(event(GesturePhase::End, 0.0, -50.0))
            .is_none());
    }

    #[test]
    fn surface_reset_discards_old_gesture_offsets() {
        let mut tracker = PanTracker::default();
        tracker.update(event(GesturePhase::Start, 0.0, -240.0));
        tracker.reset();
        assert!(tracker
            .update(event(GesturePhase::Update, 0.0, -260.0))
            .is_none());
        assert!(tracker.cancel(None).is_none());
        assert_eq!(
            tracker
                .update(event(GesturePhase::Start, 0.0, 12.0))
                .unwrap()
                .delta_y,
            12.0
        );
    }

    fn pointer(x: f32, y: f32) -> PointerInputData {
        let mut p = event(GesturePhase::Start, 0.0, 0.0).pointer;
        p.x = x;
        p.y = y;
        p
    }

    #[test]
    fn pinch_tracker_computes_deltas_cancels_without_input_and_resets() {
        let mut trackers = GestureTrackers::default();
        let p0 = pointer(100.0, 200.0);
        let p1 = pointer(110.0, 210.0);

        // Update before Start is ignored.
        assert!(trackers
            .pinch
            .update(PinchGestureEvent {
                pointer: p0,
                phase: GesturePhase::Update,
                scale: 1.2,
                delta_scale: 0.0,
                center_x: 50.0,
                center_y: 60.0,
            })
            .is_none());

        let started = trackers
            .pinch
            .update(PinchGestureEvent {
                pointer: p0,
                phase: GesturePhase::Start,
                scale: 1.15,
                delta_scale: 0.0,
                center_x: 50.0,
                center_y: 60.0,
            })
            .unwrap();
        assert!((started.delta_scale - 0.15).abs() < 1e-6);

        let updated = trackers
            .pinch
            .update(PinchGestureEvent {
                pointer: p1,
                phase: GesturePhase::Update,
                scale: 1.5,
                delta_scale: 0.0,
                center_x: 52.0,
                center_y: 64.0,
            })
            .unwrap();
        assert!((updated.delta_scale - 0.35).abs() < 1e-6);

        let ended = trackers
            .pinch
            .update(PinchGestureEvent {
                pointer: p1,
                phase: GesturePhase::End,
                scale: 1.6,
                delta_scale: 0.0,
                center_x: 52.0,
                center_y: 64.0,
            })
            .unwrap();
        assert!((ended.delta_scale - 0.1).abs() < 1e-6);
        assert!(trackers.pinch.cancel(None).is_none());

        // Cancel without raw input keeps last pointer, scale, and center while zeroing delta.
        trackers.pinch.update(PinchGestureEvent {
            pointer: p0,
            phase: GesturePhase::Start,
            scale: 1.25,
            delta_scale: 0.0,
            center_x: 70.0,
            center_y: 80.0,
        });
        let cancelled = trackers.pinch.cancel(None).unwrap();
        assert_eq!(cancelled.pointer, p0);
        assert_eq!(cancelled.phase, GesturePhase::Cancel);
        assert_eq!(cancelled.scale, 1.25);
        assert_eq!(cancelled.delta_scale, 0.0);
        assert_eq!((cancelled.center_x, cancelled.center_y), (70.0, 80.0));

        // Surface reset clears active pinch state.
        trackers.pinch.update(PinchGestureEvent {
            pointer: p0,
            phase: GesturePhase::Start,
            scale: 1.3,
            delta_scale: 0.0,
            center_x: 70.0,
            center_y: 80.0,
        });
        trackers.reset();
        assert!(trackers.pinch.cancel(None).is_none());
    }

    #[test]
    fn rotation_tracker_computes_deltas_cancels_without_input_and_resets() {
        let mut trackers = GestureTrackers::default();
        let p0 = pointer(20.0, 30.0);

        let started = trackers
            .rotation
            .update(RotationGestureEvent {
                pointer: p0,
                phase: GesturePhase::Start,
                angle: 5.0,
                delta_angle: 0.0,
            })
            .unwrap();
        assert_eq!(started.delta_angle, 5.0);

        let updated = trackers
            .rotation
            .update(RotationGestureEvent {
                pointer: p0,
                phase: GesturePhase::Update,
                angle: 22.5,
                delta_angle: 0.0,
            })
            .unwrap();
        assert_eq!(updated.delta_angle, 17.5);

        let ended = trackers
            .rotation
            .update(RotationGestureEvent {
                pointer: p0,
                phase: GesturePhase::End,
                angle: 20.0,
                delta_angle: 0.0,
            })
            .unwrap();
        assert_eq!(ended.delta_angle, -2.5);
        assert!(trackers
            .rotation
            .update(RotationGestureEvent {
                pointer: p0,
                phase: GesturePhase::Update,
                angle: 25.0,
                delta_angle: 0.0,
            })
            .is_none());

        trackers.rotation.update(RotationGestureEvent {
            pointer: p0,
            phase: GesturePhase::Start,
            angle: -12.0,
            delta_angle: 0.0,
        });
        let cancelled = trackers.rotation.cancel(None).unwrap();
        assert_eq!(cancelled.pointer, p0);
        assert_eq!(cancelled.phase, GesturePhase::Cancel);
        assert_eq!(cancelled.angle, -12.0);
        assert_eq!(cancelled.delta_angle, 0.0);

        trackers.rotation.update(RotationGestureEvent {
            pointer: p0,
            phase: GesturePhase::Start,
            angle: 15.0,
            delta_angle: 0.0,
        });
        trackers.reset();
        assert!(trackers.rotation.cancel(None).is_none());
    }

    #[test]
    fn rotation_tracker_normalizes_wraparound_across_plus_minus_180() {
        let mut tracker = RotationTracker::default();
        let p0 = pointer(20.0, 30.0);

        let start_pos = tracker
            .update(RotationGestureEvent {
                pointer: p0,
                phase: GesturePhase::Start,
                angle: 179.0,
                delta_angle: 0.0,
            })
            .unwrap();
        assert_eq!(start_pos.delta_angle, 179.0);

        let wrapped_cw = tracker
            .update(RotationGestureEvent {
                pointer: p0,
                phase: GesturePhase::Update,
                angle: -179.0,
                delta_angle: 0.0,
            })
            .unwrap();
        assert_eq!(wrapped_cw.delta_angle, 2.0);

        let wrapped_ccw = tracker
            .update(RotationGestureEvent {
                pointer: p0,
                phase: GesturePhase::End,
                angle: 179.0,
                delta_angle: 0.0,
            })
            .unwrap();
        assert_eq!(wrapped_ccw.delta_angle, -2.0);
    }

    #[test]
    fn long_press_tracker_tracks_active_pointer_for_end_cancel_and_reset() {
        let mut trackers = GestureTrackers::default();
        let p0 = pointer(15.0, 25.0);
        let p1 = pointer(16.0, 26.0);

        assert!(trackers
            .long_press
            .update(GesturePhase::End, Some(p0), false)
            .is_none());
        assert!(trackers.long_press.cancel(None).is_none());

        let started = trackers
            .long_press
            .update(GesturePhase::Start, Some(p0), false)
            .unwrap();
        assert_eq!(started.phase, GesturePhase::Start);
        assert_eq!(started.pointer, p0);
        assert!(!started.repeat);

        // Non-repeating long-press does not emit Update and leaves active_pointer intact.
        assert!(trackers
            .long_press
            .update(GesturePhase::Update, Some(p1), true)
            .is_none());

        // Terminal End without raw pointer reuses Start's active pointer and clears repeat.
        let ended = trackers
            .long_press
            .update(GesturePhase::End, None, true)
            .unwrap();
        assert_eq!(ended.phase, GesturePhase::End);
        assert_eq!(ended.pointer, p0);
        assert!(!ended.repeat);
        assert!(trackers.long_press.cancel(None).is_none());

        // Start -> End with an updated pointer delivers the terminal pointer.
        trackers
            .long_press
            .update(GesturePhase::Start, Some(p0), false)
            .unwrap();
        let ended_with_pointer = trackers
            .long_press
            .update(GesturePhase::End, Some(p1), false)
            .unwrap();
        assert_eq!(ended_with_pointer.phase, GesturePhase::End);
        assert_eq!(ended_with_pointer.pointer, p1);
        assert!(!ended_with_pointer.repeat);

        // Cancel without raw pointer reuses active pointer.
        trackers
            .long_press
            .update(GesturePhase::Start, Some(p0), false)
            .unwrap();
        let cancelled = trackers.long_press.cancel(None).unwrap();
        assert_eq!(cancelled.phase, GesturePhase::Cancel);
        assert_eq!(cancelled.pointer, p0);
        assert!(!cancelled.repeat);

        // Reset clears active long-press state.
        trackers
            .long_press
            .update(GesturePhase::Start, Some(p0), false)
            .unwrap();
        trackers.reset();
        assert!(trackers
            .long_press
            .update(GesturePhase::End, None, false)
            .is_none());
    }

    fn gesture_input(
        event_type: UIInputEvent,
        source_type: UIInputSourceType,
        tool_type: UIInputToolType,
        x: f32,
        y: f32,
    ) -> ohos_arkui_binding::gesture::gesture_data::GestureInputData {
        ohos_arkui_binding::gesture::gesture_data::GestureInputData {
            event_type,
            action: UIInputAction::Move,
            source_type,
            tool_type,
            x,
            y,
            window_x: x,
            window_y: y,
            display_x: x,
            display_y: y,
            timestamp: 100,
            pointer_count: 1,
            pointer_id: Some(0),
        }
    }

    fn gesture_event(
        action: GestureEventAction,
        data: GestureData,
        input: Option<ohos_arkui_binding::gesture::gesture_data::GestureInputData>,
    ) -> GestureEventData {
        GestureEventData {
            event_action_type: action,
            event_action_data: data,
            input,
            data: None,
        }
    }

    #[test]
    fn touchpad_2in1_gestures_pass_through_across_pan_pinch_rotation_swipe() {
        use ohos_arkui_binding::gesture::gesture_data::{
            PanGestureData, PinchGestureData, RotationGestureData, SwipeGestureData,
        };

        for tool_type in [UIInputToolType::Touchpad, UIInputToolType::Finger] {
            let mut trackers = GestureTrackers::default();
            let input_start = gesture_input(
                UIInputEvent::Axis,
                UIInputSourceType::Mouse,
                tool_type,
                100.0,
                200.0,
            );
            let input_update = gesture_input(
                UIInputEvent::Axis,
                UIInputSourceType::Mouse,
                tool_type,
                100.0,
                220.0,
            );

            // Pan: Start -> Update -> End with accurate deltas.
            let pan_start = trackers
                .route_pan(&gesture_event(
                    GestureEventAction::Accept,
                    GestureData::Pan(PanGestureData {
                        velocity: 50.0,
                        velocity_x: 0.0,
                        velocity_y: -50.0,
                        offset_x: 2.0,
                        offset_y: -12.0,
                    }),
                    Some(input_start),
                ))
                .expect("2-in-1 touchpad pan start emitted");
            assert!(matches!(
                pan_start,
                GestureEvent::Pan(PanGestureEvent {
                    phase: GesturePhase::Start,
                    delta_x,
                    delta_y,
                    ..
                }) if (delta_x - 2.0).abs() < 1e-6 && (delta_y + 12.0).abs() < 1e-6
            ));

            let pan_update = trackers
                .route_pan(&gesture_event(
                    GestureEventAction::Update,
                    GestureData::Pan(PanGestureData {
                        velocity: 80.0,
                        velocity_x: 0.0,
                        velocity_y: -80.0,
                        offset_x: 5.0,
                        offset_y: -30.0,
                    }),
                    Some(input_update),
                ))
                .expect("2-in-1 touchpad pan update emitted");
            assert!(matches!(
                pan_update,
                GestureEvent::Pan(PanGestureEvent {
                    phase: GesturePhase::Update,
                    delta_x,
                    delta_y,
                    ..
                }) if (delta_x - 3.0).abs() < 1e-6 && (delta_y + 18.0).abs() < 1e-6
            ));

            let pan_end = trackers
                .route_pan(&gesture_event(
                    GestureEventAction::End,
                    GestureData::Pan(PanGestureData {
                        velocity: 0.0,
                        velocity_x: 0.0,
                        velocity_y: 0.0,
                        offset_x: 5.0,
                        offset_y: -36.0,
                    }),
                    Some(input_update),
                ))
                .expect("2-in-1 touchpad pan end emitted");
            assert!(matches!(
                pan_end,
                GestureEvent::Pan(PanGestureEvent {
                    phase: GesturePhase::End,
                    delta_x,
                    delta_y,
                    ..
                }) if delta_x.abs() < 1e-6 && (delta_y + 6.0).abs() < 1e-6
            ));

            // Pinch: Start -> Update -> End with accurate delta_scale.
            let pinch_start = trackers
                .route_pinch(&gesture_event(
                    GestureEventAction::Accept,
                    GestureData::Pinch(PinchGestureData {
                        scale: 1.1,
                        center_x: 100.0,
                        center_y: 200.0,
                    }),
                    Some(input_start),
                ))
                .expect("2-in-1 touchpad pinch start emitted");
            assert!(matches!(
                pinch_start,
                GestureEvent::Pinch(PinchGestureEvent {
                    phase: GesturePhase::Start,
                    delta_scale,
                    ..
                }) if (delta_scale - 0.1).abs() < 1e-5
            ));

            let pinch_end = trackers
                .route_pinch(&gesture_event(
                    GestureEventAction::End,
                    GestureData::Pinch(PinchGestureData {
                        scale: 1.4,
                        center_x: 100.0,
                        center_y: 200.0,
                    }),
                    Some(input_update),
                ))
                .expect("2-in-1 touchpad pinch end emitted");
            assert!(matches!(
                pinch_end,
                GestureEvent::Pinch(PinchGestureEvent {
                    phase: GesturePhase::End,
                    delta_scale,
                    ..
                }) if (delta_scale - 0.3).abs() < 1e-5
            ));

            // Rotation: Start -> End with accurate delta_angle.
            let rot_start = trackers
                .route_rotation(&gesture_event(
                    GestureEventAction::Accept,
                    GestureData::Rotation(RotationGestureData { angle: 12.0 }),
                    Some(input_start),
                ))
                .expect("2-in-1 touchpad rotation start emitted");
            assert!(matches!(
                rot_start,
                GestureEvent::Rotation(RotationGestureEvent {
                    phase: GesturePhase::Start,
                    delta_angle,
                    ..
                }) if (delta_angle - 12.0).abs() < 1e-6
            ));

            let rot_end = trackers
                .route_rotation(&gesture_event(
                    GestureEventAction::End,
                    GestureData::Rotation(RotationGestureData { angle: 27.5 }),
                    Some(input_update),
                ))
                .expect("2-in-1 touchpad rotation end emitted");
            assert!(matches!(
                rot_end,
                GestureEvent::Rotation(RotationGestureEvent {
                    phase: GesturePhase::End,
                    delta_angle,
                    ..
                }) if (delta_angle - 15.5).abs() < 1e-6
            ));

            // Swipe: Accept emitted.
            let swipe = route_swipe_gesture(&gesture_event(
                GestureEventAction::Accept,
                GestureData::Swipe(SwipeGestureData {
                    angle: 90.0,
                    velocity: 420.0,
                }),
                Some(input_start),
            ))
            .expect("2-in-1 touchpad swipe emitted");
            assert!(matches!(
                swipe,
                GestureEvent::Swipe(SwipeGestureEvent {
                    phase: GesturePhase::Start,
                    angle,
                    velocity,
                    ..
                }) if (angle - 90.0).abs() < 1e-6 && (velocity - 420.0).abs() < 1e-6
            ));
        }
    }

    #[test]
    fn physical_mouse_gestures_are_suppressed_across_all_recognizers() {
        use ohos_arkui_binding::gesture::gesture_data::{
            LongPressGestureData, PanGestureData, PinchGestureData, RotationGestureData,
            SwipeGestureData,
        };

        for (source_type, tool_type) in [
            (UIInputSourceType::Mouse, UIInputToolType::Mouse),
            (UIInputSourceType::Mouse, UIInputToolType::Unknown),
            (UIInputSourceType::TouchScreen, UIInputToolType::Mouse),
        ] {
            let mut trackers = GestureTrackers::default();
            let mouse = gesture_input(UIInputEvent::Touch, source_type, tool_type, 50.0, 60.0);

            assert!(route_tap_gesture(
                &gesture_event(GestureEventAction::Accept, GestureData::Tap, Some(mouse)),
                false,
            )
            .is_none());
            assert!(route_tap_gesture(
                &gesture_event(GestureEventAction::Accept, GestureData::Tap, Some(mouse)),
                true,
            )
            .is_none());
            assert!(route_swipe_gesture(&gesture_event(
                GestureEventAction::Accept,
                GestureData::Swipe(SwipeGestureData {
                    angle: 0.0,
                    velocity: 300.0,
                }),
                Some(mouse),
            ))
            .is_none());

            // LongPress: mouse Start + follow-up End/Cancel with None or mouse all emit None.
            assert!(trackers
                .route_long_press(&gesture_event(
                    GestureEventAction::Accept,
                    GestureData::LongPress(LongPressGestureData { repeat: 0 }),
                    Some(mouse),
                ))
                .is_none());
            assert!(trackers
                .route_long_press(&gesture_event(
                    GestureEventAction::End,
                    GestureData::LongPress(LongPressGestureData { repeat: 0 }),
                    None,
                ))
                .is_none());
            assert!(trackers
                .route_long_press(&gesture_event(
                    GestureEventAction::Cancel,
                    GestureData::Other,
                    Some(mouse),
                ))
                .is_none());

            // Pan: mouse Start + follow-up Update/End/Cancel with None or mouse all emit None.
            assert!(trackers
                .route_pan(&gesture_event(
                    GestureEventAction::Accept,
                    GestureData::Pan(PanGestureData {
                        velocity: 10.0,
                        velocity_x: 10.0,
                        velocity_y: 0.0,
                        offset_x: 10.0,
                        offset_y: 0.0,
                    }),
                    Some(mouse),
                ))
                .is_none());
            assert!(trackers
                .route_pan(&gesture_event(
                    GestureEventAction::Update,
                    GestureData::Pan(PanGestureData {
                        velocity: 10.0,
                        velocity_x: 10.0,
                        velocity_y: 0.0,
                        offset_x: 20.0,
                        offset_y: 0.0,
                    }),
                    None,
                ))
                .is_none());
            assert!(trackers
                .route_pan(&gesture_event(
                    GestureEventAction::End,
                    GestureData::Pan(PanGestureData {
                        velocity: 0.0,
                        velocity_x: 0.0,
                        velocity_y: 0.0,
                        offset_x: 20.0,
                        offset_y: 0.0,
                    }),
                    None,
                ))
                .is_none());
            assert!(trackers
                .route_pan(&gesture_event(
                    GestureEventAction::Cancel,
                    GestureData::Other,
                    Some(mouse),
                ))
                .is_none());

            // Pinch: mouse Start + follow-up End/Cancel with None or mouse all emit None.
            assert!(trackers
                .route_pinch(&gesture_event(
                    GestureEventAction::Accept,
                    GestureData::Pinch(PinchGestureData {
                        scale: 1.2,
                        center_x: 50.0,
                        center_y: 60.0,
                    }),
                    Some(mouse),
                ))
                .is_none());
            assert!(trackers
                .route_pinch(&gesture_event(
                    GestureEventAction::End,
                    GestureData::Pinch(PinchGestureData {
                        scale: 1.3,
                        center_x: 50.0,
                        center_y: 60.0,
                    }),
                    None,
                ))
                .is_none());
            assert!(trackers
                .route_pinch(&gesture_event(
                    GestureEventAction::Cancel,
                    GestureData::Other,
                    Some(mouse),
                ))
                .is_none());

            // Rotation: mouse Start + follow-up End/Cancel with None or mouse all emit None.
            assert!(trackers
                .route_rotation(&gesture_event(
                    GestureEventAction::Accept,
                    GestureData::Rotation(RotationGestureData { angle: 15.0 }),
                    Some(mouse),
                ))
                .is_none());
            assert!(trackers
                .route_rotation(&gesture_event(
                    GestureEventAction::End,
                    GestureData::Rotation(RotationGestureData { angle: 30.0 }),
                    None,
                ))
                .is_none());
            assert!(trackers
                .route_rotation(&gesture_event(
                    GestureEventAction::Cancel,
                    GestureData::Other,
                    Some(mouse),
                ))
                .is_none());
        }

        // 1-finger touchpad cursor clicks and click-drags report UIInputEvent::Mouse even when
        // tool_type is Touchpad or Finger, and must not double-fire alongside XComponent::Mouse.
        for tool_type in [UIInputToolType::Touchpad, UIInputToolType::Finger] {
            let mut trackers = GestureTrackers::default();
            let touchpad_cursor = gesture_input(
                UIInputEvent::Mouse,
                UIInputSourceType::Mouse,
                tool_type,
                75.0,
                90.0,
            );
            assert!(route_tap_gesture(
                &gesture_event(
                    GestureEventAction::Accept,
                    GestureData::Tap,
                    Some(touchpad_cursor),
                ),
                false,
            )
            .is_none());
            assert!(route_tap_gesture(
                &gesture_event(
                    GestureEventAction::Accept,
                    GestureData::Tap,
                    Some(touchpad_cursor),
                ),
                true,
            )
            .is_none());
            assert!(trackers
                .route_long_press(&gesture_event(
                    GestureEventAction::Accept,
                    GestureData::LongPress(LongPressGestureData { repeat: 0 }),
                    Some(touchpad_cursor),
                ))
                .is_none());
            assert!(trackers
                .route_pan(&gesture_event(
                    GestureEventAction::Accept,
                    GestureData::Pan(PanGestureData {
                        velocity: 20.0,
                        velocity_x: 20.0,
                        velocity_y: 0.0,
                        offset_x: 20.0,
                        offset_y: 0.0,
                    }),
                    Some(touchpad_cursor),
                ))
                .is_none());
            assert!(route_swipe_gesture(&gesture_event(
                GestureEventAction::Accept,
                GestureData::Swipe(SwipeGestureData {
                    angle: 0.0,
                    velocity: 400.0,
                }),
                Some(touchpad_cursor),
            ))
            .is_none());
        }
    }

    #[test]
    fn continuous_gestures_handle_terminal_end_without_raw_input_and_reset() {
        use ohos_arkui_binding::gesture::gesture_data::{
            LongPressGestureData, PanGestureData, PinchGestureData, RotationGestureData,
        };

        let mut trackers = GestureTrackers::default();
        let touchpad = gesture_input(
            UIInputEvent::Axis,
            UIInputSourceType::Mouse,
            UIInputToolType::Touchpad,
            120.0,
            240.0,
        );
        let expected_pointer = PointerInputData::from(touchpad);

        // Pan: Start -> Update(None) -> End(None) -> subsequent Update/End/Cancel return None.
        trackers
            .route_pan(&gesture_event(
                GestureEventAction::Accept,
                GestureData::Pan(PanGestureData {
                    velocity: 40.0,
                    velocity_x: 0.0,
                    velocity_y: -40.0,
                    offset_x: 0.0,
                    offset_y: -10.0,
                }),
                Some(touchpad),
            ))
            .unwrap();
        let pan_update = trackers
            .route_pan(&gesture_event(
                GestureEventAction::Update,
                GestureData::Pan(PanGestureData {
                    velocity: 50.0,
                    velocity_x: 0.0,
                    velocity_y: -50.0,
                    offset_x: 0.0,
                    offset_y: -25.0,
                }),
                None,
            ))
            .expect("pan update without raw input reuses active pointer");
        assert!(matches!(
            pan_update,
            GestureEvent::Pan(PanGestureEvent {
                pointer,
                phase: GesturePhase::Update,
                delta_y,
                ..
            }) if pointer == expected_pointer && (delta_y + 15.0).abs() < 1e-6
        ));
        let pan_end = trackers
            .route_pan(&gesture_event(
                GestureEventAction::End,
                GestureData::Pan(PanGestureData {
                    velocity: 0.0,
                    velocity_x: 0.0,
                    velocity_y: 0.0,
                    offset_x: 0.0,
                    offset_y: -30.0,
                }),
                None,
            ))
            .expect("pan end without raw input reuses active pointer");
        assert!(matches!(
            pan_end,
            GestureEvent::Pan(PanGestureEvent {
                pointer,
                phase: GesturePhase::End,
                delta_y,
                ..
            }) if pointer == expected_pointer && (delta_y + 5.0).abs() < 1e-6
        ));
        assert!(trackers
            .route_pan(&gesture_event(
                GestureEventAction::End,
                GestureData::Pan(PanGestureData {
                    velocity: 0.0,
                    velocity_x: 0.0,
                    velocity_y: 0.0,
                    offset_x: 0.0,
                    offset_y: -35.0,
                }),
                None,
            ))
            .is_none());

        // Pinch: Start -> End(None) -> reset.
        trackers
            .route_pinch(&gesture_event(
                GestureEventAction::Accept,
                GestureData::Pinch(PinchGestureData {
                    scale: 1.2,
                    center_x: 120.0,
                    center_y: 240.0,
                }),
                Some(touchpad),
            ))
            .unwrap();
        let pinch_end = trackers
            .route_pinch(&gesture_event(
                GestureEventAction::End,
                GestureData::Pinch(PinchGestureData {
                    scale: 1.5,
                    center_x: 120.0,
                    center_y: 240.0,
                }),
                None,
            ))
            .expect("pinch end without raw input reuses active pointer");
        assert!(matches!(
            pinch_end,
            GestureEvent::Pinch(PinchGestureEvent {
                pointer,
                phase: GesturePhase::End,
                delta_scale,
                ..
            }) if pointer == expected_pointer && (delta_scale - 0.3).abs() < 1e-5
        ));
        assert!(trackers
            .route_pinch(&gesture_event(
                GestureEventAction::Cancel,
                GestureData::Other,
                None,
            ))
            .is_none());

        // Rotation: Start -> End(None) -> reset.
        trackers
            .route_rotation(&gesture_event(
                GestureEventAction::Accept,
                GestureData::Rotation(RotationGestureData { angle: 10.0 }),
                Some(touchpad),
            ))
            .unwrap();
        let rot_end = trackers
            .route_rotation(&gesture_event(
                GestureEventAction::End,
                GestureData::Rotation(RotationGestureData { angle: 25.0 }),
                None,
            ))
            .expect("rotation end without raw input reuses active pointer");
        assert!(matches!(
            rot_end,
            GestureEvent::Rotation(RotationGestureEvent {
                pointer,
                phase: GesturePhase::End,
                delta_angle,
                ..
            }) if pointer == expected_pointer && (delta_angle - 15.0).abs() < 1e-6
        ));
        assert!(trackers
            .route_rotation(&gesture_event(
                GestureEventAction::Cancel,
                GestureData::Other,
                None,
            ))
            .is_none());

        // LongPress: Start -> End(None) -> reset.
        trackers
            .route_long_press(&gesture_event(
                GestureEventAction::Accept,
                GestureData::LongPress(LongPressGestureData { repeat: 0 }),
                Some(touchpad),
            ))
            .unwrap();
        let lp_end = trackers
            .route_long_press(&gesture_event(
                GestureEventAction::End,
                GestureData::LongPress(LongPressGestureData { repeat: 0 }),
                None,
            ))
            .expect("long-press end without raw input reuses active pointer");
        assert!(matches!(
            lp_end,
            GestureEvent::LongPress(LongPressGestureEvent {
                pointer,
                phase: GesturePhase::End,
                repeat: false,
            }) if pointer == expected_pointer
        ));
        assert!(trackers
            .route_long_press(&gesture_event(
                GestureEventAction::Cancel,
                GestureData::Other,
                None,
            ))
            .is_none());
    }

    #[test]
    fn mouse_interrupted_cancel_closes_active_non_mouse_gesture_without_leaking_mouse_pointer() {
        use ohos_arkui_binding::gesture::gesture_data::{
            LongPressGestureData, PanGestureData, PinchGestureData, RotationGestureData,
        };

        let mut trackers = GestureTrackers::default();
        let touch = gesture_input(
            UIInputEvent::Touch,
            UIInputSourceType::TouchScreen,
            UIInputToolType::Finger,
            40.0,
            80.0,
        );
        let mouse = gesture_input(
            UIInputEvent::Mouse,
            UIInputSourceType::Mouse,
            UIInputToolType::Mouse,
            999.0,
            888.0,
        );
        let expected_pointer = PointerInputData::from(touch);

        // Pan interrupted by mouse Cancel.
        trackers
            .route_pan(&gesture_event(
                GestureEventAction::Accept,
                GestureData::Pan(PanGestureData {
                    velocity: 100.0,
                    velocity_x: 10.0,
                    velocity_y: 20.0,
                    offset_x: 15.0,
                    offset_y: 25.0,
                }),
                Some(touch),
            ))
            .unwrap();
        let pan_cancel = trackers
            .route_pan(&gesture_event(
                GestureEventAction::Cancel,
                GestureData::Other,
                Some(mouse),
            ))
            .expect("active pan must emit Cancel when interrupted by mouse");
        assert!(matches!(
            pan_cancel,
            GestureEvent::Pan(PanGestureEvent {
                pointer,
                phase: GesturePhase::Cancel,
                delta_x,
                delta_y,
                velocity,
                ..
            }) if pointer == expected_pointer
                && delta_x == 0.0
                && delta_y == 0.0
                && velocity == 0.0
        ));
        assert!(trackers
            .route_pan(&gesture_event(
                GestureEventAction::Cancel,
                GestureData::Other,
                None,
            ))
            .is_none());

        // Pinch interrupted by mouse Cancel.
        trackers
            .route_pinch(&gesture_event(
                GestureEventAction::Accept,
                GestureData::Pinch(PinchGestureData {
                    scale: 1.35,
                    center_x: 40.0,
                    center_y: 80.0,
                }),
                Some(touch),
            ))
            .unwrap();
        let pinch_cancel = trackers
            .route_pinch(&gesture_event(
                GestureEventAction::Cancel,
                GestureData::Other,
                Some(mouse),
            ))
            .expect("active pinch must emit Cancel when interrupted by mouse");
        assert!(matches!(
            pinch_cancel,
            GestureEvent::Pinch(PinchGestureEvent {
                pointer,
                phase: GesturePhase::Cancel,
                delta_scale,
                ..
            }) if pointer == expected_pointer && delta_scale == 0.0
        ));
        assert!(trackers
            .route_pinch(&gesture_event(
                GestureEventAction::Cancel,
                GestureData::Other,
                None,
            ))
            .is_none());

        // Rotation interrupted by mouse Cancel.
        trackers
            .route_rotation(&gesture_event(
                GestureEventAction::Accept,
                GestureData::Rotation(RotationGestureData { angle: 18.0 }),
                Some(touch),
            ))
            .unwrap();
        let rot_cancel = trackers
            .route_rotation(&gesture_event(
                GestureEventAction::Cancel,
                GestureData::Other,
                Some(mouse),
            ))
            .expect("active rotation must emit Cancel when interrupted by mouse");
        assert!(matches!(
            rot_cancel,
            GestureEvent::Rotation(RotationGestureEvent {
                pointer,
                phase: GesturePhase::Cancel,
                delta_angle,
                ..
            }) if pointer == expected_pointer && delta_angle == 0.0
        ));
        assert!(trackers
            .route_rotation(&gesture_event(
                GestureEventAction::Cancel,
                GestureData::Other,
                None,
            ))
            .is_none());

        // LongPress interrupted by mouse Cancel.
        trackers
            .route_long_press(&gesture_event(
                GestureEventAction::Accept,
                GestureData::LongPress(LongPressGestureData { repeat: 0 }),
                Some(touch),
            ))
            .unwrap();
        let lp_cancel = trackers
            .route_long_press(&gesture_event(
                GestureEventAction::Cancel,
                GestureData::Other,
                Some(mouse),
            ))
            .expect("active long-press must emit Cancel when interrupted by mouse");
        assert!(matches!(
            lp_cancel,
            GestureEvent::LongPress(LongPressGestureEvent {
                pointer,
                phase: GesturePhase::Cancel,
                repeat: false,
            }) if pointer == expected_pointer
        ));
        assert!(trackers
            .route_long_press(&gesture_event(
                GestureEventAction::Cancel,
                GestureData::Other,
                None,
            ))
            .is_none());
    }

    #[test]
    fn rejected_replacement_start_invalidates_stale_unclosed_gesture_state() {
        use ohos_arkui_binding::gesture::gesture_data::{
            LongPressGestureData, PanGestureData, PinchGestureData, RotationGestureData,
        };

        let touch = gesture_input(
            UIInputEvent::Touch,
            UIInputSourceType::TouchScreen,
            UIInputToolType::Finger,
            40.0,
            80.0,
        );
        let mouse = gesture_input(
            UIInputEvent::Mouse,
            UIInputSourceType::Mouse,
            UIInputToolType::Mouse,
            200.0,
            200.0,
        );

        // Verify all rejected replacement Starts (mouse pointer, None pointer, mismatched payload)
        // clear stale state across Pan, Pinch, Rotation, and LongPress.
        for rejected_input in [Some(mouse), None] {
            let mut trackers = GestureTrackers::default();

            // Pan: touch Start at offset_x=125.0 misses terminal, then rejected Start arrives.
            trackers
                .route_pan(&gesture_event(
                    GestureEventAction::Accept,
                    GestureData::Pan(PanGestureData {
                        velocity: 100.0,
                        velocity_x: 100.0,
                        velocity_y: 0.0,
                        offset_x: 125.0,
                        offset_y: 0.0,
                    }),
                    Some(touch),
                ))
                .unwrap();
            assert!(trackers
                .route_pan(&gesture_event(
                    GestureEventAction::Accept,
                    GestureData::Pan(PanGestureData {
                        velocity: 20.0,
                        velocity_x: 20.0,
                        velocity_y: 0.0,
                        offset_x: 9.0,
                        offset_y: 0.0,
                    }),
                    rejected_input,
                ))
                .is_none());
            // Subsequent pointerless or mouse Update/End/Cancel must all return None.
            for follow_up_input in [None, Some(mouse)] {
                assert!(trackers
                    .route_pan(&gesture_event(
                        GestureEventAction::Update,
                        GestureData::Pan(PanGestureData {
                            velocity: 20.0,
                            velocity_x: 20.0,
                            velocity_y: 0.0,
                            offset_x: 15.0,
                            offset_y: 0.0,
                        }),
                        follow_up_input,
                    ))
                    .is_none());
                assert!(trackers
                    .route_pan(&gesture_event(
                        GestureEventAction::End,
                        GestureData::Pan(PanGestureData {
                            velocity: 0.0,
                            velocity_x: 0.0,
                            velocity_y: 0.0,
                            offset_x: 20.0,
                            offset_y: 0.0,
                        }),
                        follow_up_input,
                    ))
                    .is_none());
                assert!(trackers
                    .route_pan(&gesture_event(
                        GestureEventAction::Cancel,
                        GestureData::Other,
                        follow_up_input,
                    ))
                    .is_none());
            }

            // Pinch: touch Start at scale=1.8 misses terminal, then rejected Start arrives.
            trackers
                .route_pinch(&gesture_event(
                    GestureEventAction::Accept,
                    GestureData::Pinch(PinchGestureData {
                        scale: 1.8,
                        center_x: 40.0,
                        center_y: 80.0,
                    }),
                    Some(touch),
                ))
                .unwrap();
            assert!(trackers
                .route_pinch(&gesture_event(
                    GestureEventAction::Accept,
                    GestureData::Pinch(PinchGestureData {
                        scale: 1.05,
                        center_x: 200.0,
                        center_y: 200.0,
                    }),
                    rejected_input,
                ))
                .is_none());
            for follow_up_input in [None, Some(mouse)] {
                assert!(trackers
                    .route_pinch(&gesture_event(
                        GestureEventAction::Update,
                        GestureData::Pinch(PinchGestureData {
                            scale: 1.1,
                            center_x: 200.0,
                            center_y: 200.0,
                        }),
                        follow_up_input,
                    ))
                    .is_none());
                assert!(trackers
                    .route_pinch(&gesture_event(
                        GestureEventAction::End,
                        GestureData::Pinch(PinchGestureData {
                            scale: 1.15,
                            center_x: 200.0,
                            center_y: 200.0,
                        }),
                        follow_up_input,
                    ))
                    .is_none());
                assert!(trackers
                    .route_pinch(&gesture_event(
                        GestureEventAction::Cancel,
                        GestureData::Other,
                        follow_up_input,
                    ))
                    .is_none());
            }

            // Rotation: touch Start at angle=45.0 misses terminal, then rejected Start arrives.
            trackers
                .route_rotation(&gesture_event(
                    GestureEventAction::Accept,
                    GestureData::Rotation(RotationGestureData { angle: 45.0 }),
                    Some(touch),
                ))
                .unwrap();
            assert!(trackers
                .route_rotation(&gesture_event(
                    GestureEventAction::Accept,
                    GestureData::Rotation(RotationGestureData { angle: 3.0 }),
                    rejected_input,
                ))
                .is_none());
            for follow_up_input in [None, Some(mouse)] {
                assert!(trackers
                    .route_rotation(&gesture_event(
                        GestureEventAction::Update,
                        GestureData::Rotation(RotationGestureData { angle: 6.0 }),
                        follow_up_input,
                    ))
                    .is_none());
                assert!(trackers
                    .route_rotation(&gesture_event(
                        GestureEventAction::End,
                        GestureData::Rotation(RotationGestureData { angle: 9.0 }),
                        follow_up_input,
                    ))
                    .is_none());
                assert!(trackers
                    .route_rotation(&gesture_event(
                        GestureEventAction::Cancel,
                        GestureData::Other,
                        follow_up_input,
                    ))
                    .is_none());
            }

            // LongPress: touch Start misses terminal, then rejected Start arrives.
            trackers
                .route_long_press(&gesture_event(
                    GestureEventAction::Accept,
                    GestureData::LongPress(LongPressGestureData { repeat: 0 }),
                    Some(touch),
                ))
                .unwrap();
            assert!(trackers
                .route_long_press(&gesture_event(
                    GestureEventAction::Accept,
                    GestureData::LongPress(LongPressGestureData { repeat: 0 }),
                    rejected_input,
                ))
                .is_none());
            for follow_up_input in [None, Some(mouse)] {
                assert!(trackers
                    .route_long_press(&gesture_event(
                        GestureEventAction::End,
                        GestureData::LongPress(LongPressGestureData { repeat: 0 }),
                        follow_up_input,
                    ))
                    .is_none());
                assert!(trackers
                    .route_long_press(&gesture_event(
                        GestureEventAction::Cancel,
                        GestureData::Other,
                        follow_up_input,
                    ))
                    .is_none());
            }
        }

        // Mismatched GestureData on a replacement Start also invalidates stale tracker state.
        let mut trackers = GestureTrackers::default();
        trackers
            .route_pan(&gesture_event(
                GestureEventAction::Accept,
                GestureData::Pan(PanGestureData {
                    velocity: 50.0,
                    velocity_x: 50.0,
                    velocity_y: 0.0,
                    offset_x: 80.0,
                    offset_y: 0.0,
                }),
                Some(touch),
            ))
            .unwrap();
        assert!(trackers
            .route_pan(&gesture_event(
                GestureEventAction::Accept,
                GestureData::Other,
                Some(touch),
            ))
            .is_none());
        assert!(trackers
            .route_pan(&gesture_event(
                GestureEventAction::End,
                GestureData::Pan(PanGestureData {
                    velocity: 0.0,
                    velocity_x: 0.0,
                    velocity_y: 0.0,
                    offset_x: 10.0,
                    offset_y: 0.0,
                }),
                None,
            ))
            .is_none());
    }

    #[test]
    fn terminal_end_with_degraded_unknown_tool_closes_active_touchpad_gesture_cleanly() {
        use ohos_arkui_binding::gesture::gesture_data::{
            LongPressGestureData, PanGestureData, PinchGestureData, RotationGestureData,
        };

        let mut trackers = GestureTrackers::default();
        let touchpad = gesture_input(
            UIInputEvent::Axis,
            UIInputSourceType::Mouse,
            UIInputToolType::Touchpad,
            120.0,
            240.0,
        );
        let mut degraded_axis_end = gesture_input(
            UIInputEvent::Axis,
            UIInputSourceType::Mouse,
            UIInputToolType::Unknown,
            150.0,
            280.0,
        );
        degraded_axis_end.action = UIInputAction::Up;
        degraded_axis_end.timestamp = 999;
        let mouse = gesture_input(
            UIInputEvent::Mouse,
            UIInputSourceType::Mouse,
            UIInputToolType::Mouse,
            300.0,
            300.0,
        );
        // Degraded terminal End preserves its own timestamp, action (Up), and coordinates while
        // restoring the accepted touchpad tool_type.
        let mut expected_pointer = PointerInputData::from(degraded_axis_end);
        expected_pointer.tool_type = UIInputToolType::Touchpad;

        // Pan: Start(Axis, Mouse, Touchpad) -> End(Axis, Mouse, Unknown) closes cleanly using
        // the accepted touchpad pointer and resets tracker state.
        trackers
            .route_pan(&gesture_event(
                GestureEventAction::Accept,
                GestureData::Pan(PanGestureData {
                    velocity: 60.0,
                    velocity_x: 0.0,
                    velocity_y: -60.0,
                    offset_x: 0.0,
                    offset_y: -15.0,
                }),
                Some(touchpad),
            ))
            .unwrap();
        let pan_end = trackers
            .route_pan(&gesture_event(
                GestureEventAction::End,
                GestureData::Pan(PanGestureData {
                    velocity: 0.0,
                    velocity_x: 0.0,
                    velocity_y: 0.0,
                    offset_x: 0.0,
                    offset_y: -25.0,
                }),
                Some(degraded_axis_end),
            ))
            .expect("degraded AXIS_END must close active touchpad pan");
        assert!(matches!(
            pan_end,
            GestureEvent::Pan(PanGestureEvent {
                pointer,
                phase: GesturePhase::End,
                delta_y,
                offset_y,
                ..
            }) if pointer == expected_pointer
                && (delta_y + 10.0).abs() < 1e-6
                && (offset_y + 25.0).abs() < 1e-6
        ));
        assert!(trackers
            .route_pan(&gesture_event(
                GestureEventAction::Update,
                GestureData::Pan(PanGestureData {
                    velocity: 0.0,
                    velocity_x: 0.0,
                    velocity_y: 0.0,
                    offset_x: 0.0,
                    offset_y: -30.0,
                }),
                None,
            ))
            .is_none());
        assert!(trackers
            .route_pan(&gesture_event(
                GestureEventAction::Cancel,
                GestureData::Other,
                None,
            ))
            .is_none());

        // Pinch: Start(Axis, Mouse, Touchpad) -> End(Axis, Mouse, Unknown).
        trackers
            .route_pinch(&gesture_event(
                GestureEventAction::Accept,
                GestureData::Pinch(PinchGestureData {
                    scale: 1.2,
                    center_x: 120.0,
                    center_y: 240.0,
                }),
                Some(touchpad),
            ))
            .unwrap();
        let pinch_end = trackers
            .route_pinch(&gesture_event(
                GestureEventAction::End,
                GestureData::Pinch(PinchGestureData {
                    scale: 1.45,
                    center_x: 120.0,
                    center_y: 240.0,
                }),
                Some(degraded_axis_end),
            ))
            .expect("degraded AXIS_END must close active touchpad pinch");
        assert!(matches!(
            pinch_end,
            GestureEvent::Pinch(PinchGestureEvent {
                pointer,
                phase: GesturePhase::End,
                scale,
                delta_scale,
                ..
            }) if pointer == expected_pointer
                && (scale - 1.45).abs() < 1e-5
                && (delta_scale - 0.25).abs() < 1e-5
        ));
        assert!(trackers
            .route_pinch(&gesture_event(
                GestureEventAction::Cancel,
                GestureData::Other,
                None,
            ))
            .is_none());

        // Rotation: Start(Axis, Mouse, Touchpad) -> End(Axis, Mouse, Unknown).
        trackers
            .route_rotation(&gesture_event(
                GestureEventAction::Accept,
                GestureData::Rotation(RotationGestureData { angle: 12.0 }),
                Some(touchpad),
            ))
            .unwrap();
        let rot_end = trackers
            .route_rotation(&gesture_event(
                GestureEventAction::End,
                GestureData::Rotation(RotationGestureData { angle: 30.0 }),
                Some(degraded_axis_end),
            ))
            .expect("degraded AXIS_END must close active touchpad rotation");
        assert!(matches!(
            rot_end,
            GestureEvent::Rotation(RotationGestureEvent {
                pointer,
                phase: GesturePhase::End,
                angle,
                delta_angle,
            }) if pointer == expected_pointer
                && (angle - 30.0).abs() < 1e-6
                && (delta_angle - 18.0).abs() < 1e-6
        ));
        assert!(trackers
            .route_rotation(&gesture_event(
                GestureEventAction::Cancel,
                GestureData::Other,
                None,
            ))
            .is_none());

        // LongPress: Start(Axis, Mouse, Touchpad) -> End(Axis, Mouse, Unknown).
        trackers
            .route_long_press(&gesture_event(
                GestureEventAction::Accept,
                GestureData::LongPress(LongPressGestureData { repeat: 0 }),
                Some(touchpad),
            ))
            .unwrap();
        let lp_end = trackers
            .route_long_press(&gesture_event(
                GestureEventAction::End,
                GestureData::LongPress(LongPressGestureData { repeat: 0 }),
                Some(degraded_axis_end),
            ))
            .expect("degraded terminal End must close active long-press");
        assert!(matches!(
            lp_end,
            GestureEvent::LongPress(LongPressGestureEvent {
                pointer,
                phase: GesturePhase::End,
                repeat: false,
            }) if pointer == expected_pointer
        ));
        assert!(trackers
            .route_long_press(&gesture_event(
                GestureEventAction::Cancel,
                GestureData::Other,
                None,
            ))
            .is_none());

        // Mouse-only Start(Mouse, Mouse) -> End(Mouse, Unknown) must still emit None across all 4.
        assert!(trackers
            .route_pan(&gesture_event(
                GestureEventAction::Accept,
                GestureData::Pan(PanGestureData {
                    velocity: 10.0,
                    velocity_x: 10.0,
                    velocity_y: 0.0,
                    offset_x: 10.0,
                    offset_y: 0.0,
                }),
                Some(mouse),
            ))
            .is_none());
        assert!(trackers
            .route_pan(&gesture_event(
                GestureEventAction::End,
                GestureData::Pan(PanGestureData {
                    velocity: 0.0,
                    velocity_x: 0.0,
                    velocity_y: 0.0,
                    offset_x: 15.0,
                    offset_y: 0.0,
                }),
                Some(degraded_axis_end),
            ))
            .is_none());

        assert!(trackers
            .route_pinch(&gesture_event(
                GestureEventAction::Accept,
                GestureData::Pinch(PinchGestureData {
                    scale: 1.1,
                    center_x: 300.0,
                    center_y: 300.0,
                }),
                Some(mouse),
            ))
            .is_none());
        assert!(trackers
            .route_pinch(&gesture_event(
                GestureEventAction::End,
                GestureData::Pinch(PinchGestureData {
                    scale: 1.2,
                    center_x: 300.0,
                    center_y: 300.0,
                }),
                Some(degraded_axis_end),
            ))
            .is_none());

        assert!(trackers
            .route_rotation(&gesture_event(
                GestureEventAction::Accept,
                GestureData::Rotation(RotationGestureData { angle: 5.0 }),
                Some(mouse),
            ))
            .is_none());
        assert!(trackers
            .route_rotation(&gesture_event(
                GestureEventAction::End,
                GestureData::Rotation(RotationGestureData { angle: 10.0 }),
                Some(degraded_axis_end),
            ))
            .is_none());

        assert!(trackers
            .route_long_press(&gesture_event(
                GestureEventAction::Accept,
                GestureData::LongPress(LongPressGestureData { repeat: 0 }),
                Some(mouse),
            ))
            .is_none());
        assert!(trackers
            .route_long_press(&gesture_event(
                GestureEventAction::End,
                GestureData::LongPress(LongPressGestureData { repeat: 0 }),
                Some(degraded_axis_end),
            ))
            .is_none());

        // Malformed GestureData on terminal End must also reset active tracker state.
        trackers
            .route_pan(&gesture_event(
                GestureEventAction::Accept,
                GestureData::Pan(PanGestureData {
                    velocity: 40.0,
                    velocity_x: 0.0,
                    velocity_y: -40.0,
                    offset_x: 0.0,
                    offset_y: -10.0,
                }),
                Some(touchpad),
            ))
            .unwrap();
        assert!(trackers
            .route_pan(&gesture_event(
                GestureEventAction::End,
                GestureData::Other,
                Some(degraded_axis_end),
            ))
            .is_none());
        assert!(trackers
            .route_pan(&gesture_event(
                GestureEventAction::Cancel,
                GestureData::Other,
                None,
            ))
            .is_none());
    }

    #[test]
    fn explicit_mouse_end_cancels_active_gesture_without_applying_mouse_payload() {
        use ohos_arkui_binding::gesture::gesture_data::{
            LongPressGestureData, PanGestureData, PinchGestureData, RotationGestureData,
        };

        let touch = gesture_input(
            UIInputEvent::Touch,
            UIInputSourceType::TouchScreen,
            UIInputToolType::Finger,
            40.0,
            80.0,
        );
        let expected_touch = PointerInputData::from(touch);

        for interrupting_mouse in [
            gesture_input(
                UIInputEvent::Mouse,
                UIInputSourceType::Mouse,
                UIInputToolType::Mouse,
                500.0,
                500.0,
            ),
            gesture_input(
                UIInputEvent::Axis,
                UIInputSourceType::Mouse,
                UIInputToolType::Mouse,
                500.0,
                500.0,
            ),
        ] {
            let mut trackers = GestureTrackers::default();

            // Pan: active touch offset_x=40.0 interrupted by explicit mouse End(offset_x=0.0)
            // must emit Cancel with delta_x=0.0 (NOT End with bogus delta_x=-40.0).
            trackers
                .route_pan(&gesture_event(
                    GestureEventAction::Accept,
                    GestureData::Pan(PanGestureData {
                        velocity: 120.0,
                        velocity_x: 120.0,
                        velocity_y: 0.0,
                        offset_x: 40.0,
                        offset_y: 0.0,
                    }),
                    Some(touch),
                ))
                .unwrap();
            let pan_cancel = trackers
                .route_pan(&gesture_event(
                    GestureEventAction::End,
                    GestureData::Pan(PanGestureData {
                        velocity: 0.0,
                        velocity_x: 0.0,
                        velocity_y: 0.0,
                        offset_x: 0.0,
                        offset_y: 0.0,
                    }),
                    Some(interrupting_mouse),
                ))
                .expect("explicit mouse End must cancel active touch pan");
            assert!(matches!(
                pan_cancel,
                GestureEvent::Pan(PanGestureEvent {
                    pointer,
                    phase: GesturePhase::Cancel,
                    delta_x,
                    delta_y,
                    offset_x,
                    velocity,
                    ..
                }) if pointer == expected_touch
                    && delta_x == 0.0
                    && delta_y == 0.0
                    && (offset_x - 40.0).abs() < 1e-6
                    && velocity == 0.0
            ));
            assert!(trackers
                .route_pan(&gesture_event(
                    GestureEventAction::Cancel,
                    GestureData::Other,
                    None,
                ))
                .is_none());

            // Pinch: active scale=1.5 interrupted by explicit mouse End(scale=1.0) -> Cancel.
            trackers
                .route_pinch(&gesture_event(
                    GestureEventAction::Accept,
                    GestureData::Pinch(PinchGestureData {
                        scale: 1.5,
                        center_x: 40.0,
                        center_y: 80.0,
                    }),
                    Some(touch),
                ))
                .unwrap();
            let pinch_cancel = trackers
                .route_pinch(&gesture_event(
                    GestureEventAction::End,
                    GestureData::Pinch(PinchGestureData {
                        scale: 1.0,
                        center_x: 500.0,
                        center_y: 500.0,
                    }),
                    Some(interrupting_mouse),
                ))
                .expect("explicit mouse End must cancel active touch pinch");
            assert!(matches!(
                pinch_cancel,
                GestureEvent::Pinch(PinchGestureEvent {
                    pointer,
                    phase: GesturePhase::Cancel,
                    scale,
                    delta_scale,
                    ..
                }) if pointer == expected_touch
                    && (scale - 1.5).abs() < 1e-5
                    && delta_scale == 0.0
            ));
            assert!(trackers
                .route_pinch(&gesture_event(
                    GestureEventAction::Cancel,
                    GestureData::Other,
                    None,
                ))
                .is_none());

            // Rotation: active angle=30.0 interrupted by explicit mouse End(angle=0.0) -> Cancel.
            trackers
                .route_rotation(&gesture_event(
                    GestureEventAction::Accept,
                    GestureData::Rotation(RotationGestureData { angle: 30.0 }),
                    Some(touch),
                ))
                .unwrap();
            let rot_cancel = trackers
                .route_rotation(&gesture_event(
                    GestureEventAction::End,
                    GestureData::Rotation(RotationGestureData { angle: 0.0 }),
                    Some(interrupting_mouse),
                ))
                .expect("explicit mouse End must cancel active touch rotation");
            assert!(matches!(
                rot_cancel,
                GestureEvent::Rotation(RotationGestureEvent {
                    pointer,
                    phase: GesturePhase::Cancel,
                    angle,
                    delta_angle,
                }) if pointer == expected_touch
                    && (angle - 30.0).abs() < 1e-6
                    && delta_angle == 0.0
            ));
            assert!(trackers
                .route_rotation(&gesture_event(
                    GestureEventAction::Cancel,
                    GestureData::Other,
                    None,
                ))
                .is_none());

            // LongPress: active touch interrupted by explicit mouse End -> Cancel.
            trackers
                .route_long_press(&gesture_event(
                    GestureEventAction::Accept,
                    GestureData::LongPress(LongPressGestureData { repeat: 0 }),
                    Some(touch),
                ))
                .unwrap();
            let lp_cancel = trackers
                .route_long_press(&gesture_event(
                    GestureEventAction::End,
                    GestureData::LongPress(LongPressGestureData { repeat: 0 }),
                    Some(interrupting_mouse),
                ))
                .expect("explicit mouse End must cancel active touch long-press");
            assert!(matches!(
                lp_cancel,
                GestureEvent::LongPress(LongPressGestureEvent {
                    pointer,
                    phase: GesturePhase::Cancel,
                    repeat: false,
                }) if pointer == expected_touch
            ));
            assert!(trackers
                .route_long_press(&gesture_event(
                    GestureEventAction::Cancel,
                    GestureData::Other,
                    None,
                ))
                .is_none());
        }
    }

    #[test]
    fn degraded_end_guards_single_finger_identity_without_breaking_multi_finger_pinch_or_rotation()
    {
        use ohos_arkui_binding::gesture::gesture_data::{
            PanGestureData, PinchGestureData, RotationGestureData,
        };

        let mut trackers = GestureTrackers::default();

        // 1. Single-finger (Touch, Mouse, Finger) Pan Start with pointer_id=Some(10) followed by
        //    (Touch, Mouse, Unknown) End with conflicting pointer_id=Some(0) -> CancelInterrupted.
        let mut finger_start = gesture_input(
            UIInputEvent::Touch,
            UIInputSourceType::Mouse,
            UIInputToolType::Finger,
            100.0,
            100.0,
        );
        finger_start.pointer_count = 1;
        finger_start.pointer_id = Some(10);

        let mut conflicting_end = gesture_input(
            UIInputEvent::Touch,
            UIInputSourceType::Mouse,
            UIInputToolType::Unknown,
            300.0,
            300.0,
        );
        conflicting_end.pointer_count = 1;
        conflicting_end.pointer_id = Some(0);
        conflicting_end.action = UIInputAction::Up;

        trackers
            .route_pan(&gesture_event(
                GestureEventAction::Accept,
                GestureData::Pan(PanGestureData {
                    velocity: 80.0,
                    velocity_x: 80.0,
                    velocity_y: 0.0,
                    offset_x: 50.0,
                    offset_y: 0.0,
                }),
                Some(finger_start),
            ))
            .unwrap();
        let pan_cancel = trackers
            .route_pan(&gesture_event(
                GestureEventAction::End,
                GestureData::Pan(PanGestureData {
                    velocity: 0.0,
                    velocity_x: 0.0,
                    velocity_y: 0.0,
                    offset_x: 0.0,
                    offset_y: 0.0,
                }),
                Some(conflicting_end),
            ))
            .expect("conflicting single-finger pointer_id on End must cancel active pan");
        assert!(matches!(
            pan_cancel,
            GestureEvent::Pan(PanGestureEvent {
                pointer,
                phase: GesturePhase::Cancel,
                delta_x,
                offset_x,
                velocity,
                ..
            }) if pointer == PointerInputData::from(finger_start)
                && delta_x == 0.0
                && (offset_x - 50.0).abs() < 1e-6
                && velocity == 0.0
        ));

        // 2. Multi-finger (Touch, Mouse, Touchpad) Pinch & Rotation Start with pointer_count=2,
        //    pointer_id=Some(0) followed by degraded (Touch, Mouse, Unknown) End where finger 0
        //    lifted first (pointer_count=1, pointer_id=Some(1)) -> still delivers End cleanly!
        let mut two_finger_start = gesture_input(
            UIInputEvent::Touch,
            UIInputSourceType::Mouse,
            UIInputToolType::Touchpad,
            120.0,
            240.0,
        );
        two_finger_start.pointer_count = 2;
        two_finger_start.pointer_id = Some(0);

        let mut remaining_finger_end = gesture_input(
            UIInputEvent::Touch,
            UIInputSourceType::Mouse,
            UIInputToolType::Unknown,
            160.0,
            260.0,
        );
        remaining_finger_end.pointer_count = 1;
        remaining_finger_end.pointer_id = Some(1);
        remaining_finger_end.action = UIInputAction::Up;
        remaining_finger_end.timestamp = 777;

        let mut expected_end_pointer = PointerInputData::from(remaining_finger_end);
        expected_end_pointer.tool_type = UIInputToolType::Touchpad;

        trackers
            .route_pinch(&gesture_event(
                GestureEventAction::Accept,
                GestureData::Pinch(PinchGestureData {
                    scale: 1.2,
                    center_x: 120.0,
                    center_y: 240.0,
                }),
                Some(two_finger_start),
            ))
            .unwrap();
        let pinch_end = trackers
            .route_pinch(&gesture_event(
                GestureEventAction::End,
                GestureData::Pinch(PinchGestureData {
                    scale: 1.5,
                    center_x: 160.0,
                    center_y: 260.0,
                }),
                Some(remaining_finger_end),
            ))
            .expect("multi-finger pinch End with remaining finger id must deliver End");
        assert!(matches!(
            pinch_end,
            GestureEvent::Pinch(PinchGestureEvent {
                pointer,
                phase: GesturePhase::End,
                scale,
                delta_scale,
                ..
            }) if pointer == expected_end_pointer
                && (scale - 1.5).abs() < 1e-5
                && (delta_scale - 0.3).abs() < 1e-5
        ));

        trackers
            .route_rotation(&gesture_event(
                GestureEventAction::Accept,
                GestureData::Rotation(RotationGestureData { angle: 15.0 }),
                Some(two_finger_start),
            ))
            .unwrap();
        let rot_end = trackers
            .route_rotation(&gesture_event(
                GestureEventAction::End,
                GestureData::Rotation(RotationGestureData { angle: 40.0 }),
                Some(remaining_finger_end),
            ))
            .expect("multi-finger rotation End with remaining finger id must deliver End");
        assert!(matches!(
            rot_end,
            GestureEvent::Rotation(RotationGestureEvent {
                pointer,
                phase: GesturePhase::End,
                angle,
                delta_angle,
            }) if pointer == expected_end_pointer
                && (angle - 40.0).abs() < 1e-6
                && (delta_angle - 25.0).abs() < 1e-6
        ));

        // 3. Conflicting known device_id always resolves to CancelInterrupted even for multi-finger.
        let mut active_dev = PointerInputData::from(two_finger_start);
        active_dev.device_id = Some(10);
        let mut end_other_dev = PointerInputData::from(remaining_finger_end);
        end_other_dev.device_id = Some(20);
        assert!(matches!(
            resolve_continuous_end(Some(end_other_dev), Some(active_dev), true),
            ContinuousEndResolution::CancelInterrupted
        ));
    }
}
