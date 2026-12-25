import window from "@ohos.window";
import { hilog } from "@kit.PerformanceAnalysisKit";
import { ApplicationLifecycle } from "./type";
import { BridgeHostRegistry, ComponentWindowChannel } from "../bridge/BridgeHost";
import { DOMAIN, MAIN_WINDOW_ID } from "../helper/constants";
import { WindowManager } from "../window/WindowManager";
import {
  WindowAvoidAreaEventWrap,
  WindowFocusEventWrap,
  WindowRectEventWrap,
} from "../window/WindowEventTypes";
import { ProcessInitializer } from "./ProcessInitializer";

/**
 * Session-level window event forwarder used after the main `NativeAbility` hands the bridge
 * session off to surviving independent UIAbility windows (or while that handoff is in progress).
 *
 * `WindowEventObserver` belongs to the `NativeAbility` instance and is detached once the main
 * stage goes away, leaving surviving window events without a subscriber. This forwarder
 * subscribes to the process-wide `WindowManager` event hub instead, filters by the session's
 * managed window ids, and delivers to the session's `ApplicationLifecycle`s registered in
 * `ProcessInitializer`.
 *
 * `attach` is idempotent and synchronous; the owning `WindowEventObserver` must be detached
 * first so each event is delivered exactly once. `detach` removes every subscription.
 */
export class SessionWindowEvents {
  private static sessionId: string = "";
  private static attached: boolean = false;
  private static cleanups: Array<() => void> = [];

  static isAttached(): boolean {
    return SessionWindowEvents.attached;
  }

  static attach(sessionId: string): void {
    if (!sessionId) {
      return;
    }
    if (SessionWindowEvents.attached) {
      if (SessionWindowEvents.sessionId === sessionId) {
        return;
      }
      SessionWindowEvents.detach();
    }
    const wm = WindowManager.tryGetInstance();
    if (wm === null) {
      hilog.warn(
        DOMAIN,
        "SessionWindowEvents",
        "attach skipped: WindowManager is not initialized (session %{public}s)",
        sessionId,
      );
      return;
    }
    SessionWindowEvents.sessionId = sessionId;
    SessionWindowEvents.attached = true;
    const sid = sessionId;

    const onRect = (wrapped: WindowRectEventWrap): void => {
      try {
        if (
          wrapped.windowId > 0 &&
          !BridgeHostRegistry.ownsManagedWindowId(sid, wrapped.windowId)
        ) {
          return;
        }
        SessionWindowEvents.forEachSessionLifecycle(
          sid,
          (lifecycle: ApplicationLifecycle): void => {
            if (wrapped.isCurrent !== undefined && !wrapped.isCurrent()) {
              return;
            }
            lifecycle.windowStageEventCallback.onWindowRectChange(wrapped);
          },
        );
      } catch (e) {
        SessionWindowEvents.logError("rect", e);
      }
    };
    wm.registerRectChangeCallback(onRect);
    SessionWindowEvents.cleanups.push((): void => wm.unregisterRectChangeCallback(onRect));

    const onFocus = (wrapped: WindowFocusEventWrap): void => {
      try {
        if (
          wrapped.windowId > 0 &&
          !BridgeHostRegistry.ownsManagedWindowId(sid, wrapped.windowId)
        ) {
          return;
        }
        const copy: WindowFocusEventWrap = { windowId: wrapped.windowId, focused: wrapped.focused };
        const deliver = (lifecycle: ApplicationLifecycle): void => {
          if (typeof lifecycle.windowStageEventCallback.onWindowFocusChange === "function") {
            lifecycle.windowStageEventCallback.onWindowFocusChange(copy);
          }
        };
        if (wrapped.windowId === MAIN_WINDOW_ID) {
          const mainWin = wm.getWindow(MAIN_WINDOW_ID);
          if (mainWin === undefined) {
            return;
          }
          if (wrapped.sourceWindow !== undefined && wrapped.sourceWindow !== mainWin) {
            return;
          }
          for (const lifecycle of SessionWindowEvents.collectMainWindowRecipients(
            sid,
            mainWin,
            "focus",
          )) {
            try {
              deliver(lifecycle);
            } catch (e) {
              SessionWindowEvents.logError("focus", e);
            }
          }
          return;
        }
        SessionWindowEvents.forEachSessionLifecycle(sid, deliver);
      } catch (e) {
        SessionWindowEvents.logError("focus", e);
      }
    };
    wm.registerFocusChangeCallback(onFocus);
    SessionWindowEvents.cleanups.push((): void => wm.unregisterFocusChangeCallback(onFocus));

    const onAvoid = (wrapped: WindowAvoidAreaEventWrap): void => {
      try {
        if (
          wrapped.windowId > 0 &&
          !BridgeHostRegistry.ownsManagedWindowId(sid, wrapped.windowId)
        ) {
          return;
        }
        SessionWindowEvents.forEachSessionLifecycle(
          sid,
          (lifecycle: ApplicationLifecycle): void => {
            lifecycle.windowStageEventCallback.onAvoidAreaChange(wrapped);
          },
        );
      } catch (e) {
        SessionWindowEvents.logError("avoid-area", e);
      }
    };
    wm.registerAvoidAreaChangeCallback(onAvoid);
    SessionWindowEvents.cleanups.push((): void => wm.unregisterAvoidAreaChangeCallback(onAvoid));

    const onClosed = (closedWindowId: number): void => {
      try {
        if (closedWindowId > 0 && !BridgeHostRegistry.ownsManagedWindowId(sid, closedWindowId)) {
          return;
        }
        SessionWindowEvents.forEachSessionLifecycle(
          sid,
          (lifecycle: ApplicationLifecycle): void => {
            if (typeof lifecycle.windowStageEventCallback.onSubWindowClosed === "function") {
              lifecycle.windowStageEventCallback.onSubWindowClosed(closedWindowId);
            }
          },
        );
      } catch (e) {
        SessionWindowEvents.logError("window-closed", e);
      }
    };
    wm.registerWindowClosedCallback(onClosed);
    SessionWindowEvents.cleanups.push((): void => wm.unregisterWindowClosedCallback(onClosed));

    const onCloseReq = (closingWindowId: number): void => {
      try {
        if (closingWindowId > 0 && !BridgeHostRegistry.ownsManagedWindowId(sid, closingWindowId)) {
          return;
        }
        SessionWindowEvents.forEachSessionLifecycle(
          sid,
          (lifecycle: ApplicationLifecycle): void => {
            if (typeof lifecycle.windowStageEventCallback.onWindowCloseRequested === "function") {
              lifecycle.windowStageEventCallback.onWindowCloseRequested(closingWindowId);
            }
          },
        );
      } catch (e) {
        SessionWindowEvents.logError("window-close-requested", e);
      }
    };
    wm.registerWindowCloseRequestedCallback(onCloseReq);
    SessionWindowEvents.cleanups.push((): void =>
      wm.unregisterWindowCloseRequestedCallback(onCloseReq),
    );

    const onStatus = (targetWindowId: number, statusType: number): void => {
      try {
        if (targetWindowId > 0 && !BridgeHostRegistry.ownsManagedWindowId(sid, targetWindowId)) {
          return;
        }
        if (targetWindowId === MAIN_WINDOW_ID) {
          const mainWin = wm.getWindow(MAIN_WINDOW_ID);
          if (mainWin !== undefined) {
            for (const lifecycle of SessionWindowEvents.collectMainWindowRecipients(
              sid,
              mainWin,
              "status",
            )) {
              SessionWindowEvents.deliverStatus(lifecycle, targetWindowId, statusType);
            }
            return;
          }
        }
        SessionWindowEvents.forEachSessionLifecycle(
          sid,
          (lifecycle: ApplicationLifecycle): void => {
            SessionWindowEvents.deliverStatus(lifecycle, targetWindowId, statusType);
          },
        );
      } catch (e) {
        SessionWindowEvents.logError("window-status", e);
      }
    };
    wm.registerWindowStatusChangeCallback(onStatus);
    SessionWindowEvents.cleanups.push((): void =>
      wm.unregisterWindowStatusChangeCallback(onStatus),
    );
  }

