use std::fmt::Debug;

use ohos_arkui_binding::{
    arkui_input_binding::{
        ArkUIInputEvent, UIInputAction, UIInputEvent, UIInputSourceType, UIInputToolType,
    },
    gesture::gesture_data::GestureInputData,
};
use ohos_ime_binding::{Action, Direction, KeyboardStatus};
use ohos_xcomponent_binding::{
    EventSource, KeyEventData, MouseAction, MouseButton, MouseEventData, TouchEvent,
    TouchEventData, TouchPointData, TouchPointTool,
};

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
    Mouse(MouseInputData),
    Hover(bool),
    Touch(TouchInputData),
}

/// Owned ArkUI input and gesture semantics attached to the XComponent node.
#[derive(Clone, Debug, PartialEq)]
pub enum ArkUiInputEvent {
    /// Keyboard focus of the render node, independent of the containing window.
    FocusChanged(bool),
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

/// Owned mouse input combining XComponent delivery with ArkUI pointer metadata.
#[derive(Clone, Copy, Debug, PartialEq)]
pub struct MouseInputData {
    pub x: f32,
    pub y: f32,
    pub window_x: Option<f32>,
    pub window_y: Option<f32>,
    pub screen_x: f32,
    pub screen_y: f32,
    pub timestamp: i64,
    pub action: MouseAction,
    pub button: MouseButton,
    /// Native pointer identifier when reported by ArkUI (used by native drag initiation).
    pub pointer_id: Option<i32>,
    /// Native input device identifier (API 14+ when enabled).
    pub device_id: Option<i32>,
    /// Current native mouse button press state (API 15+ when enabled).
    pub buttons_pressed: Option<bool>,
    /// Unaccelerated horizontal mouse motion in physical units on `MouseAction::Move` (API 15+ when enabled).
    pub raw_delta_x: Option<f32>,
    /// Unaccelerated vertical mouse motion in physical units on `MouseAction::Move` (API 15+ when enabled).
    pub raw_delta_y: Option<f32>,
}

/// Owned touch and stylus input combining XComponent contacts with ArkUI stylus metadata.
#[derive(Clone, Debug)]
pub struct TouchInputData {
    pub source: EventSource,
    pub id: i32,
    pub screen_x: f32,
    pub screen_y: f32,
    pub x: f32,
    pub y: f32,
    pub event_type: TouchEvent,
    pub size: f64,
    pub force: f32,
    pub device_id: i64,
    pub timestamp: i64,
    pub touch_points: Vec<TouchPointData>,
    pub num_points: u32,
    /// Native pen pose captured from ArkUI when a stylus drives this touch event.
    pub stylus: Option<StylusInputData>,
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
    /// Native input device identifier (API 14+); absent for gesture conversions or lower API builds.
    pub device_id: Option<i32>,
}

/// Native pen pose in degrees, with normalized pressure. Missing values stay unknown.
#[derive(Clone, Copy, Debug, PartialEq)]
pub struct StylusInputData {
    pub pressure: f32,
    pub tilt_x: f32,
    pub tilt_y: f32,
    pub rotation: Option<f64>,
}

fn snapshot_mouse_raw_delta(is_move: bool, raw_dx: f32, raw_dy: f32) -> (Option<f32>, Option<f32>) {
    if is_move && raw_dx.is_finite() && raw_dy.is_finite() {
        (Some(raw_dx), Some(raw_dy))
    } else {
        (None, None)
    }
}

/// Classifies ArkUI `(source_type, tool_type)` pairs as physical-mouse input vs touch/touchpad/stylus.
///
/// ArkUI's `UI_INPUT_EVENT_SOURCE_TYPE` has no dedicated `Touchpad` variant: 2-in-1 touchpads
/// report `UIInputSourceType::Mouse` paired with `UIInputToolType::Touchpad` (or `Finger`), while
/// physical mice report `UIInputToolType::Mouse` or `UIInputSourceType::Mouse` with a non-touch
/// tool (such as `Unknown`).
pub(crate) fn is_mouse_source_and_tool(
    source_type: UIInputSourceType,
    tool_type: UIInputToolType,
) -> bool {
    tool_type == UIInputToolType::Mouse
        || (source_type == UIInputSourceType::Mouse
            && !matches!(
                tool_type,
                UIInputToolType::Touchpad | UIInputToolType::Finger | UIInputToolType::Pen
            ))
}

/// Classifies an ArkUI pointer input tuple as mouse/cursor-button input vs touch/touchpad/stylus.
///
/// On 2-in-1 devices, 1-finger touchpad cursor clicks and click-drags are already delivered as
/// `XComponentInputEvent::Mouse` and arrive in ArkUI callbacks with
/// `event_type == UIInputEvent::Mouse` (even when `tool_type == UIInputToolType::Touchpad`),
/// whereas 2-finger touchpad pan/pinch/rotation/swipe gestures arrive as `UIInputEvent::Axis`
/// and touchscreen/stylus contacts arrive as `UIInputEvent::Touch`.
pub(crate) fn is_mouse_input(
    event_type: UIInputEvent,
    source_type: UIInputSourceType,
    tool_type: UIInputToolType,
) -> bool {
    event_type == UIInputEvent::Mouse || is_mouse_source_and_tool(source_type, tool_type)
}

#[derive(Clone, Copy, Debug, Eq, PartialEq)]
pub(crate) struct ArkUiTouchMeta {
    pub(crate) event_type: UIInputEvent,
    pub(crate) source_type: UIInputSourceType,
    pub(crate) tool_type: UIInputToolType,
    pub(crate) device_id: Option<i32>,
}

impl ArkUiTouchMeta {
    pub(crate) fn from_arkui_event(event: &ArkUIInputEvent) -> Self {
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
        Self {
            event_type: event.event_type,
            source_type: event.source_type,
            tool_type: event.tool_type,
            device_id,
        }
    }

