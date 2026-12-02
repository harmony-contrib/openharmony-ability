import { window } from "@kit.ArkUI";

/**
 * Core-side extension seam for the mobile navigation plugin (`ohos.navigation`).
 *
 * rs<->ets correspondence: `crates/plugin-navigation` (Rust facade) ↔
 * `plugins/navigation` (ArkTS HAR). The native top navigation bar and bottom
 * tab bar live in the navigation plugin package; core pages never import it.
 * Instead `MainPage` composes them through registered builder slots and routes
 * hardware/gesture back presses to `NavigationPort.onBackPress` before native
 * fallback.
 *
 * When no navigation plugin is installed, both slot hosts render nothing (zero
 * ArkUI nodes) and `getNavigationPort` returns null — preserving desktop
 * multi-window, GPUI, and Tauri layouts unchanged.
 */

export interface NavigationSlotProps {
  windowId: number;
  navKey?: string;
}

export type NavigationSlotBuilder = WrappedBuilder<[NavigationSlotProps]>;

export interface NavigationPort {
  /**
   * Handles a system back press when a native pushed window or router stack can
   * pop. Returns true if consumed so the page does not exit or fall through.
   */
  onBackPress?: (windowId: number) => boolean;
  /** Releases state owned by a page whose navigation host is disappearing. */
  onHostDisappear?: () => void;
}

interface WindowNavigation {
  topBuilder: NavigationSlotBuilder | null;
  bottomBuilder: NavigationSlotBuilder | null;
  port: NavigationPort;
  windowId: number;
}

const windowNavigations: Map<string, WindowNavigation> = new Map();
const NAV_SLOT_VERSION_KEY = "__openharmony_ability_nav_slot_version__";

export function navKeyForWindow(win: window.Window): string {
  return `native:${win.getWindowProperties().id}`;
}

function notifyNavSlotChanged(): void {
  AppStorage.setOrCreate<number>(
    NAV_SLOT_VERSION_KEY,
    (AppStorage.get<number>(NAV_SLOT_VERSION_KEY) ?? 0) + 1,
  );
}

/** Register one window's top/bottom navigation builders and back-press port. */
export function registerWindowNavigation(
  win: window.Window,
  topBuilder: NavigationSlotBuilder | null,
  bottomBuilder: NavigationSlotBuilder | null,
  port: NavigationPort,
  windowId: number = 0,
): () => boolean {
  const key = navKeyForWindow(win);
  const registration: WindowNavigation = { topBuilder, bottomBuilder, port, windowId };
  windowNavigations.set(key, registration);
  notifyNavSlotChanged();
  return (): boolean => {
    if (windowNavigations.get(key) !== registration) {
      return false;
    }
    windowNavigations.delete(key);
    notifyNavSlotChanged();
    return true;
  };
}

export function getNavigationTopBuilder(win?: window.Window): NavigationSlotBuilder | null {
  if (win) {
    return windowNavigations.get(navKeyForWindow(win))?.topBuilder ?? null;
  }
  for (const reg of windowNavigations.values()) {
    if (reg.topBuilder !== null) {
      return reg.topBuilder;
    }
  }
  return null;
}

export function getNavigationBottomBuilder(win?: window.Window): NavigationSlotBuilder | null {
  if (win) {
    return windowNavigations.get(navKeyForWindow(win))?.bottomBuilder ?? null;
  }
  for (const reg of windowNavigations.values()) {
    if (reg.bottomBuilder !== null) {
      return reg.bottomBuilder;
    }
  }
  return null;
}

export function getNavigationPort(win?: window.Window): NavigationPort | null {
  if (win) {
    return windowNavigations.get(navKeyForWindow(win))?.port ?? null;
  }
  for (const reg of windowNavigations.values()) {
    return reg.port;
  }
  return null;
}

/** Renders the registered top navigation bar slot (empty until navigation plugin installs). */
@Component
export struct NavigationTopSlotHost {
  @Prop windowId: number = 0;
  @StorageLink("__openharmony_ability_nav_slot_version__")
  @Watch("onSlotRegistered")
  slotVersion: number = 0;
  @State private slot: NavigationSlotBuilder | null = null;
  private navKey: string = "";
  private hostWindow?: window.Window;

  aboutToAppear(): void {
    this.hostWindow = window.findWindow(this.getUIContext().getWindowName());
    this.onSlotRegistered();
  }

  onSlotRegistered(): void {
    const win = this.hostWindow;
    if (!win) {
      return;
    }
    this.navKey = navKeyForWindow(win);
    this.slot = getNavigationTopBuilder(win);
  }

  aboutToDisappear(): void {
    windowNavigations.get(this.navKey)?.port.onHostDisappear?.();
    this.hostWindow = undefined;
  }

  build() {
    if (this.slot) {
      this.slot.builder({ windowId: this.windowId, navKey: this.navKey });
    }
  }
}

/** Renders the registered bottom tab bar slot (empty until navigation plugin installs). */
@Component
export struct NavigationBottomSlotHost {
  @Prop windowId: number = 0;
  @StorageLink("__openharmony_ability_nav_slot_version__")
  @Watch("onSlotRegistered")
  slotVersion: number = 0;
  @State private slot: NavigationSlotBuilder | null = null;
  private navKey: string = "";
  private hostWindow?: window.Window;

  aboutToAppear(): void {
    this.hostWindow = window.findWindow(this.getUIContext().getWindowName());
    this.onSlotRegistered();
  }

  onSlotRegistered(): void {
    const win = this.hostWindow;
    if (!win) {
      return;
    }
    this.navKey = navKeyForWindow(win);
    this.slot = getNavigationBottomBuilder(win);
  }

  aboutToDisappear(): void {
    this.hostWindow = undefined;
  }

  build() {
    if (this.slot) {
      this.slot.builder({ windowId: this.windowId, navKey: this.navKey });
    }
  }
}
