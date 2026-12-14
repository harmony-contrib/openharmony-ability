import { describe, beforeAll, beforeEach, afterEach, afterAll, it, expect } from "@ohos/hypium";
import { SerialTaskQueue } from "../main/ets/runtime/SerialTaskQueue";
import { AbilityStateCodec } from "../main/ets/runtime/AbilityStateCodec";
import { CancellableTaskScope } from "../main/ets/runtime/CancellableTaskScope";
import { NativeModuleLoader } from "../main/ets/runtime/NativeModuleLoader";
import {
  createInitContext,
  normalizeConfiguration,
} from "../main/ets/runtime/AbilityConfiguration";
import { Configuration, ConfigurationConstant } from "@kit.AbilityKit";
import common from "@ohos.app.ability.common";
import window from "@ohos.window";
import { FrameNode } from "@ohos.arkui.node";
import { UIContext } from "@ohos.arkui.UIContext";
import {
  ApplicationLifecycle,
  AsyncPluginBase,
  BridgeAbilityCreateLifecyclePayload,
  BridgeCallContext,
  BridgeContextRequirement,
  BridgeEmptyLifecyclePayload,
  BridgeLifecycleEvent,
  BridgePluginContext,
  BridgePluginDeclaration,
  BridgePluginHookContext,
  BridgeTypedValue,
  LazyPlugin,
} from "../main/ets/ability/type";
import { BridgeHostRegistry } from "../main/ets/bridge/BridgeHost";
import { WINDOW_ID_BASE_STRIDE } from "../main/ets/bridge/BridgeSessionHost";
import { MAIN_WINDOW_ID } from "../main/ets/helper/constants";
import {
  ManagedWindowCreator,
  ManagedWindowCreatorHost,
  WindowEntry,
} from "../main/ets/window/ManagedWindowCreator";
import {
  clearSessionNativeMouseTracked,
  clearWindowNativeMouseTracked,
  feedCursorFromMouse,
  isModuleWindowNativeMouseTracked,
  MainWindowStageTarget,
  notifyMainWindowStageCreated,
  setWindowNativeMouseTracked,
} from "../main/ets/helper/cursor_feed";

let installProbeCount: number = 0;
let installProbeSinkCount: number = 0;
let stageInstallProbeCount: number = 0;
let lifecycleOrderProbe: string[] = [];
let broadcastProbeContext: BridgePluginContext | undefined;

function asyncPluginDeclaration(
  id: string,
  requires: BridgeContextRequirement[],
): BridgePluginDeclaration {
  return { id, execution: "async", requires };
}

class InstallProbeRequest {
  readonly accepted: boolean = true;
}

class InstallProbeResponse {
  readonly accepted: boolean = true;
}

class InstallProbePlugin extends AsyncPluginBase {
  readonly id = "test.install-probe";
  readonly requires: BridgeContextRequirement[] = ["ability"];

  override onInstall(context: BridgePluginHookContext): void {
    installProbeCount += 1;
    context.invokeNativeSync(
      "install-ready",
      "test.InstallRequest",
      "test.InstallResponse",
      new InstallProbeRequest(),
    );
  }

  async invokeAsync(
    _action: string,
    request: BridgeTypedValue,
    _context: BridgeCallContext,
  ): Promise<BridgeTypedValue> {
    return request;
  }
}

class StageInstallProbePlugin extends AsyncPluginBase {
  readonly id = "test.stage-install-probe";
  readonly requires: BridgeContextRequirement[] = ["window-stage"];

  override onInstall(): void {
    stageInstallProbeCount += 1;
  }

  async invokeAsync(
    _action: string,
    request: BridgeTypedValue,
    _context: BridgeCallContext,
  ): Promise<BridgeTypedValue> {
    return request;
  }
}

class AbilityEchoPlugin extends AsyncPluginBase {
  readonly id = "test.ability-echo";
  readonly requires: BridgeContextRequirement[] = ["ability"];

  async invokeAsync(
    _action: string,
    request: BridgeTypedValue,
    _context: BridgeCallContext,
  ): Promise<BridgeTypedValue> {
    return request;
  }
}

class OrderedRequirementsPlugin extends AsyncPluginBase {
  readonly id = "test.ordered-requirements";
  readonly requires: BridgeContextRequirement[] = ["ui-context", "ability"];

  async invokeAsync(
    _action: string,
    request: BridgeTypedValue,
    _context: BridgeCallContext,
  ): Promise<BridgeTypedValue> {
    return request;
  }
}

class ReservedNodePlugin extends AsyncPluginBase {
  readonly id = "ohos.node";
  readonly requires: BridgeContextRequirement[] = ["ui-context"];

  async invokeAsync(
    _action: string,
    request: BridgeTypedValue,
    _context: BridgeCallContext,
  ): Promise<BridgeTypedValue> {
    return request;
  }
}

class LifecycleOrderProbePlugin extends AsyncPluginBase {
  readonly id = "test.lifecycle-order-probe";
  readonly requires: BridgeContextRequirement[] = ["ui-context"];

  override onLifecycle(event: BridgeLifecycleEvent, _context: BridgePluginHookContext): void {
    lifecycleOrderProbe.push(event.kind);
  }

  async invokeAsync(
    _action: string,
    request: BridgeTypedValue,
    _context: BridgeCallContext,
  ): Promise<BridgeTypedValue> {
    return request;
  }
}

class StubRootFrameNode {
  appendChild(_child: FrameNode): void {}
  removeChild(_child: FrameNode): void {}
}

class StubMouseEvent {
  readonly displayX: number;
  readonly displayY: number;
  readonly globalDisplayX: number;
  readonly globalDisplayY: number;

  constructor(x: number, y: number) {
    this.displayX = x;
    this.displayY = y;
    this.globalDisplayX = x;
    this.globalDisplayY = y;
  }
}

class DeferredUiDestroyProbePlugin extends AsyncPluginBase {
  readonly id = "test.deferred-ui-destroy-probe";
  readonly requires: BridgeContextRequirement[] = ["ui-context"];
  private readonly gate: Promise<void>;
  private readonly onDestroyStart: () => void;
  private readonly onDestroyEnd: () => void;
  private readonly onReady?: (context: BridgePluginHookContext) => void;
  private readonly onInvoke?: (
    request: BridgeTypedValue,
    context: BridgeCallContext,
  ) => Promise<BridgeTypedValue>;

  constructor(
    gate: Promise<void>,
    onDestroyStart: () => void,
    onDestroyEnd: () => void,
    onReady?: (context: BridgePluginHookContext) => void,
    onInvoke?: (request: BridgeTypedValue, context: BridgeCallContext) => Promise<BridgeTypedValue>,
  ) {
    super();
    this.gate = gate;
    this.onDestroyStart = onDestroyStart;
    this.onDestroyEnd = onDestroyEnd;
    this.onReady = onReady;
    this.onInvoke = onInvoke;
  }

  override async onLifecycle(
    event: BridgeLifecycleEvent,
    context: BridgePluginHookContext,
  ): Promise<void> {
    if (event.kind === "ui-context-ready") {
      this.onReady?.(context);
      return;
    }
    if (event.kind === "ui-context-destroy") {
      this.onDestroyStart();
      await this.gate;
      this.onDestroyEnd();
    }
  }

  async invokeAsync(
    _action: string,
    request: BridgeTypedValue,
    context: BridgeCallContext,
  ): Promise<BridgeTypedValue> {
    if (this.onInvoke !== undefined) {
      return await this.onInvoke(request, context);
    }
    return request;
  }
}

class BroadcastProbePlugin extends AsyncPluginBase {
  readonly id = "test.broadcast-probe";
  readonly requires: BridgeContextRequirement[] = ["ability"];

  override attachContext(context: BridgePluginContext): void {
    super.attachContext(context);
    if (broadcastProbeContext === undefined) {
      broadcastProbeContext = context;
    }
  }

  async invokeAsync(
    _action: string,
    request: BridgeTypedValue,
    _context: BridgeCallContext,
  ): Promise<BridgeTypedValue> {
    return request;
  }
}

function createWindowIntakeProbeLifecycle(
  onIsWindowIntakePending: (windowId: number) => boolean,
  onWindowIntakeComplete: (windowId: number) => void,
): ApplicationLifecycle {
  return {
    bridgePlugins: [],
    environmentCallback: {
      onConfigurationUpdated: (): void => {},
      onMemoryLevel: (): void => {},
    },
    windowStageEventCallback: {
      onWindowStageCreate: (): void => {},
      onWindowStageDestroy: (): void => {},
      onAbilityCreate: (): void => {},
      onAbilityCreateWithWant: (): void => {},
      onAbilityDestroy: (): void => {},
      onAbilitySaveState: (): string => "",
      onWindowStageEvent: (): void => {},
      onWindowSizeChange: (): void => {},
      onWindowRectChange: (): void => {},
      onWindowFocusChange: (): void => {},
      onAvoidAreaChange: (): void => {},
      onIsWindowIntakePending,
      onWindowIntakeComplete,
      onNewWant: (): void => {},
    },
    keyboardEventCallback: {
      onKeyboardHeightChange: (): void => {},
    },
  };
}

interface StubSubWindowHost {
  creator: ManagedWindowCreator;
  windows: Map<number, WindowEntry>;
  pendingIntake: Set<number>;
  completedIntake: number[];
}

class StubFloatWindow {
  on(_type: string, _callback: ESObject): void {}
  off(_type: string, _callback?: ESObject): void {}
  async loadContentByName(_route: string, _storage?: LocalStorage): Promise<void> {}
  getWindowProperties(): window.WindowProperties {
    return {
      windowRect: { left: 0, top: 0, width: 800, height: 600 },
    } as window.WindowProperties;
  }
  getUIContext(): UIContext | undefined {
    return undefined;
  }
  async resize(_width: number, _height: number): Promise<void> {}
  async moveWindowTo(_x: number, _y: number): Promise<void> {}
  async showWindow(_options?: ESObject): Promise<void> {}
  async destroyWindow(): Promise<void> {}
}