  static detach(sessionId?: string): void {
    if (!SessionWindowEvents.attached) {
      return;
    }
    if (sessionId !== undefined && sessionId !== SessionWindowEvents.sessionId) {
      return;
    }
    const cleanups = SessionWindowEvents.cleanups.splice(0);
    SessionWindowEvents.sessionId = "";
    SessionWindowEvents.attached = false;
    for (const cleanup of cleanups) {
      try {
        cleanup();
      } catch (e) {
        SessionWindowEvents.logError("detach", e);
      }
    }
  }

  private static forEachSessionLifecycle(
    sessionId: string,
    handler: (lifecycle: ApplicationLifecycle) => void,
  ): void {
    const moduleNames = BridgeHostRegistry.getSessionModuleNames(sessionId);
    const lifecycles = ProcessInitializer.getLifecycles();
    for (const moduleName of moduleNames) {
      const lifecycle = lifecycles.get(moduleName);
      if (lifecycle === undefined) {
        continue;
      }
      try {
        handler(lifecycle);
      } catch (e) {
        SessionWindowEvents.logError(`lifecycle callback (${moduleName})`, e);
      }
    }
  }

  /**
   * Session-level equivalent of `NativeAbility.collectMainWindowRecipients` for window events
   * carrying the main-window id (0): modules whose component is bound to another window are
   * skipped unless they have no channel for the event on that window.
   */
  private static collectMainWindowRecipients(
    sessionId: string,
    mainWin: window.Window,
    channel: ComponentWindowChannel,
  ): ApplicationLifecycle[] {
    const recipients: ApplicationLifecycle[] = [];
    const moduleNames = BridgeHostRegistry.getSessionModuleNames(sessionId);
    const lifecycles = ProcessInitializer.getLifecycles();
    for (const moduleName of moduleNames) {
      const lifecycle = lifecycles.get(moduleName);
      if (lifecycle === undefined) {
        continue;
      }
      const info = BridgeHostRegistry.getComponentWindowBindingInfo(sessionId, moduleName);
      if (!info.bound) {
        recipients.push(lifecycle);
      } else if (info.window === mainWin && !info.hasChannel(channel)) {
        recipients.push(lifecycle);
      }
    }
    return recipients;
  }

  private static deliverStatus(
    lifecycle: ApplicationLifecycle,
    targetWindowId: number,
    statusType: number,
  ): void {
    try {
      if (typeof lifecycle.windowStageEventCallback.onWindowStatusChange === "function") {
        lifecycle.windowStageEventCallback.onWindowStatusChange(targetWindowId, statusType);
      }
    } catch (e) {
      SessionWindowEvents.logError("window-status", e);
    }
  }

  private static logError(operation: string, e: ESObject): void {
    const error = e as Error;
    hilog.error(
      DOMAIN,
      "SessionWindowEvents",
      "%{public}s callback error: %{public}s",
      operation,
      `${String(e)}\n${error.stack ?? ""}`,
    );
  }
}
