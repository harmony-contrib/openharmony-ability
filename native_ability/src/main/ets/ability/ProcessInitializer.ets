import common from "@ohos.app.ability.common";
import window from "@ohos.window";
import { hilog } from "@kit.PerformanceAnalysisKit";
import { ApplicationLifecycle, SubWindowOptions } from "./type";
import { BridgeHostRegistry } from "../bridge/BridgeHost";
import { NativeModuleLoader } from "../runtime/NativeModuleLoader";
import { setWindowNativeMouseTracked } from "../helper/cursor_feed";
import { WindowManager } from "../window/WindowManager";
import { DOMAIN } from "../helper/constants";

/**
 * ProcessInitializer — process-level initialization, executed once per process.
 */
export class ProcessInitializer {
  private static initialized: boolean = false;
  private static lifecycleByModule: Map<string, ApplicationLifecycle> = new Map();
  private static stageByModule: Map<string, window.WindowStage> = new Map();
  private static contextByModule: Map<string, common.UIAbilityContext> = new Map();
  private static independentAbilityByModule: Map<string, string> = new Map();

  static isInitialized(): boolean {
    return ProcessInitializer.initialized;
  }

  static rememberLifecycle(
    moduleName: string,
    lifecycle: ApplicationLifecycle,
    context?: common.UIAbilityContext,
    independentWindowAbility?: string,
  ): void {
    ProcessInitializer.lifecycleByModule.set(moduleName, lifecycle);
    if (context) ProcessInitializer.contextByModule.set(moduleName, context);
    else ProcessInitializer.contextByModule.delete(moduleName);
    const trimmed = independentWindowAbility?.trim();
    if (trimmed) ProcessInitializer.independentAbilityByModule.set(moduleName, trimmed);
    else ProcessInitializer.independentAbilityByModule.delete(moduleName);
  }

  static bindStage(moduleName: string, stage: window.WindowStage): void {
    ProcessInitializer.stageByModule.set(moduleName, stage);
  }

  static rebindPrimaryContext(
    moduleName: string,
    context: common.UIAbilityContext,
    stage: window.WindowStage,
  ): void {
    ProcessInitializer.contextByModule.set(moduleName, context);
    ProcessInitializer.stageByModule.set(moduleName, stage);
  }

  static unbindStage(moduleName: string, expected?: window.WindowStage): void {
    if (expected && ProcessInitializer.stageByModule.get(moduleName) !== expected) return;
    ProcessInitializer.stageByModule.delete(moduleName);
  }

  static getLifecycles(): Map<string, ApplicationLifecycle> {
    return ProcessInitializer.lifecycleByModule;
  }

  static forgetLifecycle(moduleName: string, expected?: ApplicationLifecycle): void {
    if (expected && ProcessInitializer.lifecycleByModule.get(moduleName) !== expected) return;
    ProcessInitializer.lifecycleByModule.delete(moduleName);
    ProcessInitializer.contextByModule.delete(moduleName);
    ProcessInitializer.stageByModule.delete(moduleName);
    ProcessInitializer.independentAbilityByModule.delete(moduleName);
  }

  private static settleWindowCreation(
    moduleName: string,
    sessionId: string,
    pinnedLifecycle: ApplicationLifecycle | undefined,
    windowId: number,
    registered: boolean,
    nativeWindowId: number,
  ): void {
    const target =
      pinnedLifecycle !== undefined &&
      ProcessInitializer.lifecycleByModule.get(moduleName) === pinnedLifecycle
        ? pinnedLifecycle
        : undefined;
    if (target === undefined) {
      setWindowNativeMouseTracked(sessionId, moduleName, windowId, false);
      return;
    }
    let nativeMouseTracked = false;
    const callback = target.windowStageEventCallback.onFloatWindowRegistered;
    if (typeof callback === "function") {
      try {
        const tracked = callback(windowId, registered, nativeWindowId);
        nativeMouseTracked = registered && tracked === true;
      } catch (e) {
        const error = e as Error;
        hilog.error(
          DOMAIN,
          "ProcessInitializer",
          "onFloatWindowRegistered callback error: %{public}s",
          `${String(e)}\n${error.stack ?? ""}`,
        );
      }
    }
    setWindowNativeMouseTracked(sessionId, moduleName, windowId, nativeMouseTracked);
  }

