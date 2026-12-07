import { NodeContent } from "@kit.ArkUI";
import common from "@ohos.app.ability.common";
import { FrameNode } from "@ohos.arkui.node";
import { UIContext } from "@ohos.arkui.UIContext";
import resourceManager from "@ohos.resourceManager";
import window from "@ohos.window";
import { image } from "@kit.ImageKit";
import { emitter } from "@kit.BasicServicesKit";

export interface WindowAvoidAreaInfo {
  type: number;
  area: Object;
}

/** One display's position in physical pixels (`set_display_layout` wire type). */
export interface DisplayPosition {
  id: number;
  x: number;
  y: number;
}

export interface ApplicationLifecycle {
  bridgePlugins: BridgePluginDeclaration[];
  environmentCallback: EnvironmentCallback;
  windowStageEventCallback: WindowStageEventCallback;
  keyboardEventCallback: KeyboardCallback;
}

// Trailing windowId parameters (multi-UIAbility, design.md D3/D8): 0 = the
// process's first instance, or a spawned instance's pre-allocated tauri window
// id. Payload-object callbacks whose object already wraps windowId
// (onWindowSizeChange / onWindowRectChange) keep their single-arg shape.
export interface EnvironmentCallback {
  onConfigurationUpdated: (arg: object, windowId: number) => void;
  onMemoryLevel: (arg: number, windowId: number) => void;
}

export interface KeyboardCallback {
  onKeyboardHeightChange: (height: number, windowId: number) => void;
  /**
   * Pre-IME key forward consumed by Rust (Eulogizethesun/tauri#109). Optional so
   * this HAR keeps working against a native `.so` built before the field existed.
   */
  onKeyEvent?: (event: KeyEventPayload) => void;
}

/**
 * Payload of `KeyboardCallback.onKeyEvent`. `action`: 0 = Down, 1 = Up
 * (KeyType has no other values that map to the NDK action domain).
 */
export interface KeyEventPayload {
  keyCode: number;
  action: number;
  deviceId: number;
}

// NewWantData payload for onNewWant. Optional continuation fields are read with
// unwrap_or fallbacks on the Rust side (lifecycle.rs), so older payloads without
// them stay valid. isContinuation is the symbolic result of comparing
// launchParam.launchReason === AbilityConstant.LaunchReason.CONTINUATION.
export interface NewWantData {
  uri: string;
  parametersJson: string;
  isContinuation?: boolean;
}

export interface CreateWithWantData {
  uri: string;
  isContinuation?: boolean;
  parametersJson?: string;
}

export interface WindowStageEventCallback {
  onWindowStageCreate: (windowId: number) => void;
  onWindowStageDestroy: (windowId: number) => void;
  onAbilityCreate: (arg: string, windowId: number) => void;
  onAbilityCreateWithWant: (data: CreateWithWantData, windowId: number) => void;
  onAbilityDestroy: (windowId: number) => void;
  onAbilitySaveState: (windowId: number) => void;
  onWindowStageEvent: (arg: number, windowId: number) => void;
  onWindowSizeChange: (arg: object) => void;
  onWindowRectChange: (arg: object) => void;
  onAvoidAreaChange: (arg: object, windowId: number) => void;
  onNewWant: (data: NewWantData, windowId: number) => void;
  // Window focus/avoid-area dispatch through the main tree's typed wraps (#93): the
  // WindowManager registry fans these out per window; the wrap carries the
  // windowId inside (WindowFocusEventWrap/WindowAvoidAreaEventWrap).
  onWindowFocusChange: (arg: object) => void;
  // PC/2in1 pre-close probe (onPrepareToTerminateAsync). Return true to CANCEL
  // this termination, false to allow it (normal destroy chain follows). The
  // windowId identifies the instance routing the probe; implementations that
  // do not need it keep the zero-arg shape (optional parameter).
  onPrepareToTerminate: (windowId?: number) => boolean;
}

export interface WebViewComponentEventCallback {
  onComponentCreated: () => void;
  onComponentDestroyed: () => void;
}

export interface OnDownloadStartResult {
  allow?: boolean;
  tempPath?: string;
}

