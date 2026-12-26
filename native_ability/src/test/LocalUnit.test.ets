import { describe, it, expect } from "@ohos/hypium";
import { SerialTaskQueue } from "../main/ets/runtime/SerialTaskQueue";
import { AbilityStateCodec } from "../main/ets/runtime/AbilityStateCodec";
import { CancellableTaskScope } from "../main/ets/runtime/CancellableTaskScope";
import { NativeModuleLoader } from "../main/ets/runtime/NativeModuleLoader";
import {
  createInitContext,
  normalizeConfiguration,
} from "../main/ets/runtime/AbilityConfiguration";
import { Configuration, ConfigurationConstant, StartOptions } from "@kit.AbilityKit";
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
  SubWindowOptions,
} from "../main/ets/ability/type";
import { BridgeHostRegistry } from "../main/ets/bridge/BridgeHost";
import { BridgeComponentHost, ComponentHostOwner } from "../main/ets/bridge/BridgeComponentHost";
import { BridgeSessionHost, WINDOW_ID_BASE_STRIDE } from "../main/ets/bridge/BridgeSessionHost";
import { SessionTeardown } from "../main/ets/ability/SessionTeardown";
import { ProcessInitializer } from "../main/ets/ability/ProcessInitializer";
import { AbilityStageRegistry } from "../main/ets/window/AbilityStageRegistry";
import { MAIN_WINDOW_ID } from "../main/ets/helper/constants";
import { windowTitleBarNodeId } from "../main/ets/components/WindowTitleBar";
import {
  ManagedWindowCreator,
  ManagedWindowCreatorHost,
  SubWindowOptionsWithLoosenedZLevel,
  WindowEntry,
} from "../main/ets/window/ManagedWindowCreator";
import { WindowAvoidAreaEventWrap, WindowRectEventWrap } from "../main/ets/window/WindowEventTypes";
import { WindowEventObserver, WindowObserverHost } from "../main/ets/window/WindowEventObserver";
import { WindowManager } from "../main/ets/window/WindowManager";
import {
  buildRectEventWrapFromSnapshot,
  readActiveWindowAvoidAreas,
  readWindowAvoidAreas,
  readWindowRectSample,
  resolveWindowPosition,
  undefinedRectChangeReason,
} from "../main/ets/window/WindowRectSampler";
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
  stages: Map<number, window.WindowStage>;
  emittedAvoidAreas: WindowAvoidAreaEventWrap[];
  pendingIntake: Set<number>;
  completedIntake: number[];
}

class StubFloatWindow {
  destroyWindowCalls: number = 0;
  readonly placements: string[] = [];

  on(_type: string, _callback: ESObject): void {}
  off(_type: string, _callback?: ESObject): void {}
  async loadContentByName(_route: string, _storage?: LocalStorage): Promise<void> {}
  getWindowProperties(): window.WindowProperties {
    return {
      windowRect: { left: 0, top: 0, width: 800, height: 600 },
    } as window.WindowProperties;
  }
  getWindowStatus(): window.WindowStatusType {
    return window.WindowStatusType.UNDEFINED;
  }
  getUIContext(): UIContext | undefined {
    return undefined;
  }
  async resize(width: number, height: number): Promise<void> {
    this.placements.push(`resize(${width},${height})`);
  }
  async moveWindowTo(x: number, y: number): Promise<void> {
    this.placements.push(`move(${x},${y})`);
  }
  async showWindow(_options?: ESObject): Promise<void> {}
  async destroyWindow(): Promise<void> {
    this.destroyWindowCalls += 1;
  }
}

interface StubMeasuredSize {
  height: number;
}

class StubTitleBarFrameNode {
  private readonly uniqueId: number;
  private readonly measuredHeight: number;

  constructor(uniqueId: number, measuredHeight: number) {
    this.uniqueId = uniqueId;
    this.measuredHeight = measuredHeight;
  }

  getUniqueId(): number {
    return this.uniqueId;
  }

  getMeasuredSize(): StubMeasuredSize {
    return { height: this.measuredHeight };
  }
}

class StubFloatTitleBarUIContext {
  private readonly windowName: string;
  private readonly expectedNodeId: string;
  private readonly scale: number;
  measuredBarHeight: number = 0;
  nodeMounted: boolean = false;

  constructor(windowName: string, expectedNodeId: string, scale: number = 2) {
    this.windowName = windowName;
    this.expectedNodeId = expectedNodeId;
    this.scale = scale;
  }

  getWindowName(): string {
    return this.windowName;
  }

  getFrameNodeById(id: string): FrameNode | null {
    if (!this.nodeMounted || id !== this.expectedNodeId) {
      return null;
    }
    return new StubTitleBarFrameNode(101, this.measuredBarHeight) as object as FrameNode;
  }

  vp2px(value: number): number {
    return value * this.scale;
  }
}

class StubGeometryFloatWindow extends StubFloatWindow {
  readonly id: number;
  windowRect: window.Rect;
  drawableRect?: window.Rect;
  uiContext?: UIContext;
  throwOnUiContext: boolean = false;
  getWindowPropertiesCalls: number = 0;

  constructor(
    id: number,
    windowRect: window.Rect,
    drawableRect?: window.Rect,
    uiContext?: UIContext,
  ) {
    super();
    this.id = id;
    this.windowRect = windowRect;
    this.drawableRect = drawableRect;
    this.uiContext = uiContext;
  }

  override getWindowProperties(): window.WindowProperties {
    this.getWindowPropertiesCalls += 1;
    return {
      id: this.id,
      windowRect: this.windowRect,
      drawableRect: this.drawableRect,
    } as window.WindowProperties;
  }

  override getUIContext(): UIContext | undefined {
    if (this.throwOnUiContext) {
      throw new Error("UIContext not ready");
    }
    return this.uiContext;
  }
}

class StubNamedUIContext {
  private readonly windowName: string;

  constructor(windowName: string) {
    this.windowName = windowName;
  }

  getWindowName(): string {
    return this.windowName;
  }
}

class StubComponentHostOwner implements ComponentHostOwner {
  readonly sessionId: string;
  readonly moduleName: string;
  private readonly lifecycle: ApplicationLifecycle;

  constructor(sessionId: string, moduleName: string, lifecycle: ApplicationLifecycle) {
    this.sessionId = sessionId;
    this.moduleName = moduleName;
    this.lifecycle = lifecycle;
  }

  assertActive(): void {}

  isLive(): boolean {
    return true;
  }

  getApplicationLifecycle(): ApplicationLifecycle {
    return this.lifecycle;
  }

  requestDetachComponent(_owner: string): void {}
}

interface RecordedChildCreation {
  name: string;
  options?: SubWindowOptionsWithLoosenedZLevel;
}

class StubNestedParentFloatWindow extends StubFloatWindow {
  readonly createdChildren: RecordedChildCreation[] = [];
  private readonly childFactory: () => window.Window | Promise<window.Window>;

  constructor(childFactory: () => window.Window | Promise<window.Window>) {
    super();
    this.childFactory = childFactory;
  }

  async createSubWindowWithOptions(
    name: string,
    options: SubWindowOptionsWithLoosenedZLevel,
  ): Promise<window.Window> {
    this.createdChildren.push({ name, options });
    return await this.childFactory();
  }
}

class StubTrackedSubWindowStage {
  readonly createdChildren: RecordedChildCreation[] = [];
  private readonly childFactory: () => Promise<window.Window>;

  constructor(childFactory: () => Promise<window.Window>) {
    this.childFactory = childFactory;
  }

  createSubWindow(name: string): Promise<window.Window> {
    this.createdChildren.push({ name });
    return this.childFactory();
  }

  createSubWindowWithOptions(
    name: string,
    options: SubWindowOptionsWithLoosenedZLevel,
  ): Promise<window.Window> {
    this.createdChildren.push({ name, options });
    return this.childFactory();
  }
}

function emptyAvoidRect(): window.Rect {
  return { left: 0, top: 0, width: 0, height: 0 };
}

class StubAvoidAreaFloatWindow extends StubFloatWindow {
  private readonly areas: Map<window.AvoidAreaType, window.AvoidArea>;
  private readonly throwingTypes: Set<window.AvoidAreaType>;

  constructor(
    areas: Map<window.AvoidAreaType, window.AvoidArea>,
    throwingTypes: Set<window.AvoidAreaType> = new Set(),
  ) {
    super();
    this.areas = areas;
    this.throwingTypes = throwingTypes;
  }

  getWindowAvoidArea(type: window.AvoidAreaType): window.AvoidArea {
    if (this.throwingTypes.has(type)) {
      throw new Error(`AvoidAreaType ${type} unsupported`);
    }
    const found = this.areas.get(type);
    if (found !== undefined) {
      return found;
    }
    return {
      visible: false,
      leftRect: emptyAvoidRect(),
      topRect: emptyAvoidRect(),
      rightRect: emptyAvoidRect(),
      bottomRect: emptyAvoidRect(),
    };
  }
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
  launchOptions?: StartOptions;

