import { AbilityConstant, Configuration, UIAbility, Want } from "@kit.AbilityKit";
import common from "@ohos.app.ability.common";
import window from "@ohos.window";
import { UIContext } from "@ohos.arkui.UIContext";
import { hilog } from "@kit.PerformanceAnalysisKit";
import * as Entry from "../components/MainPage";
import { BridgeHostRegistry, ComponentWindowChannel } from "../bridge/BridgeHost";
import { NativeModuleLoader } from "../runtime/NativeModuleLoader";
import { AbilityStateCodec } from "../runtime/AbilityStateCodec";
import { SerialTaskQueue } from "../runtime/SerialTaskQueue";
import {
  createInitContext,
  extractContinuationData,
  extractWantParameters,
  normalizeConfiguration,
  publishDesktopFlag,
} from "../runtime/AbilityConfiguration";
import { DisplayLayoutMonitor } from "../runtime/DisplayLayoutMonitor";
import {
  AbilityInitContext,
  ApplicationLifecycle,
  BridgeAbilityCreateLifecyclePayload,
  BridgeBindings,
  BridgeEmptyLifecyclePayload,
  BridgeLifecycleEvent,
  BridgeMemoryLevelLifecyclePayload,
  BridgePluginFactory,
  BridgeWindowStageEventLifecyclePayload,
  CreateWithWantData,
  Module,
  SubWindowOptions,
} from "./type";
import { WindowManager } from "../window/WindowManager";
import { WindowEventObserver, WindowObserverHost } from "../window/WindowEventObserver";
import {
  clearSessionNativeMouseTracked,
  MainWindowStageTarget,
  notifyMainWindowStageCreated,
} from "../helper/cursor_feed";
import { DOMAIN, MAIN_WINDOW_ID } from "../helper/constants";
import { ProcessInitializer } from "./ProcessInitializer";

export const STATE_KEY = "ohos.rs.ability.application.state";

interface LoadedNativeModule {
  moduleName: string;
  module: Module;
}

interface NativeModuleRuntime extends LoadedNativeModule {
  lifecycle: ApplicationLifecycle;
  bridgeOwner: string;
  createNotified: boolean;
  destroyNotified: boolean;
}

export class NativeAbility extends UIAbility {
  public moduleName: string | string[] = "";
  public defaultPage: boolean = true;
  public loadMode: "async" | "sync" = "async";
  public independentWindowAbility?: string;
  public bridgePlugins: BridgePluginFactory[] = [];

  private moduleRuntimes: NativeModuleRuntime[] = [];
  private bridgeSessionId: string = "";
  private readonly pageStorage: LocalStorage = new LocalStorage();
  private readonly lifecycleQueue = new SerialTaskQueue((label: string, error: Error): void => {
    hilog.error(
      DOMAIN,
      "NativeAbility",
      "lifecycle op '%{public}s' failed: %{public}s",
      label,
      String(error),
    );
  });
  private acceptingLifecycle: boolean = false;
  private abilityGeneration: number = 0;
  private windowStageGeneration: number = 0;
  private windowStageActive: boolean = false;
  private registeredWindowStage?: window.WindowStage;
  private readonly displayMonitor = new DisplayLayoutMonitor();
  private readonly windowObserver = new WindowEventObserver(this.createWindowObserverHost());

  private createWindowObserverHost(): WindowObserverHost {
    return {
      getSessionId: (): string => this.bridgeSessionId,
      ownsManagedWindow: (windowId: number): boolean =>
        BridgeHostRegistry.ownsManagedWindowId(this.bridgeSessionId, windowId),
      isStageCurrent: (generation: number): boolean =>
        this.windowStageGeneration === generation && this.acceptingLifecycle,
      forEachLifecycle: (handler: (lifecycle: ApplicationLifecycle) => void): void =>
        this.forEachLifecycle(handler),
      collectMainWindowRecipients: (
        mainWin: window.Window,
        channel: ComponentWindowChannel,
        includeChannelFallback?: boolean,
      ): ApplicationLifecycle[] =>
        this.collectMainWindowRecipients(mainWin, channel, includeChannelFallback),
      getFallbackMainWindow: (): window.Window | undefined => {
        if (!this.registeredWindowStage) return undefined;
        try {
          return this.registeredWindowStage.getMainWindowSync();
        } catch {
          return undefined;
        }
      },
      onWindowStageEvent: (event: window.WindowStageEventType): void => {
        if (!this.acceptingLifecycle) return;
        void this.enqueueLifecycleOperation("window-stage-event", async (): Promise<void> => {
          this.forEachLifecycle((lifecycle) =>
            lifecycle.windowStageEventCallback.onWindowStageEvent(event),
          );
          await this.notifyBridgeLifecycle({
            kind: "window-stage-event",
            payload: new BridgeWindowStageEventLifecyclePayload(event),
          });
        });
      },
      logCallbackError: (error: ESObject): void => this.logLifecycleCallbackError(error),
    };
  }

