import { common } from "@kit.AbilityKit";
import { emitter } from "@kit.BasicServicesKit";
import { image } from "@kit.ImageKit";

export interface StatusBarIcon {
  white: image.PixelMap;
  black: image.PixelMap;
}

export interface StatusBarQuickOperation {
  abilityName: string;
  title: string;
  height: number;
  moduleName?: string;
  loadingStatus?: boolean;
}

export interface StatusBarMenuAction {
  abilityName: string;
  moduleName?: string;
  menuCode?: string;
  notifyOnly?: boolean;
}

export interface StatusBarMenuItemOptions {
  icon?: StatusBarIcon;
  selected?: boolean;
  selectedIcon?: StatusBarIcon;
}

export interface StatusBarSubMenuItem {
  subTitle: string;
  menuAction: StatusBarMenuAction;
  menuCode?: string;
  options?: StatusBarMenuItemOptions;
}

export interface StatusBarMenuItem {
  title: string;
  menuAction?: StatusBarMenuAction;
  subMenu?: StatusBarSubMenuItem[];
  menuCode?: string;
  options?: StatusBarMenuItemOptions;
}

export type StatusBarGroupMenu = StatusBarMenuItem[];

export interface StatusBarItem {
  icons: StatusBarIcon;
  quickOperation: StatusBarQuickOperation;
  statusBarGroupMenu?: StatusBarGroupMenu[];
  hoverTips?: string;
}

export interface StatusbarClickEvent {
  iconClickType?: string;
  menuCode?: string;
}

export interface StatusbarPlatformProvider {
  isSupported?(context: common.UIAbilityContext): Promise<boolean>;
  addToStatusBar(context: common.UIAbilityContext, item: StatusBarItem): Promise<void>;
  removeFromStatusBar(context: common.UIAbilityContext): Promise<void>;
  updateStatusBarIcon(context: common.UIAbilityContext, icon: StatusBarIcon): Promise<void> | void;
  updateStatusBarMenu(
    context: common.UIAbilityContext,
    menus: StatusBarGroupMenu[],
  ): Promise<void> | void;
  updateStatusBarHoverTips(context: common.UIAbilityContext, tips: string): Promise<void>;
  onIconClick(callback: (event: emitter.EventData) => void): void;
  offIconClick(callback: (event: emitter.EventData) => void): void;
  onRightMenuClick(callback: (event: emitter.EventData) => void): void;
  offRightMenuClick(callback: (event: emitter.EventData) => void): void;
}

export interface StatusbarPluginOptions {
  provider?: StatusbarPlatformProvider;
}

export class UnsupportedStatusbarPlatformProvider implements StatusbarPlatformProvider {
  async isSupported(_context: common.UIAbilityContext): Promise<boolean> {
    return false;
  }

  async addToStatusBar(_context: common.UIAbilityContext, _item: StatusBarItem): Promise<void> {
    throw new Error(
      "Unsupported: status bar tray requires an HMS or custom StatusbarPlatformProvider",
    );
  }

  async removeFromStatusBar(_context: common.UIAbilityContext): Promise<void> {
    throw new Error(
      "Unsupported: status bar tray requires an HMS or custom StatusbarPlatformProvider",
    );
  }

  updateStatusBarIcon(_context: common.UIAbilityContext, _icon: StatusBarIcon): void {
    throw new Error(
      "Unsupported: status bar tray requires an HMS or custom StatusbarPlatformProvider",
    );
  }

  updateStatusBarMenu(_context: common.UIAbilityContext, _menus: StatusBarGroupMenu[]): void {
    throw new Error(
      "Unsupported: status bar tray requires an HMS or custom StatusbarPlatformProvider",
    );
  }

  async updateStatusBarHoverTips(_context: common.UIAbilityContext, _tips: string): Promise<void> {
    throw new Error(
      "Unsupported: status bar tray requires an HMS or custom StatusbarPlatformProvider",
    );
  }

  onIconClick(_callback: (event: emitter.EventData) => void): void {}

  offIconClick(_callback: (event: emitter.EventData) => void): void {}

  onRightMenuClick(_callback: (event: emitter.EventData) => void): void {}

  offRightMenuClick(_callback: (event: emitter.EventData) => void): void {}
}
