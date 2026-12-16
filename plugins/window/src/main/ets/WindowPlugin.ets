import window from "@ohos.window";
import display from "@ohos.display";
import pointer from "@ohos.multimodalInput.pointer";
import { BusinessError, deviceInfo } from "@kit.BasicServicesKit";
import { hilog } from "@kit.PerformanceAnalysisKit";
import {
  AsyncPluginBase,
  BridgeAcknowledgement,
  BridgeCallContext,
  BridgeComponentTouchEvent,
  BridgeContextRequirement,
  BridgeLifecycleEvent,
  BridgePluginContext,
  BridgePluginHookContext,
  BridgeTypedValue,
  DOMAIN,
  WindowManager,
} from "@ohos-rs/ability";
import { WindowDisplayGeometry } from "./DisplayGeometry";
import { applyWindowIcon, parseWindowIconRequest } from "./WindowIcon";
import { applyCustomCursor, parseCustomCursor } from "./CustomCursor";
import { PromptDialogs } from "./PromptDialogs";
import { PromptChoices } from "./PromptChoices";
import { computeClientGeometry, copyLegacyRect } from "./WindowGeometryMath";
import {
  applyWindowInputRegion,
  applyWindowShadow,
  applyWindowStatusBar,
  readTitleButtonRect,
  requestUserAttention,
  setImePosition,
} from "./WindowPlatformActions";
import {
  ACKNOWLEDGEMENT_TYPE,
  AVOID_AREA_RESPONSE_TYPE,
  AvoidAreaResponse,
  CLIENT_RECTS_RESPONSE_TYPE,
  CLOSE_REQUESTED_TYPE,
  CLOSE_RESPONSE_TYPE,
  DISPLAY_GEOMETRY_TYPE,
  IME_POSITION_RESPONSE_TYPE,
  MAX_WINDOW_DIMENSION,
  MOVE_REQUESTED_TYPE,
  MOVE_RESPONSE_TYPE,
  PROMPT_CHOICE_RESPONSE_TYPE,
  PROMPT_RESPONSE_TYPE,
  REAL_WINDOW_ID_RESPONSE_TYPE,
  RECTS_RESPONSE_TYPE,
  STACK_RESPONSE_TYPE,
  STATE_RESPONSE_TYPE,
  TITLE_BUTTON_RECT_RESPONSE_TYPE,
  WindowClientRectsResponse,
  WindowCloseResponse,
  WindowMoveResponse,
  WindowPromptResponse,
  WindowRealIdResponse,
  WindowRectsResponse,
  WindowStackResponse,
  WindowStateResponse,
  colorArgbToHex,
  parseAvoidAreaRequest,
  parseBlurRequest,
  parseColorRequest,
  parseCursorIconRequest,
  parseDecorationFlagsRequest,
  parseDecorationsRequest,
  parseDisplayBounds,
  parseDraggableRequest,
  parseFlagRequest,
  parseFocusableRequest,
  parseFullscreenRequest,
  parseImePositionRequest,
  parseInputRegionRequest,
  parseLimitsRequest,
  parseMoveRequest,
  parsePointerVisibleRequest,
  parsePromptChoiceRequest,
  parsePromptDialogRequest,
  parseResizeByDragRequest,
  parseResizeRequest,
  parseShadowRequest,
  parseStackRequest,
  parseStatusBarRequest,
  parseTitleRequest,
  parseTopmostRequest,
  parseTouchableRequest,
  parseWindowIdRequest,
  parseWindowPrivacyRequest,
} from "./WindowContracts";

const TAG: string = "WindowPlugin";

interface ResolvedWindowTarget {
  window: window.Window;
  managedId?: number;
  targetWindowId: number;
}

/**
 * Host-scoped window control plugin (`ohos.window`).
 *
 * Single window identity model:
 * - `windowId === 0` always resolves to the calling component's actual `context.getWindow()`.
 * - `windowId > 0` always resolves to a `WindowManager`-managed window (`FloatPage` or `NativeWindowAbility`).
 */
export class WindowPlugin extends AsyncPluginBase {
  readonly id = "ohos.window";
  readonly requires: BridgeContextRequirement[] = ["ui-context"];
  private readonly prompts: PromptDialogs = new PromptDialogs();
  private readonly promptChoices: PromptChoices = new PromptChoices();
  private removeCloseInterceptor?: () => void;

  private isAbilityMainWindow(
    target: ResolvedWindowTarget,
    context: BridgeCallContext,
    manager: WindowManager,
  ): boolean {
    if (manager.isUIAbilityWindow(target.window, target.managedId)) {
      return true;
    }
    try {
      return context.getWindowStage().getMainWindowSync() === target.window;
    } catch {
      return false;
    }
  }

  private invokeCloseRequested(windowId: number, context: BridgePluginContext): boolean {
    if (!context.isActive()) {
      return false;
    }
    try {
      const response = context.invokeNativeSync(
        "close-requested",
        CLOSE_REQUESTED_TYPE,
        CLOSE_RESPONSE_TYPE,
        { windowId },
      ) as WindowCloseResponse;
      if (typeof response?.preventClose !== "boolean") {
        throw new Error("Invalid window close response");
      }
      return response.preventClose;
    } catch (error) {
      hilog.error(DOMAIN, TAG, "Window close request failed: %{public}s", String(error));
      return true;
    }
  }