  static settleRejectedWindowCreation(
    moduleName: string,
    sessionId: string,
    windowId: number,
  ): void {
    const target = BridgeHostRegistry.getApplicationLifecycle(sessionId, moduleName);
    if (target === undefined) {
      setWindowNativeMouseTracked(sessionId, moduleName, windowId, false);
      return;
    }
    const callback = target.windowStageEventCallback.onFloatWindowRegistered;
    if (typeof callback === "function") {
      try {
        callback(windowId, false, 0);
      } catch (e) {
        const error = e as Error;
        hilog.error(
          DOMAIN,
          "ProcessInitializer",
          "onFloatWindowRegistered callback error: %{public}s",
          `${String(e)}\n${error.stack ?? ""}`,
        );
      }
    }
    setWindowNativeMouseTracked(sessionId, moduleName, windowId, false);
  }

  static createSubWindowForModule(moduleName: string, config: SubWindowOptions): Promise<number> {
    const windowId: number = config.windowId;
    const sessionId =
      config.bridgeSessionId || BridgeHostRegistry.findActiveSessionIdForModule(moduleName);
    if (!config.bridgeSessionId && sessionId) {
      config.bridgeSessionId = sessionId;
    }
    const pinnedLifecycle = ProcessInitializer.lifecycleByModule.get(moduleName);
    const ownerStage = ProcessInitializer.stageByModule.get(moduleName);
    const ownerContext = ProcessInitializer.contextByModule.get(moduleName);
    const independentWindowAbility = ProcessInitializer.independentAbilityByModule.get(moduleName);
    let wm: WindowManager;
    let createPromise: Promise<number>;
    try {
      wm = WindowManager.getInstance();
      createPromise = wm.createSubWindow(config, {
        ownerStage,
        ownerContext,
        hasModuleOwner: true,
        independentWindowAbility,
      });
    } catch (err) {
      try {
        WindowManager.getInstance().notifyWindowIntake(windowId);
      } catch {
        BridgeHostRegistry.markWindowIntakeComplete(windowId);
      }
      ProcessInitializer.settleWindowCreation(
        moduleName,
        sessionId,
        pinnedLifecycle,
        windowId,
        false,
        0,
      );
      return Promise.reject(err instanceof Error ? err : new Error(String(err)));
    }
    return createPromise
      .then((id: number): number => {
        const liveWindow = wm.getWindow(id);
        const registered = liveWindow !== undefined;
        let nativeWindowId = 0;
        if (liveWindow !== undefined) {
          try {
            nativeWindowId = liveWindow.getWindowProperties().id ?? 0;
          } catch {}
        }
        ProcessInitializer.settleWindowCreation(
          moduleName,
          sessionId,
          pinnedLifecycle,
          windowId,
          registered,
          nativeWindowId,
        );
        return id;
      })
      .catch((err: Error): never => {
        wm.notifyWindowIntake(windowId);
        ProcessInitializer.settleWindowCreation(
          moduleName,
          sessionId,
          pinnedLifecycle,
          windowId,
          false,
          0,
        );
        throw err instanceof Error ? err : new Error(String(err));
      });
  }

  static async initialize(
    context: common.UIAbilityContext,
    moduleName: string | string[],
    loadMode: "async" | "sync",
  ): Promise<void> {
    if (ProcessInitializer.initialized) {
      WindowManager.init(context);
      hilog.info(DOMAIN, "ProcessInitializer", "Already initialized, refreshing context");
      return;
    }

    WindowManager.init(context);

    const requestedModules = NativeModuleLoader.resolveModuleNames(moduleName);
    if (requestedModules.length === 0) {
      throw new Error("moduleName must contain at least one module");
    }

    for (const name of requestedModules) {
      await NativeModuleLoader.load(name, loadMode);
    }

    ProcessInitializer.initialized = true;
    hilog.info(DOMAIN, "ProcessInitializer", "Process initialization complete");
  }
}
