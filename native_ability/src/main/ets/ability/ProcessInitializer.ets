import { Configuration, ConfigurationConstant, Want } from "@kit.AbilityKit";
import common from "@ohos.app.ability.common";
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

  static isInitialized(): boolean {
    return ProcessInitializer.initialized;
  }

  static getNativeModules(): Module[] {
    return ProcessInitializer.nativeModules;
  }

  static getLoadedModuleNames(): string[] {
    return ProcessInitializer.loadedModuleNames;
  }

  static rememberLifecycle(moduleName: string, lifecycle: ApplicationLifecycle): void {
    ProcessInitializer.lifecycleByModule.set(moduleName, lifecycle);
  }

  static getLifecycles(): Map<string, ApplicationLifecycle> {
    return ProcessInitializer.lifecycleByModule;
  }

  static forgetLifecycles(moduleNames: string[]): void {
    for (const name of moduleNames) {
      ProcessInitializer.lifecycleByModule.delete(name);
    }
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
      prefPath: context?.filesDir ?? "",
      preferredLocales: configuration.language,
      moduleName,
      hapModuleName: context?.currentHapModuleInfo?.name ?? "",
      resourceManager: context?.resourceManager,
      configuration,
    };
  }

  private static settleWindowCreation(
    moduleName: string,
    windowId: number,
    registered: boolean,
    nativeWindowId: number,
  ): void {
    const target = ProcessInitializer.lifecycleByModule.get(moduleName);
    const lifecycles: ApplicationLifecycle[] = target
      ? [target]
      : Array.from(ProcessInitializer.lifecycleByModule.values());
    let allNativeMouseTracked = registered && lifecycles.length > 0;
    for (const lifecycle of lifecycles) {
      const callback = lifecycle.windowStageEventCallback.onFloatWindowRegistered;
      if (typeof callback === "function") {
        try {
          const tracked = callback(windowId, registered, nativeWindowId);
          if (tracked !== true) {
            allNativeMouseTracked = false;
          }
        } catch (e) {
          allNativeMouseTracked = false;
          const error = e as Error;
          hilog.error(
            DOMAIN,
            "ProcessInitializer",
            "onFloatWindowRegistered callback error: %{public}s",
            `${String(e)}\n${error.stack ?? ""}`,
          );
        }
      } else {
        allNativeMouseTracked = false;
      }
    }
    setWindowNativeMouseTracked(windowId, allNativeMouseTracked);
  }

  static createSubWindowForModule(moduleName: string, config: SubWindowOptions): Promise<number> {
    const wm = WindowManager.getInstance();
    const windowId: number = config.windowId;
    return wm
      .createSubWindow(config)
      .then((id: number): number => {
        let nativeWindowId = 0;
        try {
          nativeWindowId = wm.getWindow(id)?.getWindowProperties().id ?? 0;
        } catch {}
        ProcessInitializer.settleWindowCreation(moduleName, windowId, true, nativeWindowId);
        return id;
      })
      .catch((err: Error): never => {
        ProcessInitializer.settleWindowCreation(moduleName, windowId, false, 0);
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
      hilog.info(DOMAIN, "ProcessInitializer", "Already initialized, skipping");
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
