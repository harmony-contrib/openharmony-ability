import window from "@ohos.window";
import { hilog } from "@kit.PerformanceAnalysisKit";
import { ApplicationLifecycle } from "../ability/type";
import { ComponentWindowChannel } from "../bridge/BridgeComponentHost";
import { getMenuBarPort } from "../components/MenuBarRegistry";
import { clearWindowNativeMouseTracked } from "../helper/cursor_feed";
import { DOMAIN, MAIN_WINDOW_ID } from "../helper/constants";
import { WindowManager } from "./WindowManager";
import {
  WindowSizeEventWrap,
  WindowRectEventWrap,
  WindowFocusEventWrap,
  WindowAvoidAreaEventWrap,
} from "./WindowEventTypes";
import {
  buildRectEventWrapFromSnapshot,
  readActiveWindowAvoidAreas,
  readWindowRectSample,
  readWindowRectSnapshot,
} from "./WindowRectSampler";

export interface WindowObserverHost {
  getSessionId: () => string;
  ownsManagedWindow: (windowId: number) => boolean;
  isStageCurrent: (generation: number) => boolean;
  forEachLifecycle: (handler: (lifecycle: ApplicationLifecycle) => void) => void;
  collectMainWindowRecipients: (
    mainWin: window.Window,
    channel: ComponentWindowChannel,
    includeChannelFallback?: boolean,
  ) => ApplicationLifecycle[];
  getFallbackMainWindow: () => window.Window | undefined;
  onWindowStageEvent: (event: window.WindowStageEventType) => void;
  logCallbackError: (error: ESObject) => void;
}

/**
 * Owns WindowManager callback registrations and main-window event subscriptions for a
 * `NativeAbility` session so `NativeAbility` focuses on Ability lifecycle orchestration.
 */
export class WindowEventObserver {
  private readonly host: WindowObserverHost;
  private observedWindowStage?: window.WindowStage;
  private observedMainWindow?: window.Window;
  private mainSizeListener?: (size: window.Size) => void;
  private mainRectListener?: (options: window.RectChangeOptions) => void;
  private mainAvoidAreaListener?: (options: window.AvoidAreaOptions) => void;
  private mainKeyboardListener?: (height: number) => void;
  private mainStatusListener?: (statusType: window.WindowStatusType) => void;
  private wmAttached?: WindowManager;
  private wmCallbackCleanups: (() => void)[] = [];

  private readonly stageEventHandler = (event: window.WindowStageEventType): void => {
    if (this.observedWindowStage === undefined) {
      return;
    }
    this.host.onWindowStageEvent(event);
  };

  constructor(host: WindowObserverHost) {
    this.host = host;
  }

  getObservedMainWindow(): window.Window | undefined {
    return this.observedMainWindow;
  }

