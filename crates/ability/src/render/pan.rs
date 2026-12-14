use crate::{
    GesturePhase, LongPressGestureEvent, PanGestureEvent, PinchGestureEvent, PointerInputData,
    RotationGestureEvent,
};

/// Owns the cumulative native Pan offset for one live surface and gesture.
#[derive(Default)]
pub(crate) struct PanTracker {
    previous: Option<PanGestureEvent>,
}

impl PanTracker {
    pub(crate) fn reset(&mut self) {
        self.previous = None;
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

    pub(crate) fn update(
        &mut self,
        phase: GesturePhase,
        pointer: Option<PointerInputData>,
        repeat: bool,
    ) -> Option<LongPressGestureEvent> {
        match phase {
            GesturePhase::Start => {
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
                mouse_buttons_pressed: None,
                device_id: None,
                mouse_raw_delta_x: None,
                mouse_raw_delta_y: None,
                stylus: None,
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
}
