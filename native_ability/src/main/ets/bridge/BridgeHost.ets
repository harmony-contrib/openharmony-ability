import common from "@ohos.app.ability.common";
import { deviceInfo } from "@kit.BasicServicesKit";
import { FrameNode } from "@ohos.arkui.node";
import { UIContext } from "@ohos.arkui.UIContext";
import window from "@ohos.window";
import {
  WindowManager,
  WindowSizeEventWrap,
  WindowRectEventWrap,
  WindowFocusEventWrap,
  WindowAvoidAreaEventWrap,
} from "../window/WindowManager";
import { getMenuBarPort } from "../components/MenuBarSlot";
import {
  ApplicationLifecycle,
  BridgeCallContext,
  BridgeComponentTouchEvent,
  BridgeContextRequirement,
  BridgeEmptyLifecyclePayload,
  BridgeLifecycleEvent,
  BridgeSurfaceRegion,
  BridgeTypedValue,
  AsyncBridgePlugin,
  MainThreadSyncBridgePlugin,
  BridgePlugin,
  BridgePluginContext,
  BridgePluginDeclaration,
  BridgeDispatchHook,
  BridgePluginFactory,
  BridgePluginHookContext,
  KeyEventPayload,
} from "../ability/type";
import { SerialTaskQueue } from "../runtime/SerialTaskQueue";
import { CancellableTaskScope } from "../runtime/CancellableTaskScope";
import type { TaskCancellationSignal } from "../runtime/CancellableTaskScope";

// Upper bound for per-call timeouts (callers opt in via bridgeInvoke's timeoutMs).
// User-driven dialogs can explicitly use zero to wait for a decision; ordinary calls
// retain the Rust-side default of 15s and this upper bound for custom deadlines.
const MAX_TIMEOUT_MS = 300_000;
const MAX_PAYLOAD_BYTES = 512 * 1024;
const MAX_LIFECYCLE_HISTORY = 16;
const PLUGIN_HOOK_TIMEOUT_MS = 5_000;
const PLUGIN_HOOK_TIMEOUT_PREFIX = "bridge-plugin-hook-timeout:";
const CLAIMED_PLUGIN_INSTANCES: WeakSet<BridgePlugin> = new WeakSet();

type BridgeMainThreadEventSink = (
  pluginId: string,
  event: string,
  requestTypeName: string,
  responseTypeName: string,
  value: ESObject,
) => ESObject;

type BridgeLifecycleSink = (kind: string) => void;

interface HostedPlugin {
  plugin: BridgePlugin;
  installed: boolean;
  installAttempted: boolean;
  installError?: string;
  hookError?: string;
  installing?: Promise<void>;
}

interface MountedChild {
  node: FrameNode;
  cleanup?: () => void;
}

/**
 * Node state for this module's one attached `DefaultXComponent`.
 */
interface HostComponentState {
  owner: string;
  uiContext?: UIContext;
  rootFrameNode?: FrameNode;
  underlayRootFrameNode?: FrameNode;
  mountedChildren: Map<string, MountedChild>;
  mountedUnderlayChildren: Map<string, MountedChild>;
  surfaceHitExclusions: Map<string, BridgeSurfaceRegion[]>;
  onSurfaceHitExclusions?: (regions: BridgeSurfaceRegion[]) => void;
  nodeHandles: Map<number, FrameNode>;
  nodeParents: Map<number, FrameNode>;
  nextNodeHandle: number;
  windowBinding?: ComponentWindowBinding;
}

export type ComponentWindowChannel =
  | "size"
  | "rect"
  | "avoid-area"
  | "keyboard"
  | "focus"
  | "status";

export interface ComponentWindowBindingInfo {
  bound: boolean;
  window?: window.Window;
  hasChannel: (channel: ComponentWindowChannel) => boolean;
}

interface ComponentWindowBinding {
  componentWindow: window.Window;
  onSizeChange: (size: window.Size) => void;
  onRectChange: (options: window.RectChangeOptions) => void;
  onAvoidAreaChange: (options: window.AvoidAreaOptions) => void;
  onKeyboardHeightChange: (height: number) => void;
  onWindowEvent: (eventType: window.WindowEventType) => void;
  onStatusChange: (status: window.WindowStatusType) => void;
  onWillClose?: () => Promise<boolean>;
  subscribedSize: boolean;
  subscribedRect: boolean;
  subscribedAvoidArea: boolean;
  subscribedKeyboard: boolean;
  subscribedWindowEvent: boolean;
  subscribedStatus: boolean;
  subscribedWillClose: boolean;
}

const NODE_SURFACE_PLUGIN_ID = "ohos.node";

/**
 * Built-in session-surface plugin. It is installed by every BridgeHost before business plugins
 * and exposes opaque FrameNode handles to Rust (`create-container` / `append-child` /
 * `mount-into-root` / `dispose`), so an RS-layer node tree can be composed and mounted without
 * FrameNode values crossing the N-API boundary.
 */
class NodeSurfacePlugin implements AsyncBridgePlugin {
  readonly id = NODE_SURFACE_PLUGIN_ID;
  readonly requires: BridgeContextRequirement[] = ["ui-context"];
  readonly execution: "async" = "async";
  private readonly host: BridgeHost;

  constructor(host: BridgeHost) {
    this.host = host;
  }

  async invokeAsync(
    action: string,
    request: BridgeTypedValue,
    _context: BridgeCallContext,
  ): Promise<BridgeTypedValue> {
    if (action === "create-container") {
      this.expectRequest<ESObject>(request, "ohos.node.CreateContainerRequest", action);
      return {
        typeName: "ohos.node.HandleResponse",
        value: new NodeHandleResponse(this.host.createContainerNode()),
      };
    }
    if (action === "append-child") {
      const payload = this.expectRequest<NodeAppendChildPayload>(
        request,
        "ohos.node.AppendChildRequest",
        action,
      );
      this.host.appendChildByHandle(payload.parentHandle, payload.childHandle);
      return {
        typeName: "ohos.node.Acknowledgement",
        value: new NodeAcknowledgement(true),
      };
    }
    if (action === "mount-into-root") {
      const payload = this.expectRequest<NodeMountIntoRootPayload>(
        request,
        "ohos.node.MountIntoRootRequest",
        action,
      );
      this.host.mountIntoRoot(payload.handle);
      return {
        typeName: "ohos.node.Acknowledgement",
        value: new NodeAcknowledgement(true),
      };
    }
    if (action === "dispose") {
      const payload = this.expectRequest<NodeDisposePayload>(
        request,
        "ohos.node.DisposeRequest",
        action,
      );
      this.host.disposeNode(payload.handle);
      return {
        typeName: "ohos.node.Acknowledgement",
        value: new NodeAcknowledgement(true),
      };
    }
    throw new Error(`Unsupported ohos.node action '${action}'`);
  }

  private expectRequest<T>(request: BridgeTypedValue, typeName: string, action: string): T {
    if (
      request.typeName !== typeName ||
      request.value === null ||
      typeof request.value !== "object"
    ) {
      throw new Error(`ohos.node.${action} requires bridge type ${typeName}`);
    }
    return request.value as T;
  }
}

interface NodeAppendChildPayload {
  parentHandle: number;
  childHandle: number;
}

interface NodeMountIntoRootPayload {
  handle: number;
}

interface NodeDisposePayload {
  handle: number;
}

class NodeHandleResponse {
  readonly handle: number;

  constructor(handle: number) {
    this.handle = handle;
  }
}

class NodeAcknowledgement {
  readonly accepted: boolean;

  constructor(accepted: boolean) {
    this.accepted = accepted;
  }
}

interface BridgeCallState {
  pluginId: string;
  cancelled: boolean;
  cancelListeners: Array<() => void>;
  rejectCancellation?: (reason: Error) => void;
}

interface ActivePluginHook {
  label: string;
  scope: CancellableTaskScope;
}

interface PendingComponentAttachment {
  state: HostComponentState;
  cancelled: boolean;
}

function isBridgeIdentifier(value: string): boolean {
  return value.length > 0 && /^[A-Za-z0-9._-]+$/.test(value);
}

function clampTimeout(timeoutMs: number): number {
  // Rust's interactive-call policy uses zero; cancellation still follows the session lifetime.
  if (timeoutMs === 0) {
    return 0;
  }
  if (!Number.isFinite(timeoutMs)) {
    return MAX_TIMEOUT_MS;
  }
  return Math.max(1, Math.min(Math.floor(timeoutMs), MAX_TIMEOUT_MS));
}

function normalizedRequirements(requires?: BridgeContextRequirement[]): BridgeContextRequirement[] {
  const order: BridgeContextRequirement[] = ["ability", "window-stage", "ui-context"];
  return requires
    ? requires
        .slice()
        .sort(
          (left: BridgeContextRequirement, right: BridgeContextRequirement): number =>
            order.indexOf(left) - order.indexOf(right),
        )
    : [];
}

/**
 * One module-scoped host. It owns context readiness, lifecycle replay, timeout/cancellation and
 * the direct ArkTS-to-Rust N-API event port; concrete capability implementations are supplied
 * as factories.
 */
class BridgeHost {
  private readonly plugins: Map<string, HostedPlugin> = new Map();
  private readonly contextWaiters: Array<() => void> = [];
  private readonly lifecycleHistory: BridgeLifecycleEvent[] = [];
  // A small list is intentional here: ArkTS compatibility is better than depending on a
  // collection implementation for a handful of in-flight bridge calls.
  private readonly activeCalls: BridgeCallState[] = [];
  private readonly activeHooks: ActivePluginHook[] = [];
  private mainThreadEventSink?: BridgeMainThreadEventSink;
  private lifecycleSink?: BridgeLifecycleSink;
  private eventSinkToken: number = 0;
  private windowStage?: window.WindowStage;
  private windowStageGeneration: number = 0;
  private windowStageClearPromise?: Promise<void>;
  private abilityReady: boolean = false;
  private windowStageReady: boolean = false;
  private uiContextReady: boolean = false;
  private closing: boolean = false;
  private disposed: boolean = false;
  private disposePromise?: Promise<void>;
  private readonly lifecycleQueue = new SerialTaskQueue((label: string, error: Error): void => {
    console.error(
      `[BridgeHost:${this.moduleName}] lifecycle operation '${label}' failed: ${String(error)}`,
    );
  });
  private readonly sessionId: string;
  private readonly moduleName: string;
  private readonly abilityContext: common.UIAbilityContext;
  private readonly pluginFactories: BridgePluginFactory[];
  // Cross-cutting dispatch hooks registered by plugins (registerDispatchHook).
  // Consulted before every plugin invocation on this host — see the two
  // dispatch points in invokeAsyncInternal / invokeSyncInternal.
  private readonly dispatchHooks: BridgeDispatchHook[] = [];
  private pluginsConfigured: boolean = false;
  private applicationLifecycle?: ApplicationLifecycle;
  // One native module owns one DefaultXComponent/root tree. Multiple components in an Ability
  // use distinct native modules and therefore distinct BridgeHost instances.
  private component?: HostComponentState;
  private invalidatedComponent?: HostComponentState;
  private pendingComponent?: PendingComponentAttachment;