  private subscribePromptTargetClose(
    target: ResolvedWindowTarget,
  ): ((cancel: () => void) => () => void) | undefined {
    if (target.managedId !== undefined && target.managedId > 0) {
      const targetId = target.managedId;
      return (cancel: () => void): (() => void) =>
        WindowManager.getInstance().onWindowClosed((closedId: number): void => {
          if (closedId === targetId) {
            cancel();
          }
        });
    }
    return undefined;
  }

  onComponentTouch(event: BridgeComponentTouchEvent, context: BridgePluginContext): void {
    if (
      !context.isActive() ||
      (event.touch.type !== TouchType.Down && event.touch.type !== TouchType.Move)
    ) {
      return;
    }
    const response = context.invokeNativeSync(
      "move-requested",
      MOVE_REQUESTED_TYPE,
      MOVE_RESPONSE_TYPE,
      { windowId: event.windowId },
    ) as WindowMoveResponse;
    if (typeof response?.startMoving !== "boolean") {
      throw new Error("Invalid window move response");
    }
    if (!response.startMoving || deviceInfo.sdkApiVersion < 14) {
      return;
    }
    try {
      const status = event.window.getWindowStatus();
      if (
        WindowManager.getInstance().isWindowMaximized(event.window) ||
        event.window.getWindowProperties().isFullScreen ||
        status === window.WindowStatusType.FULL_SCREEN
      ) {
        return;
      }
      if (
        event.windowId === 0 &&
        deviceInfo.deviceType !== "2in1" &&
        deviceInfo.deviceType !== "pc" &&
        status !== window.WindowStatusType.FLOATING
      ) {
        return;
      }
    } catch {
      return;
    }
    // The platform needs the current pointer callback to capture subsequent movement.
    event.window.startMoving().catch((error: Error) => {
      hilog.error(DOMAIN, TAG, "Window move failed: %{public}s", String(error));
    });
  }

  override onLifecycle(
    event: BridgeLifecycleEvent,
    context: BridgePluginHookContext,
  ): void | Promise<void> {
    if (event.kind === "ui-context-ready") {
      this.removeCloseInterceptor?.();
      this.removeCloseInterceptor = WindowManager.getInstance().registerCloseRequestInterceptor(
        (windowId: number, targetWindow?: window.Window): boolean => {
          if (!context.isActive()) {
            return false;
          }
          if (windowId === 0 && targetWindow !== undefined) {
            try {
              if (context.getWindow() !== targetWindow) {
                return false;
              }
            } catch {
              return false;
            }
          }
          return this.invokeCloseRequested(windowId, context);
        },
        context.sessionId,
      );
    } else if (event.kind === "ui-context-destroy" || event.kind === "window-stage-destroy") {
      this.removeCloseInterceptor?.();
      this.removeCloseInterceptor = undefined;
    }
  }

