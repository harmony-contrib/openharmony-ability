import { deviceInfo } from "@kit.BasicServicesKit";
import { FrameNode } from "@ohos.arkui.node";
import { UIContext } from "@ohos.arkui.UIContext";
import window from "@ohos.window";
import { WindowManager } from "../window/WindowManager";
import {
  WindowAvoidAreaEventWrap,
  WindowFocusEventWrap,
  WindowRectEventWrap,
  WindowRectSnapshot,
  WindowSizeEventWrap,
} from "../window/WindowEventTypes";
import {
  buildRectEventWrapFromSnapshot,
  cloneRect,
  cloneWindowRectSnapshot,
  readWindowAvoidAreas,
  readWindowRectSample,
  readWindowRectSnapshot,
  shouldEmitWindowRectLayoutRefresh,
  undefinedRectChangeReason,
} from "../window/WindowRectSampler";
import { getMenuBarPort } from "../components/MenuBarRegistry";
import { ApplicationLifecycle, BridgeSurfaceRegion } from "../ability/type";
import { isBridgeIdentifier } from "./BridgeValidator";
import { NodeSurfaceOperations } from "./NodeSurfacePlugin";

const MAX_NODE_HANDLE = 0xffffffff;

interface MountedChild {
  node: FrameNode;
  cleanup?: () => void;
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
  lastRectSnapshot?: WindowRectSnapshot;
  subscribedSize: boolean;
  subscribedRect: boolean;
  subscribedAvoidArea: boolean;
  subscribedKeyboard: boolean;
  subscribedWindowEvent: boolean;
  subscribedStatus: boolean;
  subscribedWillClose: boolean;
}

/** Node & window-observer state for this module's one attached `DefaultXComponent`. */
interface NodeEntry {
  node: FrameNode;
  windowId: number;
  root: boolean;
  parent?: FrameNode;
  parentHandle?: number;
  children: Set<number>;
  unregister?: () => void;
}

interface HostComponentState {
  owner: string;
  uiContext?: UIContext;
  rootFrameNode?: FrameNode;
  underlayRootFrameNode?: FrameNode;
  mountedChildren: Map<string, MountedChild>;
  mountedUnderlayChildren: Map<string, MountedChild>;
  surfaceHitExclusions: Map<string, BridgeSurfaceRegion[]>;
  onSurfaceHitExclusions?: (regions: BridgeSurfaceRegion[]) => void;
  nodeHandles: Map<number, NodeEntry>;
  windowBinding?: ComponentWindowBinding;
}

interface PendingComponentAttachment {
  state: HostComponentState;
  cancelled: boolean;
}

export interface ComponentHostOwner {
  readonly sessionId: string;
  readonly moduleName: string;
  assertActive(): void;
  isLive(): boolean;
  ownsManagedWindowId(windowId: number): boolean;
  hasRenderedSubWindow?(windowId: number): boolean;
  isWindowStageReady(): boolean;
  getApplicationLifecycle(): ApplicationLifecycle | undefined;
  requestDetachComponent(owner: string): void;
}

/**
 * Owns one native module's single `DefaultXComponent` root tree, opaque `ohos.node` handle table,
 * keyed child/underlay mounts, surface hit exclusions, and component-window event listeners.
 */
export class BridgeComponentHost implements NodeSurfaceOperations {
  private readonly owner: ComponentHostOwner;
  private readonly findWindow: (name: string) => window.Window;
  private readonly createNode: (context: UIContext) => FrameNode;
  private nextNodeHandle: number = 1;
  private component?: HostComponentState;
  private invalidatedComponent?: HostComponentState;
  private pendingComponent?: PendingComponentAttachment;

  constructor(
    owner: ComponentHostOwner,
    findWindow: (name: string) => window.Window = (name: string): window.Window =>
      window.findWindow(name),
    createNode: (context: UIContext) => FrameNode = (context: UIContext): FrameNode =>
      new FrameNode(context),
  ) {
    this.owner = owner;
    this.findWindow = findWindow;
    this.createNode = createNode;
  }

