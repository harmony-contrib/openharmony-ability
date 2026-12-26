import { hilog } from "@kit.PerformanceAnalysisKit";
import { UIContext, window } from "@kit.ArkUI";
import {
  AsyncPluginBase,
  BridgeAcknowledgement,
  BridgeCallContext,
  BridgeContextRequirement,
  BridgeLifecycleEvent,
  BridgePluginContext,
  BridgePluginHookContext,
  BridgeTypedValue,
  DOMAIN,
  expectBridgeRequestType,
  getNavigationPort,
  navKeyForWindow,
  registerWindowNavigation,
  WindowManager,
  type NavigationPort,
  type NavigationSlotProps,
} from "@ohos-rs/ability";
import {
  NavigationBottomTabBarComponent,
  NavigationTopBarComponent,
} from "./NavigationBarComponent";
import {
  NavigationBarItemPayload,
  NavigationEventSink,
  NavigationStackScreenPayload,
  NavigationTabItemPayload,
  NavigationWindowPort,
  NavigationWindowStore,
} from "./NavigationState";

const PLUGIN_ID = "ohos.navigation";
const SET_TABS_REQUEST_TYPE = "ohos.navigation.SetTabsRequest";
const SELECT_TAB_REQUEST_TYPE = "ohos.navigation.SelectTabRequest";
const SET_TAB_BADGE_REQUEST_TYPE = "ohos.navigation.SetTabBadgeRequest";
const SET_TAB_TITLE_REQUEST_TYPE = "ohos.navigation.SetTabTitleRequest";
const CLOSE_TABS_REQUEST_TYPE = "ohos.navigation.CloseTabsRequest";
const SET_BAR_ITEMS_REQUEST_TYPE = "ohos.navigation.SetBarItemsRequest";
const SET_STACK_REQUEST_TYPE = "ohos.navigation.SetStackRequest";
const PUSH_WINDOW_REQUEST_TYPE = "ohos.navigation.PushWindowRequest";
const POP_WINDOW_REQUEST_TYPE = "ohos.navigation.PopWindowRequest";
const ACKNOWLEDGEMENT_TYPE = "ohos.navigation.Acknowledgement";

const TAB_SELECTED_EVENT_TYPE = "ohos.navigation.TabSelectedEvent";
const WINDOW_POPPED_EVENT_TYPE = "ohos.navigation.WindowPoppedEvent";
const STACK_POPPED_EVENT_TYPE = "ohos.navigation.StackPoppedEvent";
const BAR_ITEM_CLICKED_EVENT_TYPE = "ohos.navigation.BarItemClickedEvent";
const EVENT_ACKNOWLEDGEMENT_TYPE = "ohos.navigation.EventAcknowledgement";

interface SetTabsRequestPayload {
  windowId: number;
  tabs: NavigationTabItemPayload[];
  selected: number;
}

interface SelectTabRequestPayload {
  windowId: number;
  index: number;
}

interface SetTabBadgeRequestPayload {
  windowId: number;
  index: number;
  badge: string;
}

interface SetTabTitleRequestPayload {
  windowId: number;
  index: number;
  title: string;
}

interface CloseTabsRequestPayload {
  windowId: number;
}

interface SetBarItemsRequestPayload {
  windowId: number;
  items: NavigationBarItemPayload[];
}

interface SetStackRequestPayload {
  windowId: number;
  screens: NavigationStackScreenPayload[];
  showRootBar: boolean;
}

interface PushWindowRequestPayload {
  parentWindowId: number;
  childWindowId: number;
  title: string;
  animated: boolean;
}

interface PopWindowRequestPayload {
  windowId: number;
  animated: boolean;
}

class TabSelectedEventPayload {
  readonly windowId: number;
  readonly index: number;

  constructor(windowId: number, index: number) {
    this.windowId = windowId;
    this.index = index;
  }
}

class WindowPoppedEventPayload {
  readonly windowId: number;

  constructor(windowId: number) {
    this.windowId = windowId;
  }
}

class StackPoppedEventPayload {
  readonly windowId: number;
  readonly toDepth: number;

  constructor(windowId: number, toDepth: number) {
    this.windowId = windowId;
    this.toDepth = toDepth;
  }
}

class BarItemClickedEventPayload {
  readonly windowId: number;
  readonly itemId: number;

  constructor(windowId: number, itemId: number) {
    this.windowId = windowId;
    this.itemId = itemId;
  }
}