  constructor(
    sessionId: string,
    moduleName: string,
    abilityContext: common.UIAbilityContext,
    pluginFactories: BridgePluginFactory[],
  ) {
    this.sessionId = sessionId;
    this.moduleName = moduleName;
    this.abilityContext = abilityContext;
    this.pluginFactories = pluginFactories;
    this.installNodeSurfacePlugin();
  }

  /**
   * Matches ArkTS factories against this host's Rust registry after module.init has completed.
   * Native module topology never enters the plugin contract; ID, execution and context are
   * validated structurally before any hook is activated.
   */
  configurePlugins(declarations: BridgePluginDeclaration[]): void {
    if (this.pluginsConfigured) {
      throw new Error(`Bridge plugins are already configured for '${this.moduleName}'`);
    }
    const candidates: Map<string, BridgePlugin> = new Map();
    for (const factory of this.pluginFactories) {
      this.validateFactory(factory);
      const plugin = factory.create();
      this.validatePlugin(plugin);
      if (this.plugins.has(plugin.id)) {
        throw new Error(
          `ArkTS bridge plugin factory '${plugin.id}' conflicts with a built-in plugin`,
        );
      }
      if (candidates.has(plugin.id)) {
        throw new Error(`Duplicate ArkTS bridge plugin factory '${plugin.id}'`);
      }
      candidates.set(plugin.id, plugin);
    }

    const declared: Map<string, boolean> = new Map();
    const selected: BridgePlugin[] = [];
    for (const declaration of declarations) {
      this.validateDeclaration(declaration);
      if (declared.has(declaration.id)) {
        throw new Error(`Rust bridge plugin '${declaration.id}' is declared more than once`);
      }
      declared.set(declaration.id, true);
      const plugin = candidates.get(declaration.id);
      if (plugin === undefined) {
        throw new Error(
          `Rust bridge plugin '${declaration.id}' has no matching ArkTS factory in NativeAbility.bridgePlugins`,
        );
      }
      this.assertPluginDeclaration(plugin, declaration);
      selected.push(plugin);
    }
    for (const plugin of selected) {
      if (CLAIMED_PLUGIN_INSTANCES.has(plugin)) {
        throw new Error(
          `Bridge plugin '${plugin.id}' instance cannot be reused across Ability-session hosts`,
        );
      }
    }
    for (const plugin of selected) {
      CLAIMED_PLUGIN_INSTANCES.add(plugin);
      plugin.attachContext?.(this.pluginContext(plugin.id));
      this.plugins.set(plugin.id, {
        plugin,
        installed: false,
        installAttempted: false,
      });
    }
    this.pluginsConfigured = true;
  }

  attachApplicationLifecycle(lifecycle: ApplicationLifecycle): void {
    this.assertActive();
    if (this.applicationLifecycle !== undefined) {
      throw new Error(`Native module '${this.moduleName}' already attached its Rust lifecycle`);
    }
    this.applicationLifecycle = lifecycle;
  }

  /**
   * Installs the built-in `ohos.node` surface plugin ahead of business plugins. It closes over
   * this host so its actions operate on the module/component root and handle table directly.
   */
  private installNodeSurfacePlugin(): void {
    const plugin = new NodeSurfacePlugin(this);
    this.plugins.set(plugin.id, {
      plugin,
      installed: false,
      installAttempted: false,
    });
  }

  /** Registers this native module's single DefaultXComponent root. */
  attachComponent(
    componentOwner: string,
    uiContext: UIContext,
    root: FrameNode,
    underlayRoot?: FrameNode,
    onSurfaceHitExclusions?: (regions: BridgeSurfaceRegion[]) => void,
  ): Promise<void> {
    this.assertActive();
    if (!componentOwner) {
      throw new Error("DefaultXComponent render owner must not be empty");
    }
    if (this.component !== undefined || this.pendingComponent !== undefined) {
      throw new Error(
        `Native module '${this.moduleName}' is already bound to a DefaultXComponent; every component must use a distinct native module`,
      );
    }
    const pending: PendingComponentAttachment = {
      state: {
        owner: componentOwner,
        uiContext,
        rootFrameNode: root,
        underlayRootFrameNode: underlayRoot,
        mountedChildren: new Map(),
        mountedUnderlayChildren: new Map(),
        surfaceHitExclusions: new Map(),
        onSurfaceHitExclusions,
        nodeHandles: new Map(),
        nodeParents: new Map(),
        nextNodeHandle: 1,
      },
      cancelled: false,
    };
    this.pendingComponent = pending;

    return this.enqueueLifecycle("attach component", async (): Promise<void> => {
      if (this.pendingComponent === pending) {
        this.pendingComponent = undefined;
      }
      if (pending.cancelled) {
        return;
      }
      this.assertActive();
      if (!this.windowStageReady) {
        throw new Error(
          `DefaultXComponent cannot attach without an active WindowStage for '${this.moduleName}'`,
        );
      }
      if (this.invalidatedComponent !== undefined) {
        const stale = this.invalidatedComponent;
        this.invalidatedComponent = undefined;
        this.disposeComponentState(stale);
      }
      this.attachComponentWindow(pending.state);
      this.component = pending.state;
      this.seedInitialWindowRect(pending.state);
      this.seedInitialWindowStatus(pending.state);
      if (this.component !== pending.state || this.closing || this.disposed) {
        return;
      }
      this.uiContextReady = true;
      this.notifyContextChanged();
      // Rust readiness must be visible before an ArkTS plugin's onInstall can synchronously emit
      // a typed platform event back into Rust.
      this.notifyRustLifecycle("ui-context-ready");
      await this.deliverLifecycle({
        kind: "ui-context-ready",
        payload: new BridgeEmptyLifecyclePayload(),
      });
    });
  }

  /**
   * Unregisters this module's DefaultXComponent, unmounting keyed children and handle-owned
   * nodes. The root FrameNode itself is disposed by the component.
   */
  async detachComponent(componentOwner: string): Promise<void> {
    if (this.disposed) {
      return;
    }
    const pending = this.pendingComponent;
    if (pending !== undefined) {
      if (pending.state.owner !== componentOwner) {
        return;
      }
      pending.cancelled = true;
      this.pendingComponent = undefined;
      await this.enqueueLifecycle("cancel component attachment", async () => {});
      return;
    }
    const state =
      this.component ??
      (this.invalidatedComponent?.owner === componentOwner ? this.invalidatedComponent : undefined);
    if (state === undefined) {
      const windowStageClearPromise = this.windowStageClearPromise;
      if (windowStageClearPromise !== undefined) {
        await windowStageClearPromise;
      }
      return;
    }
    if (state.owner !== componentOwner) {
      return;
    }
    if (this.component === state) {
      this.component = undefined;
    }
    if (this.invalidatedComponent === state) {
      this.invalidatedComponent = undefined;
    }
    this.detachComponentWindow(state);
    // Make new calls fail immediately. The queued lifecycle hook still owns the old state and
    // releases it before a later attachment can become ready.
    this.uiContextReady = false;
    this.cancelCallsWithMissingContext();
    this.notifyContextChanged();

    await this.enqueueLifecycle("detach component", async (): Promise<void> => {
      await this.deliverLifecycle({
        kind: "ui-context-destroy",
        payload: new BridgeEmptyLifecyclePayload(),
      });
      this.disposeComponentState(state);
      this.notifyRustLifecycle("ui-context-destroy");
    });
  }

  /** Creates an empty container FrameNode and returns its opaque handle (ohos.node). */
  createContainerNode(): number {
    const state = this.requireComponent();
    const node = new FrameNode(this.requireUiContext(state));
    const handle = state.nextNodeHandle++;
    state.nodeHandles.set(handle, node);
    return handle;
  }

  /** Appends the node of `childHandle` under the node of `parentHandle` (ohos.node). */
  appendChildByHandle(parentHandle: number, childHandle: number): void {
    const state = this.requireComponent();
    const parent = this.lookupNodeHandle(state, parentHandle, "append-child parent");
    const child = this.lookupNodeHandle(state, childHandle, "append-child child");
    this.appendFrameNode(parent, child, `append child handle '${childHandle}'`);
    state.nodeParents.set(childHandle, parent);
  }

  /** Appends a handle-owned node to this module's component root (ohos.node). */
  mountIntoRoot(handle: number): void {
    const state = this.requireComponent();
    const node = this.lookupNodeHandle(state, handle, "mount-into-root");
    const root = this.requireRootFrameNode(state);
    this.appendFrameNode(root, node, `mount handle '${handle}' into module root`);
    state.nodeParents.set(handle, root);
  }

  private appendFrameNode(parent: FrameNode, child: FrameNode, operation: string): void {
    try {
      parent.appendChild(child);
    } catch (error) {
      throw new Error(`Unable to ${operation}: ${String(error)}`);
    }
  }

  /** Disposes a handle-owned node: detaches it from its recorded parent and frees the handle. */
  disposeNode(handle: number): void {
    const state = this.component;
    if (state === undefined) {
      return;
    }
    const node = state.nodeHandles.get(handle);
    if (!node) {
      return;
    }
    state.nodeHandles.delete(handle);
    const parent = state.nodeParents.get(handle);
    state.nodeParents.delete(handle);
    if (parent !== undefined) {
      try {
        parent.removeChild(node);
      } catch {}
    }
    try {
      node.dispose();
    } catch {}
  }

  private lookupNodeHandle(state: HostComponentState, handle: number, role: string): FrameNode {
    const node = state.nodeHandles.get(handle);
    if (!node) {
      throw new Error(`Unknown ohos.node handle '${handle}' for ${role}`);
    }
    return node;
  }

  private requireRootFrameNode(state: HostComponentState): FrameNode {
    const root = state.rootFrameNode;
    if (root === undefined) {
      throw new Error(`Bridge root FrameNode is not attached for '${this.moduleName}'`);
    }
    return root;
  }

  private requireUnderlayRootFrameNode(state: HostComponentState): FrameNode {
    const root = state.underlayRootFrameNode;
    if (root === undefined) {
      throw new Error(`Bridge underlay root FrameNode is not attached for '${this.moduleName}'`);
    }
    return root;
  }

  private requireUiContext(state: HostComponentState): UIContext {
    const uiContext = state.uiContext;
    if (uiContext === undefined) {
      throw new Error(`Bridge session '${this.sessionId}' has no UIContext`);
    }
    return uiContext;
  }

  private requireComponentWindow(state: HostComponentState): window.Window {
    const boundWindow = state.windowBinding?.componentWindow;
    if (boundWindow !== undefined) {
      return boundWindow;
    }
    const windowName = this.requireUiContext(state).getWindowName();
    if (!windowName) {
      throw new Error(`Native module '${this.moduleName}' has no component Window`);
    }
    try {
      return window.findWindow(windowName);
    } catch (error) {
      throw new Error(
        `Unable to resolve Window '${windowName}' for native module '${this.moduleName}': ${String(error)}`,
      );
    }
  }