  attachWindowManagerCallbacks(wm: WindowManager): void {
    if (this.wmCallbackCleanups.length > 0) {
      if (this.wmAttached === wm) {
        return;
      }
      this.detachWindowManagerCallbacks();
    }
    this.wmAttached = wm;
    const onRect = (wrapped: WindowRectEventWrap): void => {
      if (wrapped.windowId > 0 && !this.host.ownsManagedWindow(wrapped.windowId)) {
        return;
      }
      this.host.forEachLifecycle((lifecycle) => {
        if (wrapped.isCurrent !== undefined && !wrapped.isCurrent()) {
          return;
        }
        lifecycle.windowStageEventCallback.onWindowRectChange(wrapped);
      });
    };
    wm.registerRectChangeCallback(onRect);
    this.wmCallbackCleanups.push((): void => wm.unregisterRectChangeCallback(onRect));

    const onFocus = (wrapped: WindowFocusEventWrap): void => {
      if (wrapped.windowId > 0 && !this.host.ownsManagedWindow(wrapped.windowId)) {
        return;
      }
      const copy: WindowFocusEventWrap = { windowId: wrapped.windowId, focused: wrapped.focused };
      const deliver = (lifecycle: ApplicationLifecycle): void => {
        if (typeof lifecycle.windowStageEventCallback.onWindowFocusChange === "function") {
          lifecycle.windowStageEventCallback.onWindowFocusChange(copy);
        }
      };
      if (wrapped.windowId === MAIN_WINDOW_ID) {
        const own = this.observedMainWindow ?? this.host.getFallbackMainWindow();
        if (!own || (wrapped.sourceWindow && wrapped.sourceWindow !== own)) return;
        for (const lifecycle of this.host.collectMainWindowRecipients(own, "focus")) {
          try {
            deliver(lifecycle);
          } catch (e) {
            this.host.logCallbackError(e);
          }
        }
        return;
      }
      this.host.forEachLifecycle(deliver);
    };
    wm.registerFocusChangeCallback(onFocus);
    this.wmCallbackCleanups.push((): void => wm.unregisterFocusChangeCallback(onFocus));

    const onAvoid = (wrapped: WindowAvoidAreaEventWrap): void => {
      if (wrapped.windowId > 0 && !this.host.ownsManagedWindow(wrapped.windowId)) {
        return;
      }
      this.host.forEachLifecycle((lifecycle) =>
        lifecycle.windowStageEventCallback.onAvoidAreaChange(wrapped),
      );
    };
    wm.registerAvoidAreaChangeCallback(onAvoid);
    this.wmCallbackCleanups.push((): void => wm.unregisterAvoidAreaChangeCallback(onAvoid));

    const onClosed = (closedWindowId: number): void => {
      if (closedWindowId > 0 && !this.host.ownsManagedWindow(closedWindowId)) {
        return;
      }
      this.host.forEachLifecycle((lifecycle) => {
        if (typeof lifecycle.windowStageEventCallback.onSubWindowClosed === "function") {
          lifecycle.windowStageEventCallback.onSubWindowClosed(closedWindowId);
        }
      });
    };
    wm.registerWindowClosedCallback(onClosed);
    this.wmCallbackCleanups.push((): void => wm.unregisterWindowClosedCallback(onClosed));

    const onCloseReq = (closingWindowId: number): void => {
      if (closingWindowId > 0 && !this.host.ownsManagedWindow(closingWindowId)) {
        return;
      }
      this.host.forEachLifecycle((lifecycle) => {
        if (typeof lifecycle.windowStageEventCallback.onWindowCloseRequested === "function") {
          lifecycle.windowStageEventCallback.onWindowCloseRequested(closingWindowId);
        }
      });
    };
    wm.registerWindowCloseRequestedCallback(onCloseReq);
    this.wmCallbackCleanups.push((): void => wm.unregisterWindowCloseRequestedCallback(onCloseReq));

    const onStatus = (targetWindowId: number, statusType: number): void => {
      if (targetWindowId > 0 && !this.host.ownsManagedWindow(targetWindowId)) {
        return;
      }
      if (targetWindowId === MAIN_WINDOW_ID) {
        const mainWin = this.observedMainWindow ?? wm.getWindow(MAIN_WINDOW_ID);
        if (mainWin) {
          for (const lifecycle of this.host.collectMainWindowRecipients(mainWin, "status")) {
            this.deliverStatus(lifecycle, targetWindowId, statusType);
          }
          return;
        }
      }
      this.host.forEachLifecycle((lifecycle) =>
        this.deliverStatus(lifecycle, targetWindowId, statusType),
      );
    };
    wm.registerWindowStatusChangeCallback(onStatus);
    this.wmCallbackCleanups.push((): void => wm.unregisterWindowStatusChangeCallback(onStatus));
  }

  attachWindowStageListener(windowStage: window.WindowStage): void {
    try {
      this.observedWindowStage = windowStage;
      windowStage.on("windowStageEvent", this.stageEventHandler);
    } catch (e) {
      hilog.error(DOMAIN, "WindowEventObserver", "windowStage.on failed: %{public}s", String(e));
    }
  }