export interface OnWindowNewResult {
  allow: boolean;
  isCreate: boolean;
}

export interface WebViewInitData {
  url?: string;
  id?: string;
  windowId?: number;
  style?: WebViewStyle;
  javascriptEnable?: boolean;
  devtools?: boolean;
  transparent?: boolean;
  clipboard?: boolean;
  zoomHotkeysEnabled?: boolean;
  dragDropOverlay?: boolean;
  autoplay?: boolean;
  userAgent?: string;
  initializationScripts?: string[];
  headers?: Record<string, string>;
  html?: string;
  useHttpsIntercept?: boolean;
  httpsInterceptProtocols?: string[];
  onDragAndDrop?: (event: string) => void;
  onDownloadStart?: (url: string, tempPath: string | undefined) => OnDownloadStartResult;
  onDownloadEnd?: (url: string, tempPath: string | undefined, success: boolean) => void;
  onNavigationRequest?: (url: string) => boolean;
  onTitleChange?: (title: string) => void;
  onPageBegin?: (url: string) => void;
  onPageEnd?: (url: string) => void;
  onCloseWindow?: () => void;
  onWindowNew?: (targetUrl: string, isAlert: boolean, isUserTrigger: boolean) => OnWindowNewResult;
}

export interface WebViewStyle {
  x?: number | string;
  y?: number | string;
  width?: number | string;
  height?: number | string;
  visible?: boolean;
  backgroundColor?: string | Color | number;
}

export interface NormalizedConfiguration {
  language: string;
  colorMode: number;
  direction: number;
  screenDensity: number;
  displayId: number;
  hasPointerDevice: boolean;
  fontSizeScale: number;
  fontWeightScale: number;
  mcc: string;
  mnc: string;
}

export interface AbilityInitContext {
  basePath?: string;
  prefPath?: string;
  preferredLocales?: string;
  moduleName?: string;
  /** HAP module name from `currentHapModuleInfo.name` (e.g. `entry_desktop`)
   * -- NOT the .so library name carried by `moduleName`. */
  hapModuleName?: string;
  resourceManager?: resourceManager.ResourceManager;
  configuration?: NormalizedConfiguration;
}

/**
 * A named value exchanged through the N-API bridge. `typeName` is a stable Rust ↔ ArkTS contract
 * (for example `std.string`, `std.bytes`, or `account.LoginToken`); `value` remains the actual
 * N-API value, not a serialization or Base64 envelope.
 */
export interface BridgeTypedValue {
  typeName: string;
  value: ESObject;
}

export interface BridgeBindings {
  bridgeInvoke: (
    pluginId: string,
    action: string,
    requestTypeName: string,
    responseTypeName: string,
    value: ESObject,
    timeoutMs: number,
  ) => Promise<ESObject>;
  bridgeInvokeSync: (
    pluginId: string,
    action: string,
    requestTypeName: string,
    responseTypeName: string,
    value: ESObject,
  ) => ESObject;
  bridgeDispatch: () => void;
}

