import { DefaultXComponent } from "./DefaultXComponent";
import { WINDOW_TITLE_BAR_HEIGHT, WindowTitleBar } from "./WindowTitleBar";
import { getMenuBarPort, MenuBarSlotHost } from "./MenuBarSlot";
import {
  getNavigationPort,
  NavigationBottomSlotHost,
  NavigationTopSlotHost,
} from "./NavigationSlot";
import { invokeNativeBackPressInterceptor } from "../runtime/BackPress";
import { pointer } from "@kit.InputKit";
import { hilog } from "@kit.PerformanceAnalysisKit";
import { BusinessError, deviceInfo } from "@kit.BasicServicesKit";
import { window as arkWindow, CursorController } from "@kit.ArkUI";
import { WindowManager } from "../window/WindowManager";
import { feedCursorFromMouse } from "../helper/cursor_feed";
import { WebviewKeyPolicy } from "../helper/webview_key_policy";
import { DOMAIN } from "../helper/constants";

export const RouteName = "FloatWindow";

@Entry({ routeName: RouteName, storage: LocalStorage.getShared() })
@Component
struct FloatPage {
  // Receive windowId from WindowManager.createSubWindow
  @LocalStorageProp("windowId") windowId: number = 0;
  @LocalStorageProp("nativeModuleName") nativeModuleName: string = "";
  @LocalStorageProp("decorations") decorations: boolean = true;
  @LocalStorageProp("fullscreen") fullscreen: boolean = false;
  // D group: decoration button availability (all available by default). Written by WindowManager.setDecorationFlags.
  @LocalStorageProp("closable") closable: boolean = true;
  @LocalStorageProp("maximizable") maximizable: boolean = true;
  @LocalStorageProp("minimizable") minimizable: boolean = true;
  @LocalStorageProp("resizable") resizable: boolean = true;
  // Window title (set by setWindowTitle → LocalStorage 'title')
  @LocalStorageProp("title") title: string = "";
  @StorageProp("__openharmony_ability_is_desktop__") isDesktop: boolean = false;
  @StorageProp("bridgeSessionId") bridgeSessionId: string = "";
  // Maximize toggle state (local UI state, not persisted)
  @State isMaximized: boolean = false;
  @State private windowFocused: boolean = true;

  // Window control
  private windowClass: arkWindow.Window | null = null;
  private cursorController: CursorController | null = null;
  // Per-window WebView keyboard policy (with_clipboard / with_zoom_hotkeys).
  private webviewKeyPolicy: WebviewKeyPolicy = new WebviewKeyPolicy();

  // Resize tracking
  private startWidth: number = 0;
  private startHeight: number = 0;
  private currentWidth: number = 800;
  private currentHeight: number = 600;