  async invokeAsync(
    action: string,
    payload: BridgeTypedValue,
    context: BridgeCallContext,
  ): Promise<BridgeTypedValue> {
    this.assertCallActive(context);

    if (action === "set-status-bar") {
      const request = parseStatusBarRequest(payload);
      const target = await this.resolveTargetWindow(request.windowId, context);
      this.assertCallActive(context);
      await applyWindowStatusBar(target.window, request, context);
      return this.ack(true);
    }

    if (action === "get-window-stack") {
      const request = parseStackRequest(payload);
      const manager = WindowManager.getInstance();
      const aliases: Map<number, number> = new Map();
      for (const id of request.windowIds) {
        try {
          const target = await this.resolveTargetWindowAfterIntake(id, context, (): boolean =>
            manager.isWindowCreationDeferred(id),
          );
          if (target === undefined) {
            continue;
          }
          this.assertCallActive(context);
          aliases.set(target.window.getWindowProperties().id, id);
        } catch (error) {
          this.assertCallActive(context);
          hilog.warn(
            DOMAIN,
            TAG,
            "get-window-stack skipped window %{public}d: %{public}s",
            id,
            String(error),
          );
        }
      }
      if (deviceInfo.sdkApiVersion < 14) {
        throw new Error("get-window-stack requires API 14 or later");
      }
      const ordered = await window.getWindowsByCoordinate(request.displayId);
      this.assertCallActive(context);
      const ids: number[] = [];
      for (const win of ordered) {
        const id = aliases.get(win.getWindowProperties().id);
        if (id !== undefined && !ids.includes(id)) {
          ids.push(id);
        }
      }
      return { typeName: STACK_RESPONSE_TYPE, value: new WindowStackResponse(ids) };
    }

    if (action === "show-prompt-choice") {
      const request = parsePromptChoiceRequest(payload);
      const target = await this.resolveTargetWindow(request.windowId, context);
      this.assertCallActive(context);
      const result = await this.promptChoices.show(
        target.window,
        request,
        context,
        this.subscribePromptTargetClose(target),
      );
      this.assertCallActive(context);
      return { typeName: PROMPT_CHOICE_RESPONSE_TYPE, value: result };
    }

    if (action === "show-prompt") {
      const request = parsePromptDialogRequest(payload);
      const target = await this.resolveTargetWindow(request.windowId, context);
      this.assertCallActive(context);
      const index = await this.prompts.show(
        target.window,
        request,
        context,
        this.subscribePromptTargetClose(target),
      );
      this.assertCallActive(context);
      return { typeName: PROMPT_RESPONSE_TYPE, value: new WindowPromptResponse(index) };
    }

    if (action === "get-avoid-area") {
      const request = parseAvoidAreaRequest(payload);
      const target = await this.resolveTargetWindow(request.windowId, context);
      this.assertCallActive(context);
      try {
        const areaType = request.areaType as window.AvoidAreaType;
        const response = new AvoidAreaResponse(target.window.getWindowAvoidArea(areaType));
        this.assertCallActive(context);
        return { typeName: AVOID_AREA_RESPONSE_TYPE, value: response };
      } catch (error) {
        throw new Error(`Unable to get window avoid area: ${String(error)}`);
      }
    }

    if (action === "set-decorations") {
      const request = parseDecorationsRequest(payload);
      const target = await this.resolveTargetWindow(request.windowId, context);
      this.assertCallActive(context);
      try {
        WindowManager.getInstance().setDecorationsForWindow(
          target.window,
          target.targetWindowId,
          request.decorations,
        );
      } catch (error) {
        throw new Error(`set-decorations failed: window ${request.windowId}: ${String(error)}`);
      }
      this.assertCallActive(context);
      return this.ack(true);
    }

    if (action === "set-fullscreen") {
      const request = parseFullscreenRequest(payload);
      const target = await this.resolveTargetWindow(request.windowId, context);
      this.assertCallActive(context);
      await WindowManager.getInstance().setFullscreenForWindow(
        target.window,
        target.targetWindowId,
        request.on,
        { beforeRun: (): void => this.assertCallActive(context) },
      );
      this.assertCallActive(context);
      return this.ack(true);
    }

    if (action === "set-background-color") {
      return await this.handleSetBackgroundColor(payload, context);
    }

    if (action === "set-blur") {
      const request = parseBlurRequest(payload);
      const target = await this.resolveTargetWindow(request.windowId, context);
      this.assertCallActive(context);
      hilog.info(
        DOMAIN,
        TAG,
        "set-blur: ENTER windowId=%{public}d radius=%{public}f",
        Number(target.targetWindowId),
        request.radius,
      );
      WindowManager.getInstance().applyWindowBlurForWindow(
        target.window,
        target.targetWindowId,
        request.radius,
      );
      this.assertCallActive(context);
      hilog.info(DOMAIN, TAG, "set-blur: applyWindowBlur returned, ack=true");
      return this.ack(true);
    }

    if (action === "focus") {
      return await this.handleFocus(payload, context);
    }

    if (action === "set-focusable") {
      const request = parseFocusableRequest(payload);
      const target = await this.resolveTargetWindow(request.windowId, context);
      this.assertCallActive(context);
      try {
        await target.window.setFocusable(request.focusable);
        this.assertCallActive(context);
        return this.ack(true);
      } catch (error) {
        throw new Error(`setFocusable failed: ${String(error)}`);
      }
    }

    if (action === "set-touchable") {
      const request = parseTouchableRequest(payload);
      const target = await this.resolveTargetWindow(request.windowId, context);
      this.assertCallActive(context);
      try {
        await target.window.setWindowTouchable(request.touchable);
        this.assertCallActive(context);
        return this.ack(true);
      } catch (error) {
        throw new Error(`set-touchable failed: ${String(error)}`);
      }
    }

    if (action === "get-geometry-on-display") {
      const request = parseWindowIdRequest(payload);
      const target = await this.resolveTargetWindow(request.windowId, context);
      this.assertCallActive(context);
      const root =
        request.windowId === 0
          ? context.getRootFrameNode()
          : WindowManager.getInstance().getComponentRoot(target.targetWindowId);
      return {
        typeName: DISPLAY_GEOMETRY_TYPE,
        value: new WindowDisplayGeometry(target.window, root),
      };
    }

    if (action === "set-bounds-on-display") {
      return await this.handleSetBoundsOnDisplay(payload, context);
    }

    if (action === "move-to") {
      const request = parseMoveRequest(payload);
      const manager = WindowManager.getInstance();
      const target = await this.resolveTargetWindowAfterIntake(
        request.windowId,
        context,
        (): boolean =>
          manager.configureDeferredWindow(request.windowId, (options): void => {
            options.x = request.x;
            options.y = request.y;
          }),
      );
      if (target === undefined) {
        return this.ack(true);
      }
      this.assertCallActive(context);
      try {
        await target.window.moveWindowTo(request.x, request.y);
        this.assertCallActive(context);
        return this.ack(true);
      } catch (error) {
        throw new Error(`moveWindowTo failed: ${String(error)}`);
      }
    }

    if (action === "resize") {
      const request = parseResizeRequest(payload);
      const manager = WindowManager.getInstance();
      const target = await this.resolveTargetWindowAfterIntake(
        request.windowId,
        context,
        (): boolean =>
          manager.configureDeferredWindow(request.windowId, (options): void => {
            options.width = request.width;
            options.height = request.height;
          }),
      );
      if (target === undefined) {
        return this.ack(true);
      }
      this.assertCallActive(context);
      try {
        await target.window.resize(request.width, request.height);
        this.assertCallActive(context);
        return this.ack(true);
      } catch (error) {
        throw new Error(`resize failed: ${String(error)}`);
      }
    }

    if (action === "get-client-rects") {
      const request = parseWindowIdRequest(payload);
      const target = await this.resolveTargetWindow(request.windowId, context);
      this.assertCallActive(context);
      try {
        const geom = computeClientGeometry(
          target.window,
          target.targetWindowId,
          WindowManager.getInstance(),
        );
        this.assertCallActive(context);
        return {
          typeName: CLIENT_RECTS_RESPONSE_TYPE,
          value: new WindowClientRectsResponse(geom.outer, geom.client),
        };
      } catch (error) {
        throw new Error(`get-client-rects failed: ${String(error)}`);
      }
    }

    if (action === "resize-inner") {
      const request = parseResizeRequest(payload, "resize-inner");
      const target = await this.resolveTargetWindow(request.windowId, context);
      this.assertCallActive(context);
      try {
        const geom = computeClientGeometry(
          target.window,
          target.targetWindowId,
          WindowManager.getInstance(),
        );
        const targetWidth = request.width + geom.extraWidth;
        const targetHeight = request.height + geom.extraHeight;
        if (targetWidth > MAX_WINDOW_DIMENSION || targetHeight > MAX_WINDOW_DIMENSION) {
          throw new Error(
            `computed outer resize dimensions (${targetWidth}x${targetHeight}) exceed i32::MAX`,
          );
        }
        await target.window.resize(targetWidth, targetHeight);
        this.assertCallActive(context);
        return this.ack(true);
      } catch (error) {
        throw new Error(`resize-inner failed: ${String(error)}`);
      }
    }

    if (action === "get-window-rects") {
      const request = parseWindowIdRequest(payload);
      const target = await this.resolveTargetWindow(request.windowId, context);
      this.assertCallActive(context);
      try {
        const props = target.window.getWindowProperties();
        const outer = copyLegacyRect(props?.windowRect, "windowRect");
        const drawable = copyLegacyRect(props?.drawableRect, "drawableRect");
        this.assertCallActive(context);
        return {
          typeName: RECTS_RESPONSE_TYPE,
          value: new WindowRectsResponse(outer, drawable),
        };
      } catch (error) {
        throw new Error(`get-window-rects failed: ${String(error)}`);
      }
    }

    if (
      action === "minimize" ||
      action === "maximize" ||
      action === "restore" ||
      action === "recover" ||
      action === "show" ||
      action === "destroy-window"
    ) {
      return await this.windowCommand(action, payload, context);
    }

    if (action === "is-maximized" || action === "is-minimized") {
      return await this.windowState(action, payload, context);
    }

    if (action === "set-topmost") {
      const request = parseTopmostRequest(payload);
      const target = await this.resolveTargetWindow(request.windowId, context);
      this.assertCallActive(context);
      try {
        await WindowManager.getInstance().setWindowTopmostForWindow(
          target.window,
          target.targetWindowId,
          request.topmost,
        );
        this.assertCallActive(context);
      } catch (error) {
        throw new Error(`set-topmost failed: ${String(error)}`);
      }
      return this.ack(true);
    }

    if (action === "set-title") {
      const request = parseTitleRequest(payload);
      let target: ResolvedWindowTarget;
      try {
        // Resolve INSIDE error handling: an unknown target window must surface
        // as the tracked "set-title failed: ..." rejection (issue #219 M3
        // contract in examples/api tracked_reject_probe), not as a bare
        // resolve error. The cancellation check stays outside the wrapper, as
        // in the other window actions.
        target = await this.resolveTargetWindow(request.windowId, context);
      } catch (error) {
        throw new Error(`set-title failed: ${String(error)}`);
      }
      this.assertCallActive(context);
      try {
        await WindowManager.getInstance().setWindowTitleForWindow(
          target.window,
          target.targetWindowId,
          request.title,
        );
        this.assertCallActive(context);
      } catch (error) {
        throw new Error(`set-title failed: ${String(error)}`);
      }
      return this.ack(true);
    }

    if (action === "set-limits") {
      const request = parseLimitsRequest(payload, "set-limits");
      const target = await this.resolveTargetWindow(request.windowId, context);
      this.assertCallActive(context);
      try {
        await WindowManager.getInstance().setWindowLimitsForWindow(
          target.window,
          request.minWidth,
          request.minHeight,
          request.maxWidth,
          request.maxHeight,
        );
        this.assertCallActive(context);
      } catch (error) {
        throw new Error(`set-limits failed: ${String(error)}`);
      }
      return this.ack(true);
    }

    if (action === "set-client-limits") {
      return await this.handleSetClientLimits(payload, context);
    }

    if (action === "request-user-attention") {
      const request = parseWindowIdRequest(payload);
      await this.resolveTargetWindow(request.windowId, context);
      this.assertCallActive(context);
      requestUserAttention(request.windowId, context);
      return this.ack(true);
    }

    if (action === "set-ime-position") {
      const request = parseImePositionRequest(payload);
      await this.resolveTargetWindow(request.windowId, context);
      this.assertCallActive(context);
      const response = await setImePosition(request);
      this.assertCallActive(context);
      return { typeName: IME_POSITION_RESPONSE_TYPE, value: response };
    }

    if (action === "set-draggable") {
      const request = parseDraggableRequest(payload);
      if (deviceInfo.sdkApiVersion < 20) {
        throw new Error(`set-draggable requires API20+, current ${deviceInfo.sdkApiVersion}`);
      }
      const target = await this.resolveTargetWindow(request.windowId, context);
      this.assertCallActive(context);
      try {
        await target.window.enableDrag(request.enable);
        this.assertCallActive(context);
        return this.ack(true);
      } catch (error) {
        throw new Error(`set-draggable failed: ${String(error)}`);
      }
    }

    if (action === "set-keep-screen-on") {
      const request = parseFlagRequest(payload);
      const target = await this.resolveTargetWindow(request.windowId, context);
      this.assertCallActive(context);
      await target.window.setWindowKeepScreenOn(request.on);
      this.assertCallActive(context);
      return this.ack(true);
    }

    if (action === "set-resize-by-drag") {
      const request = parseResizeByDragRequest(payload);
      const manager = WindowManager.getInstance();
      const target = await this.resolveTargetWindow(request.windowId, context);
      this.assertCallActive(context);
      const win = target.window;
      try {
        if (this.isAbilityMainWindow(target, context, manager)) {
          if (deviceInfo.sdkApiVersion < 14) {
            throw new Error(
              `setResizeByDragEnabled requires API14+, current ${deviceInfo.sdkApiVersion}`,
            );
          }
          await win.setResizeByDragEnabled(request.enable);
        } else {
          if (deviceInfo.sdkApiVersion < 20) {
            throw new Error(
              `enableDrag requires API20+ for float sub-windows, current ${deviceInfo.sdkApiVersion}`,
            );
          }
          await win.enableDrag(request.enable);
          manager.syncFloatResizableFlag(win, target.targetWindowId, request.enable);
        }
        this.assertCallActive(context);
        return this.ack(true);
      } catch (error) {
        throw new Error(`set-resize-by-drag failed: ${String(error)}`);
      }
    }

    if (action === "get-real-window-id") {
      const request = parseWindowIdRequest(payload);
      const target = await this.resolveTargetWindow(request.windowId, context);
      this.assertCallActive(context);
      const realId = target.window.getWindowProperties().id;
      if (!Number.isInteger(realId) || realId < 1 || realId > MAX_WINDOW_DIMENSION) {
        throw new Error(
          `get-real-window-id: window ${request.windowId} returned invalid id '${realId}'`,
        );
      }
      this.assertCallActive(context);
      return { typeName: REAL_WINDOW_ID_RESPONSE_TYPE, value: new WindowRealIdResponse(realId) };
    }

    if (action === "set-window-icon") {
      const request = parseWindowIconRequest(payload);
      const target = await this.resolveTargetWindow(request.windowId, context);
      this.assertCallActive(context);
      const manager = WindowManager.getInstance();
      const ability = this.isAbilityMainWindow(target, context, manager)
        ? target.targetWindowId === 0
          ? context.abilityContext
          : manager.getAbilityContext(target.targetWindowId)
        : undefined;
      if (!ability) {
        throw new Error("Window icons require a UIAbility window");
      }
      await applyWindowIcon(request, ability, context);
      return this.ack(true);
    }

    if (action === "set-custom-cursor") {
      const request = parseCustomCursor(payload);
      const target = await this.resolveTargetWindow(request.windowId, context);
      this.assertCallActive(context);
      await applyCustomCursor(target.window, request, context);
      return this.ack(true);
    }

    if (action === "set-cursor-icon") {
      const request = parseCursorIconRequest(payload);
      const target = await this.resolveTargetWindow(request.windowId, context);
      this.assertCallActive(context);
      try {
        pointer.setPointerStyleSync(
          target.window.getWindowProperties().id,
          request.style as pointer.PointerStyle,
        );
        this.assertCallActive(context);
        return this.ack(true);
      } catch (error) {
        throw new Error(`set-cursor-icon failed: ${String(error)}`);
      }
    }

    if (action === "set-cursor-visible") {
      const request = parsePointerVisibleRequest(payload);
      let accepted = true;
      try {
        await WindowManager.getInstance().setPointerVisible(request.visible);
      } catch (error) {
        if ((error as BusinessError).code !== 801) {
          throw error as Error;
        }
        accepted = false;
      }
      this.assertCallActive(context);
      return this.ack(accepted);
    }

    if (action === "set-decoration-flags") {
      const request = parseDecorationFlagsRequest(payload);
      const target = await this.resolveTargetWindow(request.windowId, context);
      this.assertCallActive(context);
      try {
        WindowManager.getInstance().setDecorationFlagsForWindow(
          target.window,
          target.targetWindowId,
          request.flags,
        );
        this.assertCallActive(context);
      } catch (error) {
        throw new Error(`set-decoration-flags failed: ${String(error)}`);
      }
      return this.ack(true);
    }

    if (action === "set-privacy-mode") {
      const request = parseWindowPrivacyRequest(payload, this.id, action);
      const target = await this.resolveTargetWindow(request.windowId, context);
      this.assertCallActive(context);
      await target.window.setWindowPrivacyMode(request.enabled);
      this.assertCallActive(context);
      return this.ack(true);
    }

    if (action === "set-shadow") {
      const request = parseShadowRequest(payload, this.id, action);
      const target = await this.resolveTargetWindow(request.windowId, context);
      this.assertCallActive(context);
      const isMain = this.isAbilityMainWindow(target, context, WindowManager.getInstance());
      const accepted = await applyWindowShadow(target.window, isMain, request, context);
      return this.ack(accepted);
    }

    if (action === "get-title-button-rect") {
      const request = parseWindowIdRequest(payload);
      const target = await this.resolveTargetWindow(request.windowId, context);
      this.assertCallActive(context);
      return {
        typeName: TITLE_BUTTON_RECT_RESPONSE_TYPE,
        value: readTitleButtonRect(target.window),
      };
    }

    if (action === "set-input-region") {
      const request = parseInputRegionRequest(payload, this.id, action);
      const target = await this.resolveTargetWindow(request.windowId, context);
      this.assertCallActive(context);
      const rootNode =
        request.windowId === 0
          ? context.getRootFrameNode?.()
          : WindowManager.getInstance().getComponentRoot(target.targetWindowId);
      const accepted = await applyWindowInputRegion(target.window, rootNode, request, context);
      return this.ack(accepted);
    }

    throw new Error(`Unsupported ohos.window action '${action}'`);
  }

