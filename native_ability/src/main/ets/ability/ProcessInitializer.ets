import { Configuration, ConfigurationConstant, Want } from "@kit.AbilityKit";
import common from "@ohos.app.ability.common";
import { hilog } from "@kit.PerformanceAnalysisKit";
import {
  Module,
  AbilityInitContext,
  ApplicationLifecycle,
  NormalizedConfiguration,
  WindowConfig,
} from "./type";
import { Loadable } from "../helper/loadable";
import { WindowManager } from "../window/WindowManager";
import { DOMAIN, NATIVE_MODULE_STORAGE_KEY } from "../helper/constants";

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

    // Register WindowManager.createSubWindow as TSFN for create_os_window
    // (both sub-windows and independent NativeWindowAbility windows), reporting
    // settlement to every active module lifecycle so pending window ops drain.
    const wm = WindowManager.getInstance();
    const settle = (windowId: number, registered: boolean): void => {
      for (const lifecycle of ProcessInitializer.getLifecycles().values()) {
        const callback = lifecycle.windowStageEventCallback.onFloatWindowRegistered;
        if (typeof callback === "function") {
          try {
            callback(windowId, registered);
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
      }
    };
    for (const module of ProcessInitializer.nativeModules) {
      if (typeof module.registerCreateSubWindowTsfn === "function") {
        module.registerCreateSubWindowTsfn((config: ESObject): Promise<number> => {
          const windowId: number = (config as WindowConfig).windowId;
          return wm
            .createSubWindow(config)
            .then((id: number): number => {
              settle(windowId, true);
              return id;
            })
            .catch((err: ESObject) => {
              settle(windowId, false);
              throw err instanceof Error ? err : new Error(String(err));
            });
        });
        hilog.info(DOMAIN, "ProcessInitializer", "Registered createSubWindow TSFN");
        break;
      }
    }

    if (ProcessInitializer.nativeModules.length > 0) {
      AppStorage.setOrCreate<Module>(
        NATIVE_MODULE_STORAGE_KEY,
        ProcessInitializer.nativeModules[0],
      );
    }

    ProcessInitializer.initialized = true;
    hilog.info(DOMAIN, "ProcessInitializer", "Process initialization complete");
  }
}