    pub(crate) fn is_mouse(self) -> bool {
        is_mouse_input(self.event_type, self.source_type, self.tool_type)
    }

    pub(crate) fn is_degraded_mouse_source_unknown_tool(self) -> bool {
        self.event_type != UIInputEvent::Mouse
            && self.source_type == UIInputSourceType::Mouse
            && self.tool_type == UIInputToolType::Unknown
    }
}

#[derive(Clone, Copy, Debug)]
pub(crate) struct ArkUiMouseMeta {
    pub(crate) timestamp: i64,
    pub(crate) window_x: Option<f32>,
    pub(crate) window_y: Option<f32>,
    pub(crate) screen_x: Option<f32>,
    pub(crate) screen_y: Option<f32>,
    pub(crate) pointer_id: Option<i32>,
    pub(crate) device_id: Option<i32>,
    pub(crate) buttons_pressed: Option<bool>,
    pub(crate) raw_delta_x: Option<f32>,
    pub(crate) raw_delta_y: Option<f32>,
}

impl ArkUiMouseMeta {
    pub(crate) fn from_arkui_event(
        event: &ArkUIInputEvent,
        screen_origin: Option<(f32, f32)>,
    ) -> Self {
        let pointer_count = event.pointer_count();
        let window_x = event.pointer_window_x();
        let window_y = event.pointer_window_y();
        let (display_x, display_y) = screen_origin.map_or_else(
            || (event.pointer_display_x(), event.pointer_display_y()),
            |(ox, oy)| (ox + event.pointer_x(), oy + event.pointer_y()),
        );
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
        let buttons_pressed = if event.event_type == UIInputEvent::Mouse {
            let mut buttons = [0; 8];
            match event.mouse_pressed_buttons(&mut buttons) {
                Ok(count) => Some(count > 0),
                Err(error) => {
                    crate::warn!("Failed to snapshot pressed mouse buttons: {error:?}");
                    None
                }
            }
        } else {
            None
        };
        #[cfg(not(any(
            feature = "api-15",
            feature = "keyboard",
            feature = "mouse",
            feature = "stylus"
        )))]
        let buttons_pressed = None;
        let is_mouse_move =
            event.event_type == UIInputEvent::Mouse && event.action == UIInputAction::Move;
        #[cfg(any(
            feature = "api-15",
            feature = "keyboard",
            feature = "mouse",
            feature = "stylus"
        ))]
        let raw_delta =
            is_mouse_move.then(|| (event.mouse_raw_delta_x(), event.mouse_raw_delta_y()));
        #[cfg(not(any(
            feature = "api-15",
            feature = "keyboard",
            feature = "mouse",
            feature = "stylus"
        )))]
        let raw_delta: Option<(f32, f32)> = None;
        let (raw_delta_x, raw_delta_y) = raw_delta.map_or((None, None), |(dx, dy)| {
            snapshot_mouse_raw_delta(is_mouse_move, dx, dy)
        });
        Self {
            timestamp: event.event_time(),
            window_x: window_x.is_finite().then_some(window_x),
            window_y: window_y.is_finite().then_some(window_y),
            screen_x: display_x.is_finite().then_some(display_x),
            screen_y: display_y.is_finite().then_some(display_y),
            pointer_id: (pointer_count > 0).then(|| event.pointer_id(0)),
            device_id,
            buttons_pressed,
            raw_delta_x,
            raw_delta_y,
        }
    }
}