  private ack(accepted: boolean): BridgeTypedValue {
    return { typeName: ACKNOWLEDGEMENT_TYPE, value: new BridgeAcknowledgement(accepted) };
  }

  private async handleSetBackgroundColor(
    payload: BridgeTypedValue,
    context: BridgeCallContext,
  ): Promise<BridgeTypedValue> {
    const request = parseColorRequest(payload);
    const manager = WindowManager.getInstance();
    const target = await this.resolveTargetWindowAfterIntake(
      request.windowId,
      context,
      (): boolean =>
        manager.configureDeferredWindow(request.windowId, (options): void => {
          options.transparent = false;
          options.backgroundColor = request.color;
        }),
    );
    if (target === undefined) {
      return this.ack(true);
    }
    this.assertCallActive(context);
    const win = target.window;
    try {
      const color = colorArgbToHex(request.color);
      win.setWindowBackgroundColor(color);
      if (this.isAbilityMainWindow(target, context, manager) && deviceInfo.sdkApiVersion >= 20) {
        try {
          win.setWindowContainerColor(color, manager.inactiveContainerColor(win, request.color));
        } catch (containerError) {
          if ((containerError as BusinessError).code !== 801) {
            throw containerError as Error;
          }
          hilog.debug(
            DOMAIN,
            TAG,
            "setWindowContainerColor unavailable; window background applied",
          );
        }
      }
      this.assertCallActive(context);
      return this.ack(true);
    } catch (error) {
      throw new Error(`set window background failed: ${String(error)}`);
    }
  }

