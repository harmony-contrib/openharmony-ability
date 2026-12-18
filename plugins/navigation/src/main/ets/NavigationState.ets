import { image } from "@kit.ImageKit";
import { window } from "@kit.ArkUI";
import { getNavigationPort, type NavigationPort } from "@ohos-rs/ability";

export interface NavigationTabItemPayload {
  title: string;
  symbol?: string | null;
  iconPng?: Uint8Array | number[] | null;
  badge?: string | null;
  windowId: number;
}

export interface NavigationBarItemPayload {
  id: number;
  title: string;
  symbol?: string | null;
  iconPng?: Uint8Array | number[] | null;
}

export interface NavigationStackScreenPayload {
  key: string;
  title: string;
}

export interface DecodedTabItem {
  title: string;
  symbol: string;
  badge: string;
  windowId: number;
  iconPixelMap?: image.PixelMap;
}

export interface DecodedBarItem {
  id: number;
  title: string;
  symbol: string;
  iconPixelMap?: image.PixelMap;
}

export interface PushedWindowEntry {
  parentWindowId: number;
  childWindowId: number;
  title: string;
}

export interface StackEntry {
  screens: NavigationStackScreenPayload[];
  showRootBar: boolean;
}

export interface TopBarSnapshot {
  visible: boolean;
  title: string;
  canGoBack: boolean;
  activeWindowId: number;
  barItems: DecodedBarItem[];
}

export interface BottomBarSnapshot {
  visible: boolean;
  tabs: DecodedTabItem[];
  selected: number;
}

export interface NavigationEventSink {
  onTabSelected: (windowId: number, index: number) => void;
  onWindowPopped: (windowId: number) => void;
  onStackPopped: (windowId: number, toDepth: number) => void;
  onBarItemClicked: (windowId: number, itemId: number) => void;
}

function toArrayBuffer(bytes?: Uint8Array | number[] | null): ArrayBuffer | null {
  if (bytes === undefined || bytes === null || bytes.length === 0) {
    return null;
  }
  if (bytes instanceof Uint8Array) {
    const copy = new Uint8Array(bytes.byteLength);
    copy.set(bytes);
    return copy.buffer;
  }
  if (Array.isArray(bytes)) {
    const copy = new Uint8Array(bytes.length);
    for (let i = 0; i < bytes.length; i++) {
      copy[i] = bytes[i] & 0xff;
    }
    return copy.buffer;
  }
  return null;
}

export async function decodePngPixelMap(
  bytes?: Uint8Array | number[] | null,
): Promise<image.PixelMap | undefined> {
  const buf = toArrayBuffer(bytes);
  if (buf === null) {
    return undefined;
  }
  let source: image.ImageSource | undefined;
  try {
    source = image.createImageSource(buf);
    return await source.createPixelMap();
  } catch {
    return undefined;
  } finally {
    try {
      await source?.release();
    } catch {}
  }
}

function releasePixelMap(pixelMap?: image.PixelMap): void {
  if (pixelMap === undefined) {
    return;
  }
  try {
    pixelMap.release();
  } catch {}
}

export class NavigationWindowStore {
  readonly hostWindowId: number;
  private tabs: DecodedTabItem[] = [];
  private selectedTab: number = 0;
  private pushedByRoot: Map<number, PushedWindowEntry[]> = new Map();
  private stacksByWindow: Map<number, StackEntry> = new Map();
  private barItemsByWindow: Map<number, DecodedBarItem[]> = new Map();
  private listeners: Set<() => void> = new Set();
  private eventSink?: NavigationEventSink;
  private disposed: boolean = false;
  private tabsRevision: number = 0;
  private barItemsRevisions: Map<number, number> = new Map();

  constructor(hostWindowId: number, sink?: NavigationEventSink) {
    this.hostWindowId = hostWindowId;
    this.eventSink = sink;
  }

  subscribe(listener: () => void): () => void {
    this.listeners.add(listener);
    return (): void => {
      this.listeners.delete(listener);
    };
  }