fn resolve_stylus_input(
    xc_point: Option<&TouchPointData>,
    fallback_force: f32,
    arkui_sample: Option<(f32, f32, f32)>,
    rotation: Option<f64>,
) -> StylusInputData {
    let pressure = arkui_sample
        .map(|(pressure, _, _)| pressure)
        .filter(|pressure| pressure.is_finite())
        .or_else(|| {
            xc_point
                .map(|point| point.force)
                .filter(|force| force.is_finite())
        })
        .unwrap_or(fallback_force);
    let (tilt_x, tilt_y) = xc_point
        .and_then(|point| point.tilt_x.zip(point.tilt_y))
        .filter(|(x, y)| x.is_finite() && y.is_finite())
        .or_else(|| {
            arkui_sample
                .map(|(_, tilt_x, tilt_y)| (tilt_x, tilt_y))
                .filter(|(x, y)| x.is_finite() && y.is_finite())
        })
        .unwrap_or((f32::NAN, f32::NAN));
    StylusInputData {
        pressure,
        tilt_x,
        tilt_y,
        rotation,
    }
}

impl MouseInputData {
    pub(crate) fn from_xcomponent(
        data: MouseEventData,
        screen_origin: Option<(f32, f32)>,
        known_device_id: Option<i32>,
    ) -> Self {
        let (screen_x, screen_y) = screen_origin
            .map_or((data.screen_x, data.screen_y), |(ox, oy)| {
                (ox + data.x, oy + data.y)
            });
        Self {
            x: data.x,
            y: data.y,
            window_x: None,
            window_y: None,
            screen_x,
            screen_y,
            timestamp: data.timestamp,
            action: data.action,
            button: data.button,
            pointer_id: None,
            device_id: known_device_id,
            buttons_pressed: None,
            raw_delta_x: None,
            raw_delta_y: None,
        }
    }

    pub(crate) fn apply_arkui_meta(&mut self, meta: ArkUiMouseMeta) {
        self.window_x = meta.window_x;
        self.window_y = meta.window_y;
        if let (Some(screen_x), Some(screen_y)) = (meta.screen_x, meta.screen_y) {
            self.screen_x = screen_x;
            self.screen_y = screen_y;
        }
        if meta.pointer_id.is_some() {
            self.pointer_id = meta.pointer_id;
        }
        if meta.device_id.is_some() {
            self.device_id = meta.device_id;
        }
        self.buttons_pressed = meta.buttons_pressed;
        if self.action == MouseAction::Move {
            self.raw_delta_x = meta.raw_delta_x;
            self.raw_delta_y = meta.raw_delta_y;
        } else {
            self.raw_delta_x = None;
            self.raw_delta_y = None;
        }
    }
}

impl TouchInputData {
    pub(crate) fn from_xcomponent(data: TouchEventData, screen_origin: Option<(f32, f32)>) -> Self {
        let (screen_x, screen_y, touch_points) = match screen_origin {
            Some((ox, oy)) => {
                let mut touch_points = data.touch_points;
                for point in &mut touch_points {
                    point.screen_x = ox + point.x;
                    point.screen_y = oy + point.y;
                }
                (ox + data.x, oy + data.y, touch_points)
            }
            None => (data.screen_x, data.screen_y, data.touch_points),
        };
        Self {
            source: data.source,
            id: data.id,
            screen_x,
            screen_y,
            x: data.x,
            y: data.y,
            event_type: data.event_type,
            size: data.size,
            force: data.force,
            device_id: data.device_id,
            timestamp: data.timestamp,
            touch_points,
            num_points: data.num_points,
            stylus: None,
        }
    }

