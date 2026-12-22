//! Worker-safe `WindowClient` and `WindowExt` facade for `ohos.window`.

use napi_ohos::{Error, Result};
use openharmony_ability::{
    AvoidArea, AvoidAreaType, BridgeCallOptions, BridgeNapiType, BridgeRuntime, OpenHarmonyApp,
    Rect,
};

use crate::{
    contracts::{
        validate_client_rects_response, validate_limits_args, validate_platform_integer,
        validate_real_window_id, validate_resize_args, validate_window_id, AvoidAreaRequest,
        AvoidAreaResponse, CursorIconRequest, CursorVisibleRequest, DecorationFlagsRequest,
        ImePositionRequest, ImePositionResponse, RawRect, RealWindowIdResponse,
        WindowAcknowledgement, WindowBlurRequest, WindowClientRectsResponse, WindowColorRequest,
        WindowDecorationsRequest, WindowDisplayBoundsRequest, WindowDisplayGeometry,
        WindowDraggableRequest, WindowFocusableRequest, WindowFullscreenRequest, WindowIdRequest,
        WindowInputRegionRequest, WindowKeepScreenOnRequest, WindowLimitsRequest,
        WindowMoveRequest, WindowPrivacyRequest, WindowRectsResponse, WindowResizeRequest,
        WindowShadowRequest, WindowStateResponse, WindowTitleButtonRectResponse,
        WindowTitleRequest, WindowTopmostRequest, WindowTouchableRequest,
    },
    WindowBridgePlugin,
};

/// Worker-safe facade for component-window queries and OS sub-window management.
#[derive(Clone)]
pub struct WindowClient {
    pub(crate) bridge: BridgeRuntime,
}

#[cfg(feature = "api-15")]
fn window_native_error(context: &str, error: impl std::fmt::Display) -> Error {
    Error::from_reason(format!("{context}: {error}"))
}

impl WindowClient {
    pub fn new(app: &OpenHarmonyApp) -> Result<Self> {
        Ok(Self {
            bridge: app.bridge()?,
        })
    }

    pub(crate) async fn call<Request, Response>(
        &self,
        action: &str,
        request: Request,
    ) -> Result<Response>
    where
        Request: BridgeNapiType,
        Response: BridgeNapiType,
    {
        self.bridge
            .call_async::<WindowBridgePlugin, Request, Response>(
                action,
                request,
                BridgeCallOptions::default(),
            )
            .await
    }

    /// Queries the avoid area of the Window that owns the attached DefaultXComponent.
    pub async fn query_avoid_area(&self, area_type: AvoidAreaType) -> Result<AvoidArea> {
        let response = self
            .call::<AvoidAreaRequest, AvoidAreaResponse>(
                "get-avoid-area",
                AvoidAreaRequest {
                    area_type: area_type.into(),
                    window_id: None,
                },
            )
            .await?;
        Ok(response.area.into())
    }

    /// Queries the avoid area of a specific window (`0` = component window, `> 0` = managed window).
    pub async fn query_window_avoid_area(
        &self,
        window_id: i64,
        area_type: AvoidAreaType,
    ) -> Result<AvoidArea> {
        validate_window_id(window_id)?;
        let response = self
            .call::<AvoidAreaRequest, AvoidAreaResponse>(
                "get-avoid-area",
                AvoidAreaRequest {
                    area_type: area_type.into(),
                    window_id: Some(window_id),
                },
            )
            .await?;
        Ok(response.area.into())
    }

    pub async fn set_window_decorations(&self, window_id: i64, decorations: bool) -> Result<()> {
        validate_window_id(window_id)?;
        self.call::<WindowDecorationsRequest, WindowAcknowledgement>(
            "set-decorations",
            WindowDecorationsRequest {
                window_id,
                decorations,
            },
        )
        .await?
        .ensure()
    }

    /// Toggles immersive fullscreen layout. `on=true` enters fullscreen
    /// (`setWindowLayoutFullScreen(true)` + hide system bars); `on=false`
    /// reverses it. Replaces the legacy top-level `set_fullscreen` which went
    /// through the dead `get_helper()` transport.
    pub async fn set_fullscreen(&self, window_id: i64, on: bool) -> Result<()> {
        validate_window_id(window_id)?;
        self.call::<WindowFullscreenRequest, WindowAcknowledgement>(
            "set-fullscreen",
            WindowFullscreenRequest { window_id, on },
        )
        .await?
        .ensure()
    }

