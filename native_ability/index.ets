export { NativeAbility } from "./src/main/ets/ability/NativeAbility";
export { NativeWindowAbility } from "./src/main/ets/ability/NativeWindowAbility";
export {
  AsyncPluginBase,
  LazyPlugin,
  BridgeAbilityCreateLifecyclePayload,
  BridgeEmptyLifecyclePayload,
  BridgeMemoryLevelLifecyclePayload,
  BridgeWindowStageEventLifecyclePayload,
  PluginBase,
  SyncPluginBase,
} from "./src/main/ets/ability/type";
export type {
  AsyncBridgePlugin,
  BridgeBindings,
  BridgeCallContext,
  BridgeComponentTouchEvent,
  BridgeContextRequirement,
  BridgeDispatchHook,
  BridgeLifecycleEvent,
  BridgeLifecycleKind,
  BridgeLifecyclePayload,
  BridgeSurfaceRegion,
  BridgeTypedValue,
  BridgePlugin,
  BridgePluginContext,
  BridgePluginDeclaration,
  BridgePluginExecution,
  BridgePluginFactory,
  BridgePluginHookContext,
  MainThreadSyncBridgePlugin,
  Module,
} from "./src/main/ets/ability/type";
export { DefaultXComponent } from "./src/main/ets/components/DefaultXComponent";
export { notifyPrimaryWebviewController } from "./src/main/ets/components/DefaultXComponent";
export { setPrimaryWebviewControllerCallback } from "./src/main/ets/components/DefaultXComponent";
export { invokeNativeBackPressInterceptor } from "./src/main/ets/runtime/BackPress";
export { WindowManager } from "./src/main/ets/window/WindowManager";

// ─── Menubar extension seam (consumed by the menu plugin package) ────────────
// The menu UI cluster (MenuBarComponent / menu.ets / menu_types /
// accelerator matcher) lives in plugins/menu (@ohos-rs/ability-plugin-menu,
// mirroring crates/plugin-menu). Core pages compose the menubar through this
// registered slot and notify the menu plugin through this port — the core
// package never imports the menu package.
export {
  setMenuBarSlotBuilder,
  getMenuBarSlotBuilder,
  menuKeyForWindow,
  registerWindowMenuBar,
  setMenuBarPort,
  getMenuBarPort,
} from "./src/main/ets/components/MenuBarSlot";
export type {
  MenuBarSlotProps,
  MenuBarSlotBuilder,
  MenuBarPort,
} from "./src/main/ets/components/MenuBarSlot";

// ─── Mobile navigation extension seam (consumed by the navigation plugin) ────
// The native top navigation bar, bottom tab bar, and page back-press helper
// (`NavigationTopBarComponent`, `NavigationBottomTabBarComponent`,
// `handleNavigationBackPress`) live in plugins/navigation
// (@ohos-rs/ability-plugin-navigation, mirroring crates/plugin-navigation).
// Core pages (`MainPage`, `SubWindowPage`) compose them through internal slot hosts
// without importing the plugin package.
export {
  navKeyForWindow,
  registerWindowNavigation,
  getNavigationTopBuilder,
  getNavigationBottomBuilder,
  getNavigationPort,
} from "./src/main/ets/components/NavigationSlot";
export type {
  NavigationSlotProps,
  NavigationSlotBuilder,
  NavigationPort,
} from "./src/main/ets/components/NavigationSlot";

// ─── Per-window webview feature flags (set by WindowManager, read by the
// menu plugin's key port) ────────────────────────────────────────────────────
export {
  setClipboardEnabled,
  isClipboardEnabled,
  hasWebviewKeyboardPolicy,
  clearClipboardEnabled,
  setZoomHotkeysEnabled,
  isZoomHotkeysEnabled,
  clearZoomHotkeysEnabled,
} from "./src/main/ets/helper/window_flags";

// ─── Bridge host registry (consumed by the statusbar plugin package) ─────────
// StatusBarUtils.ets (plugins/statusbar) registers SCB receiver callbacks that
// fire outside any plugin-instance context, so its reverse events go through
// the process-wide registry instead of a BridgePluginContext.
export { BridgeHostRegistry } from "./src/main/ets/bridge/BridgeHost";

// ─── Key synthesis helpers (exported for WebviewPlugin.ets bridge plugin) ────
// ohos-webview-key-synthesis: synthetic DOM KeyboardEvents for the webview
// (ArkWeb's native key events are degenerate — see helper for details).
export {
  notifyKeySynthesisController,
  synthesizeDomKeyEvent,
  KEY_SYNTHESIS_SHIM,
  setWebFocused,
  isWebFocused,
} from "./src/main/ets/helper/key_synthesis";

// ─── Per-window webview flags (consumed by the menu plugin) ──────────────────
// WindowManager.setWebviewFlags stores the create payload's clipboard and
// zoomHotkeys policies in helper/window_flags.ets. The menu plugin's key port
// (plugins/menu/src/main/ets/MenuPlugin.ets, CoreMenuBarPort.onKeyPreIme)
// imports these helpers from this package barrel and uses them to decide
// whether to consume Ctrl+=/- and clipboard shortcuts before the page. The
// flags no longer gate ArkWeb `zoomAccess`: 8e32424d pinned zoomAccess(true)
// at webview build because it is the master switch over gesture AND
// programmatic zoom (1125 regression M36-36/42/45 — a false value rejects
// WebviewController.zoom() with "Function not enabled").

// ─── Shared bridge-plugin utilities (issue #87 minor-6) ──────────────────────
// DOMAIN used to be re-declared in every plugin that logs via hilog; the
// request-type validator and the { accepted: boolean } acknowledgement shape
// were duplicated per plugin with drifting signatures. Plugins import these
// from "@ohos-rs/ability" in their standalone workspace packages.
export { DOMAIN, NATIVE_MODULE_STORAGE_KEY, MAIN_WINDOW_ID } from "./src/main/ets/helper/constants";
export {
  expectBridgeRequestType,
  BridgeAcknowledgement,
} from "./src/main/ets/helper/bridge_plugin_utils";