  hasActiveOrPendingComponent(): boolean {
    return this.component !== undefined || this.pendingComponent !== undefined;
  }

  beginPendingAttachment(
    componentOwner: string,
    uiContext: UIContext,
    root: FrameNode,
    underlayRoot?: FrameNode,
    onSurfaceHitExclusions?: (regions: BridgeSurfaceRegion[]) => void,
  ): PendingComponentAttachment {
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
      },
      cancelled: false,
    };
    this.pendingComponent = pending;
    return pending;
  }

  activatePendingAttachment(pending: PendingComponentAttachment): boolean {
    if (this.pendingComponent === pending) {
      this.pendingComponent = undefined;
    }
    if (pending.cancelled) {
      return false;
    }
    if (this.invalidatedComponent !== undefined) {
      const stale = this.invalidatedComponent;
      this.invalidatedComponent = undefined;
      this.disposeComponentState(stale);
    }
    this.attachComponentWindow(pending.state);
    this.component = pending.state;
    this.seedInitialWindowRect(pending.state);
    this.seedInitialWindowAvoidAreas(pending.state);
    this.seedInitialWindowStatus(pending.state);
    return this.component === pending.state && this.owner.isLive();
  }

  cancelPendingIfOwner(componentOwner: string): "none" | "mismatch" | "cancelled" {
    const pending = this.pendingComponent;
    if (pending === undefined) {
      return "none";
    }
    if (pending.state.owner !== componentOwner) {
      return "mismatch";
    }
    pending.cancelled = true;
    this.pendingComponent = undefined;
    return "cancelled";
  }

  claimActiveComponentForOwner(componentOwner: string): HostComponentState | undefined {
    const state =
      this.component ??
      (this.invalidatedComponent?.owner === componentOwner ? this.invalidatedComponent : undefined);
    if (state === undefined || state.owner !== componentOwner) {
      return undefined;
    }
    if (this.component === state) {
      this.component = undefined;
    }
    if (this.invalidatedComponent === state) {
      this.invalidatedComponent = undefined;
    }
    this.detachComponentWindow(state);
    return state;
  }

  claimAnyComponentForStageClear(): HostComponentState | undefined {
    const state = this.component ?? this.invalidatedComponent;
    this.component = undefined;
    this.invalidatedComponent = undefined;
    if (state !== undefined) {
      this.detachComponentWindow(state);
    }
    return state;
  }

  invalidateForStageLoss(): void {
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
  }

  disposeAll(): void {
    const pending = this.pendingComponent;
    if (pending !== undefined) {
      pending.cancelled = true;
    }
    this.pendingComponent = undefined;
    const state = this.component ?? this.invalidatedComponent;
    this.component = undefined;
    this.invalidatedComponent = undefined;
    if (state !== undefined) {
      this.disposeComponentState(state);
    }
  }

  disposeComponentState(state: HostComponentState): void {
    this.detachComponentWindow(state);
    if (state.surfaceHitExclusions.size > 0) {
      state.surfaceHitExclusions.clear();
      this.notifySurfaceHitExclusions(state);
    }
    this.disposeMountedMap(state.mountedChildren, state.rootFrameNode);
    this.disposeMountedMap(state.mountedUnderlayChildren, state.underlayRootFrameNode);
    for (const handle of Array.from(state.nodeHandles.keys())) {
      this.releaseNode(state, handle);
    }
  }

  private assertWindowNotDestroying(windowId: number): void {
    if (windowId !== 0 && WindowManager.tryGetInstance()?.isWindowDestroying(windowId) === true) {
      throw new Error(`Window ${windowId} is closing`);
    }
  }

  private targetRoot(state: HostComponentState, windowId: number): FrameNode {
    this.owner.assertActive();
    if (windowId === 0) {
      return this.requireRootFrameNode(state);
    }
    const allowed =
      this.owner.ownsManagedWindowId(windowId) ||
      this.owner.hasRenderedSubWindow?.(windowId) === true;
    if (!this.owner.isWindowStageReady() || !allowed) {
      throw new Error(`Window ${windowId} does not belong to this component`);
    }
    this.assertWindowNotDestroying(windowId);
    const root = WindowManager.getInstance().getComponentRoot(windowId);
    if (!root) {
      throw new Error(`Window ${windowId} has no attached component root`);
    }
    return root;
  }

  private findRootHandle(
    state: HostComponentState,
    windowId: number,
    root: FrameNode,
  ): number | undefined {
    for (const handle of state.nodeHandles.keys()) {
      const entry = state.nodeHandles.get(handle)!;
      if (entry.root && entry.node === root && entry.windowId === windowId) {
        return handle;
      }
    }
    return undefined;
  }

  private registerNode(state: HostComponentState, entry: NodeEntry): number {
    if (this.nextNodeHandle > MAX_NODE_HANDLE) {
      throw new Error(
        `ohos.node handle range (1..=${MAX_NODE_HANDLE}) exhausted for '${this.owner.moduleName}'`,
      );
    }
    const handle = this.nextNodeHandle++;
    if (entry.windowId !== 0) {
      entry.unregister = WindowManager.getInstance().onRootDetached(entry.windowId, () =>
        this.releaseNode(state, handle),
      );
    }
    state.nodeHandles.set(handle, entry);
    return handle;
  }

  rootHandleFor(windowId: number): number {
    const state = this.requireComponent();
    const root = this.targetRoot(state, windowId);
    const existing = this.findRootHandle(state, windowId, root);
    if (existing !== undefined) {
      return existing;
    }
    const children: Set<number> = new Set();
    const handle = this.registerNode(state, {
      node: root,
      windowId: windowId,
      root: true,
      children,
    });
    for (const pair of state.nodeHandles.entries()) {
      const childHandle = pair[0];
      const child = pair[1];
      if (
        !child.root &&
        child.windowId === windowId &&
        child.parent === root &&
        child.parentHandle === undefined
      ) {
        child.parentHandle = handle;
        children.add(childHandle);
      }
    }
    return handle;
  }

  createContainerNode(windowId: number = 0): number {
    const state = this.requireComponent();
    if (windowId !== 0) {
      this.targetRoot(state, windowId);
    }
    const context =
      windowId === 0
        ? this.requireUiContext(state)
        : WindowManager.getInstance().getUIContext(windowId);
    if (!context) {
      throw new Error(`Window ${windowId} has no UIContext`);
    }
    const node = this.createNode(context);
    try {
      return this.registerNode(state, {
        node: node,
        windowId: windowId,
        root: false,
        children: new Set(),
      });
    } catch (error) {
      node.dispose();
      throw error as Error;
    }
  }

  private wouldCreateCycle(
    state: HostComponentState,
    parentHandle: number,
    childHandle: number,
  ): boolean {
    let current: number | undefined = parentHandle;
    const visited: Set<number> = new Set();
    while (current !== undefined) {
      if (current === childHandle) {
        return true;
      }
      if (visited.has(current)) {
        break;
      }
      visited.add(current);
      current = state.nodeHandles.get(current)?.parentHandle;
    }
    return false;
  }

  private untrackParent(state: HostComponentState, handle: number, entry: NodeEntry): void {
    if (entry.parentHandle !== undefined) {
      state.nodeHandles.get(entry.parentHandle)?.children.delete(handle);
      entry.parentHandle = undefined;
    }
    entry.parent = undefined;
  }

  appendChildByHandle(parentHandle: number, childHandle: number): void {
    const state = this.requireComponent();
    const parent = this.lookupNodeHandle(state, parentHandle, "append-child parent");
    const child = this.lookupNodeHandle(state, childHandle, "append-child child");
    if (child.root || parent.windowId !== child.windowId) {
      throw new Error("Cannot reparent a root or move a node across windows");
    }
    this.assertWindowNotDestroying(parent.windowId);
    if (this.wouldCreateCycle(state, parentHandle, childHandle)) {
      throw new Error("Cannot create a cycle in ohos.node hierarchy");
    }
    if (child.parent === parent.node) {
      if (child.parentHandle !== parentHandle) {
        if (child.parentHandle !== undefined) {
          state.nodeHandles.get(child.parentHandle)?.children.delete(childHandle);
        }
        child.parentHandle = parentHandle;
        parent.children.add(childHandle);
      }
      return;
    }
    if (child.parent !== undefined) {
      try {
        child.parent.removeChild(child.node);
      } catch {}
      this.untrackParent(state, childHandle, child);
    }
    this.appendFrameNode(parent.node, child.node, `append child handle '${childHandle}'`);
    child.parent = parent.node;
    child.parentHandle = parentHandle;
    parent.children.add(childHandle);
  }

  mountIntoRoot(handle: number): void {
    const state = this.requireComponent();
    const entry = this.lookupNodeHandle(state, handle, "mount-into-root");
    if (entry.root) {
      throw new Error("Cannot mount a borrowed root as a child");
    }
    const root = this.targetRoot(state, entry.windowId);
    const rootHandle = this.findRootHandle(state, entry.windowId, root);
    if (entry.parent === root) {
      if (rootHandle !== undefined && entry.parentHandle !== rootHandle) {
        if (entry.parentHandle !== undefined) {
          state.nodeHandles.get(entry.parentHandle)?.children.delete(handle);
        }
        entry.parentHandle = rootHandle;
        state.nodeHandles.get(rootHandle)?.children.add(handle);
      }
      return;
    }
    if (entry.parent !== undefined) {
      try {
        entry.parent.removeChild(entry.node);
      } catch {}
      this.untrackParent(state, handle, entry);
    }
    this.appendFrameNode(root, entry.node, `mount handle '${handle}' into module root`);
    entry.parent = root;
    if (rootHandle !== undefined) {
      entry.parentHandle = rootHandle;
      state.nodeHandles.get(rootHandle)?.children.add(handle);
    }
  }

  disposeNode(handle: number): void {
    const state = this.component;
    if (state?.nodeHandles.get(handle)?.root) {
      throw new Error("Cannot dispose a borrowed root");
    }
    if (state) {
      this.releaseNode(state, handle);
    }
  }

  private releaseNode(state: HostComponentState, handle: number): void {
    const entry = state.nodeHandles.get(handle);
    if (!entry) {
      return;
    }
    state.nodeHandles.delete(handle);
    if (entry.parentHandle !== undefined) {
      state.nodeHandles.get(entry.parentHandle)?.children.delete(handle);
      entry.parentHandle = undefined;
    }
    entry.unregister?.();
    const children = Array.from(entry.children);
    entry.children.clear();
    for (const childHandle of children) {
      this.releaseNode(state, childHandle);
    }
    if (entry.root) {
      return;
    }
    try {
      entry.parent?.removeChild(entry.node);
    } catch {}
    try {
      entry.node.dispose();
    } catch {}
  }

  getWindow(): window.Window {
    return this.requireComponentWindow(this.requireComponent());
  }

  getUIContext(): UIContext {
    return this.requireUiContext(this.requireComponent());
  }

  getRootFrameNode(): FrameNode {
    return this.requireRootFrameNode(this.requireComponent());
  }

  getUnderlayFrameNode(): FrameNode {
    return this.requireUnderlayRootFrameNode(this.requireComponent());
  }

  getFrameNode(handle: number, expectedWindowId?: number): FrameNode {
    const entry = this.lookupNodeHandle(this.requireComponent(), handle, "context");
    this.assertWindowNotDestroying(entry.windowId);
    if (expectedWindowId !== undefined && entry.windowId !== expectedWindowId) {
      throw new Error(
        `ohos.node handle '${handle}' belongs to window ${entry.windowId}, not window ${expectedWindowId}`,
      );
    }
    return entry.node;
  }

  getFrameNodeWindowId(handle: number): number {
    const entry = this.lookupNodeHandle(this.requireComponent(), handle, "context");
    this.assertWindowNotDestroying(entry.windowId);
    return entry.windowId;
  }

  appendChild(key: string, node: FrameNode, cleanup?: () => void): void {
    this.owner.assertActive();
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

  removeChild(key: string): void {
    const state = this.component;
    if (state === undefined) {
      return;
    }
    this.removeMountedEntry(state.mountedChildren, state.rootFrameNode, key);
  }

  appendUnderlayChild(key: string, node: FrameNode, cleanup?: () => void): void {
    this.owner.assertActive();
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

  removeUnderlayChild(key: string): void {
    const state = this.component;
    if (state === undefined) {
      return;
    }
    this.removeMountedEntry(state.mountedUnderlayChildren, state.underlayRootFrameNode, key);
  }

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

  getComponentWindowBindingInfo(): ComponentWindowBindingInfo {
    const state = this.component;
    const binding = state?.windowBinding;
    if (state === undefined || binding === undefined || !this.owner.isLive()) {
      return {
        bound: false,
        hasChannel: (_channel: ComponentWindowChannel): boolean => false,
      };
    }
    return {
      bound: true,
      window: binding.componentWindow,
      hasChannel: (channel: ComponentWindowChannel): boolean => {
        if (channel === "size") return binding.subscribedSize;
        if (channel === "rect") return binding.subscribedRect;
        if (channel === "avoid-area") return binding.subscribedAvoidArea;
        if (channel === "focus") return binding.subscribedWindowEvent;
        if (channel === "status") return binding.subscribedStatus;
        return binding.subscribedKeyboard;
      },
    };
  }

  private requireComponent(): HostComponentState {
    const state = this.component;
    if (state === undefined) {
      throw new Error(`Native module '${this.owner.moduleName}' has no attached DefaultXComponent`);
    }
    return state;
  }

  private lookupNodeHandle(state: HostComponentState, handle: number, role: string): NodeEntry {
    const node = state.nodeHandles.get(handle);
    if (!node) {
      throw new Error(`Unknown ohos.node handle '${handle}' for ${role}`);
    }
    return node;
  }

  private requireRootFrameNode(state: HostComponentState): FrameNode {
    const root = state.rootFrameNode;
    if (root === undefined) {
      throw new Error(`Bridge root FrameNode is not attached for '${this.owner.moduleName}'`);
    }
    return root;
  }

  private requireUnderlayRootFrameNode(state: HostComponentState): FrameNode {
    const root = state.underlayRootFrameNode;
    if (root === undefined) {
      throw new Error(
        `Bridge underlay root FrameNode is not attached for '${this.owner.moduleName}'`,
      );
    }
    return root;
  }

  private requireUiContext(state: HostComponentState): UIContext {
    const uiContext = state.uiContext;
    if (uiContext === undefined) {
      throw new Error(`Bridge session '${this.owner.sessionId}' has no UIContext`);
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
      throw new Error(`Native module '${this.owner.moduleName}' has no component Window`);
    }
    try {
      return this.findWindow(windowName);
    } catch (error) {
      throw new Error(
        `Unable to resolve Window '${windowName}' for native module '${this.owner.moduleName}': ${String(error)}`,
      );
    }
  }

  private appendFrameNode(parent: FrameNode, child: FrameNode, operation: string): void {
    try {
      parent.appendChild(child);
    } catch (error) {
      throw new Error(`Unable to ${operation}: ${String(error)}`);
    }
  }

  private removeMountedEntry(
    map: Map<string, MountedChild>,
    parent: FrameNode | undefined,
    key: string,
  ): void {
    const mounted = map.get(key);
    if (!mounted) {
      return;
    }
    map.delete(key);
    try {
      parent?.removeChild(mounted.node);
    } catch {}
    try {
      mounted.cleanup?.();
    } catch {}
  }

  private disposeMountedMap(map: Map<string, MountedChild>, parent: FrameNode | undefined): void {
    for (const key of Array.from(map.keys())) {
      this.removeMountedEntry(map, parent, key);
    }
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

  private attachComponentWindow(state: HostComponentState): void {
    if (this.owner.getApplicationLifecycle() === undefined) {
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
      this.component === state && state.windowBinding === binding && this.owner.isLive();

    binding.onSizeChange = (size: window.Size): void => {
      if (!isLive()) return;
      try {
        const wrapped: WindowSizeEventWrap = {
          windowId: 0,
          width: size.width,
          height: size.height,
        };
        this.owner.getApplicationLifecycle()?.windowStageEventCallback.onWindowSizeChange(wrapped);
      } catch {}
    };
    binding.onRectChange = (options: window.RectChangeOptions): void => {
      if (!isLive()) return;
      try {
        let recovered = false;
        let hasOwner = false;
        if (options.reason === window.RectChangeReason.RECOVER) {
          recovered = true;
          try {
            const wm = WindowManager.getInstance();
            recovered = wm.onSystemWindowRecover(componentWindow);
            hasOwner = wm.hasManagedRectRecoverOwner(componentWindow);
          } catch {}
        }
        const sample = readWindowRectSample(componentWindow);
        if (recovered && !hasOwner) {
          try {
            getMenuBarPort(componentWindow, sample.id, false)?.onMenubarVisibility(0, true);
          } catch {}
        }
        const wrapped = buildRectEventWrapFromSnapshot(
          0,
          options.reason,
          options.rect,
          sample.snapshot,
        );
        if (!isLive()) return;
        const lifecycle = this.owner.getApplicationLifecycle();
        if (lifecycle === undefined) return;
        binding.lastRectSnapshot = cloneWindowRectSnapshot(
          wrapped.rect,
          wrapped.drawable,
          sample.id,
        );
        lifecycle.windowStageEventCallback.onWindowRectChange(wrapped);
      } catch {}
    };
    binding.onAvoidAreaChange = (options: window.AvoidAreaOptions): void => {
      if (!isLive()) return;
      try {
        const wrapped: WindowAvoidAreaEventWrap = {
          windowId: 0,
          type: options.type,
          area: options.area,
        };
        this.owner.getApplicationLifecycle()?.windowStageEventCallback.onAvoidAreaChange(wrapped);
      } catch {}
    };
    binding.onKeyboardHeightChange = (height: number): void => {
      if (!isLive()) return;
      try {
        this.owner.getApplicationLifecycle()?.keyboardEventCallback.onKeyboardHeightChange(height);
      } catch {}
    };
    binding.onWindowEvent = (eventType: window.WindowEventType): void => {
      if (!isLive()) return;
      if (eventType === window.WindowEventType.WINDOW_DESTROYED) {
        this.owner.requestDetachComponent(state.owner);
        return;
      }
      if (
        eventType === window.WindowEventType.WINDOW_ACTIVE ||
        eventType === window.WindowEventType.WINDOW_INACTIVE ||
        eventType === window.WindowEventType.WINDOW_HIDDEN
      ) {
        try {
          WindowManager.tryGetInstance()?.notifyUnmanagedComponentWindowEvent(
            componentWindow,
            eventType,
          );
        } catch {}
      }
      if (
        eventType === window.WindowEventType.WINDOW_ACTIVE ||
        eventType === window.WindowEventType.WINDOW_INACTIVE
      ) {
        try {
          const cb =
            this.owner.getApplicationLifecycle()?.windowStageEventCallback.onWindowFocusChange;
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
      if (!isLive()) return;
      try {
        const cb =
          this.owner.getApplicationLifecycle()?.windowStageEventCallback.onWindowStatusChange;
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
        if (!isLive()) return false;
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
    const lifecycle = this.owner.getApplicationLifecycle();
    if (
      binding === undefined ||
      lifecycle === undefined ||
      this.component !== state ||
      !this.owner.isLive()
    ) {
      return;
    }
    try {
      const snapshot = readWindowRectSnapshot(binding.componentWindow);
      if (
        snapshot !== undefined &&
        this.component === state &&
        state.windowBinding === binding &&
        this.owner.isLive()
      ) {
        binding.lastRectSnapshot = cloneWindowRectSnapshot(
          snapshot.rect,
          snapshot.drawable,
          snapshot.id,
        );
        const wrapped: WindowRectEventWrap = {
          windowId: 0,
          reason: undefinedRectChangeReason(),
          rect: cloneRect(snapshot.rect),
          drawable: snapshot.drawable !== undefined ? cloneRect(snapshot.drawable) : undefined,
        };
        lifecycle.windowStageEventCallback.onWindowRectChange(wrapped);
      }
    } catch {}
  }

  isBoundToWindow(targetWindow: window.Window): boolean {
    return (
      this.component !== undefined &&
      this.component.windowBinding?.componentWindow === targetWindow &&
      this.owner.isLive()
    );
  }

  needsWindowRectRefresh(targetWindow: window.Window, snapshot: WindowRectSnapshot): boolean {
    const state = this.component;
    const binding = state?.windowBinding;
    const lifecycle = this.owner.getApplicationLifecycle();
    return (
      state !== undefined &&
      binding !== undefined &&
      binding.componentWindow === targetWindow &&
      lifecycle !== undefined &&
      this.owner.isLive() &&
      shouldEmitWindowRectLayoutRefresh(binding.lastRectSnapshot, snapshot)
    );
  }

  refreshWindowRectIfBound(
    targetWindow: window.Window,
    providedSnapshot?: WindowRectSnapshot,
  ): void {
    const state = this.component;
    const binding = state?.windowBinding;
    const lifecycle = this.owner.getApplicationLifecycle();
    if (
      state === undefined ||
      binding === undefined ||
      binding.componentWindow !== targetWindow ||
      lifecycle === undefined ||
      !this.owner.isLive()
    ) {
      return;
    }
    try {
      const snapshot = providedSnapshot ?? readWindowRectSnapshot(binding.componentWindow);
      if (
        snapshot === undefined ||
        this.component !== state ||
        state.windowBinding !== binding ||
        !this.owner.isLive()
      ) {
        return;
      }
      if (!shouldEmitWindowRectLayoutRefresh(binding.lastRectSnapshot, snapshot)) {
        return;
      }
      binding.lastRectSnapshot = cloneWindowRectSnapshot(
        snapshot.rect,
        snapshot.drawable,
        snapshot.id,
      );
      const wrapped: WindowRectEventWrap = {
        windowId: 0,
        reason: undefinedRectChangeReason(),
        rect: cloneRect(snapshot.rect),
        drawable: snapshot.drawable !== undefined ? cloneRect(snapshot.drawable) : undefined,
      };
      lifecycle.windowStageEventCallback.onWindowRectChange(wrapped);
    } catch {}
  }

  private seedInitialWindowAvoidAreas(state: HostComponentState): void {
    const binding = state.windowBinding;
    const lifecycle = this.owner.getApplicationLifecycle();
    if (
      binding === undefined ||
      lifecycle === undefined ||
      this.component !== state ||
      !this.owner.isLive()
    ) {
      return;
    }
    try {
      const snapshots = readWindowAvoidAreas(binding.componentWindow, true);
      for (const snap of snapshots) {
        if (this.component !== state || state.windowBinding !== binding || !this.owner.isLive()) {
          return;
        }
        const wrapped: WindowAvoidAreaEventWrap = {
          windowId: 0,
          type: snap.type,
          area: snap.area,
        };
        lifecycle.windowStageEventCallback.onAvoidAreaChange(wrapped);
      }
    } catch {}
  }

  private seedInitialWindowStatus(state: HostComponentState): void {
    const binding = state.windowBinding;
    const lifecycle = this.owner.getApplicationLifecycle();
    if (
      binding === undefined ||
      lifecycle === undefined ||
      this.component !== state ||
      !this.owner.isLive()
    ) {
      return;
    }
    const cb = lifecycle.windowStageEventCallback.onWindowStatusChange;
    if (typeof cb !== "function") {
      return;
    }
    try {
      const initialStatus = binding.componentWindow.getWindowStatus();
      if (
        initialStatus !== window.WindowStatusType.UNDEFINED &&
        this.component === state &&
        state.windowBinding === binding &&
        this.owner.isLive()
      ) {
        cb(0, initialStatus);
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
    try {
      WindowManager.tryGetInstance()?.notifyUnmanagedComponentWindowDetached(
        binding.componentWindow,
      );
    } catch {}
  }
}