  private attachComponentWindow(state: HostComponentState): void {
    // NativeAbility always attaches the Rust lifecycle before page content is loaded. A host with
    // no lifecycle consumer (for example a transport-only unit test) does not need Window event
    // subscriptions; getWindow() still resolves lazily if a plugin explicitly requests it.
    if (this.applicationLifecycle === undefined) {
      return;
    }
    const componentWindow = this.requireComponentWindow(state);
    const binding: ComponentWindowBinding = {
      componentWindow,
      onSizeChange: (_size: window.Size): void => {},
      onRectChange: (_options: window.RectChangeOptions): void => {},
      onAvoidAreaChange: (_options: window.AvoidAreaOptions): void => {},
      onKeyboardHeightChange: (_height: number): void => {},
      onWindowEvent: (_eventType: window.WindowEventType): void => {},
      onStatusChange: (_status: window.WindowStatusType): void => {},
      subscribedSize: false,
      subscribedRect: false,
      subscribedAvoidArea: false,
      subscribedKeyboard: false,
      subscribedWindowEvent: false,
      subscribedStatus: false,
      subscribedWillClose: false,
    };
    const isLive = (): boolean =>
      this.component === state &&
      state.windowBinding === binding &&
      !this.closing &&
      !this.disposed;

    binding.onSizeChange = (size: window.Size): void => {
      if (!isLive()) {
        return;
      }
      try {
        const wrapped: WindowSizeEventWrap = {
          windowId: 0,
          width: size.width,
          height: size.height,
        };
        this.applicationLifecycle?.windowStageEventCallback.onWindowSizeChange(wrapped);
      } catch {}
    };
    binding.onRectChange = (options: window.RectChangeOptions): void => {
      if (!isLive()) {
        return;
      }
      try {
        const sample = WindowManager.readWindowRectSample(componentWindow);
        if (options.reason === window.RectChangeReason.RECOVER) {
          let recovered = true;
          let hasOwner = false;
          try {
            const wm = WindowManager.getInstance();
            recovered = wm.onSystemWindowRecover(componentWindow);
            hasOwner = wm.hasManagedRectRecoverOwner(componentWindow);
          } catch {}
          if (recovered && !hasOwner) {
            try {
              getMenuBarPort(componentWindow, sample.id, false)?.onMenubarVisibility(0, true);
            } catch {}
          }
        }
        const wrapped = WindowManager.buildRectEventWrapFromSnapshot(
          0,
          options.reason,
          options.rect,
          sample.snapshot,
        );
        if (!isLive()) {
          return;
        }
        this.applicationLifecycle?.windowStageEventCallback.onWindowRectChange(wrapped);
      } catch {}
    };
    binding.onAvoidAreaChange = (options: window.AvoidAreaOptions): void => {
      if (!isLive()) {
        return;
      }
      try {
        const wrapped: WindowAvoidAreaEventWrap = {
          windowId: 0,
          type: options.type,
          area: options.area,
        };
        this.applicationLifecycle?.windowStageEventCallback.onAvoidAreaChange(wrapped);
      } catch {}
    };
    binding.onKeyboardHeightChange = (height: number): void => {
      if (!isLive()) {
        return;
      }
      try {
        this.applicationLifecycle?.keyboardEventCallback.onKeyboardHeightChange(height);
      } catch {}
    };
    binding.onWindowEvent = (eventType: window.WindowEventType): void => {
      if (!isLive()) {
        return;
      }
      if (eventType === window.WindowEventType.WINDOW_DESTROYED) {
        void this.detachComponent(state.owner);
        return;
      }
      if (
        eventType === window.WindowEventType.WINDOW_ACTIVE ||
        eventType === window.WindowEventType.WINDOW_INACTIVE
      ) {
        try {
          const cb = this.applicationLifecycle?.windowStageEventCallback.onWindowFocusChange;
          if (typeof cb === "function") {
            const wrapped: WindowFocusEventWrap = {
              windowId: 0,
              focused: eventType === window.WindowEventType.WINDOW_ACTIVE,
            };
            cb(wrapped);
          }
        } catch {}
      }
    };
    binding.onStatusChange = (status: window.WindowStatusType): void => {
      if (!isLive()) {
        return;
      }
      try {
        const cb = this.applicationLifecycle?.windowStageEventCallback.onWindowStatusChange;
        if (typeof cb === "function") {
          cb(0, status);
        }
      } catch {}
    };
    state.windowBinding = binding;
    try {
      componentWindow.on("windowSizeChange", binding.onSizeChange);
      binding.subscribedSize = true;
    } catch {}
    try {
      componentWindow.on("windowRectChange", binding.onRectChange);
      binding.subscribedRect = true;
    } catch {}
    try {
      componentWindow.on("avoidAreaChange", binding.onAvoidAreaChange);
      binding.subscribedAvoidArea = true;
    } catch {}
    try {
      componentWindow.on("keyboardHeightChange", binding.onKeyboardHeightChange);
      binding.subscribedKeyboard = true;
    } catch {}
    try {
      componentWindow.on("windowEvent", binding.onWindowEvent);
      binding.subscribedWindowEvent = true;
    } catch {}
    try {
      componentWindow.on("windowStatusChange", binding.onStatusChange);
      binding.subscribedStatus = true;
    } catch {}
    let isUnmanagedComponentSubWindow = false;
    try {
      const wm = WindowManager.getInstance();
      isUnmanagedComponentSubWindow =
        componentWindow !== wm.getWindow(0) &&
        wm.findManagedWindowId(componentWindow) === undefined;
    } catch {}
    if (deviceInfo.sdkApiVersion >= 15 && isUnmanagedComponentSubWindow) {
      binding.onWillClose = async (): Promise<boolean> => {
        if (!isLive()) {
          return false;
        }
        try {
          return WindowManager.getInstance().requestWindowClose(0, componentWindow);
        } catch {
          return false;
        }
      };
      try {
        componentWindow.on("windowWillClose", binding.onWillClose);
        binding.subscribedWillClose = true;
      } catch {}
    }
  }

  private seedInitialWindowRect(state: HostComponentState): void {
    const binding = state.windowBinding;
    if (
      binding === undefined ||
      this.applicationLifecycle === undefined ||
      this.component !== state ||
      this.closing ||
      this.disposed
    ) {
      return;
    }
    try {
      const snapshot = WindowManager.readWindowRectSnapshot(binding.componentWindow);
      if (
        snapshot !== undefined &&
        this.component === state &&
        state.windowBinding === binding &&
        !this.closing &&
        !this.disposed
      ) {
        const wrapped: WindowRectEventWrap = {
          windowId: 0,
          reason: window.RectChangeReason.UNDEFINED,
          rect: snapshot.rect,
          drawable: snapshot.drawable,
        };
        this.applicationLifecycle.windowStageEventCallback.onWindowRectChange(wrapped);
      }
    } catch {}
  }

  private seedInitialWindowStatus(state: HostComponentState): void {
    const binding = state.windowBinding;
    if (
      binding === undefined ||
      this.applicationLifecycle === undefined ||
      this.component !== state ||
      this.closing ||
      this.disposed
    ) {
      return;
    }
    const cb = this.applicationLifecycle.windowStageEventCallback.onWindowStatusChange;
    if (typeof cb !== "function") {
      return;
    }
    try {
      const status = binding.componentWindow.getWindowStatus();
      if (
        this.component === state &&
        state.windowBinding === binding &&
        !this.closing &&
        !this.disposed
      ) {
        cb(0, status);
      }
    } catch {}
  }

  private detachComponentWindow(state: HostComponentState): void {
    const binding = state.windowBinding;
    state.windowBinding = undefined;
    if (binding === undefined) {
      return;
    }
    if (binding.subscribedSize) {
      try {
        binding.componentWindow.off("windowSizeChange", binding.onSizeChange);
      } catch {}
    }
    if (binding.subscribedRect) {
      try {
        binding.componentWindow.off("windowRectChange", binding.onRectChange);
      } catch {}
    }
    if (binding.subscribedAvoidArea) {
      try {
        binding.componentWindow.off("avoidAreaChange", binding.onAvoidAreaChange);
      } catch {}
    }
    if (binding.subscribedKeyboard) {
      try {
        binding.componentWindow.off("keyboardHeightChange", binding.onKeyboardHeightChange);
      } catch {}
    }
    if (binding.subscribedWindowEvent) {
      try {
        binding.componentWindow.off("windowEvent", binding.onWindowEvent);
      } catch {}
    }
    if (binding.subscribedStatus) {
      try {
        binding.componentWindow.off("windowStatusChange", binding.onStatusChange);
      } catch {}
    }
    if (binding.subscribedWillClose && binding.onWillClose !== undefined) {
      try {
        binding.componentWindow.off("windowWillClose", binding.onWillClose);
      } catch {}
    }
  }

  getComponentWindowBindingInfo(): ComponentWindowBindingInfo {
    const state = this.component;
    const binding = state?.windowBinding;
    if (state === undefined || binding === undefined || this.closing || this.disposed) {
      return {
        bound: false,
        hasChannel: (_channel: ComponentWindowChannel): boolean => false,
      };
    }
    return {
      bound: true,
      window: binding.componentWindow,
      hasChannel: (channel: ComponentWindowChannel): boolean => {
        if (channel === "size") {
          return binding.subscribedSize;
        }
        if (channel === "rect") {
          return binding.subscribedRect;
        }
        if (channel === "avoid-area") {
          return binding.subscribedAvoidArea;
        }
        if (channel === "focus") {
          return binding.subscribedWindowEvent;
        }
        if (channel === "status") {
          return binding.subscribedStatus;
        }
        return binding.subscribedKeyboard;
      },
    };
  }

  private requireComponent(): HostComponentState {
    const state = this.component;
    if (state === undefined) {
      throw new Error(`Native module '${this.moduleName}' has no attached DefaultXComponent`);
    }
    return state;
  }

  /** Plugin-context mount: appends an arbitrary FrameNode under this module's component root. */
  appendChild(key: string, node: FrameNode, cleanup?: () => void): void {
    this.assertActive();
    if (!isBridgeIdentifier(key)) {
      throw new Error("Bridge node mount key must contain only letters, digits, '.', '_' or '-'");
    }
    this.removeChild(key);
    try {
      const state = this.requireComponent();
      this.appendFrameNode(
        this.requireRootFrameNode(state),
        node,
        `mount '${key}' into module root`,
      );
      state.mountedChildren.set(key, { node, cleanup });
    } catch (error) {
      try {
        cleanup?.();
      } catch {}
      throw new Error(String(error));
    }
  }

  /** Plugin-context unmount: removes the node mounted under `key` and runs its cleanup. */
  removeChild(key: string): void {
    const state = this.component;
    if (state === undefined) {
      return;
    }
    const mounted = state.mountedChildren.get(key);
    if (!mounted) {
      return;
    }
    state.mountedChildren.delete(key);
    try {
      state.rootFrameNode?.removeChild(mounted.node);
    } catch {}
    try {
      mounted.cleanup?.();
    } catch {}
  }

