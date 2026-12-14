//! Asynchronous window plugin facade.
//!
//! Capabilities: `get-avoid-area` and multi-window operations (create OS sub-windows,
//! decorations, focus, move/resize/minimize/maximize, background color, blur and destruction).

use std::{
    cell::RefCell,
    collections::HashMap,
    rc::Rc,
    sync::{
        atomic::{AtomicBool, Ordering},
        Arc, LazyLock, Mutex, MutexGuard,
    },
};

use napi_derive_ohos::napi;
use napi_ohos::{bindgen_prelude::Unknown, Error, Result};
use openharmony_ability::{
    impl_bridge_napi_type, AsyncBridge, BridgeContextRequirement, BridgeMainThreadEvent,
    BridgePlugin, PluginLifecycleEvent,
};

mod client;
pub use client::{WindowClient, WindowExt};

mod contracts;
pub(crate) use contracts::validate_window_id;
pub use contracts::{
    AvoidAreaRequest, AvoidAreaResponse, CursorIconRequest, CursorVisibleRequest,
    DecorationFlagsRequest, ImePositionRequest, ImePositionResponse, RawAvoidArea, RawRect,
    RealWindowIdResponse, WindowAcknowledgement, WindowBlurRequest, WindowClientRectsResponse,
    WindowColorRequest, WindowDecorationsRequest, WindowDisplayBoundsRequest,
    WindowDisplayGeometry, WindowDraggableRequest, WindowFocusableRequest, WindowFullscreenRequest,
    WindowIdRequest, WindowInputRegionRequest, WindowKeepScreenOnRequest, WindowLimitsRequest,
    WindowMoveRequest, WindowPrivacyRequest, WindowRectsResponse, WindowResizeRequest,
    WindowShadowRequest, WindowStateResponse, WindowTitleButtonRectResponse, WindowTitleRequest,
    WindowTopmostRequest, WindowTouchableRequest,
};

mod cursor;
pub use cursor::{CustomCursorRequest, WindowIconRequest};

mod stack;
pub use stack::{WindowStackRequest, WindowStackResponse};

mod prompt;
pub use prompt::{
    WindowPromptChoiceRequest, WindowPromptChoiceResponse, WindowPromptRequest,
    WindowPromptResponse,
};

mod system_bars;
pub use system_bars::WindowStatusBarRequest;

pub struct WindowBridgePlugin;

impl BridgePlugin for WindowBridgePlugin {
    type Mode = AsyncBridge;

    const ID: &'static str = "ohos.window";
    const REQUIRED_CONTEXTS: &'static [BridgeContextRequirement] =
        &[BridgeContextRequirement::UiContext];

    fn on_main_thread_event<'env>(
        &self,
        event: BridgeMainThreadEvent<'env>,
    ) -> Result<Unknown<'env>> {
        match event.name() {
            "move-requested" => {
                let request: WindowMoveRequested = event.decode()?;
                validate_window_id(request.window_id)?;
                event.respond(WindowMoveResponse {
                    start_moving: take_window_move_request(request.window_id),
                })
            }
            "close-requested" => {
                let request: WindowCloseRequested = event.decode()?;
                if request.window_id < 0 {
                    return Err(Error::from_reason("window id must not be negative"));
                }
                event.respond(WindowCloseResponse {
                    prevent_close: request_window_close(request.window_id),
                })
            }
            name => Err(Error::from_reason(format!(
                "Unsupported ohos.window event '{name}'"
            ))),
        }
    }

    fn on_lifecycle(&self, event: &PluginLifecycleEvent) -> Result<()> {
        if matches!(event, PluginLifecycleEvent::AbilityDestroyed) {
            let mut requests = lock_move_requests();
            for pending in requests.values() {
                pending.store(false, Ordering::Release);
            }
            requests.clear();
        }
        Ok(())
    }
}

#[napi(object)]
#[derive(Clone, Debug)]
pub struct WindowMoveRequested {
    pub window_id: i64,
}
impl_bridge_napi_type!(WindowMoveRequested, "ohos.window.MoveRequested");

#[napi(object)]
#[derive(Clone, Debug)]
pub struct WindowMoveResponse {
    pub start_moving: bool,
}
impl_bridge_napi_type!(WindowMoveResponse, "ohos.window.MoveResponse");