  private async handleFocus(
    payload: BridgeTypedValue,
    context: BridgeCallContext,
  ): Promise<BridgeTypedValue> {
    const request = parseWindowIdRequest(payload);
    const manager = WindowManager.getInstance();
    const target = await this.resolveTargetWindowAfterIntake(
      request.windowId,
      context,
      (): boolean => {
        manager.configureDeferredWindow(request.windowId, (options): void => {
          options.focus = true;
        });
        manager.startDeferredWindowCreation(request.windowId);
        return false;
      },
    );
    if (target === undefined) {
      throw new Error(`Unknown OS window '${request.windowId}' for this plugin instance`);
    }
    this.assertCallActive(context);
    const win = target.window;
    try {
      if (this.isAbilityMainWindow(target, context, manager)) {
        await manager.restoreWindow(target.targetWindowId, {
          window: win,
          onlyIfMinimized: true,
          focus: true,
          beforeRun: (): void => this.assertCallActive(context),
        });
        this.assertCallActive(context);
        if (target.targetWindowId === 0 && deviceInfo.sdkApiVersion >= 12) {
          const lastInteracted = manager.getUserInteractedWindowId();
          if (lastInteracted > 0 && !manager.isUIAbilityMainWindow(lastInteracted)) {
            const targetRealId = win.getWindowProperties().id;
            const sourceRealId = manager.getRealWindowId(lastInteracted);
            if (sourceRealId >= 0 && targetRealId >= 0 && sourceRealId !== targetRealId) {
              await window.shiftAppWindowFocus(sourceRealId, targetRealId);
            }
          }
        }
      } else {
        await manager.serializeOp(
          target.targetWindowId,
          async (): Promise<void> => {
            this.assertCallActive(context);
            // showWindow restores hidden windows and raises independent child
            // windows. For an already-visible sub-window it does not restack
            // (verified on device: setFocus left the window below a
            // later-created sibling), so follow it with raiseToAppTop, which
            // the SDK documents for child windows of the same type under the
            // same parent. Windows whose parent constraint is loosened
            // (independent multi-UIAbility windows) reject it — best-effort.
            if (deviceInfo.sdkApiVersion >= 20) {
              await win.showWindow({ focusOnShow: true });
            } else {
              await win.showWindow();
            }
            if (deviceInfo.sdkApiVersion >= 14) {
              try {
                await win.raiseToAppTop();
              } catch (error) {
                hilog.debug(
                  DOMAIN,
                  TAG,
                  "focus: raiseToAppTop unavailable for %{public}d: %{public}s",
                  target.targetWindowId,
                  String(error),
                );
              }
            }
          },
          win,
        );
      }
      this.assertCallActive(context);
      return this.ack(true);
    } catch (error) {
      throw new Error(`focus failed: ${String(error)}`);
    }
  }