  /** Plugin-context underlay mount: appends a FrameNode behind the native XComponent surface. */
  appendUnderlayChild(key: string, node: FrameNode, cleanup?: () => void): void {
    this.assertActive();
    if (!isBridgeIdentifier(key)) {
      throw new Error(
        "Bridge underlay node mount key must contain only letters, digits, '.', '_' or '-'",
      );
    }
    this.removeUnderlayChild(key);
    try {
      const state = this.requireComponent();
      this.appendFrameNode(
        this.requireUnderlayRootFrameNode(state),
        node,
        `mount underlay '${key}' into module underlay root`,
      );
      state.mountedUnderlayChildren.set(key, { node, cleanup });
    } catch (error) {
      try {
        cleanup?.();
      } catch {}
      throw new Error(String(error));
    }
  }

  /** Plugin-context underlay unmount: removes the underlay node under `key` and runs its cleanup. */
  removeUnderlayChild(key: string): void {
    const state = this.component;
    if (state === undefined) {
      return;
    }
    const mounted = state.mountedUnderlayChildren.get(key);
    if (!mounted) {
      return;
    }
    state.mountedUnderlayChildren.delete(key);
    try {
      state.underlayRootFrameNode?.removeChild(mounted.node);
    } catch {}
    try {
      mounted.cleanup?.();
    } catch {}
  }

  /** Updates hit-test hole rectangles punched through this component's native XComponent surface. */
  setSurfaceHitExclusions(key: string, regions: BridgeSurfaceRegion[]): void {
    const state = this.component;
    if (state === undefined) {
      return;
    }
    if (!isBridgeIdentifier(key)) {
      throw new Error(
        "Bridge surface hit-exclusion key must contain only letters, digits, '.', '_' or '-'",
      );
    }
    if (regions.length === 0) {
      if (!state.surfaceHitExclusions.has(key)) {
        return;
      }
      state.surfaceHitExclusions.delete(key);
    } else {
      state.surfaceHitExclusions.set(key, regions.slice());
    }
    this.notifySurfaceHitExclusions(state);
  }

  /** Clears hit-test hole rectangles previously registered under `key`. */
  clearSurfaceHitExclusions(key: string): void {
    const state = this.component;
    if (state === undefined) {
      return;
    }
    if (!state.surfaceHitExclusions.delete(key)) {
      return;
    }
    this.notifySurfaceHitExclusions(state);
  }

  private notifySurfaceHitExclusions(state: HostComponentState): void {
    const listener = state.onSurfaceHitExclusions;
    if (listener === undefined) {
      return;
    }
    const combined: BridgeSurfaceRegion[] = [];
    for (const list of state.surfaceHitExclusions.values()) {
      for (const region of list) {
        combined.push(region);
      }
    }
    try {
      listener(combined);
    } catch {}
  }

  private disposeComponentState(state: HostComponentState): void {
    this.detachComponentWindow(state);
    if (state.surfaceHitExclusions.size > 0) {
      state.surfaceHitExclusions.clear();
      this.notifySurfaceHitExclusions(state);
    }
    const mountedKeys = Array.from(state.mountedChildren.keys());
    for (const key of mountedKeys) {
      const mounted = state.mountedChildren.get(key);
      if (mounted === undefined) {
        continue;
      }
      state.mountedChildren.delete(key);
      try {
        state.rootFrameNode?.removeChild(mounted.node);
      } catch {}
      try {
        mounted.cleanup?.();
      } catch {}
    }
    const underlayKeys = Array.from(state.mountedUnderlayChildren.keys());
    for (const key of underlayKeys) {
      const mounted = state.mountedUnderlayChildren.get(key);
      if (mounted === undefined) {
        continue;
      }
      state.mountedUnderlayChildren.delete(key);
      try {
        state.underlayRootFrameNode?.removeChild(mounted.node);
      } catch {}
      try {
        mounted.cleanup?.();
      } catch {}
    }
    const handleNodes = Array.from(state.nodeHandles.values());
    for (const node of handleNodes) {
      try {
        node.dispose();
      } catch {}
    }
    state.nodeHandles.clear();
    state.nodeParents.clear();
  }

  /** Marks the Ability context ready only after the native module and both Rust sinks exist. */
  async activateAbility(event: BridgeLifecycleEvent): Promise<void> {
    this.assertActive();
    if (!this.pluginsConfigured) {
      throw new Error(`Bridge plugins are not configured for '${this.moduleName}'`);
    }
    await this.enqueueLifecycle("ability-create", async (): Promise<void> => {
      this.assertActive();
      this.abilityReady = true;
      this.notifyContextChanged();
      await this.deliverLifecycle(event);
    });
  }

  async setWindowStage(windowStage: window.WindowStage): Promise<void> {
    this.assertActive();
    const generation = ++this.windowStageGeneration;
    await this.enqueueLifecycle("window-stage-create", async (): Promise<void> => {
      this.assertActive();
      if (generation !== this.windowStageGeneration) {
        return;
      }
      this.windowStage = windowStage;
      this.windowStageReady = true;
      this.notifyContextChanged();
    });
  }

  async clearWindowStage(): Promise<void> {
    if (this.disposed) {
      return;
    }
    this.invalidateWindowStage();
    const activeClear = this.windowStageClearPromise;
    if (activeClear !== undefined) {
      await activeClear;
      return;
    }
    // Claim the component before scheduling cleanup. Otherwise an aboutToDisappear callback in
    // the same event-loop turn can take the state while this operation is waiting on the queue,
    // making window-stage-destroy overtake ui-context-destroy.
    const state = this.component ?? this.invalidatedComponent;
    this.component = undefined;
    this.invalidatedComponent = undefined;
    if (state !== undefined) {
      this.detachComponentWindow(state);
    }
    const clearPromise = this.enqueueLifecycle("window-stage-destroy", async (): Promise<void> => {
      this.windowStageReady = false;
      if (state !== undefined) {
        await this.deliverLifecycle({
          kind: "ui-context-destroy",
          payload: new BridgeEmptyLifecyclePayload(),
        });
        this.disposeComponentState(state);
        this.notifyRustLifecycle("ui-context-destroy");
      }
      await this.deliverLifecycle({
        kind: "window-stage-destroy",
        payload: new BridgeEmptyLifecyclePayload(),
      });
      this.windowStage = undefined;
    });
    this.windowStageClearPromise = clearPromise;
    try {
      await clearPromise;
    } finally {
      if (this.windowStageClearPromise === clearPromise) {
        this.windowStageClearPromise = undefined;
      }
    }
  }

  invalidateWindowStage(): void {
    if (this.disposed) {
      return;
    }
    this.windowStageGeneration += 1;
    this.windowStageReady = false;
    this.windowStage = undefined;
    const pending = this.pendingComponent;
    if (pending !== undefined) {
      pending.cancelled = true;
      this.pendingComponent = undefined;
    }
    if (this.component !== undefined) {
      const state = this.component;
      this.component = undefined;
      this.detachComponentWindow(state);
      this.invalidatedComponent = state;
    }
    this.uiContextReady = false;
    this.cancelCallsWithMissingContext();
    this.notifyContextChanged();
  }

  async emitLifecycle(event: BridgeLifecycleEvent): Promise<void> {
    if (this.disposed) {
      return;
    }
    await this.enqueueLifecycle(event.kind, async (): Promise<void> => {
      await this.deliverLifecycle(event);
    });
  }

  private async deliverLifecycle(event: BridgeLifecycleEvent): Promise<void> {
    if (!this.closing) {
      await this.activateReadyPlugins();
    }
    this.recordLifecycle(event);
    const entries = Array.from(this.plugins.values());
    const deliveries: Promise<void>[] = [];
    for (const entry of entries) {
      if (!entry.installed || entry.hookError !== undefined || !entry.plugin.onLifecycle) {
        continue;
      }
      deliveries.push(this.deliverPluginLifecycle(entry, event));
    }
    await Promise.all(deliveries);
  }

  private async deliverPluginLifecycle(
    entry: HostedPlugin,
    event: BridgeLifecycleEvent,
  ): Promise<void> {
    try {
      await this.runPluginHook(
        entry.plugin.id,
        `lifecycle '${event.kind}'`,
        async (context: BridgePluginHookContext): Promise<void> => {
          await entry.plugin.onLifecycle!(event, context);
        },
        event.kind === "ui-context-destroy" ||
          event.kind === "window-stage-destroy" ||
          event.kind === "ability-destroy",
      );
    } catch (error) {
      this.recordHookFailure(entry, error);
      console.error(
        `[BridgeHost:${this.moduleName}] plugin '${entry.plugin.id}' failed lifecycle '${event.kind}': ${String(error)}`,
      );
    }
  }

  async invokeAsync(
    pluginId: string,
    action: string,
    requestTypeName: string,
    responseTypeName: string,
    value: ESObject,
    timeoutMs: number,
  ): Promise<ESObject> {
    const request: BridgeTypedValue = { typeName: requestTypeName, value };
    this.assertWireCall(pluginId, action, request, responseTypeName);
    const entry = this.lookup(pluginId);
    if (entry.plugin.execution !== "async") {
      throw new Error(
        `Bridge plugin '${pluginId}' is synchronous and must be called through bridgeInvokeSync`,
      );
    }

    const asyncPlugin: AsyncBridgePlugin = entry.plugin as AsyncBridgePlugin;
    const boundedTimeoutMs = clampTimeout(timeoutMs);
    const callState: BridgeCallState = { pluginId, cancelled: false, cancelListeners: [] };
    const cancellation = new Promise<BridgeTypedValue>((_resolve, reject) => {
      callState.rejectCancellation = reject;
    });
    this.activeCalls.push(callState);
    const operation = Promise.resolve()
      .then(async (): Promise<BridgeTypedValue> => {
        await this.ensureActive(entry, callState);
        this.assertCallActive(pluginId, action, callState, "before invocation");
        // ── Dispatch hooks (async path) ──
        // Cross-cutting hooks registered via registerDispatchHook (e.g. the
        // fault-injection plugin) run before invocation: a throw fails the
        // call, a returned Promise delays it.
        for (const hook of this.dispatchHooks) {
          await hook.onDispatchAsync(pluginId, action);
        }
        const result = await asyncPlugin.invokeAsync(
          action,
          request,
          this.callContext(pluginId, action, boundedTimeoutMs, callState),
        );
        this.assertCallActive(pluginId, action, callState, "after invocation");
        this.assertResponsePayload(pluginId, action, responseTypeName, result);
        return result;
      })
      .finally(() => {
        this.removeActiveCall(callState);
      });

    const result = await this.withTimeout(
      Promise.race([operation, cancellation]),
      boundedTimeoutMs,
      pluginId,
      action,
      (reason: Error) => {
        this.cancelCall(callState, reason);
      },
    );
    return result.value;
  }

