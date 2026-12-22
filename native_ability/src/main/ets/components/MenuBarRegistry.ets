import { window } from "@kit.ArkUI";
import { WindowSlotRegistry, windowSlotKey } from "./WindowSlotRegistry";

/** Props passed to the registered menubar builder. */
export interface MenuBarSlotProps {
  windowId: number;
  /** Actual window identity; logical zero is local to each component host. */
  menuKey?: string;
}

/** Menubar builder slot. Registered by the menu plugin at install time. */
export type MenuBarSlotBuilder = WrappedBuilder<[MenuBarSlotProps]>;

/**
 * Core -> menu-plugin notification port. The menu plugin registers one
 * implementation per window; core calls it on fullscreen-visibility and focus events.
 */
export interface MenuBarPort {
  /**
   * Pre-IME key handling (KeyDown only): clipboard / zoom shortcut blocking per
   * window policy, accelerator dispatch, ESC fullscreen recover.
   */
  onKeyPreIme: (event: KeyEvent, windowId: number) => boolean;
  /** Menubar visibility changed for this window (fullscreen toggle, RECOVER). */
  onMenubarVisibility: (windowId: number, visible: boolean) => void;
  /** Popup open state changed for this window (close popups on fullscreen entry). */
  onMenuShown: (windowId: number, shown: boolean) => void;
  /** Clear held modifiers when key-up may be delivered to another window. */
  onWindowFocusLost?: (windowId: number) => void;
  /** Release handlers owned by a page whose window/menu host is disappearing. */
  onHostDisappear?: () => void;
}

export interface WindowMenuBarRecord {
  builder: MenuBarSlotBuilder;
  port: MenuBarPort;
  windowId: number;
}

export const MENU_SLOT_VERSION_KEY = "__openharmony_ability_menu_slot_version__";

const windowMenuBars: WindowSlotRegistry<WindowMenuBarRecord> =
  new WindowSlotRegistry<WindowMenuBarRecord>(MENU_SLOT_VERSION_KEY);

export function menuKeyForWindow(win: window.Window): string {
  return windowSlotKey(win);
}

/** Register one window's menubar presentation. A stale owner cannot remove its replacement. */
export function registerWindowMenuBar(
  win: window.Window,
  builder: MenuBarSlotBuilder,
  port: MenuBarPort,
  windowId: number = 0,
): () => boolean {
  return windowMenuBars.register(win, { builder, port, windowId });
}

export function getMenuBarPort(
  win?: window.Window,
  knownNativeId?: number,
  allowPropertyRead: boolean = true,
): MenuBarPort | null {
  if (!win || windowMenuBars.size === 0) {
    return null;
  }
  return windowMenuBars.find(win, undefined, knownNativeId, allowPropertyRead)?.port ?? null;
}

export function findMenuBarBuilder(win: window.Window, menuKey: string): MenuBarSlotBuilder | null {
  return windowMenuBars.find(win, menuKey, undefined, false)?.builder ?? null;
}

export function getMenuBarPortByKey(menuKey: string): MenuBarPort | undefined {
  return windowMenuBars.getByKey(menuKey)?.port;
}
