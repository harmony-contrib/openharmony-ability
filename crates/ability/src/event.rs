use std::fmt::{self, Debug, Formatter};
use std::sync::atomic::{AtomicBool, Ordering};

use crate::{
    AvoidAreaInfo, Configuration, ContentRect, InputEvent, IntervalInfo, SaveLoader, SaveSaver,
    Size,
};

/// Answer slot for the PC/2in1 prepare-to-terminate probe
/// ([`Event::PrepareToTerminate`]).
///
/// Wraps `AtomicBool` with value-based `PartialEq` / `Clone` so downstream
/// event enums embedding `&TerminateAnswer` keep their derives.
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

    /// Whether prevention was requested during the synchronous handler call.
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
pub enum Event<'a> {
    /// window stage create event
    /// alias onWindowStageCreate
    /// <https://developer.huawei.com/consumer/cn/doc/harmonyos-references-V5/js-apis-app-ability-abilitylifecyclecallback-V5#abilitylifecyclecallbackonwindowstagecreate>
    WindowCreate,
    /// window stage destroy event
    /// alias onWindowStageDestroy
    /// <https://developer.huawei.com/consumer/cn/doc/harmonyos-references-V5/js-apis-app-ability-abilitylifecyclecallback-V5#abilitylifecyclecallbackonwindowstagedestroy>
    WindowDestroy {
        /// Window stage being torn down (`0` = primary Ability window).
        window_id: i64,
    },

    WindowRedraw(IntervalInfo),
    /// Frame callback from a native XComponent in a Float sub-window.
    SubWindowRedraw {
        window_id: i64,
        interval: IntervalInfo,
    },
    /// window resize event
    /// alias window.on("windowSizeChange")
    /// https://developer.huawei.com/consumer/cn/doc/harmonyos-references-V5/js-apis-window-V5#onwindowsizechange7
    ///
    /// `window_id` is the OHOS window this resize originated from (0 = main,
    /// \>0 = Float sub-window). Populated by the window_resize lifecycle closure
    /// from the `windowId` field ArkTS wraps into the options (design.md D2/D6).
    /// Phase 3: tao's run_loop routes the event by this id.
    WindowResize {
        window_id: i64,
        size: Size,
    },
    /// window rect change event
    /// alias window.on("windowRectChange")
    /// https://developer.huawei.com/consumer/cn/doc/harmonyos-references-V5/js-apis-window-V5#onwindowrectchange12
    ContentRectChange(ContentRect),
    /// window avoid area change event
    /// alias window.on("avoidAreaChange")
    /// https://developer.huawei.com/consumer/cn/doc/harmonyos-references/arkts-apis-window-window#onavoidareachange9
    AvoidAreaChange(AvoidAreaInfo),

    /// window configuration changed
    /// alias onWindowConfigurationChanged
    /// https://developer.huawei.com/consumer/cn/doc/harmonyos-references-V5/js-apis-app-ability-environmentcallback-V5#environmentcallbackonconfigurationupdated
    ConfigChanged(Configuration),
    /// low memory event
    /// alias onMemoryLevel
    /// it will execute when system memory is low(MEMORY_LEVEL_CRITICAL)
    /// https://developer.huawei.com/consumer/cn/doc/harmonyos-references-V5/js-apis-app-ability-environmentcallback-V5#environmentcallbackonmemorylevel
    LowMemory,

    /// WindowStateEventChanged
    /// https://developer.huawei.com/consumer/cn/doc/harmonyos-references-V5/js-apis-window-V5#onwindowstageevent9
    /// window show
    /// alias WindowStageEventType.SHOWN
    Start,
    /// window stage focus event
    /// alias WindowStageEventType.ACTIVE
    GainedFocus {
        /// Originating window id (`0` = primary Ability window).
        window_id: i64,
    },
    /// window stage unfocus event
    /// alias WindowStageEventType.INAVTIVE
    LostFocus {
        /// Originating window id (`0` = primary Ability window).
        window_id: i64,
    },
    /// Focus change for a specific OHOS window (0 = main window).
    WindowFocusChanged {
        window_id: i64,
        focused: bool,
    },
    /// Close requested for an OHOS window (`0` = primary Ability window,
    /// `> 0` = sub-window or independent `NativeWindowAbility` window).
    WindowCloseRequested {
        window_id: i64,
    },
    /// System window status change (`WindowStatusType`: `1` = FULL_SCREEN,
    /// `2` = MAXIMIZE, `3` = MINIMIZE, `4` = FLOATING, `5` = SPLIT_SCREEN).
    WindowStatusChanged {
        window_id: i64,
        status: i32,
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
    /// https://developer.huawei.com/consumer/cn/doc/harmonyos-references-V5/js-apis-app-ability-abilitylifecyclecallback-V5#abilitylifecyclecallbackonabilitysavestate12
    SaveState(SaveSaver<'a>),
    /// ability create event
    /// alias onAbilityCreate
    /// https://developer.huawei.com/consumer/cn/doc/harmonyos-references-V5/js-apis-app-ability-abilitylifecyclecallback-V5#abilitylifecyclecallbackonabilitycreate
    Create,
    /// ability destroy event
    /// alias onAbilityDestroy
    /// https://developer.huawei.com/consumer/cn/doc/harmonyos-references-V5/js-apis-app-ability-abilitylifecyclecallback-V5#abilitylifecyclecallbackonabilitydestroy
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
    SubWindowInput {
        window_id: i64,
        event: InputEvent,
    },

    /// keyboard event
    /// alias onKeyboardHeightChange
    /// https://developer.huawei.com/consumer/cn/doc/harmonyos-references/arkts-apis-window-window#onkeyboardheightchange7
    KeyboardEvent(i32),

    /// ability new want event (deep link / URL scheme)
    /// alias onNewWant
    /// <https://developer.huawei.com/consumer/cn/doc/harmonyos-references-V5/js-apis-app-ability-uiAbility-V5#uiabilityonnewwant>
    NewWant {
        uri: String,
    },

    /// Ability prepare-to-terminate event (2in1/tablet Ability pre-termination
    /// interception when the host declares `ohos.permission.PREPARE_APP_TERMINATE`;
    /// API 12–14 `UIAbility.onPrepareToTerminate`, API 15+ `onPrepareToTerminateAsync`).
    /// Note: API 15+ title-bar close-button clicks route through per-window
    /// `windowWillClose` -> [`Event::WindowCloseRequested`] instead.
    /// <https://developer.huawei.com/consumer/cn/doc/harmonyos-references/js-apis-app-ability-uiability#onpreparetoterminateasync15>
    PrepareToTerminate {
        /// Answer slot on which the synchronous handler records prevention.
        answer: &'a TerminateAnswer,
    },

    UserEvent,
}

impl<'a> Event<'a> {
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
            Event::WindowCloseRequested { .. } => "WindowCloseRequested",
            Event::WindowStatusChanged { .. } => "WindowStatusChanged",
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