export interface Module {
  /**
   * Opens this native module's Ability-session bridge before any component is rendered. The
   * owner is unique per Ability session and guards a later session from stale cleanup.
   *
   * Back-compat: legacy native modules (built before the pluginize refactor) expose
   * `init(context?: AbilityInitContext): ApplicationLifecycle`. Callers that bridge both
   * shapes (ProcessInitializer) type the module as ESObject before invoking.
   */
  init: (
    bindings: BridgeBindings | ESObject,
    bridgeOwner?: string,
    context?: AbilityInitContext,
  ) => ApplicationLifecycle;
  /** Releases only the matching Ability-session bridge; stale owners are ignored. */
  disposeBridge: (bridgeOwner: string) => void;
  /**
   * Mounts this native module's one Rust render tree into `slot`. `renderOwner` is unique per
   * appearance and protects a later render from stale cleanup; another concurrently active
   * DefaultXComponent must use a different native module.
   */
  render: (slot: NodeContent, renderOwner: string, nativeWindowId?: number) => void;
  /** Mounts a second native render surface in the specified Float sub-window. */
  renderWindow?: (
    slot: NodeContent,
    renderOwner: string,
    windowId: number,
    nativeWindowId?: number,
  ) => void;
  notifyNativeWindowClose?: (windowId: number) => void;
  /** Releases only the render tree owned by `renderOwner`. */
  disposeRender: (renderOwner: string) => void;
  /** Releases the remaining render tree when the WindowStage is torn down. */
  disposeAllRenders: () => void;
  /**
   * Optional: updates the native XComponent node's ArkUI hit-test response regions directly
   * when underlay hit-test exclusions are active. Passing surfaceWidth <= 0 or surfaceHeight <= 0
   * resets the node to its default full-surface hit region.
   */
  setSurfaceResponseRegions?: (
    windowId: number,
    surfaceWidth: number,
    surfaceHeight: number,
    regions: BridgeSurfaceRegion[],
  ) => void;
  /** Synchronous page-back decision exported by the native module, when it has one. */
  onBackPressIntercept?: () => boolean;
  /** Legacy N-API spelling retained for modules built before camel-case code generation. */
  on_back_press_intercept?: () => boolean;
  // ─── Optional NAPI free-function exports (issue #87 minor-4) ───
  // Crate-level `#[napi]` fns that the platform layer calls directly. Declared
  // optional: pre-pluginize legacy modules lack them, so callers keep their
  // typeof-probes before invoking. These used to be duck-typed via `as ESObject`.
  /** `is_desktop_device` — desktop form-factor probe (setupMenuPopup guard,
   *  FloatPage `__openharmony_ability_is_desktop__`). */
  isDesktopDevice?: () => boolean;
  /** `notify_window_close` -- sub-window close-button / FloatPage aboutToDisappear. */
  notifyWindowClose?: (windowId: number) => void;
  /** `notify_window_status` — NativeAbility windowStatusChange fan-in. */
  notifyWindowStatus?: (windowId: number, status: number) => void;
  /** `notify_window_focus` -- FloatPage windowEvent ACTIVE/INACTIVE fan-in
   *  (#180(1): sub-window focus transitions reach tao through the
   *  PENDING_WINDOW_FOCUS queue; camelCase wire, typeof-probed like the other
   *  optional exports so stale HARs degrade to a structured warn). */
  notifyWindowFocus?: (windowId: number, focused: boolean) => void;
  /** `set_display_layout` — display.getAllDisplays() position overlay push
   *  (multi-monitor, issue Eulogizethesun/tauri#106). One `{ id, x, y }` entry
   *  per display. */
  setDisplayLayout?: (layout: Array<DisplayPosition>) => void;
  /** `read_continue_snapshot` — onContinue source-side snapshot read. */
  readContinueSnapshot?: () => string;
  /** `update_cursor_position` -- onMouse cursor tracking (MainPage AND
   *  FloatPage, fed via helper/cursor_feed.ets -- ohos-cursor-passthrough D2;
   *  the values are screen-global vp since the same change). */
  updateCursorPosition?: (x: number, y: number) => void;
  /** `register_create_sub_window_tsfn` — legacy create_os_window path hookup. */
  registerCreateSubWindowTsfn?: (createSubWindow: (config: ESObject) => Promise<number>) => void;
  /** `notify_float_window_registered` — sub-window creation-chain settle signal (success or
   *  failure); drains the Rust-side ops queued against the pre-registration race window
   *  (doc/OHOS窗口遗留问题.md issue-7 addendum). */
  notifyFloatWindowRegistered?: (windowId: number, registered: boolean) => void;
  /** `enable_float_pending_tracking` — sub-window pending-registry capability handshake
   *  (review V1); arms the Rust-side gate only when present, so a stale HAR keeps the
   *  pre-fix fire-and-forget semantics. */
  enableFloatPendingTracking?: () => void;
  /** `notify_ui_ability_start_failed` — start-ui-ability deferred-catch rollback
   *  (AppControlPlugin): AMS rejected the spawn after the bridge response already
   *  returned accepted; drops the pending D7 handshake entry and the label→id
   *  pairing so a rejected spawn cannot strand them (review G15). */
  notifyUiAbilityStartFailed?: (windowId: number) => void;
  /** `notify_set_color_mode_failed` — set-color-mode deferred-catch failure
   *  surfacing (AppControlPlugin): setColorMode runs on a later tick than the
   *  bridge response (deadlock avoidance, ohos-constraints 4.3), so an
   *  execution failure (e.g. 16000011 context-gone teardown race) arrives
   *  after accepted=true already returned; this notify records it on the
   *  Rust side instead of swallowing it (issue Eulogizethesun/tauri#222). */
  notifySetColorModeFailed?: (code: number, message: string) => void;
  /** `notify_set_color_mode_succeeded` — set-color-mode deferred-tick success
   *  surfacing (AppControlPlugin): closes the completion loop opened by
   *  notifySetColorModeFailed — the Rust slot can only distinguish "failed"
   *  from "nothing reported yet" if the success path also notifies (issue
   *  Eulogizethesun/tauri#222). Optional export: typeof-probed at the call
   *  site, so a stale .so keeps the pre-fix silent-success semantics. */
  notifySetColorModeSucceeded?: () => void;
  /** `enable_ui_ability_pending_tracking` — UIAbility spawn pending-registry
   *  capability handshake (mirrors enableFloatPendingTracking); arms the Rust-side
   *  gate only when present, so a stale HAR keeps the pre-registry fire-and-forget
   *  semantics instead of wedging ops against entries no ArkTS code would settle. */
  enableUiAbilityPendingTracking?: () => void;
  /**
   * Synchronous ArkTS platform callback -> Rust plugin decision. The value is a named N-API
   * object and must be returned before the platform callback resumes. `windowId` identifies the
   * emitting UIAbility instance so the Rust registry gates the event on THAT session's
   * readiness; it is optional only for wire compatibility with an older native module.
   */
  onBridgeSyncEvent?: (
    pluginId: string,
    event: string,
    requestTypeName: string,
    responseTypeName: string,
    value: ESObject,
    windowId?: number,
  ) => ESObject;
  onBridgeLifecycle?: (kind: string, windowId: number) => void;
  /**
   * Legacy opt-in for native modules that register a custom `webview` URL scheme. Retained so
   * ProcessInitializer can probe for web-engine requirements on pre-pluginize modules. New
   * modules register schemes through their bridge plugin instead.
   */
  registerCustomProtocol?: () => void;
}