interface StubAbilityInfo {
  bundleName: string;
  moduleName: string;
}

class StubLaunchAbilityContext {
  readonly abilityInfo: StubAbilityInfo = {
    bundleName: "com.example.test",
    moduleName: "entry",
  };
  startAbilityCalls: number = 0;

  async startAbility(_want: ESObject, _options?: ESObject): Promise<void> {
    this.startAbilityCalls += 1;
  }
}

class StubSubWindowStage {
  private readonly subWindowPromise: Promise<window.Window>;

  constructor(subWindowPromise: Promise<window.Window>) {
    this.subWindowPromise = subWindowPromise;
  }

  createSubWindow(_name: string): Promise<window.Window> {
    return this.subWindowPromise;
  }

  createSubWindowWithOptions(
    _name: string,
    _options: window.SubWindowOptions,
  ): Promise<window.Window> {
    return this.subWindowPromise;
  }
}

function createStubSubWindowHost(
  pendingIntake: Set<number>,
  completedIntake: number[],
  ownerStage?: window.WindowStage,
  isPendingOverride?: (windowId: number) => boolean,
  markCompleteOverride?: (windowId: number) => void,
  isSessionActiveOverride?: (sessionId: string | undefined, windowId: number) => boolean,
): StubSubWindowHost {
  const windows: Map<number, WindowEntry> = new Map();
  const host: ManagedWindowCreatorHost = {
    getFallbackContext: (): common.UIAbilityContext => ({}) as common.UIAbilityContext,
    getStage: (windowId: number): window.WindowStage | undefined =>
      windowId === 0 ? ownerStage : undefined,
    getStageContext: (_windowId: number): common.UIAbilityContext | undefined => undefined,
    hasStage: (_windowId: number): boolean => false,
    hasWindow: (windowId: number): boolean => windows.has(windowId),
    getWindow: (windowId: number): window.Window | undefined => windows.get(windowId)?.window,
    getWindowEntry: (windowId: number): WindowEntry | undefined => windows.get(windowId),
    registerWindowEntry: (windowId: number, entry: WindowEntry): void => {
      windows.set(windowId, entry);
    },
    isUIAbilityMainWindow: (_windowId: number): boolean => false,
    isUIAbilityWindow: (_win: window.Window, _hintWindowId?: number): boolean => false,
    getFocusedWindow: (): window.Window | null => null,
    getLastFocusedWindowId: (): number => -1,
    registerUIAbilityStage: (
      _windowId: number,
      _stage: window.WindowStage,
      _context: common.UIAbilityContext,
      _transparent: boolean,
      _trackWindow: boolean,
    ): void => {},
    clearWindowState: (windowId: number): void => {
      windows.delete(windowId);
    },
    terminateAbilityWindow: async (_windowId: number, _cleanupAfter: boolean): Promise<void> => {},
    destroyFloatingWindow: async (windowId: number): Promise<void> => {
      windows.delete(windowId);
    },
    registerUIContext: (_windowId: number, _ctx: UIContext): void => {},
    registerEntryFocusTracking: (
      _win: window.Window,
      _windowId: number,
      _entry: WindowEntry,
    ): void => {},
    registerEntryCloseListener: (
      _win: window.Window,
      _windowId: number,
      _entry: WindowEntry,
    ): void => {},
    onSystemWindowRecover: (_win: window.Window): boolean => false,
    hasRectChangeListeners: (): boolean => false,
    emitRectChange: (): void => {},
    emitAvoidAreaChange: (): void => {},
    isWindowIntakePending: (windowId: number): boolean =>
      isPendingOverride !== undefined ? isPendingOverride(windowId) : pendingIntake.has(windowId),
    markWindowIntakeComplete: (windowId: number): void => {
      completedIntake.push(windowId);
      pendingIntake.delete(windowId);
      markCompleteOverride?.(windowId);
    },
    isWindowSessionActive: isSessionActiveOverride,
    supportsIndependentAbilityWindow: (): boolean => true,
  };
  return {
    creator: new ManagedWindowCreator(host),
    windows,
    pendingIntake,
    completedIntake,
  };
}

async function flushMicrotasks(): Promise<void> {
  await Promise.resolve();
  await Promise.resolve();
  await Promise.resolve();
}

function createCursorProbeLifecycle(
  onCursorMove: (x: number, y: number) => void,
): ApplicationLifecycle {
  return {
    bridgePlugins: [],
    environmentCallback: {
      onConfigurationUpdated: (): void => {},
      onMemoryLevel: (): void => {},
    },
    windowStageEventCallback: {
      onWindowStageCreate: (): void => {},
      onWindowStageDestroy: (): void => {},
      onAbilityCreate: (): void => {},
      onAbilityCreateWithWant: (): void => {},
      onAbilityDestroy: (): void => {},
      onAbilitySaveState: (): string => "",
      onWindowStageEvent: (): void => {},
      onWindowSizeChange: (): void => {},
      onWindowRectChange: (): void => {},
      onWindowFocusChange: (): void => {},
      onAvoidAreaChange: (): void => {},
      onCursorMove,
      onNewWant: (): void => {},
    },
    keyboardEventCallback: {
      onKeyboardHeightChange: (): void => {},
    },
  };
}

