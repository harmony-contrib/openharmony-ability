import { hilog } from "@kit.PerformanceAnalysisKit";
import {
  AsyncPluginBase,
  BridgeAcknowledgement,
  BridgeCallContext,
  BridgeContextRequirement,
  BridgePluginHookContext,
  BridgeTypedValue,
  DOMAIN,
  expectBridgeRequestType,
  navKeyForWindow,
  registerWindowNavigation,
  type NavigationPort,
  type NavigationSlotProps,
} from "@ohos-rs/ability";
import {
  NavigationBottomTabBarComponent,
  NavigationTopBarComponent,
} from "./NavigationBarComponent";
import {
  NavigationBarItemPayload,
  NavigationStackScreenPayload,
  NavigationTabItemPayload,
  NavigationWindowStore,
  registerNavigationStore,
  unregisterNavigationStore,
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

export class NavigationPlugin extends AsyncPluginBase {
  readonly id = PLUGIN_ID;
  readonly requires: BridgeContextRequirement[] = ["ui-context"];

  private store?: NavigationWindowStore;
  private navKey: string = "";
  private unregisterSlot?: () => boolean;

  override onInstall(context: BridgePluginHookContext): void {
    const hostWindow = context.getWindow();
    const key = navKeyForWindow(hostWindow);
    this.navKey = key;

    const store = new NavigationWindowStore(0, {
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
    });
    this.store = store;
    registerNavigationStore(key, store);

    const port: NavigationPort = {
      onBackPress: (_windowId: number): boolean => store.handleBackAction(),
      onHostDisappear: (): void => {},
    };
    this.unregisterSlot = registerWindowNavigation(
      hostWindow,
      wrapBuilder(navigationTopBarBuilder),
      wrapBuilder(navigationBottomTabBarBuilder),
      port,
      0,
    );
  }

  override onDispose(_context: BridgePluginHookContext): void {
    this.unregisterSlot?.();
    this.unregisterSlot = undefined;
    const store = this.store;
    this.store = undefined;
    if (store !== undefined) {
      unregisterNavigationStore(this.navKey, store);
      store.dispose();
    }
    this.navKey = "";
  }

  async invokeAsync(
    action: string,
    request: BridgeTypedValue,
    _context: BridgeCallContext,
  ): Promise<BridgeTypedValue> {
    const store = this.store;
    if (store === undefined) {
      throw new Error("NavigationPlugin is not installed");
    }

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
      await store.setTabs(payload.tabs, payload.selected ?? 0);
      return this.ack(true);
    }

    if (action === "select-tab") {
      const payload = expectBridgeRequestType(
        request,
        PLUGIN_ID,
        action,
        SELECT_TAB_REQUEST_TYPE,
      ) as SelectTabRequestPayload;
      return this.ack(store.selectTab(payload.index, false));
    }

    if (action === "set-tab-badge") {
      const payload = expectBridgeRequestType(
        request,
        PLUGIN_ID,
        action,
        SET_TAB_BADGE_REQUEST_TYPE,
      ) as SetTabBadgeRequestPayload;
      return this.ack(store.setTabBadge(payload.index, payload.badge ?? ""));
    }

    if (action === "set-tab-title") {
      const payload = expectBridgeRequestType(
        request,
        PLUGIN_ID,
        action,
        SET_TAB_TITLE_REQUEST_TYPE,
      ) as SetTabTitleRequestPayload;
      return this.ack(store.setTabTitle(payload.index, payload.title ?? ""));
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
      store.closeTabs();
      return this.ack(true);
    }

    if (action === "set-bar-items") {
      const payload = expectBridgeRequestType(
        request,
        PLUGIN_ID,
        action,
        SET_BAR_ITEMS_REQUEST_TYPE,
      ) as SetBarItemsRequestPayload;
      await store.setBarItems(payload.windowId, Array.isArray(payload.items) ? payload.items : []);
      return this.ack(true);
    }

    if (action === "set-stack") {
      const payload = expectBridgeRequestType(
        request,
        PLUGIN_ID,
        action,
        SET_STACK_REQUEST_TYPE,
      ) as SetStackRequestPayload;
      store.setStack(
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
      store.pushWindow(payload.parentWindowId, payload.childWindowId, payload.title ?? "");
      return this.ack(true);
    }

    if (action === "pop-window") {
      const payload = expectBridgeRequestType(
        request,
        PLUGIN_ID,
        action,
        POP_WINDOW_REQUEST_TYPE,
      ) as PopWindowRequestPayload;
      return this.ack(store.popWindow(payload.windowId));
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