  async startAbility(_want: ESObject, options?: StartOptions): Promise<void> {
    this.launchOptions = options;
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

class UnformattableError extends Error {
  constructor() {
    super("unformattable");
  }

  override toString(): string {
    throw new Error("toString exploded");
  }
}

class StubMainWindowOnlyStage {
  private readonly mainWin: window.Window;

  constructor(mainWin: window.Window) {
    this.mainWin = mainWin;
  }

  getMainWindowSync(): window.Window {
    return this.mainWin;
  }
}

class StubTerminateAbilityContext {
  private readonly label: string;
  private readonly order: string[];
  private readonly neverResolve: boolean;
  private readonly failMessage: string;
  calls: number = 0;

  constructor(
    label: string,
    order: string[],
    neverResolve: boolean = false,
    failMessage: string = "",
  ) {
    this.label = label;
    this.order = order;
    this.neverResolve = neverResolve;
    this.failMessage = failMessage;
  }

  terminateSelf(): Promise<void> {
    this.calls += 1;
    this.order.push(this.label);
    if (this.failMessage !== "") {
      return Promise.reject(new Error(this.failMessage));
    }
    if (this.neverResolve) {
      return new Promise<void>((): void => {});
    }
    return Promise.resolve();
  }
}

class PrimaryContextProbePlugin extends AsyncPluginBase {
  readonly id = "test.primary-context-probe";
  readonly requires: BridgeContextRequirement[] = ["ui-context"];
  readonly readyContexts: BridgePluginHookContext[] = [];

  override onLifecycle(event: BridgeLifecycleEvent, context: BridgePluginHookContext): void {
    if (event.kind === "ui-context-ready") {
      this.readyContexts.push(context);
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

class StubEventSubWindow extends StubFloatWindow {
  private readonly windowEventListeners: Set<(eventType: window.WindowEventType) => void> =
    new Set();

  override on(type: string, callback: ESObject): void {
    if (type === "windowEvent") {
      this.windowEventListeners.add(callback as (eventType: window.WindowEventType) => void);
    }
  }

  override off(type: string, callback?: ESObject): void {
    if (type === "windowEvent") {
      if (callback !== undefined) {
        this.windowEventListeners.delete(callback as (eventType: window.WindowEventType) => void);
      } else {
        this.windowEventListeners.clear();
      }
    }
  }

  emitWindowEvent(eventType: window.WindowEventType): void {
    for (const cb of Array.from(this.windowEventListeners)) {
      cb(eventType);
    }
  }
}

class CloseScopeProbePlugin extends AsyncPluginBase {
  readonly id = "test.close-scope";
  readonly requires: BridgeContextRequirement[] = ["ui-context"];
  private readonly wm: WindowManager;
  private readonly modIndex: number;
  private readonly capturedContexts: BridgePluginContext[];
  private readonly removers: Array<() => void>;
  private readonly moduleACalls: number[];
  private readonly moduleBCalls: number[];

  constructor(
    wm: WindowManager,
    modIndex: number,
    capturedContexts: BridgePluginContext[],
    removers: Array<() => void>,
    moduleACalls: number[],
    moduleBCalls: number[],
  ) {
    super();
    this.wm = wm;
    this.modIndex = modIndex;
    this.capturedContexts = capturedContexts;
    this.removers = removers;
    this.moduleACalls = moduleACalls;
    this.moduleBCalls = moduleBCalls;
  }

  override onLifecycle(event: BridgeLifecycleEvent, context: BridgePluginHookContext): void {
    if (event.kind === "ui-context-ready") {
      this.capturedContexts.push(context);
      const remove = this.wm.registerCloseRequestInterceptor(
        (windowId: number, targetWindow?: window.Window): boolean => {
          if (!context.isActive()) {
            return false;
          }
          if (windowId > 0 && context.ownsManagedWindowId?.(windowId) === false) {
            return false;
          }
          if (windowId === 0 && targetWindow !== undefined) {
            try {
              if (context.getWindow() !== targetWindow) {
                return false;
              }
            } catch {
              return false;
            }
          }
          if (this.modIndex === 0) {
            this.moduleACalls.push(windowId);
            // Simulates Module A failing/vetoing when invoked on a close request.
            return true;
          }
          this.moduleBCalls.push(windowId);
          return true;
        },
        context.sessionId,
      );
      this.removers.push(remove);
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

function createStubSubWindowHost(
  pendingIntake: Set<number>,
  completedIntake: number[],
  ownerStage?: window.WindowStage,
  isPendingOverride?: (windowId: number) => boolean,
  markCompleteOverride?: (windowId: number) => void,
  isSessionActiveOverride?: (sessionId: string | undefined, windowId: number) => boolean,
): StubSubWindowHost {
  const windows: Map<number, WindowEntry> = new Map();
  const stages: Map<number, window.WindowStage> = new Map();
  if (ownerStage !== undefined) {
    stages.set(0, ownerStage);
  }
  const emittedAvoidAreas: WindowAvoidAreaEventWrap[] = [];
  const host: ManagedWindowCreatorHost = {
    // These stages implement the API 12 creation methods even when the host SDK mock does not.
    supportsSubWindowOptions: true,
    getFallbackContext: (): common.UIAbilityContext => ({}) as common.UIAbilityContext,
    getStage: (windowId: number): window.WindowStage | undefined => stages.get(windowId),
    getStageContext: (_windowId: number): common.UIAbilityContext | undefined => undefined,
    hasStage: (windowId: number): boolean => stages.has(windowId),
    hasWindow: (windowId: number): boolean => windows.has(windowId),
    getWindow: (windowId: number): window.Window | undefined => windows.get(windowId)?.window,
    getWindowEntry: (windowId: number): WindowEntry | undefined => windows.get(windowId),
    isWindowDestroying: (windowId: number): boolean => windows.get(windowId)?.destroying === true,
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
    emitAvoidAreaChange: (event: WindowAvoidAreaEventWrap): void => {
      emittedAvoidAreas.push(event);
    },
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
    stages,
    emittedAvoidAreas,
    pendingIntake,
    completedIntake,
  };
}

async function flushMicrotasks(): Promise<void> {
  await Promise.resolve();
  await Promise.resolve();
  await Promise.resolve();
}

async function waitUntil(predicate: () => boolean, timeoutMs: number): Promise<void> {
  const deadline = Date.now() + timeoutMs;
  while (!predicate() && Date.now() < deadline) {
    await new Promise<void>((resolve: () => void): void => {
      setTimeout((): void => resolve(), 5);
    });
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
      await BridgeHostRegistry.activateAbility(firstSession, "module_owner_test", {
        kind: "ability-create",
        payload: new BridgeAbilityCreateLifecyclePayload(""),
      });
      await BridgeHostRegistry.setWindowStage(
        firstSession,
        "module_owner_test",
        {} as window.WindowStage,
      );
      let duplicateError = "";
      try {
        BridgeHostRegistry.prepare(["module_owner_test"], {} as common.UIAbilityContext, []);
      } catch (error) {
        duplicateError = String(error);
      }
      expect(duplicateError.indexOf("already belongs to active Ability") >= 0).assertTrue();

      // Handoff keeps the session (and its module ownership) alive until final teardown.
      await BridgeHostRegistry.clearWindowStage(firstSession, "module_owner_test");
      expect(BridgeHostRegistry.isSessionActive(firstSession)).assertTrue();
      let handoffDuplicateError = "";
      try {
        BridgeHostRegistry.prepare(["module_owner_test"], {} as common.UIAbilityContext, []);
      } catch (error) {
        handoffDuplicateError = String(error);
      }
      expect(handoffDuplicateError.indexOf("already belongs to active Ability") >= 0).assertTrue();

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
          filesDir: "/data/storage/el2/base/haps/entry/files",
          cacheDir: "/data/storage/el2/base/haps/entry/cache",
          tempDir: "/data/storage/el2/base/haps/entry/temp",
          preferencesDir: "/data/storage/el2/base/haps/entry/preferences",
          config: fallback,
        } as common.UIAbilityContext,
        "entry",
      );
      expect(initContext.basePath).assertEqual("/data/storage/el2/base/haps/entry/files");
      expect(initContext.cachePath).assertEqual("/data/storage/el2/base/haps/entry/cache");
      expect(initContext.tempPath).assertEqual("/data/storage/el2/base/haps/entry/temp");
      expect(initContext.prefPath).assertEqual("/data/storage/el2/base/haps/entry/preferences");
      expect(initContext.preferredLocales).assertEqual("zh-Hans");
      expect(initContext.configuration?.colorMode).assertEqual(
        ConfigurationConstant.ColorMode.COLOR_MODE_LIGHT,
      );
      expect(initContext.configuration?.displayId).assertEqual(2);

      const emptyPathsContext = createInitContext(
        {
          filesDir: "",
          cacheDir: "",
          preferencesDir: "",
          config: fallback,
        } as common.UIAbilityContext,
        "entry",
      );
      expect(emptyPathsContext.basePath).assertUndefined();
      expect(emptyPathsContext.cachePath).assertUndefined();
      expect(emptyPathsContext.tempPath).assertUndefined();
      expect(emptyPathsContext.prefPath).assertUndefined();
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
    it("onlyRequestedWindowBoundsAreApplied", 0, async () => {
      const create = async (opts: SubWindowOptions): Promise<string> => {
        const win = new StubFloatWindow();
        const stage = new StubSubWindowStage(
          Promise.resolve(win as object as window.Window),
        ) as object as window.WindowStage;
        const host = createStubSubWindowHost(new Set(), [], stage);
        await host.creator.createSubWindow(opts);
        return win.placements.join(" ");
      };
      expect(await create({ name: "system", windowId: 1 })).assertEqual("");
      expect(await create({ name: "size", windowId: 2, width: 540, height: 420 })).assertEqual(
        "resize(540,420)",
      );
      expect(await create({ name: "origin", windowId: 3, x: 0, y: 0 })).assertEqual(
        "move(0,0) move(0,0)",
      );
      expect(
        await create({ name: "both", windowId: 4, width: 800, height: 600, x: 100, y: 100 }),
      ).assertEqual("resize(800,600) move(100,100) move(100,100)");
    });
    it("invalidBoundsRejectBeforeWindowCreationAndReleaseIntake", 0, async () => {
      const invalid: SubWindowOptions[] = [
        { name: "width", windowId: 1, width: 123 },
        { name: "height", windowId: 2, height: 456 },
        { name: "x", windowId: 3, x: 0 },
        { name: "y", windowId: 4, y: -1 },
        { name: "empty", windowId: 5, width: 0, height: 400 },
        { name: "fraction", windowId: 6, x: 0.5, y: 1 },
      ];
      const stage = new StubTrackedSubWindowStage(
        async (): Promise<window.Window> => new StubFloatWindow() as object as window.Window,
      );
      const host = createStubSubWindowHost(new Set(), [], stage as object as window.WindowStage);
      for (const opts of invalid) {
        host.pendingIntake.add(opts.windowId);
        let message = "";
        try {
          await host.creator.createSubWindow(opts);
        } catch (err) {
          message = (err as Error).message;
        }
        expect(message).assertContain("must be supplied together");
        expect(host.pendingIntake.has(opts.windowId)).assertFalse();
      }
      expect(stage.createdChildren.length).assertEqual(0);
    });
    it("displayOnlyMovesCarryTheCurrentOrigin", 0, async () => {
      const stub = new StubGeometryFloatWindow(7, { left: -42, top: 0, width: 650, height: 420 });
      const win = stub as object as window.Window;
      expect(await resolveWindowPosition(win, undefined, undefined)).assertUndefined();
      expect(stub.getWindowPropertiesCalls).assertEqual(0);
      const moved = await resolveWindowPosition(win, undefined, undefined, 0);
      expect(moved?.x).assertEqual(-42);
      expect(moved?.y).assertEqual(0);
      const explicit = await resolveWindowPosition(win, -700, 20, 0);
      expect(explicit?.x).assertEqual(-700);
      expect(explicit?.y).assertEqual(20);
      expect(stub.getWindowPropertiesCalls).assertEqual(1);
    });
    it("deferredAbilityUsesTheLatestSizeWithoutInventingAPosition", 0, async () => {
      const context = new StubLaunchAbilityContext();
      const stage = new StubSubWindowStage(
        Promise.resolve(new StubFloatWindow() as object as window.Window),
      ) as object as window.WindowStage;
      const host = createStubSubWindowHost(new Set(), [], stage);
      const creation = host.creator
        .createSubWindow(
          {
            name: "deferred",
            nativeModuleName: "entry",
            windowId: 8,
            independent: true,
            show: false,
          },
          {
            ownerContext: context as object as common.UIAbilityContext,
            independentWindowAbility: "Other",
          },
        )
        .catch((err: Error): string => err.message);
      expect(
        host.creator.configureDeferredWindow(8, (opts): void => {
          opts.width = 640;
          opts.height = 480;
        }),
      ).assertTrue();
      host.creator.startDeferredWindowCreation(8);
      await flushMicrotasks();
      host.creator.cancelPendingWindow(8);
      expect(await creation).assertContain("creation was canceled");
      expect(context.startAbilityCalls).assertEqual(1);
      expect(context.launchOptions?.windowWidth).assertEqual(640);
      expect(context.launchOptions?.windowHeight).assertEqual(480);
      expect(context.launchOptions?.windowLeft).assertUndefined();
      expect(context.launchOptions?.windowTop).assertUndefined();
    });
    it("destroyBeforeIntakeWaitsForTheActualWindow", 0, async () => {
      let finish: ((win: window.Window) => void) | undefined;
      const stage = new StubSubWindowStage(
        new Promise<window.Window>((resolve) => {
          finish = resolve;
        }),
      ) as object as window.WindowStage;
      const host = createStubSubWindowHost(new Set([9]), [], stage);
      let destroyReady = false;
      const destroy = host.creator.cancelDeferredOrWaitForCreation(9).then((canceled: boolean) => {
        destroyReady = true;
        expect(canceled).assertFalse();
        expect(host.windows.has(9)).assertTrue();
      });
      await flushMicrotasks();
      expect(destroyReady).assertFalse();
      const creation = host.creator.createSubWindow({ name: "closing", windowId: 9, show: false });
      await flushMicrotasks();
      expect(destroyReady).assertFalse();
      finish!(new StubFloatWindow() as object as window.Window);
      await Promise.all([creation, destroy]);
      expect(destroyReady).assertTrue();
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
            options.y = 0;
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

    it("createSubWindowSupportsParentStageFloatInFlightAndRejectsInvalidParents", 0, async () => {
      const mainStageTracker = new StubTrackedSubWindowStage(
        (): Promise<window.Window> =>
          Promise.resolve(new StubFloatWindow() as object as window.Window),
      );
      const mainStage = mainStageTracker as object as window.WindowStage;
      const stubHost = createStubSubWindowHost(new Set(), [], mainStage);

      // (a) Parent targeting an independent Ability stage.
      const parentStageTracker = new StubTrackedSubWindowStage(
        (): Promise<window.Window> =>
          Promise.resolve(new StubFloatWindow() as object as window.Window),
      );
      stubHost.stages.set(101, parentStageTracker as object as window.WindowStage);
      const stageChildId = await stubHost.creator.createSubWindow({
        name: "child_of_ability_stage",
        windowId: 102,
        parentWindowId: 101,
        modal: true,
      });
      expect(stageChildId).assertEqual(102);
      expect(stubHost.windows.has(102)).assertTrue();
      expect(mainStageTracker.createdChildren.length).assertEqual(0);
      expect(parentStageTracker.createdChildren.length).assertEqual(1);
      expect(parentStageTracker.createdChildren[0].name).assertEqual("child_of_ability_stage");
      if (parentStageTracker.createdChildren[0].options !== undefined) {
        expect(parentStageTracker.createdChildren[0].options.isModal).assertTrue();
        expect(parentStageTracker.createdChildren[0].options.zLevelAboveParentLoosened).assertEqual(
          undefined,
        );
      }

      // (b) Parent targeting an existing Float sub-window (must NOT set zLevelAboveParentLoosened).
      const parentFloat = new StubNestedParentFloatWindow(
        (): window.Window => new StubFloatWindow() as object as window.Window,
      );
      stubHost.windows.set(201, {
        window: parentFloat as object as window.Window,
        destroying: false,
      });
      const nestedChildId = await stubHost.creator.createSubWindow({
        name: "nested_under_float",
        windowId: 202,
        parentWindowId: 201,
        modal: false,
      });
      expect(nestedChildId).assertEqual(202);
      expect(stubHost.windows.has(202)).assertTrue();
      expect(parentFloat.createdChildren.length).assertEqual(1);
      expect(parentFloat.createdChildren[0].name).assertEqual("nested_under_float");
      expect(parentFloat.createdChildren[0].options !== undefined).assertTrue();
      expect(parentFloat.createdChildren[0].options?.isModal).assertFalse();
      expect(parentFloat.createdChildren[0].options?.zLevelAboveParentLoosened).assertEqual(
        undefined,
      );

      // (c) Parent creation still in-flight: child awaits waitForWindowCreation before attaching.
      let resolveInFlightParent: ((win: window.Window) => void) | undefined;
      const inFlightStage = new StubTrackedSubWindowStage(
        (): Promise<window.Window> =>
          new Promise<window.Window>((resolve) => {
            resolveInFlightParent = resolve;
          }),
      );
      const inFlightHost = createStubSubWindowHost(
        new Set(),
        [],
        inFlightStage as object as window.WindowStage,
      );
      const inFlightParentWin = new StubNestedParentFloatWindow(
        (): window.Window => new StubFloatWindow() as object as window.Window,
      );
      const parentPromise = inFlightHost.creator.createSubWindow({
        name: "in_flight_parent",
        windowId: 301,
      });
      const childPromise = inFlightHost.creator.createSubWindow({
        name: "child_waiting_on_parent",
        windowId: 302,
        parentWindowId: 301,
      });
      await flushMicrotasks();
      expect(inFlightParentWin.createdChildren.length).assertEqual(0);
      expect(inFlightHost.windows.has(302)).assertFalse();
      resolveInFlightParent?.(inFlightParentWin as object as window.Window);
      expect(await parentPromise).assertEqual(301);
      expect(await childPromise).assertEqual(302);
      expect(inFlightHost.windows.has(301)).assertTrue();
      expect(inFlightHost.windows.has(302)).assertTrue();
      expect(inFlightParentWin.createdChildren.length).assertEqual(1);
      expect(inFlightParentWin.createdChildren[0].name).assertEqual("child_waiting_on_parent");

      // (d) Invalid / self / independent / non-existent / destroying parentWindowId rejections.
      const expectRejected = async (
        promise: Promise<number>,
        expectedFragment: string,
      ): Promise<void> => {
        let message = "";
        try {
          await promise;
        } catch (err) {
          message = (err as Error).message;
        }
        expect(message).assertContain(expectedFragment);
      };

      await expectRejected(
        stubHost.creator.createSubWindow({ name: "neg", windowId: 401, parentWindowId: -1 }),
        "Invalid parentWindowId",
      );
      await expectRejected(
        stubHost.creator.createSubWindow({ name: "frac", windowId: 402, parentWindowId: 1.5 }),
        "Invalid parentWindowId",
      );
      await expectRejected(
        stubHost.creator.createSubWindow({ name: "self", windowId: 403, parentWindowId: 403 }),
        "Invalid parentWindowId",
      );
      await expectRejected(
        stubHost.creator.createSubWindow({
          name: "cycle_future",
          windowId: 403,
          parentWindowId: 404,
        }),
        "Invalid parentWindowId",
      );
      await expectRejected(
        stubHost.creator.createSubWindow({
          name: "indep",
          windowId: 404,
          independent: true,
          parentWindowId: 101,
        }),
        "Independent Ability windows cannot specify a parentWindowId",
      );
      await expectRejected(
        stubHost.creator.createSubWindow({ name: "missing", windowId: 405, parentWindowId: 399 }),
        "Parent window 399 does not exist",
      );

      stubHost.windows.set(406, {
        window: new StubFloatWindow() as object as window.Window,
        destroying: true,
      });
      await expectRejected(
        stubHost.creator.createSubWindow({ name: "dying", windowId: 407, parentWindowId: 406 }),
        "Parent window 406 is closing",
      );

      // Closing stage parent (destroying: true on its WindowEntry) must reject before createSubWindow*.
      const closingStageTracker = new StubTrackedSubWindowStage(
        (): Promise<window.Window> =>
          Promise.resolve(new StubFloatWindow() as object as window.Window),
      );
      stubHost.stages.set(408, closingStageTracker as object as window.WindowStage);
      stubHost.windows.set(408, {
        window: new StubFloatWindow() as object as window.Window,
        destroying: true,
      });
      await expectRejected(
        stubHost.creator.createSubWindow({
          name: "dying_stage",
          windowId: 409,
          parentWindowId: 408,
        }),
        "Parent window 408 is closing",
      );
      expect(closingStageTracker.createdChildren.length).assertEqual(0);
    });

    it("createSubWindowRejectsCrossSessionParentAndRollsBackOnPostCreateCancel", 0, async () => {
      const moduleA = "parent_isolation_module_a";
      const moduleB = "parent_isolation_module_b";
      const sessionA = BridgeHostRegistry.prepare([moduleA], {} as common.UIAbilityContext, []);
      const sessionB = BridgeHostRegistry.prepare([moduleB], {} as common.UIAbilityContext, []);
      BridgeHostRegistry.configurePlugins(sessionA, moduleA, []);
      BridgeHostRegistry.configurePlugins(sessionB, moduleB, []);

      try {
        const baseA = BridgeHostRegistry.getWindowIdBase(sessionA, moduleA);
        const baseB = BridgeHostRegistry.getWindowIdBase(sessionB, moduleB);
        const parentA = baseA + 1;
        const childB = baseB + 2;

        let resolveStageChild: ((win: window.Window) => void) | undefined;
        const parentStageTracker = new StubTrackedSubWindowStage(
          (): Promise<window.Window> =>
            new Promise<window.Window>((resolve) => {
              resolveStageChild = resolve;
            }),
        );
        const stubHost = createStubSubWindowHost(
          new Set(),
          [],
          undefined,
          undefined,
          undefined,
          (sid: string | undefined, windowId: number): boolean =>
            sid === undefined ||
            sid.length === 0 ||
            BridgeHostRegistry.isSessionWindowActive(sid, windowId),
        );
        stubHost.stages.set(parentA, parentStageTracker as object as window.WindowStage);

        // 1. Cross-session parentWindowId must be rejected synchronously before awaiting or creating.
        let crossSessionErr = "";
        try {
          await stubHost.creator.createSubWindow({
            name: "cross_session_child",
            windowId: childB,
            parentWindowId: parentA,
            bridgeSessionId: sessionB,
          });
        } catch (err) {
          crossSessionErr = (err as Error).message;
        }
        expect(crossSessionErr).assertContain("does not belong to this session");
        expect(parentStageTracker.createdChildren.length).assertEqual(0);
        expect(stubHost.windows.has(childB)).assertFalse();

        // 2. Post-native-create session cancellation rollback: win.destroyWindow() must run and
        //    the child must never be left registered in windows.
        const childA = baseA + 2;
        const createdChildWin = new StubFloatWindow();
        const racePromise = stubHost.creator.createSubWindow({
          name: "post_create_session_cancel",
          windowId: childA,
          parentWindowId: parentA,
          bridgeSessionId: sessionA,
        });
        await flushMicrotasks();
        expect(parentStageTracker.createdChildren.length).assertEqual(1);

        BridgeHostRegistry.beginClosing(sessionA);
        resolveStageChild?.(createdChildWin as object as window.Window);

        let cancelErr = "";
        try {
          await racePromise;
        } catch (err) {
          cancelErr = (err as Error).message;
        }
        expect(cancelErr).assertContain("creation was canceled");
        expect(createdChildWin.destroyWindowCalls).assertEqual(1);
        expect(stubHost.windows.has(childA)).assertFalse();

        // 3. Post-native-create parent-closing rollback on nested float window.
        let resolveNestedChild: ((win: window.Window) => void) | undefined;
        const parentFloat = new StubNestedParentFloatWindow(
          (): Promise<window.Window> =>
            new Promise<window.Window>((resolve) => {
              resolveNestedChild = resolve;
            }),
        );
        const parentB = baseB + 1;
        const parentBEntry: WindowEntry = {
          window: parentFloat as object as window.Window,
          destroying: false,
        };
        stubHost.windows.set(parentB, parentBEntry);

        const nestedChildWin = new StubFloatWindow();
        const nestedRacePromise = stubHost.creator.createSubWindow({
          name: "post_create_parent_closing",
          windowId: childB,
          parentWindowId: parentB,
          bridgeSessionId: sessionB,
        });
        await flushMicrotasks();
        expect(parentFloat.createdChildren.length).assertEqual(1);

        parentBEntry.destroying = true;
        resolveNestedChild?.(nestedChildWin as object as window.Window);

        let parentClosingErr = "";
        try {
          await nestedRacePromise;
        } catch (err) {
          parentClosingErr = (err as Error).message;
        }
        expect(parentClosingErr).assertContain(`Parent window ${parentB} is closing`);
        expect(nestedChildWin.destroyWindowCalls).assertEqual(1);
        expect(stubHost.windows.has(childB)).assertFalse();
      } finally {
        BridgeHostRegistry.beginClosing(sessionA);
        BridgeHostRegistry.beginClosing(sessionB);
        await BridgeHostRegistry.dispose(sessionA);
        await BridgeHostRegistry.dispose(sessionB);
      }
    });

    it("componentHostRebindClearsStaleMainWindowAvoidAreas", 0, () => {
      const received: WindowAvoidAreaEventWrap[] = [];
      const cachedAvoidAreas: Map<number, window.AvoidArea> = new Map();
      const staleSystemArea: window.AvoidArea = {
        visible: true,
        leftRect: emptyAvoidRect(),
        topRect: { left: 0, top: 0, width: 1200, height: 48 },
        rightRect: emptyAvoidRect(),
        bottomRect: emptyAvoidRect(),
      };
      // Seed stale main-window (windowId: 0) TYPE_SYSTEM avoid area prior to component rebind.
      cachedAvoidAreas.set(window.AvoidAreaType.TYPE_SYSTEM, staleSystemArea);

      const isEmptyRect = (r: window.Rect): boolean => r.width <= 0 || r.height <= 0;
      const isEmptyArea = (type: window.AvoidAreaType, a: window.AvoidArea): boolean =>
        (type !== window.AvoidAreaType.TYPE_CUTOUT && !a.visible) ||
        (isEmptyRect(a.leftRect) &&
          isEmptyRect(a.topRect) &&
          isEmptyRect(a.rightRect) &&
          isEmptyRect(a.bottomRect));

      const lifecycle: ApplicationLifecycle = {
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
          onAvoidAreaChange: (arg: object): void => {
            const event = arg as WindowAvoidAreaEventWrap;
            const area = event.area as window.AvoidArea;
            received.push(event);
            if (event.windowId === 0) {
              if (isEmptyArea(event.type as window.AvoidAreaType, area)) {
                cachedAvoidAreas.delete(event.type);
              } else {
                cachedAvoidAreas.set(event.type, area);
              }
            }
          },
          onNewWant: (): void => {},
        },
        keyboardEventCallback: {
          onKeyboardHeightChange: (): void => {},
        },
      };

      const owner = new StubComponentHostOwner(
        "rebind-avoid-area-session",
        "rebind_avoid_area_module",
        lifecycle,
      );

      // Component window has 0px inactive avoid areas for every seeded type.
      const subWindow = new StubAvoidAreaFloatWindow(new Map());
      const host = new BridgeComponentHost(
        owner,
        (): window.Window => subWindow as object as window.Window,
      );
      const pending = host.beginPendingAttachment(
        "owner-rebind",
        new StubNamedUIContext("sub_window_0") as object as UIContext,
        new StubRootFrameNode() as object as FrameNode,
      );
      expect(host.activatePendingAttachment(pending)).assertTrue();

      const systemEvents = received.filter(
        (ev): boolean => ev.windowId === 0 && ev.type === window.AvoidAreaType.TYPE_SYSTEM,
      );
      expect(systemEvents.length).assertEqual(1);
      const systemArea = systemEvents[0].area as window.AvoidArea;
      expect(systemArea.visible).assertFalse();
      expect(systemArea.topRect.height).assertEqual(0);
      expect(cachedAvoidAreas.has(window.AvoidAreaType.TYPE_SYSTEM)).assertFalse();
      expect(cachedAvoidAreas.size).assertEqual(0);
      host.disposeAll();
    });

    it("createSubWindowSeedsInitialActiveAvoidAreas", 0, async () => {
      const systemArea: window.AvoidArea = {
        visible: true,
        leftRect: emptyAvoidRect(),
        topRect: { left: 0, top: 0, width: 1200, height: 48 },
        rightRect: emptyAvoidRect(),
        bottomRect: emptyAvoidRect(),
      };
      const cutoutArea: window.AvoidArea = {
        visible: false,
        leftRect: emptyAvoidRect(),
        topRect: { left: 500, top: 0, width: 120, height: 36 },
        rightRect: emptyAvoidRect(),
        bottomRect: emptyAvoidRect(),
      };
      const navArea: window.AvoidArea = {
        visible: true,
        leftRect: emptyAvoidRect(),
        topRect: emptyAvoidRect(),
        rightRect: emptyAvoidRect(),
        bottomRect: { left: 0, top: 2400, width: 1200, height: 64 },
      };
      const areas: Map<window.AvoidAreaType, window.AvoidArea> = new Map([
        [window.AvoidAreaType.TYPE_SYSTEM, systemArea],
        [window.AvoidAreaType.TYPE_CUTOUT, cutoutArea],
        [window.AvoidAreaType.TYPE_NAVIGATION_INDICATOR, navArea],
      ]);
      const throwingTypes: Set<window.AvoidAreaType> = new Set([
        window.AvoidAreaType.TYPE_KEYBOARD,
      ]);
      const avoidWindow = new StubAvoidAreaFloatWindow(areas, throwingTypes);
      const stage = new StubSubWindowStage(
        Promise.resolve(avoidWindow as object as window.Window),
      ) as object as window.WindowStage;
      const stubHost = createStubSubWindowHost(new Set(), [], stage);

      const createdId = await stubHost.creator.createSubWindow({
        name: "seeded_avoid_areas",
        windowId: 501,
      });
      expect(createdId).assertEqual(501);
      expect(stubHost.emittedAvoidAreas.length).assertEqual(3);
      expect(stubHost.emittedAvoidAreas[0].windowId).assertEqual(501);
      expect(stubHost.emittedAvoidAreas[0].type).assertEqual(window.AvoidAreaType.TYPE_SYSTEM);
      expect(stubHost.emittedAvoidAreas[0].area).assertEqual(systemArea);
      expect(stubHost.emittedAvoidAreas[1].windowId).assertEqual(501);
      expect(stubHost.emittedAvoidAreas[1].type).assertEqual(window.AvoidAreaType.TYPE_CUTOUT);
      expect(stubHost.emittedAvoidAreas[1].area).assertEqual(cutoutArea);
      expect(stubHost.emittedAvoidAreas[2].windowId).assertEqual(501);
      expect(stubHost.emittedAvoidAreas[2].type).assertEqual(
        window.AvoidAreaType.TYPE_NAVIGATION_INDICATOR,
      );
      expect(stubHost.emittedAvoidAreas[2].area).assertEqual(navArea);
    });

    it("readActiveWindowAvoidAreasSkipsVisibleTrueWithAllZeroRects", 0, () => {
      const visibleZeroArea: window.AvoidArea = {
        visible: true,
        leftRect: emptyAvoidRect(),
        topRect: emptyAvoidRect(),
        rightRect: emptyAvoidRect(),
        bottomRect: emptyAvoidRect(),
      };
      const hiddenNonEmptySystemArea: window.AvoidArea = {
        visible: false,
        leftRect: emptyAvoidRect(),
        topRect: { left: 0, top: 0, width: 1200, height: 48 },
        rightRect: emptyAvoidRect(),
        bottomRect: emptyAvoidRect(),
      };
      const activeNavArea: window.AvoidArea = {
        visible: true,
        leftRect: emptyAvoidRect(),
        topRect: emptyAvoidRect(),
        rightRect: emptyAvoidRect(),
        bottomRect: { left: 0, top: 2400, width: 1200, height: 64 },
      };
      const cutoutArea: window.AvoidArea = {
        visible: false,
        leftRect: emptyAvoidRect(),
        topRect: { left: 500, top: 0, width: 120, height: 36 },
        rightRect: emptyAvoidRect(),
        bottomRect: emptyAvoidRect(),
      };
      const areas: Map<window.AvoidAreaType, window.AvoidArea> = new Map([
        [window.AvoidAreaType.TYPE_SYSTEM, hiddenNonEmptySystemArea],
        [window.AvoidAreaType.TYPE_CUTOUT, cutoutArea],
        [window.AvoidAreaType.TYPE_SYSTEM_GESTURE, visibleZeroArea],
        [window.AvoidAreaType.TYPE_KEYBOARD, visibleZeroArea],
        [window.AvoidAreaType.TYPE_NAVIGATION_INDICATOR, activeNavArea],
      ]);
      const avoidWindow = new StubAvoidAreaFloatWindow(areas);
      const snapshots = readActiveWindowAvoidAreas(avoidWindow as object as window.Window);

      expect(snapshots.length).assertEqual(2);
      expect(snapshots[0].type).assertEqual(window.AvoidAreaType.TYPE_CUTOUT);
      expect(snapshots[0].area).assertEqual(cutoutArea);
      expect(snapshots[1].type).assertEqual(window.AvoidAreaType.TYPE_NAVIGATION_INDICATOR);
      expect(snapshots[1].area).assertEqual(activeNavArea);

      // Missing getWindowAvoidArea returns empty for active-only reads and full fallbacks when includeInactive=true.
      const partialWindow = new StubFloatWindow() as object as window.Window;
      expect(readActiveWindowAvoidAreas(partialWindow).length).assertEqual(0);
      const partialFallbacks = readWindowAvoidAreas(partialWindow, true);
      expect(partialFallbacks.length >= 5).assertTrue();
      for (const snap of partialFallbacks) {
        expect(snap.area.visible).assertFalse();
        expect(snap.area.topRect.height).assertEqual(0);
      }
    });

    it("componentHostRebindEmitsEmptyFallbacksWhenGetWindowAvoidAreaThrows", 0, () => {
      const received: WindowAvoidAreaEventWrap[] = [];
      const cachedAvoidAreas: Map<number, window.AvoidArea> = new Map();
      const staleSystemArea: window.AvoidArea = {
        visible: true,
        leftRect: emptyAvoidRect(),
        topRect: { left: 0, top: 0, width: 1200, height: 48 },
        rightRect: emptyAvoidRect(),
        bottomRect: emptyAvoidRect(),
      };
      const staleNavArea: window.AvoidArea = {
        visible: true,
        leftRect: emptyAvoidRect(),
        topRect: emptyAvoidRect(),
        rightRect: emptyAvoidRect(),
        bottomRect: { left: 0, top: 2400, width: 1200, height: 64 },
      };
      // Seed stale main-window (windowId: 0) avoid areas before component rebind.
      cachedAvoidAreas.set(window.AvoidAreaType.TYPE_SYSTEM, staleSystemArea);
      cachedAvoidAreas.set(window.AvoidAreaType.TYPE_NAVIGATION_INDICATOR, staleNavArea);

      const isEmptyRect = (r: window.Rect): boolean => r.width <= 0 || r.height <= 0;
      const isEmptyArea = (type: window.AvoidAreaType, a: window.AvoidArea): boolean =>
        (type !== window.AvoidAreaType.TYPE_CUTOUT && !a.visible) ||
        (isEmptyRect(a.leftRect) &&
          isEmptyRect(a.topRect) &&
          isEmptyRect(a.rightRect) &&
          isEmptyRect(a.bottomRect));

      const lifecycle: ApplicationLifecycle = {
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
          onAvoidAreaChange: (arg: object): void => {
            const event = arg as WindowAvoidAreaEventWrap;
            const area = event.area as window.AvoidArea;
            received.push(event);
            if (event.windowId === 0) {
              if (isEmptyArea(event.type as window.AvoidAreaType, area)) {
                cachedAvoidAreas.delete(event.type);
              } else {
                cachedAvoidAreas.set(event.type, area);
              }
            }
          },
          onNewWant: (): void => {},
        },
        keyboardEventCallback: {
          onKeyboardHeightChange: (): void => {},
        },
      };

      const owner = new StubComponentHostOwner(
        "rebind-throwing-avoid-area-session",
        "rebind_throwing_avoid_area_module",
        lifecycle,
      );

      // Component window throws for every seeded AvoidAreaType.
      const allSeededTypes: window.AvoidAreaType[] = [
        window.AvoidAreaType.TYPE_SYSTEM,
        window.AvoidAreaType.TYPE_CUTOUT,
        window.AvoidAreaType.TYPE_SYSTEM_GESTURE,
        window.AvoidAreaType.TYPE_KEYBOARD,
        window.AvoidAreaType.TYPE_NAVIGATION_INDICATOR,
        5 as window.AvoidAreaType,
      ];
      const throwingWindow = new StubAvoidAreaFloatWindow(new Map(), new Set(allSeededTypes));
      const host = new BridgeComponentHost(
        owner,
        (): window.Window => throwingWindow as object as window.Window,
      );
      const pending = host.beginPendingAttachment(
        "owner-rebind-throw",
        new StubNamedUIContext("sub_window_throw") as object as UIContext,
        new StubRootFrameNode() as object as FrameNode,
      );
      expect(host.activatePendingAttachment(pending)).assertTrue();

      expect(received.length >= 5).assertTrue();
      for (const expectedType of [
        window.AvoidAreaType.TYPE_SYSTEM,
        window.AvoidAreaType.TYPE_CUTOUT,
        window.AvoidAreaType.TYPE_SYSTEM_GESTURE,
        window.AvoidAreaType.TYPE_KEYBOARD,
        window.AvoidAreaType.TYPE_NAVIGATION_INDICATOR,
      ]) {
        const matches = received.filter(
          (ev): boolean => ev.windowId === 0 && ev.type === expectedType,
        );
        expect(matches.length).assertEqual(1);
        const area = matches[0].area as window.AvoidArea;
        expect(area.visible).assertFalse();
        expect(area.leftRect.width).assertEqual(0);
        expect(area.topRect.height).assertEqual(0);
        expect(area.rightRect.width).assertEqual(0);
        expect(area.bottomRect.height).assertEqual(0);
      }
      expect(cachedAvoidAreas.size).assertEqual(0);
      host.disposeAll();
    });

    it(
      "nestedSubWindowFallsBackToStageWhenPhoneReturnsUndefinedAndRejectsEmptyStageHandle",
      0,
      async () => {
        let returnEmptyHandle = false;
        const missingHandles: Array<window.Window> = [];
        const fallbackStage = new StubTrackedSubWindowStage((): Promise<window.Window> => {
          if (returnEmptyHandle) {
            return Promise.resolve(missingHandles[0]);
          }
          return Promise.resolve(new StubFloatWindow() as object as window.Window);
        });
        const stubHost = createStubSubWindowHost(
          new Set(),
          [],
          fallbackStage as object as window.WindowStage,
        );

        // Simulate HarmonyOS NEXT phone SceneBoard where Window.createSubWindowWithOptions on a
        // Float sub-window resolves to `undefined` without throwing.
        const phoneParentFloat = new StubNestedParentFloatWindow(
          (): Promise<window.Window> => Promise.resolve(missingHandles[0]),
        );
        stubHost.windows.set(501, {
          window: phoneParentFloat as object as window.Window,
          destroying: false,
        });

        const createdId = await stubHost.creator.createSubWindow({
          name: "phone_nested_popup",
          windowId: 502,
          parentWindowId: 501,
        });
        expect(createdId).assertEqual(502);
        expect(phoneParentFloat.createdChildren.length).assertEqual(1);
        expect(fallbackStage.createdChildren.length).assertEqual(1);
        expect(fallbackStage.createdChildren[0].name).assertEqual("phone_nested_popup");
        expect(stubHost.windows.has(502)).assertTrue();

        // If WindowStage itself returns an empty handle, reject cleanly before registering an entry.
        returnEmptyHandle = true;
        let emptyErr = "";
        try {
          await stubHost.creator.createSubWindow({
            name: "empty_stage_handle",
            windowId: 503,
          });
        } catch (err) {
          emptyErr = (err as Error).message;
        }
        expect(emptyErr).assertContain("empty Window handle");
        expect(stubHost.windows.has(503)).assertFalse();
      },
    );

    it("closeRequestInterceptorFailureDoesNotBlockSubsequentInterceptors", 0, () => {
      WindowManager.init({} as common.UIAbilityContext);
      const wm = WindowManager.getInstance();
      const stubWin = new StubFloatWindow() as object as window.Window;
      const observed: number[] = [];
      let secondReturns = true;

      const removeFirst = wm.registerCloseRequestInterceptor((): boolean => {
        throw new Error("simulated interceptor failure");
      });
      const removeNullProto = wm.registerCloseRequestInterceptor((): boolean => {
        throw new UnformattableError();
      });
      const removeSecond = wm.registerCloseRequestInterceptor(
        (windowId: number, targetWindow?: window.Window): boolean => {
          if (targetWindow === stubWin) {
            observed.push(windowId);
          }
          return secondReturns;
        },
      );
      try {
        expect(wm.requestWindowClose(0, stubWin)).assertTrue();
        expect(observed.join(",")).assertEqual("0");

        secondReturns = false;
        expect(wm.requestWindowClose(0, stubWin)).assertFalse();
        expect(observed.join(",")).assertEqual("0,0");
      } finally {
        removeFirst();
        removeNullProto();
        removeSecond();
      }
    });

    it("multiModuleCloseInterceptorScopesByModuleOwnedWindowIdStride", 0, async () => {
      WindowManager.init({} as common.UIAbilityContext);
      const wm = WindowManager.getInstance();
      const modules = ["close_scope_mod_a", "close_scope_mod_b"];
      const winA = new StubFloatWindow() as object as window.Window;
      const winB = new StubFloatWindow() as object as window.Window;
      const stageA = new StubSubWindowStage(Promise.resolve(winA)) as object as window.WindowStage;
      const moduleACalls: number[] = [];
      const moduleBCalls: number[] = [];
      const capturedContexts: BridgePluginContext[] = [];
      const removers: Array<() => void> = [];

      let nextIndex = 0;
      const factories = [
        new LazyPlugin(
          () =>
            new CloseScopeProbePlugin(
              wm,
              nextIndex++,
              capturedContexts,
              removers,
              moduleACalls,
              moduleBCalls,
            ),
        ),
      ];
      const sessionId = BridgeHostRegistry.prepare(
        modules,
        {} as common.UIAbilityContext,
        factories,
        "",
        (name: string): window.Window => (name === "win_a" ? winA : winB),
      );
      const baseA = BridgeHostRegistry.getWindowIdBase(sessionId, modules[0]);
      const baseB = BridgeHostRegistry.getWindowIdBase(sessionId, modules[1]);
      const idA = baseA + 1;
      const idB = baseB + 1;

      try {
        for (const mod of modules) {
          BridgeHostRegistry.configurePlugins(sessionId, mod, [
            asyncPluginDeclaration("test.close-scope", ["ui-context"]),
          ]);
          await BridgeHostRegistry.activateAbility(sessionId, mod, {
            kind: "ability-create",
            payload: new BridgeAbilityCreateLifecyclePayload(""),
          });
          await BridgeHostRegistry.setWindowStage(sessionId, mod, stageA);
        }
        await BridgeHostRegistry.attachComponent(
          sessionId,
          modules[0],
          "close-scope-owner-a",
          new StubNamedUIContext("win_a") as object as UIContext,
          new StubRootFrameNode() as object as FrameNode,
        );
        await BridgeHostRegistry.attachComponent(
          sessionId,
          modules[1],
          "close-scope-owner-b",
          new StubNamedUIContext("win_b") as object as UIContext,
          new StubRootFrameNode() as object as FrameNode,
        );

        expect(capturedContexts.length).assertEqual(2);
        expect(capturedContexts[0].ownsManagedWindowId?.(idA)).assertTrue();
        expect(capturedContexts[0].ownsManagedWindowId?.(idB)).assertFalse();
        expect(capturedContexts[1].ownsManagedWindowId?.(idB)).assertTrue();
        expect(capturedContexts[1].ownsManagedWindowId?.(idA)).assertFalse();

        // Requesting close for Module B's windowId must bypass Module A's interceptor
        // and be handled exclusively by Module B's interceptor.
        expect(wm.requestWindowClose(idB)).assertTrue();
        expect(moduleACalls.length).assertEqual(0);
        expect(moduleBCalls.join(",")).assertEqual(String(idB));

        // Requesting close for Module A's windowId is handled by Module A.
        expect(wm.requestWindowClose(idA)).assertTrue();
        expect(moduleACalls.join(",")).assertEqual(String(idA));
        expect(moduleBCalls.join(",")).assertEqual(String(idB));
      } finally {
        for (const remove of removers) {
          remove();
        }
        await BridgeHostRegistry.detachComponent(sessionId, modules[0], "close-scope-owner-a");
        await BridgeHostRegistry.detachComponent(sessionId, modules[1], "close-scope-owner-b");
        BridgeHostRegistry.beginClosing(sessionId);
        await BridgeHostRegistry.dispose(sessionId);
      }
    });

    it("readWindowRectSampleDeductsTitleBarAndPreservesOuterWhenUnreadable", 0, () => {
      const outer: window.Rect = { left: 100, top: 200, width: 800, height: 600 };
      const rawDrawable: window.Rect = { left: 0, top: 0, width: 800, height: 600 };
      const win = new StubGeometryFloatWindow(77, outer, rawDrawable) as object as window.Window;

      const noBar = readWindowRectSample(win, (): number => 0);
      expect(noBar.id).assertEqual(77);
      expect(noBar.snapshot !== undefined).assertTrue();
      expect(noBar.snapshot?.rect.width).assertEqual(800);
      expect(noBar.snapshot?.drawable?.top).assertEqual(0);
      expect(noBar.snapshot?.drawable?.height).assertEqual(600);

      const withBar = readWindowRectSample(win, (): number => 74);
      expect(withBar.snapshot?.rect.left).assertEqual(100);
      expect(withBar.snapshot?.rect.height).assertEqual(600);
      expect(withBar.snapshot?.drawable?.left).assertEqual(0);
      expect(withBar.snapshot?.drawable?.top).assertEqual(74);
      expect(withBar.snapshot?.drawable?.width).assertEqual(800);
      expect(withBar.snapshot?.drawable?.height).assertEqual(526);

      // Unreadable CSD height preserves outer rect while omitting drawable.
      const unreadable = readWindowRectSample(win, (): undefined => undefined);
      expect(unreadable.snapshot !== undefined).assertTrue();
      expect(unreadable.snapshot?.rect.width).assertEqual(800);
      expect(unreadable.snapshot?.rect.height).assertEqual(600);
      expect(unreadable.snapshot?.drawable).assertUndefined();

      // Out-of-range title bar height drops drawable without dropping outer rect.
      const invalidBar = readWindowRectSample(win, (): number => 600);
      expect(invalidBar.snapshot !== undefined).assertTrue();
      expect(invalidBar.snapshot?.drawable).assertUndefined();

      // Raw drawable extending outside outer rect (e.g., negative top that would look
      // in-bounds after adding title-bar height) must drop drawable before bar deduction.
      const negativeTopWin = new StubGeometryFloatWindow(78, outer, {
        left: 0,
        top: -10,
        width: 800,
        height: 610,
      }) as object as window.Window;
      let negativeTopBarCalls = 0;
      const negativeTopSample = readWindowRectSample(negativeTopWin, (): number => {
        negativeTopBarCalls += 1;
        return 76;
      });
      expect(negativeTopSample.snapshot !== undefined).assertTrue();
      expect(negativeTopSample.snapshot?.rect.width).assertEqual(800);
      expect(negativeTopSample.snapshot?.rect.height).assertEqual(600);
      expect(negativeTopSample.snapshot?.drawable).assertUndefined();
      expect(negativeTopBarCalls).assertEqual(0);

      // buildRectEventWrapFromSnapshot preserves client drawable on matching outer rect,
      // and drops it on outer mismatch or undefined drawable.
      const matchingWrap = buildRectEventWrapFromSnapshot(
        1,
        undefinedRectChangeReason(),
        outer,
        withBar.snapshot,
      );
      expect(matchingWrap.drawable?.top).assertEqual(74);
      expect(matchingWrap.drawable?.height).assertEqual(526);

      const omittedWrap = buildRectEventWrapFromSnapshot(
        1,
        undefinedRectChangeReason(),
        outer,
        unreadable.snapshot,
      );
      expect(omittedWrap.drawable).assertUndefined();

      const mismatchedWrap = buildRectEventWrapFromSnapshot(
        1,
        1 as window.RectChangeReason,
        { left: 100, top: 200, width: 900, height: 600 },
        withBar.snapshot,
      );
      expect(mismatchedWrap.drawable).assertUndefined();
    });

    it("notifyFloatTitleBarLayoutDeduplicatesAndRefreshesSubWindowComponentHost", 0, async () => {
      WindowManager.init({} as common.UIAbilityContext);
      const wm = WindowManager.getInstance();
      const floatWindowId = 9001;
      const uiCtx = new StubFloatTitleBarUIContext(
        "float_csd_test",
        windowTitleBarNodeId(floatWindowId),
        2,
      );
      const outer: window.Rect = { left: 40, top: 60, width: 800, height: 600 };
      const rawDrawable: window.Rect = { left: 0, top: 0, width: 800, height: 600 };
      const floatWin = new StubGeometryFloatWindow(
        9001,
        outer,
        rawDrawable,
        uiCtx as object as UIContext,
      );
      const winHandle = floatWin as object as window.Window;
      const stage = new StubSubWindowStage(
        Promise.resolve(winHandle),
      ) as object as window.WindowStage;

      const wmRectEvents: WindowRectEventWrap[] = [];
      const componentRectEvents: WindowRectEventWrap[] = [];
      const onWmRect = (ev: WindowRectEventWrap): void => {
        if (ev.windowId === floatWindowId) {
          wmRectEvents.push(ev);
        }
      };
      wm.registerRectChangeCallback(onWmRect);

      const compLifecycle: ApplicationLifecycle = {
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
          onWindowRectChange: (arg: object): void => {
            componentRectEvents.push(arg as WindowRectEventWrap);
          },
          onWindowFocusChange: (): void => {},
          onAvoidAreaChange: (): void => {},
          onNewWant: (): void => {},
        },
        keyboardEventCallback: {
          onKeyboardHeightChange: (): void => {},
        },
      };
      const compOwner = new StubComponentHostOwner(
        "float-csd-session",
        "float_csd_module",
        compLifecycle,
      );
      const compHost = new BridgeComponentHost(compOwner, (): window.Window => winHandle);

      try {
        await wm.createSubWindow(
          { name: "float_csd_test", windowId: floatWindowId, decorations: true },
          { ownerStage: stage },
        );

        // Before the live WindowTitleBar FrameNode mounts, the real default production sampler
        // preserves outer rect and omits drawable (never turning undefined into 0 or vp2px guess).
        expect(wmRectEvents.length).assertEqual(1);
        expect(wmRectEvents[0].rect.width).assertEqual(800);
        expect(wmRectEvents[0].rect.height).assertEqual(600);
        expect(wmRectEvents[0].drawable).assertUndefined();

        const unmountedSample = readWindowRectSample(winHandle);
        expect(unmountedSample.snapshot !== undefined).assertTrue();
        expect(unmountedSample.snapshot?.rect.width).assertEqual(800);
        expect(unmountedSample.snapshot?.drawable).assertUndefined();

        // Throwing getUIContext() on the real default production sampler must also preserve outer
        // and omit drawable (never substituting 0).
        floatWin.throwOnUiContext = true;
        const throwingSample = readWindowRectSample(winHandle);
        expect(throwingSample.snapshot !== undefined).assertTrue();
        expect(throwingSample.snapshot?.rect.height).assertEqual(600);
        expect(throwingSample.snapshot?.drawable).assertUndefined();
        floatWin.throwOnUiContext = false;

        // Bind a sub-window BridgeComponentHost to the same Float window.
        const pending = compHost.beginPendingAttachment(
          "float-csd-owner",
          uiCtx as object as UIContext,
          new StubRootFrameNode() as object as FrameNode,
        );
        expect(compHost.activatePendingAttachment(pending)).assertTrue();
        expect(componentRectEvents.length).assertEqual(1);
        expect(componentRectEvents[0].windowId).assertEqual(0);
        expect(componentRectEvents[0].drawable).assertUndefined();

        // Duplicate notification with unchanged unmounted geometry must not re-emit.
        wm.notifyFloatTitleBarLayout(floatWindowId);
        compHost.refreshWindowRectIfBound(winHandle);
        expect(wmRectEvents.length).assertEqual(1);
        expect(componentRectEvents.length).assertEqual(1);

        // FrameNode layout settles at 76px: real default production sampler deducts 76px and
        // emits updated client drawable once per observer.
        uiCtx.nodeMounted = true;
        uiCtx.measuredBarHeight = 76;
        const mountedSample = readWindowRectSample(winHandle);
        expect(mountedSample.snapshot?.drawable?.top).assertEqual(76);
        expect(mountedSample.snapshot?.drawable?.height).assertEqual(524);

        wm.notifyFloatTitleBarLayout(floatWindowId);
        compHost.refreshWindowRectIfBound(winHandle, mountedSample.snapshot);
        expect(wmRectEvents.length).assertEqual(2);
        expect(wmRectEvents[1].drawable?.top).assertEqual(76);
        expect(wmRectEvents[1].drawable?.height).assertEqual(524);
        expect(componentRectEvents.length).assertEqual(2);
        expect(componentRectEvents[1].drawable?.top).assertEqual(76);
        expect(componentRectEvents[1].drawable?.height).assertEqual(524);

        // Repeating layout notification at 76px is deduplicated.
        wm.notifyFloatTitleBarLayout(floatWindowId);
        compHost.refreshWindowRectIfBound(winHandle, mountedSample.snapshot);
        expect(wmRectEvents.length).assertEqual(2);
        expect(componentRectEvents.length).assertEqual(2);

        // Hiding decorations immediately yields bar=0 without waiting for unmount.
        wm.setDecorationsForWindow(winHandle, floatWindowId, false);
        compHost.refreshWindowRectIfBound(winHandle);
        expect(wmRectEvents.length).assertEqual(3);
        expect(wmRectEvents[2].drawable?.top).assertEqual(0);
        expect(wmRectEvents[2].drawable?.height).assertEqual(600);
        expect(componentRectEvents.length).assertEqual(3);
        expect(componentRectEvents[2].drawable?.top).assertEqual(0);
        expect(componentRectEvents[2].drawable?.height).assertEqual(600);

        // Subsequent title-bar unmount notification is deduplicated because bar=0 was already emitted.
        uiCtx.nodeMounted = false;
        wm.notifyFloatTitleBarLayout(floatWindowId);
        compHost.refreshWindowRectIfBound(winHandle);
        expect(wmRectEvents.length).assertEqual(3);
        expect(componentRectEvents.length).assertEqual(3);

        // Re-enabling decorations before WindowTitleBar mounts yields drawable=undefined with
        // unchanged outer rect; neither WindowManager nor BridgeComponentHost should emit a
        // spurious layout-refresh event or clobber lastRectSnapshot.
        wm.setDecorationsForWindow(winHandle, floatWindowId, true);
        compHost.refreshWindowRectIfBound(winHandle);
        expect(wmRectEvents.length).assertEqual(3);
        expect(componentRectEvents.length).assertEqual(3);

        // Once WindowTitleBar mounts and settles at 76px, both observers advance by 1.
        uiCtx.nodeMounted = true;
        uiCtx.measuredBarHeight = 76;
        wm.notifyFloatTitleBarLayout(floatWindowId);
        compHost.refreshWindowRectIfBound(winHandle);
        expect(wmRectEvents.length).assertEqual(4);
        expect(wmRectEvents[3].drawable?.top).assertEqual(76);
        expect(wmRectEvents[3].drawable?.height).assertEqual(524);
        expect(componentRectEvents.length).assertEqual(4);
        expect(componentRectEvents[3].drawable?.top).assertEqual(76);
        expect(componentRectEvents[3].drawable?.height).assertEqual(524);

        // With no rect listeners and no bound component in BridgeHostRegistry,
        // notifyFloatTitleBarLayout must skip getWindowProperties() altogether.
        wm.unregisterRectChangeCallback(onWmRect);
        const callsBefore = floatWin.getWindowPropertiesCalls;
        wm.notifyFloatTitleBarLayout(floatWindowId);
        expect(floatWin.getWindowPropertiesCalls).assertEqual(callsBefore);
      } finally {
        compHost.disposeAll();
        wm.unregisterRectChangeCallback(onWmRect);
        wm.removeWindow(floatWindowId, winHandle);
      }
    });

    it("reentrantNotifyFloatTitleBarLayoutDropsOuterStaleSnapshotForComponentHost", 0, async () => {
      WindowManager.init({} as common.UIAbilityContext);
      const wm = WindowManager.getInstance();
      const floatWindowId = 9002;
      const uiCtx = new StubFloatTitleBarUIContext(
        "float_reentrant_csd",
        windowTitleBarNodeId(floatWindowId),
        2,
      );
      const outer: window.Rect = { left: 20, top: 30, width: 800, height: 600 };
      const rawDrawable: window.Rect = { left: 0, top: 0, width: 800, height: 600 };
      const floatWin = new StubGeometryFloatWindow(
        9002,
        outer,
        rawDrawable,
        uiCtx as object as UIContext,
      );
      const winHandle = floatWin as object as window.Window;
      const stage = new StubSubWindowStage(
        Promise.resolve(winHandle),
      ) as object as window.WindowStage;

      const wmRectEvents: WindowRectEventWrap[] = [];
      const wmRectEvents2: WindowRectEventWrap[] = [];
      const observerEvents1: WindowRectEventWrap[] = [];
      const observerEvents2: WindowRectEventWrap[] = [];
      const componentRectEvents: WindowRectEventWrap[] = [];
      let triggeredNoopInManager = false;
      let triggeredNoopInObserver = false;
      let triggeredMutatingReentrant = false;

      const onWmRect = (ev: WindowRectEventWrap): void => {
        if (ev.windowId !== floatWindowId) {
          return;
        }
        wmRectEvents.push(ev);
        // Nested no-op refresh with identical 76px geometry must NOT suppress later listeners.
        if (!triggeredNoopInManager && ev.drawable?.top === 76) {
          triggeredNoopInManager = true;
          wm.notifyFloatTitleBarLayout(floatWindowId);
        }
      };
      const onWmRect2 = (ev: WindowRectEventWrap): void => {
        if (ev.windowId !== floatWindowId) {
          return;
        }
        wmRectEvents2.push(ev);
      };
      const makeObserverLifecycle = (
        sink: WindowRectEventWrap[],
        onRect?: (ev: WindowRectEventWrap) => void,
      ): ApplicationLifecycle => ({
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
          onWindowRectChange: (arg: object): void => {
            const ev = arg as WindowRectEventWrap;
            if (ev.windowId !== floatWindowId) {
              return;
            }
            sink.push(ev);
            onRect?.(ev);
          },
          onWindowFocusChange: (): void => {},
          onAvoidAreaChange: (): void => {},
          onNewWant: (): void => {},
        },
        keyboardEventCallback: {
          onKeyboardHeightChange: (): void => {},
        },
      });
      const observerLifecycles: ApplicationLifecycle[] = [
        makeObserverLifecycle(observerEvents1, (ev: WindowRectEventWrap): void => {
          // Second nested no-op when both manager and component already match 76px.
          if (!triggeredNoopInObserver && ev.drawable?.top === 76) {
            triggeredNoopInObserver = true;
            wm.notifyFloatTitleBarLayout(floatWindowId);
          }
          // Re-entrantly hide decorations inside the outer 88px notification across two lifecycles.
          if (!triggeredMutatingReentrant && ev.drawable?.top === 88) {
            triggeredMutatingReentrant = true;
            wm.setDecorationsForWindow(winHandle, floatWindowId, false);
          }
        }),
        makeObserverLifecycle(observerEvents2),
      ];
      const observerHost: WindowObserverHost = {
        getSessionId: (): string => "",
        ownsManagedWindow: (wid: number): boolean => wid === floatWindowId,
        isStageCurrent: (): boolean => true,
        forEachLifecycle: (handler: (lifecycle: ApplicationLifecycle) => void): void => {
          for (const lifecycle of observerLifecycles) {
            handler(lifecycle);
          }
        },
        collectMainWindowRecipients: (): ApplicationLifecycle[] => [],
        getFallbackMainWindow: (): window.Window | undefined => undefined,
        onWindowStageEvent: (): void => {},
        logCallbackError: (): void => {},
      };
      const observer = new WindowEventObserver(observerHost);
      wm.registerRectChangeCallback(onWmRect);
      observer.attachWindowManagerCallbacks(wm);
      wm.registerRectChangeCallback(onWmRect2);

      const moduleName = "float_reentrant_csd_mod";
      const sessionId = BridgeHostRegistry.prepare(
        [moduleName],
        {} as common.UIAbilityContext,
        [],
        "",
        (): window.Window => winHandle,
      );
      const compLifecycle: ApplicationLifecycle = {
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
          onWindowRectChange: (arg: object): void => {
            componentRectEvents.push(arg as WindowRectEventWrap);
          },
          onWindowFocusChange: (): void => {},
          onAvoidAreaChange: (): void => {},
          onNewWant: (): void => {},
        },
        keyboardEventCallback: {
          onKeyboardHeightChange: (): void => {},
        },
      };

      try {
        BridgeHostRegistry.configurePlugins(sessionId, moduleName, []);
        BridgeHostRegistry.attachApplicationLifecycle(sessionId, moduleName, compLifecycle);
        await BridgeHostRegistry.activateAbility(sessionId, moduleName, {
          kind: "ability-create",
          payload: new BridgeAbilityCreateLifecyclePayload(""),
        });
        await BridgeHostRegistry.setWindowStage(sessionId, moduleName, stage);
        await wm.createSubWindow(
          { name: "float_reentrant_csd", windowId: floatWindowId, decorations: true },
          { ownerStage: stage },
        );
        await BridgeHostRegistry.attachComponent(
          sessionId,
          moduleName,
          "reentrant-owner",
          uiCtx as object as UIContext,
          new StubRootFrameNode() as object as FrameNode,
        );

        // Baseline: both WindowManager and BridgeComponentHost received initial undefined drawable.
        expect(componentRectEvents.length).assertEqual(1);
        expect(componentRectEvents[0].drawable).assertUndefined();

        // (a) Nested no-op notifyFloatTitleBarLayout with identical 76px geometry must NOT bump
        //     rectLayoutRevision or suppress delivery to observerLifecycle2 / onWmRect2.
        uiCtx.nodeMounted = true;
        uiCtx.measuredBarHeight = 76;
        wm.notifyFloatTitleBarLayout(floatWindowId);

        expect(triggeredNoopInManager).assertTrue();
        expect(triggeredNoopInObserver).assertTrue();
        expect(wmRectEvents.length).assertEqual(2);
        expect(wmRectEvents[1].drawable?.top).assertEqual(76);
        expect(observerEvents1.length).assertEqual(2);
        expect(observerEvents1[1].drawable?.top).assertEqual(76);
        expect(observerEvents2.length).assertEqual(2);
        expect(observerEvents2[1].drawable?.top).assertEqual(76);
        expect(wmRectEvents2.length).assertEqual(2);
        expect(wmRectEvents2[1].drawable?.top).assertEqual(76);
        expect(componentRectEvents.length).assertEqual(2);
        expect(componentRectEvents[1].drawable?.top).assertEqual(76);

        // (b) Trigger outer layout notification (88px); observerLifecycle1 re-entrantly hides
        //     decorations (0px). The inner 0px refresh must win, and stale outer 88px MUST NOT
        //     be delivered to observerLifecycle2, onWmRect2, or BridgeComponentHost.
        uiCtx.measuredBarHeight = 88;
        const callsBefore = floatWin.getWindowPropertiesCalls;
        wm.notifyFloatTitleBarLayout(floatWindowId);

        // Two samples total (outer 88px + inner 0px), zero duplicate reads by BridgeComponentHost.
        expect(floatWin.getWindowPropertiesCalls - callsBefore).assertEqual(2);
        expect(triggeredMutatingReentrant).assertTrue();
        expect(wmRectEvents.length).assertEqual(4);
        expect(wmRectEvents[2].drawable?.top).assertEqual(88);
        expect(wmRectEvents[3].drawable?.top).assertEqual(0);
        expect(observerEvents1.length).assertEqual(4);
        expect(observerEvents1[2].drawable?.top).assertEqual(88);
        expect(observerEvents1[3].drawable?.top).assertEqual(0);
        // 2nd lifecycle behind WindowEventObserver must NOT receive stale outer 88px after 0px.
        expect(observerEvents2.length).assertEqual(3);
        expect(observerEvents2[2].drawable?.top).assertEqual(0);
        expect(observerEvents2[2].drawable?.height).assertEqual(600);
        // 2nd WindowManager rect observer must NOT receive stale outer 88px after 0px.
        expect(wmRectEvents2.length).assertEqual(3);
        expect(wmRectEvents2[2].drawable?.top).assertEqual(0);
        expect(wmRectEvents2[2].drawable?.height).assertEqual(600);
        expect(componentRectEvents.length).assertEqual(3);
        expect(componentRectEvents[2].drawable?.top).assertEqual(0);
        expect(componentRectEvents[2].drawable?.height).assertEqual(600);
      } finally {
        observer.detach();
        wm.unregisterRectChangeCallback(onWmRect);
        wm.unregisterRectChangeCallback(onWmRect2);
        await BridgeHostRegistry.detachComponent(sessionId, moduleName, "reentrant-owner");
        BridgeHostRegistry.beginClosing(sessionId);
        await BridgeHostRegistry.dispose(sessionId);
        wm.removeWindow(floatWindowId, winHandle);
      }
    });

    it("unmanagedComponentSubWindowUpdatesFocusAndInteractionAndClearsOnDetach", 0, async () => {
      WindowManager.init({} as common.UIAbilityContext);
      const wm = WindowManager.getInstance();

      const mainWin = new StubEventSubWindow() as object as window.Window;
      const mainStage = new StubMainWindowOnlyStage(mainWin) as object as window.WindowStage;
      const unmanagedSubStub = new StubEventSubWindow();
      const unmanagedSubWin = unmanagedSubStub as object as window.Window;
      const compLifecycle: ApplicationLifecycle = {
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
          onNewWant: (): void => {},
        },
        keyboardEventCallback: {
          onKeyboardHeightChange: (): void => {},
        },
      };
      const compOwner = new StubComponentHostOwner(
        "unmanaged-focus-session",
        "unmanaged_focus_module",
        compLifecycle,
      );
      const compHost = new BridgeComponentHost(compOwner, (): window.Window => unmanagedSubWin);

      wm.registerUIAbilityStage(0, mainStage, {} as common.UIAbilityContext, false, false);
      try {
        const pending = compHost.beginPendingAttachment(
          "unmanaged-focus-owner",
          new StubNamedUIContext("unmanaged_sub_win") as object as UIContext,
          new StubRootFrameNode() as object as FrameNode,
        );
        expect(compHost.activatePendingAttachment(pending)).assertTrue();

        // WINDOW_ACTIVE on the unmanaged component sub-window updates both interaction & focus.
        unmanagedSubStub.emitWindowEvent(window.WindowEventType.WINDOW_ACTIVE);
        expect(wm.getLastInteractedWindow()).assertEqual(unmanagedSubWin);
        expect(wm.getFocusedWindow()).assertEqual(unmanagedSubWin);
        expect(wm.getUserInteractedWindowId()).assertEqual(MAIN_WINDOW_ID);

        // Detaching the component clears the unmanaged sub-window from focus and interaction.
        compHost.disposeAll();
        expect(wm.getLastInteractedWindow() !== unmanagedSubWin).assertTrue();
        expect(wm.getFocusedWindow() !== unmanagedSubWin).assertTrue();
        expect(wm.getLastInteractedWindow()).assertEqual(mainWin);

        // With no main stage registered, detach clears focus & interaction to null.
        wm.unregisterUIAbilityStage(0, mainStage);
        const compHost2 = new BridgeComponentHost(compOwner, (): window.Window => unmanagedSubWin);
        const pending2 = compHost2.beginPendingAttachment(
          "unmanaged-focus-owner-2",
          new StubNamedUIContext("unmanaged_sub_win_2") as object as UIContext,
          new StubRootFrameNode() as object as FrameNode,
        );
        expect(compHost2.activatePendingAttachment(pending2)).assertTrue();
        unmanagedSubStub.emitWindowEvent(window.WindowEventType.WINDOW_ACTIVE);
        expect(wm.getLastInteractedWindow()).assertEqual(unmanagedSubWin);
        expect(wm.getFocusedWindow()).assertEqual(unmanagedSubWin);
        compHost2.disposeAll();
        expect(wm.getLastInteractedWindow()).assertEqual(null);
        expect(wm.getFocusedWindow()).assertEqual(null);

        // When two BridgeComponentHosts are bound to the same unmanaged sub-window,
        // detaching the first preserves interaction & focus, and detaching the second clears them.
        const sharedMod1 = "unmanaged_shared_sub_mod_1";
        const sharedMod2 = "unmanaged_shared_sub_mod_2";
        const sharedSessionId = BridgeHostRegistry.prepare(
          [sharedMod1, sharedMod2],
          {} as common.UIAbilityContext,
          [],
          "",
          (): window.Window => unmanagedSubWin,
        );
        try {
          BridgeHostRegistry.configurePlugins(sharedSessionId, sharedMod1, []);
          BridgeHostRegistry.configurePlugins(sharedSessionId, sharedMod2, []);
          BridgeHostRegistry.attachApplicationLifecycle(sharedSessionId, sharedMod1, compLifecycle);
          BridgeHostRegistry.attachApplicationLifecycle(sharedSessionId, sharedMod2, compLifecycle);
          await BridgeHostRegistry.activateAbility(sharedSessionId, sharedMod1, {
            kind: "ability-create",
            payload: new BridgeAbilityCreateLifecyclePayload(""),
          });
          await BridgeHostRegistry.activateAbility(sharedSessionId, sharedMod2, {
            kind: "ability-create",
            payload: new BridgeAbilityCreateLifecyclePayload(""),
          });
          await BridgeHostRegistry.setWindowStage(sharedSessionId, sharedMod1, mainStage);
          await BridgeHostRegistry.setWindowStage(sharedSessionId, sharedMod2, mainStage);
          await BridgeHostRegistry.attachComponent(
            sharedSessionId,
            sharedMod1,
            "shared-owner-1",
            new StubNamedUIContext("unmanaged_shared_sub") as object as UIContext,
            new StubRootFrameNode() as object as FrameNode,
          );
          await BridgeHostRegistry.attachComponent(
            sharedSessionId,
            sharedMod2,
            "shared-owner-2",
            new StubNamedUIContext("unmanaged_shared_sub") as object as UIContext,
            new StubRootFrameNode() as object as FrameNode,
          );
          expect(BridgeHostRegistry.hasComponentBoundToWindow(unmanagedSubWin)).assertTrue();

          unmanagedSubStub.emitWindowEvent(window.WindowEventType.WINDOW_ACTIVE);
          expect(wm.getLastInteractedWindow()).assertEqual(unmanagedSubWin);
          expect(wm.getFocusedWindow()).assertEqual(unmanagedSubWin);

          // Detaching the first component leaves the second bound -> interaction & focus preserved.
          await BridgeHostRegistry.detachComponent(sharedSessionId, sharedMod1, "shared-owner-1");
          expect(BridgeHostRegistry.hasComponentBoundToWindow(unmanagedSubWin)).assertTrue();
          expect(wm.getLastInteractedWindow()).assertEqual(unmanagedSubWin);
          expect(wm.getFocusedWindow()).assertEqual(unmanagedSubWin);

          // Detaching the second component leaves none bound -> interaction & focus cleared.
          await BridgeHostRegistry.detachComponent(sharedSessionId, sharedMod2, "shared-owner-2");
          expect(BridgeHostRegistry.hasComponentBoundToWindow(unmanagedSubWin)).assertFalse();
          expect(wm.getLastInteractedWindow()).assertEqual(null);
          expect(wm.getFocusedWindow()).assertEqual(null);
        } finally {
          BridgeHostRegistry.beginClosing(sharedSessionId);
          await BridgeHostRegistry.dispose(sharedSessionId);
        }
      } finally {
        compHost.disposeAll();
        wm.resetUserInteractionTracking();
        wm.unregisterUIAbilityStage(0, mainStage);
      }
    });

    it("abilityStageRegistryPromotesSurvivorAndReselectsOnPrimaryDestroy", 0, async () => {
      const registry = new AbilityStageRegistry();
      const ctx0 = {} as common.UIAbilityContext;
      const ctx1 = {} as common.UIAbilityContext;
      const ctx2 = {} as common.UIAbilityContext;
      const stage0 = new StubMainWindowOnlyStage(
        new StubEventSubWindow() as object as window.Window,
      ) as object as window.WindowStage;
      const stage1 = new StubMainWindowOnlyStage(
        new StubEventSubWindow() as object as window.Window,
      ) as object as window.WindowStage;
      const stage2 = new StubMainWindowOnlyStage(
        new StubEventSubWindow() as object as window.Window,
      ) as object as window.WindowStage;
      const cancelStage = (_stage: window.WindowStage): void => {};
      const cancelUnowned = (): void => {};
      registry.registerStage(0, stage0, ctx0);
      registry.registerStage(1, stage1, ctx1);
      registry.registerStage(2, stage2, ctx2);
      expect(registry.getPrimaryWindowId()).assertEqual(0);
      expect(registry.getPrimaryStage() === stage0).assertTrue();
      expect(registry.getPrimaryContext() === ctx0).assertTrue();
      expect(registry.getLiveStageIds().join(",")).assertEqual("0,1,2");

      // Unregistering a non-primary stage keeps the primary pointer unchanged.
      const removedTwo = registry.unregisterStage(2, stage2, cancelStage, cancelUnowned);
      expect(removedTwo.removed).assertTrue();
      expect(removedTwo.promotedWindowId === undefined).assertTrue();
      expect(registry.getPrimaryWindowId()).assertEqual(0);

      // Re-register 2, focus it, then destroy the main (0) stage: focused survivor wins.
      registry.registerStage(2, stage2, ctx2);
      registry.noteStageFocus(2);
      expect(registry.selectSurvivorWindowId()).assertEqual(2);
      expect(registry.selectSurvivorWindowId(2)).assertEqual(0);
      const removedZero = registry.unregisterStage(0, stage0, cancelStage, cancelUnowned);
      expect(removedZero.removed).assertTrue();
      expect(removedZero.promotedWindowId).assertEqual(2);
      expect(removedZero.promotedContext === ctx2).assertTrue();
      expect(registry.getPrimaryWindowId()).assertEqual(2);
      expect(registry.getPrimaryStage() === stage2).assertTrue();
      expect(registry.getPrimaryContext() === ctx2).assertTrue();
      expect(registry.hasStage(0)).assertFalse();

      // Destroying the promoted primary reselects the smallest live survivor.
      const removedPromoted = registry.unregisterStage(2, stage2, cancelStage, cancelUnowned);
      expect(removedPromoted.promotedWindowId).assertEqual(1);
      expect(removedPromoted.promotedContext === ctx1).assertTrue();
      expect(registry.getPrimaryWindowId()).assertEqual(1);

      // Last stage gone: primary becomes invalid and accessors return undefined.
      const removedLast = registry.unregisterStage(1, stage1, cancelStage, cancelUnowned);
      expect(removedLast.removed).assertTrue();
      expect(removedLast.promotedWindowId === undefined).assertTrue();
      expect(registry.getPrimaryWindowId()).assertEqual(-1);
      expect(registry.getPrimaryStage() === undefined).assertTrue();
      expect(registry.getPrimaryContext() === undefined).assertTrue();
      expect(registry.getPrimaryWindow() === undefined).assertTrue();
      expect(registry.hasLiveStages()).assertFalse();
    });

    it("windowManagerPrimaryAccessorsAndContextFollowPrimary", 0, async () => {
      WindowManager.init({} as common.UIAbilityContext);
      const wm = WindowManager.getInstance();
      const win0 = new StubEventSubWindow() as object as window.Window;
      const win1 = new StubEventSubWindow() as object as window.Window;
      const stage0 = new StubMainWindowOnlyStage(win0) as object as window.WindowStage;
      const stage1 = new StubMainWindowOnlyStage(win1) as object as window.WindowStage;
      const ctx0 = {} as common.UIAbilityContext;
      const ctx1 = {} as common.UIAbilityContext;
      wm.registerUIAbilityStage(0, stage0, ctx0, false, false);
      wm.registerUIAbilityStage(1, stage1, ctx1, false, false);
      try {
        expect(wm.getPrimaryWindowId()).assertEqual(0);
        expect(wm.getPrimaryStage() === stage0).assertTrue();
        expect(wm.getPrimaryContext() === ctx0).assertTrue();
        expect(wm.getContext() === ctx0).assertTrue();
        expect(wm.getPrimaryWindow() === win0).assertTrue();
        expect(wm.getAbilityContext(0) === ctx0).assertTrue();
        expect(wm.hasLiveUIAbilityWindows()).assertTrue();
        expect(wm.hasLiveUIAbilityWindowsExcluding(0)).assertTrue();
        expect(wm.hasLiveUIAbilityWindowsExcluding(1)).assertTrue();
        expect(wm.hasAnyUIAbilityStage()).assertTrue();

        expect(wm.promotePrimaryStage(99)).assertFalse();
        expect(wm.promotePrimaryStage(-1)).assertFalse();
        expect(wm.promotePrimaryStage(1)).assertTrue();
        expect(wm.getPrimaryWindowId()).assertEqual(1);
        expect(wm.getPrimaryStage() === stage1).assertTrue();
        expect(wm.getPrimaryContext() === ctx1).assertTrue();
        expect(wm.getContext() === ctx1).assertTrue();
        expect(wm.getPrimaryWindow() === win1).assertTrue();

        // Unregistering the main stage promotes the surviving stage and rebinds the context.
        wm.unregisterUIAbilityStage(0, stage0);
        expect(wm.getPrimaryWindowId()).assertEqual(1);
        expect(wm.getPrimaryContext() === ctx1).assertTrue();
        expect(wm.getContext() === ctx1).assertTrue();
        expect(wm.getPrimaryWindow() === win1).assertTrue();
        expect(wm.hasAnyUIAbilityStage()).assertTrue();
        expect(wm.hasLiveUIAbilityWindowsExcluding(1)).assertFalse();
        // Stage 0 no longer exists: getAbilityContext(0) falls back to the primary context.
        expect(wm.getAbilityContext(0) === ctx1).assertTrue();

        // Re-registering the main stage restores it as primary.
        const ctx0b = {} as common.UIAbilityContext;
        wm.registerUIAbilityStage(0, stage0, ctx0b, false, false);
        expect(wm.getPrimaryWindowId()).assertEqual(0);
        expect(wm.getPrimaryContext() === ctx0b).assertTrue();
        expect(wm.getContext() === ctx0b).assertTrue();
      } finally {
        wm.unregisterUIAbilityStage(0, stage0);
        wm.unregisterUIAbilityStage(1, stage1);
      }
    });

    it("handoffPreservesBridgeSessionAndRebindsPrimary", 0, async () => {
      lifecycleOrderProbe = [];
      const moduleName = "handoff_session_module";
      const sessionId = BridgeHostRegistry.prepare([moduleName], {} as common.UIAbilityContext, [
        new LazyPlugin(() => new LifecycleOrderProbePlugin()),
      ]);
      try {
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
          new StubNamedUIContext("handoff") as object as UIContext,
          new StubRootFrameNode() as object as FrameNode,
        );
        lifecycleOrderProbe = [];

        // Main stage teardown during handoff clears stage/context but keeps the session alive.
        await BridgeHostRegistry.clearWindowStage(sessionId, moduleName);
        expect(lifecycleOrderProbe.join(",")).assertEqual(
          "ui-context-destroy,window-stage-destroy",
        );
        expect(BridgeHostRegistry.isSessionActive(sessionId)).assertTrue();
        expect(BridgeHostRegistry.getPrimaryWindowId(sessionId)).assertEqual(0);
        expect(BridgeHostRegistry.findActiveSessionId()).assertEqual(sessionId);
        expect(BridgeHostRegistry.getSessionModuleNames(sessionId).join(",")).assertEqual(
          moduleName,
        );

        const survivorContext = {} as common.UIAbilityContext;
        const survivorStage = {} as window.WindowStage;
        // rebindPrimary only proceeds while the promoted window id is still the current primary.
        WindowManager.init({} as common.UIAbilityContext);
        const wm = WindowManager.getInstance();
        wm.registerUIAbilityStage(7, survivorStage, survivorContext, false, false);
        try {
          await BridgeHostRegistry.rebindPrimary(sessionId, 7, survivorContext, survivorStage);
          expect(BridgeHostRegistry.getPrimaryWindowId(sessionId)).assertEqual(7);
          expect(BridgeHostRegistry.isSessionActive(sessionId)).assertTrue();
          expect(BridgeHostRegistry.findActiveSessionId()).assertEqual(sessionId);
          expect(lifecycleOrderProbe.join(",")).assertEqual(
            "ui-context-destroy,window-stage-destroy,window-stage-create,ui-context-ready",
          );
        } finally {
          wm.unregisterUIAbilityStage(7, survivorStage);
        }
      } finally {
        BridgeHostRegistry.beginClosing(sessionId);
        await BridgeHostRegistry.dispose(sessionId);
      }
      expect(BridgeHostRegistry.isSessionActive(sessionId)).assertFalse();
      expect(BridgeHostRegistry.getPrimaryWindowId(sessionId)).assertEqual(-1);
      expect(BridgeHostRegistry.findActiveSessionId() !== sessionId).assertTrue();
    });

    it("destroyWindowOfPromotedPrimaryPropagatesPromotion", 0, async () => {
      const moduleName = "destroy_promoted_primary_module";
      const sessionId = BridgeHostRegistry.prepare([moduleName], {} as common.UIAbilityContext, [
        new LazyPlugin(() => new LifecycleOrderProbePlugin()),
      ]);
      WindowManager.init({} as common.UIAbilityContext);
      const wm = WindowManager.getInstance();
      const order: string[] = [];
      const ctx7 = new StubTerminateAbilityContext("7", order) as object as common.UIAbilityContext;
      const ctx8 = {} as common.UIAbilityContext;
      const stage7 = new StubMainWindowOnlyStage(
        new StubEventSubWindow() as object as window.Window,
      ) as object as window.WindowStage;
      const stage8 = new StubMainWindowOnlyStage(
        new StubEventSubWindow() as object as window.Window,
      ) as object as window.WindowStage;
      wm.registerUIAbilityStage(7, stage7, ctx7, false, false);
      wm.registerUIAbilityStage(8, stage8, ctx8, false, false);
      try {
        BridgeHostRegistry.configurePlugins(sessionId, moduleName, [
          asyncPluginDeclaration("test.lifecycle-order-probe", ["ui-context"]),
        ]);
        await BridgeHostRegistry.activateAbility(sessionId, moduleName, {
          kind: "ability-create",
          payload: new BridgeAbilityCreateLifecyclePayload(""),
        });
        await BridgeHostRegistry.setWindowStage(sessionId, moduleName, stage7);
        await BridgeHostRegistry.attachComponent(
          sessionId,
          moduleName,
          "owner-destroy",
          new StubNamedUIContext("destroy") as object as UIContext,
          new StubRootFrameNode() as object as FrameNode,
        );
        await BridgeHostRegistry.rebindPrimary(sessionId, 7, ctx7, stage7);
        expect(BridgeHostRegistry.getPrimaryWindowId(sessionId)).assertEqual(7);
        // destroyWindow unregisters the promoted primary before the system delivers
        // onWindowStageDestroy; the cleanup path must still propagate the promotion to stage 8.
        await wm.destroyWindow(7);
        await waitUntil(
          (): boolean => BridgeHostRegistry.getPrimaryWindowId(sessionId) === 8,
          1000,
        );
        expect(BridgeHostRegistry.getPrimaryWindowId(sessionId)).assertEqual(8);
        expect(wm.getPrimaryWindowId()).assertEqual(8);
        expect(wm.hasAnyUIAbilityStage()).assertTrue();
        expect(wm.getPrimaryContext() === ctx8).assertTrue();
      } finally {
        wm.unregisterUIAbilityStage(7, stage7);
        wm.unregisterUIAbilityStage(8, stage8);
        BridgeHostRegistry.beginClosing(sessionId);
        await BridgeHostRegistry.dispose(sessionId);
      }
    });

    it("rebindPrimaryRestoresReadinessAndLateDetachIsNoOp", 0, async () => {
      const probe = new PrimaryContextProbePlugin();
      const ctx0 = {} as common.UIAbilityContext;
      const ctx1 = {} as common.UIAbilityContext;
      const stage0 = new StubMainWindowOnlyStage(
        new StubEventSubWindow() as object as window.Window,
      ) as object as window.WindowStage;
      const stage1 = new StubMainWindowOnlyStage(
        new StubEventSubWindow() as object as window.Window,
      ) as object as window.WindowStage;
      const rustLifecycle: string[] = [];
      const host = new BridgeSessionHost(
        "direct-rebind-session",
        "direct_rebind_module",
        ctx0,
        [new LazyPlugin(() => probe)],
        (
          _pluginId: string,
          _event: string,
          _requestTypeName: string,
          _responseTypeName: string,
          _value: ESObject,
        ): ESObject[] => [],
        "",
        0,
      );
      host.configurePlugins([asyncPluginDeclaration("test.primary-context-probe", ["ui-context"])]);
      host.attachEventSink(undefined, (kind: string): void => {
        rustLifecycle.push(kind);
      });
      await host.activateAbility({
        kind: "ability-create",
        payload: new BridgeAbilityCreateLifecyclePayload(""),
      });
      await host.setWindowStage(stage0);
      await host.attachComponent(
        "owner-a",
        new StubNamedUIContext("direct") as object as UIContext,
        new StubRootFrameNode() as object as FrameNode,
      );
      expect(host.isAbilityLifecycleReady()).assertTrue();
      expect(host.isWindowStageLifecycleReady()).assertTrue();
      expect(host.isUiContextLifecycleReady()).assertTrue();
      expect(host.abilityContext === ctx0).assertTrue();
      expect(probe.readyContexts.length).assertEqual(1);
      expect(probe.readyContexts[0].abilityContext === ctx0).assertTrue();
      expect(probe.readyContexts[0].getWindowStage() === stage0).assertTrue();
      expect(rustLifecycle.join(",")).assertEqual("ui-context-ready");

      // Stage loss invalidates readiness; the Ability readiness stays intact.
      host.invalidateWindowStage();
      expect(host.isAbilityLifecycleReady()).assertTrue();
      expect(host.isWindowStageReady()).assertFalse();
      expect(host.isWindowStageLifecycleReady()).assertFalse();
      expect(host.isUiContextReady()).assertFalse();
      expect(host.isUiContextLifecycleReady()).assertFalse();

      // Rebinding the primary restores readiness and rebinds the dynamic context/stage.
      // The promoted window id must be the current primary for the queued rebind to proceed.
      WindowManager.init({} as common.UIAbilityContext);
      const wm = WindowManager.getInstance();
      wm.registerUIAbilityStage(5, stage1, ctx1, false, false);
      try {
        await host.rebindPrimary(5, ctx1, stage1);
        expect(host.isWindowStageReady()).assertTrue();
        expect(host.isWindowStageLifecycleReady()).assertTrue();
        expect(host.isUiContextReady()).assertTrue();
        expect(host.isUiContextLifecycleReady()).assertTrue();
        expect(host.abilityContext === ctx1).assertTrue();
        expect(host.getPrimaryAbilityContext() === ctx1).assertTrue();
        expect(host.getWindowStageForPlugin("test.primary-context-probe") === stage1).assertTrue();
        expect(probe.readyContexts.length).assertEqual(2);
        expect(probe.readyContexts[1].abilityContext === ctx1).assertTrue();
        expect(probe.readyContexts[1].getWindowStage() === stage1).assertTrue();
        // Rebind does not re-notify Rust lifecycle; readiness is promoted via
        // on_primary_stage_promoted from NativeAbility.handoffSession.
        expect(rustLifecycle.join(",")).assertEqual("ui-context-ready");

        // A late detach of the invalidated main component is a no-op after rebind.
        await host.detachComponent("owner-a");
        expect(host.isUiContextReady()).assertTrue();
        expect(host.isUiContextLifecycleReady()).assertTrue();
        expect(rustLifecycle.join(",")).assertEqual("ui-context-ready");
      } finally {
        wm.unregisterUIAbilityStage(5, stage1);
      }

      host.beginClosing();
      await host.dispose();
      expect(host.isDisposed()).assertTrue();
      expect(host.isLive()).assertFalse();
    });

    it("detachComponentSkipsRustUiContextDestroyWhileIndependentWindowSurvives", 0, async () => {
      lifecycleOrderProbe = [];
      WindowManager.init({} as common.UIAbilityContext);
      const wm = WindowManager.getInstance();
      const stage0 = new StubMainWindowOnlyStage(
        new StubEventSubWindow() as object as window.Window,
      ) as object as window.WindowStage;
      const stage1 = new StubMainWindowOnlyStage(
        new StubEventSubWindow() as object as window.Window,
      ) as object as window.WindowStage;
      const ctx0 = {} as common.UIAbilityContext;
      const ctx1 = {} as common.UIAbilityContext;
      wm.registerUIAbilityStage(0, stage0, ctx0, false, false);
      wm.registerUIAbilityStage(1, stage1, ctx1, false, false);
      const rustLifecycle: string[] = [];
      const host = new BridgeSessionHost(
        "detach-handoff-session",
        "detach_handoff_module",
        ctx0,
        [new LazyPlugin(() => new LifecycleOrderProbePlugin())],
        (
          _pluginId: string,
          _event: string,
          _requestTypeName: string,
          _responseTypeName: string,
          _value: ESObject,
        ): ESObject[] => [],
        "",
        0,
      );
      host.configurePlugins([asyncPluginDeclaration("test.lifecycle-order-probe", ["ui-context"])]);
      host.attachEventSink(undefined, (kind: string): void => {
        rustLifecycle.push(kind);
      });
      try {
        await host.activateAbility({
          kind: "ability-create",
          payload: new BridgeAbilityCreateLifecyclePayload(""),
        });
        await host.setWindowStage(stage0);
        await host.attachComponent(
          "owner-a",
          new StubNamedUIContext("detach-handoff") as object as UIContext,
          new StubRootFrameNode() as object as FrameNode,
        );
        lifecycleOrderProbe = [];
        // ArkUI recycles the main page before onWindowStageDestroy while an independent
        // UIAbility window is still alive: ArkTS plugins still see ui-context-destroy, but
        // Rust must keep its attached controller state for the surviving windows.
        await host.detachComponent("owner-a");
        expect(lifecycleOrderProbe.join(",")).assertEqual("ui-context-destroy");
        expect(rustLifecycle.join(",")).assertEqual("ui-context-ready");

        // Without any surviving independent window the Rust teardown notification still fires.
        wm.unregisterUIAbilityStage(1, stage1);
        await host.setWindowStage(stage0);
        await host.attachComponent(
          "owner-b",
          new StubNamedUIContext("detach-final") as object as UIContext,
          new StubRootFrameNode() as object as FrameNode,
        );
        await host.detachComponent("owner-b");
        expect(rustLifecycle.join(",")).assertEqual(
          "ui-context-ready,ui-context-ready,ui-context-destroy",
        );
      } finally {
        wm.unregisterUIAbilityStage(0, stage0);
        wm.unregisterUIAbilityStage(1, stage1);
        host.beginClosing();
        await host.dispose();
      }
    });

    it("sessionTeardownFinalizesOnceAndIsIdempotent", 0, async () => {
      lifecycleOrderProbe = [];
      const moduleName = "teardown_finalize_module";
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
        new StubNamedUIContext("teardown") as object as UIContext,
        new StubRootFrameNode() as object as FrameNode,
      );
      let destroyCalls = 0;
      const lifecycle = createCursorProbeLifecycle((): void => {});
      lifecycle.windowStageEventCallback.onAbilityDestroy = (): void => {
        destroyCalls += 1;
      };
      ProcessInitializer.rememberLifecycle(moduleName, lifecycle, {} as common.UIAbilityContext);
      BridgeHostRegistry.resetProcessExitingForTest();
      try {
        expect(BridgeHostRegistry.isProcessExiting()).assertFalse();
        await Promise.all([
          SessionTeardown.finalize(sessionId),
          SessionTeardown.finalize(sessionId),
        ]);
        await SessionTeardown.finalize(sessionId);
        expect(destroyCalls).assertEqual(1);
        expect(
          lifecycleOrderProbe.filter((kind: string): boolean => kind === "ability-destroy").length,
        ).assertEqual(1);
        expect(BridgeHostRegistry.isSessionActive(sessionId)).assertFalse();
        expect(ProcessInitializer.getLifecycles().has(moduleName)).assertFalse();
        // Final teardown latches process exit so later duplicate launches terminate themselves.
        expect(BridgeHostRegistry.isProcessExiting()).assertTrue();
      } finally {
        BridgeHostRegistry.resetProcessExitingForTest();
        ProcessInitializer.forgetLifecycle(moduleName, lifecycle);
        BridgeHostRegistry.beginClosing(sessionId);
        await BridgeHostRegistry.dispose(sessionId);
      }
    });

    it("sessionTeardownMaybeFinalizeRunsOnlyWhenNoStageRemains", 0, async () => {
      WindowManager.init({} as common.UIAbilityContext);
      const wm = WindowManager.getInstance();
      const moduleName = "teardown_maybe_module";
      const sessionId = BridgeHostRegistry.prepare([moduleName], {} as common.UIAbilityContext, []);
      BridgeHostRegistry.configurePlugins(sessionId, moduleName, []);
      await BridgeHostRegistry.activateAbility(sessionId, moduleName, {
        kind: "ability-create",
        payload: new BridgeAbilityCreateLifecyclePayload(""),
      });
      let destroyCalls = 0;
      const lifecycle = createCursorProbeLifecycle((): void => {});
      lifecycle.windowStageEventCallback.onAbilityDestroy = (): void => {
        destroyCalls += 1;
      };
      ProcessInitializer.rememberLifecycle(moduleName, lifecycle, {} as common.UIAbilityContext);

      const liveStage = new StubMainWindowOnlyStage(
        new StubEventSubWindow() as object as window.Window,
      ) as object as window.WindowStage;
      wm.registerUIAbilityStage(9, liveStage, {} as common.UIAbilityContext, false, false);
      BridgeHostRegistry.resetProcessExitingForTest();
      try {
        // A live UIAbility stage keeps the session alive; maybeFinalize must be a no-op.
        SessionTeardown.maybeFinalize();
        await flushMicrotasks();
        expect(BridgeHostRegistry.isSessionActive(sessionId)).assertTrue();
        expect(destroyCalls).assertEqual(0);
        expect(BridgeHostRegistry.isProcessExiting()).assertFalse();
      } finally {
        wm.unregisterUIAbilityStage(9, liveStage);
      }

      try {
        SessionTeardown.maybeFinalize();
        await waitUntil(
          (): boolean =>
            !BridgeHostRegistry.isSessionActive(sessionId) &&
            BridgeHostRegistry.getPrimaryWindowId(sessionId) === -1,
          2000,
        );
        expect(destroyCalls).assertEqual(1);
        expect(BridgeHostRegistry.isSessionActive(sessionId)).assertFalse();
        expect(ProcessInitializer.getLifecycles().has(moduleName)).assertFalse();
        expect(BridgeHostRegistry.isProcessExiting()).assertTrue();
      } finally {
        BridgeHostRegistry.resetProcessExitingForTest();
        ProcessInitializer.forgetLifecycle(moduleName, lifecycle);
        BridgeHostRegistry.beginClosing(sessionId);
        await BridgeHostRegistry.dispose(sessionId);
      }
    });

    it("terminateAllAbilityWindowsOrdersNonPrimaryFirst", 0, async () => {
      WindowManager.init({} as common.UIAbilityContext);
      const wm = WindowManager.getInstance();
      const order: string[] = [];
      const ctx0 = new StubTerminateAbilityContext("0", order);
      const ctx1 = new StubTerminateAbilityContext("1", order);
      const ctx2 = new StubTerminateAbilityContext("2", order);
      const stage0 = new StubMainWindowOnlyStage(
        new StubEventSubWindow() as object as window.Window,
      ) as object as window.WindowStage;
      const stage1 = new StubMainWindowOnlyStage(
        new StubEventSubWindow() as object as window.Window,
      ) as object as window.WindowStage;
      const stage2 = new StubMainWindowOnlyStage(
        new StubEventSubWindow() as object as window.Window,
      ) as object as window.WindowStage;
      wm.registerUIAbilityStage(0, stage0, ctx0 as object as common.UIAbilityContext, false, false);
      wm.registerUIAbilityStage(1, stage1, ctx1 as object as common.UIAbilityContext, false, false);
      wm.registerUIAbilityStage(2, stage2, ctx2 as object as common.UIAbilityContext, false, false);
      try {
        expect(wm.getPrimaryWindowId()).assertEqual(0);
        BridgeHostRegistry.resetProcessExitingForTest();
        await wm.terminateAllAbilityWindows();
        expect(order.join(",")).assertEqual("1,2,0");
        expect(ctx0.calls).assertEqual(1);
        expect(ctx1.calls).assertEqual(1);
        expect(ctx2.calls).assertEqual(1);
        expect(wm.hasAnyUIAbilityStage()).assertFalse();
        expect(BridgeHostRegistry.isProcessExiting()).assertTrue();
      } finally {
        BridgeHostRegistry.resetProcessExitingForTest();
        wm.unregisterUIAbilityStage(0, stage0);
        wm.unregisterUIAbilityStage(1, stage1);
        wm.unregisterUIAbilityStage(2, stage2);
      }
    });

    it("closeAbilitySharesTerminationGuardWithTerminateAll", 0, async () => {
      BridgeHostRegistry.resetProcessExitingForTest();
      WindowManager.init({} as common.UIAbilityContext);
      const wm = WindowManager.getInstance();
      const order: string[] = [];
      const ctx0 = new StubTerminateAbilityContext("0", order);
      const ctx1 = new StubTerminateAbilityContext("1", order);
      const stage0 = new StubMainWindowOnlyStage(
        new StubEventSubWindow() as object as window.Window,
      ) as object as window.WindowStage;
      const stage1 = new StubMainWindowOnlyStage(
        new StubEventSubWindow() as object as window.Window,
      ) as object as window.WindowStage;
      wm.registerUIAbilityStage(0, stage0, ctx0 as object as common.UIAbilityContext, false, false);
      wm.registerUIAbilityStage(1, stage1, ctx1 as object as common.UIAbilityContext, false, false);
      try {
        expect(wm.closeAbility(1)).assertTrue();
        // A duplicate close request for an already-terminating stage is accepted without re-sending.
        expect(wm.closeAbility(1)).assertTrue();
        await wm.terminateAllAbilityWindows();
        await waitUntil((): boolean => ctx1.calls === 1, 1000);
        expect(ctx1.calls).assertEqual(1);
        expect(ctx0.calls).assertEqual(1);
        expect(order.filter((id: string): boolean => id === "1").length).assertEqual(1);
        expect(order.filter((id: string): boolean => id === "0").length).assertEqual(1);
        // Stage 1 was already claimed by closeAbility, so terminateAll skipped it.
        expect(wm.hasAnyUIAbilityStage()).assertTrue();
      } finally {
        BridgeHostRegistry.resetProcessExitingForTest();
        wm.unregisterUIAbilityStage(0, stage0);
        wm.unregisterUIAbilityStage(1, stage1);
      }
    });

    it("terminateAllAbilityWindowsFinalizesSessionWhenNonPrimaryTerminateFails", 0, async () => {
      WindowManager.init({} as common.UIAbilityContext);
      const wm = WindowManager.getInstance();
      const order: string[] = [];
      const ctx0 = new StubTerminateAbilityContext("0", order);
      const ctx1 = new StubTerminateAbilityContext("1", order, false, "terminate denied");
      const stage0 = new StubMainWindowOnlyStage(
        new StubEventSubWindow() as object as window.Window,
      ) as object as window.WindowStage;
      const stage1 = new StubMainWindowOnlyStage(
        new StubEventSubWindow() as object as window.Window,
      ) as object as window.WindowStage;
      const moduleName = "terminate_all_fail_module";
      const sessionId = BridgeHostRegistry.prepare([moduleName], {} as common.UIAbilityContext, []);
      BridgeHostRegistry.configurePlugins(sessionId, moduleName, []);
      await BridgeHostRegistry.activateAbility(sessionId, moduleName, {
        kind: "ability-create",
        payload: new BridgeAbilityCreateLifecyclePayload(""),
      });
      let destroyCalls = 0;
      const lifecycle = createCursorProbeLifecycle((): void => {});
      lifecycle.windowStageEventCallback.onAbilityDestroy = (): void => {
        destroyCalls += 1;
      };
      ProcessInitializer.rememberLifecycle(moduleName, lifecycle, {} as common.UIAbilityContext);
      wm.registerUIAbilityStage(0, stage0, ctx0 as object as common.UIAbilityContext, false, false);
      wm.registerUIAbilityStage(1, stage1, ctx1 as object as common.UIAbilityContext, false, false);
      BridgeHostRegistry.resetProcessExitingForTest();
      try {
        await wm.terminateAllAbilityWindows();
        await waitUntil((): boolean => !BridgeHostRegistry.isSessionActive(sessionId), 2000);
        expect(order.join(",")).assertEqual("1,0");
        expect(ctx1.calls).assertEqual(1);
        expect(ctx0.calls).assertEqual(1);
        // The failed non-primary stage stays registered but cannot keep the session alive.
        expect(wm.hasAnyUIAbilityStage()).assertTrue();
        expect(destroyCalls).assertEqual(1);
        expect(BridgeHostRegistry.isSessionActive(sessionId)).assertFalse();
        expect(BridgeHostRegistry.isProcessExiting()).assertTrue();
      } finally {
        BridgeHostRegistry.resetProcessExitingForTest();
        ProcessInitializer.forgetLifecycle(moduleName, lifecycle);
        BridgeHostRegistry.beginClosing(sessionId);
        await BridgeHostRegistry.dispose(sessionId);
        wm.unregisterUIAbilityStage(0, stage0);
        wm.unregisterUIAbilityStage(1, stage1);
      }
    });

    it("terminateAllAbilityWindowsResolvesAfterTimeoutWhenTerminateHangs", 0, async () => {
      BridgeHostRegistry.resetProcessExitingForTest();
      WindowManager.init({} as common.UIAbilityContext);
      const wm = WindowManager.getInstance();
      const order: string[] = [];
      const ctx = new StubTerminateAbilityContext("0", order, true);
      const stage0 = new StubMainWindowOnlyStage(
        new StubEventSubWindow() as object as window.Window,
      ) as object as window.WindowStage;
      wm.registerUIAbilityStage(0, stage0, ctx as object as common.UIAbilityContext, false, false);
      try {
        const started = Date.now();
        await wm.terminateAllAbilityWindows();
        const elapsed = Date.now() - started;
        expect(ctx.calls).assertEqual(1);
        // The hanging primary step is bounded by the per-step timeout (~500ms), well before the
        // outer 1500ms guard.
        expect(elapsed >= 450).assertTrue();
        expect(elapsed < 1500).assertTrue();
        expect(wm.hasAnyUIAbilityStage()).assertTrue();
        // The timed-out step released its termination claim, so a later close can retry it.
        expect(wm.closeAbility(0)).assertTrue();
        await waitUntil((): boolean => ctx.calls === 2, 1000);
        expect(ctx.calls).assertEqual(2);
      } finally {
        BridgeHostRegistry.resetProcessExitingForTest();
        wm.unregisterUIAbilityStage(0, stage0);
      }
    });

    it("terminateAllAbilityWindowsFinalizesSessionWhenPrimaryTerminateHangs", 0, async () => {
      BridgeHostRegistry.resetProcessExitingForTest();
      WindowManager.init({} as common.UIAbilityContext);
      const wm = WindowManager.getInstance();
      const order: string[] = [];
      const ctx0 = new StubTerminateAbilityContext("0", order, true);
      const ctx1 = new StubTerminateAbilityContext("1", order);
      const stage0 = new StubMainWindowOnlyStage(
        new StubEventSubWindow() as object as window.Window,
      ) as object as window.WindowStage;
      const stage1 = new StubMainWindowOnlyStage(
        new StubEventSubWindow() as object as window.Window,
      ) as object as window.WindowStage;
      const moduleName = "terminate_all_primary_hang_module";
      const sessionId = BridgeHostRegistry.prepare([moduleName], {} as common.UIAbilityContext, []);
      BridgeHostRegistry.configurePlugins(sessionId, moduleName, []);
      await BridgeHostRegistry.activateAbility(sessionId, moduleName, {
        kind: "ability-create",
        payload: new BridgeAbilityCreateLifecyclePayload(""),
      });
      let destroyCalls = 0;
      const lifecycle = createCursorProbeLifecycle((): void => {});
      lifecycle.windowStageEventCallback.onAbilityDestroy = (): void => {
        destroyCalls += 1;
      };
      ProcessInitializer.rememberLifecycle(moduleName, lifecycle, {} as common.UIAbilityContext);
      wm.registerUIAbilityStage(0, stage0, ctx0 as object as common.UIAbilityContext, false, false);
      wm.registerUIAbilityStage(1, stage1, ctx1 as object as common.UIAbilityContext, false, false);
      try {
        await wm.terminateAllAbilityWindows();
        await waitUntil((): boolean => !BridgeHostRegistry.isSessionActive(sessionId), 2000);
        expect(order.join(",")).assertEqual("1,0");
        expect(ctx1.calls).assertEqual(1);
        expect(ctx0.calls).assertEqual(1);
        // The hanging primary stage is still live after the loop, so the session is finalized
        // instead of staying alive as a survivor.
        expect(destroyCalls).assertEqual(1);
        expect(BridgeHostRegistry.isSessionActive(sessionId)).assertFalse();
        expect(BridgeHostRegistry.isProcessExiting()).assertTrue();
      } finally {
        BridgeHostRegistry.resetProcessExitingForTest();
        ProcessInitializer.forgetLifecycle(moduleName, lifecycle);
        BridgeHostRegistry.beginClosing(sessionId);
        await BridgeHostRegistry.dispose(sessionId);
        wm.unregisterUIAbilityStage(0, stage0);
        wm.unregisterUIAbilityStage(1, stage1);
      }
    });

    it("terminateAllAbilityWindowsFinalizesSessionWhenClaimedStageSkipped", 0, async () => {
      BridgeHostRegistry.resetProcessExitingForTest();
      WindowManager.init({} as common.UIAbilityContext);
      const wm = WindowManager.getInstance();
      const order: string[] = [];
      const ctx0 = new StubTerminateAbilityContext("0", order);
      const ctx1 = new StubTerminateAbilityContext("1", order, true);
      const stage0 = new StubMainWindowOnlyStage(
        new StubEventSubWindow() as object as window.Window,
      ) as object as window.WindowStage;
      const stage1 = new StubMainWindowOnlyStage(
        new StubEventSubWindow() as object as window.Window,
      ) as object as window.WindowStage;
      const moduleName = "terminate_all_claimed_skip_module";
      const sessionId = BridgeHostRegistry.prepare([moduleName], {} as common.UIAbilityContext, []);
      BridgeHostRegistry.configurePlugins(sessionId, moduleName, []);
      await BridgeHostRegistry.activateAbility(sessionId, moduleName, {
        kind: "ability-create",
        payload: new BridgeAbilityCreateLifecyclePayload(""),
      });
      let destroyCalls = 0;
      const lifecycle = createCursorProbeLifecycle((): void => {});
      lifecycle.windowStageEventCallback.onAbilityDestroy = (): void => {
        destroyCalls += 1;
      };
      ProcessInitializer.rememberLifecycle(moduleName, lifecycle, {} as common.UIAbilityContext);
      wm.registerUIAbilityStage(0, stage0, ctx0 as object as common.UIAbilityContext, false, false);
      wm.registerUIAbilityStage(1, stage1, ctx1 as object as common.UIAbilityContext, false, false);
      try {
        // Stage 1 is already claimed by closeAbility and its terminateSelf hangs; terminateAll
        // skips it, but the still-live stage must still make the session finalize.
        expect(wm.closeAbility(1)).assertTrue();
        await wm.terminateAllAbilityWindows();
        await waitUntil((): boolean => !BridgeHostRegistry.isSessionActive(sessionId), 2000);
        expect(ctx0.calls).assertEqual(1);
        expect(ctx1.calls).assertEqual(1);
        expect(destroyCalls).assertEqual(1);
        expect(BridgeHostRegistry.isSessionActive(sessionId)).assertFalse();
        expect(BridgeHostRegistry.isProcessExiting()).assertTrue();
      } finally {
        BridgeHostRegistry.resetProcessExitingForTest();
        ProcessInitializer.forgetLifecycle(moduleName, lifecycle);
        BridgeHostRegistry.beginClosing(sessionId);
        await BridgeHostRegistry.dispose(sessionId);
        wm.unregisterUIAbilityStage(0, stage0);
        wm.unregisterUIAbilityStage(1, stage1);
      }
    });

    it(
      "createSubWindowForSessionRejectsInactiveSessionAndDispatchesForActiveSession",
      0,
      async () => {
        WindowManager.init({} as common.UIAbilityContext);
        const moduleName = "subwindow_probe_module";
        const inactiveConfig: SubWindowOptions = { name: "inactive-probe", windowId: 424242 };
        const inactiveResult = await BridgeHostRegistry.createSubWindowForSession(
          "missing-session",
          moduleName,
          inactiveConfig,
        );
        expect(inactiveResult).assertEqual(0);
        expect(inactiveConfig.bridgeSessionId === undefined).assertTrue();

        const sessionId = BridgeHostRegistry.prepare(
          [moduleName],
          {} as common.UIAbilityContext,
          [],
        );
        const registered: number[][] = [];
        const lifecycle = createCursorProbeLifecycle((): void => {});
        lifecycle.windowStageEventCallback.onFloatWindowRegistered = (
          windowId: number,
          isRegistered: boolean,
          nativeWindowId?: number,
        ): boolean => {
          registered.push([windowId, isRegistered ? 1 : 0, nativeWindowId ?? 0]);
          return false;
        };
        try {
          BridgeHostRegistry.configurePlugins(sessionId, moduleName, []);
          await BridgeHostRegistry.activateAbility(sessionId, moduleName, {
            kind: "ability-create",
            payload: new BridgeAbilityCreateLifecyclePayload(""),
          });
          ProcessInitializer.rememberLifecycle(
            moduleName,
            lifecycle,
            {} as common.UIAbilityContext,
          );
          const windowIdBase = BridgeHostRegistry.getWindowIdBase(sessionId, moduleName);
          const activeConfig: SubWindowOptions = {
            name: "active-probe",
            windowId: windowIdBase + 5,
          };
          const activeResult = await BridgeHostRegistry.createSubWindowForSession(
            sessionId,
            moduleName,
            activeConfig,
          );
          expect(activeResult).assertEqual(0);
          expect(activeConfig.bridgeSessionId).assertEqual(sessionId);
          expect(registered.length).assertEqual(1);
          expect(registered[0][0]).assertEqual(windowIdBase + 5);
          expect(registered[0][1]).assertEqual(0);
        } finally {
          ProcessInitializer.forgetLifecycle(moduleName, lifecycle);
          BridgeHostRegistry.beginClosing(sessionId);
          await BridgeHostRegistry.dispose(sessionId);
        }
      },
    );
  });
}
