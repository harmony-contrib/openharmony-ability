import common from "@ohos.app.ability.common";
import { FrameNode } from "@ohos.arkui.node";
import { UIContext } from "@ohos.arkui.UIContext";
import window from "@ohos.window";
import {
  ApplicationLifecycle,
  BridgeComponentTouchEvent,
  BridgeLifecycleEvent,
  BridgePluginDeclaration,
  BridgePluginFactory,
  BridgeSurfaceRegion,
  KeyEventPayload,
  SubWindowOptions,
} from "../ability/type";
import { WindowRectSnapshot } from "../window/WindowEventTypes";
import { isBridgeIdentifier } from "./BridgeValidator";
import { ComponentWindowBindingInfo, ComponentWindowChannel } from "./BridgeComponentHost";
import {
  BridgeLifecycleSink,
  BridgeMainThreadEventSink,
  BridgeSessionHost,
  MAX_WINDOW_ID,
  WINDOW_ID_BASE_STRIDE,
} from "./BridgeSessionHost";
import { ProcessInitializer } from "../ability/ProcessInitializer";
import { WindowManager } from "../window/WindowManager";

export type { ComponentWindowBindingInfo, ComponentWindowChannel };
const MAX_WINDOW_ID_MODULE_INDEX = Math.floor(
  (MAX_WINDOW_ID - WINDOW_ID_BASE_STRIDE) / WINDOW_ID_BASE_STRIDE,
);

/**
 * Internal session registry (NOT exported from `native_ability/index.ets`).
 * Keyed by a NativeAbility-created session so stale calls cannot reach a recreated Ability.
 */
export class BridgeHostRegistry {
  private static readonly sessions: Map<string, Map<string, BridgeSessionHost>> = new Map();
  private static readonly moduleOwners: Map<string, string> = new Map();
  private static readonly sessionPrimaryWindowIds: Map<string, number> = new Map();
  private static readonly sessionRebindTokens: Map<string, number> = new Map();
  private static nextRebindToken: number = 1;
  private static readonly sessionWindowRangeClosingListeners: Set<
    (minWindowId: number, maxWindowId: number) => void
  > = new Set();
  private static nextSession: number = 1;
  private static nextModuleIndex: number = 0;
  private static processExiting: boolean = false;

  static prepare(
    moduleNames: string[],
    abilityContext: common.UIAbilityContext,
    factories: BridgePluginFactory[],
    initialWantUri: string = "",
    findWindow?: (name: string) => window.Window,
  ): string {
    const sessionId = `bridge-${Date.now()}-${BridgeHostRegistry.nextSession++}`;
    const hosts: Map<string, BridgeSessionHost> = new Map();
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
    if (BridgeHostRegistry.nextModuleIndex + moduleNames.length - 1 > MAX_WINDOW_ID_MODULE_INDEX) {
      throw new Error(
        `Window ID range exhausted: cannot allocate a unique windowIdBase within 0..${MAX_WINDOW_ID}`,
      );
    }
    const processWideSync = (
      pluginId: string,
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
      );
    for (const moduleName of moduleNames) {
      const windowIdBase = BridgeHostRegistry.nextModuleIndex++ * WINDOW_ID_BASE_STRIDE;
      hosts.set(
        moduleName,
        new BridgeSessionHost(
          sessionId,
          moduleName,
          abilityContext,
          factories,
          processWideSync,
          initialWantUri,
          windowIdBase,
          findWindow,
        ),
      );
    }
    BridgeHostRegistry.sessions.set(sessionId, hosts);
    BridgeHostRegistry.sessionPrimaryWindowIds.set(sessionId, 0);
    for (const moduleName of moduleNames) {
      BridgeHostRegistry.moduleOwners.set(moduleName, sessionId);
    }
    return sessionId;
  }

  static setLatestWantUri(sessionId: string, uri: string): void {
    const hosts = BridgeHostRegistry.sessions.get(sessionId);
    if (!hosts) return;
    for (const host of hosts.values()) host.setLatestWantUri(uri);
  }

  static getWindowIdBase(sessionId: string, moduleName: string): number {
    return BridgeHostRegistry.host(sessionId, moduleName).windowIdBase;
  }

  static ownsManagedWindowId(sessionId: string, windowId: number): boolean {
    if (!sessionId) {
      return false;
    }
    const hosts = BridgeHostRegistry.sessions.get(sessionId);
    if (!hosts) {
      return false;
    }
    for (const host of hosts.values()) {
      if (host.ownsManagedWindowId(windowId)) {
        return true;
      }
    }
    return false;
  }

