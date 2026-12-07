use std::fmt::{self, Debug, Formatter};
use std::sync::atomic::{AtomicBool, Ordering};

use crate::{
    AvoidAreaInfo, Configuration, ContentRect, InputEvent, IntervalInfo, SaveLoader, SaveSaver,
    Size,
};

/// Answer slot for the PC/2in1 prepare-to-terminate probe
/// ([`Event::PrepareToTerminate`]).
///
/// A dedicated type (instead of a bare `AtomicBool`) so it can implement
/// `PartialEq` — downstream event enums that embed `&TerminateAnswer` (tao's
/// `Event`) keep deriving `PartialEq`/`Clone`/`Debug` over their variants.
/// Comparison is by current value (two slots are equal iff they agree on
/// prevention state).
#[derive(Debug, Default)]
pub struct TerminateAnswer(AtomicBool);

impl TerminateAnswer {
    /// Creates a slot with termination not prevented.
    pub fn new() -> Self {
        Self(AtomicBool::new(false))
    }

    /// Marks the termination as prevented — the app wants to keep running.
    pub fn prevent(&self) {
        self.0.store(true, Ordering::SeqCst);
    }

    /// Whether prevention was requested. Only meaningful after the synchronous
    /// handler call that received the reference has returned.
    pub fn is_prevented(&self) -> bool {
        self.0.load(Ordering::SeqCst)
    }
}

impl PartialEq for TerminateAnswer {
    fn eq(&self, other: &Self) -> bool {
        self.is_prevented() == other.is_prevented()
    }
}

impl Clone for TerminateAnswer {
    fn clone(&self) -> Self {
        Self(AtomicBool::new(self.is_prevented()))
    }
}