  protected resolveModuleNames(): string[] {
    const moduleNames = NativeModuleLoader.resolveModuleNames(this.moduleName);
    if (moduleNames.length === 0) {
      throw new Error("moduleName must contain at least one module");
    }
    return moduleNames;
  }

  private collectMainWindowRecipients(
    mainWin: window.Window,
    channel: ComponentWindowChannel,
    includeChannelFallback: boolean = true,
  ): ApplicationLifecycle[] {
    const sessionId = this.bridgeSessionId;
    if (!sessionId || !this.acceptingLifecycle) {
      return [];
    }
    const recipients: ApplicationLifecycle[] = [];
    for (const runtime of this.moduleRuntimes) {
      const info = BridgeHostRegistry.getComponentWindowBindingInfo(sessionId, runtime.moduleName);
      if (!info.bound) {
        recipients.push(runtime.lifecycle);
      } else if (includeChannelFallback && info.window === mainWin && !info.hasChannel(channel)) {
        recipients.push(runtime.lifecycle);
      }
    }
    return recipients;
  }

  private logLifecycleCallbackError(e: ESObject): void {
    const error = e as Error;
    hilog.error(
      DOMAIN,
      "NativeAbility",
      "Lifecycle callback error: %{public}s",
      `${String(e)}\n${error.stack ?? ""}`,
    );
  }

  protected forEachLifecycle(handler: (lifecycle: ApplicationLifecycle) => void): void {
    for (const runtime of this.moduleRuntimes) {
      try {
        handler(runtime.lifecycle);
      } catch (e) {
        this.logLifecycleCallbackError(e);
      }
    }
  }

  private notifyRuntimeDestroy(runtime: NativeModuleRuntime): void {
    if (!runtime.createNotified || runtime.destroyNotified) return;
    runtime.destroyNotified = true;
    try {
      runtime.lifecycle.windowStageEventCallback.onAbilityDestroy();
    } catch (e) {
      this.logLifecycleCallbackError(e);
    }
  }

  private notifyRuntimesDestroy(runtimes: NativeModuleRuntime[]): void {
    for (const runtime of runtimes) this.notifyRuntimeDestroy(runtime);
  }

  private resetSessionState(): void {
    const previousSessionId = this.bridgeSessionId;
    this.bridgeSessionId = "";
    this.moduleRuntimes = [];
    this.windowStageActive = false;
    clearSessionNativeMouseTracked(previousSessionId);
    const ownsAppSession =
      previousSessionId !== "" && AppStorage.get<string>("bridgeSessionId") === previousSessionId;
    this.publishStorage("bridgeSessionId", "", ownsAppSession);
  }

  onCreate(want: Want, launchParam: AbilityConstant.LaunchParam): void {
    hilog.info(
      DOMAIN,
      "NativeAbility",
      "onCreate - moduleName: %{public}s",
      Array.isArray(this.moduleName) ? this.moduleName.join(",") : this.moduleName,
    );

    const isRestore: boolean =
      (want.parameters?.["ohos.ability.params.abilityRecoveryRestart"] as boolean) ?? false;
    const savedState = want.parameters?.[STATE_KEY];
    const state = isRestore && savedState !== undefined ? savedState.toString() : "";
    const requestedModules = this.resolveModuleNames();
    const restoredStateMap: Record<string, string> =
      requestedModules.length > 1 ? this.parseSavedStateMap(state) : {};
    const launchPayload: CreateWithWantData = {
      uri: want.uri ?? "",
      isContinuation: launchParam.launchReason === AbilityConstant.LaunchReason.CONTINUATION,
      continuationData: extractContinuationData(want),
      parameters: extractWantParameters(want),
    };
    this.acceptingLifecycle = true;
    const generation = ++this.abilityGeneration;
    this.publishStorage("moduleName", this.moduleName);
    this.publishStorage("loadMode", this.loadMode);
    this.publishStorage("bridgeSessionId", "", false);
    void this.enqueueLifecycleOperation("ability-create", async (): Promise<void> => {
      await this.initializeSession(
        requestedModules,
        restoredStateMap,
        state,
        generation,
        launchPayload,
      );
    });
  }