  // Prevent double NAPI notification when window is closed via multiple paths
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
    // System/tao transitions drive the restore icon, including changes that did
    // not originate from the title-bar button.
    // Apps targeting API < 14 receive FULL_SCREEN for maximized windows. Both
    // states need the recover action and must disable floating drag/resize.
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
      // Same fallback as MainPage: re-apply the reset on activation so a
      // missed WINDOW_INACTIVE delivery (e.g. before registration) cannot
      // leave ctrlDown stuck. A modifier still physically held across the
      // focus change stays untracked until it is pressed again — the
      // accepted tradeoff for eliminating the stuck-Ctrl bug.
      this.webviewKeyPolicy.resetModifiers();
    } else if (event === arkWindow.WindowEventType.WINDOW_INACTIVE) {
      this.windowFocused = false;
      // The Ctrl key-up for a modifier held during the focus change is
      // delivered to the newly focused window; leaving ctrlDown set would
      // swallow every later plain zoom/clipboard key in this window.
      this.webviewKeyPolicy.resetModifiers();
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
      return invokeNativeBackPressInterceptor(this.nativeModuleName);
    }
    return false;
  }

  aboutToDisappear(): void {
    const win = this.windowClass;
    this.detachWindowListeners();
    this.windowClass = null;
    // When the OHOS system close button destroys the sub-window,
    // neither the FloatPage × onClick nor the webview onCloseWindow fires.
    // aboutToDisappear is our last chance to notify Rust.
    if (this.closeNotified || win === null || this.windowId <= 0) {
      return;
    }
    const wm = WindowManager.getInstance();
    if (!wm.isCurrentWindow(this.windowId, win)) {
      // Window already removed or replaced by a successor reusing windowId — skip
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
            hilog.info(
              DOMAIN,
              "FloatPage",
              "Got windowClass: left=%{public}d, top=%{public}d, w=%{public}d, h=%{public}d",
              rect.left,
              rect.top,
              this.currentWidth,
              this.currentHeight,
            );
          } catch (e) {
            hilog.error(DOMAIN, "FloatPage", "Failed to get window rect: %{public}s", String(e));
          }
          // Forward Float/NativeWindowAbility system window status transitions
          // through WindowManager -> ApplicationLifecycle.windowStageEventCallback.onWindowStatusChange.
          try {
            this.windowClass.on("windowStatusChange", this.onWindowStatusChange);
            this.onWindowStatusChange(this.windowClass.getWindowStatus());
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
        // recover(), rather than the main-window-only restore(), returns a
        // maximized Float window to its saved floating bounds.
        WindowManager.getInstance().recoverWindow(this.windowId);
      } else {
        WindowManager.getInstance()
          .maximizeWindow(this.windowId)
          .catch((error: ESObject) => {
            hilog.warn(DOMAIN, "FloatPage", "maximize failed: %{public}s", String(error));
          });
      }
      // The system status callback updates the icon after the operation succeeds.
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
    // Check closable flag BEFORE anything else (must precede notifyWindowCloseRequested
    // so blocked closes never trigger the Rust close event chain).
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
      // Notify Rust event loop before destroying the OHOS window so
      // WindowCloseRequested → SubWindowClosed cleanup runs deterministically.
      wm.notifyWindowCloseRequested(this.windowId);
      await wm.closeWindow(this.windowId);
      hilog.info(DOMAIN, "FloatPage", "Window %{public}d destroyed and cleaned up", this.windowId);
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
        // The floating window draws its own title controls. Keep them above the
        // menubar, matching the main window's system title bar and menubar order.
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

        // Native windows need their own menu host and accelerator registry even
        // when the shared library was built for the mobile device class. The
        // menu host stays empty if the application has not supplied any menus.
        // Preserve the existing decoration gate for webview-only float windows.
        if (this.nativeModuleName.length > 0 || (this.isDesktop && this.decorations)) {
          MenuBarSlotHost({ windowId: this.windowId });
        }
        NavigationTopSlotHost({ windowId: this.windowId })
        Stack() {
          DefaultXComponent({ moduleName: this.nativeModuleName, windowId: this.windowId })
            .width("100%")
            .height("100%")
        }
        .layoutWeight(1)
        .width("100%")
        NavigationBottomSlotHost({ windowId: this.windowId })
      }
      .width("100%")
      .height("100%")
      .backgroundColor(Color.Transparent)

      // Desktop resize handles remain available without decorations in floating mode.
      if (this.isDesktop && this.windowClass && this.resizable && !this.isMaximized) {
        // Right edge resize handle (offset below the title bar so it never overlaps close button)
        Column() {
          if (this.decorations && !this.fullscreen) {
            Blank().height(WINDOW_TITLE_BAR_HEIGHT);
          }
          Row()
            .width(6)
            .layoutWeight(1)
            .backgroundColor(Color.Transparent)
            .onHover((isHover: boolean) => {
              if (isHover) {
                this.cursorController?.setCursor(pointer.PointerStyle.WEST_EAST);
              } else {
                this.cursorController?.restoreDefault();
              }
            })
            .gesture(
              PanGesture({ direction: PanDirection.Horizontal })
                .onActionStart(() => {
                  this.sampleWindowSize();
                })
                .onActionUpdate((event: GestureEvent) => {
                  if (!this.windowClass) return;
                  try {
                    const deltaX = this.getUIContext().vp2px(event.offsetX);
                    this.currentWidth = Math.round(Math.max(200, this.startWidth + deltaX));
                    this.windowClass
                      .resize(this.currentWidth, this.currentHeight)
                      .catch((e: ESObject) => {
                        hilog.error(
                          DOMAIN,
                          "FloatPage",
                          "Right resize failed: w=%{public}d, h=%{public}d, err=%{public}s",
                          this.currentWidth,
                          this.currentHeight,
                          String(e),
                        );
                      });
                  } catch (e) {
                    hilog.error(
                      DOMAIN,
                      "FloatPage",
                      "Right resize failed: w=%{public}d, h=%{public}d, err=%{public}s",
                      this.currentWidth,
                      this.currentHeight,
                      String(e),
                    );
                  }
                }),
            )
        }
        .width(6)
        .height("100%")
        .position({ right: 0 })
        .hitTestBehavior(HitTestMode.Transparent);

        // Bottom edge resize handle
        Row()
          .width("100%")
          .height(6)
          .position({ bottom: 0 })
          .backgroundColor(Color.Transparent)
          .onHover((isHover: boolean) => {
            if (isHover) {
              this.cursorController?.setCursor(pointer.PointerStyle.NORTH_SOUTH);
            } else {
              this.cursorController?.restoreDefault();
            }
          })
          .gesture(
            PanGesture({ direction: PanDirection.Vertical })
              .onActionStart(() => {
                this.sampleWindowSize();
              })
              .onActionUpdate((event: GestureEvent) => {
                if (!this.windowClass) return;
                try {
                  const deltaY = this.getUIContext().vp2px(event.offsetY);
                  this.currentHeight = Math.round(Math.max(150, this.startHeight + deltaY));
                  this.windowClass
                    .resize(this.currentWidth, this.currentHeight)
                    .catch((e: ESObject) => {
                      hilog.error(
                        DOMAIN,
                        "FloatPage",
                        "Bottom resize failed: w=%{public}d, h=%{public}d, err=%{public}s",
                        this.currentWidth,
                        this.currentHeight,
                        String(e),
                      );
                    });
                } catch (e) {
                  hilog.error(
                    DOMAIN,
                    "FloatPage",
                    "Bottom resize failed: w=%{public}d, h=%{public}d, err=%{public}s",
                    this.currentWidth,
                    this.currentHeight,
                    String(e),
                  );
                }
              }),
          );

        // Bottom-right corner resize handle
        Row()
          .width(12)
          .height(12)
          .position({ right: 0, bottom: 0 })
          .backgroundColor(Color.Transparent)
          .onHover((isHover: boolean) => {
            if (isHover) {
              this.cursorController?.setCursor(pointer.PointerStyle.NORTH_WEST_SOUTH_EAST);
            } else {
              this.cursorController?.restoreDefault();
            }
          })
          .gesture(
            PanGesture({ direction: PanDirection.All })
              .onActionStart(() => {
                this.sampleWindowSize();
              })
              .onActionUpdate((event: GestureEvent) => {
                if (!this.windowClass) return;
                try {
                  const ui = this.getUIContext();
                  const deltaX = ui.vp2px(event.offsetX);
                  const deltaY = ui.vp2px(event.offsetY);
                  this.currentWidth = Math.round(Math.max(200, this.startWidth + deltaX));
                  this.currentHeight = Math.round(Math.max(150, this.startHeight + deltaY));
                  this.windowClass
                    .resize(this.currentWidth, this.currentHeight)
                    .catch((e: ESObject) => {
                      hilog.error(
                        DOMAIN,
                        "FloatPage",
                        "Corner resize failed: w=%{public}d, h=%{public}d, err=%{public}s",
                        this.currentWidth,
                        this.currentHeight,
                        String(e),
                      );
                    });
                } catch (e) {
                  hilog.error(
                    DOMAIN,
                    "FloatPage",
                    "Corner resize failed: w=%{public}d, h=%{public}d, err=%{public}s",
                    this.currentWidth,
                    this.currentHeight,
                    String(e),
                  );
                }
              }),
          );
      }
    }
    .width("100%")
    .height("100%")
    .backgroundColor(Color.Transparent)
    .onKeyPreIme((event: KeyEvent) => {
      if (!this.isCurrentWindow()) {
        return false;
      }
      // with_clipboard(false) / with_zoom_hotkeys(false) are WebView settings
      // independent of menus: consume the shortcuts here so Float windows that
      // never attach a menu (no MenuBarPort registered) keep the documented
      // clipboard/zoom blocking. See webview_key_policy.ets.
      this.webviewKeyPolicy.trackModifiers(event);
      if (this.webviewKeyPolicy.shouldBlock(event, this.windowId)) {
        return true;
      }
      // Menu key handling — accelerator dispatch, ESC fullscreen recover, and
      // a second, idempotent pass of the clipboard / zoom flag policy — lives
      // in the menu plugin's MenuBarPort implementation (MenuBarSlot.ets
      // seam). The page policy above runs first.
      const menuPort = getMenuBarPort(this.windowClass!);
      if (menuPort !== null && menuPort.onKeyPreIme(event, this.windowId)) {
        return true;
      }
      return false;
    })
    // Track user touch for tray menu window targeting (D8: migrated from DefaultXComponent).
    // ArkUI onTouch bubbles from child to parent, covering MenuBarComponent + webview + drag bars.
    // Note: Web component may internally consume some touch events (scroll/zoom).
    // If webview touch tracking is unreliable, add onTouch to DefaultXComponent as fallback.
    // onTouch does not compete with Gesture (PanGesture for drag/resize), confirmed by ArkUI docs.
    .onTouch((event: TouchEvent) => {
      if (event.type === TouchType.Down && this.isCurrentWindow()) {
        try {
          WindowManager.getInstance().setUserInteractedWindow(this.windowId);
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
        feedCursorFromMouse(this.bridgeSessionId, this.windowId, event);
      }
    });
  }
}