  private notify(): void {
    for (const listener of Array.from(this.listeners)) {
      try {
        listener();
      } catch {}
    }
  }

  async setTabs(
    items: NavigationTabItemPayload[],
    selected: number,
    isCallActive: () => boolean = (): boolean => true,
  ): Promise<void> {
    if (this.disposed || !isCallActive()) {
      return;
    }
    const revision = ++this.tabsRevision;
    const decoded: DecodedTabItem[] = [];
    for (const item of items) {
      const iconPixelMap = await decodePngPixelMap(item.iconPng);
      if (this.disposed || this.tabsRevision !== revision || !isCallActive()) {
        releasePixelMap(iconPixelMap);
        for (const itemDecoded of decoded) {
          releasePixelMap(itemDecoded.iconPixelMap);
        }
        return;
      }
      decoded.push({
        title: item.title,
        symbol: item.symbol ?? "",
        badge: item.badge ?? "",
        windowId: item.windowId,
        iconPixelMap,
      });
    }
    if (this.disposed || this.tabsRevision !== revision || !isCallActive()) {
      for (const itemDecoded of decoded) {
        releasePixelMap(itemDecoded.iconPixelMap);
      }
      return;
    }
    const previous = this.tabs;
    this.tabs = decoded;
    this.selectedTab = Math.max(0, Math.min(selected, Math.max(0, decoded.length - 1)));
    for (const old of previous) {
      releasePixelMap(old.iconPixelMap);
    }
    this.notify();
  }

  selectTab(index: number, emitEvent: boolean): boolean {
    if (index < 0 || index >= this.tabs.length) {
      return false;
    }
    if (this.selectedTab === index) {
      return true;
    }
    this.selectedTab = index;
    this.notify();
    if (emitEvent) {
      this.eventSink?.onTabSelected(this.hostWindowId, index);
    }
    return true;
  }

  setTabBadge(index: number, badge: string): boolean {
    if (index < 0 || index >= this.tabs.length) {
      return false;
    }
    this.tabs[index].badge = badge;
    this.notify();
    return true;
  }

  setTabTitle(index: number, title: string): boolean {
    if (index < 0 || index >= this.tabs.length) {
      return false;
    }
    this.tabs[index].title = title;
    this.notify();
    return true;
  }

  closeTabs(): void {
    this.tabsRevision++;
    const previous = this.tabs;
    this.tabs = [];
    this.selectedTab = 0;
    for (const old of previous) {
      releasePixelMap(old.iconPixelMap);
    }
    this.notify();
  }

  async setBarItems(
    windowId: number,
    items: NavigationBarItemPayload[],
    isCallActive: () => boolean = (): boolean => true,
  ): Promise<void> {
    if (this.disposed || !isCallActive()) {
      return;
    }
    const revision = (this.barItemsRevisions.get(windowId) ?? 0) + 1;
    this.barItemsRevisions.set(windowId, revision);
    const decoded: DecodedBarItem[] = [];
    for (const item of items) {
      const iconPixelMap = await decodePngPixelMap(item.iconPng);
      if (this.disposed || this.barItemsRevisions.get(windowId) !== revision || !isCallActive()) {
        releasePixelMap(iconPixelMap);
        for (const itemDecoded of decoded) {
          releasePixelMap(itemDecoded.iconPixelMap);
        }
        return;
      }
      decoded.push({
        id: item.id,
        title: item.title,
        symbol: item.symbol ?? "",
        iconPixelMap,
      });
    }
    if (this.disposed || this.barItemsRevisions.get(windowId) !== revision || !isCallActive()) {
      for (const itemDecoded of decoded) {
        releasePixelMap(itemDecoded.iconPixelMap);
      }
      return;
    }
    const previous = this.barItemsByWindow.get(windowId);
    if (decoded.length === 0) {
      this.barItemsByWindow.delete(windowId);
    } else {
      this.barItemsByWindow.set(windowId, decoded);
    }
    if (previous !== undefined) {
      for (const old of previous) {
        releasePixelMap(old.iconPixelMap);
      }
    }
    this.notify();
  }