    pub async fn set_window_background_color(&self, window_id: i64, color: u32) -> Result<()> {
        validate_window_id(window_id)?;
        self.call::<WindowColorRequest, WindowAcknowledgement>(
            "set-background-color",
            WindowColorRequest { window_id, color },
        )
        .await?
        .ensure()
    }

    /// Sets the background blur radius for a window's WebView and native render surface.
    pub async fn set_window_blur(&self, window_id: i64, radius: f64) -> Result<()> {
        validate_window_id(window_id)?;
        if !radius.is_finite() || radius < 0.0 {
            return Err(Error::from_reason(
                "window backdrop blur radius must be a non-negative finite number",
            ));
        }
        self.call::<WindowBlurRequest, WindowAcknowledgement>(
            "set-blur",
            WindowBlurRequest { window_id, radius },
        )
        .await?
        .ensure()
    }

    pub async fn focus_window(&self, window_id: i64) -> Result<()> {
        self.window_command("focus", window_id).await
    }

    pub async fn set_window_focusable(&self, window_id: i64, focusable: bool) -> Result<()> {
        validate_window_id(window_id)?;
        self.call::<WindowFocusableRequest, WindowAcknowledgement>(
            "set-focusable",
            WindowFocusableRequest {
                window_id,
                focusable,
            },
        )
        .await?
        .ensure()
    }

    /// Sets whether a window consumes touch/mouse events.
    ///
    /// `touchable = false` makes the window pass-through (maps to the consumer's
    /// ignore-cursor-events API). The negation is applied by the windowing backend caller.
    pub async fn set_window_touchable(&self, window_id: i64, touchable: bool) -> Result<()> {
        validate_window_id(window_id)?;
        self.call::<WindowTouchableRequest, WindowAcknowledgement>(
            "set-touchable",
            WindowTouchableRequest {
                window_id,
                touchable,
            },
        )
        .await?
        .ensure()
    }

    pub async fn move_window_to(&self, window_id: i64, x: i64, y: i64) -> Result<()> {
        validate_window_id(window_id)?;
        validate_platform_integer("x coordinate", x)?;
        validate_platform_integer("y coordinate", y)?;
        self.call::<WindowMoveRequest, WindowAcknowledgement>(
            "move-to",
            WindowMoveRequest { window_id, x, y },
        )
        .await?
        .ensure()
    }

    /// Query the window and drawable content in physical display-local pixels.
    pub async fn get_geometry_on_display(&self, window_id: i64) -> Result<WindowDisplayGeometry> {
        validate_window_id(window_id)?;
        let result = self
            .call::<WindowIdRequest, WindowDisplayGeometry>(
                "get-geometry-on-display",
                WindowIdRequest { window_id },
            )
            .await?;
        validate_window_id(result.display_id)?;
        if result.bounds.width <= 0
            || result.bounds.height <= 0
            || result.content_bounds.width < 0
            || result.content_bounds.height < 0
        {
            return Err(Error::from_reason(
                "window returned invalid display geometry",
            ));
        }
        Ok(result)
    }

    /// Place a floating window on an explicit display (API 15+). Coordinates and
    /// dimensions are physical pixels relative to that display's origin.
    pub async fn set_bounds_on_display(&self, request: WindowDisplayBoundsRequest) -> Result<()> {
        request.validate()?;
        self.call::<WindowDisplayBoundsRequest, WindowAcknowledgement>(
            "set-bounds-on-display",
            request,
        )
        .await?
        .ensure()
    }

    pub async fn resize_window(&self, window_id: i64, width: i64, height: i64) -> Result<()> {
        validate_resize_args(window_id, width, height)?;
        self.call::<WindowResizeRequest, WindowAcknowledgement>(
            "resize",
            WindowResizeRequest {
                window_id,
                width,
                height,
            },
        )
        .await?
        .ensure()
    }

    /// Resizes the window so its exact client area (deducting both OS system
    /// decorations and any currently visible `FloatPage` CSD title bar) becomes
    /// `width` x `height` px, computed on demand in ArkTS from one
    /// `getWindowProperties()` read. Paired with [`Self::get_client_rects`].
    pub async fn resize_inner_window(&self, window_id: i64, width: i64, height: i64) -> Result<()> {
        validate_resize_args(window_id, width, height)?;
        self.call::<WindowResizeRequest, WindowAcknowledgement>(
            "resize-inner",
            WindowResizeRequest {
                window_id,
                width,
                height,
            },
        )
        .await?
        .ensure()
    }