export interface WindowConfig {
  name: string;
  /** @deprecated Unused — OHOS createSubWindow only accepts name. Retained for NAPI compat. */
  type: number;
  windowId: number;
  width?: number;
  height?: number;
  x?: number;
  y?: number;
  decorations?: boolean; // Phase 2: show/hide title bar, default true
  transparent?: boolean; // Phase 3: window background transparent, default false
  backgroundColor?: number; // Phase 3: window background color in 0xAARRGGBB format
}

/**
 * Huawei account info returned by Account Kit login (canonical camelCase keys,
 * read by Rust `parse_account_info`). `accessToken` is only present in some
 * scenarios; other fields are empty strings when Account Kit omits them.
 */
export interface AccountInfo {
  uid: string;
  openId: string;
  unionId: string;
  displayName: string;
  avatarUri: string;
  authorizationCode: string;
  accessToken: string | null;
}

// (Removed) `export interface ArkHelper { ... }` — the ArkHelper class/object
// was the pre-bridge-plugin transport. `createArkHelper()` had zero callers
// (ArkHelper.ets deleted), and `set_helper` was never invoked after the
// #[ability] derive refactor, so no ArkHelper instance ever existed at runtime.
// All capability now flows through bridge plugins (WindowClient / MenuPlugin /
// StatusbarPlugin / ClipboardClient / AutostartClient etc.). Removed in
// decoupling task #6 (A-group). Do NOT reintroduce a monolithic helper type —
// add capability via a new bridge plugin instead.

export type BridgePluginExecution = "async" | "sync-main-thread";
export type BridgeContextRequirement = "ability" | "window-stage" | "ui-context";

/** Rust-side scheduling contract exported after one native module configures its registry. */
export interface BridgePluginDeclaration {
  id: string;
  execution: BridgePluginExecution;
  requires: BridgeContextRequirement[];
}
export type BridgeLifecycleKind =
  | "ability-create"
  | "ability-destroy"
  | "window-stage-create"
  | "window-stage-destroy"
  | "window-stage-event"
  | "ui-context-ready"
  | "ui-context-destroy"
  | "configuration-updated"
  | "memory-level";

