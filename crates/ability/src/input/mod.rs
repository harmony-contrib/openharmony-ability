use std::fmt::Debug;

use ohos_arkui_binding::{
    arkui_input_binding::{
        ArkUIInputEvent, UIInputAction, UIInputEvent, UIInputSourceType, UIInputToolType,
    },
    gesture::gesture_data::GestureInputData,
};
use ohos_ime_binding::{Action, Direction, KeyboardStatus};
use ohos_xcomponent_binding::{KeyEventData, MouseEventData, TouchEventData};

#[cfg(feature = "drag")]
pub(crate) mod drag;
mod ime;
pub(crate) mod queue;
#[cfg(feature = "drag")]
pub use drag::{
    DragEntry, DragInputData, DragOperation, DragPhase, DragPreview, DragRecord, DragResponse,
    NativeDrag, NativeDragResult, NativeFileDrag,
};
mod keyboard;
mod text_input;
pub(crate) use ime::*;
pub use keyboard::KeyboardInputDelivery;
#[cfg(feature = "keyboard")]
pub use keyboard::{KeyboardEventData, KeyboardEventResponse};
pub use text_input::*;

#[derive(Clone)]
pub enum InputEvent {
    XComponent(XComponentInputEvent),
    ArkUi(ArkUiInputEvent),
    Ime(ImeEvent),
}

impl Debug for InputEvent {
    fn fmt(&self, f: &mut std::fmt::Formatter<'_>) -> std::fmt::Result {
        match self {
            InputEvent::XComponent(data) => write!(f, "XComponent: {data:?}"),
            InputEvent::ArkUi(data) => write!(f, "ArkUi: {data:?}"),
            InputEvent::Ime(data) => write!(f, "Ime: {data:?}"),
        }
    }
}

/// Raw input delivered by the native XComponent callback APIs.
#[derive(Clone, Debug)]
pub enum XComponentInputEvent {
    Key(KeyEventData),
    Mouse(MouseEventData),
    Hover(bool),
    Touch(TouchEventData),
}

/// Owned ArkUI input and gesture semantics attached to the XComponent node.
#[derive(Clone, Debug, PartialEq)]
pub enum ArkUiInputEvent {
    /// Keyboard focus of the render node, independent of the containing window.
    FocusChanged(bool),
    /// Pointer identity only; the existing XComponent callback delivers the input itself.
    Pointer(PointerInputData),
    #[cfg(feature = "drag")]
    Drag(DragInputData),
    /// One physical transition, including keys consumed by the IME.
    #[cfg(feature = "keyboard")]
    Key(KeyboardEventData),
    Axis(AxisEventData),
    Gesture(GestureEvent),
}

/// Controls which touch representation is delivered to the application.
///
/// Mouse input remains XComponent events, while wheel and touchpad axis input remains an
/// ArkUI event regardless of this setting. Configure delivery before the first render starts.
#[derive(Clone, Copy, Debug, Default, Eq, PartialEq)]
pub enum TouchInputDelivery {
    /// Deliver only raw XComponent touch events.
    #[default]
    RawXComponent,
    /// Deliver only system-recognized ArkUI tap, double-tap, long-press, pan, pinch, rotation, and swipe gestures.
    ArkUiGestures,
    /// Deliver both representations of the same physical touch stream.
    Both,
}

impl TouchInputDelivery {
    pub(crate) fn delivers_raw_touch(self) -> bool {
        matches!(self, Self::RawXComponent | Self::Both)
    }

    pub(crate) fn delivers_arkui_gestures(self) -> bool {
        matches!(self, Self::ArkUiGestures | Self::Both)
    }
}

/// Owned pointer metadata captured while an ArkUI callback's raw input is valid.
#[derive(Clone, Copy, Debug, PartialEq)]
pub struct PointerInputData {
    pub event_type: UIInputEvent,
    pub action: UIInputAction,
    pub source_type: UIInputSourceType,
    pub tool_type: UIInputToolType,
    pub x: f32,
    pub y: f32,
    pub window_x: f32,
    pub window_y: f32,
    pub display_x: f32,
    pub display_y: f32,
    pub timestamp: i64,
    pub pointer_count: u32,
    pub pointer_id: Option<i32>,
    /// Current native mouse button state; absent for non-mouse or unavailable snapshots.
    pub mouse_buttons_pressed: Option<bool>,
    /// Native input device identifier (API 14+); absent for gesture conversions or lower API builds.
    pub device_id: Option<i32>,
    /// Unaccelerated horizontal mouse motion in physical units; populated only for `Mouse` `Move` (API 15+).
    pub mouse_raw_delta_x: Option<f32>,
    /// Unaccelerated vertical mouse motion in physical units; populated only for `Mouse` `Move` (API 15+).
    pub mouse_raw_delta_y: Option<f32>,
    /// Pen pose copied while the native input event is alive.
    pub stylus: Option<StylusInputData>,
}

