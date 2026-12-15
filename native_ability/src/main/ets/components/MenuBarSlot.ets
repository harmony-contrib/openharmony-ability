import { window } from "@kit.ArkUI";
import {
  findMenuBarBuilder,
  getMenuBarPortByKey,
  menuKeyForWindow,
  MenuBarSlotBuilder,
} from "./MenuBarRegistry";

export { menuKeyForWindow, registerWindowMenuBar, getMenuBarPort } from "./MenuBarRegistry";
export type { MenuBarSlotProps, MenuBarSlotBuilder, MenuBarPort } from "./MenuBarRegistry";

/**
 * Renders the registered menubar builder slot for one window.
 *
 * The slot is read LIVE (registry lookup) instead of being snapshotted at page construction
 * because `MenuPlugin` declares `requires: ["ui-context"]` and installs after `MainPage` /
 * `FloatPage` construct. The AppStorage version key drives a `@Watch` re-read as soon as the
 * plugin registers its builder for this window.
 */
@Component
export struct MenuBarSlotHost {
  @Prop windowId: number = 0;
  @StorageLink("__openharmony_ability_menu_slot_version__")
  @Watch("onSlotRegistered")
  slotVersion: number = 0;
  @State private slot: MenuBarSlotBuilder | null = null;
  private menuKey: string = "";
  private hostWindow?: window.Window;

  aboutToAppear(): void {
    this.hostWindow = window.findWindow(this.getUIContext().getWindowName());
    this.menuKey = this.hostWindow ? menuKeyForWindow(this.hostWindow) : "";
    this.onSlotRegistered();
  }

  onSlotRegistered(): void {
    const win = this.hostWindow;
    if (!win) return;
    this.slot = findMenuBarBuilder(win, this.menuKey);
  }

  aboutToDisappear(): void {
    // The native window may already be destroyed; use the identity saved at mount.
    getMenuBarPortByKey(this.menuKey)?.onHostDisappear?.();
    this.hostWindow = undefined;
  }

  build() {
    if (this.slot) {
      this.slot.builder({ windowId: this.windowId, menuKey: this.menuKey });
    }
  }
}
