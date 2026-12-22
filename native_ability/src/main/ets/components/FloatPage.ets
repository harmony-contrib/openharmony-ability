import { DefaultXComponent } from "./DefaultXComponent";
import { WINDOW_TITLE_BAR_HEIGHT, WindowTitleBar } from "./WindowTitleBar";
import { MenuBarSlotHost } from "./MenuBarSlot";
import { getNavigationPort, NavigationSlotHost } from "./NavigationSlot";
import { pointer } from "@kit.InputKit";
import { hilog } from "@kit.PerformanceAnalysisKit";
import { BusinessError, deviceInfo } from "@kit.BasicServicesKit";
import { window as arkWindow, CursorController } from "@kit.ArkUI";
import { WindowManager } from "../window/WindowManager";
import { dispatchWindowKeyPreIme } from "../window/WindowKeyInterceptorRegistry";
import { NativeModuleLoader } from "../runtime/NativeModuleLoader";
import { BridgeHostRegistry } from "../bridge/BridgeHost";
import { feedCursorFromMouse } from "../helper/cursor_feed";
import { DOMAIN } from "../helper/constants";

export const RouteName = "FloatWindow";

type ResizeAxis = "right" | "bottom" | "corner";

@Component
struct WindowResizeHandle {
  @Prop axis: ResizeAxis = "right";
  @Prop topInset: number = 0;
  cursorController: CursorController | null = null;
  onResizeStart: () => void = (): void => {};
  onResizeDelta: (axis: ResizeAxis, offsetX: number, offsetY: number) => void = (): void => {};

  private pointerStyle(): pointer.PointerStyle {
    if (this.axis === "right") return pointer.PointerStyle.WEST_EAST;
    if (this.axis === "bottom") return pointer.PointerStyle.NORTH_SOUTH;
    return pointer.PointerStyle.NORTH_WEST_SOUTH_EAST;
  }

  private panDirection(): PanDirection {
    if (this.axis === "right") return PanDirection.Horizontal;
    if (this.axis === "bottom") return PanDirection.Vertical;
    return PanDirection.All;
  }

  private handleHover(isHover: boolean): void {
    if (isHover) {
      this.cursorController?.setCursor(this.pointerStyle());
    } else {
      this.cursorController?.restoreDefault();
    }
  }

  build() {
    if (this.axis === "right") {
      Column() {
        if (this.topInset > 0) {
          Blank().height(this.topInset);
        }
        Row()
          .width(6)
          .layoutWeight(1)
          .backgroundColor(Color.Transparent)
          .onHover((isHover: boolean) => this.handleHover(isHover))
          .gesture(
            PanGesture({ direction: this.panDirection() })
              .onActionStart(() => this.onResizeStart())
              .onActionUpdate((event: GestureEvent) =>
                this.onResizeDelta("right", event.offsetX, event.offsetY),
              ),
          )
      }
      .width(6)
      .height("100%")
      .position({ right: 0 })
      .hitTestBehavior(HitTestMode.Transparent);
    } else if (this.axis === "bottom") {
      Row()
        .width("100%")
        .height(6)
        .position({ bottom: 0 })
        .backgroundColor(Color.Transparent)
        .onHover((isHover: boolean) => this.handleHover(isHover))
        .gesture(
          PanGesture({ direction: this.panDirection() })
            .onActionStart(() => this.onResizeStart())
            .onActionUpdate((event: GestureEvent) =>
              this.onResizeDelta("bottom", event.offsetX, event.offsetY),
            ),
        );
    } else {
      Row()
        .width(12)
        .height(12)
        .position({ right: 0, bottom: 0 })
        .backgroundColor(Color.Transparent)
        .onHover((isHover: boolean) => this.handleHover(isHover))
        .gesture(
          PanGesture({ direction: this.panDirection() })
            .onActionStart(() => this.onResizeStart())
            .onActionUpdate((event: GestureEvent) =>
              this.onResizeDelta("corner", event.offsetX, event.offsetY),
            ),
        );
    }
  }
}

@Entry({ routeName: RouteName, storage: LocalStorage.getShared() })
@Component
struct FloatPage {
  @LocalStorageProp("windowId") windowId: number = 0;
  @LocalStorageProp("nativeModuleName") nativeModuleName: string = "";
  @LocalStorageProp("decorations") decorations: boolean = true;
  @LocalStorageProp("fullscreen") fullscreen: boolean = false;
  @LocalStorageProp("closable") closable: boolean = true;
  @LocalStorageProp("maximizable") maximizable: boolean = true;
  @LocalStorageProp("minimizable") minimizable: boolean = true;
  @LocalStorageProp("resizable") resizable: boolean = true;
  @LocalStorageProp("title") title: string = "";
  @StorageProp("__openharmony_ability_is_desktop__") isDesktop: boolean = false;
  @LocalStorageProp("bridgeSessionId") bridgeSessionId: string = "";
  @State isMaximized: boolean = false;
  @State private windowFocused: boolean = true;