/// Native pen pose in degrees, with normalized pressure. Missing values stay unknown.
#[derive(Clone, Copy, Debug, PartialEq)]
pub struct StylusInputData {
    pub pressure: f32,
    pub tilt_x: f32,
    pub tilt_y: f32,
    pub rotation: Option<f64>,
}

#[cfg(any(
    test,
    feature = "api-15",
    feature = "keyboard",
    feature = "mouse",
    feature = "stylus"
))]
fn snapshot_pointer_motion(
    event_type: UIInputEvent,
    action: UIInputAction,
    raw_dx: f32,
    raw_dy: f32,
) -> (Option<f32>, Option<f32>) {
    if event_type == UIInputEvent::Mouse
        && action == UIInputAction::Move
        && raw_dx.is_finite()
        && raw_dy.is_finite()
    {
        (Some(raw_dx), Some(raw_dy))
    } else {
        (None, None)
    }
}

impl PointerInputData {
    pub(crate) fn from_arkui_event(event: &ArkUIInputEvent) -> Self {
        let pointer_count = event.pointer_count();
        #[cfg(feature = "mouse")]
        let mouse_buttons_pressed = if event.event_type == UIInputEvent::Mouse {
            let mut buttons = [0; 8];
            match event.mouse_pressed_buttons(&mut buttons) {
                Ok(count) => Some(count > 0),
                Err(error) => {
                    #[cfg(feature = "log")]
                    crate::warn!("Failed to snapshot pressed mouse buttons: {error:?}");
                    #[cfg(not(feature = "log"))]
                    eprintln!("Failed to snapshot pressed mouse buttons: {error:?}");
                    None
                }
            }
        } else {
            None
        };
        #[cfg(not(feature = "mouse"))]
        let mouse_buttons_pressed = None;
        #[cfg(any(
            feature = "api-14",
            feature = "keyboard",
            feature = "mouse",
            feature = "stylus"
        ))]
        let device_id = Some(event.device_id());
        #[cfg(not(any(
            feature = "api-14",
            feature = "keyboard",
            feature = "mouse",
            feature = "stylus"
        )))]
        let device_id = None;
        #[cfg(any(
            feature = "api-15",
            feature = "keyboard",
            feature = "mouse",
            feature = "stylus"
        ))]
        let (mouse_raw_delta_x, mouse_raw_delta_y) =
            if event.event_type == UIInputEvent::Mouse && event.action == UIInputAction::Move {
                snapshot_pointer_motion(
                    event.event_type,
                    event.action,
                    event.mouse_raw_delta_x(),
                    event.mouse_raw_delta_y(),
                )
            } else {
                (None, None)
            };
        #[cfg(not(any(
            feature = "api-15",
            feature = "keyboard",
            feature = "mouse",
            feature = "stylus"
        )))]
        let (mouse_raw_delta_x, mouse_raw_delta_y) = (None, None);
        Self {
            event_type: event.event_type,
            action: event.action,
            source_type: event.source_type,
            tool_type: event.tool_type,
            x: event.pointer_x(),
            y: event.pointer_y(),
            window_x: event.pointer_window_x(),
            window_y: event.pointer_window_y(),
            display_x: event.pointer_display_x(),
            display_y: event.pointer_display_y(),
            timestamp: event.event_time(),
            pointer_count,
            pointer_id: (pointer_count > 0).then(|| event.pointer_id(0)),
            mouse_buttons_pressed,
            device_id,
            mouse_raw_delta_x,
            mouse_raw_delta_y,
            stylus: (event.tool_type == UIInputToolType::Pen && pointer_count > 0).then(|| {
                StylusInputData {
                    pressure: event.pointer_pressure(0),
                    tilt_x: event.pointer_tilt_x(0),
                    tilt_y: event.pointer_tilt_y(0),
                    #[cfg(feature = "stylus")]
                    rotation: event.pointer_roll_angle().ok(),
                    #[cfg(not(feature = "stylus"))]
                    rotation: None,
                }
            }),
        }
    }
}