  static isSessionWindowActive(sessionId: string, windowId: number): boolean {
    if (!sessionId) {
      return false;
    }
    const hosts = BridgeHostRegistry.sessions.get(sessionId);
    if (!hosts) {
      return false;
    }
    for (const host of hosts.values()) {
      if (host.isLive() && host.ownsManagedWindowId(windowId)) {
        return true;
      }
    }
    return false;
  }

  static isWindowIntakePending(windowId: number): boolean {
    if (!Number.isSafeInteger(windowId) || windowId <= 0 || windowId > MAX_WINDOW_ID) {
      return false;
    }
    for (const hosts of BridgeHostRegistry.sessions.values()) {
      for (const host of hosts.values()) {
        if (host.ownsManagedWindowId(windowId)) {
          return host.isWindowIntakePending(windowId);
        }
      }
    }
    return false;
  }

  static markWindowIntakeComplete(windowId: number): void {
    if (!Number.isSafeInteger(windowId) || windowId <= 0 || windowId > MAX_WINDOW_ID) {
      return;
    }
    for (const hosts of BridgeHostRegistry.sessions.values()) {
      for (const host of hosts.values()) {
        if (host.ownsManagedWindowId(windowId)) {
          host.markWindowIntakeComplete(windowId);
          return;
        }
      }
    }
  }

  static onSessionWindowRangeClosing(
    listener: (minWindowId: number, maxWindowId: number) => void,
  ): () => void {
    BridgeHostRegistry.sessionWindowRangeClosingListeners.add(listener);
    return (): void => {
      BridgeHostRegistry.sessionWindowRangeClosingListeners.delete(listener);
    };
  }