static MOVE_REQUESTS: LazyLock<Mutex<HashMap<i64, Arc<AtomicBool>>>> =
    LazyLock::new(|| Mutex::new(HashMap::new()));

fn lock_move_requests() -> MutexGuard<'static, HashMap<i64, Arc<AtomicBool>>> {
    MOVE_REQUESTS
        .lock()
        .unwrap_or_else(|poisoned| poisoned.into_inner())
}

/// Defers a move decision only until the enclosing ArkUI touch callback.
#[derive(Debug)]
pub struct WindowMoveSubscription {
    window_id: i64,
    pending: Arc<AtomicBool>,
}

impl WindowMoveSubscription {
    pub fn new(window_id: i64) -> Self {
        let pending = Arc::new(AtomicBool::new(false));
        lock_move_requests().insert(window_id, pending.clone());
        Self { window_id, pending }
    }

    pub fn request(&self) {
        self.pending.store(true, Ordering::Release);
    }

    pub fn cancel(&self) {
        self.pending.store(false, Ordering::Release);
    }

    pub fn is_pending(&self) -> bool {
        self.pending.load(Ordering::Acquire)
    }
}

impl Drop for WindowMoveSubscription {
    fn drop(&mut self) {
        let mut requests = lock_move_requests();
        if requests
            .get(&self.window_id)
            .is_some_and(|pending| Arc::ptr_eq(pending, &self.pending))
        {
            requests.remove(&self.window_id);
        }
    }
}

fn take_window_move_request(window_id: i64) -> bool {
    lock_move_requests()
        .get(&window_id)
        .is_some_and(|pending| pending.swap(false, Ordering::AcqRel))
}

#[napi(object)]
#[derive(Clone, Debug)]
pub struct WindowCloseRequested {
    pub window_id: i64,
}
impl_bridge_napi_type!(WindowCloseRequested, "ohos.window.CloseRequested");

#[napi(object)]
#[derive(Clone, Debug)]
pub struct WindowCloseResponse {
    pub prevent_close: bool,
}
impl_bridge_napi_type!(WindowCloseResponse, "ohos.window.CloseResponse");

type CloseHandler = Rc<dyn Fn() -> bool>;
thread_local! {
    static CLOSE_HANDLERS: RefCell<HashMap<i64, CloseHandler>> = RefCell::new(HashMap::new());
}

/// Keeps a native close interceptor alive on the UI thread.
pub struct WindowCloseSubscription {
    window_id: i64,
    handler: CloseHandler,
}

impl Drop for WindowCloseSubscription {
    fn drop(&mut self) {
        CLOSE_HANDLERS.with(|handlers| {
            let mut handlers = handlers.borrow_mut();
            if handlers
                .get(&self.window_id)
                .is_some_and(|handler| Rc::ptr_eq(handler, &self.handler))
            {
                handlers.remove(&self.window_id);
            }
        });
    }
}

/// Return true to defer destruction until the application finishes its close workflow.
pub fn on_window_close_requested(
    window_id: i64,
    handler: impl Fn() -> bool + 'static,
) -> WindowCloseSubscription {
    let handler: CloseHandler = Rc::new(handler);
    CLOSE_HANDLERS.with(|handlers| handlers.borrow_mut().insert(window_id, handler.clone()));
    WindowCloseSubscription { window_id, handler }
}

fn request_window_close(window_id: i64) -> bool {
    let handler = CLOSE_HANDLERS.with(|handlers| handlers.borrow().get(&window_id).cloned());
    handler.is_some_and(|handler| handler())
}

#[cfg(test)]
mod tests {
    use super::{
        contracts::{
            validate_client_rects_response, validate_limits_args, validate_platform_integer,
            validate_real_window_id, validate_resize_args, MAX_SAFE_JAVASCRIPT_INTEGER,
            MAX_WINDOW_DIMENSION,
        },
        on_window_close_requested, request_window_close, take_window_move_request,
        validate_window_id, AvoidAreaRequest, AvoidAreaResponse, CursorVisibleRequest,
        RawAvoidArea, RawRect, RealWindowIdResponse, WindowAcknowledgement, WindowBridgePlugin,
        WindowClient, WindowClientRectsResponse, WindowCloseRequested, WindowCloseResponse,
        WindowDisplayBoundsRequest, WindowDisplayGeometry, WindowIdRequest,
        WindowInputRegionRequest, WindowLimitsRequest, WindowMoveRequested, WindowMoveResponse,
        WindowMoveSubscription, WindowPrivacyRequest, WindowRectsResponse, WindowResizeRequest,
        WindowShadowRequest, WindowTitleButtonRectResponse,
    };
    use openharmony_ability::{
        AvoidArea, BridgeContextRequirement, BridgeNapiType, BridgePlugin, PluginLifecycleEvent,
        Rect,
    };
    use std::{cell::RefCell, rc::Rc, sync::Mutex};