  private windowClass: arkWindow.Window | null = null;
  private cursorController: CursorController | null = null;
  private startWidth: number = 0;
  private startHeight: number = 0;
  private currentWidth: number = 800;
  private currentHeight: number = 600;
  private closeNotified: boolean = false;

  private isCurrentWindow(): boolean {
    if (this.windowClass === null || this.windowId <= 0) {
      return false;
    }
    try {
      return WindowManager.getInstance().isCurrentWindow(this.windowId, this.windowClass);
    } catch {
      return false;
    }
  }

  private onWindowStatusChange = (status: arkWindow.WindowStatusType): void => {
    if (!this.isCurrentWindow()) {
      return;
    }
    this.isMaximized =
      status === arkWindow.WindowStatusType.MAXIMIZE ||
      status === arkWindow.WindowStatusType.FULL_SCREEN;
    WindowManager.getInstance().notifyWindowStatusChange(this.windowId, status);
  };

  private onWindowEvent = (event: arkWindow.WindowEventType): void => {
    if (!this.isCurrentWindow()) {
      return;
    }
    if (event === arkWindow.WindowEventType.WINDOW_ACTIVE) {
      this.windowFocused = true;
    } else if (event === arkWindow.WindowEventType.WINDOW_INACTIVE) {
      this.windowFocused = false;
    }
  };

  private detachWindowListeners(): void {
    try {
      this.windowClass?.off("windowStatusChange", this.onWindowStatusChange);
    } catch (error) {
      hilog.warn(DOMAIN, "FloatPage", "Detach window status listener: %{public}s", String(error));
    }
    try {
      this.windowClass?.off("windowEvent", this.onWindowEvent);
    } catch (error) {
      hilog.warn(DOMAIN, "FloatPage", "Detach window focus listener: %{public}s", String(error));
    }
  }

  onBackPress(): boolean {
    if (!this.isCurrentWindow()) {
      return false;
    }
    try {
      const win = this.windowClass!;
      const navPort = getNavigationPort(win);
      if (navPort?.onBackPress?.(this.windowId) === true) {
        return true;
      }
    } catch {}
    if (this.nativeModuleName.length > 0) {
      return NativeModuleLoader.invokeBackPressInterceptor(this.nativeModuleName);
    }
    return false;
  }

  aboutToDisappear(): void {
    const win = this.windowClass;
    this.detachWindowListeners();
    this.windowClass = null;
    if (this.closeNotified || win === null || this.windowId <= 0) {
      return;
    }
    const wm = WindowManager.getInstance();
    if (!wm.isCurrentWindow(this.windowId, win)) {
      return;
    }
    hilog.info(
      DOMAIN,
      "FloatPage",
      "aboutToDisappear: system close detected for window %{public}d",
      this.windowId,
    );
    this.closeNotified = true;
    try {
      wm.notifyWindowCloseRequested(this.windowId);
      wm.removeWindow(this.windowId, win);
    } catch (e) {
      hilog.error(
        DOMAIN,
        "FloatPage",
        "aboutToDisappear cleanup failed for window %{public}d: %{public}s",
        this.windowId,
        String(e),
      );
    }
  }

  private startMoveFromTitle(event: TouchEvent): void {
    if (event.type !== TouchType.Down || this.isMaximized || deviceInfo.sdkApiVersion < 14) {
      return;
    }
    try {
      this.windowClass?.startMoving()?.catch((err: BusinessError) => {
        hilog.warn(DOMAIN, "FloatPage", "startMoving failed: %{public}s", String(err));
      });
    } catch (err) {
      hilog.warn(DOMAIN, "FloatPage", "startMoving exception: %{public}s", String(err));
    }
  }

  private sampleWindowSize(): void {
    this.startWidth = this.currentWidth;
    this.startHeight = this.currentHeight;
    if (!this.windowClass) {
      return;
    }
    try {
      const rect = this.windowClass.getWindowProperties().windowRect;
      if (rect.width > 0) {
        this.startWidth = rect.width;
        this.currentWidth = rect.width;
      }
      if (rect.height > 0) {
        this.startHeight = rect.height;
        this.currentHeight = rect.height;
      }
    } catch (e) {
      hilog.warn(DOMAIN, "FloatPage", "Failed to sample window rect: %{public}s", String(e));
    }
  }