    pub(crate) fn apply_arkui_touch(&mut self, event: &ArkUIInputEvent) {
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

        let matched_stylus = (event.tool_type == UIInputToolType::Pen).then(|| {
            let arkui_sample = (0..event.pointer_count())
                .find(|&idx| event.pointer_id(idx) == self.id)
                .map(|idx| {
                    (
                        event.pointer_pressure(idx),
                        event.pointer_tilt_x(idx),
                        event.pointer_tilt_y(idx),
                    )
                });
            let xc_point = self.touch_points.iter().find(|point| point.id == self.id);
            #[cfg(feature = "stylus")]
            let rotation = event.pointer_roll_angle().ok();
            #[cfg(not(feature = "stylus"))]
            let rotation = None;
            resolve_stylus_input(xc_point, self.force, arkui_sample, rotation)
        });

        self.apply_touch_enrichment(device_id, event.tool_type, matched_stylus);
    }

    pub(crate) fn apply_touch_enrichment(
        &mut self,
        device_id: Option<i32>,
        tool_type: UIInputToolType,
        matched_stylus: Option<StylusInputData>,
    ) {
        if let Some(id) = device_id {
            self.device_id = i64::from(id);
        }
        if tool_type == UIInputToolType::Pen {
            for point in &mut self.touch_points {
                if point.event_tool_type == TouchPointTool::Unknown && point.id == self.id {
                    point.event_tool_type = TouchPointTool::Pen;
                }
            }
            self.stylus = matched_stylus;
        } else {
            self.stylus = None;
        }
    }
}

impl PointerInputData {
    /// Returns `true` when this pointer represents physical-mouse or cursor-button input
    /// rather than a touchscreen, stylus, or multi-finger touchpad gesture.
    ///
    /// Classification checks ArkUI metadata in priority order:
    /// 1. [`UIInputEvent::Mouse`] always returns `true` (including single-finger clickpad
    ///    clicks and drags).
    /// 2. [`UIInputToolType::Mouse`] returns `true` regardless of event or source type.
    /// 3. [`UIInputSourceType::Mouse`] returns `true` unless `tool_type` is
    ///    [`UIInputToolType::Touchpad`], [`UIInputToolType::Finger`], or
    ///    [`UIInputToolType::Pen`] (including [`UIInputToolType::Unknown`]; 2-in-1 touchpad
    ///    gestures reporting [`UIInputSourceType::Mouse`] with [`UIInputToolType::Touchpad`]
    ///    or [`UIInputToolType::Finger`] on [`UIInputEvent::Axis`] return `false`).
    /// 4. All other combinations return `false`.
    #[must_use]
    pub fn is_mouse_pointer(&self) -> bool {
        is_mouse_input(self.event_type, self.source_type, self.tool_type)
    }

    pub(crate) fn from_arkui_event(event: &ArkUIInputEvent) -> Self {
        let pointer_count = event.pointer_count();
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
            device_id,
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
            device_id: None,
        }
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
    use super::*;

