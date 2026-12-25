import common from "@ohos.app.ability.common";
import { FrameNode } from "@ohos.arkui.node";
import { UIContext } from "@ohos.arkui.UIContext";
import window from "@ohos.window";
import {
  ApplicationLifecycle,
  AsyncBridgePlugin,
  BridgeComponentTouchEvent,
  BridgeDispatchHook,
  BridgeEmptyLifecyclePayload,
  BridgeLifecycleEvent,
  BridgePluginDeclaration,
  BridgePluginFactory,
  BridgeSurfaceRegion,
  BridgeTypedValue,
  KeyEventPayload,
  MainThreadSyncBridgePlugin,
} from "../ability/type";
import { WindowRectSnapshot } from "../window/WindowEventTypes";
import { SerialTaskQueue } from "../runtime/SerialTaskQueue";
import { CancellableTaskScope } from "../runtime/CancellableTaskScope";
import type { TaskCancellationSignal } from "../runtime/CancellableTaskScope";
import {
  assertResponsePayload,
  assertTypedValue,
  assertWireCallFormat,
  clampTimeout,
  isBridgeIdentifier,
} from "./BridgeValidator";
import { NodeSurfacePlugin } from "./NodeSurfacePlugin";
import { BridgeCallContextImpl } from "./BridgeContexts";
import {
  BridgeComponentHost,
  ComponentHostOwner,
  ComponentWindowBindingInfo,
} from "./BridgeComponentHost";
import { BridgePluginManager, PluginManagerHost } from "./BridgePluginManager";
import { WindowManager } from "../window/WindowManager";
import { MAIN_WINDOW_ID } from "../helper/constants";

export type BridgeMainThreadEventSink = (
  pluginId: string,
  event: string,
  requestTypeName: string,
  responseTypeName: string,
  value: ESObject,
) => ESObject;

export type BridgeLifecycleSink = (kind: string) => void;

type ProcessWideSyncDispatcher = (
  pluginId: string,
  event: string,
  requestTypeName: string,
  responseTypeName: string,
  value: ESObject,
) => ESObject[];

interface ActiveBridgeCall {
  pluginId: string;
  scope: CancellableTaskScope;
}

export const WINDOW_ID_BASE_STRIDE = 1_000_000;
export const MAX_WINDOW_ID = 0x7fffffff;

const SYNC_SIGNAL: TaskCancellationSignal = {
  isCancelled: (): boolean => false,
  onCancel:
    (_listener: () => void): (() => void) =>
    (): void => {},
};

/**
 * One module-scoped host. Coordinates context readiness, call dispatch/cancellation,
 * dispatch hooks, session-scoped want URIs, and the ArkTS-to-Rust N-API event port.
 */
export class BridgeSessionHost implements PluginManagerHost, ComponentHostOwner {
  readonly sessionId: string;
  readonly moduleName: string;
  readonly windowIdBase: number;
  readonly componentHost: BridgeComponentHost;

  private readonly pluginManager: BridgePluginManager;
  private readonly processWideSync: ProcessWideSyncDispatcher;
  private readonly contextWaiters: Array<() => void> = [];
  private readonly activeCalls: ActiveBridgeCall[] = [];
  private readonly dispatchHooks: BridgeDispatchHook[] = [];
  private readonly lifecycleQueue = new SerialTaskQueue((label: string, error: Error): void => {
    console.error(
      `[BridgeHost:${this.moduleName}] lifecycle operation '${label}' failed: ${String(error)}`,
    );
  });

  private mainThreadEventSink?: BridgeMainThreadEventSink;
  private lifecycleSink?: BridgeLifecycleSink;
  private primaryAbilityContext: common.UIAbilityContext;
  private windowStage?: window.WindowStage;
  private windowStageGeneration: number = 0;
  private windowStageClearPromise?: Promise<void>;
  private readonly activeDetachPromises: Map<string, Promise<void>> = new Map();
  private componentEpoch: number = 0;
  private readonly activeComponentEpochs: Map<string, number> = new Map();
  private abilityReady: boolean = false;
  private abilityLifecycleReady: boolean = false;
  private windowStageReady: boolean = false;
  private windowStageLifecycleReady: boolean = false;
  private uiContextReady: boolean = false;
  private uiContextLifecycleReady: boolean = false;
  private closing: boolean = false;
  private disposed: boolean = false;
  private disposePromise?: Promise<void>;
  private applicationLifecycle?: ApplicationLifecycle;
  private readonly initialWantUri: string;
  private latestWantUri: string;