  private async initializeSession(
    requestedModules: string[],
    restoredStateMap: Record<string, string>,
    fallbackState: string,
    generation: number,
    launchPayload: CreateWithWantData,
  ): Promise<void> {
    const context = this.context as common.UIAbilityContext;
    await ProcessInitializer.initialize(context, this.moduleName, this.loadMode);
    this.assertInitializationActive(generation);

    const previousSessionId = this.bridgeSessionId;
    if (previousSessionId) {
      BridgeHostRegistry.beginClosing(previousSessionId);
      try {
        await this.destroyWindowStageIfActive();
        await this.notifyBridgeLifecycle({
          kind: "ability-destroy",
          payload: new BridgeEmptyLifecyclePayload(),
        });
        this.notifyRuntimesDestroy(this.moduleRuntimes);
      } finally {
        this.windowObserver.detach();
        for (const runtime of this.moduleRuntimes) {
          try {
            runtime.module.disposeAllRenders();
          } catch {}
        }
        this.releaseModuleBridges(this.moduleRuntimes);
        await BridgeHostRegistry.dispose(previousSessionId);
      }
    }
    this.assertInitializationActive(generation);
    this.resetSessionState();

    const sessionId = BridgeHostRegistry.prepare(
      requestedModules,
      context,
      this.bridgePlugins,
      launchPayload.uri,
    );
    this.bridgeSessionId = sessionId;
    hilog.info(DOMAIN, "NativeAbility", "Bridge session created: %{public}s", sessionId);

    const loadedModules: LoadedNativeModule[] = [];
    const initializedRuntimes: NativeModuleRuntime[] = [];
    try {
      for (const moduleName of requestedModules) {
        const module = await NativeModuleLoader.load(moduleName, this.loadMode);
        this.assertInitializationActive(generation);
        loadedModules.push({ moduleName, module });
      }

      for (const loaded of loadedModules) {
        const bridgeOwner = `${sessionId}:${loaded.moduleName}`;
        const initContext = this.createInitContext(loaded.moduleName);
        const lifecycle = loaded.module.init(
          this.createBridgeBindings(sessionId, loaded.moduleName),
          bridgeOwner,
          initContext,
        );
        ProcessInitializer.rememberLifecycle(
          loaded.moduleName,
          lifecycle,
          context,
          this.independentWindowAbility,
        );
        initializedRuntimes.push({
          moduleName: loaded.moduleName,
          module: loaded.module,
          lifecycle,
          bridgeOwner,
          createNotified: false,
          destroyNotified: false,
        });
        BridgeHostRegistry.configurePlugins(sessionId, loaded.moduleName, lifecycle.bridgePlugins);
        BridgeHostRegistry.attachApplicationLifecycle(sessionId, loaded.moduleName, lifecycle);
        this.attachBridgeSinks(sessionId, loaded.moduleName, loaded.module);
      }

      this.moduleRuntimes = initializedRuntimes;
      const restoredFor = (moduleName: string): string =>
        requestedModules.length > 1 ? (restoredStateMap[moduleName] ?? "") : fallbackState;
      for (const runtime of initializedRuntimes) {
        const restoredState = restoredFor(runtime.moduleName);
        try {
          runtime.lifecycle.windowStageEventCallback.onAbilityCreateWithWant(launchPayload);
        } catch (e) {
          hilog.error(
            DOMAIN,
            "NativeAbility",
            "onAbilityCreateWithWant failed for %{public}s: %{public}s",
            runtime.moduleName,
            String(e),
          );
        }
        runtime.createNotified = true;
        try {
          runtime.lifecycle.windowStageEventCallback.onAbilityCreate(restoredState);
        } catch (e) {
          hilog.error(
            DOMAIN,
            "NativeAbility",
            "onAbilityCreate failed for %{public}s: %{public}s",
            runtime.moduleName,
            String(e),
          );
        }
      }

      await Promise.all(
        initializedRuntimes.map((runtime) =>
          BridgeHostRegistry.activateAbility(sessionId, runtime.moduleName, {
            kind: "ability-create",
            payload: new BridgeAbilityCreateLifecyclePayload(restoredFor(runtime.moduleName)),
          }),
        ),
      );
      this.assertInitializationActive(generation);
      this.windowObserver.attachWindowManagerCallbacks(WindowManager.getInstance());
      this.publishStorage("bridgeSessionId", sessionId);
    } catch (error) {
      this.windowObserver.detach();
      BridgeHostRegistry.beginClosing(sessionId);
      clearSessionNativeMouseTracked(sessionId);
      if (this.bridgeSessionId === sessionId) {
        this.resetSessionState();
      }
      this.notifyRuntimesDestroy(initializedRuntimes.slice().reverse());
      this.releaseModuleBridges(initializedRuntimes);
      await BridgeHostRegistry.dispose(sessionId);
      throw new Error(`Unable to initialize native Ability session: ${String(error)}`);
    }
  }