  private async handleSetBoundsOnDisplay(
    payload: BridgeTypedValue,
    context: BridgeCallContext,
  ): Promise<BridgeTypedValue> {
    const request = parseDisplayBounds(payload);
    if (deviceInfo.sdkApiVersion < 15) {
      throw new Error("set-bounds-on-display requires API 15");
    }
    display.getDisplayByIdSync(request.displayId);
    const manager = WindowManager.getInstance();
    const target = await this.resolveTargetWindowAfterIntake(
      request.windowId,
      context,
      (): boolean =>
        manager.configureDeferredWindow(request.windowId, (options): void => {
          options.displayId = request.displayId;
          options.x = request.x;
          options.y = request.y;
          options.width = request.width;
          options.height = request.height;
        }),
    );
    if (target === undefined) {
      return this.ack(true);
    }
    this.assertCallActive(context);
    const win = target.window;
    await manager.serializeOp(
      target.targetWindowId,
      async (): Promise<void> => {
        this.assertCallActive(context);
        await win.moveWindowToGlobal(request.x, request.y, { displayId: request.displayId });
        this.assertCallActive(context);
        await win.resize(request.width, request.height);
      },
      win,
    );
    this.assertCallActive(context);
    return this.ack(true);
  }

  private async handleSetClientLimits(
    payload: BridgeTypedValue,
    context: BridgeCallContext,
  ): Promise<BridgeTypedValue> {
    const request = parseLimitsRequest(payload, "set-client-limits");
    const target = await this.resolveTargetWindow(request.windowId, context);
    this.assertCallActive(context);
    const manager = WindowManager.getInstance();
    try {
      if (
        request.minWidth === 0 &&
        request.minHeight === 0 &&
        request.maxWidth === 0 &&
        request.maxHeight === 0
      ) {
        // Local test instrumentation (manual suite M36 min-size family greps
        // this dispatch line as the product contract; the OK echo logged by
        // WindowManager is the system's post-clamp result).
        hilog.info(
          DOMAIN,
          TAG,
          "set-client-limits %{public}d: clearing all limits -> outer min=0x0 max=0x0",
          request.windowId,
        );
        await manager.setWindowLimitsForWindow(target.window, 0, 0, 0, 0);
      } else {
        const geom = computeClientGeometry(target.window, target.targetWindowId, manager);
        const minW = request.minWidth > 0 ? request.minWidth + geom.extraWidth : 0;
        const minH = request.minHeight > 0 ? request.minHeight + geom.extraHeight : 0;
        const maxW = request.maxWidth > 0 ? request.maxWidth + geom.extraWidth : 0;
        const maxH = request.maxHeight > 0 ? request.maxHeight + geom.extraHeight : 0;
        if (
          minW > MAX_WINDOW_DIMENSION ||
          minH > MAX_WINDOW_DIMENSION ||
          maxW > MAX_WINDOW_DIMENSION ||
          maxH > MAX_WINDOW_DIMENSION
        ) {
          throw new Error(
            `computed outer limits (${minW}x${minH}..${maxW}x${maxH}) exceed i32::MAX`,
          );
        }
        // Local test instrumentation (manual suite M36 min-size family greps
        // this dispatch line as the product contract; the OK echo logged by
        // WindowManager is the system's post-clamp result).
        hilog.info(
          DOMAIN,
          TAG,
          "set-client-limits %{public}d: inner min=%{public}dx%{public}d max=%{public}dx%{public}d chrome=%{public}dx%{public}d -> outer min=%{public}dx%{public}d max=%{public}dx%{public}d",
          request.windowId,
          request.minWidth,
          request.minHeight,
          request.maxWidth,
          request.maxHeight,
          geom.extraWidth,
          geom.extraHeight,
          minW,
          minH,
          maxW,
          maxH,
        );
        await manager.setWindowLimitsForWindow(target.window, minW, minH, maxW, maxH);
      }
      this.assertCallActive(context);
    } catch (error) {
      throw new Error(`set-client-limits failed: ${String(error)}`);
    }
    return this.ack(true);
  }