export class BridgeEmptyLifecyclePayload {}

export class BridgeAbilityCreateLifecyclePayload {
  readonly restoredState: string;

  constructor(restoredState: string) {
    this.restoredState = restoredState;
  }
}

export class BridgeWindowStageEventLifecyclePayload {
  readonly event: number;

  constructor(event: number) {
    this.event = event;
  }
}

export class BridgeMemoryLevelLifecyclePayload {
  readonly level: number;

  constructor(level: number) {
    this.level = level;
  }
}

export type BridgeLifecyclePayload =
  | BridgeEmptyLifecyclePayload
  | BridgeAbilityCreateLifecyclePayload
  | BridgeWindowStageEventLifecyclePayload
  | BridgeMemoryLevelLifecyclePayload;

export interface BridgeLifecycleEvent {
  readonly kind: BridgeLifecycleKind;
  readonly payload: BridgeLifecyclePayload;
}

/**
 * Context is intentionally ArkTS-only and scoped to one Ability-session plugin instance. Native
 * module routing is a BridgeHost implementation detail: plugins operate only on their attached
 * platform context and never branch on a module name.
 *
 * A native module is bound to exactly one `DefaultXComponent` at a time, and every plugin for
 * that module shares the component's root FrameNode. An Ability may host several components by
 * using a distinct native module for each one. There are no named slots or registries: the root
 * exists before
 * `ui-context-ready`, so plugins can mount nodes during `onInstall`. `appendChild`/`removeChild`
 * use a caller-chosen key as the plugin's own cleanup credential; handle-based composition
 * (`getFrameNode`) is the Rust-facing surface of the built-in `ohos.node` plugin.
 */
export interface BridgeSurfaceRegion {
  x: number;
  y: number;
  width: number;
  height: number;
}

export interface BridgePluginContext {
  pluginId: string;
  sessionId: string;
  abilityContext: common.UIAbilityContext;
  isActive: () => boolean;
  /** Returns the Ability-level WindowStage. This is not necessarily the component's window. */
  getWindowStage: () => window.WindowStage;
  /** Resolves the actual Window that owns the attached DefaultXComponent. */
  getWindow: () => window.Window;
  getUIContext: () => UIContext;
  /**
   * Returns this module's component root FrameNode, attached before
   * `ui-context-ready`. Plugins mount their own nodes here.
   */
  getRootFrameNode: () => FrameNode;
  /**
   * Returns this module's underlay root FrameNode, rendered behind the native XComponent
   * ContentSlot (and above backdropBlur). Used by plugins that compose embedded surfaces
   * behind native UI with transparent hole-punching.
   */
  getUnderlayFrameNode: () => FrameNode;
  /**
   * Appends a FrameNode to this module's component root. `key` must be unique per plugin
   * (normally prefixed by the plugin id) and is the cleanup credential for `removeChild`. An
   * optional `cleanup` runs when
   * the node is removed or the bridge session disposes.
   */
  appendChild: (key: string, node: FrameNode, cleanup?: () => void) => void;
  /** Removes the node previously appended under `key` and runs its cleanup. */
  removeChild: (key: string) => void;
  /**
   * Appends a FrameNode to this module's underlay root (rendered behind the native XComponent
   * surface). `key` is the cleanup credential for `removeUnderlayChild`.
   */
  appendUnderlayChild: (key: string, node: FrameNode, cleanup?: () => void) => void;
  /** Removes the underlay node previously appended under `key` and runs its cleanup. */
  removeUnderlayChild: (key: string) => void;
  /**
   * Declares window-coordinate rectangles punched out of the native XComponent surface's
   * hit-test response region so touch and pointer events fall through to underlay nodes.
   */
  setSurfaceHitExclusions: (key: string, regions: BridgeSurfaceRegion[]) => void;
  /** Clears hit-test exclusion rectangles previously registered under `key`. */
  clearSurfaceHitExclusions: (key: string) => void;
  /**
   * Resolves an opaque node handle issued by the built-in `ohos.node` plugin (for example a
   * container created from Rust) into its ArkTS FrameNode.
   */
  getFrameNode: (handle: number) => FrameNode;
  /**
   * Makes an immediate, named N-API request to the matching Rust plugin. It is valid only while
   * the current ArkTS/N-API callback is active; do not retain the input or result.
   */
  invokeNativeSync: (
    event: string,
    requestTypeName: string,
    responseTypeName: string,
    value: ESObject,
  ) => ESObject;
  /**
   * Sends the same named event to every active Rust facade for this process-level capability.
   * This is reserved for genuinely process-global platform transitions (for example ArkWeb
   * engine initialization); ordinary callbacks must use `invokeNativeSync`.
   */
  invokeNativeSyncProcessWide: (
    event: string,
    requestTypeName: string,
    responseTypeName: string,
    value: ESObject,
  ) => ESObject[];
  /**
   * Registers a cross-cutting dispatch hook on this host. The hook runs before EVERY plugin
   * invocation on the host — including the registering plugin's own calls. Throwing from a
   * hook member fails the intercepted call; an async hook may return a Promise to delay
   * async dispatch. Hooks live for the Ability session: they are dropped when the host
   * disposes, so plugins typically register in `onInstall` and never unregister.
   */
  registerDispatchHook: (hook: BridgeDispatchHook) => void;
}