  invokeSync(
    pluginId: string,
    action: string,
    requestTypeName: string,
    responseTypeName: string,
    value: ESObject,
  ): ESObject {
    const request: BridgeTypedValue = { typeName: requestTypeName, value };
    this.assertWireCall(pluginId, action, request, responseTypeName);
    const entry = this.lookup(pluginId);
    if (entry.plugin.execution !== "sync-main-thread") {
      throw new Error(
        `Bridge plugin '${pluginId}' is asynchronous and must be called through bridgeInvoke`,
      );
    }
    if (!this.requirementsReady(entry)) {
      throw new Error(
        `Synchronous bridge plugin '${pluginId}' is not ready: ${this.missingRequirements(entry).join(", ")}`,
      );
    }
    if (!entry.installed) {
      throw new Error(
        `Synchronous bridge plugin '${pluginId}' is still installing; invoke it from a later main-thread callback`,
      );
    }

    const syncPlugin: MainThreadSyncBridgePlugin = entry.plugin as MainThreadSyncBridgePlugin;
    const syncCallState: BridgeCallState = {
      pluginId,
      cancelled: false,
      cancelListeners: [],
    };
    // ── Dispatch hooks (sync path) ──
    // Same cross-cutting hooks as the async path, sync member: a throw fails
    // the call. The sync member cannot delay — see BridgeDispatchHook.
    for (const hook of this.dispatchHooks) {
      hook.onDispatchSync(pluginId, action);
    }
    const result = syncPlugin.invokeSync(
      action,
      request,
      this.callContext(pluginId, action, 0, syncCallState),
    );
    this.assertResponsePayload(pluginId, action, responseTypeName, result);
    return result.value;
  }

  dispatchComponentTouch(event: BridgeComponentTouchEvent): void {
    if (!this.abilityReady || this.closing || this.disposed) {
      return;
    }
    for (const entry of this.plugins.values()) {
      if (!entry.installed || entry.hookError !== undefined || !this.requirementsReady(entry)) {
        continue;
      }
      try {
        entry.plugin.onComponentTouch?.(event, this.pluginContext(entry.plugin.id));
      } catch (error) {
        console.error(
          `[BridgeHost:${this.moduleName}] plugin '${entry.plugin.id}' input hook failed: ${String(error)}`,
        );
      }
    }
  }

  /**
   * Forward a pre-IME key from MainPage to Rust through the attached lifecycle
   * channel (Eulogizethesun/tauri#109). Best-effort: a not-yet-active, closing
   * or disposed host drops the event; `onKeyEvent` is optional because an older
   * native `.so` does not provide it.
   */
  dispatchKeyEvent(event: KeyEventPayload): void {
    if (!this.abilityReady || this.closing || this.disposed) {
      return;
    }
    try {
      this.applicationLifecycle?.keyboardEventCallback.onKeyEvent?.(event);
    } catch (error) {
      console.error(`[BridgeHost:${this.moduleName}] key event forward failed: ${String(error)}`);
    }
  }

  dispatchCursorPosition(x: number, y: number): void {
    if (!this.abilityReady || this.closing || this.disposed) {
      return;
    }
    try {
      this.applicationLifecycle?.windowStageEventCallback.onCursorMove?.(x, y);
    } catch {
      // Cursor tracking is best-effort.
    }
  }

  private invokeNativeSync(
    pluginId: string,
    event: string,
    requestTypeName: string,
    responseTypeName: string,
    value: ESObject,
    cleanupPermit?: () => boolean,
  ): ESObject {
    const entry = this.plugins.get(pluginId);
    if (cleanupPermit === undefined) {
      this.assertActive();
    } else if (
      !cleanupPermit() ||
      !this.abilityReady ||
      this.disposed ||
      !(entry?.installed || entry?.installAttempted)
    ) {
      throw new Error("Plugin cleanup callback is outside its active hook scope");
    }
    if (
      !isBridgeIdentifier(pluginId) ||
      !isBridgeIdentifier(event) ||
      !isBridgeIdentifier(requestTypeName) ||
      !isBridgeIdentifier(responseTypeName)
    ) {
      throw new Error("Invalid main-thread bridge plugin id, event or type name");
    }
    this.assertTypedValue({ typeName: requestTypeName, value }, "main-thread request");
    const sink = this.mainThreadEventSink;
    if (sink === undefined) {
      throw new Error(
        "Main-thread event sink is unavailable because the native module did not attach its Rust bridge export",
      );
    }
    if (entry === undefined) {
      throw new Error(`Bridge plugin '${pluginId}' is not registered`);
    }
    if (cleanupPermit === undefined && entry.hookError !== undefined) {
      throw new Error(entry.hookError);
    }
    return sink(pluginId, event, requestTypeName, responseTypeName, value);
  }

  /** Returns no response when this host/plugin is outside an active Ability session. */
  invokeNativeSyncIfActive(
    pluginId: string,
    event: string,
    requestTypeName: string,
    responseTypeName: string,
    value: ESObject,
  ): ESObject | undefined {
    if (!this.abilityReady || this.closing || this.disposed || !this.plugins.has(pluginId)) {
      return undefined;
    }
    return this.invokeNativeSync(pluginId, event, requestTypeName, responseTypeName, value);
  }

  attachEventSink(
    mainThreadSink: BridgeMainThreadEventSink | undefined,
    lifecycleSink: BridgeLifecycleSink | undefined,
  ): number {
    this.assertActive();
    this.mainThreadEventSink = mainThreadSink;
    this.lifecycleSink = lifecycleSink;
    this.eventSinkToken += 1;
    return this.eventSinkToken;
  }

  detachEventSink(token?: number): void {
    if (token !== undefined && token !== this.eventSinkToken) {
      return;
    }
    this.mainThreadEventSink = undefined;
    this.lifecycleSink = undefined;
  }

  beginClosing(): void {
    if (this.closing || this.disposed) {
      return;
    }
    this.closing = true;
    const activeCalls = this.activeCalls.splice(0, this.activeCalls.length);
    for (const callState of activeCalls) {
      this.cancelCall(
        callState,
        new Error(`Bridge session '${this.sessionId}' is closing while a call is pending`),
      );
    }
    const activeHooks = this.activeHooks.slice();
    for (const hook of activeHooks) {
      hook.scope.cancel(
        new Error(
          `Bridge session '${this.sessionId}' is closing during plugin hook '${hook.label}'`,
        ),
      );
    }
    // NativeAbility dispatches Rust's destroy synchronously after this method.
    // Borrowed native edges must retire while that Rust session is still live.
    for (const entry of Array.from(this.plugins.values())) {
      if (!(entry.installed || entry.installAttempted) || !entry.plugin.onClosing) {
        continue;
      }
      let running = true;
      const permit = (): boolean =>
        running && !this.disposed && this.plugins.get(entry.plugin.id) === entry;
      const signal: TaskCancellationSignal = {
        isCancelled: (): boolean => !permit(),
        onCancel:
          (_listener: () => void): (() => void) =>
          (): void => {},
      };
      try {
        const result: ESObject = entry.plugin.onClosing(
          this.pluginHookContext(entry.plugin.id, signal, permit),
        ) as ESObject;
        if (result && typeof result.then === "function") {
          Promise.resolve(result).catch((error: Error): void => {
            console.error(
              `Plugin '${entry.plugin.id}' asynchronous closing failed: ${String(error)}`,
            );
          });
          throw new Error("onClosing must complete synchronously");
        }
      } catch (error) {
        console.error(`Plugin '${entry.plugin.id}' closing failed: ${String(error)}`);
      } finally {
        running = false;
      }
    }
    this.notifyContextChanged();
  }

  async dispose(): Promise<void> {
    if (this.disposePromise !== undefined) {
      await this.disposePromise;
      return;
    }
    this.beginClosing();
    this.disposePromise = this.enqueueLifecycle("dispose", async (): Promise<void> => {
      const entries = Array.from(this.plugins.values());
      await Promise.all(
        entries.map(async (entry: HostedPlugin): Promise<void> => await this.disposePlugin(entry)),
      );
      this.plugins.clear();
      this.mainThreadEventSink = undefined;
      this.lifecycleSink = undefined;
      this.applicationLifecycle = undefined;
      const pending = this.pendingComponent;
      if (pending !== undefined) {
        pending.cancelled = true;
      }
      this.pendingComponent = undefined;
      // Release keyed mounts first, then handle-owned nodes. The root FrameNode itself is owned
      // and disposed by this module's DefaultXComponent.
      const state = this.component ?? this.invalidatedComponent;
      if (state !== undefined) {
        this.disposeComponentState(state);
      }
      this.component = undefined;
      this.invalidatedComponent = undefined;
      this.abilityReady = false;
      this.uiContextReady = false;
      this.windowStage = undefined;
      this.windowStageReady = false;
      this.disposed = true;
      this.notifyContextChanged();
    });
    await this.disposePromise;
  }

  private async disposePlugin(entry: HostedPlugin): Promise<void> {
    try {
      if (entry.installing !== undefined) {
        try {
          await entry.installing;
        } catch {}
      }
      if (entry.installAttempted && entry.plugin.onDispose) {
        await this.runPluginHook(
          entry.plugin.id,
          "dispose",
          async (context: BridgePluginHookContext): Promise<void> => {
            await entry.plugin.onDispose!(context);
          },
          true,
        );
      }
    } catch (error) {
      console.error(
        `[BridgeHost:${this.moduleName}] plugin '${entry.plugin.id}' failed dispose: ${String(error)}`,
      );
    }
  }

  private async ensureActive(entry: HostedPlugin, callState?: BridgeCallState): Promise<void> {
    while (!this.requirementsReady(entry)) {
      this.assertCallStateActive(callState);
      await this.waitForContextChange(callState);
    }
    this.assertCallStateActive(callState);
    await this.activate(entry);
    this.assertCallStateActive(callState);
  }

  private async activateReadyPlugins(): Promise<void> {
    const entries = Array.from(this.plugins.values());
    const activations: Promise<void>[] = [];
    for (const entry of entries) {
      if (entry.installError !== undefined || entry.hookError !== undefined) {
        continue;
      }
      if (this.requirementsReady(entry)) {
        activations.push(this.activateReadyPlugin(entry));
      }
    }
    await Promise.all(activations);
  }

  private async activateReadyPlugin(entry: HostedPlugin): Promise<void> {
    try {
      await this.activate(entry);
    } catch (error) {
      console.error(
        `[BridgeHost:${this.moduleName}] plugin '${entry.plugin.id}' failed to install: ${String(error)}`,
      );
    }
  }

  private async activate(entry: HostedPlugin): Promise<void> {
    if (entry.installed) {
      return;
    }
    if (!this.requirementsReady(entry)) {
      return;
    }
    if (entry.installError !== undefined) {
      throw new Error(entry.installError);
    }
    if (entry.hookError !== undefined) {
      throw new Error(entry.hookError);
    }
    if (!entry.installing) {
      entry.installing = Promise.resolve()
        .then(async () => {
          entry.installAttempted = true;
          try {
            if (entry.plugin.onInstall) {
              await this.runPluginHook(
                entry.plugin.id,
                "install",
                async (context: BridgePluginHookContext): Promise<void> => {
                  await entry.plugin.onInstall!(context);
                },
              );
            }
            entry.installed = true;
            await this.replayLifecycle(entry);
          } catch (error) {
            if (!entry.installed) {
              entry.installError = `Bridge plugin '${entry.plugin.id}' install failed: ${String(error)}`;
            }
            throw new Error(String(error));
          }
        })
        .finally(() => {
          entry.installing = undefined;
        });
    }
    await entry.installing;
  }

