import { common } from "@kit.AbilityKit";
import { BusinessError, Callback, deviceInfo, emitter } from "@kit.BasicServicesKit";
import { statusBarManager } from "@kit.DeskTopExtensionKit";
import { hilog } from "@kit.PerformanceAnalysisKit";
import { DOMAIN } from "@ohos-rs/ability";
import type {
  StatusBarGroupMenu,
  StatusBarIcon,
  StatusBarItem,
  StatusBarMenuAction,
  StatusBarMenuItem,
  StatusBarMenuItemOptions,
  StatusbarPlatformProvider,
  StatusBarQuickOperation,
  StatusBarSubMenuItem,
} from "@ohos-rs/ability-plugin-statusbar";

const STATUS_BAR_SYSCAP = "SystemCapability.PCService.StatusBarManager";
const TAG = "HmsStatusbarProvider";

function toHmsIcon(icon: StatusBarIcon): statusBarManager.StatusBarIcon {
  return {
    white: icon.white,
    black: icon.black,
  };
}

function toHmsMenuAction(action: StatusBarMenuAction): statusBarManager.StatusBarMenuAction {
  const result: statusBarManager.StatusBarMenuAction = {
    abilityName: action.abilityName,
  };
  if (action.moduleName !== undefined) {
    result.moduleName = action.moduleName;
  }
  if (action.menuCode !== undefined) {
    result.menuCode = action.menuCode;
  }
  if (action.notifyOnly !== undefined) {
    result.notifyOnly = action.notifyOnly;
  }
  return result;
}

function toHmsMenuItemOptions(
  options: StatusBarMenuItemOptions,
): statusBarManager.StatusBarMenuItemOptions {
  const result: statusBarManager.StatusBarMenuItemOptions = {};
  if (options.icon !== undefined) {
    result.icon = toHmsIcon(options.icon);
  }
  if (options.selected !== undefined) {
    result.selected = options.selected;
  }
  if (options.selectedIcon !== undefined) {
    result.selectedIcon = toHmsIcon(options.selectedIcon);
  }
  return result;
}

function toHmsSubMenuItem(sub: StatusBarSubMenuItem): statusBarManager.StatusBarSubMenuItem {
  const result: statusBarManager.StatusBarSubMenuItem = {
    subTitle: sub.subTitle,
    menuAction: toHmsMenuAction(sub.menuAction),
  };
  if (sub.menuCode !== undefined) {
    result.menuCode = sub.menuCode;
  }
  if (sub.options !== undefined) {
    result.options = toHmsMenuItemOptions(sub.options);
  }
  return result;
}

function toHmsMenuItem(item: StatusBarMenuItem): statusBarManager.StatusBarMenuItem {
  const result: statusBarManager.StatusBarMenuItem = {
    title: item.title,
  };
  if (item.menuCode !== undefined) {
    result.menuCode = item.menuCode;
  }
  if (item.menuAction !== undefined) {
    result.menuAction = toHmsMenuAction(item.menuAction);
  }
  if (item.options !== undefined) {
    result.options = toHmsMenuItemOptions(item.options);
  }
  if (item.subMenu !== undefined) {
    result.subMenu = item.subMenu.map((sub: StatusBarSubMenuItem) => toHmsSubMenuItem(sub));
  }
  return result;
}

function toHmsGroupMenus(groups: StatusBarGroupMenu[]): statusBarManager.StatusBarGroupMenu[] {
  const result: statusBarManager.StatusBarGroupMenu[] = [];
  for (const group of groups) {
    const hmsGroup: statusBarManager.StatusBarGroupMenu = [];
    for (const item of group) {
      hmsGroup.push(toHmsMenuItem(item));
    }
    result.push(hmsGroup);
  }
  return result;
}

function toHmsQuickOperation(qo: StatusBarQuickOperation): statusBarManager.QuickOperation {
  const result: statusBarManager.QuickOperation = {
    abilityName: qo.abilityName,
    title: qo.title,
    height: qo.height,
  };
  if (qo.moduleName !== undefined) {
    result.moduleName = qo.moduleName;
  }
  if (qo.loadingStatus !== undefined) {
    result.loadingStatus = qo.loadingStatus;
  }
  return result;
}

function toHmsStatusBarItem(item: StatusBarItem): statusBarManager.StatusBarItem {
  const result: statusBarManager.StatusBarItem = {
    icons: toHmsIcon(item.icons),
    quickOperation: toHmsQuickOperation(item.quickOperation),
  };
  if (item.statusBarGroupMenu !== undefined) {
    result.statusBarGroupMenu = toHmsGroupMenus(item.statusBarGroupMenu);
  }
  if (item.hoverTips !== undefined) {
    result.hoverTips = item.hoverTips;
  }
  return result;
}

