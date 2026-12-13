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
import { MAIN_WINDOW_ID } from "../main/ets/helper/constants";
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

      const context = broadcastProbeContext;
      if (context === undefined) {
        throw new Error("broadcast probe was not installed");
      }
      const responses = context.invokeNativeSyncProcessWide(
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
  });
}
