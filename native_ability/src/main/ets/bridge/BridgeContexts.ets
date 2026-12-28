import common from "@ohos.app.ability.common";
import { FrameNode } from "@ohos.arkui.node";
import { UIContext } from "@ohos.arkui.UIContext";
import window from "@ohos.window";
import {
  BridgeCallContext,
  BridgeDispatchHook,
  BridgePluginContext,
  BridgePluginHookContext,
  BridgeSurfaceRegion,
  KeyEventPayload,
} from "../ability/type";
import type { TaskCancellationSignal } from "../runtime/CancellableTaskScope";
import type { BridgeComponentHost } from "./BridgeComponentHost";

export interface BridgeContextHost {
  readonly sessionId: string;
  readonly abilityContext: common.UIAbilityContext;
  readonly componentHost: BridgeComponentHost;
  isPluginActive(pluginId: string): boolean;
  isPluginCallActive(pluginId: string, cancelled: boolean): boolean;
  isDisposed(): boolean;
  isClosingOrDisposed(): boolean;
  getWindowStageForPlugin(pluginId: string): window.WindowStage;
  invokeNativeSyncForPlugin(
    pluginId: string,
    event: string,
    requestTypeName: string,
    responseTypeName: string,
    value: ESObject,
    cleanupPermit?: () => boolean,
  ): ESObject;
  invokeNativeSyncProcessWideForPlugin(
    pluginId: string,
    event: string,
    requestTypeName: string,
    responseTypeName: string,
    value: ESObject,
  ): ESObject[];
  registerDispatchHookForPlugin(ownerPluginId: string, hook: BridgeDispatchHook): void;
  dispatchKeyEvent(event: KeyEventPayload): void;
  getInitialWantUri(): string;
  getLatestWantUri(): string;
  ownsManagedWindowId(windowId: number): boolean;
}

/**
 * Base class implementing `BridgePluginContext` for one plugin instance.
 * Callback members are arrow-function properties so detached references (such as
 * `callContext.onCancel` or `context.isActive`) retain their `this` binding.
 */
export class BaseBridgePluginContext implements BridgePluginContext {
  readonly pluginId: string;
  readonly sessionId: string;
  readonly abilityContext: common.UIAbilityContext;
  protected readonly host: BridgeContextHost;
  private readonly cleanupPermit?: () => boolean;

  constructor(host: BridgeContextHost, pluginId: string, cleanupPermit?: () => boolean) {
    this.host = host;
    this.pluginId = pluginId;
    this.sessionId = host.sessionId;
    this.abilityContext = host.abilityContext;
    this.cleanupPermit = cleanupPermit;
  }

  isActive = (): boolean => this.host.isPluginActive(this.pluginId);

  readonly getWindowStage = (): window.WindowStage =>
    this.host.getWindowStageForPlugin(this.pluginId);

  readonly getWindow = (): window.Window => this.host.componentHost.getWindow();

  readonly getUIContext = (): UIContext => this.host.componentHost.getUIContext();

  readonly getRootFrameNode = (): FrameNode => this.host.componentHost.getRootFrameNode();

  readonly getUnderlayFrameNode = (): FrameNode => this.host.componentHost.getUnderlayFrameNode();

  readonly appendChild = (key: string, node: FrameNode, cleanup?: () => void): void =>
    this.host.componentHost.appendChild(key, node, cleanup);

  readonly removeChild = (key: string): void => this.host.componentHost.removeChild(key);

  readonly appendUnderlayChild = (key: string, node: FrameNode, cleanup?: () => void): void =>
    this.host.componentHost.appendUnderlayChild(key, node, cleanup);

  readonly removeUnderlayChild = (key: string): void =>
    this.host.componentHost.removeUnderlayChild(key);

  readonly setSurfaceHitExclusions = (key: string, regions: BridgeSurfaceRegion[]): void =>
    this.host.componentHost.setSurfaceHitExclusions(key, regions);

  readonly clearSurfaceHitExclusions = (key: string): void =>
    this.host.componentHost.clearSurfaceHitExclusions(key);

  readonly getFrameNode = (handle: number, expectedWindowId?: number): FrameNode =>
    this.host.componentHost.getFrameNode(handle, expectedWindowId);

  readonly getFrameNodeWindowId = (handle: number): number =>
    this.host.componentHost.getFrameNodeWindowId(handle);

  readonly invokeNativeSync = (
    event: string,
    requestTypeName: string,
    responseTypeName: string,
    value: ESObject,
  ): ESObject =>
    this.host.invokeNativeSyncForPlugin(
      this.pluginId,
      event,
      requestTypeName,
      responseTypeName,
      value,
      this.cleanupPermit,
    );

  readonly invokeNativeSyncProcessWide = (
    event: string,
    requestTypeName: string,
    responseTypeName: string,
    value: ESObject,
  ): ESObject[] =>
    this.host.invokeNativeSyncProcessWideForPlugin(
      this.pluginId,
      event,
      requestTypeName,
      responseTypeName,
      value,
    );

  readonly registerDispatchHook = (hook: BridgeDispatchHook): void =>
    this.host.registerDispatchHookForPlugin(this.pluginId, hook);

  readonly forwardKeyEvent = (event: KeyEvent): void => {
    if (event.type !== KeyType.Down && event.type !== KeyType.Up) {
      return;
    }
    this.host.dispatchKeyEvent({
      keyCode: event.keyCode,
      action: event.type === KeyType.Down ? 0 : 1,
      deviceId: event.deviceId,
    });
  };

  readonly getInitialWantUri = (): string => this.host.getInitialWantUri();

  readonly getLatestWantUri = (): string => this.host.getLatestWantUri();

  readonly ownsManagedWindowId = (windowId: number): boolean =>
    this.host.ownsManagedWindowId(windowId);
}

/**
 * Bounded hook execution context (`onInstall`, `onLifecycle`, `onClosing`, `onDispose`).
 */
export class BridgePluginHookContextImpl
  extends BaseBridgePluginContext
  implements BridgePluginHookContext
{
  protected readonly signal: TaskCancellationSignal;

  constructor(
    host: BridgeContextHost,
    pluginId: string,
    signal: TaskCancellationSignal,
    cleanupPermit?: () => boolean,
  ) {
    super(host, pluginId, cleanupPermit);
    this.signal = signal;
    this.isActive = (): boolean =>
      this.host.isPluginActive(this.pluginId) && !this.signal.isCancelled();
  }

  isCancelled = (): boolean => this.signal.isCancelled() || this.host.isDisposed();

  readonly onCancel = (listener: () => void): (() => void) => this.signal.onCancel(listener);
}

/**
 * Per-invocation context for `invokeAsync` and `invokeSync`.
 */
export class BridgeCallContextImpl
  extends BridgePluginHookContextImpl
  implements BridgeCallContext
{
  readonly action: string;
  readonly timeoutMs: number;

  constructor(
    host: BridgeContextHost,
    pluginId: string,
    action: string,
    timeoutMs: number,
    signal: TaskCancellationSignal,
  ) {
    super(host, pluginId, signal);
    this.action = action;
    this.timeoutMs = timeoutMs;
    this.isActive = (): boolean =>
      this.host.isPluginCallActive(this.pluginId, this.signal.isCancelled());
    this.isCancelled = (): boolean => this.host.isClosingOrDisposed() || this.signal.isCancelled();
  }
}