    /// Queries the outer (WM) rect and the exact window-relative client rect for
    /// one window in physical px.
    ///
    /// Computed on demand in ArkTS: deducts both OS system decorations (SSD) and
    /// any currently visible `FloatPage` title bar (CSD), while keeping client-area
    /// shell slots (menubar, navigation bars) inside `client_rect`. Paired with
    /// [`Self::resize_inner_window`] and [`Self::set_client_limits`].
    pub async fn get_client_rects(&self, window_id: i64) -> Result<(Rect, Rect)> {
        validate_window_id(window_id)?;
        let response = self
            .call::<WindowIdRequest, WindowClientRectsResponse>(
                "get-client-rects",
                WindowIdRequest { window_id },
            )
            .await?;
        validate_client_rects_response(response)
    }

    /// Queries the outer (WM) rect and the raw OS window-relative `drawableRect`
    /// for one window from a single atomic `getWindowProperties()` snapshot
    /// (physical px).
    ///
    /// Returns raw OS `drawableRect` (system container-modal decorations only;
    /// does not deduct ArkTS `FloatPage` CSD title bars). Use
    /// [`Self::get_client_rects`] when saving or restoring client-area dimensions.
    pub async fn get_window_rects(&self, window_id: i64) -> Result<(Rect, Rect)> {
        validate_window_id(window_id)?;
        let response = self
            .call::<WindowIdRequest, WindowRectsResponse>(
                "get-window-rects",
                WindowIdRequest { window_id },
            )
            .await?;
        Ok((response.window_rect.into(), response.drawable_rect.into()))
    }

    /// Synchronous API 15+ fast path for [`Self::get_window_rects`] via
    /// `OH_WindowManager_GetWindowProperties`. `real_window_id` is the native
    /// OHOS window id (`getWindowProperties().id`).
    ///
    /// Returns raw OS `(window_rect, drawable_rect)` from one atomic native call
    /// (does not deduct ArkTS `FloatPage` CSD title bars).
    #[cfg(feature = "api-15")]
    pub fn get_window_rects_sync(&self, real_window_id: i64) -> Result<(Rect, Rect)> {
        let real_window_id = i32::try_from(real_window_id)
            .map_err(|_| Error::from_reason("real window id out of i32 range"))?;
        let rects = openharmony_ability::get_window_rects(real_window_id)
            .map_err(|error| window_native_error("get-window-rects", error))?;
        Ok((rects.window_rect, rects.drawable_rect))
    }

    pub async fn minimize_window(&self, window_id: i64) -> Result<()> {
        self.window_command("minimize", window_id).await
    }

    pub async fn maximize_window(&self, window_id: i64) -> Result<()> {
        self.window_command("maximize", window_id).await
    }

    pub async fn restore_window(&self, window_id: i64) -> Result<()> {
        self.window_command("restore", window_id).await
    }

    pub async fn recover_window(&self, window_id: i64) -> Result<()> {
        self.window_command("recover", window_id).await
    }

    pub async fn show_window(&self, window_id: i64) -> Result<()> {
        self.window_command("show", window_id).await
    }

    /// Destroys a managed OS window (`window_id > 0`).
    pub async fn destroy_window(&self, window_id: i64) -> Result<()> {
        self.window_command("destroy-window", window_id).await
    }

    pub async fn is_window_maximized(&self, window_id: i64) -> Result<bool> {
        self.window_state("is-maximized", window_id).await
    }

    pub async fn is_window_minimized(&self, window_id: i64) -> Result<bool> {
        self.window_state("is-minimized", window_id).await
    }

    /// Keeps the window above all others. On API 14+, requires the
    /// `ohos.permission.WINDOW_TOPMOST` permission (platform errors propagate).
    /// On API < 14, the ArkTS side logs a warning and returns as a no-op.
    pub async fn set_window_topmost(&self, window_id: i64, topmost: bool) -> Result<()> {
        validate_window_id(window_id)?;
        self.call::<WindowTopmostRequest, WindowAcknowledgement>(
            "set-topmost",
            WindowTopmostRequest { window_id, topmost },
        )
        .await?
        .ensure()
    }

    pub async fn set_window_title(&self, window_id: i64, title: String) -> Result<()> {
        validate_window_id(window_id)?;
        if title.chars().count() > 1024 {
            return Err(Error::from_reason(
                "window title must be at most 1024 characters",
            ));
        }
        self.call::<WindowTitleRequest, WindowAcknowledgement>(
            "set-title",
            WindowTitleRequest { window_id, title },
        )
        .await?
        .ensure()
    }