impl From<GestureInputData> for PointerInputData {
    fn from(event: GestureInputData) -> Self {
        Self {
            event_type: event.event_type,
            action: event.action,
            source_type: event.source_type,
            tool_type: event.tool_type,
            x: event.x,
            y: event.y,
            window_x: event.window_x,
            window_y: event.window_y,
            display_x: event.display_x,
            display_y: event.display_y,
            timestamp: event.timestamp,
            pointer_count: event.pointer_count,
            pointer_id: event.pointer_id,
            mouse_buttons_pressed: None,
            device_id: None,
            mouse_raw_delta_x: None,
            mouse_raw_delta_y: None,
            stylus: None,
        }
    }
}

pub(crate) fn snapshot_axis_pinch_scale(
    has_pinch_axis: Option<bool>,
    raw_scale: f64,
    delta_x: f64,
    delta_y: f64,
    scroll_step: i32,
) -> Option<f64> {
    if !raw_scale.is_finite() || raw_scale <= 0.0 {
        return None;
    }
    let present = match has_pinch_axis {
        Some(has) => has,
        None => raw_scale != 1.0 || (delta_x == 0.0 && delta_y == 0.0 && scroll_step == 0),
    };
    present.then_some(raw_scale)
}

pub(crate) fn snapshot_axis_phase(
    raw_phase: Option<GesturePhase>,
    pointer: &PointerInputData,
    scroll_step: i32,
    pinch_scale: Option<f64>,
) -> Option<GesturePhase> {
    let discrete_mouse_wheel = scroll_step != 0
        || (pinch_scale.is_none()
            && (pointer.tool_type == UIInputToolType::Mouse
                || (pointer.source_type == UIInputSourceType::Mouse
                    && !matches!(
                        pointer.tool_type,
                        UIInputToolType::Touchpad | UIInputToolType::Finger
                    ))));
    if discrete_mouse_wheel {
        None
    } else {
        raw_phase
    }
}

/// Owned mouse-wheel, touchpad, or rotary-axis scroll and pinch data.
///
/// The underlying ArkUI input object is only valid during the native callback, so the framework
/// snapshots its useful values before delivering the event to the application.
#[derive(Clone, Copy, Debug, PartialEq)]
#[non_exhaustive]
pub struct AxisEventData {
    pub pointer: PointerInputData,
    pub delta_x: f64,
    pub delta_y: f64,
    /// Native wheel step. Zero means unavailable or not a discrete wheel.
    pub scroll_step: i32,
    /// Continuous axis lifecycle phase (API 15+); absent on lower APIs or discrete wheels.
    pub phase: Option<GesturePhase>,
    /// Touchpad two-finger pinch scale factor when a pinch axis is present.
    pub pinch_scale: Option<f64>,
}

/// System-recognized gestures emitted according to [`TouchInputDelivery`].
///
/// ArkUI, rather than each rendering framework, owns gesture recognition and threshold handling.
#[derive(Clone, Copy, Debug, PartialEq)]
#[non_exhaustive]
pub enum GestureEvent {
    Tap(TapGestureEvent),
    DoubleTap(TapGestureEvent),
    LongPress(LongPressGestureEvent),
    Pan(PanGestureEvent),
    Pinch(PinchGestureEvent),
    Rotation(RotationGestureEvent),
    Swipe(SwipeGestureEvent),
}

/// System-recognized single or multi-tap with its originating pointer data.
#[derive(Clone, Copy, Debug, PartialEq)]
pub struct TapGestureEvent {
    pub pointer: PointerInputData,
}

/// Lifecycle phase of a continuous system gesture.
#[derive(Clone, Copy, Debug, Eq, PartialEq)]
pub enum GesturePhase {
    Start,
    Update,
    End,
    Cancel,
}

/// Long-press gesture data supplied by ArkUI.
#[derive(Clone, Copy, Debug, PartialEq)]
pub struct LongPressGestureEvent {
    pub pointer: PointerInputData,
    pub phase: GesturePhase,
    pub repeat: bool,
}

/// Two-finger pinch gesture data supplied by ArkUI.
///
/// `scale` is the cumulative scale factor and `delta_scale` is the change since the previous
/// callback (`scale - 1.0` on [`GesturePhase::Start`]). `center_x` and `center_y` are in
/// physical pixels.
#[derive(Clone, Copy, Debug, PartialEq)]
pub struct PinchGestureEvent {
    pub pointer: PointerInputData,
    pub phase: GesturePhase,
    pub scale: f32,
    pub delta_scale: f32,
    pub center_x: f32,
    pub center_y: f32,
}