  attachMainWindowListeners(
    win: window.Window,
    wm: WindowManager,
    stageGen: number,
    mainNativeWindowId: number,
  ): void {
    this.observedMainWindow = win;

    const sizeListener = (size: window.Size): void => {
      if (!this.host.isStageCurrent(stageGen)) return;
      for (const lifecycle of this.host.collectMainWindowRecipients(win, "size")) {
        try {
          const wrapped: WindowSizeEventWrap = {
            windowId: 0,
            width: size.width,
            height: size.height,
          };
          lifecycle.windowStageEventCallback.onWindowSizeChange(wrapped);
        } catch (e) {
          this.host.logCallbackError(e);
        }
      }
    };
    try {
      win.on("windowSizeChange", sizeListener);
      this.mainSizeListener = sizeListener;
    } catch (e) {
      hilog.warn(
        DOMAIN,
        "WindowEventObserver",
        "windowSizeChange registration failed: %{public}s",
        String(e),
      );
    }

    const rectListener = (options: window.RectChangeOptions): void => {
      if (!this.host.isStageCurrent(stageGen)) return;
      const knownMainId = mainNativeWindowId > 0 ? mainNativeWindowId : undefined;
      const recipients = this.host.collectMainWindowRecipients(win, "rect");
      const notifyRecover = (id?: number): void => {
        if (!wm.onSystemWindowRecover(win)) return;
        try {
          getMenuBarPort(win, id ?? knownMainId, false)?.onMenubarVisibility(MAIN_WINDOW_ID, true);
        } catch {}
      };
      if (recipients.length === 0) {
        if (options.reason === window.RectChangeReason.RECOVER) notifyRecover();
        return;
      }
      const sample = readWindowRectSample(win);
      if (options.reason === window.RectChangeReason.RECOVER) notifyRecover(sample.id);
      const wrapped = buildRectEventWrapFromSnapshot(
        0,
        options.reason,
        options.rect,
        sample.snapshot,
      );
      for (const lifecycle of recipients) {
        try {
          lifecycle.windowStageEventCallback.onWindowRectChange(this.cloneRectEvent(wrapped));
        } catch (e) {
          this.host.logCallbackError(e);
        }
      }
    };
    try {
      win.on("windowRectChange", rectListener);
      this.mainRectListener = rectListener;
      wm.setMainWindowRectSubscribed(win, true);
    } catch (e) {
      hilog.warn(
        DOMAIN,
        "WindowEventObserver",
        "windowRectChange registration failed: %{public}s",
        String(e),
      );
    }

    const avoidAreaListener = (options: window.AvoidAreaOptions): void => {
      if (!this.host.isStageCurrent(stageGen)) return;
      for (const lifecycle of this.host.collectMainWindowRecipients(win, "avoid-area")) {
        try {
          const wrapped: WindowAvoidAreaEventWrap = {
            windowId: 0,
            type: options.type,
            area: options.area,
          };
          lifecycle.windowStageEventCallback.onAvoidAreaChange(wrapped);
        } catch (e) {
          this.host.logCallbackError(e);
        }
      }
    };
    try {
      win.on("avoidAreaChange", avoidAreaListener);
      this.mainAvoidAreaListener = avoidAreaListener;
      this.seedMainWindowAvoidAreas(win);
    } catch (e) {
      hilog.warn(
        DOMAIN,
        "WindowEventObserver",
        "avoidAreaChange registration failed: %{public}s",
        String(e),
      );
    }

    const keyboardListener = (height: number): void => {
      if (!this.host.isStageCurrent(stageGen)) return;
      for (const lifecycle of this.host.collectMainWindowRecipients(win, "keyboard")) {
        try {
          lifecycle.keyboardEventCallback.onKeyboardHeightChange(height);
        } catch (e) {
          this.host.logCallbackError(e);
        }
      }
    };
    try {
      win.on("keyboardHeightChange", keyboardListener);
      this.mainKeyboardListener = keyboardListener;
    } catch (e) {
      hilog.warn(
        DOMAIN,
        "WindowEventObserver",
        "keyboardHeightChange registration failed: %{public}s",
        String(e),
      );
    }

    try {
      const statusListener = (statusType: window.WindowStatusType): void => {
        if (!this.host.isStageCurrent(stageGen)) return;
        for (const lifecycle of this.host.collectMainWindowRecipients(win, "status")) {
          this.deliverStatus(lifecycle, MAIN_WINDOW_ID, statusType);
        }
      };
      win.on("windowStatusChange", statusListener);
      this.mainStatusListener = statusListener;
      const initialStatus = win.getWindowStatus();
      if (initialStatus !== window.WindowStatusType.UNDEFINED) {
        for (const lifecycle of this.host.collectMainWindowRecipients(win, "status", false)) {
          this.deliverStatus(lifecycle, MAIN_WINDOW_ID, initialStatus);
        }
      }
    } catch (e) {
      hilog.warn(
        DOMAIN,
        "WindowEventObserver",
        "windowStatusChange registration failed: %{public}s",
        String(e),
      );
    }
  }

  seedMainWindowRect(seedWindow: window.Window): void {
    const recipients = this.host.collectMainWindowRecipients(seedWindow, "rect", false);
    if (recipients.length === 0) {
      return;
    }
    const snapshot = readWindowRectSnapshot(seedWindow);
    if (!snapshot) {
      return;
    }
    for (const lifecycle of recipients) {
      try {
        const wrapped: WindowRectEventWrap = {
          windowId: 0,
          reason: window.RectChangeReason.UNDEFINED,
          rect: {
            left: snapshot.rect.left,
            top: snapshot.rect.top,
            width: snapshot.rect.width,
            height: snapshot.rect.height,
          },
          drawable:
            snapshot.drawable !== undefined
              ? {
                  left: snapshot.drawable.left,
                  top: snapshot.drawable.top,
                  width: snapshot.drawable.width,
                  height: snapshot.drawable.height,
                }
              : undefined,
        };
        lifecycle.windowStageEventCallback.onWindowRectChange(wrapped);
      } catch (e) {
        this.host.logCallbackError(e);
      }
    }
  }