  private async windowCommand(
    action: string,
    payload: BridgeTypedValue,
    context: BridgeCallContext,
  ): Promise<BridgeTypedValue> {
    const request = parseWindowIdRequest(payload);
    const manager = WindowManager.getInstance();

    if (action === "destroy-window") {
      if (request.windowId === 0) {
        throw new Error("Cannot destroy the main Ability window (id 0)");
      }
      if (!manager.isSessionWindowActive(context.sessionId, request.windowId)) {
        throw new Error(`Unknown OS window '${request.windowId}' for this plugin instance`);
      }
      const canceledDeferred = await manager.cancelDeferredOrWaitForCreation(
        request.windowId,
        (): void => this.assertCallActive(context),
      );
      this.assertCallActive(context);
      if (!canceledDeferred) {
        await manager.destroyWindow(request.windowId);
        this.assertCallActive(context);
      }
      return this.ack(true);
    }

    const target =
      action === "show" || action === "restore"
        ? await this.resolveTargetWindowAfterIntake(request.windowId, context, (): boolean => {
            manager.startDeferredWindowCreation(request.windowId);
            return false;
          })
        : await this.resolveTargetWindow(request.windowId, context);
    if (target === undefined) {
      throw new Error(`Unknown OS window '${request.windowId}' for this plugin instance`);
    }
    this.assertCallActive(context);
    const win = target.window;
    try {
      if (
        action === "restore" ||
        (action === "show" && this.isAbilityMainWindow(target, context, manager))
      ) {
        await manager.restoreWindow(target.targetWindowId, {
          window: win,
          onlyIfMinimized: action === "show",
          beforeRun: (): void => this.assertCallActive(context),
        });
      } else if (action === "minimize") {
        await manager.minimizeTargetWindow(win, target.targetWindowId, {
          beforeRun: (): void => this.assertCallActive(context),
        });
      } else {
        await manager.runSerializedWindowOp(
          target.targetWindowId,
          async (): Promise<void> => {
            this.assertCallActive(context);
            if (action === "maximize") {
              const preMaxRect = manager.capturePreMaximizeRect(win);
              await win.maximize(window.MaximizePresentation.FOLLOW_APP_IMMERSIVE_SETTING);
              manager.restorePreMaximizeRectIfAbsent(win, preMaxRect);
            } else if (action === "recover") {
              const saved = manager.takePreMaximizeRect(win);
              try {
                await win.recover();
              } catch (err) {
                manager.restorePreMaximizeRectIfAbsent(win, saved);
                throw err as Error;
              }
              this.assertCallActive(context);
              await manager.restorePreMaximizeRect(target.targetWindowId, win, saved);
            } else if (action === "show") {
              const focusOnShow = manager.focusOnShow(target.targetWindowId);
              if (deviceInfo.sdkApiVersion >= 20 && focusOnShow !== undefined) {
                await win.showWindow({ focusOnShow });
              } else {
                await win.showWindow();
              }
            }
          },
          win,
        );
      }
      this.assertCallActive(context);
      return this.ack(true);
    } catch (error) {
      throw new Error(`${action} failed: ${String(error)}`);
    }
  }