/// Two-finger rotation gesture data supplied by ArkUI.
///
/// `angle` and `delta_angle` are in degrees, matching ArkUI NDK and [`SwipeGestureEvent`].
#[derive(Clone, Copy, Debug, PartialEq)]
pub struct RotationGestureEvent {
    pub pointer: PointerInputData,
    pub phase: GesturePhase,
    pub angle: f32,
    pub delta_angle: f32,
}

/// Scroll-ready data produced by ArkUI's pan recognizer.
///
/// `offset_*` is the system-provided cumulative displacement. `delta_*` is the displacement
/// since the previous callback, calculated here so downstream frameworks do not need to retain
/// their own XComponent scroll state. Velocity is supplied directly by ArkUI.
#[derive(Clone, Copy, Debug, PartialEq)]
pub struct PanGestureEvent {
    pub pointer: PointerInputData,
    pub phase: GesturePhase,
    pub delta_x: f32,
    pub delta_y: f32,
    pub offset_x: f32,
    pub offset_y: f32,
    pub velocity: f32,
    pub velocity_x: f32,
    pub velocity_y: f32,
}

/// Fast-swipe data supplied by ArkUI for fling or momentum handling.
#[derive(Clone, Copy, Debug, PartialEq)]
pub struct SwipeGestureEvent {
    pub pointer: PointerInputData,
    pub phase: GesturePhase,
    pub angle: f32,
    pub velocity: f32,
}

#[derive(Clone)]
pub enum ImeEvent {
    TextInputEvent(TextInputEventData),
    PreviewTextEvent { text: String, start: i32, end: i32 },
    FinishPreviewEvent,
    BackspaceEvent(i32),
    DeleteForwardEvent(i32),
    MoveCursorEvent(Direction),
    SelectionEvent { start: i32, end: i32 },
    ExtendActionEvent(Action),
    ImeStatusEvent(KeyboardStatus),
    EnterEvent(i32),
}

impl Debug for ImeEvent {
    fn fmt(&self, f: &mut std::fmt::Formatter<'_>) -> std::fmt::Result {
        match self {
            ImeEvent::TextInputEvent(data) => write!(f, "TextInputEvent: {:?}", data),
            ImeEvent::PreviewTextEvent { text, start, end } => {
                write!(f, "PreviewTextEvent: {text:?} ({start}..{end})")
            }
            ImeEvent::FinishPreviewEvent => write!(f, "FinishPreviewEvent"),
            ImeEvent::BackspaceEvent(len) => write!(f, "BackspaceEvent: delete length is {}", len),
            ImeEvent::DeleteForwardEvent(len) => write!(f, "DeleteForwardEvent: {len}"),
            ImeEvent::MoveCursorEvent(direction) => write!(f, "MoveCursorEvent: {direction:?}"),
            ImeEvent::SelectionEvent { start, end } => write!(f, "SelectionEvent: {start}..{end}"),
            ImeEvent::ExtendActionEvent(action) => write!(f, "ExtendActionEvent: {action:?}"),
            ImeEvent::ImeStatusEvent(status) => write!(f, "ImeStatusEvent: {:?}", status),
            ImeEvent::EnterEvent(key) => write!(f, "EnterEvent: {:?}", key),
        }
    }
}

#[cfg(test)]
mod tests {
    use ohos_xcomponent_binding::{MouseAction, MouseButton};

    use super::*;

    #[test]
    fn mouse_event_debug_output_includes_event_data() {
        let event = InputEvent::XComponent(XComponentInputEvent::Mouse(MouseEventData {
            x: 12.5,
            y: 24.0,
            screen_x: 112.5,
            screen_y: 224.0,
            timestamp: 42,
            action: MouseAction::Move,
            button: MouseButton::NoneButton,
        }));

        let output = format!("{event:?}");
        assert!(output.starts_with("XComponent: Mouse(MouseEventData"));
        assert!(output.contains("action: Move"));
        assert!(output.contains("button: NoneButton"));
    }