  private assertInitializationActive(generation: number): void {
    if (!this.acceptingLifecycle || generation !== this.abilityGeneration) {
      throw new Error("Native Ability session initialization was cancelled by lifecycle teardown");
    }
  }

  private assertWindowStageActive(generation: number): void {
    if (!this.acceptingLifecycle || generation !== this.windowStageGeneration) {
      throw new Error("WindowStage creation was cancelled by lifecycle teardown");
    }
  }

  protected enqueueLifecycleOperation(
    label: string,
    operation: () => Promise<void>,
  ): Promise<void> {
    void this.lifecycleQueue.enqueue(label, operation);
    return this.lifecycleQueue.settled();
  }

  protected parseSavedStateMap(rawState: string): Record<string, string> {
    return AbilityStateCodec.decode(rawState);
  }

  protected serializeSavedStateMap(stateMap: Record<string, string>): string {
    return AbilityStateCodec.encode(stateMap);
  }

  protected createInitContext(moduleName: string): AbilityInitContext {
    return createInitContext(this.context as common.UIAbilityContext, moduleName);
  }

  private attachBridgeSinks(sessionId: string, moduleName: string, module: Module): void {
    const mainThreadSink =
      typeof module.onBridgeSyncEvent === "function"
        ? (
            pluginId: string,
            event: string,
            requestTypeName: string,
            responseTypeName: string,
            value: ESObject,
          ): ESObject =>
            module.onBridgeSyncEvent!(pluginId, event, requestTypeName, responseTypeName, value)
        : undefined;
    const lifecycleSink =
      typeof module.onBridgeLifecycle === "function"
        ? (kind: string): void => module.onBridgeLifecycle!(kind)
        : undefined;
    BridgeHostRegistry.attachEventSink(sessionId, moduleName, mainThreadSink, lifecycleSink);
  }

