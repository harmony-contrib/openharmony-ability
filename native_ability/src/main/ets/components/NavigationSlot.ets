import { window } from "@kit.ArkUI";
import { WindowSlotRegistry, windowSlotKey } from "./WindowSlotRegistry";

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
  topBuilder: NavigationSlotBuilder | null;
  bottomBuilder: NavigationSlotBuilder | null;
  port: NavigationPort;
  windowId: number;
}

const NAV_SLOT_VERSION_KEY = "__openharmony_ability_nav_slot_version__";
const windowNavigations: WindowSlotRegistry<WindowNavigation> =
  new WindowSlotRegistry<WindowNavigation>(NAV_SLOT_VERSION_KEY);

export function navKeyForWindow(win: window.Window): string {
  return windowSlotKey(win);
}

/** Register one window's top/bottom navigation builders and back-press port. */
export function registerWindowNavigation(
  win: window.Window,
  topBuilder: NavigationSlotBuilder | null,
  bottomBuilder: NavigationSlotBuilder | null,
  port: NavigationPort,
  windowId: number = 0,
): () => boolean {
  return windowNavigations.register(win, { topBuilder, bottomBuilder, port, windowId });
}

/** Subscribe to per-window navigation slot registration/removal changes. */
export function subscribeWindowNavigation(listener: () => void): () => void {
  return windowNavigations.subscribe(listener);
}

export function getNavigationTopBuilder(win?: window.Window): NavigationSlotBuilder | null {
  return win && windowNavigations.size > 0
    ? (windowNavigations.find(win)?.topBuilder ?? null)
    : null;
}

export function getNavigationBottomBuilder(win?: window.Window): NavigationSlotBuilder | null {
  return win && windowNavigations.size > 0
    ? (windowNavigations.find(win)?.bottomBuilder ?? null)
    : null;
}

export function getNavigationPort(win?: window.Window): NavigationPort | null {
  return win && windowNavigations.size > 0 ? (windowNavigations.find(win)?.port ?? null) : null;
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
        ? (windowNavigations.find(win, this.navKey, undefined, false)?.topBuilder ?? null)
        : null;
  }

  aboutToDisappear(): void {
    const reg = windowNavigations.getByKey(this.navKey);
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
        ? (windowNavigations.find(win, this.navKey, undefined, false)?.bottomBuilder ?? null)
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
