import { hilog } from "@kit.PerformanceAnalysisKit";
import { BridgeHostRegistry } from "../bridge/BridgeHost";
import { DOMAIN } from "../helper/constants";
import {
  clearSessionNativeMouseTracked,
  notifyPrimaryStagePromoted,
  PrimaryStagePromotedTarget,
} from "../helper/cursor_feed";
import { NativeModuleLoader } from "../runtime/NativeModuleLoader";
import { WindowManager } from "../window/WindowManager";
import { ProcessInitializer } from "./ProcessInitializer";
import { SessionWindowEvents } from "./SessionWindowEvents";
import { ApplicationLifecycle, BridgeEmptyLifecyclePayload } from "./type";

/**
 * Final bridge session teardown when no UIAbility stage remains in the process.
 *
 * After the main Ability hands the session off to a surviving independent window, the
 * surviving `NativeWindowAbility` instances own the session. When the last one is destroyed,
 * this coordinator performs the final teardown (ability-destroy lifecycle, bridge release,
 * render disposal, storage reset). Idempotent per session id.
 *
 * Process-wide lookups (`findActiveSessionId`) assume the single-active-session invariant
 * enforced by Rust (`begin_bridge_session` rejects a second active session per module).
 */
export class SessionTeardown {
  private static readonly finalizing: Set<string> = new Set();
  private static readonly finalized: Set<string> = new Set();

  /**
   * Called by `NativeWindowAbility.onWindowStageDestroy` after its stage is unregistered.
   * Finalizes the active session only when no UIAbility stage is left.
   */
  static maybeFinalize(): void {
    const wm = WindowManager.tryGetInstance();
    if (wm !== null && (wm.hasLiveUIAbilityWindows() || wm.hasAnyUIAbilityStage())) {
      return;
    }
    const sessionId = BridgeHostRegistry.findActiveSessionId();
    if (!sessionId) {
      return;
    }
    void SessionTeardown.finalize(sessionId);
  }

  /**
   * Propagates a primary-stage reselection that happened when a promoted primary independent
   * window closed while other survivors remain (`WindowManager.unregisterUIAbilityStage` returned
   * the new primary id). Mirrors the handoff rebind: bridge hosts, `ProcessInitializer` context
   * mapping, and Rust readiness/mouse observers all move to the new primary stage.
   */
  static propagatePrimaryPromotion(promotedWindowId: number): void {
    const wm = WindowManager.tryGetInstance();
    if (wm === null) {
      hilog.warn(
        DOMAIN,
        "SessionTeardown",
        "propagatePrimaryPromotion skipped: WindowManager is not initialized (promoted=%{public}d)",
        promotedWindowId,
      );
      return;
    }
    if (BridgeHostRegistry.isProcessExiting()) {
      hilog.info(
        DOMAIN,
        "SessionTeardown",
        "propagatePrimaryPromotion skipped: process is exiting (promoted=%{public}d)",
        promotedWindowId,
      );
      return;
    }
    const sessionId = BridgeHostRegistry.findActiveSessionId();
    if (!sessionId) {
      hilog.info(
        DOMAIN,
        "SessionTeardown",
        "propagatePrimaryPromotion skipped: no active session (promoted=%{public}d)",
        promotedWindowId,
      );
      return;
    }
    const primaryId = wm.getPrimaryWindowId();
    const context = wm.getPrimaryContext();
    const stage = wm.getPrimaryStage();
    if (primaryId !== Number(promotedWindowId) || context === undefined || stage === undefined) {
      hilog.info(
        DOMAIN,
        "SessionTeardown",
        "propagatePrimaryPromotion skipped: primary no longer matches promoted stage (promoted=%{public}d, primary=%{public}d, hasContext=%{public}s, hasStage=%{public}s)",
        promotedWindowId,
        primaryId,
        String(context !== undefined),
        String(stage !== undefined),
      );
      return;
    }
    // Idempotent: make sure the session-level window event forwarder is attached (it may already
    // have been attached during handoff / main stage destroy).
    SessionWindowEvents.attach(sessionId);
    void (async (): Promise<void> => {
      // Update the ProcessInitializer context mapping and snapshot the lifecycle targets before
      // rebindPrimary delivers plugin lifecycle so plugins observe the new primary context/stage.
      const moduleNames = BridgeHostRegistry.getSessionModuleNames(sessionId);
      const lifecycles = ProcessInitializer.getLifecycles();
      const targets: PrimaryStagePromotedTarget[] = [];
      for (const moduleName of moduleNames) {
        const lifecycle = lifecycles.get(moduleName);
        if (lifecycle === undefined) {
          continue;
        }
        ProcessInitializer.rebindPrimaryContext(moduleName, context, stage);
        targets.push({
          moduleName,
          onPrimaryStagePromoted: (windowId: number, nativeWindowId: number): boolean | void =>
            lifecycle.windowStageEventCallback.onPrimaryStagePromoted?.(windowId, nativeWindowId),
        });
      }
      try {
        await BridgeHostRegistry.rebindPrimary(sessionId, primaryId, context, stage);
      } catch (e) {
        hilog.warn(
          DOMAIN,
          "SessionTeardown",
          "propagatePrimaryPromotion: rebindPrimary failed for %{public}s: %{public}s",
          sessionId,
          String(e),
        );
        return;
      }
      if (!BridgeHostRegistry.isSessionActive(sessionId)) {
        hilog.info(
          DOMAIN,
          "SessionTeardown",
          "propagatePrimaryPromotion: session %{public}s is no longer active; skipping promotion notify",
          sessionId,
        );
        return;
      }
      // A newer promotion (another survivor close or a handoff) owns the session if the primary
      // moved while this async rebind was awaiting; do not promote stale readiness in Rust.
      if (wm.getPrimaryWindowId() !== primaryId || wm.getPrimaryStage() !== stage) {
        hilog.info(
          DOMAIN,
          "SessionTeardown",
          "propagatePrimaryPromotion: primary changed while rebinding (target=%{public}d, now=%{public}d); skipping promotion notify",
          primaryId,
          wm.getPrimaryWindowId(),
        );
        return;
      }
      let nativeWindowId = 0;
      try {
        const nativeId = wm.getPrimaryWindow()?.getWindowProperties().id;
        if (typeof nativeId === "number" && Number.isFinite(nativeId) && nativeId > 0) {
          nativeWindowId = Math.floor(nativeId);
        }
      } catch {}
      notifyPrimaryStagePromoted(
        sessionId,
        primaryId,
        nativeWindowId,
        targets,
        (error: Error): void => {
          hilog.error(
            DOMAIN,
            "SessionTeardown",
            "propagatePrimaryPromotion: onPrimaryStagePromoted callback error: %{public}s",
            String(error),
          );
        },
      );
      hilog.info(
        DOMAIN,
        "SessionTeardown",
        "Primary stage promoted on survivor close: id=%{public}d (session %{public}s)",
        primaryId,
        sessionId,
      );
    })().catch((e: Error): void => {
      hilog.error(
        DOMAIN,
        "SessionTeardown",
        "propagatePrimaryPromotion failed for %{public}s: %{public}s",
        sessionId,
        String(e),
      );
    });
  }