  setStack(windowId: number, screens: NavigationStackScreenPayload[], showRootBar: boolean): void {
    if (screens.length === 0) {
      this.stacksByWindow.delete(windowId);
    } else {
      this.stacksByWindow.set(windowId, {
        screens: screens.map(
          (s: NavigationStackScreenPayload): NavigationStackScreenPayload => ({
            key: s.key,
            title: s.title,
          }),
        ),
        showRootBar,
      });
    }
    this.notify();
  }

  pushWindow(parentWindowId: number, childWindowId: number, title: string): void {
    const rootId = this.findRootForWindow(parentWindowId);
    let stack = this.pushedByRoot.get(rootId);
    if (stack === undefined) {
      stack = [];
      this.pushedByRoot.set(rootId, stack);
    }
    // Replace duplicate child entry if already pushed.
    const existing = stack.findIndex(
      (entry: PushedWindowEntry): boolean => entry.childWindowId === childWindowId,
    );
    if (existing >= 0) {
      stack.splice(existing, 1);
    }
    stack.push({ parentWindowId, childWindowId, title });
    this.notify();
  }

  popWindow(windowId: number): boolean {
    for (const rootId of Array.from(this.pushedByRoot.keys())) {
      const stack = this.pushedByRoot.get(rootId);
      if (stack === undefined) {
        continue;
      }
      const index = stack.findIndex(
        (entry: PushedWindowEntry): boolean => entry.childWindowId === windowId,
      );
      if (index >= 0) {
        stack.splice(index);
        if (stack.length === 0) {
          this.pushedByRoot.delete(rootId);
        }
        this.notify();
        return true;
      }
    }
    return false;
  }

  /**
   * Handles a back button tap or system back press. Pops the topmost pushed
   * window first, or else pops one screen off the active window's router stack.
   */
  handleBackAction(): boolean {
    const rootId = this.activeRootWindowId();
    const pushed = this.pushedByRoot.get(rootId);
    if (pushed !== undefined && pushed.length > 0) {
      const popped = pushed.pop();
      if (pushed.length === 0) {
        this.pushedByRoot.delete(rootId);
      }
      this.notify();
      if (popped !== undefined) {
        this.eventSink?.onWindowPopped(popped.childWindowId);
      }
      return true;
    }
    const activeId = this.activeWindowId();
    const stackEntry = this.stacksByWindow.get(activeId);
    if (stackEntry !== undefined && stackEntry.screens.length > 1) {
      stackEntry.screens.pop();
      const toDepth = stackEntry.screens.length;
      this.notify();
      this.eventSink?.onStackPopped(activeId, toDepth);
      return true;
    }
    return false;
  }

  triggerBarItemClick(windowId: number, itemId: number): void {
    this.eventSink?.onBarItemClicked(windowId, itemId);
  }

  topBarSnapshot(): TopBarSnapshot {
    const rootId = this.activeRootWindowId();
    const pushed = this.pushedByRoot.get(rootId);
    const activeId = this.activeWindowId();
    const barItems =
      this.barItemsByWindow.get(activeId) ?? this.barItemsByWindow.get(this.hostWindowId) ?? [];

    if (pushed !== undefined && pushed.length > 0) {
      const top = pushed[pushed.length - 1];
      return {
        visible: true,
        title: top.title,
        canGoBack: true,
        activeWindowId: top.childWindowId,
        barItems: barItems.slice(),
      };
    }

    const stackEntry = this.stacksByWindow.get(activeId);
    if (stackEntry !== undefined && stackEntry.screens.length > 0) {
      const topScreen = stackEntry.screens[stackEntry.screens.length - 1];
      const canGoBack = stackEntry.screens.length > 1;
      const visible =
        canGoBack || barItems.length > 0 || (stackEntry.showRootBar && topScreen.title.length > 0);
      return {
        visible,
        title: topScreen.title,
        canGoBack,
        activeWindowId: activeId,
        barItems: barItems.slice(),
      };
    }

    if (this.tabs.length > 0) {
      const tab = this.tabs[this.selectedTab];
      const title = tab?.title ?? "";
      const visible = title.length > 0 || barItems.length > 0;
      return {
        visible,
        title,
        canGoBack: false,
        activeWindowId: activeId,
        barItems: barItems.slice(),
      };
    }

    if (barItems.length > 0) {
      return {
        visible: true,
        title: "",
        canGoBack: false,
        activeWindowId: activeId,
        barItems: barItems.slice(),
      };
    }

    return {
      visible: false,
      title: "",
      canGoBack: false,
      activeWindowId: activeId,
      barItems: [],
    };
  }