  private async windowState(
    action: string,
    payload: BridgeTypedValue,
    context: BridgeCallContext,
  ): Promise<BridgeTypedValue> {
    const request = parseWindowIdRequest(payload);
    const target = await this.resolveTargetWindow(request.windowId, context);
    this.assertCallActive(context);
    try {
      const value: boolean =
        action === "is-maximized"
          ? WindowManager.getInstance().isWindowMaximized(target.window)
          : target.window.getWindowStatus() === window.WindowStatusType.MINIMIZE;
      this.assertCallActive(context);
      return { typeName: STATE_RESPONSE_TYPE, value: new WindowStateResponse(value) };
    } catch (error) {
      throw new Error(`${action} failed: ${String(error)}`);
    }
  }

  private async resolveTargetWindow(
    windowId: number,
    context: BridgeCallContext,
  ): Promise<ResolvedWindowTarget> {
    const target = await this.resolveTargetWindowAfterIntake(windowId, context);
    if (target === undefined) {
      throw new Error(`Unknown OS window '${windowId}' for this plugin instance`);
    }
    return target;
  }

  private async resolveTargetWindowAfterIntake(
    windowId: number,
    context: BridgeCallContext,
    afterIntake?: () => boolean,
  ): Promise<ResolvedWindowTarget | undefined> {
    this.assertCallActive(context);
    const manager = WindowManager.getInstance();
    if (windowId === 0) {
      const win = context.getWindow();
      const managedId = manager.findManagedWindowId(win);
      if (managedId !== undefined && manager.isWindowDestroying(managedId)) {
        throw new Error(`Window '${managedId}' is closing`);
      }
      return { window: win, managedId, targetWindowId: managedId ?? 0 };
    }
    if (!manager.isSessionWindowActive(context.sessionId, windowId)) {
      throw new Error(`Unknown OS window '${windowId}' for this plugin instance`);
    }
    if (manager.isWindowDestroying(windowId)) {
      throw new Error(`Window '${windowId}' is closing`);
    }
    if (afterIntake !== undefined) {
      const handled = await manager.waitForWindowCreationAfterIntake(windowId, (): boolean => {
        this.assertCallActive(context);
        return afterIntake();
      });
      this.assertCallActive(context);
      if (handled) {
        return undefined;
      }
    } else {
      await manager.waitForWindowCreation(windowId);
      this.assertCallActive(context);
    }
    if (manager.isWindowDestroying(windowId)) {
      throw new Error(`Window '${windowId}' is closing`);
    }
    const win = manager.getWindow(windowId);
    if (win === undefined) {
      throw new Error(`Unknown OS window '${windowId}' for this plugin instance`);
    }
    return { window: win, managedId: windowId, targetWindowId: windowId };
  }

  private assertCallActive(context: BridgeCallContext): void {
    if (!context.isActive()) {
      throw new Error("Window bridge call is no longer active");
    }
  }

  override async onDispose(): Promise<void> {
    this.removeCloseInterceptor?.();
    this.removeCloseInterceptor = undefined;
    await this.prompts.dispose();
    this.promptChoices.dispose();
  }
}