  private createBridgeBindings(sessionId: string, moduleName: string): BridgeBindings {
    const generation = this.abilityGeneration;
    return {
      bridgeInvoke: async (
        pluginId: string,
        action: string,
        requestTypeName: string,
        responseTypeName: string,
        value: ESObject,
        timeoutMs: number,
      ): Promise<ESObject> =>
        await BridgeHostRegistry.invokeAsync(
          sessionId,
          moduleName,
          pluginId,
          action,
          requestTypeName,
          responseTypeName,
          value,
          timeoutMs,
        ),
      bridgeInvokeSync: (
        pluginId: string,
        action: string,
        requestTypeName: string,
        responseTypeName: string,
        value: ESObject,
      ): ESObject =>
        BridgeHostRegistry.invokeSync(
          sessionId,
          moduleName,
          pluginId,
          action,
          requestTypeName,
          responseTypeName,
          value,
        ),
      bridgeDispatch: (): void => {},
      bridgeGetAbilityContext: (): common.UIAbilityContext | undefined =>
        BridgeHostRegistry.getAbilityContext(sessionId, moduleName),
      bridgeGetWindowStage: (): window.WindowStage | undefined =>
        BridgeHostRegistry.getWindowStage(sessionId, moduleName),
      bridgeGetWindow: (windowId: number): window.Window | undefined =>
        BridgeHostRegistry.getWindow(sessionId, moduleName, windowId, (id: number) => {
          const wm = WindowManager.getInstance();
          return wm.isWindowDestroying(id) ? undefined : wm.getWindow(id);
        }),
      bridgeGetUIContext: (windowId: number): UIContext | undefined =>
        BridgeHostRegistry.getUIContext(sessionId, moduleName, windowId, (id: number) => {
          const wm = WindowManager.getInstance();
          return wm.isWindowDestroying(id) ? undefined : wm.getUIContext(id);
        }),
      createSubWindow: (config: SubWindowOptions): Promise<number> => {
        if (
          !this.acceptingLifecycle ||
          this.bridgeSessionId !== sessionId ||
          this.abilityGeneration !== generation
        ) {
          hilog.warn(
            DOMAIN,
            "NativeAbility",
            "Ignoring stale createSubWindow for %{public}s (session %{public}s)",
            moduleName,
            sessionId,
          );
          try {
            WindowManager.getInstance().notifyWindowIntake(config.windowId);
          } catch {
            BridgeHostRegistry.markWindowIntakeComplete(config.windowId);
          }
          ProcessInitializer.settleRejectedWindowCreation(moduleName, sessionId, config.windowId);
          return Promise.resolve(0);
        }
        config.bridgeSessionId = sessionId;
        return ProcessInitializer.createSubWindowForModule(moduleName, config).catch(
          (e: Error): number => {
            const detail = `${moduleName}: ${String(e)}`;
            hilog.error(DOMAIN, "NativeAbility", "createSubWindow failed: %{public}s", detail);
            return 0;
          },
        );
      },
      windowIdBase: BridgeHostRegistry.getWindowIdBase(sessionId, moduleName),
    };
  }

  private releaseModuleBridges(runtimes: NativeModuleRuntime[]): void {
    for (const runtime of runtimes.slice().reverse()) {
      try {
        runtime.module.disposeBridge(runtime.bridgeOwner);
      } catch (e) {
        hilog.warn(
          DOMAIN,
          "NativeAbility",
          "disposeBridge failed for %{public}s: %{public}s",
          runtime.moduleName,
          String(e),
        );
      }
    }
    for (const runtime of runtimes) {
      ProcessInitializer.forgetLifecycle(runtime.moduleName, runtime.lifecycle);
    }
  }

  protected async notifyBridgeLifecycle(event: BridgeLifecycleEvent): Promise<void> {
    const sessionId = this.bridgeSessionId;
    if (!sessionId) {
      return;
    }
    const deliveries: Promise<void>[] = [];
    for (const runtime of this.moduleRuntimes) {
      deliveries.push(
        BridgeHostRegistry.emitLifecycle(sessionId, runtime.moduleName, event).catch(
          (e: Error): void => {
            hilog.error(
              DOMAIN,
              "NativeAbility",
              "bridge lifecycle '%{public}s' failed for %{public}s: %{public}s",
              event.kind,
              runtime.moduleName,
              String(e),
            );
          },
        ),
      );
    }
    await Promise.all(deliveries);
  }

