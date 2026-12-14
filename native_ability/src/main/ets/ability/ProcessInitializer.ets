import { Configuration, ConfigurationConstant, Want } from "@kit.AbilityKit";
import common from "@ohos.app.ability.common";
import window from "@ohos.window";
import { hilog } from "@kit.PerformanceAnalysisKit";
import {
  Module,
  AbilityInitContext,
  ApplicationLifecycle,
  NormalizedConfiguration,
  SubWindowOptions,
} from "./type";
import { Loadable } from "../helper/loadable";
import { setWindowNativeMouseTracked } from "../helper/cursor_feed";
import { WindowManager } from "../window/WindowManager";
import { DOMAIN } from "../helper/constants";

/**
 * ProcessInitializer — process-level initialization, executed only once.
 */
export class ProcessInitializer {
  private static initialized: boolean = false;
  private static nativeModules: Module[] = [];
  private static loadedModuleNames: string[] = [];
  private static lifecycleByModule: Map<string, ApplicationLifecycle> = new Map();
  private static stageByModule: Map<string, window.WindowStage> = new Map();
  private static contextByModule: Map<string, common.UIAbilityContext> = new Map();
  private static independentAbilityByModule: Map<string, string> = new Map();

  static isInitialized(): boolean {
    return ProcessInitializer.initialized;
  }

  static getNativeModules(): Module[] {
    return ProcessInitializer.nativeModules;
  }

  static getLoadedModuleNames(): string[] {
    return ProcessInitializer.loadedModuleNames;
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

  static forgetLifecycles(moduleNames: string[]): void {
    for (const name of moduleNames) ProcessInitializer.forgetLifecycle(name);
  }

  static normalizeConfiguration(
    primary?: Configuration,
    fallback?: Configuration,
  ): NormalizedConfiguration {
    return {
      language: primary?.language ?? fallback?.language ?? "",
      colorMode:
        primary?.colorMode ??
        fallback?.colorMode ??
        ConfigurationConstant.ColorMode.COLOR_MODE_NOT_SET,
      direction:
        primary?.direction ??
        fallback?.direction ??
        ConfigurationConstant.Direction.DIRECTION_NOT_SET,
      screenDensity:
        primary?.screenDensity ??
        fallback?.screenDensity ??
        ConfigurationConstant.ScreenDensity.SCREEN_DENSITY_NOT_SET,
      displayId: primary?.displayId ?? fallback?.displayId ?? 0,
      hasPointerDevice: primary?.hasPointerDevice ?? fallback?.hasPointerDevice ?? false,
      fontSizeScale: primary?.fontSizeScale ?? fallback?.fontSizeScale ?? 1,
      fontWeightScale: primary?.fontWeightScale ?? fallback?.fontWeightScale ?? 1,
      mcc: primary?.mcc ?? fallback?.mcc ?? "",
      mnc: primary?.mnc ?? fallback?.mnc ?? "",
    };
  }

  static createInitContext(
    context: common.UIAbilityContext,
    moduleName: string,
  ): AbilityInitContext {
    const configuration = ProcessInitializer.normalizeConfiguration(context?.config);
    return {
      basePath: context?.filesDir ?? "",
      cachePath: context?.cacheDir ?? "",
      tempPath: context?.tempDir ?? "",
      prefPath: context?.preferencesDir ?? "",
      preferredLocales: configuration.language,
      moduleName,
      hapModuleName: context?.currentHapModuleInfo?.name ?? "",
      resourceManager: context?.resourceManager,
      configuration,
    };
  }

  private static settleWindowCreation(
    moduleName: string,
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
      setWindowNativeMouseTracked(windowId, false);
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
    setWindowNativeMouseTracked(windowId, nativeMouseTracked);
  }

  static createSubWindowForModule(moduleName: string, config: SubWindowOptions): Promise<number> {
    const wm = WindowManager.getInstance();
    const windowId: number = config.windowId;
    const pinnedLifecycle = ProcessInitializer.lifecycleByModule.get(moduleName);
    const ownerStage = ProcessInitializer.stageByModule.get(moduleName);
    const ownerContext = ProcessInitializer.contextByModule.get(moduleName);
    const independentWindowAbility = ProcessInitializer.independentAbilityByModule.get(moduleName);
    return wm
      .createSubWindow(config, {
        ownerStage,
        ownerContext,
        hasModuleOwner: true,
        independentWindowAbility,
      })
      .then((id: number): number => {
        let nativeWindowId = 0;
        try {
          nativeWindowId = wm.getWindow(id)?.getWindowProperties().id ?? 0;
        } catch {}
        ProcessInitializer.settleWindowCreation(
          moduleName,
          pinnedLifecycle,
          windowId,
          true,
          nativeWindowId,
        );
        return id;
      })
      .catch((err: Error): never => {
        ProcessInitializer.settleWindowCreation(moduleName, pinnedLifecycle, windowId, false, 0);
        throw err instanceof Error ? err : new Error(String(err));
      });
  }

  static async initialize(
    context: common.UIAbilityContext,
    moduleName: string | string[],
    loadMode: "async" | "sync",
    _want: Want,
  ): Promise<void> {
    if (ProcessInitializer.initialized) {
      WindowManager.init(context);
      hilog.info(DOMAIN, "ProcessInitializer", "Already initialized, refreshing context");
      return;
    }

    WindowManager.init(context);

    const requestedModules = Loadable.resolveModuleNames(moduleName);
    if (requestedModules.length === 0) {
      throw new Error("moduleName must contain at least one module");
    }

    let webEngineRequired = false;
    for (const name of requestedModules) {
      const module: Module = await Loadable.load(name, loadMode);
      ProcessInitializer.nativeModules.push(module);
      ProcessInitializer.loadedModuleNames.push(name);

      if (typeof module.registerCustomProtocol === "function") {
        module.registerCustomProtocol();
        webEngineRequired = true;
      }
    }

    if (webEngineRequired) {
      const webview = await import("@ohos.web.webview");
      webview.default.WebviewController.initializeWebEngine();
    }

    ProcessInitializer.initialized = true;
    hilog.info(DOMAIN, "ProcessInitializer", "Process initialization complete");
  }
}