    /// Sets min/max outer-frame window size limits in physical pixels; 0 means no
    /// limit (system default). Requires API11+.
    ///
    /// Use [`Self::set_client_limits`] when specifying client-area size limits
    /// excluding OS system decorations and visible `FloatPage` CSD title bars.
    pub async fn set_window_limits(
        &self,
        window_id: i64,
        min_width: i64,
        min_height: i64,
        max_width: i64,
        max_height: i64,
    ) -> Result<()> {
        validate_limits_args(window_id, min_width, min_height, max_width, max_height)?;
        self.call::<WindowLimitsRequest, WindowAcknowledgement>(
            "set-limits",
            WindowLimitsRequest {
                window_id,
                min_width,
                min_height,
                max_width,
                max_height,
            },
        )
        .await?
        .ensure()
    }

    /// Sets min/max client-area window size limits in physical pixels; 0 means no
    /// limit (system default). ArkTS compensates on demand for both OS system
    /// decorations (SSD) and any currently visible `FloatPage` CSD title bar, and
    /// skips geometry reads when all four limits are 0. OS `setWindowLimits`
    /// requires API 11+, while exact Float CSD `WindowTitleBar` measurement uses
    /// ArkUI `FrameNode` inspection (API 12+).
    pub async fn set_client_limits(
        &self,
        window_id: i64,
        min_width: i64,
        min_height: i64,
        max_width: i64,
        max_height: i64,
    ) -> Result<()> {
        validate_limits_args(window_id, min_width, min_height, max_width, max_height)?;
        self.call::<WindowLimitsRequest, WindowAcknowledgement>(
            "set-client-limits",
            WindowLimitsRequest {
                window_id,
                min_width,
                min_height,
                max_width,
                max_height,
            },
        )
        .await?
        .ensure()
    }

    /// Emulates user attention via a system notification. Fire-and-forget on the
    /// ArkTS side: publish failures (including the 1600004 enable-notification
    /// retry path) are logged, not propagated — attention is best-effort.
    pub async fn request_user_attention(&self, window_id: i64) -> Result<()> {
        self.window_command("request-user-attention", window_id)
            .await
    }

    /// Notifies the IME of the cursor rect (physical pixels). Requires a focused
    /// editor; `ok=false, code=12800009` means none was focused, which is normal.
    pub async fn set_ime_position(
        &self,
        window_id: i64,
        x: i64,
        y: i64,
    ) -> Result<ImePositionResponse> {
        validate_window_id(window_id)?;
        validate_platform_integer("x coordinate", x)?;
        validate_platform_integer("y coordinate", y)?;
        self.call::<ImePositionRequest, ImePositionResponse>(
            "set-ime-position",
            ImePositionRequest { window_id, x, y },
        )
        .await
    }

    /// Allows/forbids edge-drag resizing. Requires API20+.
    pub async fn set_window_draggable(&self, window_id: i64, enable: bool) -> Result<()> {
        validate_window_id(window_id)?;
        self.call::<WindowDraggableRequest, WindowAcknowledgement>(
            "set-draggable",
            WindowDraggableRequest { window_id, enable },
        )
        .await?
        .ensure()
    }

    /// Allows/forbids user-initiated edge-drag resizing, routed by window kind:
    /// UIAbility windows (`setResizeByDragEnabled`, API 14+) vs sub-windows
    /// (`enableDrag`, API 20+).
    pub async fn set_resize_by_drag(&self, window_id: i64, enable: bool) -> Result<()> {
        validate_window_id(window_id)?;
        self.call::<WindowDraggableRequest, WindowAcknowledgement>(
            "set-resize-by-drag",
            WindowDraggableRequest { window_id, enable },
        )
        .await?
        .ensure()
    }

    pub async fn set_keep_screen_on(&self, window_id: i64, on: bool) -> Result<()> {
        validate_window_id(window_id)?;
        self.call::<WindowKeepScreenOnRequest, WindowAcknowledgement>(
            "set-keep-screen-on",
            WindowKeepScreenOnRequest { window_id, on },
        )
        .await?
        .ensure()
    }

    /// Sets the pointer cursor style for one window (PointerStyle id, resolved
    /// by the caller from `window::CursorIcon`; ArkTS validates the range).
    pub async fn set_cursor_icon(&self, window_id: i64, style: i32) -> Result<()> {
        validate_window_id(window_id)?;
        self.call::<CursorIconRequest, WindowAcknowledgement>(
            "set-cursor-icon",
            CursorIconRequest { window_id, style },
        )
        .await?
        .ensure()
    }