  static async finalize(sessionId: string): Promise<void> {
    if (!sessionId) return;
    if (SessionTeardown.finalizing.has(sessionId) || SessionTeardown.finalized.has(sessionId)) {
      return;
    }
    SessionTeardown.finalizing.add(sessionId);
    let completed = false;
    try {
      // No window events may reach the session lifecycles once final teardown begins.
      SessionWindowEvents.detach(sessionId);
      // Another path (e.g. the main NativeAbility final teardown) may already be closing it.
      if (!BridgeHostRegistry.isSessionActive(sessionId)) {
        return;
      }
      hilog.info(DOMAIN, "SessionTeardown", "Finalizing bridge session %{public}s", sessionId);
      BridgeHostRegistry.markProcessExiting();
      BridgeHostRegistry.beginClosing(sessionId);
      const moduleNames = BridgeHostRegistry.getSessionModuleNames(sessionId);
      const lifecycles = ProcessInitializer.getLifecycles();
      const sessionLifecycles: Array<[string, ApplicationLifecycle]> = [];
      for (const moduleName of moduleNames) {
        const lifecycle = lifecycles.get(moduleName);
        if (lifecycle === undefined) continue;
        sessionLifecycles.push([moduleName, lifecycle]);
      }
      for (const pair of sessionLifecycles) {
        try {
          pair[1].windowStageEventCallback.onAbilityDestroy();
        } catch (e) {
          hilog.error(
            DOMAIN,
            "SessionTeardown",
            "onAbilityDestroy failed for %{public}s: %{public}s",
            pair[0],
            String(e),
          );
        }
      }
      await Promise.all(
        moduleNames.map(
          (moduleName: string): Promise<void> =>
            BridgeHostRegistry.emitLifecycle(sessionId, moduleName, {
              kind: "ability-destroy",
              payload: new BridgeEmptyLifecyclePayload(),
            }).catch((e: Error): void => {
              hilog.error(
                DOMAIN,
                "SessionTeardown",
                "bridge lifecycle 'ability-destroy' failed for %{public}s: %{public}s",
                moduleName,
                String(e),
              );
            }),
        ),
      );
      for (const moduleName of moduleNames) {
        const module = NativeModuleLoader.getLoaded(moduleName);
        if (module === undefined) continue;
        try {
          module.disposeAllRenders();
        } catch {}
        try {
          module.disposeBridge(`${sessionId}:${moduleName}`);
        } catch (e) {
          hilog.warn(
            DOMAIN,
            "SessionTeardown",
            "disposeBridge failed for %{public}s: %{public}s",
            moduleName,
            String(e),
          );
        }
      }
      for (const pair of sessionLifecycles) {
        ProcessInitializer.forgetLifecycle(pair[0], pair[1]);
      }
      clearSessionNativeMouseTracked(sessionId);
      try {
        if (AppStorage.get<string>("bridgeSessionId") === sessionId) {
          AppStorage.setOrCreate("bridgeSessionId", "");
          AppStorage.set("bridgeSessionId", "");
        }
      } catch {}
      await BridgeHostRegistry.dispose(sessionId);
      completed = true;
    } catch (e) {
      hilog.error(
        DOMAIN,
        "SessionTeardown",
        "finalize failed for %{public}s: %{public}s",
        sessionId,
        String(e),
      );
    } finally {
      SessionTeardown.finalizing.delete(sessionId);
      // Only latch `finalized` after a successful teardown; a failed/early-returned attempt must
      // stay retryable (e.g. a later maybeFinalize call).
      if (completed) {
        SessionTeardown.finalized.add(sessionId);
      }
    }
  }
}