  onWindowStageCreate(windowStage: window.WindowStage): void {
    if (!this.acceptingLifecycle) {
      return;
    }
    const generation = ++this.windowStageGeneration;
    void this.enqueueLifecycleOperation("window-stage-create", async (): Promise<void> => {
      this.assertWindowStageActive(generation);
      const sessionId = this.bridgeSessionId;
      if (!sessionId) {
        throw new Error("Bridge session is unavailable during window-stage-create");
      }

      this.windowObserver.detachStageListeners();
      this.registeredWindowStage = windowStage;
      for (const r of this.moduleRuntimes) ProcessInitializer.bindStage(r.moduleName, windowStage);
      let mainNativeWindowId = 0;
      try {
        mainNativeWindowId = windowStage.getMainWindowSync().getWindowProperties().id;
      } catch {}
      notifyMainWindowStageCreated(
        sessionId,
        MAIN_WINDOW_ID,
        mainNativeWindowId,
        this.moduleRuntimes.map(
          (runtime: NativeModuleRuntime): MainWindowStageTarget => ({
            moduleName: runtime.moduleName,
            onWindowStageCreate: (nativeWindowId: number): boolean | void =>
              runtime.lifecycle.windowStageEventCallback.onWindowStageCreate(nativeWindowId),
          }),
        ),
        (error: Error): void => this.logLifecycleCallbackError(error),
      );
      this.windowStageActive = true;
      await Promise.all(
        this.moduleRuntimes.map((r) =>
          BridgeHostRegistry.setWindowStage(sessionId, r.moduleName, windowStage),
        ),
      );
      this.assertWindowStageActive(generation);

      const wm = WindowManager.getInstance();
      wm.registerUIAbilityStage(0, windowStage, this.context, false);
      this.windowObserver.attachWindowManagerCallbacks(wm);
      this.windowObserver.attachWindowStageListener(windowStage);

      try {
        const win = await windowStage.getMainWindow();
        this.assertWindowStageActive(generation);
        this.windowObserver.attachMainWindowListeners(win, wm, generation, mainNativeWindowId);
      } catch (e) {
        hilog.error(
          DOMAIN,
          "NativeAbility",
          "Window event registration failed: %{public}s",
          String(e),
        );
      }
      this.assertWindowStageActive(generation);
      this.displayMonitor.register();

      try {
        publishDesktopFlag(this.moduleRuntimes[0]?.lifecycle.isDesktop);
      } catch (err) {
        hilog.error(DOMAIN, "NativeAbility", "publishDesktopFlag threw: %{public}s", String(err));
      }

      await this.loadWindowStageContent(windowStage);
      this.assertWindowStageActive(generation);

      try {
        const seedWindow = await windowStage.getMainWindow();
        this.assertWindowStageActive(generation);
        this.windowObserver.seedMainWindowRect(seedWindow);
        this.windowObserver.seedMainWindowAvoidAreas(seedWindow);
      } catch (e) {
        hilog.warn(DOMAIN, "NativeAbility", "rect cache seed failed: %{public}s", String(e));
      }
    });
  }

  onWindowStageRestore(windowStage: window.WindowStage): void {
    if (this.windowStageActive) {
      hilog.info(DOMAIN, "NativeAbility", "onWindowStageRestore: warm continuation, skipping");
      return;
    }
    hilog.info(DOMAIN, "NativeAbility", "onWindowStageRestore: cold continuation, delegating");
    void this.onWindowStageCreate(windowStage);
  }

  private unregisterOwnedWindowStage(): void {
    const stage = this.registeredWindowStage;
    this.registeredWindowStage = undefined;
    if (!stage) return;
    for (const r of this.moduleRuntimes) ProcessInitializer.unbindStage(r.moduleName, stage);
    try {
      WindowManager.getInstance().unregisterUIAbilityStage(0, stage);
    } catch (e) {
      hilog.error(DOMAIN, "NativeAbility", "stage cleanup failed: %{public}s", String(e));
    }
  }

  onWindowStageDestroy(): void {
    if (!this.acceptingLifecycle) return;
    this.windowStageGeneration += 1;
    this.unregisterOwnedWindowStage();
    this.windowObserver.detachStageListeners();
    this.displayMonitor.unregister();
    const sessionId = this.bridgeSessionId;
    if (sessionId) {
      for (const runtime of this.moduleRuntimes) {
        try {
          BridgeHostRegistry.invalidateWindowStage(sessionId, runtime.moduleName);
        } catch (e) {
          hilog.warn(
            DOMAIN,
            "NativeAbility",
            "invalidateWindowStage failed for %{public}s: %{public}s",
            runtime.moduleName,
            String(e),
          );
        }
      }
    }
    void this.enqueueLifecycleOperation("window-stage-destroy", async (): Promise<void> => {
      await this.destroyWindowStageIfActive();
    });
  }