  private async replayLifecycle(entry: HostedPlugin): Promise<void> {
    if (!entry.plugin.onLifecycle) {
      return;
    }
    for (const event of this.lifecycleHistory) {
      try {
        await this.runPluginHook(
          entry.plugin.id,
          `replay lifecycle '${event.kind}'`,
          async (context: BridgePluginHookContext): Promise<void> => {
            await entry.plugin.onLifecycle!(event, context);
          },
        );
      } catch (error) {
        this.recordHookFailure(entry, error);
        console.error(
          `[BridgeHost:${this.moduleName}] plugin '${entry.plugin.id}' failed replay lifecycle '${event.kind}': ${String(error)}`,
        );
        if (entry.hookError !== undefined) {
          return;
        }
      }
    }
  }

  private requirementsReady(entry: HostedPlugin): boolean {
    return this.missingRequirements(entry).length === 0;
  }

  private missingRequirements(entry: HostedPlugin): BridgeContextRequirement[] {
    const missing: BridgeContextRequirement[] = [];
    // Every plugin belongs to an Ability session, even when it declares no additional platform
    // objects. This also guarantees Rust sinks exist before the first onInstall callback.
    if (!this.abilityReady) {
      missing.push("ability");
    }
    for (const requirement of normalizedRequirements(entry.plugin.requires)) {
      if (requirement === "window-stage" && !this.windowStageReady) {
        missing.push(requirement);
      }
      if (requirement === "ui-context" && !this.uiContextReady) {
        missing.push(requirement);
      }
    }
    return missing;
  }

  private pluginContext(pluginId: string): BridgePluginContext {
    return {
      pluginId,
      sessionId: this.sessionId,
      abilityContext: this.abilityContext,
      isActive: (): boolean =>
        this.abilityReady && !this.closing && !this.disposed && this.pluginOperational(pluginId),
      getWindowStage: (): window.WindowStage => {
        if (this.windowStage === undefined) {
          throw new Error(`Bridge plugin '${pluginId}' requires a WindowStage that is not ready`);
        }
        return this.windowStage;
      },
      getWindow: (): window.Window => this.requireComponentWindow(this.requireComponent()),
      getUIContext: (): UIContext => this.requireUiContext(this.requireComponent()),
      getRootFrameNode: (): FrameNode => this.requireRootFrameNode(this.requireComponent()),
      getUnderlayFrameNode: (): FrameNode =>
        this.requireUnderlayRootFrameNode(this.requireComponent()),
      appendChild: (key: string, node: FrameNode, cleanup?: () => void): void =>
        this.appendChild(key, node, cleanup),
      removeChild: (key: string): void => this.removeChild(key),
      appendUnderlayChild: (key: string, node: FrameNode, cleanup?: () => void): void =>
        this.appendUnderlayChild(key, node, cleanup),
      removeUnderlayChild: (key: string): void => this.removeUnderlayChild(key),
      setSurfaceHitExclusions: (key: string, regions: BridgeSurfaceRegion[]): void =>
        this.setSurfaceHitExclusions(key, regions),
      clearSurfaceHitExclusions: (key: string): void => this.clearSurfaceHitExclusions(key),
      getFrameNode: (handle: number): FrameNode =>
        this.lookupNodeHandle(this.requireComponent(), handle, "context"),
      invokeNativeSync: (
        event: string,
        requestTypeName: string,
        responseTypeName: string,
        value: ESObject,
      ): ESObject =>
        this.invokeNativeSync(pluginId, event, requestTypeName, responseTypeName, value),
      invokeNativeSyncProcessWide: (
        event: string,
        requestTypeName: string,
        responseTypeName: string,
        value: ESObject,
      ): ESObject[] =>
        BridgeHostRegistry.invokeNativeSyncProcessWide(
          pluginId,
          event,
          requestTypeName,
          responseTypeName,
          value,
        ),
      registerDispatchHook: (hook: BridgeDispatchHook): void =>
        this.registerDispatchHook(pluginId, hook),
    };
  }

  /**
   * Adds a cross-cutting dispatch hook for this host. Idempotent per hook
   * instance; hooks are dropped with the host (session lifetime), so plugins
   * register in `onInstall` and never unregister.
   */
  private registerDispatchHook(ownerPluginId: string, hook: BridgeDispatchHook): void {
    if (this.dispatchHooks.includes(hook)) {
      return;
    }
    if (this.closing || this.disposed) {
      throw new Error(
        `Bridge plugin '${ownerPluginId}' cannot register a dispatch hook on a closing host`,
      );
    }
    this.dispatchHooks.push(hook);
  }

  private callContext(
    pluginId: string,
    action: string,
    timeoutMs: number,
    callState: BridgeCallState,
  ): BridgeCallContext {
    const context = this.pluginContext(pluginId);
    return {
      pluginId,
      sessionId: this.sessionId,
      abilityContext: this.abilityContext,
      action,
      timeoutMs,
      isActive: (): boolean =>
        !this.closing &&
        !this.disposed &&
        !callState.cancelled &&
        this.pluginRequirementsReady(pluginId),
      isCancelled: (): boolean => this.closing || this.disposed || callState.cancelled,
      onCancel: (listener: () => void): (() => void) =>
        this.subscribeCancellation(callState, listener),
      getWindowStage: (): window.WindowStage => context.getWindowStage(),
      getWindow: (): window.Window => context.getWindow(),
      getUIContext: (): UIContext => context.getUIContext(),
      getRootFrameNode: (): FrameNode => context.getRootFrameNode(),
      getUnderlayFrameNode: (): FrameNode => context.getUnderlayFrameNode(),
      appendChild: (key: string, node: FrameNode, cleanup?: () => void): void =>
        context.appendChild(key, node, cleanup),
      removeChild: (key: string): void => context.removeChild(key),
      appendUnderlayChild: (key: string, node: FrameNode, cleanup?: () => void): void =>
        context.appendUnderlayChild(key, node, cleanup),
      removeUnderlayChild: (key: string): void => context.removeUnderlayChild(key),
      setSurfaceHitExclusions: (key: string, regions: BridgeSurfaceRegion[]): void =>
        context.setSurfaceHitExclusions(key, regions),
      clearSurfaceHitExclusions: (key: string): void => context.clearSurfaceHitExclusions(key),
      getFrameNode: (handle: number): FrameNode => context.getFrameNode(handle),
      invokeNativeSync: (
        event: string,
        requestTypeName: string,
        responseTypeName: string,
        value: ESObject,
      ): ESObject =>
        this.invokeNativeSync(pluginId, event, requestTypeName, responseTypeName, value),
      invokeNativeSyncProcessWide: (
        event: string,
        requestTypeName: string,
        responseTypeName: string,
        value: ESObject,
      ): ESObject[] =>
        context.invokeNativeSyncProcessWide(event, requestTypeName, responseTypeName, value),
      registerDispatchHook: (hook: BridgeDispatchHook): void =>
        this.registerDispatchHook(pluginId, hook),
    };
  }

  // Shared builder for the cancellable-context family (issue #87 minor-5): the
  // platform members are delegated from a base pluginContext, the three
  // cancellation members are injected — pluginHookContext used to duplicate all
  // of this field-by-field. (callContext keeps its own literal: ArkTS forbids
  // assigning a BridgePluginHookContext value to the BridgeCallContext return
  // type, so its extra action/timeoutMs members rule out the factory.)
  private cancellableContext(
    base: BridgePluginContext,
    isActive: () => boolean,
    isCancelled: () => boolean,
    onCancel: (listener: () => void) => () => void,
  ): BridgePluginHookContext {
    return {
      pluginId: base.pluginId,
      sessionId: base.sessionId,
      abilityContext: base.abilityContext,
      isActive,
      isCancelled,
      onCancel,
      getWindowStage: (): window.WindowStage => base.getWindowStage(),
      getWindow: (): window.Window => base.getWindow(),
      getUIContext: (): UIContext => base.getUIContext(),
      getRootFrameNode: (): FrameNode => base.getRootFrameNode(),
      getUnderlayFrameNode: (): FrameNode => base.getUnderlayFrameNode(),
      appendChild: (key: string, node: FrameNode, cleanup?: () => void): void =>
        base.appendChild(key, node, cleanup),
      removeChild: (key: string): void => base.removeChild(key),
      appendUnderlayChild: (key: string, node: FrameNode, cleanup?: () => void): void =>
        base.appendUnderlayChild(key, node, cleanup),
      removeUnderlayChild: (key: string): void => base.removeUnderlayChild(key),
      setSurfaceHitExclusions: (key: string, regions: BridgeSurfaceRegion[]): void =>
        base.setSurfaceHitExclusions(key, regions),
      clearSurfaceHitExclusions: (key: string): void => base.clearSurfaceHitExclusions(key),
      getFrameNode: (handle: number): FrameNode => base.getFrameNode(handle),
      invokeNativeSync: (
        event: string,
        requestTypeName: string,
        responseTypeName: string,
        value: ESObject,
      ): ESObject => base.invokeNativeSync(event, requestTypeName, responseTypeName, value),
      invokeNativeSyncProcessWide: (
        event: string,
        requestTypeName: string,
        responseTypeName: string,
        value: ESObject,
      ): ESObject[] =>
        base.invokeNativeSyncProcessWide(event, requestTypeName, responseTypeName, value),
      registerDispatchHook: (hook: BridgeDispatchHook): void =>
        this.registerDispatchHook(base.pluginId, hook),
    };
  }

  private pluginHookContext(
    pluginId: string,
    signal: TaskCancellationSignal,
    cleanupPermit?: () => boolean,
  ): BridgePluginHookContext {
    const base = this.pluginContext(pluginId);
    if (cleanupPermit !== undefined) {
      base.invokeNativeSync = (
        event: string,
        requestTypeName: string,
        responseTypeName: string,
        value: ESObject,
      ): ESObject =>
        this.invokeNativeSync(
          pluginId,
          event,
          requestTypeName,
          responseTypeName,
          value,
          cleanupPermit,
        );
    }
    return this.cancellableContext(
      base,
      (): boolean => base.isActive() && !signal.isCancelled(),
      (): boolean => signal.isCancelled() || this.disposed,
      (listener: () => void): (() => void) => signal.onCancel(listener),
    );
  }