  seedMainWindowAvoidAreas(seedWindow: window.Window): void {
    const recipients = this.host.collectMainWindowRecipients(seedWindow, "avoid-area", false);
    if (recipients.length === 0) {
      return;
    }
    const snapshots = readActiveWindowAvoidAreas(seedWindow);
    if (snapshots.length === 0) {
      return;
    }
    for (const snap of snapshots) {
      for (const lifecycle of recipients) {
        try {
          const wrapped: WindowAvoidAreaEventWrap = {
            windowId: 0,
            type: snap.type,
            area: snap.area,
          };
          lifecycle.windowStageEventCallback.onAvoidAreaChange(wrapped);
        } catch (e) {
          this.host.logCallbackError(e);
        }
      }
    }
  }

  private detachWindowManagerCallbacks(): void {
    this.wmAttached = undefined;
    for (const cleanup of this.wmCallbackCleanups.splice(0)) {
      cleanup();
    }
  }

  /**
   * Detaches WindowStage and main-window listeners while keeping WindowManager
   * managed-window callbacks attached so surviving independent windows still
   * report close and lifecycle events while the NativeAbility session is alive.
   */
  detachStageListeners(): void {
    const wm = WindowManager.tryGetInstance();
    const sessionId = this.host.getSessionId();
    if (sessionId) {
      clearWindowNativeMouseTracked(sessionId, MAIN_WINDOW_ID);
    }
    const windowStage = this.observedWindowStage;
    this.observedWindowStage = undefined;
    if (windowStage !== undefined) {
      try {
        windowStage.off("windowStageEvent", this.stageEventHandler);
      } catch {}
    }
    const mainWin = this.observedMainWindow;
    this.observedMainWindow = undefined;
    if (mainWin === undefined) {
      return;
    }
    if (this.mainSizeListener !== undefined) {
      try {
        mainWin.off("windowSizeChange", this.mainSizeListener);
      } catch {}
      this.mainSizeListener = undefined;
    }
    if (this.mainRectListener !== undefined) {
      try {
        mainWin.off("windowRectChange", this.mainRectListener);
      } catch {}
      this.mainRectListener = undefined;
      wm?.setMainWindowRectSubscribed(mainWin, false);
    }
    if (this.mainAvoidAreaListener !== undefined) {
      try {
        mainWin.off("avoidAreaChange", this.mainAvoidAreaListener);
      } catch {}
      this.mainAvoidAreaListener = undefined;
    }
    if (this.mainKeyboardListener !== undefined) {
      try {
        mainWin.off("keyboardHeightChange", this.mainKeyboardListener);
      } catch {}
      this.mainKeyboardListener = undefined;
    }
    if (this.mainStatusListener !== undefined) {
      try {
        mainWin.off("windowStatusChange", this.mainStatusListener);
      } catch {}
      this.mainStatusListener = undefined;
    }
  }

  detach(): void {
    this.detachWindowManagerCallbacks();
    this.detachStageListeners();
  }

  private deliverStatus(
    lifecycle: ApplicationLifecycle,
    targetWindowId: number,
    statusType: number,
  ): void {
    try {
      if (typeof lifecycle.windowStageEventCallback.onWindowStatusChange === "function") {
        lifecycle.windowStageEventCallback.onWindowStatusChange(targetWindowId, statusType);
      }
    } catch (e) {
      this.host.logCallbackError(e);
    }
  }

  private cloneRectEvent(wrapped: WindowRectEventWrap): WindowRectEventWrap {
    return {
      windowId: wrapped.windowId,
      reason: wrapped.reason,
      rect: {
        left: wrapped.rect.left,
        top: wrapped.rect.top,
        width: wrapped.rect.width,
        height: wrapped.rect.height,
      },
      drawable: wrapped.drawable
        ? {
            left: wrapped.drawable.left,
            top: wrapped.drawable.top,
            width: wrapped.drawable.width,
            height: wrapped.drawable.height,
          }
        : undefined,
    };
  }
}