    #[test]
    fn mouse_event_debug_output_includes_event_data() {
        let event = InputEvent::XComponent(XComponentInputEvent::Mouse(MouseInputData {
            x: 12.5,
            y: 24.0,
            window_x: Some(12.5),
            window_y: Some(24.0),
            screen_x: 112.5,
            screen_y: 224.0,
            timestamp: 42,
            action: MouseAction::Move,
            button: MouseButton::NoneButton,
            pointer_id: Some(0),
            device_id: Some(7),
            buttons_pressed: Some(false),
            raw_delta_x: Some(1.0),
            raw_delta_y: Some(-2.0),
        }));

        let output = format!("{event:?}");
        assert!(output.starts_with("XComponent: Mouse(MouseInputData"));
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
            device_id: None,
        }
    }

    #[test]
    fn mouse_raw_delta_and_metadata_enrichment_rules() {
        assert_eq!(
            snapshot_mouse_raw_delta(true, 3.25, -5.5),
            (Some(3.25), Some(-5.5))
        );
        assert_eq!(snapshot_mouse_raw_delta(false, 3.25, -5.5), (None, None));
        assert_eq!(snapshot_mouse_raw_delta(true, f32::NAN, -5.5), (None, None));
        assert_eq!(
            snapshot_mouse_raw_delta(true, 3.25, f32::INFINITY),
            (None, None)
        );

        let mut mouse = MouseInputData::from_xcomponent(
            MouseEventData {
                x: 10.0,
                y: 20.0,
                screen_x: 10.0,
                screen_y: 20.0,
                timestamp: 100,
                action: MouseAction::Move,
                button: MouseButton::NoneButton,
            },
            Some((100.0, 200.0)),
            Some(42),
        );
        assert_eq!((mouse.screen_x, mouse.screen_y), (110.0, 220.0));
        assert_eq!(mouse.device_id, Some(42));

        mouse.apply_arkui_meta(ArkUiMouseMeta {
            timestamp: 100,
            window_x: Some(15.0),
            window_y: Some(25.0),
            screen_x: Some(115.0),
            screen_y: Some(225.0),
            pointer_id: Some(0),
            device_id: Some(84),
            buttons_pressed: Some(true),
            raw_delta_x: Some(3.25),
            raw_delta_y: Some(-5.5),
        });
        assert_eq!(mouse.window_x, Some(15.0));
        assert_eq!(mouse.window_y, Some(25.0));
        assert_eq!((mouse.screen_x, mouse.screen_y), (115.0, 225.0));
        assert_eq!(mouse.pointer_id, Some(0));
        assert_eq!(mouse.device_id, Some(84));
        assert_eq!(mouse.buttons_pressed, Some(true));
        assert_eq!(
            (mouse.raw_delta_x, mouse.raw_delta_y),
            (Some(3.25), Some(-5.5))
        );

        let mut press = MouseInputData::from_xcomponent(
            MouseEventData {
                x: 10.0,
                y: 20.0,
                screen_x: 10.0,
                screen_y: 20.0,
                timestamp: 101,
                action: MouseAction::Press,
                button: MouseButton::LeftButton,
            },
            None,
            None,
        );
        press.apply_arkui_meta(ArkUiMouseMeta {
            timestamp: 101,
            window_x: Some(10.0),
            window_y: Some(20.0),
            screen_x: Some(10.0),
            screen_y: Some(20.0),
            pointer_id: Some(0),
            device_id: Some(84),
            buttons_pressed: Some(true),
            raw_delta_x: Some(1.0),
            raw_delta_y: Some(2.0),
        });
        assert_eq!((press.raw_delta_x, press.raw_delta_y), (None, None));
    }

    #[test]
    fn touch_metadata_enrichment_upgrades_unknown_pen_contact() {
        let mut touch = TouchInputData::from_xcomponent(
            TouchEventData {
                source: EventSource::Touchscreen,
                id: 3,
                x: 12.0,
                y: 34.0,
                screen_x: 12.0,
                screen_y: 34.0,
                event_type: TouchEvent::Down,
                device_id: 1,
                timestamp: 55,
                touch_points: vec![
                    TouchPointData {
                        id: 2,
                        x: 5.0,
                        y: 6.0,
                        event_tool_type: TouchPointTool::Finger,
                        ..Default::default()
                    },
                    TouchPointData {
                        id: 3,
                        x: 12.0,
                        y: 34.0,
                        event_tool_type: TouchPointTool::Unknown,
                        ..Default::default()
                    },
                ],
                num_points: 2,
                ..Default::default()
            },
            Some((50.0, 60.0)),
        );
        assert_eq!((touch.screen_x, touch.screen_y), (62.0, 94.0));
        assert_eq!(
            (
                touch.touch_points[0].screen_x,
                touch.touch_points[0].screen_y
            ),
            (55.0, 66.0)
        );
        let stylus = StylusInputData {
            pressure: 0.5,
            tilt_x: 10.0,
            tilt_y: -15.0,
            rotation: Some(30.0),
        };
        touch.apply_touch_enrichment(Some(99), UIInputToolType::Pen, Some(stylus));
        assert_eq!(touch.device_id, 99);
        assert_eq!(touch.stylus, Some(stylus));
        assert_eq!(
            touch.touch_points[0].event_tool_type,
            TouchPointTool::Finger
        );
        assert_eq!(touch.touch_points[1].event_tool_type, TouchPointTool::Pen);
    }

    #[test]
    fn touch_enrichment_does_not_upgrade_unrelated_single_contact_when_pen_lifts() {
        let mut touch = TouchInputData::from_xcomponent(
            TouchEventData {
                source: EventSource::Touchscreen,
                id: 3,
                event_type: TouchEvent::Up,
                force: 0.25,
                device_id: 1,
                timestamp: 88,
                touch_points: vec![TouchPointData {
                    id: 1,
                    event_tool_type: TouchPointTool::Unknown,
                    ..Default::default()
                }],
                num_points: 1,
                ..Default::default()
            },
            None,
        );
        let stylus = resolve_stylus_input(None, touch.force, None, Some(15.0));
        touch.apply_touch_enrichment(Some(77), UIInputToolType::Pen, Some(stylus));
        assert_eq!(touch.device_id, 77);
        assert_eq!(
            touch.touch_points[0].event_tool_type,
            TouchPointTool::Unknown
        );
        let pen = touch.stylus.expect("stylus metadata attached");
        assert_eq!(pen.pressure, 0.25);
        assert!(pen.tilt_x.is_nan());
        assert!(pen.tilt_y.is_nan());
        assert_eq!(pen.rotation, Some(15.0));
    }

    #[test]
    fn stylus_resolution_prefers_triggering_contact_samples() {
        let point_with_tilt = TouchPointData {
            id: 3,
            force: 0.4,
            tilt_x: Some(12.0),
            tilt_y: Some(-6.0),
            ..Default::default()
        };
        let from_xc_tilt = resolve_stylus_input(
            Some(&point_with_tilt),
            0.1,
            Some((0.75, 1.0, 2.0)),
            Some(45.0),
        );
        assert_eq!(from_xc_tilt.pressure, 0.75);
        assert_eq!(from_xc_tilt.tilt_x, 12.0);
        assert_eq!(from_xc_tilt.tilt_y, -6.0);
        assert_eq!(from_xc_tilt.rotation, Some(45.0));

        let point_without_tilt = TouchPointData {
            id: 3,
            force: 0.6,
            ..Default::default()
        };
        let from_arkui_tilt = resolve_stylus_input(
            Some(&point_without_tilt),
            0.1,
            Some((f32::NAN, 8.0, -9.0)),
            None,
        );
        assert_eq!(from_arkui_tilt.pressure, 0.6);
        assert_eq!(from_arkui_tilt.tilt_x, 8.0);
        assert_eq!(from_arkui_tilt.tilt_y, -9.0);
        assert_eq!(from_arkui_tilt.rotation, None);
    }

    #[test]
    fn gesture_input_conversion_clears_device_id() {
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
    fn mouse_source_and_tool_classification_preserves_2in1_touchpad_and_pen() {
        let cases = [
            // Physical mouse and non-touch mouse-source tools -> true.
            (UIInputSourceType::Mouse, UIInputToolType::Mouse, true),
            (UIInputSourceType::Mouse, UIInputToolType::Unknown, true),
            (UIInputSourceType::Mouse, UIInputToolType::Joystick, true),
            (UIInputSourceType::TouchScreen, UIInputToolType::Mouse, true),
            (UIInputSourceType::Unknown, UIInputToolType::Mouse, true),
            // 2-in-1 touchpad gestures report Mouse source with Touchpad or Finger tool -> false.
            (UIInputSourceType::Mouse, UIInputToolType::Touchpad, false),
            (UIInputSourceType::Mouse, UIInputToolType::Finger, false),
            // Stylus/pen on any source -> false.
            (UIInputSourceType::Mouse, UIInputToolType::Pen, false),
            (UIInputSourceType::TouchScreen, UIInputToolType::Pen, false),
            (UIInputSourceType::Unknown, UIInputToolType::Pen, false),
            // Touchscreen and unknown non-mouse tools -> false.
            (
                UIInputSourceType::TouchScreen,
                UIInputToolType::Finger,
                false,
            ),
            (
                UIInputSourceType::TouchScreen,
                UIInputToolType::Touchpad,
                false,
            ),
            (
                UIInputSourceType::TouchScreen,
                UIInputToolType::Unknown,
                false,
            ),
            (
                UIInputSourceType::TouchScreen,
                UIInputToolType::Joystick,
                false,
            ),
            (UIInputSourceType::Unknown, UIInputToolType::Finger, false),
            (UIInputSourceType::Unknown, UIInputToolType::Touchpad, false),
            (UIInputSourceType::Unknown, UIInputToolType::Unknown, false),
            (UIInputSourceType::Unknown, UIInputToolType::Joystick, false),
        ];

        for (source_type, tool_type, expected) in cases {
            assert_eq!(
                is_mouse_source_and_tool(source_type, tool_type),
                expected,
                "source={source_type:?}, tool={tool_type:?}"
            );
            for event_type in [UIInputEvent::Touch, UIInputEvent::Axis] {
                assert_eq!(
                    is_mouse_input(event_type, source_type, tool_type),
                    expected,
                    "is_mouse_input mismatch for event={event_type:?}, source={source_type:?}, tool={tool_type:?}"
                );
                let mut pointer = pointer_input();
                pointer.event_type = event_type;
                pointer.source_type = source_type;
                pointer.tool_type = tool_type;
                assert_eq!(
                    pointer.is_mouse_pointer(),
                    expected,
                    "PointerInputData::is_mouse_pointer mismatch for event={event_type:?}, source={source_type:?}, tool={tool_type:?}"
                );
            }
        }

        // Mouse-event cursor clicks/drags (including 1-finger touchpad clickpad press/drag)
        // are already delivered as XComponentInputEvent::Mouse and must always classify as mouse.
        for tool_type in [
            UIInputToolType::Mouse,
            UIInputToolType::Unknown,
            UIInputToolType::Touchpad,
            UIInputToolType::Finger,
        ] {
            assert!(
                is_mouse_input(UIInputEvent::Mouse, UIInputSourceType::Mouse, tool_type),
                "is_mouse_input must classify UIInputEvent::Mouse as mouse for tool={tool_type:?}"
            );
            let mut pointer = pointer_input();
            pointer.event_type = UIInputEvent::Mouse;
            pointer.source_type = UIInputSourceType::Mouse;
            pointer.tool_type = tool_type;
            assert!(
                pointer.is_mouse_pointer(),
                "UIInputEvent::Mouse must classify as mouse pointer for tool={tool_type:?}"
            );
        }

        #[cfg(feature = "api-22")]
        {
            for (source_type, tool_type, expected) in [
                (UIInputSourceType::Key, UIInputToolType::Mouse, true),
                (UIInputSourceType::Joystick, UIInputToolType::Mouse, true),
                (UIInputSourceType::Key, UIInputToolType::Unknown, false),
                (
                    UIInputSourceType::Joystick,
                    UIInputToolType::Joystick,
                    false,
                ),
            ] {
                assert_eq!(
                    is_mouse_source_and_tool(source_type, tool_type),
                    expected,
                    "api-22 source={source_type:?}, tool={tool_type:?}"
                );
                let mut pointer = pointer_input();
                pointer.event_type = UIInputEvent::Axis;
                pointer.source_type = source_type;
                pointer.tool_type = tool_type;
                assert_eq!(
                    pointer.is_mouse_pointer(),
                    expected,
                    "api-22 PointerInputData::is_mouse_pointer mismatch for source={source_type:?}, tool={tool_type:?}"
                );
            }
        }
    }

    #[test]
    fn pointer_is_mouse_pointer_handles_axis_and_unknown_events() {
        let mut mouse_wheel = pointer_input();
        mouse_wheel.event_type = UIInputEvent::Axis;
        mouse_wheel.source_type = UIInputSourceType::Mouse;
        mouse_wheel.tool_type = UIInputToolType::Mouse;
        assert!(mouse_wheel.is_mouse_pointer());

        let mut touchpad_scroll = mouse_wheel;
        touchpad_scroll.tool_type = UIInputToolType::Touchpad;
        assert!(!touchpad_scroll.is_mouse_pointer());

        let mut touchpad_finger_scroll = mouse_wheel;
        touchpad_finger_scroll.tool_type = UIInputToolType::Finger;
        assert!(!touchpad_finger_scroll.is_mouse_pointer());

        let mut pen_axis = mouse_wheel;
        pen_axis.tool_type = UIInputToolType::Pen;
        assert!(!pen_axis.is_mouse_pointer());

        let mut unknown_event_mouse = pointer_input();
        unknown_event_mouse.event_type = UIInputEvent::Unknown;
        unknown_event_mouse.source_type = UIInputSourceType::Mouse;
        unknown_event_mouse.tool_type = UIInputToolType::Unknown;
        assert!(unknown_event_mouse.is_mouse_pointer());

        let mut unknown_event_touch = pointer_input();
        unknown_event_touch.event_type = UIInputEvent::Unknown;
        unknown_event_touch.source_type = UIInputSourceType::TouchScreen;
        unknown_event_touch.tool_type = UIInputToolType::Finger;
        assert!(!unknown_event_touch.is_mouse_pointer());
    }
}