/**
 * Cross-cutting observer for bridge dispatch, registered via
 * `BridgePluginContext.registerDispatchHook`. The two members mirror the two
 * dispatch paths; a hook is consulted before every plugin invocation on the
 * host that registered it.
 */
export interface BridgeDispatchHook {
  /**
   * Async dispatch: runs after the call is admitted and before `invokeAsync`.
   * Throw (synchronously or from the returned Promise) to fail the call;
   * return a Promise that resolves later to delay it.
   */
  onDispatchAsync: (pluginId: string, action: string) => void | Promise<void>;
  /**
   * Sync-main-thread dispatch: runs before `invokeSync`. Throw to fail the
   * call. Must not return a Promise — the sync path cannot await one.
   */
  onDispatchSync: (pluginId: string, action: string) => void;
}

// Extends BridgePluginHookContext (not BridgePluginContext directly) so the
// cancellation members are declared exactly once (issue #87 minor-5). The
// member set is unchanged for every consumer.
export interface BridgeCallContext extends BridgePluginHookContext {
  action: string;
  timeoutMs: number;
}

/**
 * A bounded execution scope for one plugin hook. BridgeHost cancels the scope when the session
 * closes or the hook exceeds its watchdog, allowing teardown to continue with the next plugin.
 * During destruction/dispose hooks, invokeNativeSync can synchronously retire native resources
 * while the host is closing. This permission ends with the hook, including cancellation/timeout;
 * pass this context to cleanup instead of retaining an ordinary creation context.
 */
export interface BridgePluginHookContext extends BridgePluginContext {
  isCancelled: () => boolean;
  onCancel: (listener: () => void) => () => void;
}

export interface BridgeComponentTouchEvent {
  windowId: number;
  window: window.Window;
  touch: TouchEvent;
}

interface BridgePluginBase {
  /** Runs inside the originating ArkUI callback; never queue or await this hook. */
  onComponentTouch?: (event: BridgeComponentTouchEvent, context: BridgePluginContext) => void;
  /** Synchronously retire native borrows before Rust receives Ability destruction. No Promise. */
  onClosing?: (context: BridgePluginHookContext) => void;
  id: string;
  requires?: BridgeContextRequirement[];
}

export interface AsyncBridgePlugin extends BridgePluginBase {
  execution: "async";
  /**
   * Optional: session-scoped context injection, called by BridgeHost right after creation
   * (before onInstall). PluginBase implements it; interface-only plugins may omit it.
   */
  attachContext?: (context: BridgePluginContext) => void;
  onInstall?: (context: BridgePluginHookContext) => void | Promise<void>;
  onLifecycle?: (
    event: BridgeLifecycleEvent,
    context: BridgePluginHookContext,
  ) => void | Promise<void>;
  invokeAsync: (
    action: string,
    request: BridgeTypedValue,
    context: BridgeCallContext,
  ) => Promise<BridgeTypedValue>;
  onDispose?: (context: BridgePluginHookContext) => void | Promise<void>;
}