  private applyResizeDelta(axis: ResizeAxis, offsetX: number, offsetY: number): void {
    if (!this.windowClass) return;
    try {
      const ui = this.getUIContext();
      if (axis === "right" || axis === "corner") {
        this.currentWidth = Math.round(Math.max(200, this.startWidth + ui.vp2px(offsetX)));
      }
      if (axis === "bottom" || axis === "corner") {
        this.currentHeight = Math.round(Math.max(150, this.startHeight + ui.vp2px(offsetY)));
      }
      this.windowClass.resize(this.currentWidth, this.currentHeight).catch((e: ESObject) => {
        hilog.error(
          DOMAIN,
          "FloatPage",
          "Resize(%{public}s) failed: w=%{public}d, h=%{public}d, err=%{public}s",
          axis,
          this.currentWidth,
          this.currentHeight,
          String(e),
        );
      });
    } catch (e) {
      hilog.error(
        DOMAIN,
        "FloatPage",
        "Resize(%{public}s) failed: w=%{public}d, h=%{public}d, err=%{public}s",
        axis,
        this.currentWidth,
        this.currentHeight,
        String(e),
      );
    }
  }

  aboutToAppear(): void {
    hilog.info(DOMAIN, "FloatPage", "=== FloatPage aboutToAppear START ===");
    hilog.info(DOMAIN, "FloatPage", "Received windowId: %{public}d", this.windowId);

    if (this.windowId <= 0) {
      hilog.error(
        DOMAIN,
        "FloatPage",
        "Invalid windowId: %{public}d. FloatPage requires windowId > 0.",
        this.windowId,
      );
      return;
    }

    try {
      const ui = this.getUIContext();
      const winName = ui.getWindowName();
      if (winName) {
        this.windowClass = arkWindow.findWindow(winName);
        if (this.windowClass) {
          try {
            const rect = this.windowClass.getWindowProperties().windowRect;
            if (rect.width > 0) this.currentWidth = rect.width;
            if (rect.height > 0) this.currentHeight = rect.height;
          } catch (e) {
            hilog.error(DOMAIN, "FloatPage", "Failed to get window rect: %{public}s", String(e));
          }
          try {
            this.windowClass.on("windowStatusChange", this.onWindowStatusChange);
            const initialStatus = this.windowClass.getWindowStatus();
            if (initialStatus !== arkWindow.WindowStatusType.UNDEFINED) {
              this.onWindowStatusChange(initialStatus);
            }
          } catch (e) {
            hilog.warn(
              DOMAIN,
              "FloatPage",
              "windowStatusChange registration failed: %{public}s",
              String(e),
            );
          }
          try {
            this.windowClass.on("windowEvent", this.onWindowEvent);
            this.windowFocused = this.windowClass.isFocused();
          } catch (error) {
            hilog.warn(
              DOMAIN,
              "FloatPage",
              "Window focus tracking failed: %{public}s",
              String(error),
            );
          }
        } else {
          hilog.error(
            DOMAIN,
            "FloatPage",
            "findWindow returned null for name: %{public}s",
            winName,
          );
        }
      }
    } catch (e) {
      hilog.error(DOMAIN, "FloatPage", "Failed to get windowClass: %{public}s", String(e));
    }

    try {
      this.cursorController = this.getUIContext().getCursorController();
    } catch (e) {
      hilog.warn(DOMAIN, "FloatPage", "Failed to get CursorController: %{public}s", String(e));
    }
  }

  private minimizeWindow(): void {
    if (!this.isCurrentWindow()) {
      return;
    }
    try {
      WindowManager.getInstance().minimizeWindow(this.windowId);
    } catch (error) {
      hilog.warn(DOMAIN, "FloatPage", "minimize failed: %{public}s", String(error));
    }
  }

  private toggleMaximize(): void {
    if (!this.isCurrentWindow()) {
      return;
    }
    try {
      if (this.isMaximized) {
        WindowManager.getInstance().recoverWindow(this.windowId);
      } else {
        WindowManager.getInstance()
          .maximizeWindow(this.windowId)
          .catch((error: ESObject) => {
            hilog.warn(DOMAIN, "FloatPage", "maximize failed: %{public}s", String(error));
          });
      }
    } catch (error) {
      hilog.warn(DOMAIN, "FloatPage", "maximize/restore failed: %{public}s", String(error));
    }
  }

