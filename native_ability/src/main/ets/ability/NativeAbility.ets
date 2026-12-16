import { AbilityConstant, Configuration, UIAbility, Want } from "@kit.AbilityKit";
import common from "@ohos.app.ability.common";
import window from "@ohos.window";
import display from "@ohos.display";
import { deviceInfo } from "@kit.BasicServicesKit";
import { hilog } from "@kit.PerformanceAnalysisKit";
import * as Entry from "../components/MainPage";
import { BridgeHostRegistry, ComponentWindowChannel } from "../bridge/BridgeHost";
import { NativeModuleLoader } from "../runtime/NativeModuleLoader";
import { AbilityStateCodec } from "../runtime/AbilityStateCodec";
import { SerialTaskQueue } from "../runtime/SerialTaskQueue";
import {
  AbilityInitContext,
  ApplicationLifecycle,
  BridgeBindings,
  BridgeAbilityCreateLifecyclePayload,
  BridgeEmptyLifecyclePayload,
  BridgeLifecycleEvent,
  BridgeMemoryLevelLifecyclePayload,
  BridgePluginFactory,
  BridgeWindowStageEventLifecyclePayload,
  DisplayPosition,
  Module,
  SubWindowOptions,
} from "./type";
import { getMenuBarPort } from "../components/MenuBarSlot";
import {
  WindowManager,
  WindowSizeEventWrap,
  WindowRectEventWrap,
  WindowFocusEventWrap,
  WindowAvoidAreaEventWrap,
} from "../window/WindowManager";
import { clearWindowNativeMouseTracked, setWindowNativeMouseTracked } from "../helper/cursor_feed";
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
}

export class NativeAbility extends UIAbility {
  public moduleName: string | string[] = "";
  public defaultPage: boolean = true;
  public loadMode: "async" | "sync" = "async";
  public independentWindowAbility?: string;
  // Subclasses (EntryAbility) override this with the ArkTS BridgePlugin factories
  // matching the Rust-declared plugin ids. BridgeHostRegistry.prepare installs them
  // into every module host for this Ability session.
  public bridgePlugins: BridgePluginFactory[] = [];

  private moduleRuntimes: NativeModuleRuntime[] = [];
  private bridgeSessionId: string = "";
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
  private observedWindowStage?: window.WindowStage;
  private registeredWindowStage?: window.WindowStage;
  private observedMainWindow?: window.Window;
  private mainSizeListener?: (size: window.Size) => void;
  private mainRectListener?: (options: window.RectChangeOptions) => void;
  private mainAvoidAreaListener?: (options: window.AvoidAreaOptions) => void;
  private mainKeyboardListener?: (height: number) => void;
  private mainStatusListener?: (statusType: window.WindowStatusType) => void;
  private wmCallbackCleanups: (() => void)[] = [];