    /// Synchronous API 22+ fast path for [`Self::set_cursor_icon`] via
    /// `OH_Input_SetPointerStyle`. `real_window_id` is the native OHOS window id.
    #[cfg(feature = "api-22")]
    pub fn set_cursor_icon_sync(&self, real_window_id: i64, style: i32) -> Result<()> {
        let real_window_id = i32::try_from(real_window_id)
            .map_err(|_| Error::from_reason("real window id out of i32 range"))?;
        openharmony_ability::set_pointer_style(real_window_id, style)
            .map_err(|error| window_native_error("set-cursor-icon", error))
    }

    /// Synchronous API 20+ query for the current pointer location `(display_id, x, y)`
    /// in display-local physical px.
    #[cfg(feature = "api-20")]
    pub fn pointer_location_sync(&self) -> Result<(i32, f64, f64)> {
        let location = openharmony_ability::pointer_location()
            .map_err(|error| window_native_error("pointer-location", error))?;
        Ok((location.display_id, location.x, location.y))
    }

    /// Sets the GLOBAL pointer visibility (`pointer.setPointerVisible`).
    ///
    /// When `api-22` is enabled, tries `OH_Input_SetPointerVisible` first and
    /// falls back to the ArkTS bridge action on `801` (`NotSupported`).
    pub async fn set_cursor_visible(&self, visible: bool) -> Result<()> {
        #[cfg(feature = "api-22")]
        match openharmony_ability::set_pointer_visible(visible) {
            Ok(()) => return Ok(()),
            Err(openharmony_ability::PointerError::NotSupported) => {}
            Err(error) => return Err(window_native_error("set-cursor-visible", error)),
        }
        self.call::<CursorVisibleRequest, WindowAcknowledgement>(
            "set-cursor-visible",
            CursorVisibleRequest { visible },
        )
        .await?
        .ensure()
    }

    /// Returns `false` when the device cannot control pointer visibility.
    pub async fn try_set_cursor_visible(&self, visible: bool) -> Result<bool> {
        #[cfg(feature = "api-22")]
        match openharmony_ability::set_pointer_visible(visible) {
            Ok(()) => return Ok(true),
            Err(openharmony_ability::PointerError::NotSupported) => {}
            Err(error) => return Err(window_native_error("set-cursor-visible", error)),
        }
        Ok(self
            .call::<CursorVisibleRequest, WindowAcknowledgement>(
                "set-cursor-visible",
                CursorVisibleRequest { visible },
            )
            .await?
            .accepted)
    }

    /// Applies the decoration flag bit-field (closable=1, maximizable=2,
    /// minimizable=4, resizable=8) that gates the matching window operations
    /// on the ArkTS side.
    pub async fn set_window_decoration_flags(&self, window_id: i64, flags: i32) -> Result<()> {
        validate_window_id(window_id)?;
        self.call::<DecorationFlagsRequest, WindowAcknowledgement>(
            "set-decoration-flags",
            DecorationFlagsRequest { window_id, flags },
        )
        .await?
        .ensure()
    }

    /// Resolves a logical window id (`0` = the calling module's component window,
    /// which is the Ability main window only when mounted there) to the real
    /// OHOS window id (`getWindowProperties().id`) required by native
    /// `OH_WindowManager_*` C APIs.
    pub async fn get_real_window_id(&self, window_id: i64) -> Result<i64> {
        validate_window_id(window_id)?;
        let real_id = self
            .call::<WindowIdRequest, RealWindowIdResponse>(
                "get-real-window-id",
                WindowIdRequest { window_id },
            )
            .await?
            .window_id;
        validate_real_window_id(real_id)?;
        Ok(real_id)
    }

    pub async fn set_window_privacy_mode(&self, window_id: i64, enabled: bool) -> Result<()> {
        validate_window_id(window_id)?;
        self.call::<WindowPrivacyRequest, WindowAcknowledgement>(
            "set-privacy-mode",
            WindowPrivacyRequest { window_id, enabled },
        )
        .await?
        .ensure()
    }

