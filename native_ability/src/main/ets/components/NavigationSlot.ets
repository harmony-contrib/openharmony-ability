import { window } from "@kit.ArkUI";

/**
 * Core-side extension seam for the mobile navigation plugin (`ohos.navigation`).
 *
 * rs<->ets correspondence: `crates/plugin-navigation` (Rust facade) ↔
 * `plugins/navigation` (ArkTS HAR). Mirrors `MenuBarSlot.ets`: the native top
 * navigation bar, bottom tab bar, and business-facing `handleNavigationBackPress`
 * helper live in `@ohos-rs/ability-plugin-navigation`; core pages never import
 * the plugin package. Instead `MainPage` and `FloatPage` compose them through
 * per-window registered builder slots and route hardware/gesture back presses
 * to that window's `NavigationPort.onBackPress` before native fallback.
 *
 * When no navigation plugin is installed for a window, both slot hosts render
 * nothing (zero ArkUI nodes) and `getNavigationPort(win)` returns null —
 * preserving desktop multi-window, GPUI, and Tauri layouts unchanged.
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
  win: window.Window;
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
  const registration: WindowNavigation = { win, topBuilder, bottomBuilder, port, windowId };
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

function findWindowNavigation(win: window.Window, knownKey?: string): WindowNavigation | undefined {
  for (const registration of windowNavigations.values()) {
    if (registration.win === win) return registration;
  }
  if (knownKey !== undefined) return knownKey ? windowNavigations.get(knownKey) : undefined;
  return windowNavigations.get(navKeyForWindow(win));
}

export function getNavigationTopBuilder(win?: window.Window): NavigationSlotBuilder | null {
  return win && windowNavigations.size > 0 ? (findWindowNavigation(win)?.topBuilder ?? null) : null;
}

export function getNavigationBottomBuilder(win?: window.Window): NavigationSlotBuilder | null {
  return win && windowNavigations.size > 0
    ? (findWindowNavigation(win)?.bottomBuilder ?? null)
    : null;
}

export function getNavigationPort(win?: window.Window): NavigationPort | null {
  return win && windowNavigations.size > 0 ? (findWindowNavigation(win)?.port ?? null) : null;
}

/** Renders the registered top navigation bar slot (internal to MainPage / FloatPage). */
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
    try {
      this.hostWindow = window.findWindow(this.getUIContext().getWindowName());
      this.navKey = this.hostWindow ? navKeyForWindow(this.hostWindow) : "";
    } catch {
      this.navKey = "";
    }
    this.onSlotRegistered();
  }

  onSlotRegistered(): void {
    const win = this.hostWindow;
    this.slot =
      win && windowNavigations.size > 0
        ? (findWindowNavigation(win, this.navKey)?.topBuilder ?? null)
        : null;
  }

  aboutToDisappear(): void {
    const reg = this.navKey ? windowNavigations.get(this.navKey) : undefined;
    if (reg !== undefined && reg.topBuilder === this.slot) {
      reg.port.onHostDisappear?.();
    }
    this.slot = null;
    this.hostWindow = undefined;
  }

  build() {
    if (this.slot) {
      this.slot.builder({ windowId: this.windowId, navKey: this.navKey });
    }
  }
}

/** Renders the registered bottom tab bar slot (internal to MainPage / FloatPage). */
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
    try {
      this.hostWindow = window.findWindow(this.getUIContext().getWindowName());
      this.navKey = this.hostWindow ? navKeyForWindow(this.hostWindow) : "";
    } catch {
      this.navKey = "";
    }
    this.onSlotRegistered();
  }

  onSlotRegistered(): void {
    const win = this.hostWindow;
    this.slot =
      win && windowNavigations.size > 0
        ? (findWindowNavigation(win, this.navKey)?.bottomBuilder ?? null)
        : null;
  }

  aboutToDisappear(): void {
    this.slot = null;
    this.hostWindow = undefined;
  }

  build() {
    if (this.slot) {
      this.slot.builder({ windowId: this.windowId, navKey: this.navKey });
    }
  }
}