  constructor(
    sessionId: string,
    moduleName: string,
    abilityContext: common.UIAbilityContext,
    pluginFactories: BridgePluginFactory[],
    processWideSync: ProcessWideSyncDispatcher,
    initialWantUri: string = "",
    windowIdBase: number = 0,
    findWindow?: (name: string) => window.Window,
  ) {
    this.sessionId = sessionId;
    this.moduleName = moduleName;
    this.windowIdBase = windowIdBase;
    this.primaryAbilityContext = abilityContext;
    this.processWideSync = processWideSync;
    this.initialWantUri = initialWantUri;
    this.latestWantUri = initialWantUri;
    this.componentHost = new BridgeComponentHost(this, findWindow);
    this.pluginManager = new BridgePluginManager(
      this,
      pluginFactories,
      new NodeSurfacePlugin(this.componentHost),
    );
  }

  get abilityContext(): common.UIAbilityContext {
    return this.primaryAbilityContext;
  }

  getPrimaryAbilityContext(): common.UIAbilityContext {
    return this.primaryAbilityContext;
  }

  configurePlugins(declarations: BridgePluginDeclaration[]): void {
    this.pluginManager.configure(declarations);
  }

  attachApplicationLifecycle(lifecycle: ApplicationLifecycle): void {
    this.assertActive();
    if (this.applicationLifecycle !== undefined) {
      throw new Error(`Native module '${this.moduleName}' already attached its Rust lifecycle`);
    }
    this.applicationLifecycle = lifecycle;
  }

  getApplicationLifecycle(): ApplicationLifecycle | undefined {
    return this.applicationLifecycle;
  }

  isLive(): boolean {
    return !this.closing && !this.disposed;
  }

  isAbilityReady(): boolean {
    return this.abilityReady;
  }

  isAbilityLifecycleReady(): boolean {
    return this.abilityReady && this.abilityLifecycleReady;
  }

  isWindowStageReady(): boolean {
    return this.windowStageReady;
  }

  isWindowStageLifecycleReady(): boolean {
    return this.windowStageReady && this.windowStageLifecycleReady;
  }

  isUiContextReady(): boolean {
    return this.uiContextReady;
  }

  isUiContextLifecycleReady(): boolean {
    return this.uiContextReady && this.uiContextLifecycleReady;
  }

  isDisposed(): boolean {
    return this.disposed;
  }

  isClosingOrDisposed(): boolean {
    return this.closing || this.disposed;
  }

  windowIdRangeStart(): number {
    return this.windowIdBase + 1;
  }

  windowIdRangeEnd(): number {
    return Math.min(this.windowIdBase + WINDOW_ID_BASE_STRIDE, MAX_WINDOW_ID);
  }

  ownsManagedWindowId(windowId: number): boolean {
    if (!Number.isSafeInteger(windowId) || windowId <= 0 || windowId > MAX_WINDOW_ID) {
      return false;
    }
    return windowId >= this.windowIdRangeStart() && windowId <= this.windowIdRangeEnd();
  }

  isWindowIntakePending(windowId: number): boolean {
    if (!this.isLive() || !this.ownsManagedWindowId(windowId)) {
      return false;
    }
    try {
      return (
        this.applicationLifecycle?.windowStageEventCallback.onIsWindowIntakePending?.(windowId) ===
        true
      );
    } catch {
      return false;
    }
  }

  markWindowIntakeComplete(windowId: number): void {
    if (!this.ownsManagedWindowId(windowId)) {
      return;
    }
    try {
      this.applicationLifecycle?.windowStageEventCallback.onWindowIntakeComplete?.(windowId);
    } catch {}
  }

  requestDetachComponent(owner: string): void {
    void this.detachComponent(owner);
  }

  setLatestWantUri(uri: string): void {
    this.latestWantUri = uri;
  }

  getInitialWantUri(): string {
    return this.initialWantUri;
  }