    static MOVE_REQUEST_TEST_LOCK: Mutex<()> = Mutex::new(());

    #[test]
    fn display_geometry_contracts_and_bounds() {
        assert_eq!(
            WindowDisplayGeometry::TYPE_NAME,
            "ohos.window.DisplayGeometry"
        );
        assert_eq!(
            WindowDisplayBoundsRequest::TYPE_NAME,
            "ohos.window.DisplayBoundsRequest"
        );
        let valid = WindowDisplayBoundsRequest {
            window_id: 0,
            display_id: 1_i64 << 32,
            x: -300,
            y: 10,
            width: 1000,
            height: 800,
        };
        assert!(valid.validate().is_ok());
        for invalid in [
            WindowDisplayBoundsRequest {
                display_id: -1,
                ..valid.clone()
            },
            WindowDisplayBoundsRequest {
                x: i64::from(i32::MAX) + 1,
                ..valid.clone()
            },
            WindowDisplayBoundsRequest {
                width: 0,
                ..valid.clone()
            },
            WindowDisplayBoundsRequest {
                height: -1,
                ..valid.clone()
            },
        ] {
            assert!(invalid.validate().is_err());
        }
    }

    #[test]
    fn move_requests_are_one_shot_and_preserve_replacements() {
        let _guard = MOVE_REQUEST_TEST_LOCK
            .lock()
            .unwrap_or_else(|poisoned| poisoned.into_inner());
        let old = WindowMoveSubscription::new(987);
        assert!(!old.is_pending());
        old.request();
        assert!(old.is_pending());
        assert!(!take_window_move_request(988));
        assert!(take_window_move_request(987));
        assert!(!old.is_pending());
        assert!(!take_window_move_request(987));
        old.request();
        assert!(old.is_pending());
        old.cancel();
        assert!(!old.is_pending());
        assert!(!take_window_move_request(987));
        let current = WindowMoveSubscription::new(987);
        current.request();
        drop(old);
        assert!(current.is_pending());
        assert!(take_window_move_request(987));
        assert!(!current.is_pending());
        current.request();
        drop(current);
        assert!(!take_window_move_request(987));
    }

    #[test]
    fn ability_destroyed_clears_pending_move_requests() {
        let _guard = MOVE_REQUEST_TEST_LOCK
            .lock()
            .unwrap_or_else(|poisoned| poisoned.into_inner());
        let retained = WindowMoveSubscription::new(989);
        retained.request();
        assert!(retained.is_pending());

        WindowBridgePlugin
            .on_lifecycle(&PluginLifecycleEvent::UiContextDestroyed)
            .expect("UiContextDestroyed should succeed");
        assert!(retained.is_pending());

        WindowBridgePlugin
            .on_lifecycle(&PluginLifecycleEvent::AbilityDestroyed)
            .expect("AbilityDestroyed should succeed");
        assert!(!retained.is_pending());
        assert!(!take_window_move_request(989));

        retained.request();
        assert!(!take_window_move_request(989));
    }

    #[test]
    fn move_requests_use_named_contracts() {
        assert_eq!(WindowMoveRequested::TYPE_NAME, "ohos.window.MoveRequested");
        assert_eq!(WindowMoveResponse::TYPE_NAME, "ohos.window.MoveResponse");
    }

    #[test]
    fn close_requests_preserve_replacements_and_allow_reentrant_removal() {
        assert!(!request_window_close(123));
        let old = on_window_close_requested(123, || false);
        let current = on_window_close_requested(123, || true);
        drop(old);
        assert!(request_window_close(123));
        drop(current);
        assert!(!request_window_close(123));

        let subscription = Rc::new(RefCell::new(None));
        let callback_subscription = subscription.clone();
        *subscription.borrow_mut() = Some(on_window_close_requested(123, move || {
            callback_subscription.borrow_mut().take();
            true
        }));
        assert!(request_window_close(123));
        assert!(!request_window_close(123));
    }