  private async runPluginHook(
    pluginId: string,
    label: string,
    operation: (context: BridgePluginHookContext) => Promise<void>,
    teardown: boolean = false,
  ): Promise<void> {
    const scope = new CancellableTaskScope(
      `Bridge plugin '${pluginId}' hook '${label}'`,
      PLUGIN_HOOK_TIMEOUT_MS,
    );
    const activeHook: ActivePluginHook = {
      label,
      scope,
    };
    this.activeHooks.push(activeHook);
    let running = true;
    const owner = this.plugins.get(pluginId);
    try {
      await scope.run(async (signal: TaskCancellationSignal): Promise<void> => {
        const permit = teardown
          ? (): boolean => running && !signal.isCancelled() && this.plugins.get(pluginId) === owner
          : undefined;
        await operation(this.pluginHookContext(pluginId, signal, permit));
      });
    } catch (error) {
      if (scope.didTimeOut()) {
        throw new Error(`${PLUGIN_HOOK_TIMEOUT_PREFIX}${String(error)}`);
      }
      throw new Error(String(error));
    } finally {
      running = false;
      const index = this.activeHooks.indexOf(activeHook);
      if (index >= 0) {
        this.activeHooks.splice(index, 1);
      }
    }
  }

  private recordLifecycle(event: BridgeLifecycleEvent): void {
    const needsReplay = Array.from(this.plugins.values()).some(
      (entry: HostedPlugin): boolean =>
        !entry.installed && entry.installError === undefined && entry.hookError === undefined,
    );
    if (!needsReplay) {
      this.lifecycleHistory.splice(0, this.lifecycleHistory.length);
      return;
    }
    if (this.lifecycleHistory.length >= MAX_LIFECYCLE_HISTORY) {
      const evictableIndex = this.lifecycleHistory.findIndex(
        (recorded: BridgeLifecycleEvent): boolean =>
          recorded.kind === "configuration-updated" ||
          recorded.kind === "memory-level" ||
          recorded.kind === "window-stage-event",
      );
      if (evictableIndex >= 0) {
        this.lifecycleHistory.splice(evictableIndex, 1);
      } else {
        // Preserve the session's ability-create anchor when possible, but never let a long-lived
        // sequence of structural events turn the replay buffer into unbounded process state.
        this.lifecycleHistory.splice(this.lifecycleHistory.length > 1 ? 1 : 0, 1);
      }
    }
    this.lifecycleHistory.push(event);
  }

  private recordHookFailure(entry: HostedPlugin, error: ESObject): void {
    if (String(error).indexOf(PLUGIN_HOOK_TIMEOUT_PREFIX) < 0 || entry.hookError !== undefined) {
      return;
    }
    entry.hookError = `Bridge plugin '${entry.plugin.id}' was disabled after a lifecycle hook timeout: ${String(error)}`;
    for (const callState of this.activeCalls.slice()) {
      if (callState.pluginId === entry.plugin.id) {
        this.cancelCall(callState, new Error(entry.hookError));
      }
    }
  }

  private pluginOperational(pluginId: string): boolean {
    const entry = this.plugins.get(pluginId);
    return entry !== undefined && entry.hookError === undefined;
  }

  private notifyContextChanged(): void {
    const waiters = this.contextWaiters.splice(0, this.contextWaiters.length);
    for (const resolve of waiters) {
      resolve();
    }
  }

  private enqueueLifecycle(label: string, operation: () => Promise<void>): Promise<void> {
    return this.lifecycleQueue.enqueue(label, operation);
  }

  private notifyRustLifecycle(kind: string): void {
    const sink = this.lifecycleSink;
    if (sink === undefined) {
      return;
    }
    try {
      sink(kind);
    } catch (error) {
      console.error(
        `[BridgeHost:${this.moduleName}] Rust lifecycle '${kind}' failed: ${String(error)}`,
      );
    }
  }

  private pluginRequirementsReady(pluginId: string): boolean {
    const entry = this.plugins.get(pluginId);
    return entry !== undefined && entry.hookError === undefined && this.requirementsReady(entry);
  }

  private cancelCallsWithMissingContext(): void {
    for (const callState of this.activeCalls.slice()) {
      if (this.pluginRequirementsReady(callState.pluginId)) {
        continue;
      }
      this.cancelCall(
        callState,
        new Error(
          `Bridge plugin '${callState.pluginId}' lost its required context while a call was pending`,
        ),
      );
    }
  }

  private async waitForContextChange(callState?: BridgeCallState): Promise<void> {
    await new Promise<void>((resolve) => {
      let settled = false;
      let unsubscribe: () => void = (): void => {};
      const wake = (): void => {
        if (settled) {
          return;
        }
        settled = true;
        const index = this.contextWaiters.indexOf(wake);
        if (index >= 0) {
          this.contextWaiters.splice(index, 1);
        }
        unsubscribe();
        resolve();
      };
      this.contextWaiters.push(wake);
      if (callState !== undefined) {
        unsubscribe = this.subscribeCancellation(callState, wake);
      }
    });
  }

  private assertCallStateActive(callState?: BridgeCallState): void {
    if (this.closing || this.disposed) {
      throw new Error(`Bridge session '${this.sessionId}' is closing or already disposed`);
    }
    if (callState?.cancelled) {
      throw new Error(`Bridge call for session '${this.sessionId}' was cancelled`);
    }
  }

  private assertCallActive(
    pluginId: string,
    action: string,
    callState: BridgeCallState,
    phase: string,
  ): void {
    if (
      this.closing ||
      this.disposed ||
      callState.cancelled ||
      !this.pluginRequirementsReady(pluginId)
    ) {
      throw new Error(`Bridge call '${pluginId}.${action}' was cancelled ${phase}`);
    }
  }

  private cancelCall(callState: BridgeCallState, reason?: Error): void {
    if (callState.cancelled) {
      return;
    }
    callState.cancelled = true;
    const listeners = callState.cancelListeners.splice(0, callState.cancelListeners.length);
    for (const listener of listeners) {
      try {
        listener();
      } catch {
        // Cancellation is best-effort. One plugin listener must not block the rest.
      }
    }
    const rejectCancellation = callState.rejectCancellation;
    callState.rejectCancellation = undefined;
    if (rejectCancellation !== undefined) {
      rejectCancellation(reason ?? new Error("Bridge call was cancelled"));
    }
  }

  private subscribeCancellation(callState: BridgeCallState, listener: () => void): () => void {
    if (callState.cancelled || this.closing || this.disposed) {
      listener();
      return (): void => {};
    }
    callState.cancelListeners.push(listener);
    return (): void => {
      const index = callState.cancelListeners.indexOf(listener);
      if (index >= 0) {
        callState.cancelListeners.splice(index, 1);
      }
    };
  }

  private removeActiveCall(callState: BridgeCallState): void {
    const index = this.activeCalls.indexOf(callState);
    if (index >= 0) {
      this.activeCalls.splice(index, 1);
    }
  }

  private lookup(pluginId: string): HostedPlugin {
    this.assertActive();
    const entry = this.plugins.get(pluginId);
    if (!entry) {
      throw new Error(`Bridge plugin '${pluginId}' is not installed for '${this.moduleName}'`);
    }
    if (entry.hookError !== undefined) {
      throw new Error(entry.hookError);
    }
    return entry;
  }

  private assertWireCall(
    pluginId: string,
    action: string,
    request: BridgeTypedValue,
    responseTypeName: string,
  ): void {
    this.assertActive();
    if (!isBridgeIdentifier(pluginId) || !isBridgeIdentifier(action)) {
      throw new Error("Invalid bridge plugin id or action");
    }
    if (!isBridgeIdentifier(responseTypeName)) {
      throw new Error("Invalid bridge response type name");
    }
    this.assertTypedValue(request, "request");
  }

  private assertTypedValue(payload: BridgeTypedValue, role: string): void {
    if (!payload || !isBridgeIdentifier(payload.typeName)) {
      throw new Error(`Bridge ${role} must declare a valid type name`);
    }
    const value: ESObject = payload.value;
    if (value === undefined || typeof value === "function" || typeof value === "symbol") {
      throw new Error(`Bridge ${role} '${payload.typeName}' is not an N-API data value`);
    }
    // The size cap only applies to BARE top-level string/Uint8Array values.
    // Object payloads are deliberately exempt: actions like capture-webview return
    // a multi-hundred-KB base64 wrapped in an object ({ pngBase64, width, height }),
    // and the Rust side applies no equivalent cap.
    if (
      (typeof value === "string" || value instanceof Uint8Array) &&
      value.length > MAX_PAYLOAD_BYTES
    ) {
      throw new Error(`Bridge ${role} exceeds ${MAX_PAYLOAD_BYTES} bytes`);
    }
  }

  private assertResponsePayload(
    pluginId: string,
    action: string,
    responseTypeName: string,
    response: BridgeTypedValue,
  ): void {
    this.assertTypedValue(response, "response");
    if (response.typeName !== responseTypeName) {
      throw new Error(
        `Bridge plugin '${pluginId}.${action}' returned ${response.typeName}, expected ${responseTypeName}`,
      );
    }
  }

  private assertActive(): void {
    if (this.closing || this.disposed) {
      throw new Error(`Bridge session '${this.sessionId}' is closing or already disposed`);
    }
  }

  private validateFactory(factory: BridgePluginFactory): void {
    if (typeof factory.create !== "function") {
      throw new Error(`Invalid bridge plugin factory for module ${this.moduleName}`);
    }
  }

  private validatePlugin(plugin: BridgePlugin): void {
    if (!isBridgeIdentifier(plugin.id)) {
      throw new Error(`Invalid bridge plugin declaration for module ${this.moduleName}`);
    }
    const requirements = normalizedRequirements(plugin.requires);
    for (let index: number = 0; index < requirements.length; index++) {
      const requirement = requirements[index];
      if (
        requirement !== "ability" &&
        requirement !== "window-stage" &&
        requirement !== "ui-context"
      ) {
        throw new Error(`Invalid context requirement '${requirement}' for '${plugin.id}'`);
      }
      if (requirements.indexOf(requirement) !== index) {
        throw new Error(`Duplicate context requirement '${requirement}' for '${plugin.id}'`);
      }
    }
  }

  private validateDeclaration(declaration: BridgePluginDeclaration): void {
    if (
      !isBridgeIdentifier(declaration.id) ||
      (declaration.execution !== "async" && declaration.execution !== "sync-main-thread") ||
      !Array.isArray(declaration.requires)
    ) {
      throw new Error(`Invalid Rust bridge plugin declaration for '${this.moduleName}'`);
    }
    for (let index: number = 0; index < declaration.requires.length; index++) {
      const requirement = declaration.requires[index];
      if (
        requirement !== "ability" &&
        requirement !== "window-stage" &&
        requirement !== "ui-context"
      ) {
        throw new Error(`Invalid context requirement '${requirement}' for '${declaration.id}'`);
      }
      if (declaration.requires.indexOf(requirement) !== index) {
        throw new Error(`Duplicate context requirement '${requirement}' for '${declaration.id}'`);
      }
    }
  }