    #[test]
    fn gesture_event_debug_output_includes_scroll_delta() {
        let event = InputEvent::ArkUi(ArkUiInputEvent::Gesture(GestureEvent::Pan(
            PanGestureEvent {
                pointer: pointer_input(),
                phase: GesturePhase::Update,
                delta_x: 2.0,
                delta_y: -4.0,
                offset_x: 12.0,
                offset_y: 24.0,
                velocity: 6.0,
                velocity_x: 3.0,
                velocity_y: -5.0,
            },
        )));

        let output = format!("{event:?}");
        assert!(output.starts_with("ArkUi: Gesture(Pan(PanGestureEvent"));
        assert!(output.contains("phase: Update"));
        assert!(output.contains("delta_y: -4.0"));
    }

    fn pointer_input() -> PointerInputData {
        PointerInputData {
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
        }
    }

    #[test]
    fn pointer_motion_and_device_metadata_rules() {
        let mut mouse_pointer = pointer_input();
        mouse_pointer.event_type = UIInputEvent::Mouse;
        mouse_pointer.source_type = UIInputSourceType::Mouse;
        mouse_pointer.tool_type = UIInputToolType::Mouse;
        mouse_pointer.device_id = Some(84);
        let (dx, dy) =
            snapshot_pointer_motion(UIInputEvent::Mouse, UIInputAction::Move, 3.25, -5.5);
        mouse_pointer.mouse_raw_delta_x = dx;
        mouse_pointer.mouse_raw_delta_y = dy;
        assert_eq!(mouse_pointer.device_id, Some(84));
        assert_eq!(
            (
                mouse_pointer.mouse_raw_delta_x,
                mouse_pointer.mouse_raw_delta_y
            ),
            (Some(3.25), Some(-5.5))
        );

        assert_eq!(
            snapshot_pointer_motion(UIInputEvent::Mouse, UIInputAction::Down, 3.25, -5.5),
            (None, None)
        );
        assert_eq!(
            snapshot_pointer_motion(UIInputEvent::Mouse, UIInputAction::Up, 3.25, -5.5),
            (None, None)
        );
        assert_eq!(
            snapshot_pointer_motion(UIInputEvent::Touch, UIInputAction::Move, 3.25, -5.5),
            (None, None)
        );
        assert_eq!(
            snapshot_pointer_motion(UIInputEvent::Mouse, UIInputAction::Move, f32::NAN, -5.5),
            (None, None)
        );
        assert_eq!(
            snapshot_pointer_motion(
                UIInputEvent::Mouse,
                UIInputAction::Move,
                3.25,
                f32::INFINITY
            ),
            (None, None)
        );
    }

    #[test]
    fn gesture_input_conversion_clears_device_and_raw_mouse_motion() {
        let pointer = PointerInputData::from(GestureInputData {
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
            timestamp: 99,
            pointer_count: 1,
            pointer_id: Some(1),
        });
        assert_eq!(pointer.device_id, None);
        assert_eq!(pointer.mouse_raw_delta_x, None);
        assert_eq!(pointer.mouse_raw_delta_y, None);
    }

    #[test]
    fn touch_delivery_selects_exact_streams() {
        assert!(TouchInputDelivery::RawXComponent.delivers_raw_touch());
        assert!(!TouchInputDelivery::RawXComponent.delivers_arkui_gestures());
        assert!(!TouchInputDelivery::ArkUiGestures.delivers_raw_touch());
        assert!(TouchInputDelivery::ArkUiGestures.delivers_arkui_gestures());
        assert!(TouchInputDelivery::Both.delivers_raw_touch());
        assert!(TouchInputDelivery::Both.delivers_arkui_gestures());
    }

    #[test]
    fn axis_pinch_scale_snapshot_rules() {
        // Explicit API 22+ axis presence flag takes precedence.
        assert_eq!(
            snapshot_axis_pinch_scale(Some(true), 1.0, 0.0, 12.0, 1),
            Some(1.0)
        );
        assert_eq!(
            snapshot_axis_pinch_scale(Some(true), 1.25, 0.0, 0.0, 0),
            Some(1.25)
        );
        assert_eq!(
            snapshot_axis_pinch_scale(Some(false), 1.25, 0.0, 0.0, 0),
            None
        );
        assert_eq!(
            snapshot_axis_pinch_scale(Some(false), 1.0, 0.0, 0.0, 0),
            None
        );

        // Heuristic fallback when API 22 presence flag is unavailable.
        // Pure scroll with default raw_scale == 1.0 is not reported as pinch.
        assert_eq!(snapshot_axis_pinch_scale(None, 1.0, 0.0, -15.0, 0), None);
        assert_eq!(snapshot_axis_pinch_scale(None, 1.0, 4.0, 0.0, 0), None);
        assert_eq!(snapshot_axis_pinch_scale(None, 1.0, 0.0, 0.0, 1), None);
        // Pure pinch with zero scroll deltas and initial scale == 1.0 or changed scale.
        assert_eq!(snapshot_axis_pinch_scale(None, 1.0, 0.0, 0.0, 0), Some(1.0));
        assert_eq!(
            snapshot_axis_pinch_scale(None, 0.85, 0.0, 0.0, 0),
            Some(0.85)
        );
        assert_eq!(
            snapshot_axis_pinch_scale(None, 1.5, 2.0, -3.0, 0),
            Some(1.5)
        );

        // Non-finite or non-positive scales are always rejected.
        for invalid in [0.0, -0.5, f64::NAN, f64::INFINITY, f64::NEG_INFINITY] {
            assert_eq!(
                snapshot_axis_pinch_scale(Some(true), invalid, 0.0, 0.0, 0),
                None
            );
            assert_eq!(snapshot_axis_pinch_scale(None, invalid, 0.0, 0.0, 0), None);
        }
    }