    #[test]
    fn close_requests_use_named_contracts() {
        assert_eq!(
            WindowCloseRequested::TYPE_NAME,
            "ohos.window.CloseRequested"
        );
        assert_eq!(WindowCloseResponse::TYPE_NAME, "ohos.window.CloseResponse");
    }

    #[test]
    fn window_plugin_targets_the_component_window() {
        assert_eq!(WindowBridgePlugin::ID, "ohos.window");
        assert_eq!(
            WindowBridgePlugin::REQUIRED_CONTEXTS,
            &[BridgeContextRequirement::UiContext]
        );
    }

    #[test]
    fn avoid_area_uses_stable_named_napi_contracts() {
        assert_eq!(
            <AvoidAreaRequest as BridgeNapiType>::TYPE_NAME,
            "ohos.window.AvoidAreaRequest"
        );
        assert_eq!(
            <AvoidAreaResponse as BridgeNapiType>::TYPE_NAME,
            "ohos.window.AvoidAreaResponse"
        );
    }

    #[test]
    fn cursor_visibility_uses_stable_named_napi_contracts() {
        assert_eq!(
            <CursorVisibleRequest as BridgeNapiType>::TYPE_NAME,
            "ohos.window.CursorVisibleRequest"
        );
        assert_eq!(
            <WindowAcknowledgement as BridgeNapiType>::TYPE_NAME,
            "ohos.window.Acknowledgement"
        );
        assert!(WindowAcknowledgement { accepted: true }.ensure().is_ok());
        assert!(WindowAcknowledgement { accepted: false }.ensure().is_err());
    }

    #[test]
    fn avoid_area_response_keeps_all_rectangles() {
        let area: AvoidArea = RawAvoidArea {
            visible: true,
            left_rect: RawRect {
                top: 1,
                left: 2,
                width: 3,
                height: 4,
            },
            top_rect: RawRect {
                top: 5,
                left: 6,
                width: 7,
                height: 8,
            },
            right_rect: RawRect {
                top: 9,
                left: 10,
                width: 11,
                height: 12,
            },
            bottom_rect: RawRect {
                top: 13,
                left: 14,
                width: 15,
                height: 16,
            },
        }
        .into();

        assert!(area.visible);
        assert_eq!(
            area.left_rect,
            Rect {
                top: 1,
                left: 2,
                width: 3,
                height: 4,
            }
        );
        assert_eq!(
            area.top_rect,
            Rect {
                top: 5,
                left: 6,
                width: 7,
                height: 8,
            }
        );
        assert_eq!(
            area.right_rect,
            Rect {
                top: 9,
                left: 10,
                width: 11,
                height: 12,
            }
        );
        assert_eq!(
            area.bottom_rect,
            Rect {
                top: 13,
                left: 14,
                width: 15,
                height: 16,
            }
        );
    }

    #[test]
    fn window_handles_and_geometry_stay_javascript_safe() {
        assert!(validate_window_id(0).is_ok());
        assert!(validate_window_id(MAX_SAFE_JAVASCRIPT_INTEGER).is_ok());
        assert!(validate_window_id(-1).is_err());
        assert!(validate_window_id(MAX_SAFE_JAVASCRIPT_INTEGER + 1).is_err());
        assert!(validate_platform_integer("x", -MAX_SAFE_JAVASCRIPT_INTEGER).is_ok());
        assert!(validate_platform_integer("x", MAX_SAFE_JAVASCRIPT_INTEGER + 1).is_err());
    }

    #[test]
    fn privacy_shadow_title_button_and_input_region_contracts_are_named() {
        assert_eq!(
            <WindowPrivacyRequest as BridgeNapiType>::TYPE_NAME,
            "ohos.window.PrivacyRequest"
        );
        assert_eq!(
            <WindowShadowRequest as BridgeNapiType>::TYPE_NAME,
            "ohos.window.ShadowRequest"
        );
        assert_eq!(
            <WindowTitleButtonRectResponse as BridgeNapiType>::TYPE_NAME,
            "ohos.window.TitleButtonRectResponse"
        );
        assert_eq!(
            <WindowInputRegionRequest as BridgeNapiType>::TYPE_NAME,
            "ohos.window.InputRegionRequest"
        );
    }