  private async destroyWindowStageIfActive(): Promise<void> {
    if (!this.windowStageActive) return;
    this.windowStageActive = false;
    this.unregisterOwnedWindowStage();
    this.windowObserver.detachStageListeners();
    const sessionId = this.bridgeSessionId;
    if (sessionId) {
      await Promise.all(
        this.moduleRuntimes.map((r) =>
          BridgeHostRegistry.clearWindowStage(sessionId, r.moduleName),
        ),
      );
    }
    for (const runtime of this.moduleRuntimes) {
      try {
        runtime.module.disposeAllRenders();
      } catch {}
    }
    this.forEachLifecycle((lifecycle) =>
      lifecycle.windowStageEventCallback.onWindowStageDestroy(MAIN_WINDOW_ID),
    );
  }

  protected async loadWindowStageContent(windowStage: window.WindowStage): Promise<void> {
    if (this.defaultPage) {
      try {
        await windowStage.loadContentByName(Entry.RouteName, this.pageStorage);
      } catch (error) {
        throw new Error(`Unable to load default WindowStage content: ${String(error)}`);
      }
    }
  }

  onMemoryLevel(level: AbilityConstant.MemoryLevel): void {
    if (!this.acceptingLifecycle) return;
    void this.enqueueLifecycleOperation("memory-level", async (): Promise<void> => {
      this.forEachLifecycle((lifecycle) => lifecycle.environmentCallback.onMemoryLevel(level));
      await this.notifyBridgeLifecycle({
        kind: "memory-level",
        payload: new BridgeMemoryLevelLifecyclePayload(level),
      });
    });
  }

  async onPrepareToTerminateAsync(): Promise<boolean> {
    return this.onPrepareToTerminate();
  }

  onPrepareToTerminate(): boolean {
    if (!this.acceptingLifecycle || !this.windowStageActive) {
      return false;
    }
    // Run the module lifecycle probes first when the OS invokes the UIAbility
    // pre-termination callback (requires host `ohos.permission.PREPARE_APP_TERMINATE`;
    // e.g. Dock/system Ability termination on API 15+, or title-bar/Dock close on
    // API 12-14 where `windowWillClose` is unavailable). Title-bar X clicks on
    // API 15+ route directly through per-window `windowWillClose` ->
    // `requestWindowClose` (`WindowCloseRequested`). Keeping the synchronous
    // probe loop inside `onPrepareToTerminate` ensures both `onPrepareToTerminate`
    // and `onPrepareToTerminateAsync` share the exact same ordering.
    let prevent = false;
    this.forEachLifecycle((lifecycle) => {
      const probe = lifecycle.windowStageEventCallback.onPrepareToTerminate;
      if (typeof probe === "function") {
        try {
          if (probe()) {
            prevent = true;
          }
        } catch (e) {
          hilog.error(
            DOMAIN,
            "NativeAbility",
            "onPrepareToTerminate (module probe) failed: %{public}s",
            String(e),
          );
        }
      }
    });
    if (prevent) {
      return true;
    }
    const wm = WindowManager.getInstance();
    if (typeof wm.requestWindowClose !== "function") {
      return false;
    }
    return wm.requestWindowClose(MAIN_WINDOW_ID, this.windowObserver.getObservedMainWindow());
  }

  onDestroy(): Promise<void> {
    this.acceptingLifecycle = false;
    this.abilityGeneration += 1;
    this.windowStageGeneration += 1;
    this.windowObserver.detach();
    this.displayMonitor.unregister();
    this.unregisterOwnedWindowStage();
    if (this.bridgeSessionId) {
      BridgeHostRegistry.beginClosing(this.bridgeSessionId);
    }
    this.notifyRuntimesDestroy(this.moduleRuntimes);
    return this.enqueueLifecycleOperation("ability-destroy", async (): Promise<void> => {
      const sessionId = this.bridgeSessionId;
      if (!sessionId) {
        return;
      }
      BridgeHostRegistry.beginClosing(sessionId);
      try {
        await this.destroyWindowStageIfActive();
        await this.notifyBridgeLifecycle({
          kind: "ability-destroy",
          payload: new BridgeEmptyLifecyclePayload(),
        });
      } finally {
        const runtimes = this.moduleRuntimes;
        this.releaseModuleBridges(runtimes);
        this.resetSessionState();
        await BridgeHostRegistry.dispose(sessionId);
      }
    });
  }