@Builder
function navigationTopBarBuilder(props: NavigationSlotProps) {
  NavigationTopBarComponent({
    windowId: props.windowId,
    navKey: props.navKey ?? "",
  });
}

@Builder
function navigationBottomTabBarBuilder(props: NavigationSlotProps) {
  NavigationBottomTabBarComponent({
    windowId: props.windowId,
    navKey: props.navKey ?? "",
  });
}

interface WindowNavigationBinding {
  key: string;
  windowId: number;
  window: window.Window;
  store: NavigationWindowStore;
  port: NavigationPort;
  releaseSlot: () => boolean;
}

/**
 * Handles a system back press for the ArkUI window owning `uiContext`.
 * Pops the topmost pushed window or router stack screen registered for that
 * window, returning `true` when consumed so the page does not fall through.
 */
export function handleNavigationBackPress(uiContext: UIContext, windowId: number = 0): boolean {
  try {
    const win = window.findWindow(uiContext.getWindowName());
    const port = getNavigationPort(win);
    return port?.onBackPress?.(windowId) === true;
  } catch {
    return false;
  }
}

export class NavigationPlugin extends AsyncPluginBase {
  readonly id = PLUGIN_ID;
  readonly requires: BridgeContextRequirement[] = ["ui-context"];

  private readonly bindings: Map<string, WindowNavigationBinding> = new Map();
  private ownerContext?: BridgePluginContext;

  override onInstall(context: BridgePluginHookContext): void {
    this.ownerContext = context;
    this.bindWindow(0, context.getWindow());
  }

  override onLifecycle(event: BridgeLifecycleEvent, context: BridgePluginHookContext): void {
    if (event.kind === "ui-context-destroy" || event.kind === "window-stage-destroy") {
      this.releaseMainBinding();
    } else if (event.kind === "ui-context-ready") {
      this.ownerContext = context;
      // A promotion/rebind can deliver ui-context-ready after a managed window closed without
      // its binding being released: drop stale managed-window bindings (windowId > 0 whose
      // logical id no longer maps to the bound window object) before binding the new primary.
      // The old primary's own binding (windowId 0) is released by releaseMainBinding on the
      // destroy lifecycle events; a promoted window keeps its own logical id.
      this.pruneClosedManagedWindows();
      const wm = WindowManager.tryGetInstance();
      const primaryId = wm !== null ? wm.getPrimaryWindowId() : 0;
      this.bindWindow(primaryId >= 0 ? primaryId : 0, context.getWindow());
    }
  }

  override onDispose(_context: BridgePluginHookContext): void {
    for (const binding of Array.from(this.bindings.values())) {
      this.releaseBinding(binding);
    }
    this.bindings.clear();
    this.ownerContext = undefined;
  }

  private releaseMainBinding(): void {
    // Only the main stage's binding belongs to the destroyed WindowStage; independent UIAbility
    // windows survive a main-Ability handoff and keep their own navigation state and bindings.
    for (const binding of Array.from(this.bindings.values())) {
      if (binding.windowId === 0) {
        this.releaseBinding(binding);
      }
    }
  }

  private makeEventSink(): NavigationEventSink {
    return {
      onTabSelected: (windowId: number, index: number): void => {
        this.emitNativeEvent(
          "tab-selected",
          TAB_SELECTED_EVENT_TYPE,
          new TabSelectedEventPayload(windowId, index),
        );
      },
      onWindowPopped: (windowId: number): void => {
        this.emitNativeEvent(
          "window-popped",
          WINDOW_POPPED_EVENT_TYPE,
          new WindowPoppedEventPayload(windowId),
        );
      },
      onStackPopped: (windowId: number, toDepth: number): void => {
        this.emitNativeEvent(
          "stack-popped",
          STACK_POPPED_EVENT_TYPE,
          new StackPoppedEventPayload(windowId, toDepth),
        );
      },
      onBarItemClicked: (windowId: number, itemId: number): void => {
        this.emitNativeEvent(
          "bar-item-clicked",
          BAR_ITEM_CLICKED_EVENT_TYPE,
          new BarItemClickedEventPayload(windowId, itemId),
        );
      },
    };
  }

  private releaseBinding(binding: WindowNavigationBinding): void {
    binding.releaseSlot();
    binding.store.dispose();
    if (this.bindings.get(binding.key) === binding) {
      this.bindings.delete(binding.key);
    }
  }

  private tryGetManagedWindow(windowId: number): window.Window | undefined {
    if (!Number.isSafeInteger(windowId) || windowId <= 0) {
      return undefined;
    }
    try {
      return WindowManager.getInstance().getWindow(windowId);
    } catch {
      return undefined;
    }
  }