    #[test]
    fn rects_response_and_resize_validation_contracts() {
        assert_eq!(
            <WindowIdRequest as BridgeNapiType>::TYPE_NAME,
            "ohos.window.WindowIdRequest"
        );
        assert_eq!(
            <WindowResizeRequest as BridgeNapiType>::TYPE_NAME,
            "ohos.window.ResizeRequest"
        );
        assert_eq!(
            <RealWindowIdResponse as BridgeNapiType>::TYPE_NAME,
            "ohos.window.RealWindowIdResponse"
        );
        assert_eq!(
            <WindowRectsResponse as BridgeNapiType>::TYPE_NAME,
            "ohos.window.RectsResponse"
        );
        let response = WindowRectsResponse {
            window_rect: RawRect {
                top: 76,
                left: 113,
                width: 2090,
                height: 1394,
            },
            drawable_rect: RawRect {
                top: 146,
                left: 7,
                width: 2083,
                height: 1248,
            },
        };
        let outer: Rect = response.window_rect.into();
        let drawable: Rect = response.drawable_rect.into();
        assert_eq!((outer.top, outer.left), (76, 113));
        assert_eq!((drawable.top, drawable.left), (146, 7));
        assert_eq!(outer.height - drawable.height, 146);
        assert_eq!(outer.width - drawable.width, 7);

        assert!(validate_resize_args(0, 800, 600).is_ok());
        assert!(validate_resize_args(0, 0, 600).is_err());
        assert!(validate_resize_args(0, 800, -1).is_err());
        assert!(validate_resize_args(-1, 800, 600).is_err());
        assert!(validate_resize_args(0, MAX_SAFE_JAVASCRIPT_INTEGER + 1, 600).is_err());
    }