  // Kept as an arrow-function field so detachWindowListeners can pass the exact same
  // reference to windowStage.off("windowStageEvent", ...).
  private readonly onWindowStageEvent = (event: window.WindowStageEventType): void => {
    if (!this.acceptingLifecycle || this.observedWindowStage === undefined) {
      return;
    }
    void this.enqueueLifecycleOperation("window-stage-event", async (): Promise<void> => {
      this.forEachLifecycle((lifecycle) =>
        lifecycle.windowStageEventCallback.onWindowStageEvent(event),
      );
      await this.notifyBridgeLifecycle({
        kind: "window-stage-event",
        payload: new BridgeWindowStageEventLifecyclePayload(event),
      });
    });
  };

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
  ): NativeModuleRuntime[] {
    const sessionId = this.bridgeSessionId;
    if (!sessionId || !this.acceptingLifecycle) {
      return [];
    }
    const recipients: NativeModuleRuntime[] = [];
    for (const runtime of this.moduleRuntimes) {
      const info = BridgeHostRegistry.getComponentWindowBindingInfo(sessionId, runtime.moduleName);
      if (!info.bound) {
        recipients.push(runtime);
      } else if (includeChannelFallback && info.window === mainWin && !info.hasChannel(channel)) {
        recipients.push(runtime);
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

  onCreate(want: Want, launchParam: AbilityConstant.LaunchParam): void {
    // Current ability name, consumed by the statusbar plugin package's click
    // handlers (startAbility restore Want). AppStorage contract key — see
    // StatusBarUtils.ets (plugins/statusbar); core must not import the package.
    AppStorage.setOrCreate("__openharmony_ability_current_ability_name__", want.abilityName ?? "");
    // Populate AppStorage keys consumed by DeepLinkPlugin.ets (get-initial-uri /
    // get-latest-uri bridge actions, keys INITIAL_WANT_URI_KEY/LATEST_WANT_URI_KEY).
    // Contract documented in DeepLinkPlugin.ets. Was never written before.
    AppStorage.setOrCreate("initialWantUri", want.uri ?? "");
    AppStorage.setOrCreate("wantUri", want.uri ?? "");

    hilog.info(
      DOMAIN,
      "NativeAbility",
      "onCreate - moduleName: %{public}s",
      JSON.stringify(this.moduleName),
    );

    const isRestore: boolean =
      (want.parameters?.["ohos.ability.params.abilityRecoveryRestart"] as boolean) ?? false;
    const savedState = want.parameters?.[STATE_KEY];
    const state = isRestore && savedState !== undefined ? savedState.toString() : "";
    const requestedModules = this.resolveModuleNames();
    // A single module owns its state string verbatim, even if business data happens to begin with
    // the framework's multi-module prefix. Only multi-module sessions interpret the state map.
    let restoredStateMap: Record<string, string> = {};
    if (requestedModules.length > 1) {
      restoredStateMap = this.parseSavedStateMap(state);
    }

    this.acceptingLifecycle = true;
    const generation = ++this.abilityGeneration;
    this.updateAppStorage("moduleName", this.moduleName);
    this.updateAppStorage("loadMode", this.loadMode);
    void this.enqueueLifecycleOperation("ability-create", async (): Promise<void> => {
      await this.initializeSession(
        requestedModules,
        restoredStateMap,
        state,
        generation,
        want,
        launchParam,
      );
    });
  }

  private async initializeSession(
    requestedModules: string[],
    restoredStateMap: Record<string, string>,
    fallbackState: string,
    generation: number,
    want: Want,
    launchParam: AbilityConstant.LaunchParam,
  ): Promise<void> {
    const context = this.context as common.UIAbilityContext;

    // Process-level initialization, once per process (adaptation line): WindowManager
    // singleton, custom-scheme probing + web-engine init, createSubWindow TSFN hookup
    // and the primary-module AppStorage publish consumed by FloatPage / the
    // windowStatusChange fan-in below. Idempotent for subsequent Ability instances;
    // module loading itself is re-done transactionally below via NativeModuleLoader.
    await ProcessInitializer.initialize(context, this.moduleName, this.loadMode, want);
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
        this.forEachLifecycle((lifecycle) => lifecycle.windowStageEventCallback.onAbilityDestroy());
      } finally {
        // A duplicated platform create is not expected, but treating replacement as a complete
        // teardown prevents an old component root from surviving into the new bridge session.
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
    this.bridgeSessionId = "";
    this.moduleRuntimes = [];
    this.windowStageActive = false;
    this.updateAppStorage("bridgeSessionId", "");

    // Prepare hosts without activating `ability` plugins. Their onInstall hooks are allowed to
    // call Rust synchronously, so module.init and both sinks must exist first.
    const sessionId = BridgeHostRegistry.prepare(requestedModules, context, this.bridgePlugins);
    this.bridgeSessionId = sessionId;
    hilog.info(DOMAIN, "NativeAbility", "Bridge session created: %{public}s", sessionId);

    const loadedModules: LoadedNativeModule[] = [];
    const initializedRuntimes: NativeModuleRuntime[] = [];
    try {
      // Loading is transactional. Parallel arrays and partial "continue after error" states made
      // a module name point at the wrong lifecycle object after one dynamic import failed.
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
        const runtime: NativeModuleRuntime = {
          moduleName: loaded.moduleName,
          module: loaded.module,
          lifecycle,
          bridgeOwner,
        };
        initializedRuntimes.push(runtime);
        BridgeHostRegistry.configurePlugins(sessionId, loaded.moduleName, lifecycle.bridgePlugins);
        BridgeHostRegistry.attachApplicationLifecycle(sessionId, loaded.moduleName, lifecycle);
        this.attachBridgeSinks(sessionId, loaded.moduleName, loaded.module);
      }

      // Register every runtime BEFORE the ability-create NAPI dispatch below. The dispatch is
      // synchronous, but keeping the batch assignment in one place guarantees forEachLifecycle
      // below reaches all modules of this session (the single-runtime push per iteration of the
      // adaptation line had the same goal, with interleaving hazards the queue now removes).
      this.moduleRuntimes = initializedRuntimes;

      // Dispatch AbilityCreated into the Rust bridge registry. This NAPI callback is the ONLY
      // path that flips Rust `BridgePluginRegistryState.session_active` to true
      // (bridge/mod.rs dispatch_lifecycle → AbilityCreated). Without it, every main-thread
      // reverse event the ArkTS webview engine emits during `WebviewClient::create`
      // (seal-engine-schemes / before-engine-init / controller-attached) is rejected with
      // "outside an active Ability session". activateAbility only sets the ArkTS abilityReady
      // flag and delivers to ArkTS plugin.onLifecycle — it does NOT reach Rust
      // dispatch_lifecycle, so it cannot substitute for this call.
      // Ordering: strictly after the batch assignment above and strictly before the
      // activateAbility loop below.
      for (const runtime of initializedRuntimes) {
        const restoredState = restoredStateMap[runtime.moduleName] ?? fallbackState;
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
        // Mirror onNewWant: feed the cold-start want.uri into the Rust-side
        // INITIAL_WANT_URI Mutex via the NAPI on_ability_create_with_want closure
        // (lifecycle.rs → store_initial_want_uri). Without this, deep-link
        // getCurrent() lazy-take returns null on cold start.
        // isContinuation/parametersJson additionally feed the Rust-side continuation
        // storage (app.rs CONTINUATION_RESTORE/CONTINUATION_DATA) for cross-device
        // app-continuation restore; launchReason is compared symbolically here (never
        // sent as a raw number across the bridge).
        try {
          const isContinuation =
            launchParam.launchReason === AbilityConstant.LaunchReason.CONTINUATION;
          runtime.lifecycle.windowStageEventCallback.onAbilityCreateWithWant({
            uri: want.uri ?? "",
            isContinuation,
            parametersJson: JSON.stringify(want.parameters ?? {}),
          });
        } catch (e) {
          hilog.error(
            DOMAIN,
            "NativeAbility",
            "onAbilityCreateWithWant failed for %{public}s: %{public}s",
            runtime.moduleName,
            String(e),
          );
        }
      }

      const abilityActivations: Promise<void>[] = [];
      for (const runtime of initializedRuntimes) {
        abilityActivations.push(
          BridgeHostRegistry.activateAbility(sessionId, runtime.moduleName, {
            kind: "ability-create",
            payload: new BridgeAbilityCreateLifecyclePayload(
              restoredStateMap[runtime.moduleName] ?? fallbackState,
            ),
          }),
        );
      }
      await Promise.all(abilityActivations);
      this.assertInitializationActive(generation);
      // Publish only a fully initialized session. DefaultXComponent must never observe a host
      // whose native module has not attached its bridge endpoints and lifecycle sinks yet.
      this.updateAppStorage("bridgeSessionId", sessionId);
    } catch (error) {
      // Promise.all may reject while another module's install hook is still active. Close every
      // host first so no late hook can enter Rust while its bridge is being released below.
      BridgeHostRegistry.beginClosing(sessionId);
      for (const runtime of initializedRuntimes.slice().reverse()) {
        try {
          runtime.lifecycle.windowStageEventCallback.onAbilityDestroy();
        } catch {}
      }
      this.releaseModuleBridges(initializedRuntimes);
      await BridgeHostRegistry.dispose(sessionId);
      if (this.bridgeSessionId === sessionId) {
        this.bridgeSessionId = "";
        this.moduleRuntimes = [];
        this.updateAppStorage("bridgeSessionId", "");
      }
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

  /**
   * Adds framework or subclass work to the one Ability-scoped lifecycle queue. OpenHarmony does
   * not await onCreate/onWindowStageCreate/onWindowStageDestroy, so those callbacks only capture
   * their arguments synchronously; this queue is the actual ordering barrier.
   */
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

  // Delegates to ProcessInitializer so the base main-line context (basePath/prefPath/
  // locales/resourceManager/configuration) has a single construction site.
  protected createInitContext(moduleName: string): AbilityInitContext {
    return ProcessInitializer.createInitContext(
      this.context as common.UIAbilityContext,
      moduleName,
    );
  }

  /**
   * Wires both scoped ArkTS -> Rust ports immediately after module.init. The lifecycle sink lets
   * BridgeHost serialize UI readiness with ArkTS plugin installation instead of relying on
   * Promise microtask timing in DefaultXComponent.
   */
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

  /**
   * Creates the Ability-session transport for one native module. It deliberately lives here,
   * not in DefaultXComponent: ability-only plugins must work before a render surface appears and
   * must survive a component disappear/reappear cycle within the same Ability.
   */
  private createBridgeBindings(sessionId: string, moduleName: string): BridgeBindings {
    return {
      bridgeInvoke: async (
        pluginId: string,
        action: string,
        requestTypeName: string,
        responseTypeName: string,
        value: ESObject,
        timeoutMs: number,
      ): Promise<ESObject> => {
        return await BridgeHostRegistry.invokeAsync(
          sessionId,
          moduleName,
          pluginId,
          action,
          requestTypeName,
          responseTypeName,
          value,
          timeoutMs,
        );
      },
      bridgeInvokeSync: (
        pluginId: string,
        action: string,
        requestTypeName: string,
        responseTypeName: string,
        value: ESObject,
      ): ESObject => {
        return BridgeHostRegistry.invokeSync(
          sessionId,
          moduleName,
          pluginId,
          action,
          requestTypeName,
          responseTypeName,
          value,
        );
      },
      // MainThreadScheduler runs the Rust closure inside this TSFN callback before invoking this
      // no-op function. It intentionally carries no component or capability state.
      bridgeDispatch: (): void => {},
      createSubWindow: (config: SubWindowOptions): Promise<number> =>
        ProcessInitializer.createSubWindowForModule(moduleName, config),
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
      deliveries.push(this.notifyModuleBridgeLifecycle(sessionId, runtime.moduleName, event));
    }
    await Promise.all(deliveries);
  }

  private async notifyModuleBridgeLifecycle(
    sessionId: string,
    moduleName: string,
    event: BridgeLifecycleEvent,
  ): Promise<void> {
    try {
      await BridgeHostRegistry.emitLifecycle(sessionId, moduleName, event);
    } catch (e) {
      hilog.error(
        DOMAIN,
        "NativeAbility",
        "bridge lifecycle '%{public}s' failed for %{public}s: %{public}s",
        event.kind,
        moduleName,
        String(e),
      );
    }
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

      // First inject the ArkTS WindowStage object. Rust readiness is then advanced before ArkTS
      // plugin installation/lifecycle delivery can emit a synchronous event back into Rust.
      const stageAssignments: Promise<void>[] = [];
      for (const runtime of this.moduleRuntimes) {
        stageAssignments.push(
          BridgeHostRegistry.setWindowStage(sessionId, runtime.moduleName, windowStage),
        );
      }
      await Promise.all(stageAssignments);
      this.assertWindowStageActive(generation);
      this.detachWindowListeners();
      this.registeredWindowStage = windowStage;
      for (const r of this.moduleRuntimes) ProcessInitializer.bindStage(r.moduleName, windowStage);
      let mainNativeWindowId = 0;
      try {
        mainNativeWindowId = windowStage.getMainWindowSync().getWindowProperties().id;
      } catch {}
      let allNativeMouseTracked = this.moduleRuntimes.length > 0;
      this.forEachLifecycle((lifecycle) => {
        const tracked = lifecycle.windowStageEventCallback.onWindowStageCreate(mainNativeWindowId);
        if (tracked !== true) {
          allNativeMouseTracked = false;
        }
      });
      setWindowNativeMouseTracked(MAIN_WINDOW_ID, allNativeMouseTracked);
      this.windowStageActive = true;
      await this.notifyBridgeLifecycle({
        kind: "window-stage-create",
        payload: new BridgeEmptyLifecyclePayload(),
      });
      this.assertWindowStageActive(generation);

      // ── OHOS platform wiring (adaptation line) ──
      // Everything in this block must run after the bridge window-stage assignment +
      // window-stage-create lifecycle above (plugins may resolve windows / emit reverse
      // events into Rust) and before the page content loads at the bottom of this queue
      // operation, so the WindowManager registry and the menubar are ready when the first
      // component attaches.
      const wm = WindowManager.getInstance();
      wm.registerUIAbilityStage(0, windowStage, this.context, false);
      hilog.info(DOMAIN, "NativeAbility", "onWindowStageCreate: windowId=0 transparent=false");

      const onRect = (wrapped: WindowRectEventWrap): void => {
        this.forEachLifecycle((lifecycle) =>
          lifecycle.windowStageEventCallback.onWindowRectChange(wrapped),
        );
      };
      wm.registerRectChangeCallback(onRect);
      this.wmCallbackCleanups.push((): void => wm.unregisterRectChangeCallback(onRect));
      const onFocus = (wrapped: WindowFocusEventWrap): void => {
        const copy: WindowFocusEventWrap = { windowId: wrapped.windowId, focused: wrapped.focused };
        const deliver = (lifecycle: ApplicationLifecycle): void => {
          if (typeof lifecycle.windowStageEventCallback.onWindowFocusChange === "function") {
            lifecycle.windowStageEventCallback.onWindowFocusChange(copy);
          }
        };
        if (wrapped.windowId === MAIN_WINDOW_ID) {
          let own = this.observedMainWindow;
          if (!own && this.registeredWindowStage) {
            try {
              own = this.registeredWindowStage.getMainWindowSync();
            } catch {}
          }
          if (!own || (wrapped.sourceWindow && wrapped.sourceWindow !== own)) return;
          for (const runtime of this.collectMainWindowRecipients(own, "focus")) {
            try {
              deliver(runtime.lifecycle);
            } catch (e) {
              this.logLifecycleCallbackError(e);
            }
          }
          return;
        }
        this.forEachLifecycle(deliver);
      };
      wm.registerFocusChangeCallback(onFocus);
      this.wmCallbackCleanups.push((): void => wm.unregisterFocusChangeCallback(onFocus));
      const onAvoid = (wrapped: WindowAvoidAreaEventWrap): void => {
        this.forEachLifecycle((lifecycle) =>
          lifecycle.windowStageEventCallback.onAvoidAreaChange(wrapped),
        );
      };
      wm.registerAvoidAreaChangeCallback(onAvoid);
      this.wmCallbackCleanups.push((): void => wm.unregisterAvoidAreaChangeCallback(onAvoid));
      const onClosed = (closedWindowId: number): void => {
        this.forEachLifecycle((lifecycle) => {
          if (typeof lifecycle.windowStageEventCallback.onSubWindowClosed === "function") {
            lifecycle.windowStageEventCallback.onSubWindowClosed(closedWindowId);
          }
        });
      };
      wm.registerWindowClosedCallback(onClosed);
      this.wmCallbackCleanups.push((): void => wm.unregisterWindowClosedCallback(onClosed));
      const onCloseReq = (closingWindowId: number): void => {
        this.forEachLifecycle((lifecycle) => {
          if (typeof lifecycle.windowStageEventCallback.onWindowCloseRequested === "function") {
            lifecycle.windowStageEventCallback.onWindowCloseRequested(closingWindowId);
          }
        });
      };
      wm.registerWindowCloseRequestedCallback(onCloseReq);
      this.wmCallbackCleanups.push((): void =>
        wm.unregisterWindowCloseRequestedCallback(onCloseReq),
      );
      const onStatus = (targetWindowId: number, statusType: number): void => {
        if (targetWindowId === MAIN_WINDOW_ID) {
          const mainWin = this.observedMainWindow ?? wm.getWindow(MAIN_WINDOW_ID);
          const recipients = mainWin
            ? this.collectMainWindowRecipients(mainWin, "status")
            : this.moduleRuntimes;
          for (const runtime of recipients) {
            try {
              if (
                typeof runtime.lifecycle.windowStageEventCallback.onWindowStatusChange ===
                "function"
              ) {
                runtime.lifecycle.windowStageEventCallback.onWindowStatusChange(
                  targetWindowId,
                  statusType,
                );
              }
            } catch (e) {
              this.logLifecycleCallbackError(e);
            }
          }
          return;
        }
        this.forEachLifecycle((lifecycle) => {
          if (typeof lifecycle.windowStageEventCallback.onWindowStatusChange === "function") {
            lifecycle.windowStageEventCallback.onWindowStatusChange(targetWindowId, statusType);
          }
        });
      };
      wm.registerWindowStatusChangeCallback(onStatus);
      this.wmCallbackCleanups.push((): void => wm.unregisterWindowStatusChangeCallback(onStatus));

      try {
        this.observedWindowStage = windowStage;
        windowStage.on("windowStageEvent", this.onWindowStageEvent);
      } catch (e) {
        hilog.error(DOMAIN, "NativeAbility", "windowStage.on failed: %{public}s", String(e));
      }

      try {
        const win = await windowStage.getMainWindow();
        this.assertWindowStageActive(generation);
        this.observedMainWindow = win;
        const stageGen = generation;

        const sizeListener = (size: window.Size): void => {
          if (this.windowStageGeneration !== stageGen || !this.acceptingLifecycle) {
            return;
          }
          const recipients = this.collectMainWindowRecipients(win, "size");
          if (recipients.length === 0) {
            return;
          }
          for (const runtime of recipients) {
            try {
              const wrapped: WindowSizeEventWrap = {
                windowId: 0,
                width: size.width,
                height: size.height,
              };
              runtime.lifecycle.windowStageEventCallback.onWindowSizeChange(wrapped);
            } catch (e) {
              this.logLifecycleCallbackError(e);
            }
          }
        };
        try {
          win.on("windowSizeChange", sizeListener);
          this.mainSizeListener = sizeListener;
        } catch (e) {
          hilog.warn(
            DOMAIN,
            "NativeAbility",
            "windowSizeChange registration failed: %{public}s",
            String(e),
          );
        }

        const rectListener = (options: window.RectChangeOptions): void => {
          if (this.windowStageGeneration !== stageGen || !this.acceptingLifecycle) {
            return;
          }
          const knownMainId = mainNativeWindowId > 0 ? mainNativeWindowId : undefined;
          const recipients = this.collectMainWindowRecipients(win, "rect");
          const notifyRecover = (id?: number): void => {
            if (!wm.onSystemWindowRecover(win)) return;
            try {
              getMenuBarPort(win, id ?? knownMainId, false)?.onMenubarVisibility(
                MAIN_WINDOW_ID,
                true,
              );
            } catch {}
          };
          if (recipients.length === 0) {
            if (options.reason === window.RectChangeReason.RECOVER) notifyRecover();
            return;
          }
          const sample = WindowManager.readWindowRectSample(win);
          if (options.reason === window.RectChangeReason.RECOVER) notifyRecover(sample.id);
          const wrapped = WindowManager.buildRectEventWrapFromSnapshot(
            0,
            options.reason,
            options.rect,
            sample.snapshot,
          );
          for (const runtime of recipients) {
            try {
              const copy: WindowRectEventWrap = {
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
              runtime.lifecycle.windowStageEventCallback.onWindowRectChange(copy);
            } catch (e) {
              this.logLifecycleCallbackError(e);
            }
          }
        };
        try {
          win.on("windowRectChange", rectListener);
          this.mainRectListener = rectListener;
          WindowManager.getInstance().setMainWindowRectSubscribed(win, true);
        } catch (e) {
          hilog.warn(
            DOMAIN,
            "NativeAbility",
            "windowRectChange registration failed: %{public}s",
            String(e),
          );
        }

        const avoidAreaListener = (options: window.AvoidAreaOptions): void => {
          if (this.windowStageGeneration !== stageGen || !this.acceptingLifecycle) {
            return;
          }
          const recipients = this.collectMainWindowRecipients(win, "avoid-area");
          if (recipients.length === 0) {
            return;
          }
          for (const runtime of recipients) {
            try {
              const wrapped: WindowAvoidAreaEventWrap = {
                windowId: 0,
                type: options.type,
                area: options.area,
              };
              runtime.lifecycle.windowStageEventCallback.onAvoidAreaChange(wrapped);
            } catch (e) {
              this.logLifecycleCallbackError(e);
            }
          }
        };
        try {
          win.on("avoidAreaChange", avoidAreaListener);
          this.mainAvoidAreaListener = avoidAreaListener;
        } catch (e) {
          hilog.warn(
            DOMAIN,
            "NativeAbility",
            "avoidAreaChange registration failed: %{public}s",
            String(e),
          );
        }

        const keyboardListener = (height: number): void => {
          if (this.windowStageGeneration !== stageGen || !this.acceptingLifecycle) {
            return;
          }
          const recipients = this.collectMainWindowRecipients(win, "keyboard");
          if (recipients.length === 0) {
            return;
          }
          for (const runtime of recipients) {
            try {
              runtime.lifecycle.keyboardEventCallback.onKeyboardHeightChange(height);
            } catch (e) {
              this.logLifecycleCallbackError(e);
            }
          }
        };
        try {
          win.on("keyboardHeightChange", keyboardListener);
          this.mainKeyboardListener = keyboardListener;
        } catch (e) {
          hilog.warn(
            DOMAIN,
            "NativeAbility",
            "keyboardHeightChange registration failed: %{public}s",
            String(e),
          );
        }

        // Forward system window status transitions (maximize/minimize/fullscreen/floating)
        // only to unbound or fallback main-window modules via collectMainWindowRecipients.
        try {
          const statusListener = (statusType: window.WindowStatusType): void => {
            if (this.windowStageGeneration !== stageGen || !this.acceptingLifecycle) {
              return;
            }
            const recipients = this.collectMainWindowRecipients(win, "status");
            for (const runtime of recipients) {
              try {
                if (
                  typeof runtime.lifecycle.windowStageEventCallback.onWindowStatusChange ===
                  "function"
                ) {
                  runtime.lifecycle.windowStageEventCallback.onWindowStatusChange(
                    MAIN_WINDOW_ID,
                    statusType,
                  );
                }
              } catch (e) {
                this.logLifecycleCallbackError(e);
              }
            }
          };
          win.on("windowStatusChange", statusListener);
          this.mainStatusListener = statusListener;
          // Seed initial status only for modules without an already-bound component.
          const initialStatus = win.getWindowStatus();
          const initialRecipients = this.collectMainWindowRecipients(win, "status", false);
          for (const runtime of initialRecipients) {
            try {
              if (
                typeof runtime.lifecycle.windowStageEventCallback.onWindowStatusChange ===
                "function"
              ) {
                runtime.lifecycle.windowStageEventCallback.onWindowStatusChange(
                  MAIN_WINDOW_ID,
                  initialStatus,
                );
              }
            } catch (e) {
              this.logLifecycleCallbackError(e);
            }
          }
        } catch (e) {
          hilog.warn(
            DOMAIN,
            "NativeAbility",
            "windowStatusChange registration failed: %{public}s",
            String(e),
          );
        }
      } catch (e) {
        hilog.error(
          DOMAIN,
          "NativeAbility",
          "Window event registration failed: %{public}s",
          String(e),
        );
      }
      this.assertWindowStageActive(generation);

      this.registerDisplayListeners();

      // Transparent window background/container color is applied in
      // DefaultXComponent.aboutToAppear (window fully ready there). The transparent
      // flag is stored in WindowManager.registerUIAbilityStage and applied via
      // WindowManager.applyTransparentBackground(windowId) in aboutToAppear.
      try {
        this.setupDesktopFlag();
      } catch (menuErr) {
        hilog.error(DOMAIN, "NativeAbility", "setupDesktopFlag threw: %{public}s", String(menuErr));
      }

      await this.loadWindowStageContent(windowStage);
      this.assertWindowStageActive(generation);

      // Seed outer + drawable rect snapshots after content load ONLY for modules
      // that do not already have an active component rect subscription (otherwise
      // BridgeHost already seeded the bound component's actual window once).
      try {
        const seedWindow = await windowStage.getMainWindow();
        this.assertWindowStageActive(generation);
        const recipients = this.collectMainWindowRecipients(seedWindow, "rect", false);
        if (recipients.length > 0) {
          const snapshot = WindowManager.readWindowRectSnapshot(seedWindow);
          if (snapshot) {
            for (const runtime of recipients) {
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
                  drawable: {
                    left: snapshot.drawable.left,
                    top: snapshot.drawable.top,
                    width: snapshot.drawable.width,
                    height: snapshot.drawable.height,
                  },
                };
                runtime.lifecycle.windowStageEventCallback.onWindowRectChange(wrapped);
              } catch (e) {
                this.logLifecycleCallbackError(e);
              }
            }
          }
        }
      } catch (e) {
        hilog.warn(DOMAIN, "NativeAbility", "rect cache seed failed: %{public}s", String(e));
      }
    });
  }

  // App-continuation target-side restore entry. When the system launches the target
  // Ability for a continuation it calls onWindowStageRestore instead of
  // onWindowStageCreate (verified on MateBook Pro OpenHarmony 6.1.0: cold-start
  // continuation also goes through this callback). Tauri does not use ArkUI
  // page-stack auto-restore — the continuation payload is a custom JSON route
  // (source onContinue → continuationData, target onCreate → onAbilityCreateWithWant
  // stores it in Rust) — so this must do the same loadContentByName + bridge
  // windowStage wiring as onWindowStageCreate, or the window stays empty →
  // SetUIContent timeout → white screen (app icon only).
  // Cold-start continuation: windowStageActive=false (onCreate does not set it) →
  // full setup. Warm continuation: windowStageActive=true (onWindowStageCreate
  // already ran the setup) → skip to avoid a duplicate load.
  // The signature must match the base UIAbility.onWindowStageRestore:
  // (windowStage) => void (no want/launchParam, not async).
  onWindowStageRestore(windowStage: window.WindowStage): void {
    if (this.windowStageActive) {
      hilog.info(
        DOMAIN,
        "NativeAbility",
        "onWindowStageRestore: stage already active (warm continuation), skipping full setup",
      );
      return;
    }
    hilog.info(
      DOMAIN,
      "NativeAbility",
      "onWindowStageRestore: cold continuation, delegating to window-stage setup",
    );
    void this.onWindowStageCreate(windowStage);
  }

  private static displayAddListener?: (displayId: number) => void;
  private static displayRemoveListener?: (displayId: number) => void;
  private static displayChangeListener?: (displayId: number) => void;
  private static displayListenerInstanceCount: number = 0;
  private displayListenersRegistered: boolean = false;

  private registerDisplayListeners(): void {
    NativeAbility.pushDisplayLayout();
    if (NativeAbility.displayListenerInstanceCount > 0 && NativeAbility.displayAddListener) {
      if (!this.displayListenersRegistered) {
        NativeAbility.displayListenerInstanceCount += 1;
        this.displayListenersRegistered = true;
      }
      return;
    }
    try {
      NativeAbility.displayAddListener = (displayId: number): void =>
        NativeAbility.onDisplayLayoutEvent("add", displayId);
      NativeAbility.displayRemoveListener = (displayId: number): void =>
        NativeAbility.onDisplayLayoutEvent("remove", displayId);
      NativeAbility.displayChangeListener = (displayId: number): void =>
        NativeAbility.onDisplayLayoutEvent("change", displayId);
      display.on("add", NativeAbility.displayAddListener);
      display.on("remove", NativeAbility.displayRemoveListener);
      display.on("change", NativeAbility.displayChangeListener);
      if (!this.displayListenersRegistered) {
        NativeAbility.displayListenerInstanceCount += 1;
        this.displayListenersRegistered = true;
      }
    } catch (e) {
      hilog.warn(
        DOMAIN,
        "NativeAbility",
        "display.on(add/remove/change) registration failed: %{public}s",
        String(e),
      );
      if (NativeAbility.displayAddListener) {
        try {
          display.off("add", NativeAbility.displayAddListener);
        } catch {}
      }
      if (NativeAbility.displayRemoveListener) {
        try {
          display.off("remove", NativeAbility.displayRemoveListener);
        } catch {}
      }
      if (NativeAbility.displayChangeListener) {
        try {
          display.off("change", NativeAbility.displayChangeListener);
        } catch {}
      }
      NativeAbility.displayAddListener = undefined;
      NativeAbility.displayRemoveListener = undefined;
      NativeAbility.displayChangeListener = undefined;
    }
  }

  private unregisterDisplayListeners(): void {
    if (this.displayListenersRegistered) {
      this.displayListenersRegistered = false;
      NativeAbility.displayListenerInstanceCount -= 1;
    }
    if (NativeAbility.displayListenerInstanceCount > 0) {
      return;
    }
    NativeAbility.displayListenerInstanceCount = 0;
    if (NativeAbility.displayAddListener) {
      try {
        display.off("add", NativeAbility.displayAddListener);
      } catch {}
      NativeAbility.displayAddListener = undefined;
    }
    if (NativeAbility.displayRemoveListener) {
      try {
        display.off("remove", NativeAbility.displayRemoveListener);
      } catch {}
      NativeAbility.displayRemoveListener = undefined;
    }
    if (NativeAbility.displayChangeListener) {
      try {
        display.off("change", NativeAbility.displayChangeListener);
      } catch {}
      NativeAbility.displayChangeListener = undefined;
    }
  }

  private static onDisplayLayoutEvent(type: string, displayId: number): void {
    hilog.info(
      DOMAIN,
      "NativeAbility",
      "display on(%s) id=%{public}d — refresh layout",
      type,
      displayId,
    );
    NativeAbility.pushDisplayLayout();
  }

  private static pushDisplayLayout(): void {
    try {
      display
        .getAllDisplays()
        .then((displays: Array<display.Display>) => {
          const layout: Array<DisplayPosition> = [];
          for (const d of displays) {
            layout.push({ id: d.id, x: d.x ?? 0, y: d.y ?? 0 });
          }
          for (const lifecycle of ProcessInitializer.getLifecycles().values()) {
            const callback = lifecycle.environmentCallback.onDisplayLayoutChange;
            if (typeof callback === "function") {
              try {
                callback(layout);
              } catch (e) {
                const error = e as Error;
                hilog.error(
                  DOMAIN,
                  "NativeAbility",
                  "onDisplayLayoutChange callback error: %{public}s",
                  `${String(e)}\n${error.stack ?? ""}`,
                );
              }
            }
          }
        })
        .catch((err: ESObject) => {
          hilog.warn(DOMAIN, "NativeAbility", "getAllDisplays rejected: %{public}s", String(err));
        });
    } catch (e) {
      hilog.warn(DOMAIN, "NativeAbility", "pushDisplayLayout failed: %{public}s", String(e));
    }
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
      return;
    }
    this.windowStageGeneration += 1;
    this.detachWindowListeners();
    this.unregisterDisplayListeners();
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
    // No explicit notifyBridgeLifecycle("window-stage-destroy") here: the queued
    // destroyWindowStageIfActive → BridgeHost.clearWindowStage already delivers the
    // window-stage-destroy lifecycle to every ArkTS plugin and runs
    // forEachLifecycle(onWindowStageDestroy) (→ Rust) below.
    void this.enqueueLifecycleOperation("window-stage-destroy", async (): Promise<void> => {
      await this.destroyWindowStageIfActive();
    });
  }

  private async destroyWindowStageIfActive(): Promise<void> {
    if (!this.windowStageActive) {
      return;
    }
    this.windowStageActive = false;
    this.detachWindowListeners();
    this.unregisterOwnedWindowStage();
    const sessionId = this.bridgeSessionId;
    if (sessionId) {
      const stageClears: Promise<void>[] = [];
      for (const runtime of this.moduleRuntimes) {
        stageClears.push(BridgeHostRegistry.clearWindowStage(sessionId, runtime.moduleName));
      }
      await Promise.all(stageClears);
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

  private detachWindowListeners(): void {
    const wm = WindowManager.getInstance();
    for (const cleanup of this.wmCallbackCleanups.splice(0)) {
      cleanup();
    }
    clearWindowNativeMouseTracked(MAIN_WINDOW_ID);
    const windowStage = this.observedWindowStage;
    this.observedWindowStage = undefined;
    if (windowStage !== undefined) {
      try {
        windowStage.off("windowStageEvent", this.onWindowStageEvent);
      } catch {}
    }
    const mainWin = this.observedMainWindow;
    this.observedMainWindow = undefined;
    if (mainWin !== undefined) {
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
        wm.setMainWindowRectSubscribed(mainWin, false);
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
  }

  /**
   * Loads application content inside the framework's WindowStage lifecycle transaction. Override
   * this instead of starting detached Promise work from the platform callback.
   */
  protected async loadWindowStageContent(windowStage: window.WindowStage): Promise<void> {
    if (this.defaultPage) {
      try {
        await windowStage.loadContentByName(Entry.RouteName);
      } catch (error) {
        throw new Error(`Unable to load default WindowStage content: ${String(error)}`);
      }
    }
  }

  /**
   * Desktop form-factor probe only. The menu wiring that used to live here
   * (PredefinedActionExecutor, MenuManager, click/recover handlers, about
   * dialog, primary webview controller callback) moved to
   * MenuPlugin.onLifecycle("window-stage-create") in plugins/menu — the plugin
   * lifecycle fires earlier in the same queue operation, before the pages load.
   */
  private setupDesktopFlag(): void {
    const lifecycleDesktop = this.moduleRuntimes[0]?.lifecycle.isDesktop;
    const isDesktop =
      typeof lifecycleDesktop === "boolean" ? lifecycleDesktop : deviceInfo.deviceType === "2in1";
    AppStorage.setOrCreate("__openharmony_ability_is_desktop__", isDesktop);
  }

  onMemoryLevel(level: AbilityConstant.MemoryLevel): void {
    if (!this.acceptingLifecycle) {
      return;
    }
    void this.enqueueLifecycleOperation("memory-level", async (): Promise<void> => {
      this.forEachLifecycle((lifecycle) => lifecycle.environmentCallback.onMemoryLevel(level));
      await this.notifyBridgeLifecycle({
        kind: "memory-level",
        payload: new BridgeMemoryLevelLifecyclePayload(level),
      });
    });
  }

  async onPrepareToTerminateAsync(): Promise<boolean> {
    hilog.info(
      DOMAIN,
      "NativeAbility",
      "onPrepareToTerminateAsync: enter accepting=%{public}s stage=%{public}s",
      String(this.acceptingLifecycle),
      String(this.windowStageActive),
    );
    if (!this.acceptingLifecycle || !this.windowStageActive) {
      return false;
    }
    const wm = WindowManager.getInstance();
    let handled = false;
    if (typeof wm.requestWindowClose === "function") {
      handled = wm.requestWindowClose(MAIN_WINDOW_ID, this.observedMainWindow);
    }
    hilog.info(
      DOMAIN,
      "NativeAbility",
      "onPrepareToTerminateAsync: requestWindowClose handled=%{public}s",
      String(handled),
    );
    if (handled) {
      return true;
    }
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
    hilog.info(
      DOMAIN,
      "NativeAbility",
      "onPrepareToTerminateAsync: probes prevent=%{public}s",
      String(prevent),
    );
    return prevent;
  }

  onPrepareToTerminate(): boolean {
    if (!this.acceptingLifecycle || !this.windowStageActive) {
      return false;
    }
    const wm = WindowManager.getInstance();
    if (typeof wm.requestWindowClose !== "function") {
      return false;
    }
    // System shortcuts and dock close requests bypass windowWillClose. Defer
    // termination to the same native close handler so the app can prompt first.
    return wm.requestWindowClose(MAIN_WINDOW_ID, this.observedMainWindow);
  }

  onDestroy(): Promise<void> {
    this.acceptingLifecycle = false;
    this.abilityGeneration += 1;
    this.windowStageGeneration += 1;
    this.detachWindowListeners();
    this.unregisterDisplayListeners();
    this.unregisterOwnedWindowStage();
    if (this.bridgeSessionId) {
      // Reject new calls and cancel an active plugin hook immediately; the queued teardown below
      // still preserves lifecycle ordering for state mutation and platform callbacks.
      BridgeHostRegistry.beginClosing(this.bridgeSessionId);
    }
    // Dispatch onAbilityDestroy synchronously, before the async teardown queue.
    // The system kills the process ~12ms after onDestroy (Kill Reason:ClearSession),
    // so the queued version below — which sits behind two awaited bridge round-trips —
    // never completed before the kill, and the Rust exit chain
    // (on_ability_destroy → Event::Destroy → LoopDestroyed → RunEvent::ExitRequested/Exit)
    // never fired. This call is fully synchronous (no await / bridge recv) and completes
    // in microseconds; prevent_exit() is ineffective on this path by design
    // (tauri-runtime-wry discards it on LoopDestroyed).
    this.forEachLifecycle((lifecycle) => lifecycle.windowStageEventCallback.onAbilityDestroy());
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
        // No queue-internal onAbilityDestroy here: the synchronous dispatch above already
        // sent Event::Destroy to every module; a second dispatch would double-count the
        // Rust-side destroy path.
      } finally {
        const runtimes = this.moduleRuntimes;
        this.releaseModuleBridges(runtimes);
        this.bridgeSessionId = "";
        this.moduleRuntimes = [];
        this.windowStageActive = false;
        this.updateAppStorage("bridgeSessionId", "");
        await BridgeHostRegistry.dispose(sessionId);
      }
    });
  }

  onNewWant(want: Want, launchParam: AbilityConstant.LaunchParam): void {
    const uri = want.uri ?? "";
    const parametersJson = JSON.stringify(want.parameters ?? {});
    hilog.info(
      DOMAIN,
      "NativeAbility",
      "onNewWant - uri: %{public}s, parametersJson.length: %{public}d",
      uri,
      parametersJson.length,
    );

    // Update the latest want.uri for deep-link get-latest-uri (warm-start
    // relaunch). initialWantUri is intentionally NOT updated — it stays the
    // cold-start value. (Previously onNewWant only forwarded to lifecycle
    // callbacks, never wrote AppStorage, so get_latest_uri was stale.)
    AppStorage.setOrCreate("wantUri", uri);

    // Cancel cleanup timer when system triggers onNewWant
    // This indicates the system's foreground transition has started,
    // so we don't need the safety net timer anymore.
    try {
      const wm = WindowManager.getInstance();
      if (wm.hasPendingAction()) {
        hilog.info(
          DOMAIN,
          "NativeAbility",
          "onNewWant detected pending action, cancelling cleanup timer",
        );
        wm.cancelCleanupTimer();
      }
    } catch (e) {
      // WindowManager might not be initialized yet, ignore
    }

    // isContinuation marks a warm-start app-continuation restore; consumed by the
    // Rust-side continuation storage (lifecycle.rs → store_continuation).
    const isContinuation = launchParam.launchReason === AbilityConstant.LaunchReason.CONTINUATION;
    // acceptingLifecycle guard (main-line style): never dispatch lifecycle callbacks
    // outside an active session (e.g. after onDestroy has started teardown).
    if (this.acceptingLifecycle) {
      this.forEachLifecycle((lifecycle) =>
        lifecycle.windowStageEventCallback.onNewWant({ uri, parametersJson, isContinuation }),
      );
    } else {
      hilog.warn(
        DOMAIN,
        "NativeAbility",
        "onNewWant skipped lifecycle dispatch: session no longer accepting lifecycle events",
      );
    }
  }

  // Source-side app-continuation save. The snapshot is PRE-REGISTERED by the
  // application (`ContinuationClient::set_continuation_data` → per-app
  // `OpenHarmonyAppInner.continuation_snapshot`); this synchronous callback
  // reads it via `windowStageEventCallback.onReadContinueSnapshot`. Empty
  // snapshot → MISMATCH (explicit opt-in: an app that never registered data
  // refuses to migrate).
  // NOTE: EntryAbility subclasses must NOT override onContinue — that would
  // shadow this snapshot logic.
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

    // Reserved key round-trip: the target side reads it from getContinuationData()
    // → JSON.parse(...).continuationData. Passed through verbatim — the payload
    // schema is an application-level contract.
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
    const normalizedConfig = ProcessInitializer.normalizeConfiguration(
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

    const stateValues = Object.values(stateMap);
    let stateToSave: string = "";
    if (stateValues.length === 1) {
      stateToSave = stateValues[0];
    } else if (stateValues.length > 1) {
      stateToSave = this.serializeSavedStateMap(stateMap);
    }
    wantParam[STATE_KEY] = new String(stateToSave);

    return AbilityConstant.OnSaveResult.RECOVERY_AGREE;
  }

  private updateAppStorage<T>(key: string, value: T): void {
    AppStorage.setOrCreate(key, value);
    AppStorage.set(key, value);
  }
}