  onNewWant(want: Want, launchParam: AbilityConstant.LaunchParam): void {
    if (!this.acceptingLifecycle) {
      hilog.warn(
        DOMAIN,
        "NativeAbility",
        "onNewWant skipped lifecycle dispatch: session no longer accepting lifecycle events",
      );
      return;
    }
    const uri = want.uri ?? "";
    const continuationData = extractContinuationData(want);
    const parameters = extractWantParameters(want);
    const isContinuation = launchParam.launchReason === AbilityConstant.LaunchReason.CONTINUATION;
    const generation = this.abilityGeneration;
    hilog.info(
      DOMAIN,
      "NativeAbility",
      "onNewWant - uri: %{public}s, hasContinuationData: %{public}s",
      uri,
      continuationData !== undefined ? "true" : "false",
    );

    void this.enqueueLifecycleOperation("new-want", async (): Promise<void> => {
      if (!this.acceptingLifecycle || this.abilityGeneration !== generation) {
        return;
      }
      if (this.bridgeSessionId) {
        BridgeHostRegistry.setLatestWantUri(this.bridgeSessionId, uri);
      }
      this.forEachLifecycle((lifecycle) =>
        lifecycle.windowStageEventCallback.onNewWant({
          uri,
          continuationData,
          isContinuation,
          parameters,
        }),
      );
    });
  }

  onContinue(wantParam: Record<string, Object>): AbilityConstant.OnContinueResult {
    let snapshot: string = "";
    try {
      for (const runtime of this.moduleRuntimes) {
        const readSnapshot = runtime.lifecycle.windowStageEventCallback.onReadContinueSnapshot;
        if (typeof readSnapshot === "function") {
          const candidate = readSnapshot();
          if (candidate.length > 0) {
            snapshot = candidate;
            break;
          }
        }
      }
    } catch (e) {
      hilog.error(
        DOMAIN,
        "NativeAbility",
        "onContinue - snapshot read failed: %{public}s",
        String(e),
      );
      return AbilityConstant.OnContinueResult.MISMATCH;
    }

    if (snapshot.length === 0) {
      hilog.info(DOMAIN, "NativeAbility", "onContinue - empty snapshot, refusing (MISMATCH)");
      return AbilityConstant.OnContinueResult.MISMATCH;
    }

    wantParam["continuationData"] = snapshot;
    hilog.info(
      DOMAIN,
      "NativeAbility",
      "onContinue - AGREE, snapshot length: %{public}d",
      snapshot.length,
    );
    return AbilityConstant.OnContinueResult.AGREE;
  }

  onConfigurationUpdate(newConfig: Configuration): void {
    if (!this.acceptingLifecycle) {
      return;
    }
    const normalizedConfig = normalizeConfiguration(
      newConfig,
      (this.context as common.UIAbilityContext)?.config,
    );
    void this.enqueueLifecycleOperation("configuration-updated", async (): Promise<void> => {
      this.forEachLifecycle((lifecycle) =>
        lifecycle.environmentCallback.onConfigurationUpdated(normalizedConfig),
      );
      await this.notifyBridgeLifecycle({
        kind: "configuration-updated",
        payload: new BridgeEmptyLifecyclePayload(),
      });
    });
  }

  onSaveState(
    reason: AbilityConstant.StateType,
    wantParam: Record<string, object>,
  ): AbilityConstant.OnSaveResult {
    const stateMap: Record<string, string> = {};
    for (const runtime of this.moduleRuntimes) {
      try {
        stateMap[runtime.moduleName] =
          runtime.lifecycle.windowStageEventCallback.onAbilitySaveState() ?? "";
      } catch (e) {
        hilog.error(DOMAIN, "NativeAbility", "onAbilitySaveState failed: %{public}s", String(e));
      }
    }
    let stateToSave: string = "";
    if (this.moduleRuntimes.length === 1) {
      stateToSave = stateMap[this.moduleRuntimes[0].moduleName] ?? "";
    } else if (this.moduleRuntimes.length > 1) {
      stateToSave = this.serializeSavedStateMap(stateMap);
    }
    wantParam[STATE_KEY] = new String(stateToSave);
    return AbilityConstant.OnSaveResult.RECOVERY_AGREE;
  }

  private publishStorage<T>(key: string, value: T, updateApp: boolean = true): void {
    this.pageStorage.setOrCreate(key, value);
    if (updateApp) {
      AppStorage.setOrCreate(key, value);
      AppStorage.set(key, value);
    }
  }
}