  getLatestWantUri(): string {
    return this.latestWantUri;
  }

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
    if (this.componentHost.hasActiveOrPendingComponent()) {
      throw new Error(
        `Native module '${this.moduleName}' is already bound to a DefaultXComponent; every component must use a distinct native module`,
      );
    }
    const pending = this.componentHost.beginPendingAttachment(
      componentOwner,
      uiContext,
      root,
      underlayRoot,
      onSurfaceHitExclusions,
    );
    return this.lifecycleQueue.enqueue("attach component", async (): Promise<void> => {
      if (pending.cancelled) {
        return;
      }
      this.assertActive();
      if (!this.windowStageReady) {
        throw new Error(
          `DefaultXComponent cannot attach without an active WindowStage for '${this.moduleName}'`,
        );
      }
      if (!this.componentHost.activatePendingAttachment(pending)) {
        return;
      }
      this.activeComponentEpochs.set(componentOwner, ++this.componentEpoch);
      this.uiContextReady = true;
      this.uiContextLifecycleReady = false;
      await this.pluginManager.deliverLifecycle({
        kind: "ui-context-ready",
        payload: new BridgeEmptyLifecyclePayload(),
      });
      if (this.uiContextReady && this.windowStageReady && this.isLive()) {
        this.uiContextLifecycleReady = true;
        this.notifyContextChanged();
        this.notifyRustLifecycle("ui-context-ready");
      }
    });
  }

  async detachComponent(componentOwner: string): Promise<void> {
    if (this.disposed) {
      return;
    }
    const pendingStatus = this.componentHost.cancelPendingIfOwner(componentOwner);
    if (pendingStatus === "cancelled") {
      await this.lifecycleQueue.enqueue("cancel component attachment", async () => {});
      return;
    }
    const attachedEpoch = this.activeComponentEpochs.get(componentOwner);
    if (attachedEpoch !== undefined && attachedEpoch !== this.componentEpoch) {
      // The component was invalidated by a stage loss or primary handoff (epoch bumped
      // synchronously in invalidateWindowStage). A late ArkUI release must not flip
      // readiness back to false after rebindPrimary.
      this.activeComponentEpochs.delete(componentOwner);
      return;
    }
    const state = this.componentHost.claimActiveComponentForOwner(componentOwner);
    if (state === undefined) {
      const inFlightDetach = this.activeDetachPromises.get(componentOwner);
      if (inFlightDetach !== undefined) {
        await inFlightDetach;
      }
      if (this.windowStageClearPromise !== undefined) {
        await this.windowStageClearPromise;
      }
      return;
    }
    this.uiContextReady = false;
    this.uiContextLifecycleReady = false;
    const detachPromise = this.lifecycleQueue.enqueue(
      "detach component",
      async (): Promise<void> => {
        await this.pluginManager.deliverLifecycle({
          kind: "ui-context-destroy",
          payload: new BridgeEmptyLifecyclePayload(),
        });
        this.componentHost.disposeComponentState(state);
        // ArkUI recycles the main page before onWindowStageDestroy runs, so during main-Ability
        // handoff this detach fires before the handoff op. Surviving independent UIAbility windows
        // keep their ArkWeb controllers alive, and Rust's `ui-context-destroy` handler clears the
        // attached controller state for the whole session, which silently drops IPC from those
        // windows. Skip the Rust notification while any independent window is alive; readiness
        // is restored by on_primary_stage_promoted during handoff.
        if (!this.hasLiveIndependentWindows()) {
          this.notifyRustLifecycle("ui-context-destroy");
        }
      },
    );
    this.activeDetachPromises.set(componentOwner, detachPromise);
    this.cancelCallsWithMissingContext();
    this.notifyContextChanged();
    try {
      await detachPromise;
    } finally {
      if (this.activeDetachPromises.get(componentOwner) === detachPromise) {
        this.activeDetachPromises.delete(componentOwner);
      }
    }
  }

  private hasLiveIndependentWindows(): boolean {
    const wm = WindowManager.tryGetInstance();
    return wm !== null && wm.hasLiveUIAbilityWindowsExcluding(MAIN_WINDOW_ID);
  }

  getComponentWindowBindingInfo(): ComponentWindowBindingInfo {
    return this.componentHost.getComponentWindowBindingInfo();
  }

  isComponentBoundToWindow(targetWindow: window.Window): boolean {
    return this.isLive() && this.componentHost.isBoundToWindow(targetWindow);
  }

  needsComponentWindowRectRefresh(
    targetWindow: window.Window,
    snapshot: WindowRectSnapshot,
  ): boolean {
    return this.isLive() && this.componentHost.needsWindowRectRefresh(targetWindow, snapshot);
  }

  refreshComponentWindowRect(targetWindow: window.Window, snapshot?: WindowRectSnapshot): void {
    if (!this.isLive()) {
      return;
    }
    this.componentHost.refreshWindowRectIfBound(targetWindow, snapshot);
  }

  async activateAbility(event: BridgeLifecycleEvent): Promise<void> {
    this.assertActive();
    if (!this.pluginManager.isConfigured()) {
      throw new Error(`Bridge plugins are not configured for '${this.moduleName}'`);
    }
    await this.lifecycleQueue.enqueue("ability-create", async (): Promise<void> => {
      this.assertActive();
      this.abilityReady = true;
      this.abilityLifecycleReady = false;
      await this.pluginManager.deliverLifecycle(event);
      if (this.abilityReady && this.isLive()) {
        this.abilityLifecycleReady = true;
        this.notifyContextChanged();
      }
    });
  }

  async setWindowStage(windowStage: window.WindowStage): Promise<void> {
    this.assertActive();
    const generation = ++this.windowStageGeneration;
    await this.lifecycleQueue.enqueue("window-stage-create", async (): Promise<void> => {
      this.assertActive();
      if (generation !== this.windowStageGeneration) {
        return;
      }
      this.windowStage = windowStage;
      this.windowStageReady = true;
      this.windowStageLifecycleReady = false;
      await this.pluginManager.deliverLifecycle({
        kind: "window-stage-create",
        payload: new BridgeEmptyLifecyclePayload(),
      });
      if (generation === this.windowStageGeneration && this.windowStageReady && this.isLive()) {
        this.windowStageLifecycleReady = true;
        this.notifyContextChanged();
      }
    });
  }

  async clearWindowStage(): Promise<void> {
    if (this.disposed) {
      return;
    }
    this.invalidateWindowStage();
    if (this.windowStageClearPromise !== undefined) {
      await this.windowStageClearPromise;
      return;
    }
    const state = this.componentHost.claimAnyComponentForStageClear();
    const clearPromise = this.lifecycleQueue.enqueue(
      "window-stage-destroy",
      async (): Promise<void> => {
        this.windowStageReady = false;
        this.windowStageLifecycleReady = false;
        if (state !== undefined) {
          await this.pluginManager.deliverLifecycle({
            kind: "ui-context-destroy",
            payload: new BridgeEmptyLifecyclePayload(),
          });
          this.componentHost.disposeComponentState(state);
        }
        await this.pluginManager.deliverLifecycle({
          kind: "window-stage-destroy",
          payload: new BridgeEmptyLifecyclePayload(),
        });
        this.windowStage = undefined;
      },
    );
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
    this.componentEpoch += 1;
    this.windowStageReady = false;
    this.windowStageLifecycleReady = false;
    this.windowStage = undefined;
    this.componentHost.invalidateForStageLoss();
    this.uiContextReady = false;
    this.uiContextLifecycleReady = false;
    this.cancelCallsWithMissingContext();
    this.notifyContextChanged();
  }

  /**
   * Rebinds this module host's primary context/stage after the main Ability is destroyed while
   * independent UIAbility windows survive (session handoff). Runs in the lifecycle queue after
   * clearWindowStage, delivering `window-stage-create` then `ui-context-ready` and restoring
   * uiContextReady/uiContextLifecycleReady. Rust readiness is promoted separately via
   * `on_primary_stage_promoted` from NativeAbility.handoffSession.
   */
  async rebindPrimary(
    windowId: number,
    abilityContext: common.UIAbilityContext,
    windowStage: window.WindowStage,
  ): Promise<void> {
    if (!this.isLive()) {
      return;
    }
    const generation = ++this.windowStageGeneration;
    await this.lifecycleQueue.enqueue("primary-stage-promoted", async (): Promise<void> => {
      if (!this.isLive() || generation !== this.windowStageGeneration) {
        return;
      }
      if (!this.isPromotedPrimaryCurrent(windowId)) {
        return;
      }
      this.primaryAbilityContext = abilityContext;
      this.windowStage = windowStage;
      this.windowStageReady = true;
      this.windowStageLifecycleReady = false;
      await this.pluginManager.deliverLifecycle({
        kind: "window-stage-create",
        payload: new BridgeEmptyLifecyclePayload(),
      });
      if (!this.isLive() || generation !== this.windowStageGeneration || !this.windowStageReady) {
        return;
      }
      if (!this.isPromotedPrimaryCurrent(windowId)) {
        return;
      }
      this.windowStageLifecycleReady = true;
      this.uiContextReady = true;
      this.uiContextLifecycleReady = false;
      await this.pluginManager.deliverLifecycle({
        kind: "ui-context-ready",
        payload: new BridgeEmptyLifecyclePayload(),
      });
      if (
        !this.isLive() ||
        generation !== this.windowStageGeneration ||
        !this.windowStageReady ||
        !this.uiContextReady
      ) {
        return;
      }
      if (!this.isPromotedPrimaryCurrent(windowId)) {
        return;
      }
      this.uiContextLifecycleReady = true;
      console.info(
        `[BridgeHost:${this.moduleName}] primary stage promoted to windowId=${windowId} (session ${this.sessionId})`,
      );
      this.notifyContextChanged();
    });
  }

  /**
   * Re-checks that the promoted window id is still the current primary before a queued rebind
   * task writes readiness/plugin lifecycle, so a stale promotion cannot overwrite a newer one.
   * `getPrimaryWindowId()` returns -1 when no primary stage remains (the last stage was
   * unregistered and the session is finalizing), so a queued rebind must not proceed either.
   */
  private isPromotedPrimaryCurrent(windowId: number): boolean {
    const wm = WindowManager.tryGetInstance();
    if (wm === null) {
      return true;
    }
    return wm.getPrimaryWindowId() === windowId;
  }

  async emitLifecycle(event: BridgeLifecycleEvent): Promise<void> {
    if (this.disposed) {
      return;
    }
    await this.lifecycleQueue.enqueue(event.kind, async (): Promise<void> => {
      await this.pluginManager.deliverLifecycle(event);
    });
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
    this.assertActive();
    assertWireCallFormat(pluginId, action, request, responseTypeName);
    const entry = this.pluginManager.lookupOperational(pluginId);
    if (entry.plugin.execution !== "async") {
      throw new Error(
        `Bridge plugin '${pluginId}' is synchronous and must be called through bridgeInvokeSync`,
      );
    }
    const asyncPlugin: AsyncBridgePlugin = entry.plugin as AsyncBridgePlugin;
    const boundedTimeoutMs = clampTimeout(timeoutMs);
    const scope = new CancellableTaskScope(`Bridge call '${pluginId}.${action}'`, boundedTimeoutMs);
    const activeCall: ActiveBridgeCall = { pluginId, scope };
    this.activeCalls.push(activeCall);
    try {
      const result = await scope.run<BridgeTypedValue>(
        async (signal: TaskCancellationSignal): Promise<BridgeTypedValue> => {
          await this.pluginManager.ensureActive(entry, signal);
          this.assertCallActive(pluginId, action, signal, "before invocation");
          for (const hook of this.dispatchHooks) {
            await hook.onDispatchAsync(pluginId, action);
            this.assertCallActive(pluginId, action, signal, "after dispatch hooks");
          }
          const callContext = new BridgeCallContextImpl(
            this,
            pluginId,
            action,
            boundedTimeoutMs,
            signal,
          );
          const response = await asyncPlugin.invokeAsync(action, request, callContext);
          this.assertCallActive(pluginId, action, signal, "after invocation");
          assertResponsePayload(pluginId, action, responseTypeName, response);
          return response;
        },
      );
      return result.value;
    } finally {
      const index = this.activeCalls.indexOf(activeCall);
      if (index >= 0) {
        this.activeCalls.splice(index, 1);
      }
    }
  }

  invokeSync(
    pluginId: string,
    action: string,
    requestTypeName: string,
    responseTypeName: string,
    value: ESObject,
  ): ESObject {
    const request: BridgeTypedValue = { typeName: requestTypeName, value };
    this.assertActive();
    assertWireCallFormat(pluginId, action, request, responseTypeName);
    const entry = this.pluginManager.lookupOperational(pluginId);
    if (entry.plugin.execution !== "sync-main-thread") {
      throw new Error(
        `Bridge plugin '${pluginId}' is asynchronous and must be called through bridgeInvoke`,
      );
    }
    if (!this.pluginManager.requirementsReady(entry)) {
      throw new Error(
        `Synchronous bridge plugin '${pluginId}' is not ready: ${this.pluginManager.missingRequirements(entry).join(", ")}`,
      );
    }
    if (!entry.installed) {
      throw new Error(
        `Synchronous bridge plugin '${pluginId}' is still installing; invoke it from a later main-thread callback`,
      );
    }
    const syncPlugin: MainThreadSyncBridgePlugin = entry.plugin as MainThreadSyncBridgePlugin;
    for (const hook of this.dispatchHooks) {
      hook.onDispatchSync(pluginId, action);
    }
    const callContext = new BridgeCallContextImpl(this, pluginId, action, 0, SYNC_SIGNAL);
    const result = syncPlugin.invokeSync(action, request, callContext);
    assertResponsePayload(pluginId, action, responseTypeName, result);
    return result.value;
  }

  dispatchComponentTouch(event: BridgeComponentTouchEvent): void {
    if (!this.abilityReady || this.closing || this.disposed) return;
    this.pluginManager.dispatchComponentTouch(event);
  }

  dispatchKeyEvent(event: KeyEventPayload): void {
    if (!this.abilityReady || this.closing || this.disposed) return;
    try {
      this.applicationLifecycle?.keyboardEventCallback.onKeyEvent?.(event);
    } catch (error) {
      console.error(`[BridgeHost:${this.moduleName}] key event forward failed: ${String(error)}`);
    }
  }

  dispatchCursorPosition(x: number, y: number): void {
    if (!this.abilityReady || this.closing || this.disposed) return;
    try {
      this.applicationLifecycle?.windowStageEventCallback.onCursorMove?.(x, y);
    } catch {}
  }

  isPluginActive(pluginId: string): boolean {
    const entry = this.pluginManager.get(pluginId);
    return (
      this.abilityReady &&
      !this.closing &&
      !this.disposed &&
      entry !== undefined &&
      entry.hookError === undefined
    );
  }

  isPluginCallActive(pluginId: string, cancelled: boolean): boolean {
    return (
      !this.closing &&
      !this.disposed &&
      !cancelled &&
      this.pluginManager.pluginRequirementsReady(pluginId)
    );
  }

  getWindowStageForPlugin(pluginId: string): window.WindowStage {
    if (this.windowStage !== undefined) {
      return this.windowStage;
    }
    const primaryStage = WindowManager.tryGetInstance()?.getPrimaryStage();
    if (primaryStage !== undefined) {
      return primaryStage;
    }
    throw new Error(`Bridge plugin '${pluginId}' requires a WindowStage that is not ready`);
  }

  getWindowForPlugin(pluginId: string): window.Window {
    if (this.componentHost.hasActiveComponent()) {
      return this.componentHost.getWindow();
    }
    const primaryWindow = WindowManager.tryGetInstance()?.getPrimaryWindow();
    if (primaryWindow !== undefined) {
      return primaryWindow;
    }
    throw new Error(`Bridge plugin '${pluginId}' requires a window that is not ready`);
  }

  invokeNativeSyncForPlugin(
    pluginId: string,
    event: string,
    requestTypeName: string,
    responseTypeName: string,
    value: ESObject,
    cleanupPermit?: () => boolean,
  ): ESObject {
    const entry = this.pluginManager.get(pluginId);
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
    assertTypedValue({ typeName: requestTypeName, value }, "main-thread request");
    if (this.mainThreadEventSink === undefined) {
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
    return this.mainThreadEventSink(pluginId, event, requestTypeName, responseTypeName, value);
  }

  invokeNativeSyncProcessWideForPlugin(
    pluginId: string,
    event: string,
    requestTypeName: string,
    responseTypeName: string,
    value: ESObject,
  ): ESObject[] {
    return this.processWideSync(pluginId, event, requestTypeName, responseTypeName, value);
  }

  registerDispatchHookForPlugin(ownerPluginId: string, hook: BridgeDispatchHook): void {
    if (this.dispatchHooks.includes(hook)) return;
    if (this.closing || this.disposed) {
      throw new Error(
        `Bridge plugin '${ownerPluginId}' cannot register a dispatch hook on a closing host`,
      );
    }
    this.dispatchHooks.push(hook);
  }

  canInvokeNativeSync(pluginId: string): boolean {
    return this.abilityReady && !this.closing && !this.disposed && this.pluginManager.has(pluginId);
  }

  attachEventSink(
    mainThreadSink: BridgeMainThreadEventSink | undefined,
    lifecycleSink: BridgeLifecycleSink | undefined,
  ): void {
    this.assertActive();
    this.mainThreadEventSink = mainThreadSink;
    this.lifecycleSink = lifecycleSink;
  }

  beginClosing(): void {
    if (this.closing || this.disposed) return;
    this.closing = true;
    for (const activeCall of this.activeCalls.splice(0, this.activeCalls.length)) {
      activeCall.scope.cancel(
        new Error(`Bridge session '${this.sessionId}' is closing while a call is pending`),
      );
    }
    this.pluginManager.cancelHooksAndRunClosing();
    this.notifyContextChanged();
  }

  async dispose(): Promise<void> {
    if (this.disposePromise !== undefined) {
      await this.disposePromise;
      return;
    }
    this.beginClosing();
    this.disposePromise = this.lifecycleQueue.enqueue("dispose", async (): Promise<void> => {
      await this.pluginManager.disposeAll();
      this.mainThreadEventSink = undefined;
      this.lifecycleSink = undefined;
      this.applicationLifecycle = undefined;
      this.componentHost.disposeAll();
      this.activeDetachPromises.clear();
      this.activeComponentEpochs.clear();
      this.abilityReady = false;
      this.abilityLifecycleReady = false;
      this.uiContextReady = false;
      this.uiContextLifecycleReady = false;
      this.windowStage = undefined;
      this.windowStageReady = false;
      this.windowStageLifecycleReady = false;
      this.disposed = true;
      this.notifyContextChanged();
    });
    await this.disposePromise;
  }

  assertActive(): void {
    if (this.closing || this.disposed) {
      throw new Error(`Bridge session '${this.sessionId}' is closing or already disposed`);
    }
  }

  cancelCallsForPlugin(pluginId: string, reason: Error): void {
    for (const activeCall of this.activeCalls.slice()) {
      if (activeCall.pluginId === pluginId) {
        activeCall.scope.cancel(reason);
      }
    }
  }

  async waitForContextChange(signal: TaskCancellationSignal): Promise<void> {
    await new Promise<void>((resolve) => {
      let settled = false;
      let unsubscribe: () => void = (): void => {};
      const wake = (): void => {
        if (settled) return;
        settled = true;
        const index = this.contextWaiters.indexOf(wake);
        if (index >= 0) this.contextWaiters.splice(index, 1);
        unsubscribe();
        resolve();
      };
      this.contextWaiters.push(wake);
      unsubscribe = signal.onCancel(wake);
    });
  }

  assertSignalActive(signal: TaskCancellationSignal): void {
    this.assertActive();
    if (signal.isCancelled()) {
      throw new Error(`Bridge call for session '${this.sessionId}' was cancelled`);
    }
  }

  private cancelCallsWithMissingContext(): void {
    for (const activeCall of this.activeCalls.slice()) {
      if (!this.pluginManager.pluginRequirementsReady(activeCall.pluginId)) {
        activeCall.scope.cancel(
          new Error(
            `Bridge plugin '${activeCall.pluginId}' lost its required context while a call was pending`,
          ),
        );
      }
    }
  }

  private notifyContextChanged(): void {
    for (const resolve of this.contextWaiters.splice(0, this.contextWaiters.length)) {
      resolve();
    }
  }

  private assertCallActive(
    pluginId: string,
    action: string,
    signal: TaskCancellationSignal,
    phase: string,
  ): void {
    if (
      this.closing ||
      this.disposed ||
      signal.isCancelled() ||
      !this.pluginManager.pluginRequirementsReady(pluginId)
    ) {
      throw new Error(`Bridge call '${pluginId}.${action}' was cancelled ${phase}`);
    }
  }

  private notifyRustLifecycle(kind: string): void {
    if (this.lifecycleSink === undefined) return;
    try {
      this.lifecycleSink(kind);
    } catch (error) {
      console.error(
        `[BridgeHost:${this.moduleName}] Rust lifecycle '${kind}' failed: ${String(error)}`,
      );
    }
  }
}