export default function localUnitTest() {
  describe("localUnitTest", () => {
    // Defines a test suite. Two parameters are supported: test suite name and test suite function.
    beforeAll(() => {
      // Presets an action, which is performed only once before all test cases of the test suite start.
      // This API supports only one parameter: preset action function.
    });
    beforeEach(() => {
      // Presets an action, which is performed before each unit test case starts.
      // The number of execution times is the same as the number of test cases defined by **it**.
      // This API supports only one parameter: preset action function.
    });
    afterEach(() => {
      // Presets a clear action, which is performed after each unit test case ends.
      // The number of execution times is the same as the number of test cases defined by **it**.
      // This API supports only one parameter: clear action function.
    });
    afterAll(() => {
      // Presets a clear action, which is performed after all test cases of the test suite end.
      // This API supports only one parameter: clear action function.
    });
    it("assertContain", 0, () => {
      // Defines a test case. This API supports three parameters: test case name, filter parameter, and test case function.
      let a = "abc";
      let b = "b";
      // Defines a variety of assertion methods, which are used to declare expected boolean conditions.
      expect(a).assertContain(b);
      expect(a).assertEqual(a);
    });
    it("serialTaskQueuePreservesLifecycleOrder", 0, async () => {
      const events: string[] = [];
      let release: () => void = (): void => {};
      const gate = new Promise<void>((resolve) => {
        release = resolve;
      });
      const queue = new SerialTaskQueue((): void => {});

      void queue.enqueue("create", async (): Promise<void> => {
        events.push("create-start");
        await gate;
        events.push("create-end");
      });
      void queue.enqueue("window", async (): Promise<void> => {
        events.push("window");
      });

      await Promise.resolve();
      expect(events.join(",")).assertEqual("create-start");
      release();
      await queue.settled();
      expect(events.join(",")).assertEqual("create-start,create-end,window");
    });
    it("serialTaskQueueContinuesAfterFailure", 0, async () => {
      const errors: string[] = [];
      const events: string[] = [];
      const queue = new SerialTaskQueue((label: string): void => {
        errors.push(label);
      });

      void queue.enqueue("broken", async (): Promise<void> => {
        throw new Error("expected failure");
      });
      void queue.enqueue("destroy", async (): Promise<void> => {
        events.push("destroy");
      });
      await queue.settled();

      expect(errors.join(",")).assertEqual("broken");
      expect(events.join(",")).assertEqual("destroy");
    });
    it("abilityStateCodecRoundTripsDeterministically", 0, () => {
      const stateMap: Record<string, string> = {};
      stateMap.beta = "state&with=delimiters";
      stateMap.alpha = "中文/space value";
      const encoded = AbilityStateCodec.encode(stateMap);
      const decoded = AbilityStateCodec.decode(encoded);

      expect(encoded.indexOf("alpha=") < encoded.indexOf("beta=")).assertTrue();
      expect(decoded.alpha).assertEqual("中文/space value");
      expect(decoded.beta).assertEqual("state&with=delimiters");
      expect(Object.keys(AbilityStateCodec.decode("legacy-state")).length).assertEqual(0);
    });
    it("nativeModuleDeclarationsMustBeDistinct", 0, () => {
      let duplicateError = "";
      try {
        NativeModuleLoader.resolveModuleNames(["module_a", "module_a"]);
      } catch (error) {
        duplicateError = String(error);
      }
      expect(
        duplicateError.indexOf("every DefaultXComponent needs a distinct module") >= 0,
      ).assertTrue();
    });
    it("cancellableTaskScopeCancelsAStuckHook", 0, async () => {
      const scope = new CancellableTaskScope("test hook", 1_000);
      let cancellationObserved = false;
      const task = scope.run(
        async (signal): Promise<void> =>
          await new Promise<void>((resolve) => {
            signal.onCancel((): void => {
              cancellationObserved = true;
              resolve();
            });
          }),
      );
      await Promise.resolve();
      scope.cancel(new Error("session closing"));

      let rejected = false;
      try {
        await task;
      } catch {
        rejected = true;
      }
      expect(cancellationObserved).assertTrue();
      expect(rejected).assertTrue();
    });
    it("cancellableTaskScopeTimesOutAStuckHook", 0, async () => {
      const scope = new CancellableTaskScope("timeout hook", 5);
      let errorText = "";
      try {
        await scope.run(async (): Promise<void> => await new Promise<void>(() => {}));
      } catch (error) {
        errorText = String(error);
      }
      expect(errorText.indexOf("timed out") >= 0).assertTrue();
    });
    it("abilityPluginActivatesOnlyAfterRustSinkIsAttached", 0, async () => {
      installProbeCount = 0;
      installProbeSinkCount = 0;
      const sessionId = BridgeHostRegistry.prepare(["test_native"], {} as common.UIAbilityContext, [
        new LazyPlugin(() => new InstallProbePlugin()),
      ]);
      BridgeHostRegistry.configurePlugins(sessionId, "test_native", [
        asyncPluginDeclaration("test.install-probe", ["ability"]),
      ]);
      expect(installProbeCount).assertEqual(0);

      BridgeHostRegistry.attachEventSink(sessionId, "test_native", (): InstallProbeResponse => {
        installProbeSinkCount += 1;
        return new InstallProbeResponse();
      });
      await BridgeHostRegistry.activateAbility(sessionId, "test_native", {
        kind: "ability-create",
        payload: new BridgeAbilityCreateLifecyclePayload(""),
      });

      expect(installProbeCount).assertEqual(1);
      expect(installProbeSinkCount).assertEqual(1);
      BridgeHostRegistry.beginClosing(sessionId);
      await BridgeHostRegistry.dispose(sessionId);
    });
    it("pluginFactoriesAreSelectedByEachRustRegistryWithoutModuleFilters", 0, async () => {
      installProbeCount = 0;
      const modules = ["factory_match_module_a", "factory_match_module_b"];
      const sessionId = BridgeHostRegistry.prepare(modules, {} as common.UIAbilityContext, [
        new LazyPlugin(() => new InstallProbePlugin()),
        new LazyPlugin(() => new AbilityEchoPlugin()),
      ]);
      BridgeHostRegistry.configurePlugins(sessionId, modules[0], [
        asyncPluginDeclaration("test.install-probe", ["ability"]),
      ]);
      BridgeHostRegistry.configurePlugins(sessionId, modules[1], [
        asyncPluginDeclaration("test.ability-echo", ["ability"]),
      ]);
      BridgeHostRegistry.attachEventSink(
        sessionId,
        modules[0],
        (): InstallProbeResponse => new InstallProbeResponse(),
      );
      for (const moduleName of modules) {
        await BridgeHostRegistry.activateAbility(sessionId, moduleName, {
          kind: "ability-create",
          payload: new BridgeAbilityCreateLifecyclePayload(""),
        });
      }

      expect(installProbeCount).assertEqual(1);
      let undeclaredPluginError = "";
      try {
        await BridgeHostRegistry.invokeAsync(
          sessionId,
          modules[1],
          "test.install-probe",
          "echo",
          "test.InstallRequest",
          "test.InstallRequest",
          new InstallProbeRequest(),
          1_000,
        );
      } catch (error) {
        undeclaredPluginError = String(error);
      }
      expect(undeclaredPluginError.indexOf("is not installed") >= 0).assertTrue();

      BridgeHostRegistry.beginClosing(sessionId);
      await BridgeHostRegistry.dispose(sessionId);
    });
    it("pluginConfigurationFailsWhenRustPluginHasNoArkTSFactory", 0, async () => {
      const moduleName = "missing_factory_module";
      const sessionId = BridgeHostRegistry.prepare([moduleName], {} as common.UIAbilityContext, []);
      let configurationError = "";
      try {
        BridgeHostRegistry.configurePlugins(sessionId, moduleName, [
          asyncPluginDeclaration("test.ability-echo", ["ability"]),
        ]);
      } catch (error) {
        configurationError = String(error);
      }
      expect(configurationError.indexOf("has no matching ArkTS factory") >= 0).assertTrue();

      BridgeHostRegistry.beginClosing(sessionId);
      await BridgeHostRegistry.dispose(sessionId);
    });
    it("pluginConfigurationRejectsExecutionAndContextMismatches", 0, async () => {
      const executionModule = "execution_mismatch_module";
      const executionSession = BridgeHostRegistry.prepare(
        [executionModule],
        {} as common.UIAbilityContext,
        [new LazyPlugin(() => new AbilityEchoPlugin())],
      );
      let executionError = "";
      try {
        BridgeHostRegistry.configurePlugins(executionSession, executionModule, [
          {
            id: "test.ability-echo",
            execution: "sync-main-thread",
            requires: ["ability"],
          },
        ]);
      } catch (error) {
        executionError = String(error);
      }
      expect(executionError.indexOf("execution mismatch") >= 0).assertTrue();
      BridgeHostRegistry.beginClosing(executionSession);
      await BridgeHostRegistry.dispose(executionSession);

      const contextModule = "context_mismatch_module";
      const contextSession = BridgeHostRegistry.prepare(
        [contextModule],
        {} as common.UIAbilityContext,
        [new LazyPlugin(() => new AbilityEchoPlugin())],
      );
      let contextError = "";
      try {
        BridgeHostRegistry.configurePlugins(contextSession, contextModule, [
          asyncPluginDeclaration("test.ability-echo", ["window-stage"]),
        ]);
      } catch (error) {
        contextError = String(error);
      }
      expect(contextError.indexOf("context mismatch") >= 0).assertTrue();
      BridgeHostRegistry.beginClosing(contextSession);
      await BridgeHostRegistry.dispose(contextSession);
    });
    it("pluginConfigurationRejectsBuiltInPluginIdConflicts", 0, async () => {
      const moduleName = "reserved_plugin_id_module";
      const sessionId = BridgeHostRegistry.prepare([moduleName], {} as common.UIAbilityContext, [
        new LazyPlugin(() => new ReservedNodePlugin()),
      ]);
      let configurationError = "";
      try {
        BridgeHostRegistry.configurePlugins(sessionId, moduleName, []);
      } catch (error) {
        configurationError = String(error);
      }
      expect(configurationError.indexOf("conflicts with a built-in plugin") >= 0).assertTrue();

      BridgeHostRegistry.beginClosing(sessionId);
      await BridgeHostRegistry.dispose(sessionId);
    });
    it("pluginContextRequirementsAreComparedAsASet", 0, async () => {
      const moduleName = "requirement_order_module";
      const sessionId = BridgeHostRegistry.prepare([moduleName], {} as common.UIAbilityContext, [
        new LazyPlugin(() => new OrderedRequirementsPlugin()),
      ]);
      BridgeHostRegistry.configurePlugins(sessionId, moduleName, [
        asyncPluginDeclaration("test.ordered-requirements", ["ability", "ui-context"]),
      ]);

      BridgeHostRegistry.beginClosing(sessionId);
      await BridgeHostRegistry.dispose(sessionId);
    });
    it("abilityPluginDoesNotDependOnDefaultXComponentLifetime", 0, async () => {
      const moduleName = "ability_only_module";
      const sessionId = BridgeHostRegistry.prepare([moduleName], {} as common.UIAbilityContext, [
        new LazyPlugin(() => new AbilityEchoPlugin()),
      ]);
      BridgeHostRegistry.configurePlugins(sessionId, moduleName, [
        asyncPluginDeclaration("test.ability-echo", ["ability"]),
      ]);
      await BridgeHostRegistry.activateAbility(sessionId, moduleName, {
        kind: "ability-create",
        payload: new BridgeAbilityCreateLifecyclePayload(""),
      });

      const invoke = async (): Promise<ESObject> =>
        await BridgeHostRegistry.invokeAsync(
          sessionId,
          moduleName,
          "test.ability-echo",
          "echo",
          "test.InstallRequest",
          "test.InstallRequest",
          new InstallProbeRequest(),
          1_000,
        );
      expect(((await invoke()) as InstallProbeRequest).accepted).assertTrue();

      await BridgeHostRegistry.setWindowStage(sessionId, moduleName, {} as window.WindowStage);
      await BridgeHostRegistry.attachComponent(
        sessionId,
        moduleName,
        "ability-only-owner",
        {} as UIContext,
        {} as FrameNode,
      );
      await BridgeHostRegistry.detachComponent(sessionId, moduleName, "ability-only-owner");

      // Removing this module's UI root gates ui-context plugins only. The Ability-session
      // transport and ability-only plugins remain available until NativeAbility.onDestroy.
      expect(((await invoke()) as InstallProbeRequest).accepted).assertTrue();
      await BridgeHostRegistry.clearWindowStage(sessionId, moduleName);
      BridgeHostRegistry.beginClosing(sessionId);
      await BridgeHostRegistry.dispose(sessionId);
    });
    it("invalidatedWindowStageCannotBecomeReadyFromAQueuedCreate", 0, async () => {
      stageInstallProbeCount = 0;
      const sessionId = BridgeHostRegistry.prepare(["test_native"], {} as common.UIAbilityContext, [
        new LazyPlugin(() => new StageInstallProbePlugin()),
      ]);
      BridgeHostRegistry.configurePlugins(sessionId, "test_native", [
        asyncPluginDeclaration("test.stage-install-probe", ["window-stage"]),
      ]);
      await BridgeHostRegistry.activateAbility(sessionId, "test_native", {
        kind: "ability-create",
        payload: new BridgeAbilityCreateLifecyclePayload(""),
      });

      const pendingCreate = BridgeHostRegistry.setWindowStage(
        sessionId,
        "test_native",
        {} as window.WindowStage,
      );
      BridgeHostRegistry.invalidateWindowStage(sessionId, "test_native");
      await pendingCreate;
      await BridgeHostRegistry.emitLifecycle(sessionId, "test_native", {
        kind: "configuration-updated",
        payload: new BridgeEmptyLifecyclePayload(),
      });

      expect(stageInstallProbeCount).assertEqual(0);
      BridgeHostRegistry.beginClosing(sessionId);
      await BridgeHostRegistry.dispose(sessionId);
    });
    it("oneNativeModuleCannotBelongToTwoActiveAbilities", 0, async () => {
      const firstSession = BridgeHostRegistry.prepare(
        ["module_owner_test"],
        {} as common.UIAbilityContext,
        [],
      );
      BridgeHostRegistry.configurePlugins(firstSession, "module_owner_test", []);
      let duplicateError = "";
      try {
        BridgeHostRegistry.prepare(["module_owner_test"], {} as common.UIAbilityContext, []);
      } catch (error) {
        duplicateError = String(error);
      }
      expect(duplicateError.indexOf("already belongs to active Ability") >= 0).assertTrue();

      BridgeHostRegistry.beginClosing(firstSession);
      await BridgeHostRegistry.dispose(firstSession);
      const replacementSession = BridgeHostRegistry.prepare(
        ["module_owner_test"],
        {} as common.UIAbilityContext,
        [],
      );
      BridgeHostRegistry.configurePlugins(replacementSession, "module_owner_test", []);
      BridgeHostRegistry.beginClosing(replacementSession);
      await BridgeHostRegistry.dispose(replacementSession);
    });
    it("pluginInstanceCannotBeSharedAcrossNativeModules", 0, async () => {
      const singleton = new InstallProbePlugin();
      let reuseError = "";
      const sessionId = BridgeHostRegistry.prepare(
        ["singleton_module_a", "singleton_module_b"],
        {} as common.UIAbilityContext,
        [new LazyPlugin(() => singleton)],
      );
      try {
        BridgeHostRegistry.configurePlugins(sessionId, "singleton_module_a", [
          asyncPluginDeclaration("test.install-probe", ["ability"]),
        ]);
        BridgeHostRegistry.configurePlugins(sessionId, "singleton_module_b", [
          asyncPluginDeclaration("test.install-probe", ["ability"]),
        ]);
      } catch (error) {
        reuseError = String(error);
      }
      expect(reuseError.indexOf("cannot be reused") >= 0).assertTrue();
      BridgeHostRegistry.beginClosing(sessionId);
      await BridgeHostRegistry.dispose(sessionId);
    });
    it("oneNativeModuleRejectsASecondDefaultXComponent", 0, async () => {
      const moduleName = "single_component_module";
      const sessionId = BridgeHostRegistry.prepare([moduleName], {} as common.UIAbilityContext, []);
      BridgeHostRegistry.configurePlugins(sessionId, moduleName, []);
      await BridgeHostRegistry.activateAbility(sessionId, moduleName, {
        kind: "ability-create",
        payload: new BridgeAbilityCreateLifecyclePayload(""),
      });
      await BridgeHostRegistry.setWindowStage(sessionId, moduleName, {} as window.WindowStage);
      await BridgeHostRegistry.attachComponent(
        sessionId,
        moduleName,
        "owner-a",
        {} as UIContext,
        {} as FrameNode,
      );

      let duplicateError = "";
      try {
        await BridgeHostRegistry.attachComponent(
          sessionId,
          moduleName,
          "owner-b",
          {} as UIContext,
          {} as FrameNode,
        );
      } catch (error) {
        duplicateError = String(error);
      }
      expect(
        duplicateError.indexOf("every component must use a distinct native module") >= 0,
      ).assertTrue();

      // Cleanup from the rejected component must not detach the valid owner.
      await BridgeHostRegistry.detachComponent(sessionId, moduleName, "owner-b");
      let staleCleanupDetachedOwner = false;
      try {
        await BridgeHostRegistry.attachComponent(
          sessionId,
          moduleName,
          "owner-c",
          {} as UIContext,
          {} as FrameNode,
        );
        staleCleanupDetachedOwner = true;
      } catch {}
      expect(staleCleanupDetachedOwner).assertFalse();
      await BridgeHostRegistry.detachComponent(sessionId, moduleName, "owner-a");
      BridgeHostRegistry.beginClosing(sessionId);
      await BridgeHostRegistry.dispose(sessionId);
    });
    it("oneAbilityCanAttachComponentsBackedByDifferentModules", 0, async () => {
      const modules = ["component_module_a", "component_module_b"];
      const sessionId = BridgeHostRegistry.prepare(modules, {} as common.UIAbilityContext, []);
      for (const moduleName of modules) {
        BridgeHostRegistry.configurePlugins(sessionId, moduleName, []);
        await BridgeHostRegistry.activateAbility(sessionId, moduleName, {
          kind: "ability-create",
          payload: new BridgeAbilityCreateLifecyclePayload(""),
        });
        await BridgeHostRegistry.setWindowStage(sessionId, moduleName, {} as window.WindowStage);
        await BridgeHostRegistry.attachComponent(
          sessionId,
          moduleName,
          `owner-${moduleName}`,
          {} as UIContext,
          {} as FrameNode,
        );
      }

      for (const moduleName of modules) {
        await BridgeHostRegistry.detachComponent(sessionId, moduleName, `owner-${moduleName}`);
      }
      BridgeHostRegistry.beginClosing(sessionId);
      await BridgeHostRegistry.dispose(sessionId);
    });
    it("processGlobalPluginEventReachesEveryActiveNativeModule", 0, async () => {
      broadcastProbeContext = undefined;
      const modules = ["broadcast_module_a", "broadcast_module_b"];
      const receivedBy: string[] = [];
      const sessionId = BridgeHostRegistry.prepare(modules, {} as common.UIAbilityContext, [
        new LazyPlugin(() => new BroadcastProbePlugin()),
      ]);
      for (const moduleName of modules) {
        BridgeHostRegistry.configurePlugins(sessionId, moduleName, [
          asyncPluginDeclaration("test.broadcast-probe", ["ability"]),
        ]);
        BridgeHostRegistry.attachEventSink(sessionId, moduleName, (): InstallProbeResponse => {
          receivedBy.push(moduleName);
          return new InstallProbeResponse();
        });
        await BridgeHostRegistry.activateAbility(sessionId, moduleName, {
          kind: "ability-create",
          payload: new BridgeAbilityCreateLifecyclePayload(""),
        });
      }

      const context = broadcastProbeContext as BridgePluginContext | undefined;
      if (context === undefined) {
        throw new Error("broadcast probe was not installed");
      }
      const responses: ESObject[] = context.invokeNativeSyncProcessWide(
        "engine-event",
        "test.InstallRequest",
        "test.InstallResponse",
        new InstallProbeRequest(),
      );
      expect(responses.length).assertEqual(2);
      expect(receivedBy.join(",")).assertEqual(modules.join(","));

      BridgeHostRegistry.beginClosing(sessionId);
      await BridgeHostRegistry.dispose(sessionId);
      broadcastProbeContext = undefined;
    });
    it("windowStageCleanupCannotOvertakeComponentCleanup", 0, async () => {
      lifecycleOrderProbe = [];
      const moduleName = "lifecycle_order_module";
      const sessionId = BridgeHostRegistry.prepare([moduleName], {} as common.UIAbilityContext, [
        new LazyPlugin(() => new LifecycleOrderProbePlugin()),
      ]);
      BridgeHostRegistry.configurePlugins(sessionId, moduleName, [
        asyncPluginDeclaration("test.lifecycle-order-probe", ["ui-context"]),
      ]);
      await BridgeHostRegistry.activateAbility(sessionId, moduleName, {
        kind: "ability-create",
        payload: new BridgeAbilityCreateLifecyclePayload(""),
      });
      await BridgeHostRegistry.setWindowStage(sessionId, moduleName, {} as window.WindowStage);
      await BridgeHostRegistry.attachComponent(
        sessionId,
        moduleName,
        "owner-a",
        {} as UIContext,
        {} as FrameNode,
      );
      lifecycleOrderProbe = [];

      // Reproduce platform WindowStage teardown and component disappearance in one turn.
      const clearStage = BridgeHostRegistry.clearWindowStage(sessionId, moduleName);
      const detachComponent = BridgeHostRegistry.detachComponent(sessionId, moduleName, "owner-a");
      await Promise.all([clearStage, detachComponent]);
      expect(lifecycleOrderProbe.join(",")).assertEqual("ui-context-destroy,window-stage-destroy");

      BridgeHostRegistry.beginClosing(sessionId);
      await BridgeHostRegistry.dispose(sessionId);
    });
    it("overlappingDetachComponentCallsWaitForUiContextDestroy", 0, async () => {
      const moduleName = "overlapping_detach_module";
      let releaseDestroy: () => void = (): void => {};
      const destroyGate = new Promise<void>((resolve) => {
        releaseDestroy = resolve;
      });
      let notifyDestroyStarted: () => void = (): void => {};
      const destroyStartedPromise = new Promise<void>((resolve) => {
        notifyDestroyStarted = resolve;
      });
      let ownerReadyCount = 0;
      let childCleaned = false;
      let destroyStarted = false;
      let destroyFinished = false;
      let firstDetachResolved = false;
      let secondDetachResolved = false;
      let secondSawDestroyFinished = false;
      let secondSawChildCleaned = false;
      let ownerBAttachResolved = false;

      const sessionId = BridgeHostRegistry.prepare([moduleName], {} as common.UIAbilityContext, [
        new LazyPlugin(
          () =>
            new DeferredUiDestroyProbePlugin(
              destroyGate,
              (): void => {
                destroyStarted = true;
                notifyDestroyStarted();
              },
              (): void => {
                destroyFinished = true;
              },
              (context: BridgePluginHookContext): void => {
                ownerReadyCount += 1;
                if (ownerReadyCount === 1) {
                  context.appendChild("owner-a-child", {} as FrameNode, (): void => {
                    childCleaned = true;
                  });
                }
              },
            ),
        ),
      ]);
      BridgeHostRegistry.configurePlugins(sessionId, moduleName, [
        asyncPluginDeclaration("test.deferred-ui-destroy-probe", ["ui-context"]),
      ]);
      await BridgeHostRegistry.activateAbility(sessionId, moduleName, {
        kind: "ability-create",
        payload: new BridgeAbilityCreateLifecyclePayload(""),
      });
      await BridgeHostRegistry.setWindowStage(sessionId, moduleName, {} as window.WindowStage);
      await BridgeHostRegistry.attachComponent(
        sessionId,
        moduleName,
        "owner-a",
        {} as UIContext,
        new StubRootFrameNode() as object as FrameNode,
      );

      const firstDetach = BridgeHostRegistry.detachComponent(sessionId, moduleName, "owner-a").then(
        (): void => {
          firstDetachResolved = true;
        },
      );

      await destroyStartedPromise;
      const ownerBAttach = BridgeHostRegistry.attachComponent(
        sessionId,
        moduleName,
        "owner-b",
        {} as UIContext,
        new StubRootFrameNode() as object as FrameNode,
      ).then((): void => {
        ownerBAttachResolved = true;
      });
      const secondDetach = BridgeHostRegistry.detachComponent(
        sessionId,
        moduleName,
        "owner-a",
      ).then((): void => {
        secondDetachResolved = true;
        secondSawDestroyFinished = destroyFinished;
        secondSawChildCleaned = childCleaned;
      });

      await Promise.resolve();
      await Promise.resolve();
      expect(destroyStarted).assertTrue();
      expect(destroyFinished).assertFalse();
      expect(childCleaned).assertFalse();
      expect(firstDetachResolved).assertFalse();
      expect(secondDetachResolved).assertFalse();
      expect(ownerBAttachResolved).assertFalse();

      releaseDestroy();
      await Promise.all([firstDetach, secondDetach, ownerBAttach]);
      expect(destroyFinished).assertTrue();
      expect(childCleaned).assertTrue();
      expect(firstDetachResolved).assertTrue();
      expect(secondDetachResolved).assertTrue();
      expect(secondSawDestroyFinished).assertTrue();
      expect(secondSawChildCleaned).assertTrue();
      expect(ownerBAttachResolved).assertTrue();
      expect(ownerReadyCount).assertEqual(2);

      BridgeHostRegistry.beginClosing(sessionId);
      await BridgeHostRegistry.dispose(sessionId);
    });
    it("reentrantDetachFromCallCancellationWaitsForUiContextDestroy", 0, async () => {
      const moduleName = "reentrant_detach_module";
      let releaseDestroy: () => void = (): void => {};
      const destroyGate = new Promise<void>((resolve) => {
        releaseDestroy = resolve;
      });
      let notifyDestroyStarted: () => void = (): void => {};
      const destroyStartedPromise = new Promise<void>((resolve) => {
        notifyDestroyStarted = resolve;
      });
      let notifyCallActive: () => void = (): void => {};
      const callActivePromise = new Promise<void>((resolve) => {
        notifyCallActive = resolve;
      });
      let sessionId = "";
      let childCleaned = false;
      let destroyStarted = false;
      let destroyFinished = false;
      let cancelListenerInvoked = false;
      let firstDetachResolved = false;
      let reentrantDetachResolved = false;
      let reentrantSawDestroyFinished = false;
      let reentrantSawChildCleaned = false;
      const reentrantDetaches: Promise<void>[] = [];
      let activeCallRejected = false;

      sessionId = BridgeHostRegistry.prepare([moduleName], {} as common.UIAbilityContext, [
        new LazyPlugin(
          () =>
            new DeferredUiDestroyProbePlugin(
              destroyGate,
              (): void => {
                destroyStarted = true;
                notifyDestroyStarted();
              },
              (): void => {
                destroyFinished = true;
              },
              (context: BridgePluginHookContext): void => {
                context.appendChild("owner-a-child", {} as FrameNode, (): void => {
                  childCleaned = true;
                });
              },
              async (
                request: BridgeTypedValue,
                context: BridgeCallContext,
              ): Promise<BridgeTypedValue> =>
                await new Promise<BridgeTypedValue>((resolve) => {
                  context.onCancel((): void => {
                    cancelListenerInvoked = true;
                    reentrantDetaches.push(
                      BridgeHostRegistry.detachComponent(sessionId, moduleName, "owner-a").then(
                        (): void => {
                          reentrantDetachResolved = true;
                          reentrantSawDestroyFinished = destroyFinished;
                          reentrantSawChildCleaned = childCleaned;
                        },
                      ),
                    );
                    resolve(request);
                  });
                  notifyCallActive();
                }),
            ),
        ),
      ]);
      BridgeHostRegistry.configurePlugins(sessionId, moduleName, [
        asyncPluginDeclaration("test.deferred-ui-destroy-probe", ["ui-context"]),
      ]);
      await BridgeHostRegistry.activateAbility(sessionId, moduleName, {
        kind: "ability-create",
        payload: new BridgeAbilityCreateLifecyclePayload(""),
      });
      await BridgeHostRegistry.setWindowStage(sessionId, moduleName, {} as window.WindowStage);
      await BridgeHostRegistry.attachComponent(
        sessionId,
        moduleName,
        "owner-a",
        {} as UIContext,
        new StubRootFrameNode() as object as FrameNode,
      );

      const activeCall: Promise<void> = BridgeHostRegistry.invokeAsync(
        sessionId,
        moduleName,
        "test.deferred-ui-destroy-probe",
        "hold",
        "test.InstallRequest",
        "test.InstallRequest",
        new InstallProbeRequest(),
        5_000,
      ).then(
        (): void => {},
        (): void => {
          activeCallRejected = true;
        },
      );
      await callActivePromise;

      const firstDetach = BridgeHostRegistry.detachComponent(sessionId, moduleName, "owner-a").then(
        (): void => {
          firstDetachResolved = true;
        },
      );

      await destroyStartedPromise;
      await Promise.resolve();
      await Promise.resolve();
      expect(cancelListenerInvoked).assertTrue();
      expect(reentrantDetaches.length).assertEqual(1);
      expect(destroyStarted).assertTrue();
      expect(destroyFinished).assertFalse();
      expect(childCleaned).assertFalse();
      expect(firstDetachResolved).assertFalse();
      expect(reentrantDetachResolved).assertFalse();

      releaseDestroy();
      await activeCall;
      await firstDetach;
      await Promise.all(reentrantDetaches);
      expect(activeCallRejected).assertTrue();
      expect(destroyFinished).assertTrue();
      expect(childCleaned).assertTrue();
      expect(firstDetachResolved).assertTrue();
      expect(reentrantDetachResolved).assertTrue();
      expect(reentrantSawDestroyFinished).assertTrue();
      expect(reentrantSawChildCleaned).assertTrue();

      BridgeHostRegistry.beginClosing(sessionId);
      await BridgeHostRegistry.dispose(sessionId);
    });
    it("normalizeConfigurationFillsDefaultsAndMergesPartialUpdates", 0, () => {
      const defaults = normalizeConfiguration();
      expect(defaults.language).assertEqual("");
      expect(defaults.colorMode).assertEqual(ConfigurationConstant.ColorMode.COLOR_MODE_NOT_SET);
      expect(defaults.direction).assertEqual(ConfigurationConstant.Direction.DIRECTION_NOT_SET);
      expect(defaults.screenDensity).assertEqual(
        ConfigurationConstant.ScreenDensity.SCREEN_DENSITY_NOT_SET,
      );
      expect(defaults.displayId).assertEqual(0);
      expect(defaults.hasPointerDevice).assertEqual(false);
      expect(defaults.fontSizeScale).assertEqual(1);
      expect(defaults.fontWeightScale).assertEqual(1);
      expect(defaults.mcc).assertEqual("");
      expect(defaults.mnc).assertEqual("");

      const fallback: Configuration = {
        language: "zh-Hans",
        colorMode: ConfigurationConstant.ColorMode.COLOR_MODE_LIGHT,
        direction: ConfigurationConstant.Direction.DIRECTION_HORIZONTAL,
        screenDensity: ConfigurationConstant.ScreenDensity.SCREEN_DENSITY_XXLDPI,
        displayId: 2,
        hasPointerDevice: true,
        fontSizeScale: 1.15,
        fontWeightScale: 1.0,
      };
      // Partial update carrying explicit falsy values (0 / false) must override fallback,
      // while omitted properties fall back to the context configuration and then defaults.
      const delta: Configuration = {
        colorMode: ConfigurationConstant.ColorMode.COLOR_MODE_DARK,
        displayId: 0,
        hasPointerDevice: false,
      };
      const merged = normalizeConfiguration(delta, fallback);
      expect(merged.language).assertEqual("zh-Hans");
      expect(merged.colorMode).assertEqual(ConfigurationConstant.ColorMode.COLOR_MODE_DARK);
      expect(merged.direction).assertEqual(ConfigurationConstant.Direction.DIRECTION_HORIZONTAL);
      expect(merged.screenDensity).assertEqual(
        ConfigurationConstant.ScreenDensity.SCREEN_DENSITY_XXLDPI,
      );
      expect(merged.displayId).assertEqual(0);
      expect(merged.hasPointerDevice).assertEqual(false);
      expect(merged.fontSizeScale).assertEqual(1.15);
      expect(merged.mcc).assertEqual("");
      expect(merged.mnc).assertEqual("");

      const initContext = createInitContext(
        {
          filesDir: "/data/storage/el2/base/files",
          config: fallback,
        } as common.UIAbilityContext,
        "entry",
      );
      expect(initContext.preferredLocales).assertEqual("zh-Hans");
      expect(initContext.configuration?.colorMode).assertEqual(
        ConfigurationConstant.ColorMode.COLOR_MODE_LIGHT,
      );
      expect(initContext.configuration?.displayId).assertEqual(2);
    });
    it("nativeMouseTrackingSkipsTrackedModuleWhileDeliveringToUntrackedModule", 0, async () => {
      const modules = ["cursor_module_a", "cursor_module_b"];
      const receivedA: string[] = [];
      const receivedB: string[] = [];
      const sessionId = BridgeHostRegistry.prepare(modules, {} as common.UIAbilityContext, []);
      BridgeHostRegistry.configurePlugins(sessionId, modules[0], []);
      BridgeHostRegistry.configurePlugins(sessionId, modules[1], []);
      BridgeHostRegistry.attachApplicationLifecycle(
        sessionId,
        modules[0],
        createCursorProbeLifecycle((x: number, y: number): void => {
          receivedA.push(`${x},${y}`);
        }),
      );
      BridgeHostRegistry.attachApplicationLifecycle(
        sessionId,
        modules[1],
        createCursorProbeLifecycle((x: number, y: number): void => {
          receivedB.push(`${x},${y}`);
        }),
      );
      for (const moduleName of modules) {
        await BridgeHostRegistry.activateAbility(sessionId, moduleName, {
          kind: "ability-create",
          payload: new BridgeAbilityCreateLifecyclePayload(""),
        });
      }

      setWindowNativeMouseTracked(sessionId, modules[0], 1, true);
      setWindowNativeMouseTracked(sessionId, modules[1], 1, false);
      expect(isModuleWindowNativeMouseTracked(sessionId, modules[0], 1)).assertTrue();
      expect(isModuleWindowNativeMouseTracked(sessionId, modules[1], 1)).assertFalse();

      const isTrackedForWindow1 = (mod: string): boolean =>
        isModuleWindowNativeMouseTracked(sessionId, mod, 1);
      expect(
        BridgeHostRegistry.areAllSessionModulesTracked(sessionId, isTrackedForWindow1),
      ).assertFalse();

      BridgeHostRegistry.dispatchCursorPosition(sessionId, 120, 240, isTrackedForWindow1);
      expect(receivedA.length).assertEqual(0);
      expect(receivedB.join(";")).assertEqual("120,240");

      setWindowNativeMouseTracked(sessionId, modules[1], 1, true);
      expect(
        BridgeHostRegistry.areAllSessionModulesTracked(sessionId, isTrackedForWindow1),
      ).assertTrue();

      clearWindowNativeMouseTracked(sessionId, 1);
      expect(isModuleWindowNativeMouseTracked(sessionId, modules[0], 1)).assertFalse();
      expect(isModuleWindowNativeMouseTracked(sessionId, modules[1], 1)).assertFalse();
      expect(
        BridgeHostRegistry.areAllSessionModulesTracked(sessionId, isTrackedForWindow1),
      ).assertFalse();

      clearSessionNativeMouseTracked(sessionId);
      BridgeHostRegistry.beginClosing(sessionId);
      await BridgeHostRegistry.dispose(sessionId);
    });
    it("mainWindowStageCreateClaimsSingleNativeMouseFilterSlot", 0, async () => {
      const modules = ["stage_cursor_module_a", "stage_cursor_module_b"];
      const mainNativeWindowId = 42;
      let installedFilterOwner = "";
      const receivedWindowIdsA: number[] = [];
      const receivedWindowIdsB: number[] = [];
      const receivedCursorA: string[] = [];
      const receivedCursorB: string[] = [];
      const errors: string[] = [];

      const sessionId = BridgeHostRegistry.prepare(modules, {} as common.UIAbilityContext, []);
      BridgeHostRegistry.configurePlugins(sessionId, modules[0], []);
      BridgeHostRegistry.configurePlugins(sessionId, modules[1], []);
      BridgeHostRegistry.attachApplicationLifecycle(
        sessionId,
        modules[0],
        createCursorProbeLifecycle((x: number, y: number): void => {
          receivedCursorA.push(`${x},${y}`);
        }),
      );
      BridgeHostRegistry.attachApplicationLifecycle(
        sessionId,
        modules[1],
        createCursorProbeLifecycle((x: number, y: number): void => {
          receivedCursorB.push(`${x},${y}`);
        }),
      );
      for (const moduleName of modules) {
        await BridgeHostRegistry.activateAbility(sessionId, moduleName, {
          kind: "ability-create",
          payload: new BridgeAbilityCreateLifecyclePayload(""),
        });
      }

      const targets: MainWindowStageTarget[] = [
        {
          moduleName: modules[0],
          onWindowStageCreate: (nativeWindowId: number): boolean => {
            receivedWindowIdsA.push(nativeWindowId);
            if (nativeWindowId > 0) {
              // Model OpenHarmony's single-slot replacement filter per native windowId.
              installedFilterOwner = modules[0];
              return true;
            }
            return false;
          },
        },
        {
          moduleName: modules[1],
          onWindowStageCreate: (nativeWindowId: number): boolean => {
            receivedWindowIdsB.push(nativeWindowId);
            if (nativeWindowId > 0) {
              // A second registration on the same nativeWindowId would overwrite module A.
              installedFilterOwner = modules[1];
              return true;
            }
            return false;
          },
        },
      ];

      notifyMainWindowStageCreated(
        sessionId,
        MAIN_WINDOW_ID,
        mainNativeWindowId,
        targets,
        (error: Error): void => {
          errors.push(String(error));
        },
      );

      expect(errors.length).assertEqual(0);
      expect(receivedWindowIdsA.length).assertEqual(1);
      expect(receivedWindowIdsA[0]).assertEqual(mainNativeWindowId);
      expect(receivedWindowIdsB.length).assertEqual(1);
      expect(receivedWindowIdsB[0]).assertEqual(0);
      expect(installedFilterOwner).assertEqual(modules[0]);
      expect(isModuleWindowNativeMouseTracked(sessionId, modules[0], MAIN_WINDOW_ID)).assertTrue();
      expect(isModuleWindowNativeMouseTracked(sessionId, modules[1], MAIN_WINDOW_ID)).assertFalse();

      feedCursorFromMouse(
        sessionId,
        MAIN_WINDOW_ID,
        new StubMouseEvent(320, 180) as object as MouseEvent,
      );
      expect(receivedCursorA.length).assertEqual(0);
      expect(receivedCursorB.join(";")).assertEqual("320,180");

      clearSessionNativeMouseTracked(sessionId);
      BridgeHostRegistry.beginClosing(sessionId);
      await BridgeHostRegistry.dispose(sessionId);
    });
    it("bridgeHostRegistryRoutesWindowIntakeStateAcrossModuleStridesAndClosing", 0, async () => {
      const modules = ["intake_stride_module_a", "intake_stride_module_b"];
      const sessionId = BridgeHostRegistry.prepare(modules, {} as common.UIAbilityContext, []);
      const baseA = BridgeHostRegistry.getWindowIdBase(sessionId, modules[0]);
      const baseB = BridgeHostRegistry.getWindowIdBase(sessionId, modules[1]);
      expect(baseB - baseA).assertEqual(WINDOW_ID_BASE_STRIDE);

      const idA = baseA + 1;
      const idB = baseB + 2;
      const pendingA: Set<number> = new Set([idA]);
      const pendingB: Set<number> = new Set([idB]);
      const completedA: number[] = [];
      const completedB: number[] = [];

      BridgeHostRegistry.configurePlugins(sessionId, modules[0], []);
      BridgeHostRegistry.configurePlugins(sessionId, modules[1], []);
      BridgeHostRegistry.attachApplicationLifecycle(
        sessionId,
        modules[0],
        createWindowIntakeProbeLifecycle(
          (windowId: number): boolean => pendingA.has(windowId),
          (windowId: number): void => {
            completedA.push(windowId);
            pendingA.delete(windowId);
          },
        ),
      );
      BridgeHostRegistry.attachApplicationLifecycle(
        sessionId,
        modules[1],
        createWindowIntakeProbeLifecycle(
          (windowId: number): boolean => pendingB.has(windowId),
          (windowId: number): void => {
            completedB.push(windowId);
            pendingB.delete(windowId);
          },
        ),
      );

      expect(BridgeHostRegistry.ownsManagedWindowId(sessionId, idA)).assertTrue();
      expect(BridgeHostRegistry.ownsManagedWindowId(sessionId, idB)).assertTrue();
      expect(BridgeHostRegistry.ownsManagedWindowId(sessionId, 0)).assertFalse();

      expect(BridgeHostRegistry.isWindowIntakePending(idA)).assertTrue();
      expect(BridgeHostRegistry.isWindowIntakePending(idB)).assertTrue();
      expect(BridgeHostRegistry.isWindowIntakePending(baseA + 99)).assertFalse();
      expect(BridgeHostRegistry.isWindowIntakePending(0)).assertFalse();

      BridgeHostRegistry.markWindowIntakeComplete(idA);
      expect(completedA.join(",")).assertEqual(String(idA));
      expect(completedB.length).assertEqual(0);
      expect(BridgeHostRegistry.isWindowIntakePending(idA)).assertFalse();
      expect(BridgeHostRegistry.isWindowIntakePending(idB)).assertTrue();

      const closingRanges: string[] = [];
      const unsubscribe = BridgeHostRegistry.onSessionWindowRangeClosing(
        (minWindowId: number, maxWindowId: number): void => {
          closingRanges.push(`${minWindowId}-${maxWindowId}`);
        },
      );
      try {
        BridgeHostRegistry.beginClosing(sessionId);
        // Closing sessions must immediately report intake as not pending and notify range listeners.
        expect(BridgeHostRegistry.isWindowIntakePending(idB)).assertFalse();
        expect(
          closingRanges.includes(`${baseA + 1}-${baseA + WINDOW_ID_BASE_STRIDE}`),
        ).assertTrue();
        expect(
          closingRanges.includes(`${baseB + 1}-${baseB + WINDOW_ID_BASE_STRIDE}`),
        ).assertTrue();
      } finally {
        unsubscribe();
        await BridgeHostRegistry.dispose(sessionId);
      }
      expect(BridgeHostRegistry.isWindowIntakePending(idB)).assertFalse();
    });
    it("managedWindowCreatorSynchronizesImmediateAndDeferredWindowIntake", 0, async () => {
      // 1. Unknown window IDs return immediately without hanging.
      const unknownHost = createStubSubWindowHost(new Set(), []);
      let unknownDone = false;
      await unknownHost.creator.waitForWindowIntake(999).then((): void => {
        unknownDone = true;
      });
      expect(unknownDone).assertTrue();
      await unknownHost.creator.waitForWindowCreation(999);

      // 2. Immediate sub-window creation: waitForWindowIntake resolves on createSubWindow entry,
      // while waitForWindowCreation keeps waiting until the sub-window finishes initializing.
      let resolveStageWindow: ((win: window.Window) => void) | undefined;
      const stageWindowPromise = new Promise<window.Window>((resolve): void => {
        resolveStageWindow = resolve;
      });
      const stubStage = new StubSubWindowStage(stageWindowPromise) as object as window.WindowStage;
      const immediateId = 41;
      const immediatePending: Set<number> = new Set([immediateId]);
      const immediateCompleted: number[] = [];
      const immediateHost = createStubSubWindowHost(
        immediatePending,
        immediateCompleted,
        stubStage,
      );

      let intakeResolved = false;
      let creationResolved = false;
      const intakePromise = immediateHost.creator
        .waitForWindowIntake(immediateId)
        .then((): void => {
          intakeResolved = true;
        });
      const creationWaitPromise = immediateHost.creator
        .waitForWindowCreation(immediateId)
        .then((): void => {
          creationResolved = true;
        });
      await flushMicrotasks();
      expect(intakeResolved).assertFalse();
      expect(creationResolved).assertFalse();

      const createPromise = immediateHost.creator.createSubWindow(
        { name: "sub_immediate", windowId: immediateId, show: true },
        { ownerStage: stubStage },
      );
      await intakePromise;
      await flushMicrotasks();
      expect(intakeResolved).assertTrue();
      expect(immediateCompleted.join(",")).assertEqual(String(immediateId));
      expect(creationResolved).assertFalse();

      resolveStageWindow!(new StubFloatWindow() as object as window.Window);
      await createPromise;
      await creationWaitPromise;
      expect(creationResolved).assertTrue();
      expect(immediateHost.windows.has(immediateId)).assertTrue();

      // 3. Deferred independent window (independent: true, show: false): waitForWindowIntake
      // resolves without deadlocking as soon as deferredAbilityWindows is populated, allowing
      // deferred options mutation and clean cancellation while waitForWindowCreation rejects
      // with the deferred-window error rather than hanging.
      const deferredId = 42;
      const deferredPending: Set<number> = new Set([deferredId]);
      const deferredCompleted: number[] = [];
      const deferredHost = createStubSubWindowHost(deferredPending, deferredCompleted, stubStage);

      let deferredIntakeResolved = false;
      const deferredIntakePromise = deferredHost.creator
        .waitForWindowIntake(deferredId)
        .then((): void => {
          deferredIntakeResolved = true;
        });
      let deferredWaitError = "";
      const deferredCreationWaitPromise = deferredHost.creator
        .waitForWindowCreation(deferredId)
        .catch((err: Error): void => {
          deferredWaitError = err.message;
        });
      await flushMicrotasks();
      expect(deferredIntakeResolved).assertFalse();

      const deferredCreatePromise = deferredHost.creator.createSubWindow(
        {
          name: "sub_deferred",
          nativeModuleName: "entry_deferred",
          windowId: deferredId,
          independent: true,
          show: false,
        },
        { ownerStage: stubStage, independentWindowAbility: "IndependentWindowAbility" },
      );
      await deferredIntakePromise;
      expect(deferredIntakeResolved).assertTrue();
      expect(deferredHost.creator.isWindowCreationDeferred(deferredId)).assertTrue();
      expect(deferredCompleted.join(",")).assertEqual(String(deferredId));

      const configured = deferredHost.creator.configureDeferredWindow(
        deferredId,
        (options): void => {
          options.x = 320;
          options.y = 180;
        },
      );
      expect(configured).assertTrue();

      await deferredCreationWaitPromise;
      expect(deferredWaitError).assertContain("show the deferred window first");

      expect(deferredHost.creator.cancelDeferredWindowCreation(deferredId)).assertTrue();
      expect(deferredHost.creator.isWindowCreationDeferred(deferredId)).assertFalse();
      const canceledId = await deferredCreatePromise;
      expect(canceledId).assertEqual(deferredId);
    });
    it("sessionBeginClosingReleasesPendingWindowIntakeWaiters", 0, async () => {
      const moduleName = "intake_closing_module";
      const sessionId = BridgeHostRegistry.prepare([moduleName], {} as common.UIAbilityContext, []);
      const base = BridgeHostRegistry.getWindowIdBase(sessionId, moduleName);
      const pendingId = base + 7;
      const pendingIds: Set<number> = new Set([pendingId]);

      BridgeHostRegistry.configurePlugins(sessionId, moduleName, []);
      BridgeHostRegistry.attachApplicationLifecycle(
        sessionId,
        moduleName,
        createWindowIntakeProbeLifecycle(
          (windowId: number): boolean => pendingIds.has(windowId),
          (windowId: number): void => {
            pendingIds.delete(windowId);
          },
        ),
      );

      const stubHost = createStubSubWindowHost(
        new Set(),
        [],
        undefined,
        (windowId: number): boolean => BridgeHostRegistry.isWindowIntakePending(windowId),
        (windowId: number): void => BridgeHostRegistry.markWindowIntakeComplete(windowId),
      );
      const unsubscribe = BridgeHostRegistry.onSessionWindowRangeClosing(
        (minWindowId: number, maxWindowId: number): void => {
          stubHost.creator.releaseWindowIntakeRange(minWindowId, maxWindowId);
        },
      );
      try {
        let waiterReleased = false;
        const waiterPromise = stubHost.creator.waitForWindowIntake(pendingId).then((): void => {
          waiterReleased = true;
        });
        await flushMicrotasks();
        expect(waiterReleased).assertFalse();

        BridgeHostRegistry.beginClosing(sessionId);
        await waiterPromise;
        expect(waiterReleased).assertTrue();
      } finally {
        unsubscribe();
        await BridgeHostRegistry.dispose(sessionId);
      }
    });
    it("waitForWindowCreationPropagatesSynchronousRejectionAcrossIntake", 0, async () => {
      const syncRejectId = 43;
      const pendingIntake: Set<number> = new Set([syncRejectId]);
      const completedIntake: number[] = [];
      const stubHost = createStubSubWindowHost(pendingIntake, completedIntake);

      let intakeResolved = false;
      const intakePromise = stubHost.creator.waitForWindowIntake(syncRejectId).then((): void => {
        intakeResolved = true;
      });
      let waitResolved = false;
      let waitError = "";
      const creationWaitPromise = stubHost.creator.waitForWindowCreation(syncRejectId).then(
        (): void => {
          waitResolved = true;
        },
        (err: Error): void => {
          waitError = err.message;
        },
      );
      await flushMicrotasks();
      expect(intakeResolved).assertFalse();
      expect(waitResolved).assertFalse();
      expect(waitError).assertEqual("");

      let createError = "";
      const createPromise = stubHost.creator
        .createSubWindow(
          { name: "sub_sync_reject", windowId: syncRejectId, show: true },
          { hasModuleOwner: true },
        )
        .then(
          (): number => syncRejectId,
          (err: Error): number => {
            createError = err.message;
            return -1;
          },
        );

      await Promise.all([intakePromise, creationWaitPromise, createPromise]);
      expect(intakeResolved).assertTrue();
      expect(completedIntake.join(",")).assertEqual(String(syncRejectId));
      expect(createError).assertContain("WindowStage not ready for module");
      expect(waitResolved).assertFalse();
      expect(waitError).assertContain("WindowStage not ready for module");
    });
    it("sessionBeginClosingCancelsDeferredAndPendingAbilityWindowsInRange", 0, async () => {
      const moduleName = "closing_ability_windows_module";
      const sessionId = BridgeHostRegistry.prepare([moduleName], {} as common.UIAbilityContext, []);
      const base = BridgeHostRegistry.getWindowIdBase(sessionId, moduleName);
      const deferredId = base + 10;
      const pendingAbilityId = base + 11;
      const outsideRangeDeferredId = base + WINDOW_ID_BASE_STRIDE + 10;

      BridgeHostRegistry.configurePlugins(sessionId, moduleName, []);

      const stubStage = new StubSubWindowStage(
        new Promise<window.Window>(() => {}),
      ) as object as window.WindowStage;
      const launchCtx = new StubLaunchAbilityContext();
      const ownerContext = launchCtx as object as common.UIAbilityContext;
      const stubHost = createStubSubWindowHost(
        new Set(),
        [],
        stubStage,
        (windowId: number): boolean => BridgeHostRegistry.isWindowIntakePending(windowId),
        (windowId: number): void => BridgeHostRegistry.markWindowIntakeComplete(windowId),
      );
      const unsubscribe = BridgeHostRegistry.onSessionWindowRangeClosing(
        (minWindowId: number, maxWindowId: number): void => {
          stubHost.creator.releaseWindowIntakeRange(minWindowId, maxWindowId);
        },
      );

      let outsideDeferredPromise: Promise<number> | undefined;
      try {
        const deferredPromise = stubHost.creator.createSubWindow(
          {
            name: "deferred_child",
            nativeModuleName: moduleName,
            windowId: deferredId,
            independent: true,
            show: false,
          },
          {
            ownerStage: stubStage,
            ownerContext,
            independentWindowAbility: "IndependentWindowAbility",
          },
        );
        const pendingPromise = stubHost.creator.createSubWindow(
          {
            name: "pending_child",
            nativeModuleName: moduleName,
            windowId: pendingAbilityId,
            independent: true,
            show: true,
          },
          {
            ownerStage: stubStage,
            ownerContext,
            independentWindowAbility: "IndependentWindowAbility",
          },
        );
        outsideDeferredPromise = stubHost.creator.createSubWindow(
          {
            name: "outside_deferred",
            nativeModuleName: "other_module",
            windowId: outsideRangeDeferredId,
            independent: true,
            show: false,
          },
          {
            ownerStage: stubStage,
            ownerContext,
            independentWindowAbility: "IndependentWindowAbility",
          },
        );

        await flushMicrotasks();
        expect(launchCtx.startAbilityCalls).assertEqual(1);
        expect(stubHost.creator.isWindowCreationDeferred(deferredId)).assertTrue();
        expect(stubHost.creator.hasPendingAbilityWindow(pendingAbilityId)).assertTrue();
        expect(stubHost.creator.isWindowCreationDeferred(outsideRangeDeferredId)).assertTrue();

        let pendingError = "";
        const pendingHandled = pendingPromise.then(
          (): number => pendingAbilityId,
          (err: Error): number => {
            pendingError = err.message;
            return -1;
          },
        );

        BridgeHostRegistry.beginClosing(sessionId);
        expect(stubHost.creator.isWindowCreationDeferred(deferredId)).assertFalse();
        expect(stubHost.creator.hasPendingAbilityWindow(pendingAbilityId)).assertFalse();
        expect(stubHost.creator.isWindowCreationDeferred(outsideRangeDeferredId)).assertTrue();

        const canceledDeferredId = await deferredPromise;
        expect(canceledDeferredId).assertEqual(deferredId);
        await pendingHandled;
        expect(pendingError).assertContain("creation was canceled");
        expect(launchCtx.startAbilityCalls).assertEqual(1);

        let attachError = "";
        try {
          await stubHost.creator.attachAbilityWindow(pendingAbilityId, stubStage, ownerContext);
        } catch (err) {
          attachError = String(err);
        }
        expect(attachError).assertContain("No pending creation for Ability window");
      } finally {
        stubHost.creator.cancelDeferredWindowCreation(outsideRangeDeferredId);
        if (outsideDeferredPromise !== undefined) {
          await outsideDeferredPromise;
        }
        unsubscribe();
        await BridgeHostRegistry.dispose(sessionId);
      }
    });
    it("atomicWindowIntakeHelpersPropagateSynchronousRejectionAndHandleDeferred", 0, async () => {
      // 1. Synchronous creation rejection must propagate through both atomic helpers
      //    (destroy-window's cancelDeferredOrWaitForCreation and configure/show's
      //    waitForWindowCreationAfterIntake) without losing the rejected creation promise.
      const syncRejectId = 44;
      const pendingIntake: Set<number> = new Set([syncRejectId]);
      const completedIntake: number[] = [];
      const rejectHost = createStubSubWindowHost(pendingIntake, completedIntake);

      let destroyError = "";
      let destroySettledValue: boolean | undefined;
      const destroyPromise = rejectHost.creator.cancelDeferredOrWaitForCreation(syncRejectId).then(
        (canceled: boolean): void => {
          destroySettledValue = canceled;
        },
        (err: Error): void => {
          destroyError = err.message;
        },
      );

      let afterIntakeCalled = false;
      let moveError = "";
      let moveHandled: boolean | undefined;
      const movePromise = rejectHost.creator
        .waitForWindowCreationAfterIntake(syncRejectId, (): boolean => {
          afterIntakeCalled = true;
          return rejectHost.creator.configureDeferredWindow(syncRejectId, (options): void => {
            options.x = 120;
            options.y = 240;
          });
        })
        .then(
          (handled: boolean): void => {
            moveHandled = handled;
          },
          (err: Error): void => {
            moveError = err.message;
          },
        );

      await flushMicrotasks();
      expect(afterIntakeCalled).assertFalse();
      expect(destroyError).assertEqual("");
      expect(moveError).assertEqual("");

      let createError = "";
      const createPromise = rejectHost.creator
        .createSubWindow(
          { name: "sub_atomic_sync_reject", windowId: syncRejectId, show: true },
          { hasModuleOwner: true },
        )
        .then(
          (): number => syncRejectId,
          (err: Error): number => {
            createError = err.message;
            return -1;
          },
        );

      await Promise.all([destroyPromise, movePromise, createPromise]);
      expect(afterIntakeCalled).assertTrue();
      expect(destroySettledValue).assertEqual(undefined);
      expect(moveHandled).assertEqual(undefined);
      expect(createError).assertContain("WindowStage not ready for module");
      expect(destroyError).assertContain("WindowStage not ready for module");
      expect(moveError).assertContain("WindowStage not ready for module");

      // 2. Deferred independent window: waitForWindowCreationAfterIntake configures without
      //    throwing, and cancelDeferredOrWaitForCreation cancels and awaits completion cleanly.
      const deferredId = 45;
      const stubStage = new StubSubWindowStage(
        new Promise<window.Window>(() => {}),
      ) as object as window.WindowStage;
      const deferredHost = createStubSubWindowHost(new Set([deferredId]), [], stubStage);
      const deferredCreatePromise = deferredHost.creator.createSubWindow(
        {
          name: "sub_atomic_deferred",
          nativeModuleName: "entry_atomic_deferred",
          windowId: deferredId,
          independent: true,
          show: false,
        },
        { ownerStage: stubStage, independentWindowAbility: "IndependentWindowAbility" },
      );

      let configuredX = 0;
      const handledDeferred = await deferredHost.creator.waitForWindowCreationAfterIntake(
        deferredId,
        (): boolean =>
          deferredHost.creator.configureDeferredWindow(deferredId, (options): void => {
            options.x = 480;
            configuredX = options.x;
          }),
      );
      expect(handledDeferred).assertTrue();
      expect(configuredX).assertEqual(480);
      expect(deferredHost.creator.isWindowCreationDeferred(deferredId)).assertTrue();

      const canceledDeferred =
        await deferredHost.creator.cancelDeferredOrWaitForCreation(deferredId);
      expect(canceledDeferred).assertTrue();
      expect(deferredHost.creator.isWindowCreationDeferred(deferredId)).assertFalse();
      expect(await deferredCreatePromise).assertEqual(deferredId);
    });
    it("resumedDeferredAbilityWindowAbortsWhenSessionClosesInSameTurn", 0, async () => {
      const moduleName = "resumed_deferred_closing_module";
      const sessionId = BridgeHostRegistry.prepare([moduleName], {} as common.UIAbilityContext, []);
      const base = BridgeHostRegistry.getWindowIdBase(sessionId, moduleName);
      const deferredId = base + 12;

      BridgeHostRegistry.configurePlugins(sessionId, moduleName, []);
      expect(BridgeHostRegistry.isSessionWindowActive(sessionId, deferredId)).assertTrue();

      const stubStage = new StubSubWindowStage(
        new Promise<window.Window>(() => {}),
      ) as object as window.WindowStage;
      const launchCtx = new StubLaunchAbilityContext();
      const ownerContext = launchCtx as object as common.UIAbilityContext;
      const stubHost = createStubSubWindowHost(
        new Set(),
        [],
        stubStage,
        (windowId: number): boolean => BridgeHostRegistry.isWindowIntakePending(windowId),
        (windowId: number): void => BridgeHostRegistry.markWindowIntakeComplete(windowId),
        (sid: string | undefined, windowId: number): boolean =>
          sid === undefined ||
          sid.length === 0 ||
          BridgeHostRegistry.isSessionWindowActive(sid, windowId),
      );
      const unsubscribe = BridgeHostRegistry.onSessionWindowRangeClosing(
        (minWindowId: number, maxWindowId: number): void => {
          stubHost.creator.releaseWindowIntakeRange(minWindowId, maxWindowId);
        },
      );

      try {
        const deferredPromise = stubHost.creator.createSubWindow(
          {
            name: "deferred_resume_race",
            nativeModuleName: moduleName,
            bridgeSessionId: sessionId,
            windowId: deferredId,
            independent: true,
            show: false,
          },
          {
            ownerStage: stubStage,
            ownerContext,
            independentWindowAbility: "IndependentWindowAbility",
          },
        );
        await flushMicrotasks();
        expect(stubHost.creator.isWindowCreationDeferred(deferredId)).assertTrue();
        expect(launchCtx.startAbilityCalls).assertEqual(0);

        let createError = "";
        const createHandled = deferredPromise.then(
          (): number => deferredId,
          (err: Error): number => {
            createError = err.message;
            return -1;
          },
        );

        // Resume deferred creation and close the owning session in the same turn, before the
        // resumed continuation can register pendingAbilityWindows or invoke startAbility.
        stubHost.creator.startDeferredWindowCreation(deferredId);
        expect(stubHost.creator.isWindowCreationDeferred(deferredId)).assertFalse();
        expect(stubHost.creator.hasPendingAbilityWindow(deferredId)).assertFalse();

        let waitError = "";
        const waitHandled = stubHost.creator.waitForWindowCreation(deferredId).then(
          (): void => {},
          (err: Error): void => {
            waitError = err.message;
          },
        );

        BridgeHostRegistry.beginClosing(sessionId);
        expect(BridgeHostRegistry.isSessionWindowActive(sessionId, deferredId)).assertFalse();

        await Promise.all([createHandled, waitHandled]);
        expect(createError).assertContain("creation was canceled");
        expect(waitError).assertContain("creation was canceled");
        expect(stubHost.creator.hasPendingAbilityWindow(deferredId)).assertFalse();
        expect(launchCtx.startAbilityCalls).assertEqual(0);
      } finally {
        unsubscribe();
        await BridgeHostRegistry.dispose(sessionId);
      }
    });
    it("waitForWindowCreationRejectsWhenDeferredCreationIsCanceled", 0, async () => {
      const deferredId = 46;
      const stubStage = new StubSubWindowStage(
        new Promise<window.Window>(() => {}),
      ) as object as window.WindowStage;
      const deferredHost = createStubSubWindowHost(new Set([deferredId]), [], stubStage);
      const deferredCreatePromise = deferredHost.creator.createSubWindow(
        {
          name: "sub_canceled_deferred_waiter",
          nativeModuleName: "entry_canceled_deferred_waiter",
          windowId: deferredId,
          independent: true,
          show: false,
        },
        { ownerStage: stubStage, independentWindowAbility: "IndependentWindowAbility" },
      );
      await flushMicrotasks();
      expect(deferredHost.creator.isWindowCreationDeferred(deferredId)).assertTrue();

      const cancelPromise = deferredHost.creator.cancelDeferredOrWaitForCreation(deferredId);
      let waitResolved = false;
      let waitError = "";
      const waitPromise = deferredHost.creator.waitForWindowCreation(deferredId).then(
        (): void => {
          waitResolved = true;
        },
        (err: Error): void => {
          waitError = err.message;
        },
      );
      let afterIntakeResolved: boolean | undefined;
      let afterIntakeError = "";
      const afterIntakePromise = deferredHost.creator
        .waitForWindowCreationAfterIntake(deferredId, (): boolean => false)
        .then(
          (handled: boolean): void => {
            afterIntakeResolved = handled;
          },
          (err: Error): void => {
            afterIntakeError = err.message;
          },
        );

      const canceledDeferred = await cancelPromise;
      await Promise.all([waitPromise, afterIntakePromise]);
      expect(canceledDeferred).assertTrue();
      expect(deferredHost.creator.isWindowCreationDeferred(deferredId)).assertFalse();
      expect(await deferredCreatePromise).assertEqual(deferredId);
      expect(waitResolved).assertFalse();
      expect(waitError).assertContain("creation was canceled");
      expect(afterIntakeResolved).assertEqual(undefined);
      expect(afterIntakeError).assertContain("creation was canceled");
    });
  });
}