    /// Configures the window shadow.
    ///
    /// Main windows use `setWindowShadowEnabled(enabled)` (API 20+, requires
    /// `ohos.permission.SET_WINDOW_TRANSPARENT`; `radius` is ignored). Sub-windows
    /// and floating windows use `setWindowShadowRadius(enabled ? radius : 0.0)`
    /// (API 17+). Returns an error when rejected as unsupported or unpermitted;
    /// use [`Self::try_set_window_shadow`] when graceful degradation is desired.
    pub async fn set_window_shadow(
        &self,
        window_id: i64,
        enabled: bool,
        radius: f64,
    ) -> Result<()> {
        if self
            .try_set_window_shadow(window_id, enabled, radius)
            .await?
        {
            Ok(())
        } else {
            Err(Error::from_reason(
                "Window plugin rejected the requested operation",
            ))
        }
    }

    /// Best-effort variant of [`Self::set_window_shadow`]. Returns `Ok(false)` when
    /// the device, API level, window type, or permissions do not support window
    /// shadow configuration.
    pub async fn try_set_window_shadow(
        &self,
        window_id: i64,
        enabled: bool,
        radius: f64,
    ) -> Result<bool> {
        validate_window_id(window_id)?;
        if !radius.is_finite() || radius < 0.0 {
            return Err(Error::from_reason(
                "window shadow radius must be a non-negative finite number",
            ));
        }
        Ok(self
            .call::<WindowShadowRequest, WindowAcknowledgement>(
                "set-shadow",
                WindowShadowRequest {
                    window_id,
                    enabled,
                    radius,
                },
            )
            .await?
            .accepted)
    }

    pub async fn title_button_rect(&self, window_id: i64) -> Result<WindowTitleButtonRectResponse> {
        validate_window_id(window_id)?;
        self.call::<WindowIdRequest, WindowTitleButtonRectResponse>(
            "get-title-button-rect",
            WindowIdRequest { window_id },
        )
        .await
    }

    /// Restricts pointer/touch input on a window to `rects` (physical pixels `px`
    /// relative to the window). Passing `reset = false` with an empty `rects`
    /// makes the window pass-through (`setWindowTouchable(false)`). Passing
    /// `reset = true` restores full-window hit testing.
    ///
    /// On API 26+ with `ohos.permission.SET_WINDOW_TOUCH_AREAS` (and `<= 10`
    /// rectangles), applies window-level `setTouchableAreas`; otherwise converts
    /// `px` to `vp` and applies ArkUI `responseRegion` / `mouseResponseRegion` on
    /// the window's root frame node.
    pub async fn set_window_input_region(
        &self,
        window_id: i64,
        rects: Vec<RawRect>,
        reset: bool,
    ) -> Result<()> {
        if self
            .try_set_window_input_region(window_id, rects, reset)
            .await?
        {
            Ok(())
        } else {
            Err(Error::from_reason(
                "Window plugin rejected the requested operation",
            ))
        }
    }

    /// Best-effort variant of [`Self::set_window_input_region`]. Returns `Ok(false)`
    /// when neither window-level touchable areas nor a root ArkUI frame node are
    /// available to apply non-empty rectangles.
    pub async fn try_set_window_input_region(
        &self,
        window_id: i64,
        rects: Vec<RawRect>,
        reset: bool,
    ) -> Result<bool> {
        validate_window_id(window_id)?;
        if rects.len() > 256 {
            return Err(Error::from_reason("too many input region rectangles"));
        }
        for rect in &rects {
            if rect.width < 0 || rect.height < 0 {
                return Err(Error::from_reason(
                    "input region rectangle width and height must be non-negative",
                ));
            }
        }
        Ok(self
            .call::<WindowInputRegionRequest, WindowAcknowledgement>(
                "set-input-region",
                WindowInputRegionRequest {
                    window_id,
                    rects,
                    reset,
                },
            )
            .await?
            .accepted)
    }

    async fn window_command(&self, action: &str, window_id: i64) -> Result<()> {
        validate_window_id(window_id)?;
        self.call::<WindowIdRequest, WindowAcknowledgement>(action, WindowIdRequest { window_id })
            .await?
            .ensure()
    }

    async fn window_state(&self, action: &str, window_id: i64) -> Result<bool> {
        validate_window_id(window_id)?;
        Ok(self
            .call::<WindowIdRequest, WindowStateResponse>(action, WindowIdRequest { window_id })
            .await?
            .value)
    }
}

/// Extension trait supplied by the capability package, never by framework core.
pub trait WindowExt {
    fn window(&self) -> Result<WindowClient>;
}

impl WindowExt for OpenHarmonyApp {
    fn window(&self) -> Result<WindowClient> {
        WindowClient::new(self)
    }
}