    #[test]
    fn axis_phase_excludes_discrete_mouse_wheels_and_preserves_touchpad_gestures() {
        let mut mouse_pointer = pointer_input();
        mouse_pointer.source_type = UIInputSourceType::Mouse;
        mouse_pointer.tool_type = UIInputToolType::Mouse;

        let mut mouse_unknown_tool = pointer_input();
        mouse_unknown_tool.source_type = UIInputSourceType::Mouse;
        mouse_unknown_tool.tool_type = UIInputToolType::Unknown;

        let mut mouse_tool_non_mouse_source = pointer_input();
        mouse_tool_non_mouse_source.source_type = UIInputSourceType::TouchScreen;
        mouse_tool_non_mouse_source.tool_type = UIInputToolType::Mouse;

        let mut touchpad_over_mouse_source = pointer_input();
        touchpad_over_mouse_source.source_type = UIInputSourceType::Mouse;
        touchpad_over_mouse_source.tool_type = UIInputToolType::Touchpad;

        let mut finger_over_mouse_source = pointer_input();
        finger_over_mouse_source.source_type = UIInputSourceType::Mouse;
        finger_over_mouse_source.tool_type = UIInputToolType::Finger;

        let touchscreen_finger = pointer_input();

        for phase in [
            GesturePhase::Start,
            GesturePhase::Update,
            GesturePhase::End,
            GesturePhase::Cancel,
        ] {
            // Discrete scroll wheel step always clears phase.
            assert_eq!(
                snapshot_axis_phase(Some(phase), &mouse_pointer, 1, None),
                None
            );
            assert_eq!(
                snapshot_axis_phase(Some(phase), &touchpad_over_mouse_source, -2, None),
                None
            );
            assert_eq!(
                snapshot_axis_phase(Some(phase), &touchscreen_finger, 1, Some(1.2)),
                None
            );
            // Mouse axis without pinch reports no continuous phase even when scroll_step == 0.
            assert_eq!(
                snapshot_axis_phase(Some(phase), &mouse_pointer, 0, None),
                None
            );
            assert_eq!(
                snapshot_axis_phase(Some(phase), &mouse_unknown_tool, 0, None),
                None
            );
            assert_eq!(
                snapshot_axis_phase(Some(phase), &mouse_tool_non_mouse_source, 0, None),
                None
            );
            // OpenHarmony multimodalinput reports touchpad scrolling with source_type=Mouse
            // and tool_type=Touchpad (or Finger); continuous scroll phases must be preserved.
            assert_eq!(
                snapshot_axis_phase(Some(phase), &touchpad_over_mouse_source, 0, None),
                Some(phase)
            );
            assert_eq!(
                snapshot_axis_phase(Some(phase), &finger_over_mouse_source, 0, None),
                Some(phase)
            );
            // Non-mouse continuous scroll and pinch preserve raw phase.
            assert_eq!(
                snapshot_axis_phase(Some(phase), &touchscreen_finger, 0, None),
                Some(phase)
            );
            assert_eq!(
                snapshot_axis_phase(Some(phase), &touchpad_over_mouse_source, 0, Some(1.15)),
                Some(phase)
            );
            assert_eq!(
                snapshot_axis_phase(Some(phase), &mouse_pointer, 0, Some(1.15)),
                Some(phase)
            );
        }
        assert_eq!(
            snapshot_axis_phase(None, &touchpad_over_mouse_source, 0, None),
            None
        );
    }
}