  static findActiveSessionIdForModule(moduleName: string): string {
    const normalized = moduleName.trim();
    if (!normalized) {
      return "";
    }
    const sessionId = BridgeHostRegistry.moduleOwners.get(normalized);
    if (!sessionId) {
      return "";
    }
    const host = BridgeHostRegistry.sessions.get(sessionId)?.get(normalized);
    return host !== undefined && host.isLive() ? sessionId : "";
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

  static getApplicationLifecycle(
    sessionId: string,
    moduleName: string,
  ): ApplicationLifecycle | undefined {
    return BridgeHostRegistry.sessions.get(sessionId)?.get(moduleName)?.getApplicationLifecycle();
  }

  static dispatchComponentTouch(
    sessionId: string,
    moduleName: string,
    event: BridgeComponentTouchEvent,
  ): void {
    BridgeHostRegistry.sessions.get(sessionId)?.get(moduleName)?.dispatchComponentTouch(event);
  }

  static dispatchKeyEvent(sessionId: string, moduleName: string, event: KeyEventPayload): void {
    BridgeHostRegistry.sessions.get(sessionId)?.get(moduleName)?.dispatchKeyEvent(event);
  }

  static areAllSessionModulesTracked(
    sessionId: string,
    predicate: (moduleName: string) => boolean,
  ): boolean {
    const hosts = BridgeHostRegistry.sessions.get(sessionId);
    if (hosts === undefined || hosts.size === 0) {
      return false;
    }
    for (const moduleName of hosts.keys()) {
      if (!predicate(moduleName)) {
        return false;
      }
    }
    return true;
  }

  static dispatchCursorPosition(
    sessionId: string,
    x: number,
    y: number,
    skipModule?: (moduleName: string) => boolean,
  ): void {
    const hosts = BridgeHostRegistry.sessions.get(sessionId);
    if (!hosts) return;
    for (const moduleName of hosts.keys()) {
      if (skipModule?.(moduleName) === true) {
        continue;
      }
      hosts.get(moduleName)?.dispatchCursorPosition(x, y);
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
        if (!host.canInvokeNativeSync(pluginId)) {
          continue;
        }
        const response: ESObject = host.invokeNativeSyncForPlugin(
          pluginId,
          event,
          requestTypeName,
          responseTypeName,
          value,
        );
        if (response !== undefined) responses.push(response);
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

  static async rebindPrimary(
    sessionId: string,
    windowId: number,
    abilityContext: common.UIAbilityContext,
    windowStage: window.WindowStage,
  ): Promise<void> {
    const hosts = BridgeHostRegistry.sessions.get(sessionId);
    if (!hosts) return;
    const wid = Number(windowId);
    // Guard against a stale rebind racing a newer promotion: when a primary stage is known,
    // only the current primary may be rebound (the higher generation would otherwise win and
    // leave hosts pointing at a stage that is no longer primary).
    const wm = WindowManager.tryGetInstance();
    if (wm !== null) {
      const currentPrimary = wm.getPrimaryWindowId();
      if (currentPrimary >= 0 && currentPrimary !== wid) {
        console.warn(
          `[BridgeHostRegistry] rebindPrimary ignored: windowId=${wid} is not the current primary (primary=${currentPrimary}, session ${sessionId})`,
        );
        return;
      }
    }
    // Per-session promotion token: a newer rebindPrimary supersedes any in-flight older one, so
    // the older promotion cannot write its stage to a later host after a newer promotion started.
    const token = BridgeHostRegistry.nextRebindToken++;
    BridgeHostRegistry.sessionRebindTokens.set(sessionId, token);
    BridgeHostRegistry.sessionPrimaryWindowIds.set(sessionId, wid);
    for (const host of hosts.values()) {
      if (!BridgeHostRegistry.isRebindCurrent(sessionId, token, wid, wm)) {
        console.warn(
          `[BridgeHostRegistry] rebindPrimary aborted before host '${host.moduleName}': windowId=${wid} was superseded (session ${sessionId})`,
        );
        return;
      }
      await host.rebindPrimary(wid, abilityContext, windowStage);
      if (!BridgeHostRegistry.isRebindCurrent(sessionId, token, wid, wm)) {
        console.warn(
          `[BridgeHostRegistry] rebindPrimary aborted after host '${host.moduleName}': windowId=${wid} was superseded (session ${sessionId})`,
        );
        return;
      }
    }
  }

  private static isRebindCurrent(
    sessionId: string,
    token: number,
    windowId: number,
    wm: WindowManager | null,
  ): boolean {
    if (BridgeHostRegistry.sessionRebindTokens.get(sessionId) !== token) {
      return false;
    }
    if (!BridgeHostRegistry.isSessionActive(sessionId)) {
      return false;
    }
    if (wm !== null) {
      const currentPrimary = wm.getPrimaryWindowId();
      if (currentPrimary >= 0 && currentPrimary !== windowId) {
        return false;
      }
    }
    return true;
  }

  static getPrimaryWindowId(sessionId: string): number {
    if (!BridgeHostRegistry.sessions.has(sessionId)) {
      return -1;
    }
    return BridgeHostRegistry.sessionPrimaryWindowIds.get(sessionId) ?? 0;
  }

  static isSessionActive(sessionId: string): boolean {
    if (!sessionId) {
      return false;
    }
    const hosts = BridgeHostRegistry.sessions.get(sessionId);
    if (!hosts || hosts.size === 0) {
      return false;
    }
    for (const host of hosts.values()) {
      if (host.isLive()) {
        return true;
      }
    }
    return false;
  }

  static findActiveSessionId(): string {
    for (const sessionId of BridgeHostRegistry.sessions.keys()) {
      if (BridgeHostRegistry.isSessionActive(sessionId)) {
        return sessionId;
      }
    }
    return "";
  }

  /**
   * Process-level latch: the bridge session in this process has entered final teardown (explicit
   * exit / last UIAbility window destroyed). The Rust runtime is exiting or has exited and can
   * no longer host a new session, so a UIAbility instance the system creates in this same process
   * afterwards (e.g. the tray-menu click's unconditional startAbility racing the Quit teardown)
   * must terminate itself instead of initializing a new session against a dead runtime.
   * Deliberately one-way: there is no production release because the process is exiting; only
   * `resetProcessExitingForTest` clears it between test cases.
   */
  static markProcessExiting(): void {
    BridgeHostRegistry.processExiting = true;
  }

  static isProcessExiting(): boolean {
    return BridgeHostRegistry.processExiting;
  }

  /** Test-only reset for the process-level latch. */
  static resetProcessExitingForTest(): void {
    BridgeHostRegistry.processExiting = false;
  }

  static getSessionModuleNames(sessionId: string): string[] {
    const names: string[] = [];
    const hosts = BridgeHostRegistry.sessions.get(sessionId);
    if (hosts !== undefined) {
      for (const moduleName of hosts.keys()) {
        names.push(moduleName);
      }
    }
    for (const pair of BridgeHostRegistry.moduleOwners.entries()) {
      if (pair[1] === sessionId && names.indexOf(pair[0]) < 0) {
        names.push(pair[0]);
      }
    }
    return names;
  }

  /**
   * Session-level `createSubWindow` dispatch (D7): the binding no longer depends on the
   * NativeAbility instance that initialized the session, so surviving independent windows can
   * still create Float/independent windows after the main Ability is destroyed.
   */
  static createSubWindowForSession(
    sessionId: string,
    moduleName: string,
    config: SubWindowOptions,
  ): Promise<number> {
    if (!BridgeHostRegistry.isSessionActive(sessionId)) {
      console.warn(
        `[BridgeHost:${moduleName}] Ignoring createSubWindow for inactive session ${sessionId}`,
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
        console.error(
          `[BridgeHost:${moduleName}] createSubWindow failed (session ${sessionId}): ${String(e)}`,
        );
        return 0;
      },
    );
  }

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

  static async detachComponent(
    sessionId: string,
    moduleName: string,
    componentOwner: string,
  ): Promise<void> {
    await BridgeHostRegistry.sessions
      .get(sessionId)
      ?.get(moduleName)
      ?.detachComponent(componentOwner);
  }

  static getComponentWindowBindingInfo(
    sessionId: string,
    moduleName: string,
  ): ComponentWindowBindingInfo {
    const host = BridgeHostRegistry.sessions.get(sessionId)?.get(moduleName);
    if (host === undefined) {
      return { bound: false, hasChannel: (_channel: ComponentWindowChannel): boolean => false };
    }
    return host.getComponentWindowBindingInfo();
  }

  static hasComponentBoundToWindow(targetWindow: window.Window): boolean {
    for (const hosts of BridgeHostRegistry.sessions.values()) {
      for (const host of hosts.values()) {
        if (host.isComponentBoundToWindow(targetWindow)) {
          return true;
        }
      }
    }
    return false;
  }

  static needsComponentWindowRectRefresh(
    targetWindow: window.Window,
    snapshot: WindowRectSnapshot,
  ): boolean {
    for (const hosts of BridgeHostRegistry.sessions.values()) {
      for (const host of hosts.values()) {
        if (host.needsComponentWindowRectRefresh(targetWindow, snapshot)) {
          return true;
        }
      }
    }
    return false;
  }

  static refreshComponentWindowRect(
    targetWindow: window.Window,
    snapshot?: WindowRectSnapshot,
    isCurrent?: () => boolean,
  ): void {
    for (const hosts of BridgeHostRegistry.sessions.values()) {
      for (const host of hosts.values()) {
        if (isCurrent !== undefined && !isCurrent()) {
          return;
        }
        host.refreshComponentWindowRect(targetWindow, snapshot);
      }
    }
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
  ): void {
    BridgeHostRegistry.host(sessionId, moduleName).attachEventSink(mainThreadSink, lifecycleSink);
  }

  static beginClosing(sessionId: string): void {
    const hosts = BridgeHostRegistry.sessions.get(sessionId);
    if (hosts === undefined) return;
    for (const host of hosts.values()) host.beginClosing();
    BridgeHostRegistry.notifySessionWindowRangeClosing(hosts);
  }

  static async dispose(sessionId: string): Promise<void> {
    const hosts = BridgeHostRegistry.sessions.get(sessionId);
    if (!hosts) return;
    BridgeHostRegistry.sessions.delete(sessionId);
    BridgeHostRegistry.sessionPrimaryWindowIds.delete(sessionId);
    BridgeHostRegistry.sessionRebindTokens.delete(sessionId);
    // Release module ownership synchronously, before any await: a relaunch (D10 fallback) during
    // the in-flight dispose must be able to prepare a fresh session for the same module instead
    // of failing with "already belongs to active Ability session".
    for (const moduleName of hosts.keys()) {
      if (BridgeHostRegistry.moduleOwners.get(moduleName) === sessionId) {
        BridgeHostRegistry.moduleOwners.delete(moduleName);
      }
    }
    try {
      const values = Array.from(hosts.values());
      for (const host of values) {
        host.beginClosing();
      }
      BridgeHostRegistry.notifySessionWindowRangeClosing(hosts);
      await Promise.all(
        values.map(async (host: BridgeSessionHost): Promise<void> => await host.dispose()),
      );
    } finally {
      hosts.clear();
    }
  }

  private static notifySessionWindowRangeClosing(hosts: Map<string, BridgeSessionHost>): void {
    if (BridgeHostRegistry.sessionWindowRangeClosingListeners.size === 0) {
      return;
    }
    const listeners = Array.from(BridgeHostRegistry.sessionWindowRangeClosingListeners.values());
    for (const host of hosts.values()) {
      const minWindowId = host.windowIdRangeStart();
      const maxWindowId = host.windowIdRangeEnd();
      for (const listener of listeners) {
        try {
          listener(minWindowId, maxWindowId);
        } catch {}
      }
    }
  }

  private static host(sessionId: string, moduleName: string): BridgeSessionHost {
    const host = BridgeHostRegistry.sessions.get(sessionId)?.get(moduleName);
    if (!host) {
      throw new Error(
        `No bridge host for module '${moduleName}'. NativeAbility may have been destroyed or is not hosting this XComponent.`,
      );
    }
    return host;
  }
}