export class HmsStatusbarProvider implements StatusbarPlatformProvider {
  /**
   * The awaited `AsyncCallback` overload of addToStatusBar/removeFromStatusBar
   * is API 14+. Below that the callback never fires and the awaited Promise
   * never settles, hanging the bridge call forever — fail fast instead.
   */
  private ensureApi14(action: string): void {
    if (deviceInfo.sdkApiVersion < 14) {
      throw new Error(
        `${action} requires API level 14+ on OpenHarmony (current: ${deviceInfo.sdkApiVersion})`,
      );
    }
  }

  private ensureCapability(): void {
    if (!canIUse(STATUS_BAR_SYSCAP)) {
      throw new Error("Status bar capability is not supported in the current device state");
    }
  }

  async isSupported(context: common.UIAbilityContext): Promise<boolean> {
    if (!canIUse(STATUS_BAR_SYSCAP)) {
      return false;
    }
    // API 26 can accept addToStatusBar without displaying anything on an
    // unsupported device. Older systems do not expose this query and retain
    // their existing path.
    if (typeof statusBarManager.isStatusBarCapabilitySupported === "function") {
      return await statusBarManager.isStatusBarCapabilitySupported(context);
    }
    return true;
  }

  async addToStatusBar(context: common.UIAbilityContext, item: StatusBarItem): Promise<void> {
    this.ensureApi14("add-items");
    this.ensureCapability();
    const hmsItem = toHmsStatusBarItem(item);
    await new Promise<void>((resolve, reject) => {
      statusBarManager.addToStatusBar(context, hmsItem, (err: BusinessError) => {
        if (err) {
          hilog.error(
            DOMAIN,
            TAG,
            "addToStatusBar callback err: %{public}d %{public}s",
            err.code,
            err.message,
          );
          reject(err);
          return;
        }
        resolve();
      });
    });
  }

  async removeFromStatusBar(context: common.UIAbilityContext): Promise<void> {
    this.ensureApi14("remove");
    this.ensureCapability();
    // Await the AsyncCallback overload (API 14+): the tray backend issues
    // remove+add back-to-back and treats this handler's return as
    // "removal finished". The sync overload returns before SCB processes
    // the removal, so a following add lands while the old registration is
    // still live — and addToStatusBar documents duplicate registration as
    // a silent no-op ("同一个应用仅支持添加一个图标，重复添加无效"),
    // leaving the old icon rendered.
    await new Promise<void>((resolve, reject) => {
      statusBarManager.removeFromStatusBar(context, (err: BusinessError) => {
        if (err) {
          hilog.error(
            DOMAIN,
            TAG,
            "remove callback err: %{public}d %{public}s",
            err.code,
            err.message,
          );
          reject(err);
          return;
        }
        resolve();
      });
    });
  }

  updateStatusBarIcon(context: common.UIAbilityContext, icon: StatusBarIcon): void {
    this.ensureCapability();
    statusBarManager.updateStatusBarIcon(context, toHmsIcon(icon));
  }

  updateStatusBarMenu(context: common.UIAbilityContext, menus: StatusBarGroupMenu[]): void {
    this.ensureCapability();
    statusBarManager.updateStatusBarMenu(context, toHmsGroupMenus(menus));
  }

  async updateStatusBarHoverTips(context: common.UIAbilityContext, tips: string): Promise<void> {
    this.ensureCapability();
    await statusBarManager.updateStatusBarHoverTips(context, tips);
  }

  onIconClick(callback: (event: emitter.EventData) => void): void {
    if (!canIUse(STATUS_BAR_SYSCAP)) {
      return;
    }
    statusBarManager.on(
      "statusBarIconClick" as "statusBarIconClick",
      callback as Callback<emitter.EventData>,
    );
  }

  offIconClick(callback: (event: emitter.EventData) => void): void {
    if (!canIUse(STATUS_BAR_SYSCAP)) {
      return;
    }
    statusBarManager.off(
      "statusBarIconClick" as "statusBarIconClick",
      callback as Callback<emitter.EventData>,
    );
  }

  onRightMenuClick(callback: (event: emitter.EventData) => void): void {
    if (!canIUse(STATUS_BAR_SYSCAP)) {
      return;
    }
    statusBarManager.on(
      "rightMenuClick" as "rightMenuClick",
      callback as Callback<emitter.EventData>,
    );
  }

  offRightMenuClick(callback: (event: emitter.EventData) => void): void {
    if (!canIUse(STATUS_BAR_SYSCAP)) {
      return;
    }
    statusBarManager.off(
      "rightMenuClick" as "rightMenuClick",
      callback as Callback<emitter.EventData>,
    );
  }
}
