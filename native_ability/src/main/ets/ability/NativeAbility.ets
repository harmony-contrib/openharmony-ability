import { AbilityConstant, Configuration, UIAbility, Want } from "@kit.AbilityKit";
import common from "@ohos.app.ability.common";
import window from "@ohos.window";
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
  clearWindowNativeMouseTracked,
  MainWindowStageTarget,
  notifyMainWindowStageCreated,
  notifyPrimaryStagePromoted,
  PrimaryStagePromotedTarget,
} from "../helper/cursor_feed";
import { DOMAIN, MAIN_WINDOW_ID } from "../helper/constants";
import { ProcessInitializer } from "./ProcessInitializer";
import { SessionWindowEvents } from "./SessionWindowEvents";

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
  private handoffPending: boolean = false;
  private deferredToExistingSession: boolean = false;
  private deferredWindowStage?: window.WindowStage;
  private deferredModuleName: string = "";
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
    SessionWindowEvents.detach(previousSessionId);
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
    // Process exit already latched (explicit exit, or the last UIAbility window was destroyed):
    // the process-global Rust runtime has exited, so a session created here would stay white and
    // keep the process alive. Terminate this duplicate launch instead.
    if (BridgeHostRegistry.isProcessExiting()) {
      this.terminateLaunchInExitingProcess();
      return;
    }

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
    // D10: if a bridge session is still alive (main Ability handed off to a surviving independent
    // window), do not re-initialize the process or create a second session; bring the surviving
    // primary window forward and terminate this duplicate launch instead.
    const activeSessionId = BridgeHostRegistry.findActiveSessionIdForModule(requestedModules[0]);
    const liveWindowManager = WindowManager.tryGetInstance();
    const hasLiveWindows =
      liveWindowManager !== null && liveWindowManager.hasLiveUIAbilityWindows();
    if (activeSessionId !== "" || hasLiveWindows) {
      this.deferToExistingSession(
        activeSessionId,
        requestedModules,
        restoredStateMap,
        state,
        launchPayload,
        hasLiveWindows,
      );
      return;
    }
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

  /**
   * A UIAbility instance created in this process after the bridge session's final teardown
   * (explicit exit, or the last UIAbility window was destroyed). The process-global Rust
   * runtime has already exited, so initializing a new session here would leave a white window
   * and keep the process alive forever; terminate this duplicate launch so the OS can reap
   * the process. The next launch then starts in a fresh process with a fresh runtime.
   */
  private terminateLaunchInExitingProcess(): void {
    this.acceptingLifecycle = false;
    this.deferredToExistingSession = false;
    this.deferredWindowStage = undefined;
    hilog.info(
      DOMAIN,
      "NativeAbility",
      "Process exit already latched (session finalized in this process); terminating duplicate UIAbility launch",
    );
    setTimeout((): void => {
      this.context.terminateSelf().catch((e: Error): void => {
        hilog.warn(
          DOMAIN,
          "NativeAbility",
          "terminateLaunchInExitingProcess: terminateSelf failed: %{public}s",
          String(e),
        );
      });
    }, 0);
  }

  private deferToExistingSession(
    activeSessionId: string,
    requestedModules: string[],
    restoredStateMap: Record<string, string>,
    state: string,
    launchPayload: CreateWithWantData,
    hasLiveWindows: boolean,
  ): void {
    this.deferredToExistingSession = true;
    this.deferredModuleName = requestedModules[0] ?? "";
    this.acceptingLifecycle = false;
    if (activeSessionId !== "" && launchPayload.uri !== "") {
      BridgeHostRegistry.setLatestWantUri(activeSessionId, launchPayload.uri);
    }
    hilog.info(
      DOMAIN,
      "NativeAbility",
      "onCreate - active session %{public}s or live UIAbility windows (%{public}s) detected; deferring to existing session",
      activeSessionId === "" ? "(none)" : activeSessionId,
      String(hasLiveWindows),
    );
    setTimeout((): void => {
      void this.recoverExistingSession(
        requestedModules,
        restoredStateMap,
        state,
        launchPayload,
        launchPayload.uri,
      );
    }, 0);
  }

  private async recoverExistingSession(
    requestedModules: string[],
    restoredStateMap: Record<string, string>,
    state: string,
    launchPayload: CreateWithWantData,
    initialUri: string,
  ): Promise<void> {
    if (!this.deferredToExistingSession) {
      return;
    }
    if (BridgeHostRegistry.isProcessExiting()) {
      this.terminateLaunchInExitingProcess();
      return;
    }
    let activeSessionId = BridgeHostRegistry.findActiveSessionIdForModule(requestedModules[0]);
    const wm = WindowManager.tryGetInstance();
    let hasLiveWindows = wm !== null && wm.hasLiveUIAbilityWindows();
    if (activeSessionId !== "" && !hasLiveWindows && wm !== null && wm.hasAnyUIAbilityStage()) {
      // Only terminating stages remain (claimed by closeAbility / terminateAll): the session is
      // about to be finalized when the last stage's onWindowStageDestroy fires. Wait for that
      // teardown instead of terminating this fresh launch.
      hilog.info(
        DOMAIN,
        "NativeAbility",
        "recoverExistingSession: session %{public}s has only terminating stages; waiting for teardown",
        activeSessionId,
      );
      for (let i = 0; i < 40; i++) {
        await new Promise<void>((resolve: () => void): void => {
          setTimeout((): void => resolve(), 50);
        });
        activeSessionId = BridgeHostRegistry.findActiveSessionIdForModule(requestedModules[0]);
        hasLiveWindows = wm.hasLiveUIAbilityWindows();
        if (activeSessionId === "" || hasLiveWindows) {
          break;
        }
      }
    }
    if (BridgeHostRegistry.isProcessExiting()) {
      // The session entered final teardown while this launch was deferred/waiting; the process
      // runtime is exiting, so do not restore windows or initialize a new session.
      this.terminateLaunchInExitingProcess();
      return;
    }
    if (activeSessionId !== "" || hasLiveWindows) {
      if (activeSessionId !== "" && initialUri !== "") {
        BridgeHostRegistry.setLatestWantUri(activeSessionId, initialUri);
      }
      if (wm !== null) {
        const primaryId = wm.getPrimaryWindowId();
        // Only a handed-off primary (independent UIAbility window, id > 0) needs an explicit
        // restore/focus. Id 0 is the main window of the fresh Ability: the system already brings
        // the main Ability to the foreground on launch (same convention as menu `showAbility`
        // and StatusBarUtils), and -1 means no primary stage remains (teardown in progress).
        if (primaryId > 0) {
          try {
            const primaryWindow = wm.getPrimaryWindow();
            if (primaryWindow !== undefined) {
              await wm.restoreWindow(primaryId, { window: primaryWindow, focus: true });
            } else {
              await wm.restoreWindow(primaryId, { focus: true });
            }
          } catch (e) {
            hilog.warn(
              DOMAIN,
              "NativeAbility",
              "recoverExistingSession: restore primary window %{public}d failed: %{public}s",
              primaryId,
              String(e),
            );
          }
        }
      }
      hilog.info(
        DOMAIN,
        "NativeAbility",
        "Duplicate launch terminated; existing session %{public}s kept alive",
        activeSessionId === "" ? "(none)" : activeSessionId,
      );
      try {
        await this.context.terminateSelf();
      } catch (e) {
        hilog.warn(
          DOMAIN,
          "NativeAbility",
          "recoverExistingSession: terminateSelf failed: %{public}s",
          String(e),
        );
      }
      return;
    }
    // The existing session was finalized between detection and recovery; initialize normally.
    hilog.info(
      DOMAIN,
      "NativeAbility",
      "recoverExistingSession: no active session remains; initializing new session",
    );
    this.deferredToExistingSession = false;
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
    const deferredStage = this.deferredWindowStage;
    this.deferredWindowStage = undefined;
    if (deferredStage !== undefined) {
      this.onWindowStageCreate(deferredStage);
    }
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
      this.publishStorage("bridgeSessionId", sessionId);
    } catch (error) {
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
      createSubWindow: (config: SubWindowOptions): Promise<number> =>
        BridgeHostRegistry.createSubWindowForSession(sessionId, moduleName, config),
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
    if (this.deferredToExistingSession) {
      // D10: keep the stage only for the fallback where the existing session disappears before
      // recovery; never load content into a duplicate main window.
      this.deferredWindowStage = windowStage;
      return;
    }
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

      SessionWindowEvents.detach(this.bridgeSessionId);
      this.windowObserver.detach();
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
    if (!this.acceptingLifecycle) {
      // Deferred duplicate launch (D10): the captured stage is gone; never replay a destroyed
      // WindowStage into onWindowStageCreate if the existing session ends before recovery.
      this.deferredWindowStage = undefined;
      return;
    }
    this.windowStageGeneration += 1;
    this.windowObserver.detach();
    this.displayMonitor.unregister();
    this.unregisterOwnedWindowStage();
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
    const wm = WindowManager.tryGetInstance();
    const survivingWindow =
      sessionId !== "" && wm !== null && wm.hasLiveUIAbilityWindowsExcluding(MAIN_WINDOW_ID);
    // During explicit exit a UIAbility whose terminateSelf failed must not receive the session
    // as a survivor; the exiting process finalizes instead.
    const hasSurvivors = survivingWindow && !BridgeHostRegistry.isProcessExiting();
    if (survivingWindow && !hasSurvivors) {
      hilog.warn(
        DOMAIN,
        "NativeAbility",
        "Main window stage destroyed during process exit with remaining UIAbility windows; deferring session finalization to onDestroy (session %{public}s)",
        sessionId,
      );
    }
    if (hasSurvivors) {
      this.handoffPending = true;
      // Take over window event forwarding synchronously after the main-window observer was
      // detached: the surviving independent windows keep emitting hub events during handoff.
      SessionWindowEvents.attach(sessionId);
      // Close the handoff gap: unregisterOwnedWindowStage just unbound the main stage from
      // ProcessInitializer while the context mapping still pointed at the main stage, so a
      // window created before handoffSession rebinds would hit "WindowStage not ready for
      // module". unregisterOwnedWindowStage already promoted the survivor to primary, so
      // rebind to the current primary right away (handoffSession re-applies the same values
      // when it completes).
      const primaryContext = wm.getPrimaryContext();
      const primaryStage = wm.getPrimaryStage();
      if (primaryContext !== undefined && primaryStage !== undefined) {
        for (const runtime of this.moduleRuntimes) {
          ProcessInitializer.rebindPrimaryContext(runtime.moduleName, primaryContext, primaryStage);
        }
      }
      hilog.info(
        DOMAIN,
        "NativeAbility",
        "Main window stage destroyed with surviving UIAbility windows; deferring teardown to handoff (session %{public}s)",
        sessionId,
      );
      return;
    }
    this.handoffPending = false;
    void this.enqueueLifecycleOperation("window-stage-destroy", async (): Promise<void> => {
      await this.destroyWindowStageIfActive();
    });
  }

  private async destroyWindowStageIfActive(): Promise<void> {
    if (!this.windowStageActive) return;
    this.windowStageActive = false;
    this.windowObserver.detach();
    this.unregisterOwnedWindowStage();
    const sessionId = this.bridgeSessionId;
    if (sessionId) {
      await Promise.all(
        this.moduleRuntimes.map((r) =>
          BridgeHostRegistry.clearWindowStage(sessionId, r.moduleName).catch((e: Error): void => {
            hilog.warn(
              DOMAIN,
              "NativeAbility",
              "clearWindowStage failed for %{public}s: %{public}s",
              r.moduleName,
              String(e),
            );
          }),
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

  /**
   * Handoff-only main stage cleanup: clears the main WindowStage from the bridge hosts and
   * notifies Rust of `onWindowStageDestroy(0)` without disposing process-wide renders.
   */
  private async destroyMainWindowStageForHandoff(): Promise<void> {
    if (!this.windowStageActive) {
      this.handoffPending = false;
      return;
    }
    this.windowStageActive = false;
    this.handoffPending = false;
    this.windowObserver.detach();
    this.displayMonitor.unregister();
    this.unregisterOwnedWindowStage();
    const sessionId = this.bridgeSessionId;
    if (sessionId) {
      // Synchronous hand-off from the instance observer to the session-level forwarder (no await
      // between detach and attach, so surviving window events are not lost during handoff).
      SessionWindowEvents.attach(sessionId);
      await Promise.all(
        this.moduleRuntimes.map((r) =>
          BridgeHostRegistry.clearWindowStage(sessionId, r.moduleName).catch((e: Error): void => {
            hilog.warn(
              DOMAIN,
              "NativeAbility",
              "clearWindowStage failed for %{public}s: %{public}s",
              r.moduleName,
              String(e),
            );
          }),
        ),
      );
    }
    for (const runtime of this.moduleRuntimes) {
      try {
        runtime.module.disposeWindowRender?.(MAIN_WINDOW_ID);
      } catch (e) {
        hilog.warn(
          DOMAIN,
          "NativeAbility",
          "disposeWindowRender(0) fallback failed for %{public}s: %{public}s",
          runtime.moduleName,
          String(e),
        );
      }
    }
    this.forEachLifecycle((lifecycle) =>
      lifecycle.windowStageEventCallback.onWindowStageDestroy(MAIN_WINDOW_ID),
    );
  }

  /**
   * Hands the active bridge session to a surviving independent UIAbility window when the main
   * Ability is destroyed. Must not release shared session state (AppStorage, lifecycle map,
   * bridges, or hosts); only the main stage and this Ability instance's own fields are cleared.
   */
  private async handoffSession(sessionId: string): Promise<void> {
    const wm = WindowManager.tryGetInstance();
    if (this.bridgeSessionId !== sessionId) {
      return;
    }
    if (wm === null || !BridgeHostRegistry.isSessionActive(sessionId)) {
      hilog.info(
        DOMAIN,
        "NativeAbility",
        "handoffSession aborted: session %{public}s is no longer active",
        sessionId,
      );
      this.clearInstanceAfterHandoff(sessionId);
      return;
    }
    if (BridgeHostRegistry.isProcessExiting()) {
      hilog.info(
        DOMAIN,
        "NativeAbility",
        "handoffSession skipped: process is exiting; finalizing session %{public}s",
        sessionId,
      );
      await this.finalizeSessionNow(sessionId);
      return;
    }
    if (!wm.hasLiveUIAbilityWindowsExcluding(MAIN_WINDOW_ID)) {
      hilog.info(
        DOMAIN,
        "NativeAbility",
        "handoffSession fallback: no surviving UIAbility windows for session %{public}s",
        sessionId,
      );
      await this.finalizeSessionNow(sessionId);
      return;
    }
    const survivorId = wm.selectSurvivorWindowId(MAIN_WINDOW_ID);
    if (survivorId === undefined || !wm.promotePrimaryStage(survivorId)) {
      hilog.warn(
        DOMAIN,
        "NativeAbility",
        "handoffSession fallback: no promotable survivor stage for session %{public}s",
        sessionId,
      );
      await this.finalizeSessionNow(sessionId);
      return;
    }
    const survivorContext = wm.getPrimaryContext();
    const survivorStage = wm.getPrimaryStage();
    if (survivorContext === undefined || survivorStage === undefined) {
      hilog.warn(
        DOMAIN,
        "NativeAbility",
        "handoffSession fallback: survivor stage %{public}d has no context/stage",
        survivorId,
      );
      await this.finalizeSessionNow(sessionId);
      return;
    }

    await this.destroyMainWindowStageForHandoff();
    if (this.bridgeSessionId !== sessionId || !BridgeHostRegistry.isSessionActive(sessionId)) {
      hilog.info(
        DOMAIN,
        "NativeAbility",
        "handoffSession aborted after main stage cleanup (session %{public}s)",
        sessionId,
      );
      this.clearInstanceAfterHandoff(sessionId);
      return;
    }

    // Re-resolve the primary stage after the async main-stage cleanup: the initially selected
    // survivor may have been destroyed (or the last survivor may have closed) while
    // destroyMainWindowStageForHandoff was awaiting. Following the current primary avoids
    // rebinding a dead stage.
    const targetId = wm.getPrimaryWindowId();
    const targetContext = wm.getPrimaryContext();
    const targetStage = wm.getPrimaryStage();
    if (targetId < 0 || targetContext === undefined || targetStage === undefined) {
      hilog.info(
        DOMAIN,
        "NativeAbility",
        "handoffSession: no live primary stage remains after main stage cleanup; finalizing session %{public}s",
        sessionId,
      );
      await this.finalizeSessionNow(sessionId);
      return;
    }
    if (targetId !== survivorId) {
      // The selected survivor closed during cleanup; its own stage destroy already promoted the
      // new primary and `SessionTeardown.propagatePrimaryPromotion` owns the rebind + Rust
      // promotion notify for it. Doing it again here would double-rebind the bridge hosts and
      // deliver window-stage-create/ui-context-ready twice.
      hilog.info(
        DOMAIN,
        "NativeAbility",
        "handoffSession: primary moved from %{public}d to %{public}d during cleanup; newer promotion owns the rebind (session %{public}s)",
        survivorId,
        targetId,
        sessionId,
      );
      this.clearInstanceAfterHandoff(sessionId);
      return;
    }
    // Update the ProcessInitializer mapping before rebindPrimary delivers plugin lifecycle so
    // plugins see the new primary context/stage while handling window-stage-create/ui-context-ready.
    for (const runtime of this.moduleRuntimes) {
      ProcessInitializer.rebindPrimaryContext(runtime.moduleName, targetContext, targetStage);
    }
    try {
      await BridgeHostRegistry.rebindPrimary(sessionId, targetId, targetContext, targetStage);
    } catch (e) {
      hilog.error(
        DOMAIN,
        "NativeAbility",
        "handoffSession: rebindPrimary failed for session %{public}s: %{public}s",
        sessionId,
        String(e),
      );
      this.clearInstanceAfterHandoff(sessionId);
      return;
    }
    if (this.bridgeSessionId !== sessionId || !BridgeHostRegistry.isSessionActive(sessionId)) {
      hilog.info(
        DOMAIN,
        "NativeAbility",
        "handoffSession aborted after primary rebind (session %{public}s)",
        sessionId,
      );
      this.clearInstanceAfterHandoff(sessionId);
      return;
    }
    if (wm.getPrimaryWindowId() !== targetId) {
      hilog.info(
        DOMAIN,
        "NativeAbility",
        "handoffSession: primary changed again during rebind (target=%{public}d, now=%{public}d); newer promotion owns the session",
        targetId,
        wm.getPrimaryWindowId(),
      );
      this.clearInstanceAfterHandoff(sessionId);
      return;
    }
    let survivorNativeWindowId = 0;
    try {
      const nativeId = wm.getPrimaryWindow()?.getWindowProperties().id;
      if (typeof nativeId === "number" && Number.isFinite(nativeId) && nativeId > 0) {
        survivorNativeWindowId = Math.floor(nativeId);
      }
    } catch {}
    notifyPrimaryStagePromoted(
      sessionId,
      targetId,
      survivorNativeWindowId,
      this.moduleRuntimes.map(
        (runtime: NativeModuleRuntime): PrimaryStagePromotedTarget => ({
          moduleName: runtime.moduleName,
          onPrimaryStagePromoted: (windowId: number, nativeWindowId: number): boolean | void =>
            runtime.lifecycle.windowStageEventCallback.onPrimaryStagePromoted?.(
              windowId,
              nativeWindowId,
            ),
        }),
      ),
      (error: Error): void => this.logLifecycleCallbackError(error),
    );
    hilog.info(
      DOMAIN,
      "NativeAbility",
      "Session %{public}s handed off to primary stage windowId=%{public}d",
      sessionId,
      targetId,
    );
    this.clearInstanceAfterHandoff(sessionId);
  }

  private clearInstanceAfterHandoff(sessionId: string): void {
    this.bridgeSessionId = "";
    this.moduleRuntimes = [];
    this.windowStageActive = false;
    this.handoffPending = false;
    this.registeredWindowStage = undefined;
    if (sessionId) {
      clearWindowNativeMouseTracked(sessionId, MAIN_WINDOW_ID);
    }
    // LocalStorage only: AppStorage.bridgeSessionId is shared with the surviving windows.
    this.publishStorage("bridgeSessionId", "", false);
  }

  private async finalizeSessionNow(sessionId: string): Promise<void> {
    if (this.bridgeSessionId !== sessionId) {
      return;
    }
    SessionWindowEvents.detach(sessionId);
    BridgeHostRegistry.markProcessExiting();
    BridgeHostRegistry.beginClosing(sessionId);
    this.notifyRuntimesDestroy(this.moduleRuntimes);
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
    this.deferredToExistingSession = false;
    this.deferredWindowStage = undefined;
    this.abilityGeneration += 1;
    this.windowStageGeneration += 1;
    this.windowObserver.detach();
    this.displayMonitor.unregister();
    this.unregisterOwnedWindowStage();
    const sessionId = this.bridgeSessionId;
    if (!sessionId) {
      return Promise.resolve();
    }
    const wm = WindowManager.tryGetInstance();
    const survivingWindow = wm !== null && wm.hasLiveUIAbilityWindowsExcluding(MAIN_WINDOW_ID);
    // Explicit exit with a failed survivor: finalize rather than hand the session off.
    const hasSurvivors = survivingWindow && !BridgeHostRegistry.isProcessExiting();
    if (survivingWindow && !hasSurvivors) {
      hilog.warn(
        DOMAIN,
        "NativeAbility",
        "onDestroy during process exit with remaining UIAbility windows; finalizing session %{public}s",
        sessionId,
      );
    }
    if (hasSurvivors) {
      SessionWindowEvents.attach(sessionId);
      hilog.info(
        DOMAIN,
        "NativeAbility",
        "onDestroy with surviving UIAbility windows; handing off session %{public}s",
        sessionId,
      );
      return this.enqueueLifecycleOperation("ability-destroy-handoff", async (): Promise<void> => {
        await this.handoffSession(sessionId);
      });
    }
    SessionWindowEvents.detach(sessionId);
    if (this.handoffPending) {
      hilog.info(
        DOMAIN,
        "NativeAbility",
        "Handoff was pending but no survivors remain; finalizing session %{public}s",
        sessionId,
      );
    }
    this.handoffPending = false;
    // No surviving UIAbility windows: this is the final teardown of the process's session.
    BridgeHostRegistry.markProcessExiting();
    if (!BridgeHostRegistry.isSessionActive(sessionId)) {
      // SessionTeardown (last-survivor path) or another finalizer already began closing this
      // session; do not run a second concurrent finalize.
      hilog.info(
        DOMAIN,
        "NativeAbility",
        "onDestroy: session %{public}s is already closing or finalized; skipping duplicate finalize",
        sessionId,
      );
      this.clearInstanceAfterHandoff(sessionId);
      return Promise.resolve();
    }
    BridgeHostRegistry.beginClosing(sessionId);
    this.notifyRuntimesDestroy(this.moduleRuntimes);
    return this.enqueueLifecycleOperation("ability-destroy", async (): Promise<void> => {
      await this.finalizeSessionNow(sessionId);
    });
  }

  onNewWant(want: Want, launchParam: AbilityConstant.LaunchParam): void {
    if (!this.acceptingLifecycle) {
      if (this.deferredToExistingSession && want.uri) {
        const activeSessionId = BridgeHostRegistry.findActiveSessionIdForModule(
          this.deferredModuleName,
        );
        if (activeSessionId !== "") {
          BridgeHostRegistry.setLatestWantUri(activeSessionId, want.uri);
        }
      }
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
