export { StatusbarPlugin } from "./src/main/ets/StatusbarPlugin";
export { UnsupportedStatusbarPlatformProvider } from "./src/main/ets/StatusBarTypes";
export type {
  StatusbarClickEvent,
  StatusBarGroupMenu,
  StatusBarIcon,
  StatusBarItem,
  StatusBarMenuAction,
  StatusBarMenuItem,
  StatusBarMenuItemOptions,
  StatusbarPlatformProvider,
  StatusbarPluginOptions,
  StatusBarQuickOperation,
  StatusBarSubMenuItem,
} from "./src/main/ets/StatusBarTypes";

export {
  setAbilityContext,
  getAbilityContext,
  createPixelMapFromRgba,
  createPixelMapFromRgbaWH,
  fillMenuItemAbilityName,
  processMenuItemIcons,
  reRegisterStatusBarClickHandlers,
} from "./src/main/ets/StatusBarUtils";
export type { StatusBarIconRgba } from "./src/main/ets/StatusBarUtils";