    #[test]
    fn client_rects_and_limits_validation_contracts() {
        assert_eq!(
            <WindowLimitsRequest as BridgeNapiType>::TYPE_NAME,
            "ohos.window.LimitsRequest"
        );
        assert_eq!(
            <WindowClientRectsResponse as BridgeNapiType>::TYPE_NAME,
            "ohos.window.ClientRectsResponse"
        );
        let response = WindowClientRectsResponse {
            window_rect: RawRect {
                top: 100,
                left: 200,
                width: 600,
                height: 524,
            },
            client_rect: RawRect {
                top: 74,
                left: 0,
                width: 600,
                height: 450,
            },
        };
        let (outer, client) =
            validate_client_rects_response(response).expect("valid client rects should pass");
        assert_eq!((outer.width, outer.height), (600, 524));
        assert_eq!(
            (client.top, client.left, client.width, client.height),
            (74, 0, 600, 450)
        );
        assert_eq!(outer.height - client.height, 74);

        // R9-18: Client extending past outer bounds must be rejected.
        assert!(validate_client_rects_response(WindowClientRectsResponse {
            window_rect: RawRect {
                top: 100,
                left: 200,
                width: 600,
                height: 524,
            },
            client_rect: RawRect {
                top: 74,
                left: 0,
                width: 600,
                height: 524,
            },
        })
        .is_err());
        assert!(validate_client_rects_response(WindowClientRectsResponse {
            window_rect: RawRect {
                top: 0,
                left: 0,
                width: 600,
                height: 524,
            },
            client_rect: RawRect {
                top: 0,
                left: 10,
                width: 591,
                height: 450,
            },
        })
        .is_err());
        // R9-18: Negative local origins and non-positive dimensions must be rejected.
        assert!(validate_client_rects_response(WindowClientRectsResponse {
            window_rect: RawRect {
                top: 0,
                left: 0,
                width: 600,
                height: 524,
            },
            client_rect: RawRect {
                top: -1,
                left: 0,
                width: 600,
                height: 450,
            },
        })
        .is_err());
        assert!(validate_client_rects_response(WindowClientRectsResponse {
            window_rect: RawRect {
                top: 0,
                left: 0,
                width: 600,
                height: 524,
            },
            client_rect: RawRect {
                top: 0,
                left: -1,
                width: 600,
                height: 450,
            },
        })
        .is_err());
        assert!(validate_client_rects_response(WindowClientRectsResponse {
            window_rect: RawRect {
                top: 0,
                left: 0,
                width: 0,
                height: 524,
            },
            client_rect: RawRect {
                top: 0,
                left: 0,
                width: 600,
                height: 450,
            },
        })
        .is_err());
        assert!(validate_client_rects_response(WindowClientRectsResponse {
            window_rect: RawRect {
                top: 0,
                left: 0,
                width: 600,
                height: 524,
            },
            client_rect: RawRect {
                top: 0,
                left: 0,
                width: 600,
                height: 0,
            },
        })
        .is_err());
        assert!(validate_client_rects_response(WindowClientRectsResponse {
            window_rect: RawRect {
                top: 0,
                left: 0,
                width: 600,
                height: 524,
            },
            client_rect: RawRect {
                top: 0,
                left: 0,
                width: -10,
                height: 450,
            },
        })
        .is_err());
        // Overflowing outer edge in i32 space must be rejected.
        assert!(validate_client_rects_response(WindowClientRectsResponse {
            window_rect: RawRect {
                top: 0,
                left: i32::MAX,
                width: 10,
                height: 524,
            },
            client_rect: RawRect {
                top: 0,
                left: 0,
                width: 10,
                height: 450,
            },
        })
        .is_err());

        // R9-18: Resize and limit bounds up to i32::MAX, rejecting > i32::MAX and inverted nonzero limits.
        assert!(validate_resize_args(0, MAX_WINDOW_DIMENSION, MAX_WINDOW_DIMENSION).is_ok());
        assert!(validate_resize_args(0, MAX_WINDOW_DIMENSION + 1, 600).is_err());
        assert!(validate_resize_args(0, 4_294_967_297, 600).is_err());
        assert!(validate_resize_args(0, 600, 4_294_967_297).is_err());

        assert!(validate_limits_args(0, 0, 0, 0, 0).is_ok());
        assert!(validate_limits_args(2, 200, 100, 1200, 900).is_ok());
        assert!(validate_limits_args(2, 200, 200, 0, 0).is_ok());
        assert!(validate_limits_args(2, 0, 200, 400, 0).is_ok());
        assert!(validate_limits_args(2, 200, 200, 200, 200).is_ok());
        assert!(validate_limits_args(0, MAX_WINDOW_DIMENSION, 0, MAX_WINDOW_DIMENSION, 0).is_ok());
        assert!(validate_limits_args(-1, 0, 0, 0, 0).is_err());
        assert!(validate_limits_args(0, -1, 0, 0, 0).is_err());
        assert!(validate_limits_args(0, 0, -1, 0, 0).is_err());
        assert!(validate_limits_args(0, 0, 0, -1, 0).is_err());
        assert!(validate_limits_args(0, 0, 0, 0, -1).is_err());
        assert!(validate_limits_args(0, MAX_SAFE_JAVASCRIPT_INTEGER + 1, 0, 0, 0).is_err());
        assert!(validate_limits_args(0, 4_294_967_297, 0, 0, 0).is_err());
        assert!(validate_limits_args(0, 0, 0, MAX_WINDOW_DIMENSION + 1, 0).is_err());
        assert!(validate_limits_args(0, 300, 0, 200, 0).is_err());
        assert!(validate_limits_args(0, 0, 200, 0, 100).is_err());
    }

    #[test]
    fn real_window_id_validation_requires_positive_i32() {
        assert!(validate_real_window_id(0).is_err());
        assert!(validate_real_window_id(-1).is_err());
        assert!(validate_real_window_id(i64::MIN).is_err());
        assert!(validate_real_window_id(MAX_WINDOW_DIMENSION + 1).is_err());
        assert!(validate_real_window_id(i64::from(i32::MAX) + 1).is_err());

        assert!(validate_real_window_id(1).is_ok());
        assert!(validate_real_window_id(101).is_ok());
        assert!(validate_real_window_id(MAX_WINDOW_DIMENSION).is_ok());
    }

    #[test]
    fn window_client_remains_worker_safe_send_and_sync() {
        fn assert_send_sync<T: Send + Sync>() {}
        fn assert_send_sync_debug<T: Send + Sync + std::fmt::Debug>() {}
        assert_send_sync::<WindowClient>();
        assert_send_sync_debug::<WindowMoveSubscription>();
    }
}