  private async closeWindow(): Promise<void> {
    hilog.info(DOMAIN, "FloatPage", "Close button clicked for window %{public}d", this.windowId);
    if (this.closeNotified || !this.isCurrentWindow()) {
      return;
    }
    const wm = WindowManager.getInstance();
    if (!wm.getDecorationFlag(this.windowId, "closable")) {
      hilog.warn(
        DOMAIN,
        "FloatPage",
        "Close blocked: closable flag not set (window %{public}d)",
        this.windowId,
      );
      return;
    }
    if (wm.requestWindowClose(this.windowId, this.windowClass ?? undefined)) {
      return;
    }
    this.closeNotified = true;
    try {
      wm.notifyWindowCloseRequested(this.windowId);
      await wm.closeWindow(this.windowId);
    } catch (e) {
      if (this.isCurrentWindow()) {
        this.closeNotified = false;
      }
      hilog.error(
        DOMAIN,
        "FloatPage",
        "Failed to close window %{public}d: %{public}s",
        this.windowId,
        String(e),
      );
    }
  }

  build() {
    Stack() {
      Column() {
        if (this.windowClass && this.decorations && !this.fullscreen) {
          WindowTitleBar({
            windowId: this.windowId,
            title: this.title,
            windowFocused: this.windowFocused,
            maximized: this.isMaximized,
            minimizable: this.minimizable,
            maximizable: this.maximizable,
            closable: this.closable,
            onDrag: (event: TouchEvent) => this.startMoveFromTitle(event),
            onMinimize: () => this.minimizeWindow(),
            onMaximize: () => this.toggleMaximize(),
            onClose: () => {
              this.closeWindow();
            },
          });
        }
        if (this.nativeModuleName.length > 0 || (this.isDesktop && this.decorations)) {
          MenuBarSlotHost({ windowId: this.windowId });
        }
        NavigationSlotHost({ windowId: this.windowId, slotPosition: "top" })
        Stack() {
          DefaultXComponent({
            moduleName: this.nativeModuleName,
            windowId: this.windowId,
            sessionIdProp: this.bridgeSessionId,
          })
            .width("100%")
            .height("100%")
        }
        .layoutWeight(1)
        .width("100%")
        NavigationSlotHost({ windowId: this.windowId, slotPosition: "bottom" })
      }
      .width("100%")
      .height("100%")
      .backgroundColor(Color.Transparent)

      if (this.isDesktop && this.windowClass && this.resizable && !this.isMaximized) {
        WindowResizeHandle({
          axis: "right",
          topInset: this.decorations && !this.fullscreen ? WINDOW_TITLE_BAR_HEIGHT : 0,
          cursorController: this.cursorController,
          onResizeStart: () => this.sampleWindowSize(),
          onResizeDelta: (axis: ResizeAxis, ox: number, oy: number) =>
            this.applyResizeDelta(axis, ox, oy),
        });
        WindowResizeHandle({
          axis: "bottom",
          cursorController: this.cursorController,
          onResizeStart: () => this.sampleWindowSize(),
          onResizeDelta: (axis: ResizeAxis, ox: number, oy: number) =>
            this.applyResizeDelta(axis, ox, oy),
        });
        WindowResizeHandle({
          axis: "corner",
          cursorController: this.cursorController,
          onResizeStart: () => this.sampleWindowSize(),
          onResizeDelta: (axis: ResizeAxis, ox: number, oy: number) =>
            this.applyResizeDelta(axis, ox, oy),
        });
      }
    }
    .width("100%")
    .height("100%")
    .backgroundColor(Color.Transparent)
    .onKeyPreIme((event: KeyEvent): boolean => {
      if (!this.isCurrentWindow()) {
        return false;
      }
      return dispatchWindowKeyPreIme(this.windowClass, event, this.windowId);
    })
    .onTouch((event: TouchEvent) => {
      if (event.type === TouchType.Down && this.isCurrentWindow()) {
        try {
          WindowManager.getInstance().setUserInteractedWindow(
            this.windowId,
            this.windowClass ?? undefined,
          );
        } catch (e) {
          hilog.warn(
            DOMAIN,
            "FloatPage",
            "onTouch: WindowManager not ready: %{public}s",
            String(e),
          );
        }
      }
    })
    .onMouse((event: MouseEvent) => {
      if (
        (event.action === MouseAction.Move || event.action === MouseAction.Press) &&
        this.isCurrentWindow()
      ) {
        const sessionId =
          this.bridgeSessionId ||
          BridgeHostRegistry.findActiveSessionIdForModule(this.nativeModuleName);
        feedCursorFromMouse(sessionId, this.windowId, event);
      }
    });
  }
}
