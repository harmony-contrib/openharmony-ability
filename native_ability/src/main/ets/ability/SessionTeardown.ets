import { hilog } from "@kit.PerformanceAnalysisKit";
import { BridgeHostRegistry } from "../bridge/BridgeHost";
import { DOMAIN } from "../helper/constants";
import { clearSessionNativeMouseTracked } from "../helper/cursor_feed";
import { NativeModuleLoader } from "../runtime/NativeModuleLoader";
import { WindowManager } from "../window/WindowManager";
import { ProcessInitializer } from "./ProcessInitializer";
import { ApplicationLifecycle, BridgeEmptyLifecyclePayload } from "./type";

/**
 * Final bridge session teardown when no UIAbility stage remains in the process.
 *
 * After the main Ability hands the session off to a surviving independent window, the
 * surviving `NativeWindowAbility` instances own the session. When the last one is destroyed,
 * this coordinator performs the final teardown (ability-destroy lifecycle, bridge release,
 * render disposal, storage reset). Idempotent per session id.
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

  static async finalize(sessionId: string): Promise<void> {
    if (!sessionId) return;
    if (SessionTeardown.finalizing.has(sessionId) || SessionTeardown.finalized.has(sessionId)) {
      return;
    }
    SessionTeardown.finalizing.add(sessionId);
    try {
      // Another path (e.g. the main NativeAbility final teardown) may already be closing it.
      if (!BridgeHostRegistry.isSessionActive(sessionId)) {
        return;
      }
      hilog.info(DOMAIN, "SessionTeardown", "Finalizing bridge session %{public}s", sessionId);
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
      SessionTeardown.finalized.add(sessionId);
    }
  }
}