  private assertPluginDeclaration(
    plugin: BridgePlugin,
    declaration: BridgePluginDeclaration,
  ): void {
    if (plugin.execution !== declaration.execution) {
      throw new Error(
        `Bridge plugin '${plugin.id}' execution mismatch: Rust=${declaration.execution}, ArkTS=${plugin.execution}`,
      );
    }
    const arktsRequirements = normalizedRequirements(plugin.requires);
    const rustRequirements = normalizedRequirements(declaration.requires);
    if (
      arktsRequirements.length !== rustRequirements.length ||
      arktsRequirements.some(
        (requirement: BridgeContextRequirement, index: number): boolean =>
          requirement !== rustRequirements[index],
      )
    ) {
      throw new Error(
        `Bridge plugin '${plugin.id}' context mismatch: Rust=${rustRequirements.join(",")}, ArkTS=${arktsRequirements.join(",")}`,
      );
    }
  }

  private async withTimeout(
    operation: Promise<BridgeTypedValue>,
    timeoutMs: number,
    pluginId: string,
    action: string,
    onTimeout: (reason: Error) => void,
  ): Promise<BridgeTypedValue> {
    if (timeoutMs === 0) {
      return await operation;
    }
    let timer = 0;
    const timeout = new Promise<BridgeTypedValue>((_resolve, reject) => {
      timer = setTimeout(() => {
        const reason = new Error(
          `Bridge call '${pluginId}.${action}' timed out after ${timeoutMs}ms`,
        );
        onTimeout(reason);
        reject(reason);
      }, timeoutMs);
    });
    try {
      return await Promise.race([operation, timeout]);
    } finally {
      clearTimeout(timer);
    }
  }
}

/**
 * Session registry is transport plumbing only. It is keyed by a NativeAbility-created session
 * instead of a process-global Helper, so stale calls cannot reach a recreated ability instance.
 */
export class BridgeHostRegistry {
  private static readonly sessions: Map<string, Map<string, BridgeHost>> = new Map();
  /** One loaded native module may belong to only one active Ability session. */
  private static readonly moduleOwners: Map<string, string> = new Map();
  private static nextSession: number = 1;

  static prepare(
    moduleNames: string[],
    abilityContext: common.UIAbilityContext,
    factories: BridgePluginFactory[],
  ): string {
    const sessionId = `bridge-${Date.now()}-${BridgeHostRegistry.nextSession++}`;
    const hosts: Map<string, BridgeHost> = new Map();
    if (moduleNames.length === 0) {
      throw new Error("NativeAbility must declare at least one native module");
    }
    const requestedModules: Map<string, boolean> = new Map();
    for (const moduleName of moduleNames) {
      if (!isBridgeIdentifier(moduleName)) {
        throw new Error(`Invalid native module name '${moduleName}'`);
      }
      if (requestedModules.has(moduleName)) {
        throw new Error(`Native module '${moduleName}' is declared more than once for one Ability`);
      }
      requestedModules.set(moduleName, true);
      const owner = BridgeHostRegistry.moduleOwners.get(moduleName);
      if (owner !== undefined) {
        throw new Error(
          `Native module '${moduleName}' already belongs to active Ability session '${owner}'; use a distinct native module for another Ability`,
        );
      }
    }
    try {
      for (const moduleName of moduleNames) {
        const host = new BridgeHost(sessionId, moduleName, abilityContext, factories);
        hosts.set(moduleName, host);
      }
    } catch (error) {
      throw new Error(String(error));
    }
    BridgeHostRegistry.sessions.set(sessionId, hosts);
    for (const moduleName of moduleNames) {
      BridgeHostRegistry.moduleOwners.set(moduleName, sessionId);
    }
    return sessionId;
  }

  static async activateAbility(
    sessionId: string,
    moduleName: string,
    event: BridgeLifecycleEvent,
  ): Promise<void> {
    await BridgeHostRegistry.host(sessionId, moduleName).activateAbility(event);
  }

  static configurePlugins(
    sessionId: string,
    moduleName: string,
    declarations: BridgePluginDeclaration[],
  ): void {
    BridgeHostRegistry.host(sessionId, moduleName).configurePlugins(declarations);
  }

  static attachApplicationLifecycle(
    sessionId: string,
    moduleName: string,
    lifecycle: ApplicationLifecycle,
  ): void {
    BridgeHostRegistry.host(sessionId, moduleName).attachApplicationLifecycle(lifecycle);
  }

  static dispatchComponentTouch(
    sessionId: string,
    moduleName: string,
    event: BridgeComponentTouchEvent,
  ): void {
    BridgeHostRegistry.sessions.get(sessionId)?.get(moduleName)?.dispatchComponentTouch(event);
  }

  /**
   * Fire-and-forget pre-IME key forward for a loaded module. A stale session or
   * module name resolves to `undefined` and the event is dropped.
   */
  static dispatchKeyEvent(sessionId: string, moduleName: string, event: KeyEventPayload): void {
    BridgeHostRegistry.sessions.get(sessionId)?.get(moduleName)?.dispatchKeyEvent(event);
  }

  /**
   * Forwards screen-global `vp` cursor coordinates to every active module in
   * `sessionId` on API 12 fallback paths (skipped automatically on `api-15`+
   * windows where native `OH_NativeWindowManager_RegisterMouseEventFilter` is active).
   */
  static dispatchCursorPosition(sessionId: string, x: number, y: number): void {
    const hosts = BridgeHostRegistry.sessions.get(sessionId);
    if (!hosts) {
      return;
    }
    for (const host of hosts.values()) {
      host.dispatchCursorPosition(x, y);
    }
  }

  static async invokeAsync(
    sessionId: string,
    moduleName: string,
    pluginId: string,
    action: string,
    requestTypeName: string,
    responseTypeName: string,
    value: ESObject,
    timeoutMs: number,
  ): Promise<ESObject> {
    return await BridgeHostRegistry.host(sessionId, moduleName).invokeAsync(
      pluginId,
      action,
      requestTypeName,
      responseTypeName,
      value,
      timeoutMs,
    );
  }

  static invokeSync(
    sessionId: string,
    moduleName: string,
    pluginId: string,
    action: string,
    requestTypeName: string,
    responseTypeName: string,
    value: ESObject,
  ): ESObject {
    return BridgeHostRegistry.host(sessionId, moduleName).invokeSync(
      pluginId,
      action,
      requestTypeName,
      responseTypeName,
      value,
    );
  }

  /**
   * Broadcasts one named direct event to every active native module that registered `pluginId`.
   * This is intentionally process-wide for platform resources whose initialization is global.
   */
  static invokeNativeSyncProcessWide(
    pluginId: string,
    event: string,
    requestTypeName: string,
    responseTypeName: string,
    value: ESObject,
  ): ESObject[] {
    const responses: ESObject[] = [];
    for (const hosts of BridgeHostRegistry.sessions.values()) {
      for (const host of hosts.values()) {
        const response: ESObject | undefined = host.invokeNativeSyncIfActive(
          pluginId,
          event,
          requestTypeName,
          responseTypeName,
          value,
        );
        if (response !== undefined) {
          responses.push(response);
        }
      }
    }
    return responses;
  }

  static async setWindowStage(
    sessionId: string,
    moduleName: string,
    windowStage: window.WindowStage,
  ): Promise<void> {
    await BridgeHostRegistry.host(sessionId, moduleName).setWindowStage(windowStage);
  }

  static async clearWindowStage(sessionId: string, moduleName: string): Promise<void> {
    await BridgeHostRegistry.host(sessionId, moduleName).clearWindowStage();
  }

  static invalidateWindowStage(sessionId: string, moduleName: string): void {
    BridgeHostRegistry.sessions.get(sessionId)?.get(moduleName)?.invalidateWindowStage();
  }

  /** Binds the module to its one DefaultXComponent/root tree. */
  static async attachComponent(
    sessionId: string,
    moduleName: string,
    componentOwner: string,
    uiContext: UIContext,
    root: FrameNode,
    underlayRoot?: FrameNode,
    onSurfaceHitExclusions?: (regions: BridgeSurfaceRegion[]) => void,
  ): Promise<void> {
    await BridgeHostRegistry.host(sessionId, moduleName).attachComponent(
      componentOwner,
      uiContext,
      root,
      underlayRoot,
      onSurfaceHitExclusions,
    );
  }

  /** Unbinds the module's component. The root node itself is disposed by its owner. */
  static async detachComponent(
    sessionId: string,
    moduleName: string,
    componentOwner: string,
  ): Promise<void> {
    const host = BridgeHostRegistry.sessions.get(sessionId)?.get(moduleName);
    await host?.detachComponent(componentOwner);
  }

  static getComponentWindowBindingInfo(
    sessionId: string,
    moduleName: string,
  ): ComponentWindowBindingInfo {
    const host = BridgeHostRegistry.sessions.get(sessionId)?.get(moduleName);
    if (host === undefined) {
      return {
        bound: false,
        hasChannel: (_channel: ComponentWindowChannel): boolean => false,
      };
    }
    return host.getComponentWindowBindingInfo();
  }

  static async emitLifecycle(
    sessionId: string,
    moduleName: string,
    event: BridgeLifecycleEvent,
  ): Promise<void> {
    await BridgeHostRegistry.host(sessionId, moduleName).emitLifecycle(event);
  }

  static attachEventSink(
    sessionId: string,
    moduleName: string,
    mainThreadSink: BridgeMainThreadEventSink | undefined,
    lifecycleSink?: BridgeLifecycleSink,
  ): number {
    return BridgeHostRegistry.host(sessionId, moduleName).attachEventSink(
      mainThreadSink,
      lifecycleSink,
    );
  }

  static detachEventSink(sessionId: string, moduleName: string, token?: number): void {
    const host = BridgeHostRegistry.sessions.get(sessionId)?.get(moduleName);
    host?.detachEventSink(token);
  }

  static beginClosing(sessionId: string): void {
    const hosts = BridgeHostRegistry.sessions.get(sessionId);
    if (hosts === undefined) {
      return;
    }
    for (const host of hosts.values()) {
      host.beginClosing();
    }
  }

  static async dispose(sessionId: string): Promise<void> {
    const hosts = BridgeHostRegistry.sessions.get(sessionId);
    if (!hosts) {
      return;
    }
    BridgeHostRegistry.sessions.delete(sessionId);
    try {
      await BridgeHostRegistry.disposeHosts(hosts);
    } finally {
      for (const moduleName of hosts.keys()) {
        if (BridgeHostRegistry.moduleOwners.get(moduleName) === sessionId) {
          BridgeHostRegistry.moduleOwners.delete(moduleName);
        }
      }
      hosts.clear();
    }
  }

  private static host(sessionId: string, moduleName: string): BridgeHost {
    const host = BridgeHostRegistry.sessions.get(sessionId)?.get(moduleName);
    if (!host) {
      throw new Error(
        `No bridge host for module '${moduleName}'. NativeAbility may have been destroyed or is not hosting this XComponent.`,
      );
    }
    return host;
  }

  private static async disposeHosts(hosts: Map<string, BridgeHost>): Promise<void> {
    const values = Array.from(hosts.values());
    await Promise.all(values.map(async (host: BridgeHost): Promise<void> => await host.dispose()));
  }
}