  private pruneClosedManagedWindows(): void {
    for (const binding of Array.from(this.bindings.values())) {
      if (binding.windowId <= 0) {
        continue;
      }
      const current = this.tryGetManagedWindow(binding.windowId);
      if (current !== binding.window) {
        this.releaseBinding(binding);
      }
    }
  }

  private bindWindow(windowId: number, targetWindow: window.Window): WindowNavigationBinding {
    const key = navKeyForWindow(targetWindow);
    const existing = this.bindings.get(key);
    if (
      existing !== undefined &&
      existing.window === targetWindow &&
      existing.windowId === windowId &&
      getNavigationPort(targetWindow) === existing.port
    ) {
      return existing;
    }
    if (existing !== undefined) {
      this.releaseBinding(existing);
    }

    const store = new NavigationWindowStore(windowId, this.makeEventSink());
    const port = new NavigationWindowPort(store);
    const releaseSlot = registerWindowNavigation(
      targetWindow,
      wrapBuilder(navigationTopBarBuilder),
      wrapBuilder(navigationBottomTabBarBuilder),
      port,
      windowId,
    );
    const binding: WindowNavigationBinding = {
      key,
      windowId,
      window: targetWindow,
      store,
      port,
      releaseSlot,
    };
    port.onHostDisappear = (): void => {
      this.releaseBinding(binding);
    };
    this.bindings.set(key, binding);
    return binding;
  }

  private assertCallActive(callContext: BridgeCallContext): void {
    if (!callContext.isActive() || callContext.isCancelled()) {
      throw new Error("Navigation bridge session is no longer active");
    }
  }

  private async bindingForWindow(
    windowId: number,
    pluginContext: BridgePluginContext,
    callContext: BridgeCallContext,
  ): Promise<WindowNavigationBinding> {
    this.assertCallActive(callContext);
    this.pruneClosedManagedWindows();
    if (Number.isSafeInteger(windowId) && windowId > 0) {
      for (const binding of this.bindings.values()) {
        if (binding.store.ownsLogicalWindow(windowId)) {
          this.assertCallActive(callContext);
          return binding;
        }
      }
      let wm: WindowManager | undefined;
      try {
        wm = WindowManager.getInstance();
      } catch {
        wm = undefined;
      }
      if (wm !== undefined) {
        await wm.waitForWindowCreation(windowId);
        this.assertCallActive(callContext);
      }
      this.pruneClosedManagedWindows();
      const mainWindow = pluginContext.getWindow();
      const subWindow = this.tryGetManagedWindow(windowId);
      if (subWindow !== undefined && subWindow !== mainWindow) {
        this.assertCallActive(callContext);
        return this.bindWindow(windowId, subWindow);
      }
      for (const binding of this.bindings.values()) {
        if (binding.store.ownsLogicalWindow(windowId)) {
          this.assertCallActive(callContext);
          return binding;
        }
      }
      this.assertCallActive(callContext);
      return this.bindWindow(0, mainWindow);
    }
    this.assertCallActive(callContext);
    return this.bindWindow(0, pluginContext.getWindow());
  }