#[derive(Clone)]
/// Lifecycle / window / input event dispatched from the ArkTS bridge into the
/// tao run loop. Variants mirror the OHOS ability/window lifecycle callbacks
/// they alias.
pub enum Event<'a> {
    /// window stage create event
    /// alias onWindowStageCreate
    /// <https://developer.huawei.com/consumer/cn/doc/harmonyos-references-V5/js-apis-app-ability-abilitylifecyclecallback-V5#abilitylifecyclecallbackonwindowstagecreate>
    WindowCreate,
    /// window stage destroy event
    /// alias onWindowStageDestroy
    /// <https://developer.huawei.com/consumer/cn/doc/harmonyos-references-V5/js-apis-app-ability-abilitylifecyclecallback-V5#abilitylifecyclecallbackonwindowstagedestroy>
    ///
    /// `window_id` is the UIAbility instance whose stage is being torn down
    /// (0 = primary). Phase 4 (design.md D5): every instance's destroy
    /// dispatches with its own id so tao routes CloseRequested/Destroyed to
    /// that window instead of the primary.
    WindowDestroy {
        /// UIAbility instance whose stage is being torn down (0 = primary).
        window_id: i64,
    },

    /// Per-frame redraw tick from the XComponent frame callback.
    WindowRedraw(IntervalInfo),
    /// Frame callback from a native XComponent in a Float sub-window.
    SubWindowRedraw {
        window_id: i64,
        interval: IntervalInfo,
    },
    /// window resize event
    /// alias window.on("windowSizeChange")
    /// <https://developer.huawei.com/consumer/cn/doc/harmonyos-references-V5/js-apis-window-V5#onwindowsizechange7>
    ///
    /// `window_id` is the OHOS window this resize originated from (0 = primary
    /// main window; any positive value = a sub-window or a spawned UIAbility
    /// instance -- each instance registers windowSizeChange under its own
    /// abilityWindowId > 0). Populated by the
    /// window_resize lifecycle closure from the `windowId` field ArkTS wraps
    /// into the options (design.md D2/D6). Phase 3: tao's run_loop routes the
    /// event by this id.
    WindowResize {
        /// OHOS window the resize originated from (0 = primary main window,
        /// positive = sub-window or spawned UIAbility instance).
        window_id: i64,
        /// New window size in px.
        size: Size,
    },
    /// window rect change event
    /// alias window.on("windowRectChange")
    /// <https://developer.huawei.com/consumer/cn/doc/harmonyos-references-V5/js-apis-window-V5#onwindowrectchange12>
    ContentRectChange(ContentRect),
    /// window avoid area change event
    /// alias window.on("avoidAreaChange")
    /// <https://developer.huawei.com/consumer/cn/doc/harmonyos-references/arkts-apis-window-window#onavoidareachange9>
    AvoidAreaChange(AvoidAreaInfo),

    /// window configuration changed
    /// alias onWindowConfigurationChanged
    /// <https://developer.huawei.com/consumer/cn/doc/harmonyos-references-V5/js-apis-app-ability-environmentcallback-V5#environmentcallbackonconfigurationupdated>
    ConfigChanged(Configuration),
    /// low memory event
    /// alias onMemoryLevel
    /// it will execute when system memory is low(MEMORY_LEVEL_CRITICAL)
    /// <https://developer.huawei.com/consumer/cn/doc/harmonyos-references-V5/js-apis-app-ability-environmentcallback-V5#environmentcallbackonmemorylevel>
    LowMemory,

    /// WindowStateEventChanged
    /// <https://developer.huawei.com/consumer/cn/doc/harmonyos-references-V5/js-apis-window-V5#onwindowstageevent9>
    /// window show
    /// alias WindowStageEventType.SHOWN
    Start,
    /// window stage focus event
    /// alias WindowStageEventType.ACTIVE
    ///
    /// `window_id` is the UIAbility instance that gained focus (0 = primary).
    /// Phase 4 (design.md D5): focus dispatches per-window — when a spawned
    /// instance gains focus the primary receives the matching `LostFocus`
    /// half of the pair.
    GainedFocus {
        /// UIAbility instance that gained focus (0 = primary).
        window_id: i64,
    },
    /// window stage unfocus event
    /// alias WindowStageEventType.INAVTIVE
    /// `window_id` semantics mirror `GainedFocus`.
    LostFocus {
        /// UIAbility instance that lost focus (0 = primary).
        window_id: i64,
    },
    /// Focus change for a specific OHOS window (0 = main window).
    WindowFocusChanged {
        window_id: i64,
        focused: bool,
    },
    /// window resume
    /// alias WindowStageEventType.RESUMED
    Resume(SaveLoader<'a>),
    /// window pause
    /// alias WindowStageEventType.PAUSED
    Pause,
    /// window stop
    /// alias WindowStageEventType.HIDDEN
    Stop,

    /// ability save state event
    /// alias onAbilitySaveState
    /// <https://developer.huawei.com/consumer/cn/doc/harmonyos-references-V5/js-apis-app-ability-abilitylifecyclecallback-V5#abilitylifecyclecallbackonabilitysavestate12>
    SaveState(SaveSaver<'a>),
    /// ability create event
    /// alias onAbilityCreate
    /// <https://developer.huawei.com/consumer/cn/doc/harmonyos-references-V5/js-apis-app-ability-abilitylifecyclecallback-V5#abilitylifecyclecallbackonabilitycreate>
    Create,
    /// ability destroy event
    /// alias onAbilityDestroy
    /// <https://developer.huawei.com/consumer/cn/doc/harmonyos-references-V5/js-apis-app-ability-abilitylifecyclecallback-V5#abilitylifecyclecallbackonabilitydestroy>
    Destroy,

    /// surface create event
    /// alias onSurfaceCreated for XComponent
    /// We can render EGL/OpenGL in this event
    SurfaceCreate,
    SubWindowSurfaceCreate(i64),
    /// surface destroy event
    /// alias onSurfaceDestroyed for XComponent
    SurfaceDestroy,
    SubWindowSurfaceDestroy(i64),
    SubWindowClosed(i64),
    /// A native editor lifetime changed independently of the rendering surface.
    /// Invalidate cached attachments even when a replacement is also ready.
    TextInputReadyChanged {
        window_id: i64,
        ready: bool,
    },
    /// surface input event
    /// IME
    Input(InputEvent),
    /// Input from a native XComponent in a Float sub-window.
    SubWindowInput {
        window_id: i64,
        event: InputEvent,
    },

    /// keyboard event
    /// alias onKeyboardHeightChange
    /// <https://developer.huawei.com/consumer/cn/doc/harmonyos-references/arkts-apis-window-window#onkeyboardheightchange7>
    KeyboardEvent(i32),

    /// ability new want event (deep link / URL scheme)
    /// alias onNewWant
    /// <https://developer.huawei.com/consumer/cn/doc/harmonyos-references-V5/js-apis-app-ability-uiAbility-V5#uiabilityonnewwant>
    NewWant {
        /// URI carried by the want (deep link / URL scheme target).
        uri: String,
    },

    /// ability prepare-to-terminate event (PC/2in1 pre-close interception,
    /// API 15+) alias UIAbility.onPrepareToTerminateAsync
    /// <https://developer.huawei.com/consumer/cn/doc/harmonyos-references/js-apis-app-ability-uiability#onpreparetoterminateasync15>
    ///
    /// Fired BEFORE any teardown when the user closes the app via the window
    /// close button / taskbar shortcut / tray exit (requires
    /// ohos.permission.PREPARE_APP_TERMINATE). Unlike [`Event::Destroy`] the
    /// termination is still cancellable: the handler records its answer on
    /// `answer` ([`TerminateAnswer::prevent`] = keep running; tauri's
    /// `prevent_exit()` lands there) and the ArkTS caller returns `true` from
    /// `onPrepareToTerminateAsync` to cancel this close. The reference is only
    /// valid for the duration of the synchronous handler call — read it after
    /// `h(...)` returns.
    PrepareToTerminate {
        /// Window that requested termination (`0` for the primary instance).
        window_id: i64,
        /// Answer slot the handler records its prevention decision on.
        answer: &'a TerminateAnswer,
    },

    /// Application-defined user event (tao user wakeups pass through here).
    UserEvent,
}

impl<'a> Event<'a> {
    /// Stable debug name of the event variant (used by tracing bridges).
    pub fn as_str(&self) -> &'static str {
        match self {
            Event::WindowCreate => "WindowCreate",
            Event::WindowDestroy { .. } => "WindowDestroy",
            Event::WindowRedraw(_) => "WindowRedraw",
            Event::SubWindowRedraw { .. } => "SubWindowRedraw",
            Event::WindowResize { .. } => "WindowResize",
            Event::ContentRectChange(_) => "ContentRectChange",
            Event::AvoidAreaChange(_) => "AvoidAreaChange",
            Event::ConfigChanged(_) => "ConfigChanged",
            Event::LowMemory => "LowMemory",
            Event::Start => "Start",
            Event::GainedFocus { .. } => "GainedFocus",
            Event::LostFocus { .. } => "LostFocus",
            Event::WindowFocusChanged { .. } => "WindowFocusChanged",
            Event::Resume(_) => "Resume",
            Event::Pause => "Pause",
            Event::Stop => "Stop",
            Event::SaveState(_) => "SaveState",
            Event::Create => "Create",
            Event::Destroy => "Destroy",
            Event::SurfaceCreate => "SurfaceCreate",
            Event::SubWindowSurfaceCreate(_) => "SubWindowSurfaceCreate",
            Event::SurfaceDestroy => "SurfaceDestroy",
            Event::SubWindowSurfaceDestroy(_) => "SubWindowSurfaceDestroy",
            Event::SubWindowClosed(_) => "SubWindowClosed",
            Event::TextInputReadyChanged { .. } => "TextInputReadyChanged",
            Event::Input(_) => "Input",
            Event::SubWindowInput { .. } => "SubWindowInput",
            Event::UserEvent => "UserEvent",
            Event::KeyboardEvent(_) => "KeyboardEvent",
            Event::NewWant { .. } => "NewWant",
            Event::PrepareToTerminate { .. } => "PrepareToTerminate",
        }
    }
}

impl<'a> Debug for Event<'a> {
    fn fmt(&self, f: &mut Formatter<'_>) -> fmt::Result {
        write!(f, "{}", self.as_str())
    }
}