export interface MainThreadSyncBridgePlugin extends BridgePluginBase {
  execution: "sync-main-thread";
  /** See [`AsyncBridgePlugin.attachContext`]. */
  attachContext?: (context: BridgePluginContext) => void;
  onInstall?: (context: BridgePluginHookContext) => void;
  onLifecycle?: (event: BridgeLifecycleEvent, context: BridgePluginHookContext) => void;
  invokeSync: (
    action: string,
    request: BridgeTypedValue,
    context: BridgeCallContext,
  ) => BridgeTypedValue;
  onDispose?: (context: BridgePluginHookContext) => void;
}

export type BridgePlugin = AsyncBridgePlugin | MainThreadSyncBridgePlugin;

/**
 * Shared base for plugin implementations. Concrete plugins declare only their identity
 * (`id` / `requires`) and the invoke method; the execution mode and optional
 * lifecycle hooks come from the mode-specific bases below. The session-scoped context is
 * injected by `BridgeHost` through [`PluginBase.attachContext`] after creation, so plugin
 * constructors never need it.
 */
export abstract class PluginBase {
  /** Retires native borrows while the session's Rust callback is still attached. */
  onClosing(_context: BridgePluginHookContext): void {}
  abstract readonly id: string;
  abstract readonly requires: BridgeContextRequirement[];
  private context?: BridgePluginContext;

  onInstall(_context: BridgePluginHookContext): void | Promise<void> {}
  onLifecycle(
    _event: BridgeLifecycleEvent,
    _context: BridgePluginHookContext,
  ): void | Promise<void> {}
  onDispose(_context: BridgePluginHookContext): void | Promise<void> {}

  /**
   * Called once by `BridgeHost` right after creation, before `onInstall`. Subclasses that
   * need the context outside the lifecycle hooks can read it via [`PluginBase.getContext`].
   */
  attachContext(context: BridgePluginContext): void {
    if (this.context !== undefined) {
      throw new Error(
        `Bridge plugin '${this.id}' instance cannot be reused across Ability-session hosts`,
      );
    }
    this.context = context;
  }

  protected getContext(): BridgePluginContext {
    const context = this.context;
    if (context === undefined) {
      throw new Error(`Bridge plugin '${this.id}' was used before its context was attached`);
    }
    return context;
  }
}

/** Base class for asynchronous plugins. `execution` is fixed by the base; subclasses never
 * repeat the literal annotation (ArkTS rejects `as const`, so the base owns the annotation). */
export abstract class AsyncPluginBase extends PluginBase implements AsyncBridgePlugin {
  readonly execution: "async" = "async";

  abstract invokeAsync(
    action: string,
    request: BridgeTypedValue,
    context: BridgeCallContext,
  ): Promise<BridgeTypedValue>;
}

/** Base class for main-thread synchronous plugins. See [`AsyncPluginBase`]. */
export abstract class SyncPluginBase extends PluginBase implements MainThreadSyncBridgePlugin {
  readonly execution: "sync-main-thread" = "sync-main-thread";

  abstract invokeSync(
    action: string,
    request: BridgeTypedValue,
    context: BridgeCallContext,
  ): BridgeTypedValue;
}

/**
 * Registration entry for one plugin. Identity (`id` / `execution` / `requires`) lives only on
 * the plugin instance; the factory is a plain per-host instance creator. BridgeHost matches it
 * automatically against the declarations exported by each Rust registry.
 */
export interface BridgePluginFactory {
  /** Creates a fresh plugin instance for an automatically matched Ability-session host. */
  create: () => BridgePlugin;
}

/**
 * Lazy plugin registration entry. Identity fields are read from the created instance and matched
 * to Rust declarations, so application code never repeats a plugin ID or native module list.
 */
export class LazyPlugin implements BridgePluginFactory {
  private readonly createFn: () => BridgePlugin;

  constructor(create: () => BridgePlugin) {
    this.createFn = create;
  }

  create(): BridgePlugin {
    return this.createFn();
  }
}