  async invokeAsync(
    action: string,
    request: BridgeTypedValue,
    context: BridgeCallContext,
  ): Promise<BridgeTypedValue> {
    this.assertCallActive(context);
    const pluginContext: BridgePluginContext = this.ownerContext ?? context;

    if (action === "set-tabs") {
      const payload = expectBridgeRequestType(
        request,
        PLUGIN_ID,
        action,
        SET_TABS_REQUEST_TYPE,
      ) as SetTabsRequestPayload;
      if (!Array.isArray(payload.tabs) || payload.tabs.length === 0) {
        throw new Error("ohos.navigation.set-tabs requires a non-empty tabs array");
      }
      const binding = await this.bindingForWindow(payload.windowId ?? 0, pluginContext, context);
      this.assertCallActive(context);
      await binding.store.setTabs(
        payload.tabs,
        payload.selected ?? 0,
        (): boolean => context.isActive() && !context.isCancelled(),
      );
      this.assertCallActive(context);
      return this.ack(true);
    }

    if (action === "select-tab") {
      const payload = expectBridgeRequestType(
        request,
        PLUGIN_ID,
        action,
        SELECT_TAB_REQUEST_TYPE,
      ) as SelectTabRequestPayload;
      const binding = await this.bindingForWindow(payload.windowId ?? 0, pluginContext, context);
      this.assertCallActive(context);
      return this.ack(binding.store.selectTab(payload.index, false));
    }

    if (action === "set-tab-badge") {
      const payload = expectBridgeRequestType(
        request,
        PLUGIN_ID,
        action,
        SET_TAB_BADGE_REQUEST_TYPE,
      ) as SetTabBadgeRequestPayload;
      const binding = await this.bindingForWindow(payload.windowId ?? 0, pluginContext, context);
      this.assertCallActive(context);
      return this.ack(binding.store.setTabBadge(payload.index, payload.badge ?? ""));
    }

    if (action === "set-tab-title") {
      const payload = expectBridgeRequestType(
        request,
        PLUGIN_ID,
        action,
        SET_TAB_TITLE_REQUEST_TYPE,
      ) as SetTabTitleRequestPayload;
      const binding = await this.bindingForWindow(payload.windowId ?? 0, pluginContext, context);
      this.assertCallActive(context);
      return this.ack(binding.store.setTabTitle(payload.index, payload.title ?? ""));
    }

    if (action === "close-tabs") {
      const payload = expectBridgeRequestType(
        request,
        PLUGIN_ID,
        action,
        CLOSE_TABS_REQUEST_TYPE,
      ) as CloseTabsRequestPayload;
      if (typeof payload.windowId !== "number") {
        throw new Error("ohos.navigation.close-tabs requires numeric windowId");
      }
      const binding = await this.bindingForWindow(payload.windowId, pluginContext, context);
      this.assertCallActive(context);
      binding.store.closeTabs();
      return this.ack(true);
    }

    if (action === "set-bar-items") {
      const payload = expectBridgeRequestType(
        request,
        PLUGIN_ID,
        action,
        SET_BAR_ITEMS_REQUEST_TYPE,
      ) as SetBarItemsRequestPayload;
      const binding = await this.bindingForWindow(payload.windowId ?? 0, pluginContext, context);
      this.assertCallActive(context);
      await binding.store.setBarItems(
        payload.windowId,
        Array.isArray(payload.items) ? payload.items : [],
        (): boolean => context.isActive() && !context.isCancelled(),
      );
      this.assertCallActive(context);
      return this.ack(true);
    }

    if (action === "set-stack") {
      const payload = expectBridgeRequestType(
        request,
        PLUGIN_ID,
        action,
        SET_STACK_REQUEST_TYPE,
      ) as SetStackRequestPayload;
      const binding = await this.bindingForWindow(payload.windowId ?? 0, pluginContext, context);
      this.assertCallActive(context);
      binding.store.setStack(
        payload.windowId,
        Array.isArray(payload.screens) ? payload.screens : [],
        payload.showRootBar === true,
      );
      return this.ack(true);
    }

    if (action === "push-window") {
      const payload = expectBridgeRequestType(
        request,
        PLUGIN_ID,
        action,
        PUSH_WINDOW_REQUEST_TYPE,
      ) as PushWindowRequestPayload;
      const binding = await this.bindingForWindow(
        payload.parentWindowId ?? 0,
        pluginContext,
        context,
      );
      this.assertCallActive(context);
      binding.store.pushWindow(payload.parentWindowId, payload.childWindowId, payload.title ?? "");
      return this.ack(true);
    }

    if (action === "pop-window") {
      const payload = expectBridgeRequestType(
        request,
        PLUGIN_ID,
        action,
        POP_WINDOW_REQUEST_TYPE,
      ) as PopWindowRequestPayload;
      this.pruneClosedManagedWindows();
      for (const binding of this.bindings.values()) {
        if (binding.store.popWindow(payload.windowId)) {
          return this.ack(true);
        }
      }
      return this.ack(false);
    }

    throw new Error(`Unsupported ${PLUGIN_ID} action '${action}'`);
  }

  private ack(accepted: boolean): BridgeTypedValue {
    return {
      typeName: ACKNOWLEDGEMENT_TYPE,
      value: new BridgeAcknowledgement(accepted),
    };
  }

  private emitNativeEvent(event: string, requestTypeName: string, payload: ESObject): void {
    try {
      const ctx = this.getContext();
      if (!ctx.isActive()) {
        return;
      }
      ctx.invokeNativeSync(event, requestTypeName, EVENT_ACKNOWLEDGEMENT_TYPE, payload);
    } catch (error) {
      hilog.warn(
        DOMAIN,
        "NavigationPlugin",
        "emitNativeEvent '%{public}s' failed: %{public}s",
        event,
        String(error),
      );
    }
  }
}