  bottomBarSnapshot(): BottomBarSnapshot {
    return {
      visible: this.tabs.length > 0,
      tabs: this.tabs.slice(),
      selected: this.selectedTab,
    };
  }

  ownsLogicalWindow(windowId: number): boolean {
    if (this.hostWindowId === windowId) {
      return true;
    }
    for (const tab of this.tabs) {
      if (tab.windowId === windowId) {
        return true;
      }
    }
    for (const stack of this.pushedByRoot.values()) {
      for (const entry of stack) {
        if (entry.childWindowId === windowId) {
          return true;
        }
      }
    }
    return false;
  }

  dispose(): void {
    this.disposed = true;
    this.tabsRevision++;
    this.barItemsRevisions.clear();
    for (const tab of this.tabs) {
      releasePixelMap(tab.iconPixelMap);
    }
    this.tabs = [];
    for (const list of this.barItemsByWindow.values()) {
      for (const item of list) {
        releasePixelMap(item.iconPixelMap);
      }
    }
    this.barItemsByWindow.clear();
    this.pushedByRoot.clear();
    this.stacksByWindow.clear();
    this.listeners.clear();
    this.eventSink = undefined;
  }

  private activeRootWindowId(): number {
    if (this.tabs.length > 0 && this.selectedTab >= 0 && this.selectedTab < this.tabs.length) {
      return this.tabs[this.selectedTab].windowId;
    }
    return this.hostWindowId;
  }

  private activeWindowId(): number {
    const rootId = this.activeRootWindowId();
    const pushed = this.pushedByRoot.get(rootId);
    if (pushed !== undefined && pushed.length > 0) {
      return pushed[pushed.length - 1].childWindowId;
    }
    return rootId;
  }

  private findRootForWindow(windowId: number): number {
    for (const tab of this.tabs) {
      if (tab.windowId === windowId) {
        return tab.windowId;
      }
      const stack = this.pushedByRoot.get(tab.windowId);
      if (
        stack !== undefined &&
        stack.some((entry: PushedWindowEntry): boolean => entry.childWindowId === windowId)
      ) {
        return tab.windowId;
      }
    }
    for (const rootId of Array.from(this.pushedByRoot.keys())) {
      const stack = this.pushedByRoot.get(rootId);
      if (
        stack !== undefined &&
        stack.some((entry: PushedWindowEntry): boolean => entry.childWindowId === windowId)
      ) {
        return rootId;
      }
    }
    return this.tabs.length > 0 ? this.activeRootWindowId() : this.hostWindowId;
  }
}

/**
 * NavigationPort backed directly by the window's `NavigationWindowStore`.
 * Stored in core's `WindowSlotRegistry` via `registerWindowNavigation`, eliminating
 * duplicate `storesByKey` / `AppStorage` global mirrors.
 */
export class NavigationWindowPort implements NavigationPort {
  readonly store: NavigationWindowStore;
  onHostDisappear?: () => void;

  constructor(store: NavigationWindowStore) {
    this.store = store;
  }

  onBackPress(_windowId: number): boolean {
    return this.store.handleBackAction();
  }
}

export function getNavigationStoreForWindow(
  win?: window.Window,
): NavigationWindowStore | undefined {
  if (win === undefined) {
    return undefined;
  }
  const port = getNavigationPort(win);
  return port instanceof NavigationWindowPort ? port.store : undefined;
}
