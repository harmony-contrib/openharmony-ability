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
export { invokeNativeBackPressInterceptor } from "./src/main/ets/runtime/NativeModuleLoader";
export { WindowManager } from "./src/main/ets/window/WindowManager";
// Process-level bridge host registry (session hosts + the one-way process-exit latch); exported
// so plugin unit tests can reset the latch between cases after driving an explicit exit.
export { BridgeHostRegistry } from "./src/main/ets/bridge/BridgeHost";

// ─── Per-window pre-IME key interceptor & UI-agnostic edit target registries ─
export {
  registerWindowKeyPreImeInterceptor,
  dispatchWindowKeyPreIme,
} from "./src/main/ets/window/WindowKeyInterceptorRegistry";
export type { WindowKeyPreImeHandler } from "./src/main/ets/window/WindowKeyInterceptorRegistry";
export {
  registerWindowEditTarget,
  getWindowEditTarget,
} from "./src/main/ets/window/WindowEditTargetRegistry";
export type { WindowEditTarget } from "./src/main/ets/window/WindowEditTargetRegistry";

// ─── Menubar extension seam (consumed by the menu plugin package) ────────────
export {
  menuKeyForWindow,
  registerWindowMenuBar,
  getMenuBarPort,
} from "./src/main/ets/components/MenuBarRegistry";
export type {
  MenuBarSlotProps,
  MenuBarSlotBuilder,
  MenuBarPort,
} from "./src/main/ets/components/MenuBarRegistry";

// ─── Mobile navigation extension seam (consumed by the navigation plugin) ────
export {
  navKeyForWindow,
  registerWindowNavigation,
  subscribeWindowNavigation,
  getNavigationTopBuilder,
  getNavigationBottomBuilder,
  getNavigationPort,
} from "./src/main/ets/components/NavigationSlot";
export type {
  NavigationSlotProps,
  NavigationSlotBuilder,
  NavigationPort,
} from "./src/main/ets/components/NavigationSlot";

// ─── Shared bridge-plugin utilities ──────────────────────────────────────────
export { DOMAIN, MAIN_WINDOW_ID } from "./src/main/ets/helper/constants";
export {
  expectBridgeRequestType,
  BridgeAcknowledgement,
} from "./src/main/ets/helper/bridge_plugin_utils";
