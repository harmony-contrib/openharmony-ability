import { WebHeader, window, AttributeUpdater } from "@kit.ArkUI";
import { BuilderNode, FrameNode } from "@ohos.arkui.node";
import { UIContext } from "@ohos.arkui.UIContext";
import webview from "@ohos.web.webview";
import { RectShape } from "@ohos.arkui.shape";
import { image } from "@kit.ImageKit";
import { buffer } from "@kit.ArkTS";
import { fileIo, fileUri } from "@kit.CoreFileKit";
import { hilog } from "@kit.PerformanceAnalysisKit";
import { BusinessError, deviceInfo, print } from "@kit.BasicServicesKit";
import { abilityAccessCtrl, common } from "@kit.AbilityKit";
import { unifiedDataChannel, uniformTypeDescriptor, uniformDataStruct } from "@kit.ArkData";
import { openNewWindowDialog } from "./NewWindowDialog";
import {
  NativeWebviewSettings,
  NativeWebviewData,
  nativeEvent,
  trackNativePageEnd,
  parseNativeSettings,
} from "./NativeEmbedding";
import {
  BridgeCallContext,
  BridgeTypedValue,
  BridgePluginContext,
  BridgePluginHookContext,
  BridgeSurfaceRegion,
  AsyncPluginBase,
  BridgeContextRequirement,
  BridgeLifecycleEvent,
  BridgeAcknowledgement,
  NATIVE_MODULE_STORAGE_KEY,
  Module,
  WindowManager,
  expectBridgeRequestType,
  notifyPrimaryWebviewController,
  notifyKeySynthesisController,
  KEY_SYNTHESIS_SHIM,
  setWebFocused,
} from "@ohos-rs/ability";

import {
  WebviewPointerEvents,
  WebviewPointerEvent,
  POINTER_EVENT_TYPE,
  parsePointerEvents,
} from "./WebviewPointerEvents";

import {
  WebviewInitializationScript,
  usesLegacyWebviewKeyboard,
  webviewKeyboardScripts,
} from "./WebviewKeyboardPolicy";

import {
  NATIVE_KEY_EVENT_TYPE,
  NATIVE_KEY_INIT_SCRIPT,
  NATIVE_KEY_PROXY_NAME,
  NativeKeyJsProxy,
  WebviewNativeKeyEventPayload,
  shouldForwardWebviewKeys,
} from "./WebviewKeyForwarding";

import {
  WebviewPendingHandlers,
  WebviewResolveDownloadPayload,
  WebviewResolveHttpAuthPayload,
  WebviewResolvePermissionPayload,
  WebviewResolveSslErrorPayload,
  parseResolveDownloadPayload,
  parseResolveHttpAuthPayload,
  parseResolvePermissionPayload,
  parseResolveSslErrorPayload,
} from "./WebviewPendingHandlers";

import {
  ASYNC_SCRIPT_RESPONSE_TYPE,
  WebviewAsyncEvaluator,
  WebviewAsyncScriptResponse,
} from "./WebviewAsyncEval";

const CREATE_REQUEST_TYPE = "ohos.webview.CreateRequest";
const NATIVE_CREATE_REQUEST_TYPE = "ohos.webview.NativeCreateRequest";
interface NativeCreatePayload {
  targetId: number;
  webview: WebviewCreatePayload;
  settings: NativeWebviewSettings;
}
class NativeNodeReadyPayload {
  readonly targetId: number;
  readonly content: FrameNode;
  constructor(targetId: number, content: FrameNode) {
    this.targetId = targetId;
    this.content = content;
  }
}
class NativeNodeRetiringPayload {
  readonly targetId: number;
  constructor(targetId: number) {
    this.targetId = targetId;
  }
}
const CREATE_RESPONSE_TYPE = "ohos.webview.CreateResponse";
const CONTROLLER_REQUEST_TYPE = "ohos.webview.ControllerRequest";
const ACKNOWLEDGEMENT_TYPE = "ohos.webview.Acknowledgement";
const SCRIPT_REQUEST_TYPE = "ohos.webview.ScriptRequest";
const SCRIPT_RESPONSE_TYPE = "ohos.webview.ScriptResponse";
const STRING_RESPONSE_TYPE = "ohos.webview.StringResponse";
const BOOLEAN_RESPONSE_TYPE = "ohos.webview.BooleanResponse";
const NAVIGATION_REQUEST_TYPE = "ohos.webview.NavigationRequest";
const NAVIGATION_RESPONSE_TYPE = "ohos.webview.NavigationResponse";
const DOWNLOAD_START_REQUEST_TYPE = "ohos.webview.DownloadStartRequest";
const DOWNLOAD_START_RESPONSE_TYPE = "ohos.webview.DownloadStartResponse";
const DOWNLOAD_END_EVENT_TYPE = "ohos.webview.DownloadEndEvent";
const TITLE_CHANGE_EVENT_TYPE = "ohos.webview.TitleChangeEvent";
const SCALE_CHANGE_EVENT_TYPE = "ohos.webview.ScaleChangeEvent";
const FULLSCREEN_CHANGE_EVENT_TYPE = "ohos.webview.FullScreenChangeEvent";
const ENGINE_LIFECYCLE_EVENT_TYPE = "ohos.webview.EngineLifecycleEvent";
const ENGINE_LIFECYCLE_RESPONSE_TYPE = "ohos.webview.EngineLifecycleResponse";
const CONTROLLER_EVENT_TYPE = "ohos.webview.ControllerEvent";
const EVENT_ACKNOWLEDGEMENT_TYPE = "ohos.webview.EventAcknowledgement";
const PRINT_REQUEST_TYPE = "ohos.webview.PrintRequest";
const PRINT_RESPONSE_TYPE = "ohos.webview.PrintResponse";
const PRINT_STATE_EVENT_TYPE = "ohos.webview.PrintStateEvent";

const PRINT_LOG_DOMAIN = 0x9801;
const PRINT_LOG_TAG = "WebviewPrint";
const SNAPSHOT_REQUEST_TYPE = "ohos.webview.SnapshotRequest";
const SNAPSHOT_RESPONSE_TYPE = "ohos.webview.SnapshotResponse";
const CAPTURE_RESPONSE_TYPE = "ohos.webview.CaptureResponse";
const PICK_COLOR_RESPONSE_TYPE = "ohos.webview.PickColorResponse";
const USER_AGENT_REQUEST_TYPE = "ohos.webview.UserAgentRequest";
const DRAG_EVENT_TYPE = "ohos.webview.DragEvent";
const DROP_EVENT_TYPE = "ohos.webview.DropEvent";
const NEW_WINDOW_REQUEST_TYPE = "ohos.webview.NewWindowRequest";
const NEW_WINDOW_RESPONSE_TYPE = "ohos.webview.NewWindowResponse";

const PAGE_EVENT_TYPE = "ohos.webview.PageEvent";
const HTTPS_INTERCEPT_REQUEST_TYPE = "ohos.webview.HttpsInterceptRequest";
const HTTPS_INTERCEPT_RESPONSE_TYPE = "ohos.webview.HttpsInterceptResponse";
const REGISTER_HTTPS_INTERCEPT_REQUEST_TYPE = "ohos.webview.RegisterHttpsInterceptRequest";
const SET_COOKIE_REQUEST_TYPE = "ohos.webview.SetCookieRequest";
const STATE_RESPONSE_TYPE = "ohos.webview.StateResponse";
const RESTORE_STATE_REQUEST_TYPE = "ohos.webview.RestoreStateRequest";
const AUDIO_MUTED_REQUEST_TYPE = "ohos.webview.AudioMutedRequest";
const LOAD_ERROR_EVENT_TYPE = "ohos.webview.LoadErrorEvent";
const AUDIO_STATE_EVENT_TYPE = "ohos.webview.AudioStateEvent";
const RENDER_EXITED_EVENT_TYPE = "ohos.webview.RenderExitedEvent";
const PERMISSION_REQUEST_EVENT_TYPE = "ohos.webview.PermissionRequestEvent";
const HTTP_AUTH_REQUEST_EVENT_TYPE = "ohos.webview.HttpAuthRequestEvent";
const SSL_ERROR_EVENT_TYPE = "ohos.webview.SslErrorEvent";

/** Shape of the Web component onInterceptRequest callback event. */
interface WebInterceptRequestEvent {
  request: WebResourceRequest;
}

interface WebviewSetCookieRequest {
  id: string;
  url: string;
  value: string;
  incognito?: boolean | null;
}

interface WebviewDefaultStorePayload {
  incognito?: boolean | null;
}

/** Shape of the Web component onFullScreenEnter callback event. Only the exit
 *  handler is consumed (videoWidth/videoHeight ignored); declared locally to
 *  preserve the API-12 package baseline (WebInterceptRequestEvent precedent). */
interface WebFullScreenEnterEvent {
  handler?: FullScreenExitHandler | null;
}

/** Optional static ArkWeb API resolved dynamically to preserve the API-12 package baseline. */
interface WebviewDebuggingApi {
  setWebDebuggingAccess?: (enabled: boolean) => void;
}

function setWebDebuggingAccessIfAvailable(enabled: boolean): void {
  const debuggingApi = webview.WebviewController as ESObject as WebviewDebuggingApi;
  if (typeof debuggingApi.setWebDebuggingAccess !== "function") {
    console.warn("WebView debugging is unavailable on this ArkWeb API level");
    return;
  }
  debuggingApi.setWebDebuggingAccess(enabled);
}

function enableWebDebuggingIfAvailable(): void {
  setWebDebuggingAccessIfAvailable(true);
}

interface WebviewRegion {
  x: number;
  y: number;
  width: number;
  height: number;
}
interface WebviewViewportRequest {
  id: string;
  frame: WebviewRegion;
  clip: WebviewRegion;
  inputRegions: WebviewRegion[];
}
function validWebviewRegion(r: WebviewRegion): boolean {
  return (
    r !== undefined &&
    r !== null &&
    Number.isFinite(r.x) &&
    Number.isFinite(r.y) &&
    Number.isFinite(r.width) &&
    Number.isFinite(r.height) &&
    r.width >= 0 &&
    r.height >= 0 &&
    r.width <= 16384 &&
    r.height <= 16384
  );
}
function viewportRegions(data: ManagedWebview): Rectangle[] {
  if (data.viewport === undefined) {
    return [{ x: 0, y: 0, width: "100%", height: "100%" }];
  }
  if (data.viewport.inputRegions.length === 0) {
    return [{ x: 0, y: 0, width: 0, height: 0 }];
  }
  return data.viewport.inputRegions.map(
    (r: WebviewRegion): Rectangle => ({ x: r.x, y: r.y, width: r.width, height: r.height }),
  );
}
/**
 * Per-component "unspecified" marker for the set-bounds wire contract
 * (cross-repo, tauri-runtime-wry cfg(target_env = "ohos")). Only the two
 * partial-bounds arms send sentinels: SetSize sends i32::MIN for the whole
 * position pair and SetPosition sends it for the whole size pair, so each
 * call touches only the component it owns. A component equal to this value
 * keeps the webview's current ArkTS-side geometry instead of being applied.
 * The auto-resize re-application arm (window Resized) never sends sentinels:
 * an armed webview (one with runtime bounds rates) gets all four components
 * re-applied with real geometry, and a natural-layout webview gets no update
 * at all.
 *
 * Auto-resize re-arming is Rust-side (issue Eulogizethesun/tauri#244): a
 * disable parks the runtime rates and a later enable restores them (or
 * re-derives them from the wry bounds cache for fully-explicit geometry), so
 * an explicit-bounds webview follows window resizes again after
 * disable-then-enable. The ArkTS side stays render-truth only: it applies the
 * last explicit set_bounds and lets natural-layout webviews track their
 * container -- it performs no rate re-derivation of its own.
 *
 * The value is i32::MIN (-2147483648), NOT -1: multi-screen setups
 * legitimately produce -1 window coordinates, which would collide with a -1
 * sentinel and silently drop real geometry. Where the Rust side has no real
 * geometry for a component it may instead send its 200x200 default placeholder
 * (wry's bounds-cache default for a natural-layout webview, never 0x0); only
 * i32::MIN marks "leave the current value untouched".
 *
 * The sentinel is guarded by three mechanisms (PR#55 review gate F12),
 * because no host UT can observe the ArkTS-only wire. Honest grading of what
 * each mechanism actually covers:
 * (1) host-stubs/generate.ps1 drift-checks this constant against
 *     host-stubs/sentinel_constants.txt and fails on drift - this pins the
 *     ArkTS literal itself (the only pin that reads the production
 *     constant).
 * (2) the device e2e case-b +-2px set-bounds readback: the SIZE pair pins
 *     real rendered geometry (the probe measures the rendered webview), so
 *     a wrong sentinel size applied as real geometry fails that assertion.
 *     The POSITION pair does NOT pin ArkTS rendering: the e2e reads wry
 *     bounds(), which returns the Rust bounds cache (ohos bounds() ->
 *     *bounds_cache) rather than the rendered frame - if a wrong sentinel
 *     position were applied by ArkTS as real geometry, the position
 *     assertion would still read the correct cached value and pass.
 * (3) the wry-side UT pins that sentinel components never enter the Rust
 *     bounds cache using a LOCAL i32::MIN literal - it pins the
 *     merge_bounds_into_cache formula, not this production constant.
 * The position pair is un-pinnable today: the webview exposes no rendered
 * position read-back on OHOS (only the size is measurable by the e2e
 * probe), so nothing downstream can observe the ArkTS-rendered position.
 */
const WEBVIEW_BOUNDS_SENTINEL: number = -2147483648;

interface WebviewStyle {
  x?: number | string | null;
  y?: number | string | null;
  /** Optional width override; defaults to the full container. Numbers are vp, strings are ArkUI lengths. */
  width?: number | string | null;
  /** Optional height override; defaults to the full container. Numbers are vp, strings are ArkUI lengths. */
  height?: number | string | null;
  visible?: boolean | null;
  backgroundColor?: string | null;
  /** Blur radius for vibrancy/frosted glass effect. Applied via backdropBlur on the Web component. */
  blurRadius?: number | null;
  /**
   * #188: run the Web component in incognito mode (`WebOptions.incognitoMode`,
   * local SDK web.d.ts:4639 -- the options member, @since 11/18; there is no
   * `.incognitoMode()` attribute method). Absent/false keeps the default
   * non-incognito behavior byte-identical to the previous wire. Also feeds the
   * WebCookieManager fetch/config call sites (per-store selection).
   */
  incognito?: boolean | null;
}

interface NativeControllerEvent {
  id: string;
  targetId: number;
  nativeTag: string;
}

interface WebviewEventOptions {
  navigationIntercept?: boolean | null;
  downloadStart?: boolean | null;
  downloadEnd?: boolean | null;
  titleChange?: boolean | null;
  scaleChange?: boolean | null;
  dragDrop?: boolean | null;
  newWindow?: boolean | null;
  pageBegin?: boolean | null;
  pageEnd?: boolean | null;
  loadError?: boolean | null;
  keyEvent?: boolean | null;
  audioState?: boolean | null;
  windowExit?: boolean | null;
  renderExited?: boolean | null;
  permissionRequest?: boolean | null;
  httpAuthRequest?: boolean | null;
  sslError?: boolean | null;
  fullScreenChange?: boolean | null;
}

interface WebviewCreatePayload {
  id: string;
  /**
   * Optional opaque container handle issued by the built-in ohos.node plugin. When provided the
   * WebView FrameNode is appended under that container instead of this module's component root,
   * so an RS-layer node tree can adopt WebViews as children.
   */
  parentHandle?: number | null;
  /** OHOS window ID for sub-window mounting. When set, the WebView mounts into
   *  the specified window's component root instead of this module's root. */
  windowId?: number | null;
  url?: string | null;
  html?: string | null;
  style?: WebviewStyle | null;
  javascriptEnabled?: boolean | null;
  domStorageAccess?: boolean | null;
  devtools?: boolean | null;
  userAgent?: string | null;
  autoplay?: boolean | null;
  initializationScripts?: WebviewInitializationScript[] | null;
  headers?: Record<string, string> | null;
  transparent?: boolean | null;
  /** Enable ArkWeb native clipboard (Ctrl+C/V/X/A/Z/Y). Defaults to true. */
  clipboard?: boolean | null;
  /** Zoom-hotkey policy (Ctrl+/-/0), keyboard ONLY. The only Rust caller (wry's
   *  `zoom_hotkeys_enabled` attribute) always sends an explicit value,
   *  defaulting to FALSE — the ArkTS accelerator matcher then consumes the
   *  shortcuts, suppressing the engine zoom. `true` makes the matcher stop
   *  consuming: Ctrl+=/- page zoom is ArkWeb-ENGINE-native (M27-08 device
   *  probe; on by default), so unblocked keys zoom the engine directly; Ctrl+0
   *  has no native engine binding and reaches the page as a plain key event.
   *  Keyboard-only flag: `zoomAccess` is pinned `true` at webview build
   *  (8e32424d, the 1125 M36-36/42/45 regression fix) and is unrelated;
   *  pinch/Ctrl+wheel zoom are not controlled by this flag. The absent-field
   *  (map-miss) default lives in the matcher-side flag store
   *  (accelerator_matcher's per-window map; no package-level re-export). */
  zoomHotkeys?: boolean | null;
  /** Use a transparent Stack overlay to receive drag events. Defaults to false. */
  dragDropOverlay?: boolean | null;
  /** Mounts the WebView into the underlay layer behind the native XComponent surface. */
  underlay?: boolean | null;
  /** https-scheme protocols to intercept at create time (seeds httpsInterceptProtocols
   *  before first loadUrl, fixing the create-vs-register race that left the set empty).
   *  Wire payload uses an array (napi object); ManagedWebview stores it as a Set. */
  httpsInterceptProtocolList?: string[] | null;
  incognito?: boolean | null;
  nativeKeyboard?: boolean | null;
  eventOptions?: WebviewEventOptions | null;
}

interface ControllerPayload {
  id: string;
  visible?: boolean | null;
  color?: string | null;
  url?: string | null;
  html?: string | null;
  headers?: Record<string, string> | null;
  zoom?: number | null;
  x?: number | null;
  y?: number | null;
  width?: number | null;
  height?: number | null;
}

interface ScriptPayload {
  id: string;
  script: string;
  timeoutMs?: number | null;
}

interface ManagedWebview extends WebviewCreatePayload, NativeWebviewData {
  pointerEvents: WebviewPointerEvents;
  nativeKeyboard: boolean;
  forwardKeys: boolean;
  incognito: boolean;
  allowedFileUrl: string | null;
  keyProxyRegistered: boolean;
  keyProxy?: NativeKeyJsProxy;
  pending: WebviewPendingHandlers;
  asyncEvaluator: WebviewAsyncEvaluator;
  viewport?: WebviewViewportRequest;
  getHostWindow: () => window.Window;
  nativeNotify: (phase: string, message?: string, code?: number) => void;
  nativePageFinished: () => void;
  controller: WebviewController;
  /** Process-unique ArkWeb controller tag; distinct from the module-local public ID. */
  nativeTag: string;
  style: WebviewStyle;
  eventOptions: WebviewEventOptions;
  didInitialLoad: boolean;
  beginControllerAttach: () => boolean;
  notifyNativeControllerAttached: () => void;
  markControllerReady: () => void;
  failControllerAttach: (reason: string) => void;
  onNavigationRequest: (url: string) => boolean;
  onCloseWindow?: () => void;
  onTitleChange: (title: string) => void;
  /** Page-zoom notification (ArkWeb `onScaleChange`): every real zoom change
   *  fires it — programmatic `zoom()`, pinch, engine-native Ctrl+=/- (when
   *  the zoom-hotkeys policy lets the keys through), and Ctrl+mouse-wheel
   *  (a default ArkWeb zoom source; whether the wheel path fires this event
   *  on the reference device is unverified). */
  onScaleChange: (oldScale: number, newScale: number) => void;
  onDownloadStart: (
    url: string,
    tempPath: string | null,
    suggestedName: string | undefined,
    downloadId: string | undefined,
  ) => WebviewDownloadStartResponse;
  onDownloadEnd: (url: string, tempPath: string | null, success: boolean) => void;
  onDragEnter: (x: number, y: number) => void;
  onDragMove: (x: number, y: number) => void;
  onDrop: (x: number, y: number, paths: string[]) => void;
  onDragLeave: (x: number, y: number) => void;
  onPageBegin: (url: string) => void;
  onPageEnd: (url: string) => void;
  onLoadError?: (url: string, code: number, description: string) => void;
  onAudioStateChanged?: (playing: boolean) => void;
  onWindowExit?: () => void;
  onRenderExited?: (reasonCode: number) => void;
  onPermissionRequest?: (request: PermissionRequest) => void;
  onHttpAuthRequest?: (host: string, realm: string, handler: HttpAuthHandler) => boolean;
  onSslError?: (event: SslErrorEvent) => void;
  /** Element-fullscreen notification (ArkWeb `onFullScreenEnter`/`onFullScreenExit`):
   *  the page requested `requestFullscreen()` (courseware play, video, ...).
   *  Reports entering=true/false so the runtime can drive window fullscreen
   *  (Windows ContainsFullScreenElementChanged parity). */
  onFullScreenChange: (entering: boolean) => void;
  /** Diagnostic storage for ArkWeb's `onFullScreenEnter` exit handler.
   *  Written on `onFullScreenEnter`, cleared on `onFullScreenExit`, and read
   *  only by the "web fullscreen enter: ... handler=yes/no" info log (the
   *  device-side anchor for verifying element-fullscreen capture). No
   *  controller action calls `exitFullScreen()` yet — this plugin has no
   *  host-initiated element-fullscreen exit channel; if one is added later,
   *  this stored handler is what it would invoke (ArkWeb stays in fullscreen
   *  mode otherwise and stops firing the callbacks). */
  fullScreenExitHandler?: FullScreenExitHandler | null;
  onNewWindow: (targetUrl: string, isAlert: boolean, isUserTrigger: boolean) => boolean;
  /**
   * In-page popup shown by the `.onWindowNew` Allow branch. ArkWeb's own popup is
   * cancelled (`setWebController(null)`) to avoid deadlocking the UI thread on an
   * unhosted controller (#85); this dialog's `Web` loads the target URL directly
   * (NewWindowDialog builder `src=params.url`), giving the OHOS equivalent of
   * "open in a new in-page window" (Allow). Defined in `create()` where
   * `this.pluginContext.getUIContext()` is in scope (the `@Builder` hosting the
   * `onWindowNew` closure is a free function with no `this`).
   */
  onShowNewWindow?: (controller: webview.WebviewController, url: string) => void;
  /** How this WebView was mounted: a parent-handle container or the component root. */
  mountParentHandle: number | null;
  /** True when mounted in the underlay root (behind the native XComponent surface). */
  mountedUnderlay: boolean;
  /** True when positioned via an outer modifiable FrameNode container (component-root mounts). */
  containerPositioned: boolean;
  /** True once appended to pluginContext's root or underlay child map. */
  mountedInPluginContext: boolean;
  /** Latest explicit numeric bounds from setBounds, used for underlay hit exclusions when viewport is unset. */
  underlayBounds?: WebviewRegion;
  /** Host-internal cleanup key; WebView IDs remain opaque business identifiers. */
  mountKey: string;
  /**
   * Live set of custom-protocol names registered for https interception. Populated by the
   * `register-https-intercept` action. `onInterceptRequest` checks this set before dispatching
   * through the bridge, so unregistered protocols fall through to ArkWeb's default network stack.
   */
  httpsInterceptProtocols: Set<string>;
  /**
   * Synchronous https intercept handler. Receives the full request URL plus the
   * intercepted request's method and headers (#186, parallel same-order arrays --
   * both optional so callers without the capture stay compatible), dispatches
   * through the `https-intercept` bridge event, and constructs a
   * `WebResourceResponse` (or returns null to let ArkWeb continue with its
   * default network stack).
   */
  onHttpsInterceptRequest: (
    url: string,
    method?: string,
    headerNames?: string[],
    headerValues?: string[],
  ) => WebResourceResponse | null;
  /** Trailing debounce timer for onAreaChange 鈫?resize dispatch. Prevents flooding
   *  ArkWeb with rapid JS dispatches during drag-resize. */
  resizeDebounceTimer: number;
  /**
   * Frozen at create (decision D2): true when the create request carried no
   * explicit style.width AND no style.height -- the webview follows its parent
   * container (100% natural layout) until a runtime set_bounds carries an
   * explicit width/height and flips it to explicit sizing. Diagnostic anchor
   * only: setBounds applies whatever components the request carries
   * (WEBVIEW_BOUNDS_SENTINEL components keep the current geometry, so a
   * sentinel width/height leaves natural layout intact).
   */
  naturalLayout: boolean;
  /** Runtime geometry refresher bound to the outer Stack wrapper (D1). */
  geometryModifier: WebviewGeometryModifier;
}

interface ControllerWaiter {
  resolve: () => void;
  reject: (reason: Error) => void;
}

function webviewComponentId(data: ManagedWebview): string {
  return `__ability_webview_${data.id}`;
}

/**
 * Runtime geometry refresher for a webview's outer Stack wrapper
 * (openspec ohos-webview-sizing, decision D1).
 *
 * BuilderNode.update re-runs the builder but does not refresh chained component
 * attributes (ohos-constraints section4.1 -- the vibrancy backdropBlur counterexample),
 * so the set-bounds bridge action drives the wrapper geometry through this
 * AttributeUpdater: `attribute?.position/width/height` writes go straight to the
 * native attribute instead of waiting for a builder re-run. `initializeModifier`
 * stays empty on purpose -- the build-time chained attributes (style-driven,
 * see BuildWebview) must keep their values (p1-window-vibrancy BlurModifier
 * precedent).
 */
class WebviewGeometryModifier extends AttributeUpdater<CommonAttribute> {
  initializeModifier(_instance: CommonAttribute): void {}

  /**
   * Applies a geometry (position + size) to the mounted Stack wrapper.
   * Values arrive from the set-bounds bridge action as vp numbers -- the unit
   * contract is vp end to end (wry bounds() unit doc, which carries its own
   * DPI!=1 caveat: physical px equal vp only at density 1, and device-measured
   * window scale factors can differ -- ohos-webview-sizing green calibration 2).
   * Per-component skip (WEBVIEW_BOUNDS_SENTINEL contract): a null width/height
   * leaves that attribute untouched (a natural-layout webview keeps "100%"
   * instead of being forced to an invented px size); x/y are either both null
   * (position untouched) or both concrete numbers with a skipped axis resolved
   * to its current value by the caller. No-op until the modifier is attached
   * to a built component (the `attribute` proxy appears on attach); the style
   * fields the builder reads are written alongside by the caller, so a later
   * builder re-run converges to the same geometry.
   */
  applyGeometry(
    x: number | null,
    y: number | null,
    width: number | string | null,
    height: number | string | null,
  ): void {
    const attribute = this.attribute;
    if (!attribute) {
      return;
    }
    if (x !== null || y !== null) {
      // position() takes both axes at once; a skipped axis arrives pre-resolved
      // to its current value (style.x ?? 0, the build-time default).
      attribute.position({ x: x ?? 0, y: y ?? 0 });
    }
    if (width !== null) {
      attribute.width(width);
    }
    if (height !== null) {
      attribute.height(height);
    }
  }
}

class WebviewEntry {
  readonly data: ManagedWebview;
  readonly node: BuilderNode<[ManagedWebview]>;
  readonly uiContext: UIContext;
  containerNode: FrameNode | null = null;
  private attaching = false;
  private attached = false;
  private controllerFailure: Error | null = null;
  private nativeReady: boolean;
  private controllerObserved = false;
  private readonly controllerWaiters: ControllerWaiter[] = [];

  constructor(data: ManagedWebview, node: BuilderNode<[ManagedWebview]>, uiContext: UIContext) {
    this.data = data;
    this.node = node;
    this.uiContext = uiContext;
    this.nativeReady = data.nativeTarget === null;
  }

  beginControllerAttach(): boolean {
    this.controllerObserved = true;
    if (!this.nativeReady || this.attaching || this.attached || this.controllerFailure !== null) {
      return false;
    }
    this.attaching = true;
    return true;
  }

  markNativeReady(): void {
    this.nativeReady = true;
    if (this.controllerObserved) {
      handleControllerAttached(this.data);
    }
  }

  markControllerReady(): void {
    if (this.attached || this.controllerFailure !== null) {
      return;
    }
    this.attached = true;
    const waiters = this.controllerWaiters.splice(0, this.controllerWaiters.length);
    for (const waiter of waiters) {
      waiter.resolve();
    }
  }

  async waitForController(onCancel: (listener: () => void) => () => void): Promise<void> {
    if (this.attached) {
      return;
    }
    if (this.controllerFailure !== null) {
      throw this.controllerFailure;
    }
    await new Promise<void>((resolve, reject) => {
      let settled = false;
      let unsubscribe: () => void = (): void => {};
      const waiter: ControllerWaiter = {
        resolve: (): void => {
          if (settled) {
            return;
          }
          settled = true;
          unsubscribe();
          resolve();
        },
        reject: (reason: Error): void => {
          if (settled) {
            return;
          }
          settled = true;
          unsubscribe();
          reject(reason);
        },
      };
      this.controllerWaiters.push(waiter);
      // The waiter is registered before subscription because an already-cancelled bridge call
      // invokes its listener synchronously.
      unsubscribe = onCancel((): void => {
        this.removeControllerWaiter(waiter);
        waiter.reject(new Error(`WebView '${this.data.id}' controller wait was cancelled`));
      });
    });
  }

  failController(reason: string): void {
    if (this.attached || this.controllerFailure !== null) {
      return;
    }
    const error = new Error(reason);
    this.controllerFailure = error;
    const waiters = this.controllerWaiters.splice(0, this.controllerWaiters.length);
    for (const waiter of waiters) {
      waiter.reject(error);
    }
  }

  private removeControllerWaiter(waiter: ControllerWaiter): void {
    const index = this.controllerWaiters.indexOf(waiter);
    if (index >= 0) {
      this.controllerWaiters.splice(index, 1);
    }
  }
}

class WebviewCreatedResponse {
  readonly id: string;

  constructor(id: string) {
    this.id = id;
  }
}

class WebviewAcceptedResponse {
  readonly accepted: boolean;

  constructor(accepted: boolean) {
    this.accepted = accepted;
  }
}

class WebviewScriptResponse {
  // Optional: absent when the script produced no return value. The NAPI
  // bridge cannot decode a JS `null` into Rust `Option<String>` (treated
  // as `String` 鈫?conversion error), so the field must be left unset
  // rather than set to null.
  readonly result?: string;

  constructor(result: string | null) {
    if (result !== null && result !== undefined) {
      this.result = result;
    }
  }
}

interface WebviewCookie {
  name: string;
  value: string;
  domain: string;
  path: string;
  secure: boolean;
  httpOnly: boolean;
  sameSite: string;
  expires?: number;
}
class WebviewCookiesResponse {
  readonly cookies: WebviewCookie[];
  constructor(cookies: WebviewCookie[]) {
    this.cookies = cookies;
  }
}

class WebviewStringResponse {
  // Optional: absent when there is nothing to report (same NAPI `null`
  // constraint as `WebviewScriptResponse.result`).
  readonly value?: string;

  constructor(value: string | null) {
    if (value !== null && value !== undefined) {
      this.value = value;
    }
  }
}

class WebviewBooleanResponse {
  readonly value: boolean;

  constructor(value: boolean) {
    this.value = value;
  }
}

class WebviewNavigationRequest {
  readonly id: string;
  readonly nativeTag: string;
  readonly url: string;

  constructor(id: string, nativeTag: string, url: string) {
    this.id = id;
    this.nativeTag = nativeTag;
    this.url = url;
  }
}

interface WebviewNavigationResponse {
  intercept: boolean;
}

class WebviewDownloadStartRequest {
  readonly id: string;
  readonly nativeTag: string;
  readonly url: string;
  // Optional: absent when ArkWeb reported no destination. Same NAPI `null`
  // constraint as `WebviewPrintStateEvent.error` 鈥?the field must be left
  // unset rather than set to null.
  readonly tempPath?: string;
  readonly suggestedName?: string;
  readonly downloadId?: string;

  constructor(
    id: string,
    nativeTag: string,
    url: string,
    tempPath: string | null,
    suggestedName?: string,
    downloadId?: string,
  ) {
    this.id = id;
    this.nativeTag = nativeTag;
    this.url = url;
    if (suggestedName !== undefined) {
      this.suggestedName = suggestedName;
    }
    if (downloadId !== undefined) {
      this.downloadId = downloadId;
    }
    if (tempPath !== null && tempPath !== undefined) {
      this.tempPath = tempPath;
    }
    }
  }
}

interface WebviewDownloadStartResponse {
  allow: boolean;
  // Optional: the Rust side's `Option<String>` encodes `None` as an absent
  // property (the NAPI bridge cannot round-trip an explicit JS `null`), so
  // the field arrives as `undefined` when no replacement destination is
  // set.
  tempPath?: string;
  deferStart?: boolean | null;
}

class WebviewDownloadEndEvent {
  readonly id: string;
  readonly nativeTag: string;
  readonly url: string;
  // Optional: absent when the download failed before a destination was
  // settled (same NAPI `null` constraint as
  // `WebviewPrintStateEvent.error`).
  readonly tempPath?: string;
  readonly success: boolean;

  constructor(
    id: string,
    nativeTag: string,
    url: string,
    tempPath: string | null,
    success: boolean,
  ) {
    this.id = id;
    this.nativeTag = nativeTag;
    this.url = url;
    if (tempPath !== null && tempPath !== undefined) {
      this.tempPath = tempPath;
    }
    this.success = success;
  }
}

class WebviewPrintStateEvent {
  readonly id: string;
  readonly state: string;
  // Optional: absent when there is no error. The NAPI bridge cannot decode a
  // JS `null` into Rust `Option<String>` (treated as `String` 鈫?conversion
  // error), so the field must be left unset rather than set to null.
  readonly error?: string;

  constructor(id: string, state: string, error?: string) {
    this.id = id;
    this.state = state;
    if (error !== undefined && error !== null) {
      this.error = error;
    }
  }
}

class WebviewTitleChangeEvent {
  readonly id: string;
  readonly nativeTag: string;
  readonly title: string;

  constructor(id: string, nativeTag: string, title: string) {
    this.id = id;
    this.nativeTag = nativeTag;
    this.title = title;
  }
}

class WebviewScaleChangeEvent {
  readonly id: string;
  readonly nativeTag: string;
  readonly oldScale: number;
  readonly newScale: number;

  constructor(id: string, nativeTag: string, oldScale: number, newScale: number) {
    this.id = id;
    this.nativeTag = nativeTag;
    this.oldScale = oldScale;
    this.newScale = newScale;
  }
}

class WebviewFullScreenChangeEvent {
  readonly id: string;
  readonly nativeTag: string;
  readonly entering: boolean;

  constructor(id: string, nativeTag: string, entering: boolean) {
    this.id = id;
    this.nativeTag = nativeTag;
    this.entering = entering;
  }
}

class WebviewEngineLifecycleEvent {
  readonly phase: string;
  readonly schemes: WebviewSchemeDeclaration[];

  constructor(phase: string, schemes: WebviewSchemeDeclaration[]) {
    this.phase = phase;
    this.schemes = schemes;
  }
}

class WebviewControllerEvent {
  readonly id: string;
  readonly nativeTag: string;

  constructor(id: string, nativeTag: string) {
    this.id = id;
    this.nativeTag = nativeTag;
  }
}

class WebviewDragEventPayload {
  readonly id: string;
  readonly nativeTag: string;
  readonly x: number;
  readonly y: number;

  constructor(id: string, nativeTag: string, x: number, y: number) {
    this.id = id;
    this.nativeTag = nativeTag;
    this.x = x;
    this.y = y;
  }
}

class WebviewDropEventPayload {
  readonly id: string;
  readonly nativeTag: string;
  readonly x: number;
  readonly y: number;
  readonly paths: string[];

  constructor(id: string, nativeTag: string, x: number, y: number, paths: string[]) {
    this.id = id;
    this.nativeTag = nativeTag;
    this.x = x;
    this.y = y;
    this.paths = paths;
  }
}

class WebviewNewWindowRequestPayload {
  readonly id: string;
  readonly nativeTag: string;
  readonly targetUrl: string;
  readonly isAlert: boolean;
  readonly isUserTrigger: boolean;

  constructor(
    id: string,
    nativeTag: string,
    targetUrl: string,
    isAlert: boolean,
    isUserTrigger: boolean,
  ) {
    this.id = id;
    this.nativeTag = nativeTag;
    this.targetUrl = targetUrl;
    this.isAlert = isAlert;
    this.isUserTrigger = isUserTrigger;
  }
}

interface WebviewNewWindowResponse {
  allow: boolean;
}

class WebviewPageEventPayload {
  readonly id: string;
  readonly nativeTag: string;
  readonly url: string;

  constructor(id: string, nativeTag: string, url: string) {
    this.id = id;
    this.nativeTag = nativeTag;
    this.url = url;
  }
}

class WebviewHttpsInterceptRequestPayload {
  readonly id: string;
  readonly nativeTag: string;
  readonly url: string;
  // #186: the intercepted request's method + headers, captured by the
  // onInterceptRequest handler (WebResourceRequest.getRequestMethod() /
  // getRequestHeader()). Header names and values travel as PARALLEL same-
  // order arrays -- the NAPI wire has no nested-map form (the Rust side
  // re-zips them; older Rust plugins that don't know the fields ignore
  // them, and absent fields keep the GET/no-headers default shape).
  readonly method?: string;
  readonly headerNames?: string[];
  readonly headerValues?: string[];

  constructor(
    id: string,
    nativeTag: string,
    url: string,
    method?: string,
    headerNames?: string[],
    headerValues?: string[],
  ) {
    this.id = id;
    this.nativeTag = nativeTag;
    this.url = url;
    this.method = method;
    this.headerNames = headerNames;
    this.headerValues = headerValues;
  }
}

interface WebviewHttpsInterceptResponse {
  handled: boolean;
  status: number;
  mimeType: string;
  body: Uint8Array;
  // #186 (fix-variant M1): response headers the Rust protocol handler attached,
  // parallel same-order arrays (request-side precedent). Absent in payloads from
  // older native modules -- the build site skips setResponseHeader then, which
  // keeps the pre-M1 behavior byte-identical.
  headerNames?: string[];
  headerValues?: string[];
}

interface WebviewRegisterHttpsInterceptPayload {
  id: string;
  protocols: string[];
}

interface WebviewPdfConfig {
  width?: number;
  height?: number;
  marginTop?: number;
  marginBottom?: number;
  marginLeft?: number;
  marginRight?: number;
  scale?: number;
  shouldPrintBackground?: boolean;
}

interface WebviewPrintRequest {
  id: string;
  path: string;
  pdfConfig?: WebviewPdfConfig | null;
}

class WebviewPrintResponse {
  readonly success: boolean;

  constructor(success: boolean) {
    this.success = success;
  }
}

interface WebviewSnapshotRequest {
  id: string;
}

class WebviewSnapshotResponse {
  readonly success: boolean;
  readonly width: number;
  readonly height: number;
  readonly rgbaLen: number;

  constructor(success: boolean, width: number, height: number, rgbaLen: number) {
    this.success = success;
    this.width = width;
    this.height = height;
    this.rgbaLen = rgbaLen;
  }
}

class WebviewCaptureResponse {
  readonly pngBase64: string;
  readonly width: number;
  readonly height: number;

  constructor(pngBase64: string, width: number, height: number) {
    this.pngBase64 = pngBase64;
    this.width = width;
    this.height = height;
  }
}

class WebviewPickColorResponse {
  readonly r: number;
  readonly g: number;
  readonly b: number;
  readonly a: number;

  constructor(r: number, g: number, b: number, a: number) {
    this.r = r;
    this.g = g;
    this.b = b;
    this.a = a;
  }
}

interface DocumentOptionsRequest {
  id: string;
  javascriptEnabled?: boolean | null;
  initializationScripts?: WebviewInitializationScript[] | null;
}

interface WebviewUserAgentRequest {
  id: string;
  userAgent: string;
}

class WebviewStateResponse {
  readonly stateBase64?: string;

  constructor(stateBase64?: string) {
    if (stateBase64 !== undefined) {
      this.stateBase64 = stateBase64;
    }
  }
}

interface WebviewRestoreStatePayload {
  id: string;
  stateBase64: string;
}

interface WebviewAudioMutedPayload {
  id: string;
  muted: boolean;
}

class WebviewLoadErrorEventPayload {
  readonly id: string;
  readonly nativeTag: string;
  readonly url: string;
  readonly code: number;
  readonly description: string;

  constructor(id: string, nativeTag: string, url: string, code: number, description: string) {
    this.id = id;
    this.nativeTag = nativeTag;
    this.url = url;
    this.code = code;
    this.description = description;
  }
}

class WebviewAudioStateEventPayload {
  readonly id: string;
  readonly nativeTag: string;
  readonly playing: boolean;

  constructor(id: string, nativeTag: string, playing: boolean) {
    this.id = id;
    this.nativeTag = nativeTag;
    this.playing = playing;
  }
}

class WebviewRenderExitedEventPayload {
  readonly id: string;
  readonly nativeTag: string;
  readonly reason: string;
  readonly reasonCode: number;

  constructor(id: string, nativeTag: string, reason: string, reasonCode: number) {
    this.id = id;
    this.nativeTag = nativeTag;
    this.reason = reason;
    this.reasonCode = reasonCode;
  }
}

class WebviewPermissionRequestEventPayload {
  readonly id: string;
  readonly nativeTag: string;
  readonly requestId: string;
  readonly origin: string;
  readonly resources: string[];

  constructor(
    id: string,
    nativeTag: string,
    requestId: string,
    origin: string,
    resources: string[],
  ) {
    this.id = id;
    this.nativeTag = nativeTag;
    this.requestId = requestId;
    this.origin = origin;
    this.resources = resources;
  }
}

class WebviewHttpAuthRequestEventPayload {
  readonly id: string;
  readonly nativeTag: string;
  readonly requestId: string;
  readonly host: string;
  readonly realm: string;

  constructor(id: string, nativeTag: string, requestId: string, host: string, realm: string) {
    this.id = id;
    this.nativeTag = nativeTag;
    this.requestId = requestId;
    this.host = host;
    this.realm = realm;
  }
}

class WebviewSslErrorEventPayload {
  readonly id: string;
  readonly nativeTag: string;
  readonly requestId: string;
  readonly url: string;
  readonly errorCode: number;
  readonly errorName: string;
  readonly isMainFrame: boolean;
  readonly certDerBase64?: string;

  constructor(
    id: string,
    nativeTag: string,
    requestId: string,
    url: string,
    errorCode: number,
    errorName: string,
    isMainFrame: boolean,
    certDerBase64?: string,
  ) {
    this.id = id;
    this.nativeTag = nativeTag;
    this.requestId = requestId;
    this.url = url;
    this.errorCode = errorCode;
    this.errorName = errorName;
    this.isMainFrame = isMainFrame;
    if (certDerBase64 !== undefined) {
      this.certDerBase64 = certDerBase64;
    }
  }
}

interface WebviewSchemeDeclaration {
  scheme: string;
  options: number;
}

interface WebviewEngineLifecycleResponse {
  accepted: boolean;
  schemes: WebviewSchemeDeclaration[];
}

let webEngineInitialized = false;
let webEngineSchemes: WebviewSchemeDeclaration[] = [];
let nextWebviewNativeTagId = 1;

/**
 * Custom schemes must be registered by Rust before this call. The two events let the Rust
 * WebView facade flush declarations immediately before the engine is initialized and seal the
 * declaration set afterwards.
 */
function ensureWebEngineInitialized(context: BridgePluginContext): void {
  if (!webEngineInitialized) {
    // Seal and validate every module's declarations before any module mutates ArkWeb's global
    // scheme registry.
    const sealedSchemes = notifyWebEngineProcessWide(
      context,
      "seal-engine-schemes",
      ENGINE_LIFECYCLE_EVENT_TYPE,
      new WebviewEngineLifecycleEvent("seal-engine-schemes", []) as ESObject,
    );
    notifyWebEngineProcessWide(
      context,
      "before-engine-init",
      ENGINE_LIFECYCLE_EVENT_TYPE,
      new WebviewEngineLifecycleEvent("before-engine-init", sealedSchemes) as ESObject,
    );
    webview.WebviewController.initializeWebEngine();
    webEngineSchemes = sealedSchemes;
    webEngineInitialized = true;
  }
  // ArkWeb is process-global, while every native module has independent Rust static state.
  // Notify every active module, including those whose DefaultXComponent has not appeared yet.
  notifyWebEngineProcessWide(
    context,
    "engine-initialized",
    ENGINE_LIFECYCLE_EVENT_TYPE,
    new WebviewEngineLifecycleEvent("engine-initialized", webEngineSchemes) as ESObject,
  );
}

function validateDocumentOptions(
  javascriptEnabled: boolean | null | undefined,
  scripts: WebviewInitializationScript[] | null | undefined,
): void {
  if (javascriptEnabled != null && typeof javascriptEnabled !== "boolean") {
    throw new Error("WebView javascriptEnabled must be a boolean");
  }
  if (scripts == null) {
    return;
  }
  if (!Array.isArray(scripts)) {
    throw new Error("WebView initializationScripts must be an array");
  }
  for (const item of scripts) {
    if (
      !item ||
      typeof item !== "object" ||
      typeof item.script !== "string" ||
      !Array.isArray(item.scriptRules)
    ) {
      throw new Error("WebView initialization script requires script and scriptRules");
    }
    for (const rule of item.scriptRules) {
      if (typeof rule !== "string") {
        throw new Error("WebView initialization script rules must be strings");
      }
    }
  }
}

function parseDocumentOptions(payload: BridgeTypedValue): DocumentOptionsRequest {
  if (
    payload.typeName !== "ohos.webview.DocumentOptionsRequest" ||
    !payload.value ||
    typeof payload.value !== "object"
  ) {
    throw new Error("update-document-options requires ohos.webview.DocumentOptionsRequest");
  }
  const value = payload.value as DocumentOptionsRequest;
  if (typeof value.id !== "string" || !value.id.trim()) {
    throw new Error("WebView document options controller id must not be empty");
  }
  validateDocumentOptions(value.javascriptEnabled, value.initializationScripts);
  return {
    id: value.id,
    javascriptEnabled: value.javascriptEnabled,
    initializationScripts: value.initializationScripts?.map(
      (item: WebviewInitializationScript): WebviewInitializationScript => ({
        script: item.script,
        scriptRules: item.scriptRules.slice(),
      }),
    ),
  };
}

function parseCreatePayload(payload: BridgeTypedValue): WebviewCreatePayload {
  if (
    payload.typeName !== CREATE_REQUEST_TYPE ||
    payload.value === null ||
    typeof payload.value !== "object"
  ) {
    throw new Error(`ohos.webview.create requires bridge type ${CREATE_REQUEST_TYPE}`);
  }
  return payload.value as WebviewCreatePayload;
}

function parseControllerPayload(payload: BridgeTypedValue, action: string): ControllerPayload {
  if (
    payload.typeName !== CONTROLLER_REQUEST_TYPE ||
    payload.value === null ||
    typeof payload.value !== "object"
  ) {
    throw new Error(`ohos.webview.${action} requires bridge type ${CONTROLLER_REQUEST_TYPE}`);
  }
  return payload.value as ControllerPayload;
}

function parseScriptPayload(payload: BridgeTypedValue): ScriptPayload {
  const request = expectBridgeRequestType(
    payload,
    "ohos.webview",
    "evaluate-script",
    SCRIPT_REQUEST_TYPE,
  ) as ScriptPayload;
  if (!request?.id?.trim()) {
    throw new Error("WebView script controller id must not be empty");
  }
  if (typeof request.script !== "string") {
    throw new Error("WebView script must be a string");
  }
  if (
    request.timeoutMs !== undefined &&
    request.timeoutMs !== null &&
    (typeof request.timeoutMs !== "number" ||
      !Number.isFinite(request.timeoutMs) ||
      request.timeoutMs <= 0)
  ) {
    throw new Error("WebView script timeoutMs must be a positive finite number");
  }
  return request;
}

function requireControllerString(value: string | null | undefined, description: string): string {
  if (typeof value !== "string") {
    throw new Error(`${description} must be a string`);
  }
  return value;
}

function parsePrintRequest(payload: BridgeTypedValue): WebviewPrintRequest {
  if (
    payload.typeName !== PRINT_REQUEST_TYPE ||
    payload.value === null ||
    typeof payload.value !== "object"
  ) {
    throw new Error(`ohos.webview.create-pdf requires bridge type ${PRINT_REQUEST_TYPE}`);
  }
  const request = payload.value as WebviewPrintRequest;
  if (!request?.id?.trim()) {
    throw new Error("WebView print controller id must not be empty");
  }
  if (typeof request.path !== "string" || !request.path.trim()) {
    throw new Error("WebView print path must be a non-empty string");
  }
  return request;
}

function parseSnapshotRequest(payload: BridgeTypedValue): WebviewSnapshotRequest {
  if (
    payload.typeName !== SNAPSHOT_REQUEST_TYPE ||
    payload.value === null ||
    typeof payload.value !== "object"
  ) {
    throw new Error(`ohos.webview.web-page-snapshot requires bridge type ${SNAPSHOT_REQUEST_TYPE}`);
  }
  const request = payload.value as WebviewSnapshotRequest;
  if (!request?.id?.trim()) {
    throw new Error("WebView snapshot controller id must not be empty");
  }
  return request;
}

function parseUserAgentRequest(payload: BridgeTypedValue): WebviewUserAgentRequest {
  if (
    payload.typeName !== USER_AGENT_REQUEST_TYPE ||
    payload.value === null ||
    typeof payload.value !== "object"
  ) {
    throw new Error(`ohos.webview.set-user-agent requires bridge type ${USER_AGENT_REQUEST_TYPE}`);
  }
  const request = payload.value as WebviewUserAgentRequest;
  if (!request?.id?.trim()) {
    throw new Error("WebView user-agent controller id must not be empty");
  }
  if (typeof request.userAgent !== "string") {
    throw new Error("WebView user-agent must be a string");
  }
  return request;
}

let nextWebviewAsyncId = 1;

function nextBridgeRequestId(prefix: string): string {
  return prefix + "-" + String(nextWebviewAsyncId++);
}

function parseRestoreStatePayload(payload: BridgeTypedValue): WebviewRestoreStatePayload {
  const request = expectBridgeRequestType(
    payload,
    "ohos.webview",
    "restore-state",
    RESTORE_STATE_REQUEST_TYPE,
  ) as WebviewRestoreStatePayload;
  if (!request?.id?.trim() || typeof request.stateBase64 !== "string") {
    throw new Error("WebView restore-state requires id and stateBase64");
  }
  return request;
}

function parseAudioMutedPayload(payload: BridgeTypedValue): WebviewAudioMutedPayload {
  const request = expectBridgeRequestType(
    payload,
    "ohos.webview",
    "set-audio-muted",
    AUDIO_MUTED_REQUEST_TYPE,
  ) as WebviewAudioMutedPayload;
  if (!request?.id?.trim() || typeof request.muted !== "boolean") {
    throw new Error("WebView set-audio-muted requires id and boolean muted");
  }
  return request;
}

function ensureCreatePayload(payload: WebviewCreatePayload): WebviewCreatePayload {
  validateDocumentOptions(payload.javascriptEnabled, payload.initializationScripts);
  if (!payload?.id?.trim()) {
    throw new Error("WebView id must not be empty");
  }
  if (!!payload.url === !!payload.html) {
    throw new Error("WebView requires exactly one source: url or html");
  }
  if (payload.headers !== undefined && payload.headers !== null) {
    for (const key of Object.keys(payload.headers)) {
      const value = payload.headers[key];
      if (!key.trim() || typeof value !== "string") {
        throw new Error("WebView headers must contain non-empty string names and string values");
      }
    }
  }
  if (
    payload.transparent !== undefined &&
    payload.transparent !== null &&
    typeof payload.transparent !== "boolean"
  ) {
    throw new Error("WebView transparent must be a boolean");
  }
  if (
    payload.nativeKeyboard !== undefined &&
    payload.nativeKeyboard !== null &&
    typeof payload.nativeKeyboard !== "boolean"
  ) {
    throw new Error("WebView nativeKeyboard must be a boolean");
  }
  if (
    payload.parentHandle !== undefined &&
    payload.parentHandle !== null &&
    (typeof payload.parentHandle !== "number" ||
      !Number.isInteger(payload.parentHandle) ||
      payload.parentHandle <= 0)
  ) {
    throw new Error("WebView parentHandle must be a positive integer ohos.node handle");
  }
  normalizeEventOptions(payload.eventOptions);
  return payload;
}

function optionalEventFlag(value: boolean | null | undefined, description: string): boolean {
  if (value === undefined || value === null) {
    return false;
  }
  if (typeof value !== "boolean") {
    throw new Error(description + " must be a boolean");
  }
  return value;
}

function normalizeEventOptions(
  options: WebviewEventOptions | null | undefined,
): WebviewEventOptions {
  return {
    navigationIntercept: optionalEventFlag(
      options?.navigationIntercept,
      "WebView eventOptions.navigationIntercept",
    ),
    downloadStart: optionalEventFlag(options?.downloadStart, "WebView eventOptions.downloadStart"),
    downloadEnd: optionalEventFlag(options?.downloadEnd, "WebView eventOptions.downloadEnd"),
    titleChange: optionalEventFlag(options?.titleChange, "WebView eventOptions.titleChange"),
    scaleChange: optionalEventFlag(options?.scaleChange, "WebView eventOptions.scaleChange"),
    dragDrop: optionalEventFlag(options?.dragDrop, "WebView eventOptions.dragDrop"),
    newWindow: optionalEventFlag(options?.newWindow, "WebView eventOptions.newWindow"),
    pageBegin: optionalEventFlag(options?.pageBegin, "WebView eventOptions.pageBegin"),
    pageEnd: optionalEventFlag(options?.pageEnd, "WebView eventOptions.pageEnd"),
    loadError: optionalEventFlag(options?.loadError, "WebView eventOptions.loadError"),
    keyEvent: optionalEventFlag(options?.keyEvent, "WebView eventOptions.keyEvent"),
    audioState: optionalEventFlag(options?.audioState, "WebView eventOptions.audioState"),
    windowExit: optionalEventFlag(options?.windowExit, "WebView eventOptions.windowExit"),
    renderExited: optionalEventFlag(options?.renderExited, "WebView eventOptions.renderExited"),
    permissionRequest: optionalEventFlag(
      options?.permissionRequest,
      "WebView eventOptions.permissionRequest",
    ),
    httpAuthRequest: optionalEventFlag(
      options?.httpAuthRequest,
      "WebView eventOptions.httpAuthRequest",
    ),
    sslError: optionalEventFlag(options?.sslError, "WebView eventOptions.sslError"),
    fullScreenChange: optionalEventFlag(
      options?.fullScreenChange,
      "WebView eventOptions.fullScreenChange",
    ),
  };
}

function styleLength(
  value: number | string | null | undefined,
  description: string,
): number | string | null {
  if (value === undefined || value === null) {
    return null;
  }
  if (typeof value !== "number" && typeof value !== "string") {
    throw new Error(description + " must be a number or an ArkUI length string");
  }
  if (typeof value === "number" && !Number.isFinite(value)) {
    throw new Error(description + " must be finite");
  }
  return value;
}

/**
 * Normalizes the create-request style (openspec ohos-webview-sizing). The
 * width/height fields are real geometry: when present they drive the wrapper
 * Stack's rendered size (BuildWebview D1 migration); when BOTH are absent the
 * webview is natural layout and fills its container -- create() freezes that
 * decision in `naturalLayout`. All fields feed the build-time chained
 * attributes; runtime geometry refreshes go through WebviewGeometryModifier.
 */
function normalizeStyle(
  style: WebviewStyle | null | undefined,
  transparent: boolean | null | undefined,
): WebviewStyle {
  const normalized: WebviewStyle = {};
  if (style === undefined || style === null) {
    if (transparent === true) {
      normalized.backgroundColor = "#00000000";
    }
    return normalized;
  }
  if (style.x !== undefined && style.x !== null) {
    normalized.x = style.x;
  }
  if (style.y !== undefined && style.y !== null) {
    normalized.y = style.y;
  }
  const width = styleLength(style.width, "WebView style.width");
  if (width !== null) {
    normalized.width = width;
  }
  const height = styleLength(style.height, "WebView style.height");
  if (height !== null) {
    normalized.height = height;
  }
  if (style.visible !== undefined && style.visible !== null) {
    normalized.visible = style.visible;
  }
  if (style.backgroundColor !== undefined && style.backgroundColor !== null) {
    normalized.backgroundColor = style.backgroundColor;
  }
  if (style.blurRadius !== undefined && style.blurRadius !== null) {
    normalized.blurRadius = style.blurRadius;
  }
  if (style.incognito !== undefined && style.incognito !== null) {
    normalized.incognito = style.incognito;
  }
  if (transparent === true && !normalized.backgroundColor) {
    normalized.backgroundColor = "#00000000";
  }
  return normalized;
}

function headersOf(headers?: Record<string, string> | null): WebHeader[] {
  const result: WebHeader[] = [];
  if (headers === undefined || headers === null) {
    return result;
  }
  const keys: string[] = Object.keys(headers);
  for (const key of keys) {
    const value = headers[key];
    if (!key.trim() || typeof value !== "string") {
      throw new Error("WebView headers must contain non-empty string names and string values");
    }
    const header: WebHeader = { headerKey: key, headerValue: value };
    result.push(header);
  }
  return result;
}

function navigationDecision(
  context: BridgePluginContext,
  id: string,
  nativeTag: string,
  url: string,
): boolean {
  try {
    const response = context.invokeNativeSync(
      "navigation-request",
      NAVIGATION_REQUEST_TYPE,
      NAVIGATION_RESPONSE_TYPE,
      new WebviewNavigationRequest(id, nativeTag, url) as ESObject,
    ) as WebviewNavigationResponse;
    if (
      response === null ||
      typeof response !== "object" ||
      typeof response.intercept !== "boolean"
    ) {
      throw new Error("Invalid WebView navigation response");
    }
    return response.intercept;
  } catch (error) {
    console.error(`WebView navigation decision failed for webview '${id}': ${String(error)}`);
    // Navigation interception must fail open so a temporarily unavailable Rust handler cannot
    // strand the user on a page.
    return false;
  }
}

function downloadStartDecision(
  context: BridgePluginContext,
  id: string,
  nativeTag: string,
  url: string,
  tempPath: string | null,
  suggestedName?: string,
  downloadId?: string,
): WebviewDownloadStartResponse {
  try {
    const response = context.invokeNativeSync(
      "download-start",
      DOWNLOAD_START_REQUEST_TYPE,
      DOWNLOAD_START_RESPONSE_TYPE,
      new WebviewDownloadStartRequest(
        id,
        nativeTag,
        url,
        tempPath,
        suggestedName,
        downloadId,
      ) as ESObject,
    ) as WebviewDownloadStartResponse;
    if (
      response === null ||
      typeof response !== "object" ||
      typeof response.allow !== "boolean" ||
      // `undefined` is the wire form of the Rust side's `Option::None`
      // (an omitted property), so it is a valid "no override" answer.
      (response.tempPath !== undefined && typeof response.tempPath !== "string")
    ) {
      throw new Error("Invalid WebView download-start response");
    }
    return response;
  } catch (error) {
    console.error(`WebView download decision failed for webview '${id}': ${String(error)}`);
    // A download callback explicitly requested a synchronous admission decision. Failing closed
    // avoids writing to an unintended path when native state is no longer available.
    return { allow: false };
  }
}

function notifyNative(
  context: BridgePluginContext,
  event: string,
  requestTypeName: string,
  value: ESObject,
): void {
  const response = context.invokeNativeSync(
    event,
    requestTypeName,
    EVENT_ACKNOWLEDGEMENT_TYPE,
    value,
  ) as BridgeAcknowledgement;
  if (response === null || typeof response !== "object" || response.accepted !== true) {
    throw new Error("WebView native notification was not accepted");
  }
}

/** Best-effort print-job terminal-state notification to Rust (fire-and-forget). */
function notifyPrintState(
  context: BridgePluginContext,
  id: string,
  state: string,
  error?: string,
): void {
  try {
    notifyNative(
      context,
      "print-state",
      PRINT_STATE_EVENT_TYPE,
      new WebviewPrintStateEvent(id, state, error) as ESObject,
    );
  } catch (e) {
    // Best-effort: the bridge session may be disposed before the print dialog
    // closes (webview navigated/destroyed). Drop silently 鈥?the terminal state
    // is informational, not part of the printPdf call contract.
    console.error(`WebView print-state notification failed for webview '${id}': ${String(e)}`);
  }
}

// Strong references to live PrintTask objects, keyed by webview id. The task
// returned by print.print() must outlive printPdf() 鈥?it is a local proxy
// holding the framework's event callback; once GC'd the framework unregisters
// the task callback ("UnregisterPrintTaskCallback: The job is not completed")
// and no terminal event (succeed/fail/cancel) is ever delivered to the app.
// Entries are cleared on the first terminal state.
const activePrintTasks = new Map<string, print.PrintTask>();

/**
 * Synchronous https intercept handler for ArkWeb's `onInterceptRequest`.
 *
 * Matches `https://<protocol>.localhost/<path>` against the WebView's live protocol set. On match:
 * dispatches through the `https-intercept` bridge event synchronously, constructs a
 * `WebResourceResponse` from the returned body bytes, and returns it. On no match, handler
 * decline, or bridge dispatch failure: returns null so ArkWeb uses its default network stack.
 */
function handleHttpsIntercept(
  data: ManagedWebview,
  url: string,
  method?: string,
  headerNames?: string[],
  headerValues?: string[],
): WebResourceResponse | null {
  if (!url || !url.startsWith("https://")) {
    if (url) {
      hilog.info(
        0x1999,
        "WebviewSurface",
        "[https-intercept] handleHttpsIntercept skip (not https): id=%{public}s url=%{public}s",
        String(data.id),
        url,
      );
    }
    return null;
  }
  const protocols = data.httpsInterceptProtocols;
  if (!protocols || protocols.size === 0) {
    hilog.info(
      0x1999,
      "WebviewSurface",
      "[https-intercept] handleHttpsIntercept skip (no protocols): id=%{public}s url=%{public}s",
      String(data.id),
      url,
    );
    return null;
  }
  const rest = url.substring("https://".length);
  const dotIdx = rest.indexOf(".");
  if (dotIdx <= 0) return null;
  const protocol = rest.substring(0, dotIdx);
  if (!protocols.has(protocol)) {
    hilog.info(
      0x1999,
      "WebviewSurface",
      "[https-intercept] handleHttpsIntercept skip (protocol not in set): id=%{public}s url=%{public}s protocol=%{public}s",
      String(data.id),
      url,
      protocol,
    );
    return null;
  }
  hilog.info(
    0x1999,
    "WebviewSurface",
    "[https-intercept] handleHttpsIntercept match: id=%{public}s url=%{public}s protocol=%{public}s 鈥?dispatching to bridge",
    String(data.id),
    url,
    protocol,
  );
  try {
    const response = data.onHttpsInterceptRequest(url, method, headerNames, headerValues);
    hilog.info(
      0x1999,
      "WebviewSurface",
      "[https-intercept] handleHttpsIntercept result: id=%{public}s handled=%{public}s response_is_null=%{public}s",
      String(data.id),
      response !== null ? "true" : "false",
      response === null ? "true" : "false",
    );
    return response;
  } catch (error) {
    hilog.error(
      0x1999,
      "WebviewSurface",
      "[https-intercept] handleHttpsIntercept exception: id=%{public}s url=%{public}s error=%{public}s",
      String(data.id),
      url,
      String(error),
    );
    return null;
  }
}

/**
 * Invokes a reverse event that returns a boolean response (e.g. new-window-request).
 */
function invokeNativeBool(
  context: BridgePluginContext,
  event: string,
  requestTypeName: string,
  responseTypeName: string,
  value: ESObject,
  fallback: boolean,
): boolean {
  try {
    const response = context.invokeNativeSync(
      event,
      requestTypeName,
      responseTypeName,
      value,
    ) as WebviewNewWindowResponse;
    if (response === null || typeof response !== "object" || typeof response.allow !== "boolean") {
      return fallback;
    }
    return response.allow;
  } catch (error) {
    console.error("WebView " + event + " decision failed: " + String(error));
    return fallback;
  }
}

/**
 * Drag event helpers ported from _legacy/DefaultWebview.ets.
 * Extracts UDMF record URIs from ArkUI DragEvent.getData() (only valid in onDrop).
 */

function extractDragPaths(dragEvent: DragEvent): string[] {
  try {
    const ud: unifiedDataChannel.UnifiedData = dragEvent.getData();
    if (!ud) {
      return [];
    }
    const records: Array<unifiedDataChannel.UnifiedRecord> = ud.getRecords();
    if (!records || records.length === 0) {
      return [];
    }
    const uris: Array<string> = [];
    for (let i = 0; i < records.length; i++) {
      const uri = extractRecordUri(records[i]);
      if (uri.length > 0) {
        uris.push(uri);
      }
    }
    return uris;
  } catch (e) {
    return [];
  }
}

function extractRecordUri(record: unifiedDataChannel.UnifiedRecord): string {
  try {
    const types = record.getTypes();
    if (types.includes(uniformTypeDescriptor.UniformDataType.FILE_URI)) {
      const fileUriUds = record.getEntry(
        uniformTypeDescriptor.UniformDataType.FILE_URI,
      ) as uniformDataStruct.FileUri;
      if (fileUriUds && fileUriUds.oriUri) {
        return stripDragScheme(fileUriUds.oriUri);
      }
    }
    const img = record as unifiedDataChannel.Image;
    if (img && img.imageUri) {
      return stripDragScheme(img.imageUri);
    }
  } catch (e) {
    // record type not extractable
  }
  return "";
}

function readDragX(dragEvent: DragEvent): number {
  try {
    return dragEvent.getX();
  } catch (e) {
    return 0;
  }
}

function readDragY(dragEvent: DragEvent): number {
  try {
    return dragEvent.getY();
  } catch (e) {
    return 0;
  }
}

function stripDragScheme(raw: string): string {
  if (raw.startsWith("file://")) {
    return raw.substring("file://".length);
  }
  if (raw.startsWith("datashare://")) {
    return raw.substring("datashare://".length);
  }
  return raw;
}

/**
 * Extracts a file path from a file:// URL intercepted by onLoadIntercept.
 * ArkWeb consumes OS file drops by navigating to file://<dropped file>, which preempts onDrop.
 * The reliable interception point is onLoadIntercept blocking file:// navigation.
 */
function pathFromFileUrl(url: string): string {
  let raw = url;
  if (raw.startsWith("file://")) {
    raw = raw.substring("file://".length);
  }
  try {
    return stripDragScheme(decodeURIComponent(raw));
  } catch (e) {
    return stripDragScheme(raw);
  }
}

function notifyWebEngineProcessWide(
  context: BridgePluginContext,
  event: string,
  requestTypeName: string,
  value: ESObject,
): WebviewSchemeDeclaration[] {
  const responses: ESObject[] = context.invokeNativeSyncProcessWide(
    event,
    requestTypeName,
    ENGINE_LIFECYCLE_RESPONSE_TYPE,
    value,
  ) as ESObject[];
  if (responses.length === 0) {
    throw new Error(`WebView native notification '${event}' had no active plugin receiver`);
  }
  const schemeOptions: Map<string, number> = new Map();
  for (let index: number = 0; index < responses.length; index++) {
    const responseValue: ESObject = responses[index];
    const response = responseValue as WebviewEngineLifecycleResponse;
    if (
      response === null ||
      typeof response !== "object" ||
      response.accepted !== true ||
      !Array.isArray(response.schemes)
    ) {
      throw new Error(
        `WebView native notification '${event}' was not accepted by every active plugin instance`,
      );
    }
    for (const declaration of response.schemes) {
      if (
        declaration === null ||
        typeof declaration !== "object" ||
        !declaration.scheme ||
        !Number.isInteger(declaration.options) ||
        declaration.options < 0
      ) {
        throw new Error(`WebView native notification '${event}' returned an invalid scheme`);
      }
      if (
        schemeOptions.has(declaration.scheme) &&
        schemeOptions.get(declaration.scheme) !== declaration.options
      ) {
        throw new Error(
          `WebView scheme '${declaration.scheme}' has conflicting options across active plugin instances`,
        );
      }
      schemeOptions.set(declaration.scheme, declaration.options);
    }
  }
  const declarations: WebviewSchemeDeclaration[] = [];
  for (const entry of schemeOptions.entries()) {
    declarations.push({ scheme: entry[0], options: entry[1] });
  }
  return declarations;
}

function setupDownloadDelegate(data: ManagedWebview): void {
  if (data.eventOptions.downloadStart !== true && data.eventOptions.downloadEnd !== true) {
    return;
  }
  const download = new webview.WebDownloadDelegate();
  if (data.eventOptions.downloadStart === true) {
    download.onBeforeDownload((event) => {
      const tempPath = event.getFullPath();
      let suggestedName: string | undefined = undefined;
      try {
        const s = event.getSuggestedFileName();
        if (s) {
          suggestedName = s;
        }
      } catch {}
      let guid = "";
      try {
        guid = event.getGuid();
      } catch {}
      if (!guid) {
        guid = nextBridgeRequestId("dl");
      }
      const response = data.onDownloadStart(event.getUrl(), tempPath, suggestedName, guid);
      if (response.deferStart === true) {
        data.pending.trackDownload(guid, event);
        return;
      }
      if (response.allow) {
        event.start(response.tempPath ?? tempPath);
      } else {
        event.cancel();
      }
    });
  }
  if (data.eventOptions.downloadEnd === true) {
    download.onDownloadFinish((event) => {
      data.pending.untrackDownload(event);
      data.onDownloadEnd(event.getUrl(), event.getFullPath(), true);
    });
    download.onDownloadFailed((event) => {
      data.pending.untrackDownload(event);
      data.onDownloadEnd(event.getUrl(), null, false);
    });
  }
  try {
    data.controller.setDownloadDelegate(download);
  } catch (error) {
    throw new Error("Unable to set WebView download delegate: " + String(error));
  }
}

/** Shared declaration-time attributes; the controller callback starts the first navigation. */
@Extend(Web)
function managedWebviewAttributes(data: ManagedWebview, interceptContext: string) {
  .id(webviewComponentId(data))
  .focusable(true)
  // The default follows its container; explicit viewports are opt-in for embedded toolkit pages.
  .width(data.viewport?.frame.width ?? "100%")
  .height(data.viewport?.frame.height ?? "100%")
  .position({
    x:
      data.viewport !== undefined
        ? data.containerPositioned
          ? 0
          : data.viewport.frame.x
        : (data.style.x ?? 0),
    y:
      data.viewport !== undefined
        ? data.containerPositioned
          ? 0
          : data.viewport.frame.y
        : (data.style.y ?? 0),
  })
  .clipShape(
    data.viewport === undefined
      ? undefined
      : new RectShape({
          width: data.viewport.clip.width,
          height: data.viewport.clip.height,
        }).offset({ x: data.viewport.clip.x, y: data.viewport.clip.y }),
  )
  .responseRegion(viewportRegions(data))
  .mouseResponseRegion(viewportRegions(data))
  .hitTestBehavior(HitTestMode.Block)
  // Explicit background color (create-time style or runtime set-background-color)
  // takes precedence; transparent webviews fall back to Color.Transparent so
  // vibrancy/blur stays visible. The old form (transparent ? Color.Transparent
  // : style.backgroundColor) short-circuited runtime set_background_color into
  // a visual no-op on transparent windows (tao skips the window layer for them)
  // 鈥?ours' precedence flip kept (D-batch graft).
  .backgroundColor(
    data.style.backgroundColor ?? (data.transparent === true ? Color.Transparent : undefined),
  )
  .visibility(data.style.visible === false ? Visibility.Hidden : Visibility.Visible)
  // Vibrancy/frosted glass: backdropBlur blurs in-surface pixels of the Web component.
  // Works on opaque containers (Float sub-windows where setWindowContainerColor returns 1300004).
  // The blur radius is read from WindowManager.getPendingBlur() at webview creation time.
  .backdropBlur(data.style.blurRadius ?? 0)
  // Debounce resize JS dispatch (handleWebviewAreaChange 鈥?shared with the
  // overlay branch, issue #87 major-6).
  .onAreaChange((oldArea: Area, newArea: Area) => {
    handleWebviewAreaChange(data, oldArea, newArea);
  })
  .javaScriptAccess(data.javascriptEnabled ?? true)
  .domStorageAccess(data.domStorageAccess ?? true)
  .fileAccess(data.allowedFileUrl !== null)
  .mediaPlayGestureAccess(data.autoplay === true ? false : true)
  // ArkWeb's zoomAccess is a master switch over BOTH gesture zoom and
  // the programmatic WebviewController.zoom()/zoomIn/zoomOut APIs —
  // gating it on zoom_hotkeys (a keyboard-only concern on other
  // platforms) wrongly rejects programmatic zoom with "Function not
  // enabled" (1125 regression, M36-36/42/45). Pinned true, always.
  // Keyboard Ctrl+=/- page zoom is ArkWeb-ENGINE-native and not gated
  // by this switch (M27-08 device probe: a JS-free page with no host
  // synthesis still zoomed, vvs 1.2); zoom_hotkeys controls it solely
  // through the accelerator matcher consuming the shortcuts
  // (MainPage/SubWindowPage). Ctrl+0 has no native engine binding.
  .zoomAccess(true)
  .multiWindowAccess(data.eventOptions.newWindow === true)
  .allowWindowOpenMethod(data.eventOptions.newWindow === true)
  .onControllerAttached(() => {
    handleControllerAttached(data);
  })
  .onLoadIntercept((event) => handleLoadIntercept(data, event.data.getRequestUrl()))
  .onInterceptRequest((event) => {
    return handleWebviewInterceptRequest(data, event as WebInterceptRequestEvent, interceptContext);
  })
  .onTitleReceive((event) => {
    data.onTitleChange(event.title);
    data.nativeNotify("title");
  })
  .onMouse((event: MouseEvent) => data.pointerEvents.mouse(event))
  .onTouch((event: TouchEvent) => data.pointerEvents.touch(event))
  .onScaleChange((event) => data.onScaleChange(event.oldScale, event.newScale))
  // Web focus tracking (issue Eulogizethesun/tauri#109): gates the
  // MainPage.onKeyPreIme 鈫?Rust key forward. Web focused 鈬?NDK XComponent key
  // path structurally silent 鈬?forward is exclusive; unfocused 鈬?gate closed.
  // focusOnTouch covers the touch-screen path, onFocus/onBlur the
  // Tab-navigation path (device-verified 2026-09-21: mouse clicks focus
  // ArkWeb's INTERNAL secure_field node, so component-level onFocus never
  // fires for them 鈥?the mouse path rides the wrapper Stack's onMouse in
  // BuildWebview). HIS's nativeNotify focus/blur bridge events kept flowing
  // alongside ours' gate (D-batch union 鈥?neither subsumes the other).
  .focusOnTouch(true)
  .onFocus(() => {
    hilog.info(
      0x1999,
      "WebviewSurface",
      "web focus gained: id=%{public}s windowId=%{public}d",
      data.id,
      data.windowId ?? 0,
    );
    setWebFocused(data.windowId ?? 0, true);
    data.nativeNotify("focus");
  })
  .onBlur(() => {
    hilog.info(
      0x1999,
      "WebviewSurface",
      "web focus lost: id=%{public}s windowId=%{public}d",
      data.id,
      data.windowId ?? 0,
    );
    setWebFocused(data.windowId ?? 0, false);
    data.nativeNotify("blur");
  })
  .onErrorReceive((event) => {
    if (event.request.isMainFrame()) {
      const errUrl = event.request.getRequestUrl() ?? "";
      const errCode = event.error.getErrorCode();
      const errDesc = event.error.getErrorInfo() ?? "";
      data.nativeNotify("error", errDesc, errCode);
      if (data.eventOptions.loadError === true && data.onLoadError) {
        data.onLoadError(errUrl, errCode, errDesc);
      }
    }
  })
  .onAudioStateChanged((event) => {
    if (data.eventOptions.audioState === true && data.onAudioStateChanged) {
      data.onAudioStateChanged(Boolean(event.playing));
    }
  })
  .onWindowExit(() => {
    if (data.eventOptions.windowExit === true && data.onWindowExit) {
      data.onWindowExit();
    }
  })
  .onRenderExited((event) => {
    if (data.eventOptions.renderExited === true && data.onRenderExited) {
      data.onRenderExited(event.renderExitReason);
    }
  })
  .onPermissionRequest((event) => {
    if (data.eventOptions.permissionRequest !== true || !data.onPermissionRequest) {
      try {
        event.request.deny();
      } catch {}
      return;
    }
    data.onPermissionRequest(event.request);
  })
  .onHttpAuthRequest((event): boolean => {
    if (data.eventOptions.httpAuthRequest !== true || !data.onHttpAuthRequest) {
      return false;
    }
    return data.onHttpAuthRequest(event.host ?? "", event.realm ?? "", event.handler);
  })
  .onSslErrorEvent((event: SslErrorEvent) => {
    if (data.eventOptions.sslError !== true || !data.onSslError) {
      try {
        event.handler.handleCancel();
      } catch {}
      return;
    }
    data.onSslError(event);
  })
  .onPageBegin((e) => {
    handleWebviewPageBegin(data, e.url);
  })
  .onPageEnd((e) => {
    handleWebviewPageEnd(data, e.url);
  })
  .onFullScreenEnter((event) => {
    handleWebviewFullScreenEnter(data, event);
  })
  .onFullScreenExit(() => {
    handleWebviewFullScreenExit(data);
  })
  .onWindowNew((e) => {
    handleWebviewWindowNew(data, e);
  })
  // Web-standard `window.close()`: routes through the same notify-only close
  // chain as the close-window.invalid intercept (see handleWebviewWindowExit) —
  // never a direct destroyWindow.
  .onWindowExit(() => {
    handleWebviewWindowExit(data);
  });
}

/** Direct-mode drag callbacks; overlay mode binds these on its transparent Stack. */
@Extend(Web)
function managedWebviewDragEvents(data: ManagedWebview) {
  .onDragEnter((dragEvent: DragEvent) => {
    dispatchWebviewDragEnter(data, dragEvent);
  })
  .onDragMove((dragEvent: DragEvent) => {
    dispatchWebviewDragMove(data, dragEvent);
  })
  .onDrop((dragEvent: DragEvent) => {
    dispatchWebviewDragDrop(data, dragEvent);
  })
  .onDragLeave((dragEvent: DragEvent) => {
    dispatchWebviewDragLeave(data, dragEvent);
  });
}

// AttributeModifier receives ArkWebComponent, whose Web-specific methods may be
// missing or unimplemented even when the corresponding declarative API exists.
// Keep API selection in the builder so both paths call the real Web attributes,
// before managedWebviewAttributes installs onControllerAttached / first navigation.
@Builder
function BuildOverlayWebview(data: ManagedWebview) {
  if (deviceInfo.sdkApiVersion >= 15) {
    Web({
      src: "",
      controller: data.controller as webview.WebviewController,
      renderMode:
        data.nativeTarget !== null || data.transparent === true
          ? RenderMode.SYNC_RENDER
          : RenderMode.ASYNC_RENDER,
      // #188: incognito create flag (WebOptions.incognitoMode -- options
      // member, both API-level arms symmetric). Absent style.incognito stays
      // false = the default non-incognito store, zero behavior change.
      incognitoMode: data.incognito === true || data.style.incognito === true,
    })
      .runJavaScriptOnDocumentStart(keySynthesisScripts(data))
      .managedWebviewAttributes(data, "");
  } else {
    Web({
      src: "",
      controller: data.controller as webview.WebviewController,
      renderMode:
        data.nativeTarget !== null || data.transparent === true
          ? RenderMode.SYNC_RENDER
          : RenderMode.ASYNC_RENDER,
      // #188: incognito create flag (WebOptions.incognitoMode -- options
      // member, both API-level arms symmetric). Absent style.incognito stays
      // false = the default non-incognito store, zero behavior change.
      incognitoMode: data.incognito === true || data.style.incognito === true,
    })
      .javaScriptOnDocumentStart(keySynthesisScripts(data))
      .managedWebviewAttributes(data, "");
  }
}

@Builder
function BuildDirectWebview(data: ManagedWebview) {
  if (deviceInfo.sdkApiVersion >= 15) {
    Web({
      src: "",
      controller: data.controller as webview.WebviewController,
      renderMode:
        data.nativeTarget !== null || data.transparent === true
          ? RenderMode.SYNC_RENDER
          : RenderMode.ASYNC_RENDER,
      // #188: incognito create flag (WebOptions.incognitoMode -- options
      // member, both API-level arms symmetric). Absent style.incognito stays
      // false = the default non-incognito store, zero behavior change.
      incognitoMode: data.incognito === true || data.style.incognito === true,
    })
      .runJavaScriptOnDocumentStart(keySynthesisScripts(data))
      .managedWebviewAttributes(data, "(embedded)")
      .managedWebviewDragEvents(data);
  } else {
    Web({
      src: "",
      controller: data.controller as webview.WebviewController,
      renderMode:
        data.nativeTarget !== null || data.transparent === true
          ? RenderMode.SYNC_RENDER
          : RenderMode.ASYNC_RENDER,
      // #188: incognito create flag (WebOptions.incognitoMode -- options
      // member, both API-level arms symmetric). Absent style.incognito stays
      // false = the default non-incognito store, zero behavior change.
      incognitoMode: data.incognito === true || data.style.incognito === true,
    })
      .javaScriptOnDocumentStart(keySynthesisScripts(data))
      .managedWebviewAttributes(data, "(embedded)")
      .managedWebviewDragEvents(data);
  }
}

@Builder
function BuildWebview(data: ManagedWebview) {
  if (data.eventOptions.dragDrop === true && data.dragDropOverlay === true) {
    // Overlay mode: Web does not receive drag events; transparent Stack above it does.
    Stack() {
      BuildOverlayWebview(data)
      Stack()
        .width("100%")
        .height("100%")
        .backgroundColor(Color.Transparent)
        .hitTestBehavior(HitTestMode.Transparent)
        .onDragEnter((dragEvent: DragEvent) => {
          dispatchWebviewDragEnter(data, dragEvent);
        })
        .onDragMove((dragEvent: DragEvent) => {
          dispatchWebviewDragMove(data, dragEvent);
        })
        .onDrop((dragEvent: DragEvent) => {
          dispatchWebviewDragDrop(data, dragEvent);
        })
        .onDragLeave((dragEvent: DragEvent) => {
          dispatchWebviewDragLeave(data, dragEvent);
        })
    }
    // Geometry carrier (decision D1): the outer Stack takes the requested bounds
    // so hit-testing and drag coverage == the web area. Explicit bounds render at
    // the requested size; a natural-layout webview (no explicit width/height at
    // create, D2) keeps "100%" and follows its container. Runtime set_bounds
    // refreshes through the modifier -- BuilderNode.update re-runs the builder but
    // does not refresh chained attributes (ohos-constraints section4.1).
    .width(data.style.width ?? "100%")
    .height(data.style.height ?? "100%")
    .position({ x: data.style.x ?? 0, y: data.style.y ?? 0 })
    .attributeModifier(data.geometryModifier)
    // Mouse-driven focus gate (issue Eulogizethesun/tauri#109): the Web's own
    // onMouse never fires (ArkWeb consumes mouse events at the component level),
    // but they bubble to ancestors 鈥?this Stack wraps only the web area, so its
    // onMouse sees exactly the presses that should open the Rust key-forward
    // gate (menubar presses hit-test outside).
    .onMouse((event: MouseEvent) => {
      if (event.action === MouseAction.Press && event.button === MouseButton.Left) {
        hilog.info(
          0x1999,
          "WebviewSurface",
          "web focus gate open (mouse): id=%{public}s windowId=%{public}d",
          data.id,
          data.windowId ?? 0,
        );
        setWebFocused(data.windowId ?? 0, true);
      }
    });
  } else {
    // Direct mode: drag events bound directly on the Web component.
    // The outer Stack wrapper carries the webview geometry (decision D1: it takes
    // the requested bounds below, so its coverage IS the web area) and exists for
    // the mouse-driven focus gate (issue Eulogizethesun/tauri#109): the Web's own
    // onMouse never fires (ArkWeb's pattern consumes mouse events at the
    // component level), but they DO bubble to ancestors (MainPage.onMouse
    // relies on the same behavior), so the wrapper sees presses over the web
    // area 鈥?and only those: menubar presses hit-test outside this Stack.
    // (D-batch: HIS extracted the inline Web tree into BuildDirectWebview; ours'
    // semantics ride in the managedWebviewAttributes grafts + this carrier.)
    Stack() {
      BuildDirectWebview(data)
    }
    // Geometry carrier (same as the overlay branch, decision D1): the wrapper
    // takes the requested bounds -- explicit bounds render at the requested size,
    // a natural-layout webview (D2) keeps "100%" and follows its container -- and
    // the mouse focus gate below covers exactly that area (presses over the web
    // hit-test inside this Stack; menubar presses hit-test outside). Runtime
    // set_bounds refreshes through the modifier (BuilderNode.update does not
    // refresh chained attributes).
    .width(data.style.width ?? "100%")
    .height(data.style.height ?? "100%")
    .position({ x: data.style.x ?? 0, y: data.style.y ?? 0 })
    .attributeModifier(data.geometryModifier)
    .onMouse((event: MouseEvent) => {
      if (event.action === MouseAction.Press && event.button === MouseButton.Left) {
        hilog.info(
          0x1999,
          "WebviewSurface",
          "web focus gate open (mouse): id=%{public}s windowId=%{public}d",
          data.id,
          data.windowId ?? 0,
        );
        setWebFocused(data.windowId ?? 0, true);
      }
    });
  }
}

/**
 * Document-start scripts with the key-synthesis shim appended (main window
 * only). The shim suppresses ArkWeb's degenerate native keydown/keyup events
 * so pages see only the synthetic stream from MainPage.onKeyPreIme (see
 * native_ability helper/key_synthesis.ets, openspec ohos-webview-key-synthesis).
 *
 * Sub-window (WindowKind.SubWindow) webviews are excluded: they have no
 * key-synthesis wiring (their onKeyPreIme serves other interception purposes,
 * see SubWindowPage), so suppressing their native key events without
 * synthetic replacement would drop ALL key events there.
 */
function keySynthesisScripts(data: ManagedWebview): WebviewInitializationScript[] {
  const base = webviewKeyboardScripts(
    data.initializationScripts ?? [],
    usesLegacyWebviewKeyboard(
      data.nativeKeyboard,
      data.nativeTarget,
      data.windowId ?? 0,
      data.forwardKeys,
    ),
  );
  if (!data.forwardKeys) {
    return base;
  }
  // scriptRules are ArkWeb URL match patterns 鈥?an EMPTY array matches no
  // document (the shim silently never runs; observed 2026-08-28 as unsuppressed
  // native key events). "*" alone does not match custom protocols
  // (tauri://localhost), so reuse the UNION of the app's own init-script
  // rules 鈥?the shim must run exactly wherever those run. No init scripts 鈫?"*".
  const rules: Set<string> = new Set();
  for (const item of base) {
    for (const rule of item.scriptRules) {
      rules.add(rule);
    }
  }
  if (rules.size === 0) {
    rules.add("*");
  }
  const keyScript: WebviewInitializationScript = {
    script: NATIVE_KEY_INIT_SCRIPT,
    scriptRules: Array.from(rules),
  };
  return [keyScript].concat(base);
}

// --- Live controller index for the main-thread sync bridge (#192) -------------
// `WebviewController.getUrl()` is a synchronous ArkTS API, but the async bridge
// cannot serve it to a main-thread caller (the TSFN round-trip needs that same
// thread to pump -- deadlock). The dedicated `WebviewUrlPlugin` (sync-main-
// thread) serves it instead; the per-session `WebviewSurface` instance is not
// reachable from another plugin class, so attached controllers are indexed here
// at module scope, keyed by the public webview id. Register on attach, unregister
// on remove (which `dispose()` funnels through) -- the map never outlives a
// controller.
const liveWebviewControllers = new Map<string, webview.WebviewController>();

/** Registers an attached controller under the public webview id (#192). */
export function registerLiveWebviewController(
  id: string,
  controller: webview.WebviewController,
): void {
  liveWebviewControllers.set(id, controller);
}

/** Drops the index entry when the webview leaves the surface (#192). */
export function unregisterLiveWebviewController(id: string): void {
  liveWebviewControllers.delete(id);
}

/** Resolves the live controller for the sync `get-url` handler (#192). */
export function liveWebviewController(id: string): webview.WebviewController | undefined {
  return liveWebviewControllers.get(id);
}

// ── Per-window blur-refresh fan-out (window-keyed slot vs webview lifetime) ──
// WindowManager's blurRefreshCallbacks registry is a single slot per window, but
// the callbacks are per-webview: a second webview created in the same window
// (tauri Window::add_child) used to overwrite the first one's refresh callback
// (the first webview went deaf to set-blur), and any webview remove() used to
// drop the window slot even while a sibling still lived. Track the live
// per-webview callbacks here (windowId -> webview id -> callback) and register
// one fan-out dispatcher per window instead: each create re-arms the dispatcher,
// each remove drops only its own webview's entry, and the window slot is
// unregistered when the last webview of that window goes away (window teardown
// still clears the slot through clearWindowState -> attachments.clearWindow).
const blurCallbacksByWindow = new Map<number, Map<string, (radius: number) => void>>();

function handleControllerAttached(data: ManagedWebview): void {
  if (!data.beginControllerAttach()) {
    return;
  }
  try {
    if (data.nativeSettings !== null) {
      data.controller.setScrollable(data.nativeSettings.scrollEnabled);
    }
    if (data.userAgent !== undefined && data.userAgent !== null) {
      data.controller.setCustomUserAgent(data.userAgent);
    }
    data.asyncEvaluator.attach(data.controller);
    if (data.forwardKeys && data.keyProxy) {
      data.controller.registerJavaScriptProxy(data.keyProxy, NATIVE_KEY_PROXY_NAME, [
        "onTabOut",
        "onKey",
      ]);
      data.keyProxyRegistered = true;
    }
    setupDownloadDelegate(data);
    data.notifyNativeControllerAttached();
    // Inject the attached controller into PredefinedActionExecutor via the
    // primaryWebviewControllerCallback. This is the single injection point that
    // covers both overlay-mode and direct-mode webview attach paths (both funnel
    // into handleControllerAttached). Without this, Tray right-click predefined
    // actions (Copy/Cut/Paste/SelectAll/Undo/Redo) no-op because the executor's
    // controller stays null.
    if (data.nativeTarget === null) {
      notifyPrimaryWebviewController(data.controller as ESObject, data.getHostWindow());
    }

    // === 搂14 fix: register non-main-window controller for menu.getTargetController ===
    // Non-main windows only (windowId > 0 鈥?sub-window or spawned UIAbility
    // instance): main window keeps the one-shot path above.
    // data.controller is the live attached controller at this point (onControllerAttached
    // just fired), so runJavaScript/getSelection work when Tray Copy later resolves it.
    const wid = data.windowId ?? 0;
    hilog.info(
      0x1999,
      "WebviewSurface",
      "[TrayCopyDiag] T3 controllerAttached id=%{public}s data.windowId=%{public}s wid=%{public}d willRegister=%{public}s",
      String(data.id),
      data.windowId === undefined ? "undefined" : String(data.windowId),
      wid,
      wid > 0 ? "true" : "false",
    );
    if (wid > 0) {
      WindowManager.getInstance().registerWebviewController(
        wid,
        data.controller as webview.WebviewController,
      );
    }

    // ohos-webview-key-synthesis: register the controller (legacy main-window
    // hosts only) so MainPage.onKeyPreIme can dispatch synthetic DOM key events into it.
    if (usesLegacyWebviewKeyboard(data.nativeKeyboard, data.nativeTarget, wid, data.forwardKeys)) {
      notifyKeySynthesisController(wid, data.controller as webview.WebviewController);
    }

    data.didInitialLoad = true;
    if (data.url) {
      hilog.info(
        0x1999,
        "WebviewSurface",
        "[https-intercept] handleControllerAttached loadUrl: id=%{public}s url=%{public}s protocols_size=%{public}d",
        String(data.id),
        data.url,
        data.httpsInterceptProtocols?.size ?? 0,
      );
      data.controller.loadUrl(data.url, headersOf(data.headers));
    } else {
      hilog.info(
        0x1999,
        "WebviewSurface",
        "[https-intercept] handleControllerAttached loadData (no url): id=%{public}s",
        String(data.id),
      );
      data.controller.loadData(
        data.html ?? "",
        "text/html",
        "UTF-8",
        data.nativeTarget !== null ? (data.nativeSettings?.htmlBaseUrl ?? "about:blank") : " ",
        " ",
      );
    }
    data.markControllerReady();
    // #192: index the attached controller for the main-thread sync bridge
    // (WebviewUrlPlugin.get-url). Only the success path registers -- a failed
    // attach leaves no controller to resolve.
    registerLiveWebviewController(data.id, data.controller as webview.WebviewController);
  } catch (error) {
    const reason = `WebView '${data.id}' controller initialization failed: ${String(error)}`;
    console.error(reason);
    unregisterLiveWebviewController(data.id);
    data.failControllerAttach(reason);
  }
}

function handleLoadIntercept(data: ManagedWebview, url: string): boolean {
  // close-window intercept: borderless windows use <a href="http://close-window.invalid/">
  // as a close button. Intercept the navigation and destroy the window.
  if (url && url.startsWith("http://close-window.invalid")) {
    if (typeof data.onCloseWindow === "function") {
      data.onCloseWindow();
    }
    return true; // block navigation
  }
  // file:// interception: ArkWeb consumes OS file drops by navigating to
  // file://<dropped file>, which preempts onDrop. Allow explicit loadUrl("file://...")
  // while blocking unapproved file:// navigations (or routing them to onDrop / navigation callback).
  if (url && url.startsWith("file://")) {
    if (data.allowedFileUrl !== url) {
      if (data.eventOptions.dragDrop === true) {
        const path = pathFromFileUrl(url);
        data.onDrop(0, 0, [path]);
        return true; // block navigation
      }
      if (data.eventOptions.navigationIntercept === true) {
        return data.onNavigationRequest(url);
      }
      return true;
    }
  }
  return data.onNavigationRequest(url);
}

// ─── Shared Web-callback handlers (issue #87 major-6) ─────────────────────────
// BuildWebview's overlay and direct branches used to duplicate these closures
// verbatim (with drifting comments/casts). Only the pure-JS logic is shared 鈥?// the Web(...) attribute chains stay duplicated per branch: ArkUI @Builder
// attributes must complete at the call site (DSL limitation).

/**
 * Web-standard `window.close()` (ArkWeb `onWindowExit`): routes through the same
 * close chain as the close-window.invalid intercept — notify-only. The drained
 * PENDING_WINDOW_CLOSES entry synthesizes CloseRequested (the runtime's veto
 * point); the unvetoed leg drives the physical destroy itself (same contract as
 * the onCloseWindow wiring in create()). Only windows WITH the close chain
 * (windowId > 0 — sub-windows and spawned UIAbility instances) notify: the
 * bootstrap main window (id 0) has no close chain (the destroy-window bridge
 * refuses id 0, WindowStage-hosted UIAbility windows are not destroyable), so
 * its JS window.close() stays a no-op — tauri documents exactly that
 * (webview_window.rs close() OpenHarmony note).
 */
function handleWebviewWindowExit(data: ManagedWebview): void {
  hilog.info(
    0x1999,
    "WebviewSurface",
    "onWindowExit: web-initiated close id=%{public}s windowId=%{public}d",
    data.id,
    data.windowId ?? 0,
  );
  if (typeof data.onCloseWindow === "function") {
    data.onCloseWindow();
    return;
  }
  hilog.info(
    0x1999,
    "WebviewSurface",
    "onWindowExit: no close chain for windowId=%{public}d (main window) — web window.close() is a no-op",
    data.windowId ?? 0,
  );
}

/**
 * Debounced resize dispatch: 50ms after the last onAreaChange, run a
 * `resize` Event dispatch in the page so JS layout observers run once per
 * settle instead of once per frame during drag-resize. Mirrors the proven
 * legacy DefaultWebview.ets pattern (ASYNC_RENDER + dispatchEvent).
 */
function handleWebviewAreaChange(data: ManagedWebview, oldArea: Area, newArea: Area): void {
  hilog.info(
    0x1999,
    "WebviewSurface",
    "onAreaChange: oldW=%{public}s oldH=%{public}s newW=%{public}s newH=%{public}s",
    String(oldArea.width),
    String(oldArea.height),
    String(newArea.width),
    String(newArea.height),
  );
  if (data.resizeDebounceTimer) {
    clearTimeout(data.resizeDebounceTimer);
  }
  data.resizeDebounceTimer = setTimeout(() => {
    data.resizeDebounceTimer = 0;
    try {
      data.controller.runJavaScript('window.dispatchEvent(new Event("resize"));').catch(() => {
        /* fire-and-forget */
      });
    } catch (_e) {
      /* synchronous throw guard */
    }
  }, 50);
}

/** https-intercept dispatch with the diagnostic log. `modeTag` keeps the two
 *  branches' log variants ('' vs '(embedded)') byte-identical to the former
 *  inline copies. #186: the intercepted request's method and headers are
 *  captured from the `WebResourceRequest` here (the only handler that holds
 *  the event object) and threaded through to the bridge payload. Both reads
 *  are guarded: a capture failure must not sink the intercept -- the payload
 *  simply stays without the optional fields (older-plugin shape). */
function handleWebviewInterceptRequest(
  data: ManagedWebview,
  event: WebInterceptRequestEvent,
  modeTag: string,
): WebResourceResponse | null {
  const interceptUrl = event.request.getRequestUrl();
  let method: string | undefined = undefined;
  let headerNames: string[] | undefined = undefined;
  let headerValues: string[] | undefined = undefined;
  try {
    method = event.request.getRequestMethod() || undefined;
    // Parallel same-order arrays via the SDK Header[] shape (web.d.ts:3945
    // `getRequestHeader(): Array<Header>`, Header = {headerKey, headerValue};
    // the NAPI wire has no nested-map form -- design D2, Context fix 4). A
    // `?? {}` fallback would union `Header[]` with `{}` and fail the
    // Record<string,string> assignment (ArkTS 10505001, stage-A build).
    const rawHeaders = event.request.getRequestHeader();
    const names: string[] = [];
    const values: string[] = [];
    if (rawHeaders !== undefined && rawHeaders !== null) {
      for (const headerEntry of rawHeaders) {
        names.push(String(headerEntry.headerKey));
        values.push(String(headerEntry.headerValue ?? ""));
      }
    }
    headerNames = names.length > 0 ? names : undefined;
    headerValues = values.length > 0 ? values : undefined;
  } catch (captureError) {
    hilog.warn(
      0x1999,
      "WebviewSurface",
      "[https-intercept] method/header capture failed (payload degrades to no method/headers): id=%{public}s error=%{public}s",
      String(data.id),
      String(captureError),
    );
    method = undefined;
    headerNames = undefined;
    headerValues = undefined;
  }
  hilog.debug(
    0x1999,
    "WebviewSurface",
    "[https-intercept] onInterceptRequest%{public}s fired: id=%{public}s url=%{public}s protocols_size=%{public}d method=%{public}s header_count=%{public}d",
    modeTag,
    String(data.id),
    interceptUrl ?? "null",
    data.httpsInterceptProtocols?.size ?? 0,
    method ?? "GET",
    headerNames?.length ?? 0,
  );
  return handleHttpsIntercept(data, interceptUrl, method, headerNames, headerValues);
}

/** pageBegin/pageEnd JS-callback dispatch, gated on the event options. */
function handleWebviewPageBegin(data: ManagedWebview, url: string): void {
  data.pending.clearNavigationPending();
  data.asyncEvaluator.onNavigationStart();
  data.nativeNotify("start");
  if (data.eventOptions.pageBegin === true) {
    data.onPageBegin(url);
  }
}

function handleWebviewPageEnd(data: ManagedWebview, url: string): void {
  data.nativePageFinished();
  if (data.eventOptions.pageEnd === true) {
    data.onPageEnd(url);
  }
}

/**
 * onFullScreenEnter: the page requested element fullscreen (`requestFullscreen()`,
 * courseware play, video, ...). Capture ArkWeb's exit handler as diagnostic
 * state (nothing calls it yet — there is no host-initiated element-fullscreen
 * exit channel; see the `fullScreenExitHandler` field doc), then report
 * entering=true (gated) so the runtime can drive window fullscreen (Windows
 * `ContainsFullScreenElementChanged` parity).
 */
function handleWebviewFullScreenEnter(data: ManagedWebview, event: WebFullScreenEnterEvent): void {
  data.fullScreenExitHandler = event.handler ?? null;
  hilog.info(
    0x1999,
    "WebviewSurface",
    "web fullscreen enter: id=%{public}s handler=%{public}s",
    data.id,
    data.fullScreenExitHandler !== null ? "yes" : "no",
  );
  if (data.eventOptions.fullScreenChange === true) {
    data.onFullScreenChange(true);
  }
}

function handleWebviewFullScreenExit(data: ManagedWebview): void {
  data.fullScreenExitHandler = null;
  hilog.info(0x1999, "WebviewSurface", "web fullscreen exit: id=%{public}s", data.id);
  if (data.eventOptions.fullScreenChange === true) {
    data.onFullScreenChange(false);
  }
}

/**
 * onWindowNew: ask the embedding runtime whether the new window is allowed.
 * - Deny / Create mode (auto suite): cancel ArkWeb's popup via
 *   `setWebController(null)` (non-blocking; `setWebController` on an unhosted
 *   controller would permanently block the UI thread).
 * - Allow (manual button only): still cancel ArkWeb's own popup, and instead
 *   show an in-page NewWindowDialog whose `Web` loads the target URL directly
 *   鈥?the OHOS equivalent of "open in a new in-page window". The dialog's
 *   controller is independent of `e.handler`, so there is no deadlock.
 *   `data.onNewWindow` already ran the synchronous `invokeNativeSync(
 *   "new-window-request")` round-trip and Rust emitted the
 *   `new-window-requested` event unconditionally (src-tauri/src/lib.rs, before
 *   the allow/deny branch), so the event is already queued for JS either way.
 */
function handleWebviewWindowNew(data: ManagedWebview, e: OnWindowNewEvent): void {
  if (data.eventOptions.newWindow !== true) {
    e.handler.setWebController(null);
    return;
  }
  const allow = data.onNewWindow(e.targetUrl ?? "", e.isAlert ?? false, e.isUserTrigger ?? false);
  if (!allow) {
    e.handler.setWebController(null);
  } else {
    e.handler.setWebController(null);
    try {
      data.onShowNewWindow?.(new webview.WebviewController(), e.targetUrl ?? "");
    } catch (err) {
      hilog.warn(
        0x1999,
        "WebviewSurface",
        "Allow new-window dialog failed: %{public}s",
        String(err),
      );
    }
  }
}

// Drag dispatch with the dragDrop guard inside. In overlay mode the branch
// condition guarantees dragDrop === true (guard always passes); in direct mode
// the guard is load-bearing. Always going through these handlers keeps both
// branches byte-identical in behavior.
function dispatchWebviewDragEnter(data: ManagedWebview, dragEvent: DragEvent): void {
  if (data.eventOptions.dragDrop === true) {
    data.onDragEnter(readDragX(dragEvent), readDragY(dragEvent));
  }
}

function dispatchWebviewDragMove(data: ManagedWebview, dragEvent: DragEvent): void {
  if (data.eventOptions.dragDrop === true) {
    data.onDragMove(readDragX(dragEvent), readDragY(dragEvent));
  }
}

function dispatchWebviewDragDrop(data: ManagedWebview, dragEvent: DragEvent): void {
  if (data.eventOptions.dragDrop === true) {
    const paths = extractDragPaths(dragEvent);
    data.onDrop(readDragX(dragEvent), readDragY(dragEvent), paths);
  }
}

function dispatchWebviewDragLeave(data: ManagedWebview, dragEvent: DragEvent): void {
  if (data.eventOptions.dragDrop === true) {
    data.onDragLeave(readDragX(dragEvent), readDragY(dragEvent));
  }
}

const webviewBuilder = wrapBuilder<[ManagedWebview]>(BuildWebview);

/**
 * One surface per WebviewPlugin instance (per session and module). It owns no root node of its
 * own: every WebView is mounted either into this module's component root (full-bleed default) or
 * under a caller-provided container handle from the built-in ohos.node plugin.
 */
// Failed native retirement must retain its external ArkTS owner.
const failedNativeRetirements: Set<WebviewEntry> = new Set();

class WebviewSurface {
  private readonly entries: Map<string, WebviewEntry> = new Map();
  private readonly nativeOperations: Map<string, Promise<void>> = new Map();
  private disposed = false;
  private nextMountKey = 1;
  private readonly pluginContext: BridgePluginContext;

  constructor(pluginContext: BridgePluginContext) {
    this.pluginContext = pluginContext;
  }

  private serializeNative<T>(id: string, task: () => Promise<T>): Promise<T> {
    const previous = this.nativeOperations.get(id) ?? Promise.resolve();
    const result = previous.then(task);
    const settled = result.then(
      (): void => {},
      (): void => {},
    );
    this.nativeOperations.set(id, settled);
    settled.then((): void => {
      if (this.nativeOperations.get(id) === settled) {
        this.nativeOperations.delete(id);
      }
    });
    return result;
  }

  async create(
    payload: WebviewCreatePayload,
    callContext: BridgeCallContext,
    nativeTarget: number | null = null,
    nativeSettings: NativeWebviewSettings | null = null,
    nativeKeyboard: boolean = false,
  ): Promise<void> {
    if (nativeTarget === null) {
      if (
        this.nativeOperations.has(payload.id) ||
        this.entries.get(payload.id)?.data.nativeTarget != null
      ) {
        return this.serializeNative(
          payload.id,
          (): Promise<void> => this.createEntry(payload, callContext, null, null, nativeKeyboard),
        );
      }
      return this.createEntry(payload, callContext, null, null, nativeKeyboard);
    }
    return this.serializeNative(payload.id, async (): Promise<void> => {
      await this.createEntry(payload, callContext, nativeTarget, nativeSettings, nativeKeyboard);
    });
  }

  private async createEntry(
    payload: WebviewCreatePayload,
    callContext: BridgeCallContext,
    nativeTarget: number | null = null,
    nativeSettings: NativeWebviewSettings | null = null,
    nativeKeyboard: boolean = false,
  ): Promise<void> {
    this.assertActive();
    this.assertCallActive(callContext);
    await this.removeEntry(payload.id);
    this.assertActive();
    this.assertCallActive(callContext);
    const style = normalizeStyle(payload.style, payload.transparent);
    // Freeze the layout mode at create time (decision D2): no explicit width AND
    // height in the create request -> natural layout (the wrapper Stack renders
    // "100%" and follows its container); any explicit dimension renders as
    // requested. A runtime set_bounds with explicit width/height flips a
    // natural webview to explicit sizing (sentinel components keep the current
    // geometry instead; setBounds is per-component).
    const naturalLayout = style.width === undefined && style.height === undefined;
    // Read pending blur radius from WindowManager (set by window set-blur command).
    // Injected at build time here; runtime refresh goes through blurRefreshCallbacks.
    const windowId = payload.windowId ?? 0;
    const pendingBlur =
      nativeTarget === null ? WindowManager.getInstance().getPendingBlur(windowId) : 0;
    hilog.info(
      0x1999,
      "WebviewSurface",
      "create: pendingBlur read windowId=%{public}d pendingBlur=%{public}f (build-time blur injection)",
      windowId,
      pendingBlur,
    );
    if (pendingBlur > 0 && (style.blurRadius === undefined || style.blurRadius === null)) {
      style.blurRadius = pendingBlur;
    }
    // Apply per-window clipboard / zoom-hotkey intercept flags from the create payload.
    // payload values are boolean|null; null 鈫?undefined 鈫?keep default (true = ArkWeb native).
    // See ohos-webview-flag-clipboard / ohos-webview-flag-zoom-hotkeys specs.
    if (nativeTarget === null) {
      WindowManager.getInstance().setWebviewFlags(
        windowId,
        payload.clipboard ?? undefined,
        payload.zoomHotkeys ?? undefined,
        windowId > 0
          ? WindowManager.getInstance().getWindow(windowId)
          : this.pluginContext.getWindow(),
      );
    }
    hilog.info(
      0x1999,
      "WebviewSurface",
      "create: setWebviewFlags windowId=%{public}d clipboard=%{public}s zoomHotkeys=%{public}s",
      windowId,
      String(payload.clipboard),
      String(payload.zoomHotkeys),
    );
    const eventOptions = normalizeEventOptions(payload.eventOptions);
    const parentHandle = payload.parentHandle ?? null;
    const instanceId = this.nextMountKey++;
    const nativeTagId = nextWebviewNativeTagId++;
    const nativeTag = `ohos.webview.${this.pluginContext.sessionId}.${nativeTagId}`;
    // Capture the UIContext here (in `create()`, where `this` is in scope) for the
    // onWindowNew Allow branch, which lives in a `@Builder` free function with no `this`.
    // Same source as the BuilderNode construction below (`this.pluginContext.getUIContext()`).
    const newWindowUiCtx = this.pluginContext.getUIContext();
    const forwardKeys = shouldForwardWebviewKeys(
      eventOptions.keyEvent,
      nativeSettings?.forwardKeyEvents,
    );
    const nativeKeyDispatch = (
      kind: string,
      key: string,
      code: string,
      keyCode: number,
      shift: boolean,
      ctrl: boolean,
      alt: boolean,
      meta: boolean,
      repeat: boolean,
    ): void => {
      if (this.disposed || this.entries.get(payload.id)?.data !== data || !data.nativeActive) {
        return;
      }
      try {
        notifyNative(
          this.pluginContext,
          "native-key-event",
          NATIVE_KEY_EVENT_TYPE,
          new WebviewNativeKeyEventPayload(
            payload.id,
            nativeTag,
            nativeTarget ?? 0,
            kind,
            key,
            code,
            keyCode,
            shift,
            ctrl,
            alt,
            meta,
            repeat,
          ) as ESObject,
        );
      } catch (error) {
        console.error("WebView native-key-event failed: " + String(error));
      }
    };
    const data: ManagedWebview = {
      nativeKeyboard,
      forwardKeys,
      incognito: payload.incognito === true,
      allowedFileUrl: payload.url && payload.url.startsWith("file://") ? payload.url : null,
      keyProxyRegistered: false,
      keyProxy: forwardKeys ? new NativeKeyJsProxy(nativeKeyDispatch) : undefined,
      pending: new WebviewPendingHandlers(),
      asyncEvaluator: new WebviewAsyncEvaluator(),
      pointerEvents: new WebviewPointerEvents(
        payload.id,
        nativeTag,
        (): boolean =>
          !this.disposed && this.entries.get(payload.id)?.data === data && data.nativeActive,
        (event: WebviewPointerEvent): void => {
          notifyNative(this.pluginContext, "pointer-down", POINTER_EVENT_TYPE, event as ESObject);
        },
      ),
      id: payload.id,
      windowId: payload.windowId ?? null,
      underlay: payload.underlay === true,
      mountParentHandle: parentHandle,
      mountedUnderlay: false,
      containerPositioned: false,
      mountedInPluginContext: false,
      nativeTarget,
      nativeSettings,
      nativeActive: true,
      nativeAttached: false,
      nativeControllerAttached: false,
      nativeTasks: new Set(),
      nativeLoading: false,
      nativeEpoch: 0,
      nativeNotify: (phase: string, message?: string, code?: number): void => {
        nativeEvent(this.pluginContext, data, phase, message, code);
      },
      nativePageFinished: (): void => {
        trackNativePageEnd(this.pluginContext, data);
      },
      mountKey: `ohos.webview.${instanceId}`,
      nativeTag,
      httpsInterceptProtocols: new Set<string>(payload.httpsInterceptProtocolList ?? []),
      resizeDebounceTimer: 0,
      onHttpsInterceptRequest: (
        url: string,
        method?: string,
        headerNames?: string[],
        headerValues?: string[],
      ): WebResourceResponse | null => {
        hilog.info(
          0x1999,
          "WebviewSurface",
          "[https-intercept] onHttpsInterceptRequest enter: id=%{public}s nativeTag=%{public}s url=%{public}s method=%{public}s header_count=%{public}d",
          payload.id,
          nativeTag,
          url,
          method ?? "GET",
          headerNames?.length ?? 0,
        );
        try {
          const response = this.pluginContext.invokeNativeSync(
            "https-intercept",
            HTTPS_INTERCEPT_REQUEST_TYPE,
            HTTPS_INTERCEPT_RESPONSE_TYPE,
            new WebviewHttpsInterceptRequestPayload(
              payload.id,
              nativeTag,
              url,
              method,
              headerNames,
              headerValues,
            ) as ESObject,
          ) as WebviewHttpsInterceptResponse;
          hilog.info(
            0x1999,
            "WebviewSurface",
            "[https-intercept] onHttpsInterceptRequest bridge returned: id=%{public}s handled=%{public}s status=%{public}d body_len=%{public}d",
            payload.id,
            response?.handled === true ? "true" : "false",
            response?.status ?? 0,
            response?.body?.length ?? 0,
          );
          if (response === null || typeof response !== "object" || response.handled !== true) {
            hilog.warn(
              0x1999,
              "WebviewSurface",
              "[https-intercept] onHttpsInterceptRequest returning null (handled=false or invalid response): id=%{public}s url=%{public}s",
              payload.id,
              url,
            );
            return null;
          }
          const webResponse = new WebResourceResponse();
          const bodyBuffer = new Uint8Array(response.body ?? []).buffer;
          webResponse.setResponseData(bodyBuffer);
          webResponse.setResponseMimeType(response.mimeType || "application/octet-stream");
          webResponse.setResponseCode(response.status || 200);
          // #186 (fix-variant M1): apply the protocol handler's response headers.
          // Content-Type is excluded by the Rust extractor (carried via
          // mimeType); parallel arrays must be present, non-empty, and
          // length-matched -- anything else keeps the pre-M1 behavior.
          const respHeaderNames = response.headerNames;
          const respHeaderValues = response.headerValues;
          if (
            respHeaderNames !== undefined &&
            respHeaderNames !== null &&
            respHeaderValues !== undefined &&
            respHeaderValues !== null &&
            respHeaderNames.length > 0 &&
            respHeaderNames.length === respHeaderValues.length
          ) {
            // `Header` is a TOP-LEVEL declare interface in the component
            // web.d.ts (not a webview-namespace member) -- same global type the
            // SDK's `setResponseHeader(header: Array<Header>)` names.
            const responseHeaders: Array<Header> = [];
            for (let h = 0; h < respHeaderNames.length; h++) {
              responseHeaders.push({
                headerKey: respHeaderNames[h],
                headerValue: respHeaderValues[h] ?? "",
              });
            }
            webResponse.setResponseHeader(responseHeaders);
          }
          webResponse.setResponseIsReady(true);
          hilog.info(
            0x1999,
            "WebviewSurface",
            "[https-intercept] onHttpsInterceptRequest returning WebResourceResponse: id=%{public}s status=%{public}d mime=%{public}s",
            payload.id,
            response.status || 200,
            response.mimeType || "application/octet-stream",
          );
          return webResponse;
        } catch (error) {
          hilog.error(
            0x1999,
            "WebviewSurface",
            "[https-intercept] onHttpsInterceptRequest exception: id=%{public}s url=%{public}s error=%{public}s",
            payload.id,
            url,
            String(error),
          );
          return null;
        }
      },
      url: payload.url,
      html: payload.html,
      javascriptEnabled: payload.javascriptEnabled,
      domStorageAccess: payload.domStorageAccess,
      devtools: payload.devtools,
      userAgent: payload.userAgent,
      autoplay: payload.autoplay,
      initializationScripts: payload.initializationScripts,
      headers: payload.headers,
      transparent: payload.transparent,
      clipboard: payload.clipboard,
      zoomHotkeys: payload.zoomHotkeys,
      dragDropOverlay: payload.dragDropOverlay,
      eventOptions,
      controller: new webview.WebviewController(nativeTag) as WebviewController,
      style,
      naturalLayout,
      geometryModifier: new WebviewGeometryModifier(),
      didInitialLoad: false,
      fullScreenExitHandler: null,
      beginControllerAttach: (): boolean => false,
      notifyNativeControllerAttached: (): void => {},
      getHostWindow: (): window.Window => {
        const host =
          windowId > 0
            ? WindowManager.getInstance().getWindow(windowId)
            : this.pluginContext.getWindow();
        if (!host) throw new Error(`WebView window ${windowId} is unavailable`);
        return host;
      },
      markControllerReady: (): void => {},
      failControllerAttach: (_reason: string): void => {},
      onNavigationRequest: (url: string): boolean => {
        if (eventOptions.navigationIntercept !== true) {
          return false;
        }
        return navigationDecision(this.pluginContext, payload.id, nativeTag, url);
      },
      onTitleChange: (title: string): void => {
        if (eventOptions.titleChange !== true) {
          return;
        }
        try {
          notifyNative(
            this.pluginContext,
            "title-change",
            TITLE_CHANGE_EVENT_TYPE,
            new WebviewTitleChangeEvent(payload.id, nativeTag, title) as ESObject,
          );
        } catch (error) {
          console.error(
            `WebView title notification failed for webview '${payload.id}': ${String(error)}`,
          );
        }
      },
      onDownloadStart: (
        url: string,
        tempPath: string | null,
        suggestedName: string | undefined,
        downloadId: string | undefined,
      ): WebviewDownloadStartResponse => {
        return downloadStartDecision(
          this.pluginContext,
          payload.id,
          nativeTag,
          url,
          tempPath,
          suggestedName,
          downloadId,
        );
      },
      onLoadError: (url: string, code: number, description: string): void => {
        try {
          notifyNative(
            this.pluginContext,
            "load-error",
            LOAD_ERROR_EVENT_TYPE,
            new WebviewLoadErrorEventPayload(
              payload.id,
              nativeTag,
              url,
              code,
              description,
            ) as ESObject,
          );
        } catch (error) {
          console.error("WebView load-error notification failed: " + String(error));
        }
      },
      onAudioStateChanged: (playing: boolean): void => {
        try {
          notifyNative(
            this.pluginContext,
            "audio-state-changed",
            AUDIO_STATE_EVENT_TYPE,
            new WebviewAudioStateEventPayload(payload.id, nativeTag, playing) as ESObject,
          );
        } catch (error) {
          console.error("WebView audio-state-changed notification failed: " + String(error));
        }
      },
      onWindowExit: (): void => {
        try {
          notifyNative(
            this.pluginContext,
            "window-exit",
            CONTROLLER_EVENT_TYPE,
            new WebviewControllerEvent(payload.id, nativeTag) as ESObject,
          );
        } catch (error) {
          console.error("WebView window-exit notification failed: " + String(error));
        }
      },
      onRenderExited: (reasonCode: number): void => {
        let reason = "unknown";
        if (reasonCode === 0) {
          reason = "abnormal";
        } else if (reasonCode === 1) {
          reason = "killed";
        } else if (reasonCode === 2) {
          reason = "crashed";
        } else if (reasonCode === 3) {
          reason = "oom";
        }
        try {
          notifyNative(
            this.pluginContext,
            "render-exited",
            RENDER_EXITED_EVENT_TYPE,
            new WebviewRenderExitedEventPayload(
              payload.id,
              nativeTag,
              reason,
              reasonCode,
            ) as ESObject,
          );
        } catch (error) {
          console.error("WebView render-exited notification failed: " + String(error));
        }
      },
      onPermissionRequest: (request: PermissionRequest): void => {
        const requestId = nextBridgeRequestId("perm");
        data.pending.trackPermission(requestId, request);
        try {
          const origin = request.getOrigin() ?? "";
          const resources = request.getAccessibleResource() ?? [];
          notifyNative(
            this.pluginContext,
            "permission-request",
            PERMISSION_REQUEST_EVENT_TYPE,
            new WebviewPermissionRequestEventPayload(
              payload.id,
              nativeTag,
              requestId,
              origin,
              resources,
            ) as ESObject,
          );
        } catch (error) {
          data.pending.deletePermission(requestId);
          try {
            request.deny();
          } catch {}
          console.error("WebView permission-request notification failed: " + String(error));
        }
      },
      onHttpAuthRequest: (host: string, realm: string, handler: HttpAuthHandler): boolean => {
        const requestId = nextBridgeRequestId("auth");
        data.pending.trackHttpAuth(requestId, handler);
        try {
          notifyNative(
            this.pluginContext,
            "http-auth-request",
            HTTP_AUTH_REQUEST_EVENT_TYPE,
            new WebviewHttpAuthRequestEventPayload(
              payload.id,
              nativeTag,
              requestId,
              host,
              realm,
            ) as ESObject,
          );
          return true;
        } catch (error) {
          data.pending.deleteHttpAuth(requestId);
          console.error("WebView http-auth-request notification failed: " + String(error));
          return false;
        }
      },
      onSslError: (event: SslErrorEvent): void => {
        const requestId = nextBridgeRequestId("ssl");
        data.pending.trackSslError(requestId, event.handler);
        const errorCode = Number(event.error ?? 0);
        let errorName = "invalid";
        if (errorCode === 1) {
          errorName = "host-mismatch";
        } else if (errorCode === 2) {
          errorName = "date-invalid";
        } else if (errorCode === 3) {
          errorName = "untrusted";
        }
        let certDerBase64: string | undefined = undefined;
        try {
          if (
            deviceInfo.sdkApiVersion >= 20 &&
            event.certChainData &&
            event.certChainData.length > 0
          ) {
            const leaf = event.certChainData[0];
            if (leaf && leaf.byteLength > 0) {
              certDerBase64 = buffer
                .from(leaf.buffer, leaf.byteOffset, leaf.byteLength)
                .toString("base64");
            }
          }
        } catch {}
        try {
          notifyNative(
            this.pluginContext,
            "ssl-error",
            SSL_ERROR_EVENT_TYPE,
            new WebviewSslErrorEventPayload(
              payload.id,
              nativeTag,
              requestId,
              event.url ?? event.originalUrl ?? "",
              errorCode,
              errorName,
              Boolean(event.isMainFrame),
              certDerBase64,
            ) as ESObject,
          );
        } catch (error) {
          data.pending.deleteSslError(requestId);
          try {
            event.handler.handleCancel();
          } catch {}
          console.error("WebView ssl-error notification failed: " + String(error));
        }
      },
      onScaleChange: (oldScale: number, newScale: number): void => {
        if (eventOptions.scaleChange !== true) {
          return;
        }
        try {
          notifyNative(
            this.pluginContext,
            "scale-change",
            SCALE_CHANGE_EVENT_TYPE,
            new WebviewScaleChangeEvent(payload.id, nativeTag, oldScale, newScale) as ESObject,
          );
        } catch (error) {
          console.error(
            `WebView scale notification failed for webview '${payload.id}': ${String(error)}`,
          );
        }
      },
      onDownloadEnd: (url: string, tempPath: string | null, success: boolean): void => {
        if (eventOptions.downloadEnd !== true) {
          return;
        }
        try {
          notifyNative(
            this.pluginContext,
            "download-end",
            DOWNLOAD_END_EVENT_TYPE,
            new WebviewDownloadEndEvent(payload.id, nativeTag, url, tempPath, success) as ESObject,
          );
        } catch (error) {
          console.error(
            `WebView download-end notification failed for webview '${payload.id}': ${String(error)}`,
          );
        }
      },
      onDragEnter: (x: number, y: number): void => {
        try {
          notifyNative(
            this.pluginContext,
            "drag-enter",
            DRAG_EVENT_TYPE,
            new WebviewDragEventPayload(payload.id, nativeTag, x, y) as ESObject,
          );
        } catch (error) {
          console.error(
            `WebView drag-enter notification failed for webview '${payload.id}': ${String(error)}`,
          );
        }
      },
      onDragMove: (x: number, y: number): void => {
        try {
          notifyNative(
            this.pluginContext,
            "drag-over",
            DRAG_EVENT_TYPE,
            new WebviewDragEventPayload(payload.id, nativeTag, x, y) as ESObject,
          );
        } catch (error) {
          console.error(
            `WebView drag-over notification failed for webview '${payload.id}': ${String(error)}`,
          );
        }
      },
      onDrop: (x: number, y: number, paths: string[]): void => {
        try {
          notifyNative(
            this.pluginContext,
            "drag-drop",
            DROP_EVENT_TYPE,
            new WebviewDropEventPayload(payload.id, nativeTag, x, y, paths) as ESObject,
          );
        } catch (error) {
          console.error(
            `WebView drag-drop notification failed for webview '${payload.id}': ${String(error)}`,
          );
        }
      },
      onDragLeave: (x: number, y: number): void => {
        try {
          notifyNative(
            this.pluginContext,
            "drag-leave",
            DRAG_EVENT_TYPE,
            new WebviewDragEventPayload(payload.id, nativeTag, x, y) as ESObject,
          );
        } catch (error) {
          console.error(
            `WebView drag-leave notification failed for webview '${payload.id}': ${String(error)}`,
          );
        }
      },
      onPageBegin: (url: string): void => {
        try {
          notifyNative(
            this.pluginContext,
            "page-begin",
            PAGE_EVENT_TYPE,
            new WebviewPageEventPayload(payload.id, nativeTag, url) as ESObject,
          );
        } catch (error) {
          console.error(
            `WebView page-begin notification failed for webview '${payload.id}': ${String(error)}`,
          );
        }
      },
      onPageEnd: (url: string): void => {
        try {
          notifyNative(
            this.pluginContext,
            "page-end",
            PAGE_EVENT_TYPE,
            new WebviewPageEventPayload(payload.id, nativeTag, url) as ESObject,
          );
        } catch (error) {
          console.error(
            `WebView page-end notification failed for webview '${payload.id}': ${String(error)}`,
          );
        }
      },
      onFullScreenChange: (entering: boolean): void => {
        try {
          notifyNative(
            this.pluginContext,
            "fullscreen-change",
            FULLSCREEN_CHANGE_EVENT_TYPE,
            new WebviewFullScreenChangeEvent(payload.id, nativeTag, entering) as ESObject,
          );
        } catch (error) {
          console.error(
            `WebView fullscreen-change notification failed for webview '${payload.id}': ${String(error)}`,
          );
        }
      },
      onNewWindow: (targetUrl: string, isAlert: boolean, isUserTrigger: boolean): boolean => {
        return invokeNativeBool(
          this.pluginContext,
          "new-window-request",
          NEW_WINDOW_REQUEST_TYPE,
          NEW_WINDOW_RESPONSE_TYPE,
          new WebviewNewWindowRequestPayload(
            payload.id,
            nativeTag,
            targetUrl,
            isAlert,
            isUserTrigger,
          ) as ESObject,
          false, // default deny when no handler
        );
      },
      onShowNewWindow: (controller: webview.WebviewController, targetUrl: string): void => {
        // Allow-branch popup: `.onWindowNew` cancelled ArkWeb's own popup
        // (`setWebController(null)`) and routed here. The dialog's `Web` loads
        // targetUrl directly (NewWindowDialog builder `src=params.url`), so the
        // popup shows the target page as an in-page window 鈥?OHOS Allow=dialog.
        try {
          openNewWindowDialog(newWindowUiCtx, controller, targetUrl);
        } catch (err) {
          console.error("[NEWWIN] show dialog failed: " + String(err));
        }
      },
    };
    ensureWebEngineInitialized(callContext);
    if (payload.devtools) {
      enableWebDebuggingIfAvailable();
    }
    // Non-main-window webview mounting: when windowId is provided, use that
    // window's UIContext and component root from WindowManager instead of this
    // module's host.
    // (windowId already declared above at blur injection)
    const isNonMainWindow = windowId > 0;
    hilog.info(
      0x1999,
      "WebviewSurface",
      "create: id=%{public}s windowId=%{public}d isNonMainWindow=%{public}s naturalLayout=%{public}s",
      payload.id,
      windowId,
      isNonMainWindow ? "true" : "false",
      String(naturalLayout),
    );
    const wm = isNonMainWindow ? WindowManager.getInstance() : null;

    // Timing guard: if the non-main window's componentRoot is not yet registered
    // (SubWindowPage 鈥?or the spawned window's page 鈥?hasn't aboutToAppear),
    // defer the entire create until registerComponentRoot fires.
    if (isNonMainWindow && wm !== null && wm.getComponentRoot(windowId) === undefined) {
      hilog.info(
        0x1999,
        "WebviewSurface",
        "create: deferring for windowId=%{public}d (componentRoot not ready)",
        windowId,
      );
      WindowManager.onComponentRootRegistered(windowId, (): void => {
        this.create(payload, callContext, nativeTarget, nativeSettings, nativeKeyboard);
      });
      return;
    }

    const subUiCtx = wm?.getUIContext(windowId);
    const subRoot = wm?.getComponentRoot(windowId);
    hilog.info(
      0x1999,
      "WebviewSurface",
      "create: subUiCtx=%{public}s subRoot=%{public}s",
      subUiCtx !== undefined ? "found" : "undefined",
      subRoot !== undefined ? "found" : "undefined",
    );
    const builderUiCtx = isNonMainWindow && subUiCtx ? subUiCtx : this.pluginContext.getUIContext();
    const node = new BuilderNode<[ManagedWebview]>(builderUiCtx);
    const entry = new WebviewEntry(data, node, builderUiCtx);
    // Wire up close-window callback: when the webview navigates to close-window.invalid,
    // destroy the sub-window via WindowManager. Notify Rust FIRST (mirrors menu.ets
    // closeWindow and the SubWindowPage close button) so the tauri manager drains PENDING_WINDOW_CLOSES
    // and synthesizes CloseRequested. This callback must NOT destroy the window
    // itself: the drained CloseRequested is the runtime's veto point
    // (prevent_close). Destroying here unconditionally would kill the window
    // before the veto decision lands — a vetoed close would leave a
    // "registry-alive dead window" (getByLabel returns a zombie handle and the
    // same-label window can never be rebuilt, exactly the manual_tests §二十八
    // close lifecycle defect) and re-synthesize a CloseRequested from
    // aboutToDisappear that gets vetoed again, fixating the zombie. The unvetoed
    // path drives the physical destroy itself (tao Window::close ->
    // destroy-window bridge action -> WindowManager.destroyWindow), and its Ok
    // resolve enqueues the destruction confirmation that removes the registry
    // entry and fires Destroyed — so the registry entry can never outlive the
    // physical window on either arm.
    if (windowId > 0) {
      data.onCloseWindow = (): void => {
        hilog.info(
          0x1999,
          "WebviewSurface",
          "onCloseWindow: notifying Rust close for windowId=%{public}d",
          windowId,
        );
        try {
          const nativeModule: Module | undefined =
            AppStorage.get<Module>(NATIVE_MODULE_STORAGE_KEY);
          if (nativeModule && typeof nativeModule.notifyWindowClose === "function") {
            nativeModule.notifyWindowClose(windowId);
          }
        } catch (e) {
          hilog.warn(
            0x1999,
            "WebviewSurface",
            "onCloseWindow notifyWindowClose failed: %{public}s",
            String(e),
          );
        }
      };
    }
    data.beginControllerAttach = (): boolean => entry.beginControllerAttach();
    data.notifyNativeControllerAttached = (): void => {
      if (nativeTarget !== null) {
        // Record the attempted receipt before reentrant user callbacks can close
        // this entry; partial installation must receive the matching removal.
        data.nativeControllerAttached = true;
        const receipt: NativeControllerEvent = {
          id: data.id,
          targetId: nativeTarget,
          nativeTag: data.nativeTag,
        };
        const response = this.pluginContext.invokeNativeSync(
          "native-controller-attached",
          "ohos.webview.NativeControllerEvent",
          EVENT_ACKNOWLEDGEMENT_TYPE,
          receipt,
        ) as BridgeAcknowledgement;
        if (response?.accepted !== true || !data.nativeActive || !callContext.isActive()) {
          throw new Error("Native controller attachment was rejected or retired");
        }
        return;
      }
      notifyNative(
        this.pluginContext,
        "controller-attached",
        CONTROLLER_EVENT_TYPE,
        new WebviewControllerEvent(data.id, data.nativeTag) as ESObject,
      );
    };
    data.markControllerReady = (): void => entry.markControllerReady();
    data.failControllerAttach = (reason: string): void => entry.failController(reason);
    let registered = false;
    try {
      // Native attach can synchronously invoke Rust while the SDK builds. Make
      // this owner visible to onClosing before exposing controller callbacks.
      if (nativeTarget !== null) {
        this.entries.set(payload.id, entry);
        registered = true;
      }
      node.build(webviewBuilder, data);
      this.assertActive();
      this.assertCallActive(callContext);
      this.entries.set(payload.id, entry);
      registered = true;
      const frameNode = node.getFrameNode();
      if (frameNode === null) {
        throw new Error(`Unable to build WebView '${payload.id}': no FrameNode`);
      }
      if (nativeTarget !== null) {
        data.nativeAttached = true;
        const receipt = this.pluginContext.invokeNativeSync(
          "native-node-ready",
          "ohos.node.NativeNodeReady",
          "ohos.node.Acknowledgement",
          new NativeNodeReadyPayload(nativeTarget, frameNode),
        ) as BridgeAcknowledgement;
        if (receipt?.accepted !== true) {
          throw new Error("Native attachment target rejected WebView");
        }
        // SDK build/mount may synchronously announce the controller. Only install
        // declarations after the ready callback has released the target's attach guard.
        entry.markNativeReady();
      } else if (parentHandle !== null) {
        this.pluginContext.getFrameNode(parentHandle).appendChild(frameNode);
        hilog.info(
          0x1999,
          "WebviewSurface",
          "create: mounted to parentHandle=%{public}s",
          parentHandle,
        );
      } else if (isNonMainWindow && subRoot) {
        // Mount into the non-main window's component root
        subRoot.appendChild(frameNode);
        hilog.info(
          0x1999,
          "WebviewSurface",
          "create: mounted to subRoot for windowId=%{public}d",
          windowId,
        );
      } else {
        // Wrap the BuilderProxyNode in a modifiable FrameNode so setViewport can
        // position and size the container itself (keeping BuilderProxyNode's own
        // hit-test bounds aligned with the positioned Web without mutating @Builder).
        const containerNode = new FrameNode(builderUiCtx);
        containerNode.commonAttribute
          .width("100%")
          .height("100%")
          .hitTestBehavior(HitTestMode.None)
          .visibility(data.style.visible === false ? Visibility.Hidden : Visibility.Visible);
        containerNode.appendChild(frameNode);
        entry.containerNode = containerNode;
        data.containerPositioned = true;
        const disposeMounted = (): void => {
          try {
            containerNode.removeChild(frameNode);
          } catch {}
          try {
            frameNode.dispose();
          } catch {}
          try {
            containerNode.dispose();
          } catch {}
        };
        if (isSubWindow && subRoot) {
          const subUnderlay =
            data.underlay === true ? wm?.getUnderlayComponentRoot(windowId) : undefined;
          if (subUnderlay !== undefined) {
            subUnderlay.appendChild(containerNode);
            data.mountedUnderlay = true;
            hilog.info(
              0x1999,
              "WebviewSurface",
              "create: mounted to subUnderlay for windowId=%{public}d",
              windowId,
            );
          } else {
            // Mount into the Float sub-window's component root
            subRoot.appendChild(containerNode);
            hilog.info(
              0x1999,
              "WebviewSurface",
              "create: mounted to subRoot for windowId=%{public}d",
              windowId,
            );
          }
        } else if (data.underlay === true) {
          this.pluginContext.appendUnderlayChild(data.mountKey, containerNode, disposeMounted);
          data.mountedUnderlay = true;
          data.mountedInPluginContext = true;
          hilog.info(
            0x1999,
            "WebviewSurface",
            "create: mounted to main window underlay (pluginContext)",
          );
        } else {
          this.pluginContext.appendChild(data.mountKey, containerNode, disposeMounted);
          data.mountedInPluginContext = true;
          hilog.info(0x1999, "WebviewSurface", "create: mounted to main window (pluginContext)");
        }
      }
    } catch (error) {
      if (registered) {
        await this.removeEntry(payload.id, entry);
      } else {
        node.dispose();
      }
      throw new Error(`Unable to attach WebView '${payload.id}': ${String(error)}`);
    }
    try {
      await entry.waitForController(callContext.onCancel);
      this.assertCallActive(callContext);
    } catch (error) {
      await this.removeEntry(payload.id, entry);
      throw new Error(`Unable to initialize WebView '${payload.id}': ${String(error)}`);
    }
    this.syncSurfaceHitExclusions(entry);
    // Register runtime blur refresh callback so later set-blur commands update this
    // webview's backdropBlur live (build-time pendingBlur only applies at create).
    // The window-keyed registry slot holds one fan-out dispatcher that serves
    // every live webview of the window — a sibling create must not overwrite this
    // webview's callback out of the slot (see blurCallbacksByWindow above).
    if (windowId > 0) {
      const refreshCb = (radius: number): void => {
        entry.data.style.blurRadius = radius > 0 ? radius : null;
        entry.node.update(entry.data);
        hilog.info(
          0x1999,
          "WebviewSurface",
          "blur refresh: id=%{public}s windowId=%{public}d radius=%{public}d",
          payload.id,
          windowId,
          radius,
        );
      };
      let liveCallbacks = blurCallbacksByWindow.get(windowId);
      if (!liveCallbacks) {
        liveCallbacks = new Map<string, (radius: number) => void>();
        blurCallbacksByWindow.set(windowId, liveCallbacks);
      }
      liveCallbacks.set(payload.id, refreshCb);
      // Re-arm the dispatcher on every create: idempotent for siblings, and it
      // self-heals the slot if a window teardown cleared it while entries here
      // remained.
      WindowManager.getInstance().registerBlurRefreshCallback(windowId, (radius: number): void => {
        const live = blurCallbacksByWindow.get(windowId);
        if (!live) {
          return;
        }
        live.forEach((cb: (radius: number) => void) => {
          // Per-callback guard mirrors WindowAttachmentRegistry.fireBlurRefresh:
          // one failing webview must not starve its siblings of the update.
          try {
            cb(radius);
          } catch (e) {
            hilog.warn(
              0x1999,
              "WebviewSurface",
              "blur refresh dispatch failed for windowId=%{public}d: %{public}s",
              windowId,
              String(e),
            );
          }
        });
      });
    }
  }

  private computeUnderlayExclusions(data: ManagedWebview): BridgeSurfaceRegion[] {
    if (
      data.mountedUnderlay !== true ||
      data.nativeTarget !== null ||
      data.mountParentHandle !== null ||
      data.style.visible === false
    ) {
      return [];
    }
    if (data.viewport !== undefined) {
      const fx = data.viewport.frame.x;
      const fy = data.viewport.frame.y;
      return data.viewport.inputRegions.map(
        (r: WebviewRegion): BridgeSurfaceRegion => ({
          x: fx + r.x,
          y: fy + r.y,
          width: r.width,
          height: r.height,
        }),
      );
    }
    if (
      data.underlayBounds !== undefined &&
      data.underlayBounds.width > 0 &&
      data.underlayBounds.height > 0
    ) {
      return [
        {
          x: data.underlayBounds.x,
          y: data.underlayBounds.y,
          width: data.underlayBounds.width,
          height: data.underlayBounds.height,
        },
      ];
    }
    if (
      typeof data.style.x === "number" &&
      typeof data.style.y === "number" &&
      typeof data.style.width === "number" &&
      typeof data.style.height === "number" &&
      data.style.width > 0 &&
      data.style.height > 0
    ) {
      return [
        {
          x: data.style.x,
          y: data.style.y,
          width: data.style.width,
          height: data.style.height,
        },
      ];
    }
    return [];
  }

  private syncSurfaceHitExclusions(entry: WebviewEntry): void {
    if (entry.data.mountedUnderlay !== true) {
      return;
    }
    const regions = this.computeUnderlayExclusions(entry.data);
    const wid = entry.data.windowId ?? 0;
    try {
      if (wid > 0) {
        WindowManager.getInstance().setWindowSurfaceHitExclusions(
          wid,
          entry.data.mountKey,
          regions,
        );
      } else {
        this.pluginContext.setSurfaceHitExclusions(entry.data.mountKey, regions);
      }
    } catch {}
  }

  private clearSurfaceHitExclusions(entry: WebviewEntry): void {
    if (entry.data.mountedUnderlay !== true) {
      return;
    }
    const wid = entry.data.windowId ?? 0;
    try {
      if (wid > 0) {
        WindowManager.getInstance().clearWindowSurfaceHitExclusions(wid, entry.data.mountKey);
      } else {
        this.pluginContext.clearSurfaceHitExclusions(entry.data.mountKey);
      }
    } catch {}
  }

  setVisible(id: string, visible: boolean): boolean {
    const entry = this.entries.get(id);
    if (!entry) {
      return false;
    }
    entry.data.style.visible = visible;
    if (entry.containerNode !== null) {
      entry.containerNode.commonAttribute.visibility(
        visible ? Visibility.Visible : Visibility.Hidden,
      );
    }
    entry.node.update(entry.data);
    this.syncSurfaceHitExclusions(entry);
    return true;
  }

  setBackgroundColor(id: string, color: string): boolean {
    const entry = this.entries.get(id);
    if (!entry) {
      return false;
    }
    entry.data.style.backgroundColor = color;
    entry.node.update(entry.data);
    return true;
  }

  // Runtime blur refresh is handled by WindowManager.registerBlurRefreshCallback
  // (registered in create() for sub-window webviews). See applyWindowBlur.

  async getUrl(id: string, callContext: BridgeCallContext): Promise<string> {
    const entry = await this.controllerEntry(id, callContext);
    try {
      return entry.data.controller.getUrl();
    } catch (error) {
      throw new Error(`Unable to get WebView URL: ${String(error)}`);
    }
  }

  async loadUrl(
    id: string,
    url: string,
    headers: Record<string, string> | null | undefined,
    callContext: BridgeCallContext,
  ): Promise<void> {
    const entry = await this.controllerEntry(id, callContext);
    try {
      const needsFileAccessEnable = entry.data.allowedFileUrl === null && url.startsWith("file://");
      if (url.startsWith("file://")) {
        if (entry.data.allowedFileUrl !== url) {
          entry.data.allowedFileUrl = url;
          entry.node.update(entry.data);
        }
      } else if (entry.data.allowedFileUrl !== null) {
        entry.data.allowedFileUrl = null;
        entry.node.update(entry.data);
      }
      if (needsFileAccessEnable) {
        // Yield one frame so ArkUI flushes `.fileAccess(true)` before loadUrl runs.
        await new Promise<void>((resolve) => {
          setTimeout(() => resolve(), 16);
        });
        this.assertCurrentEntry(id, entry, callContext);
      }
      entry.data.controller.loadUrl(url, headersOf(headers));
    } catch (error) {
      throw new Error(`Unable to load WebView URL: ${String(error)}`);
    }
  }

  async loadHtml(id: string, html: string, callContext: BridgeCallContext): Promise<void> {
    const entry = await this.controllerEntry(id, callContext);
    try {
      entry.data.controller.loadData(
        html,
        "text/html",
        "UTF-8",
        entry.data.nativeTarget !== null
          ? (entry.data.nativeSettings?.htmlBaseUrl ?? "about:blank")
          : " ",
        " ",
      );
    } catch (error) {
      throw new Error(`Unable to load WebView HTML: ${String(error)}`);
    }
  }

  async setZoom(id: string, zoom: number, callContext: BridgeCallContext): Promise<void> {
    const entry = await this.controllerEntry(id, callContext);
    try {
      entry.data.controller.zoom(zoom);
    } catch (error) {
      throw new Error(`Unable to set WebView zoom: ${String(error)}`);
    }
  }

  async reload(id: string, callContext: BridgeCallContext): Promise<void> {
    const entry = await this.controllerEntry(id, callContext);
    try {
      entry.data.controller.refresh();
    } catch (error) {
      throw new Error(`Unable to reload WebView: ${String(error)}`);
    }
  }

  async setPointerEvents(
    id: string,
    enabled: boolean,
    callContext: BridgeCallContext,
  ): Promise<void> {
    const entry = await this.controllerEntry(id, callContext);
    entry.data.pointerEvents.enabled = enabled;
  }

  async focus(id: string, callContext: BridgeCallContext): Promise<void> {
    const entry = await this.controllerEntry(id, callContext);
    try {
      const componentId = webviewComponentId(entry.data);
      try {
        entry.uiContext.getFocusController().requestFocus(componentId);
      } catch (focusError) {
        hilog.warn(
          0x1999,
          "WebviewSurface",
          "FocusController.requestFocus failed for %{public}s: %{public}s",
          componentId,
          String(focusError),
        );
      }
      entry.data.controller.requestFocus();
    } catch (error) {
      throw new Error(`Unable to focus WebView: ${String(error)}`);
    }
  }

  async cookiesWithUrl(id: string, url: string, callContext: BridgeCallContext): Promise<string> {
    const entry = await this.controllerEntry(id, callContext);
    try {
      // #188: read from the source webview's cookie store (fetchCookieSync's
      // optional incognito selector, local SDK @ohos.web.webview.d.ts:1642).
      // Absent style.incognito -> false = the default non-incognito store.
      const incognito = entry.data.incognito === true || entry.data.style.incognito === true;
      return webview.WebCookieManager.fetchCookieSync(url, incognito);
    } catch (error) {
      throw new Error(`Unable to get WebView cookies: ${String(error)}`);
    }
  }

  async cookiesDetails(
    id: string,
    callContext: BridgeCallContext,
    incognitoOverride?: boolean,
  ): Promise<WebviewCookiesResponse> {
    if (deviceInfo.sdkApiVersion < 23) {
      throw new Error("fetchAllCookies requires API 23 or later");
    }
    let incognito = incognitoOverride === true;
    if (id) {
      const entry = await this.controllerEntry(id, callContext);
      if (incognitoOverride === undefined) {
        incognito = entry.data.incognito === true;
      }
    }
    const cookies = await webview.WebCookieManager.fetchAllCookies(incognito);
    if (!callContext.isActive()) {
      throw new Error("Cookie query was cancelled");
    }
    return new WebviewCookiesResponse(
      cookies.map((cookie: webview.WebHttpCookie): WebviewCookie => {
        const expires = Date.parse(cookie.expiresDate);
        return {
          name: cookie.name,
          value: cookie.value,
          domain: cookie.domain,
          path: cookie.path,
          secure: cookie.isSecure,
          httpOnly: cookie.isHttpOnly,
          sameSite:
            cookie.samesitePolicy === webview.WebHttpCookieSameSitePolicy.STRICT
              ? "Strict"
              : cookie.samesitePolicy === webview.WebHttpCookieSameSitePolicy.LAX
                ? "Lax"
                : "None",
          expires: !cookie.isSessionCookie && Number.isFinite(expires) ? expires : undefined,
        };
      }),
    );
  }

  async clearCookies(
    id: string,
    callContext: BridgeCallContext,
    incognitoOverride?: boolean,
  ): Promise<void> {
    let incognito = incognitoOverride === true;
    if (id) {
      const entry = await this.controllerEntry(id, callContext);
      if (incognitoOverride === undefined) {
        incognito = entry.data.incognito === true;
      }
    }
    webview.WebCookieManager.clearAllCookiesSync(incognito);
  }

  async clearAllBrowsingData(id: string, callContext: BridgeCallContext): Promise<void> {
    const entry = await this.controllerEntry(id, callContext);
    const incognito = entry.data.incognito === true || entry.data.style.incognito === true;
    // #191: the wipes below (WebStorage.deleteAllData, HttpAuthCredentials,
    // removeCache, clearHistory) do not cover the cookie store --
    // WebCookieManager is process-global, so wipe it first (the entry's
    // incognito selector; both persistent and session cookies). Defensive
    // typeof probe + try/catch (#222 precedent): clearAllCookiesSync
    // (incognito?) is a single-block @since 11 API in @ohos.web.webview.d.ts
    // (local SDK d.ts:1952) -- the probe stays as a device-build availability
    // guard (shipped API surface varies), not an annotation contradiction.
    // Unavailable or throwing: disclose via warn and continue the existing
    // cleanup -- zero blocking, zero panic (design D4/R10).
    try {
      if (typeof webview?.WebCookieManager?.clearAllCookiesSync === "function") {
        webview.WebCookieManager.clearAllCookiesSync(incognito);
      } else {
        console.warn(
          "[WebviewPlugin] clearAllBrowsingData: WebCookieManager.clearAllCookiesSync unavailable on this SDK - cookies not wiped",
        );
      }
    } catch (cookieError) {
      console.warn(
        `[WebviewPlugin] clearAllBrowsingData: cookie clear failed (continuing): ${String(cookieError)}`,
      );
    }
    try {
      webview.WebCookieManager.clearAllCookiesSync(incognito);
      webview.WebStorage.deleteAllData(incognito);
      webview.WebDataBase.deleteHttpAuthCredentials();
      entry.data.controller.removeCache(true);
      entry.data.controller.clearHistory();
    } catch (error) {
      throw new Error(`Unable to clear WebView browsing data: ${String(error)}`);
    }
  }

  setCookieFor(id: string, url: string, value: string): boolean {
    const data = this.entries.get(id)?.data;
    const incognito =
      data !== undefined && (data.incognito === true || data.style.incognito === true);
    return this.setCookie(url, value, incognito);
  }

  async remove(id: string): Promise<boolean> {
    if (this.nativeOperations.has(id) || this.entries.get(id)?.data.nativeTarget != null) {
      return this.serializeNative(id, (): Promise<boolean> => this.removeEntry(id));
    }
    return this.removeEntry(id);
  }

  private cleanupPending(data: ManagedWebview): void {
    data.asyncEvaluator.detach(data.controller);
    if (data.keyProxyRegistered) {
      data.keyProxyRegistered = false;
      try {
        data.controller.deleteJavaScriptRegister(NATIVE_KEY_PROXY_NAME);
      } catch {}
    }
    data.pending.clearAll();
  }

  private async removeEntry(
    id: string,
    expected?: WebviewEntry,
    detachNode: boolean = true,
    cleanup?: BridgePluginHookContext,
  ): Promise<boolean> {
    const entry = this.entries.get(id);
    if (!entry || (expected !== undefined && entry !== expected)) {
      return false;
    }
    entry.data.pointerEvents.enabled = false;
    this.cleanupPending(entry.data);
    this.entries.delete(id);
    // #192: drop the sync-bridge controller index entry too (dispose() funnels
    // through here, so this covers both teardown paths).
    unregisterLiveWebviewController(id);
    // C5/R3 #23: drop any PrintTask still held for THIS webview — the entry
    // must not outlive the webview (an unterminated task would otherwise pin
    // its framework callbacks for the process lifetime and keep tripping the
    // printPdf pending check for a webview that no longer exists). Terminal
    // events for an in-flight print stay best-effort by contract (see
    // notifyPrintState); the 120s safety net inside printPdf still cleans the
    // temp PDF.
    activePrintTasks.delete(id);
    // Drop THIS webview's blur-refresh callback (sub-window webviews only). The
    // window-keyed slot is only unregistered when the last webview of the window
    // goes away — a sibling in the same window keeps receiving set-blur pushes
    // (see blurCallbacksByWindow above).
    const wid = entry.data.windowId ?? 0;
    if (wid > 0) {
      const liveCallbacks = blurCallbacksByWindow.get(wid);
      if (liveCallbacks) {
        liveCallbacks.delete(id);
        if (liveCallbacks.size === 0) {
          blurCallbacksByWindow.delete(wid);
          WindowManager.getInstance().unregisterBlurRefreshCallback(wid);
        }
      }
      // Window-keyed attached-controller cleanup: handleControllerAttached
      // registers data.controller under the WINDOW id, but only window teardown
      // (clearWindowState / DefaultXComponent aboutToDisappear) used to clear it
      // — a webview removed while its window lives left a disposed controller
      // behind for menu.getTargetController (Tray Copy/Cut) to resolve. Drop the
      // entry when THIS webview owns it, re-pointing at the first-CREATED
      // surviving sibling of the same window (Map insertion order; note this
      // tie-break intentionally differs from fresh registration, where a later
      // attach overwrites — last-attached-wins); a window with no live
      // webview left returns to the documented not-yet-attached fallback in
      // getTargetController.
      const registered = WindowManager.getInstance().getWebviewController(wid);
      if (
        registered !== undefined &&
        registered === (entry.data.controller as webview.WebviewController)
      ) {
        let sibling: webview.WebviewController | undefined = undefined;
        for (const candidate of this.entries.values()) {
          if (candidate !== entry && (candidate.data.windowId ?? 0) === wid) {
            sibling = candidate.data.controller as webview.WebviewController;
            break;
          }
        }
        if (sibling !== undefined) {
          WindowManager.getInstance().registerWebviewController(wid, sibling);
        } else {
          WindowManager.getInstance().unregisterWebviewController(wid, registered);
        }
      }
    }
    this.clearSurfaceHitExclusions(entry);
    entry.failController(`WebView '${id}' was removed before its controller attached`);
    if (entry.data.nativeTarget !== null) {
      this.retireNativeEntry(entry, cleanup);
      await Promise.allSettled(Array.from(entry.data.nativeTasks));
      try {
        entry.node.dispose();
      } catch (error) {
        failedNativeRetirements.add(entry);
        throw new Error(String(error));
      }
      failedNativeRetirements.delete(entry);
    } else if (detachNode) {
      const parentHandle = entry.data.mountParentHandle;
      const frameNode = entry.node.getFrameNode();
      const containerNode = entry.containerNode;
      entry.containerNode = null;
      const mountedNode = containerNode ?? frameNode;
      const disposeNodes = (): void => {
        if (containerNode !== null && frameNode !== null) {
          try {
            containerNode.removeChild(frameNode);
          } catch {}
        }
        try {
          frameNode?.dispose();
        } catch {}
        try {
          containerNode?.dispose();
        } catch {}
      };
      if (parentHandle !== null) {
        if (frameNode !== null) {
          try {
            this.pluginContext.getFrameNode(parentHandle).removeChild(frameNode);
          } catch {}
          disposeNodes();
        }
      } else if (wid > 0) {
        if (mountedNode !== null) {
          const subParent = entry.data.mountedUnderlay
            ? WindowManager.getInstance().getUnderlayComponentRoot(wid)
            : WindowManager.getInstance().getComponentRoot(wid);
          try {
            subParent?.removeChild(mountedNode);
          } catch {}
          disposeNodes();
        }
      } else if (entry.data.mountedInPluginContext) {
        entry.data.mountedInPluginContext = false;
        if (entry.data.mountedUnderlay) {
          this.pluginContext.removeUnderlayChild(entry.data.mountKey);
        } else {
          this.pluginContext.removeChild(entry.data.mountKey);
        }
      } else {
        disposeNodes();
      }
    }
    if (this.entries.get(id) === entry) {
      this.entries.delete(id);
    }
    try {
      if (entry.data.nativeTarget !== null) {
        return true;
      }
      notifyNative(
        this.pluginContext,
        "controller-removed",
        CONTROLLER_EVENT_TYPE,
        new WebviewControllerEvent(id, entry.data.nativeTag) as ESObject,
      );
    } catch (error) {
      console.error(
        `WebView controller-removed notification failed for webview '${id}': ${String(error)}`,
      );
    }
    return true;
  }

  async evaluateScript(
    id: string,
    script: string,
    callContext: BridgeCallContext,
  ): Promise<string | null> {
    const entry = await this.controllerEntry(id, callContext);
    try {
      return await entry.data.controller.runJavaScript(script);
    } catch (error) {
      throw new Error(`Unable to evaluate WebView JavaScript: ${String(error)}`);
    }
  }

  async evaluateAsyncScript(
    id: string,
    script: string,
    callContext: BridgeCallContext,
    timeoutMs?: number | null,
  ): Promise<WebviewAsyncScriptResponse> {
    const entry = await this.controllerEntry(id, callContext);
    return await entry.data.asyncEvaluator.evaluate(
      entry.data.controller,
      script,
      (): boolean => callContext.isActive() && this.entries.get(id) === entry,
      callContext.onCancel,
      timeoutMs,
    );
  }

  async reloadIgnoreCache(id: string, callContext: BridgeCallContext): Promise<void> {
    const entry = await this.controllerEntry(id, callContext);
    try {
      if (deviceInfo.sdkApiVersion >= 24) {
        entry.data.controller.refresh(true);
      } else {
        entry.data.controller.refresh();
      }
    } catch (error) {
      throw new Error(`Unable to reload WebView ignoring cache: ${String(error)}`);
    }
  }

  async serializeState(id: string, callContext: BridgeCallContext): Promise<WebviewStateResponse> {
    const entry = await this.controllerEntry(id, callContext);
    try {
      const bytes = entry.data.controller.serializeWebState();
      if (!bytes || bytes.byteLength === 0) {
        return new WebviewStateResponse(undefined);
      }
      const b64 = buffer.from(bytes.buffer, bytes.byteOffset, bytes.byteLength).toString("base64");
      return new WebviewStateResponse(b64);
    } catch (error) {
      throw new Error(`Unable to serialize WebView state: ${String(error)}`);
    }
  }

  async restoreState(
    id: string,
    stateBase64: string,
    callContext: BridgeCallContext,
  ): Promise<boolean> {
    const entry = await this.controllerEntry(id, callContext);
    if (!stateBase64) {
      return false;
    }
    try {
      const buf = buffer.from(stateBase64, "base64");
      const bytes = new Uint8Array(buf.buffer, buf.byteOffset, buf.length);
      if (bytes.byteLength === 0) {
        return false;
      }
      entry.data.controller.restoreWebState(bytes);
      return true;
    } catch (_error) {
      return false;
    }
  }

  async setAudioMuted(id: string, muted: boolean, callContext: BridgeCallContext): Promise<void> {
    const entry = await this.controllerEntry(id, callContext);
    try {
      entry.data.controller.setAudioMuted(muted);
    } catch (error) {
      throw new Error(`Unable to set WebView audio muted: ${String(error)}`);
    }
  }

  resolveDownload(request: WebviewResolveDownloadPayload): boolean {
    const entry = this.entries.get(request.id);
    return entry ? entry.data.pending.resolveDownload(request) : false;
  }

  resolvePermissionRequest(request: WebviewResolvePermissionPayload): boolean {
    const entry = this.entries.get(request.id);
    return entry ? entry.data.pending.resolvePermission(request) : false;
  }

  resolveHttpAuth(request: WebviewResolveHttpAuthPayload): boolean {
    const entry = this.entries.get(request.id);
    return entry ? entry.data.pending.resolveHttpAuth(request) : false;
  }

  resolveSslError(request: WebviewResolveSslErrorPayload): boolean {
    const entry = this.entries.get(request.id);
    return entry ? entry.data.pending.resolveSslError(request) : false;
  }

  async createPdf(
    id: string,
    path: string,
    pdfConfig: WebviewPdfConfig | null,
    callContext: BridgeCallContext,
  ): Promise<boolean> {
    const entry = await this.controllerEntry(id, callContext);
    const controller = entry.data.controller;
    // API 14+ guard: createPdf() and PdfData.pdfArrayBuffer() are API 14+.
    if (typeof controller.createPdf !== "function") {
      return false;
    }
    try {
      // Fixed A4 defaults; the caller-supplied `pdfConfig` overrides per-field.
      const DEFAULT_PDF_CONFIG: webview.PdfConfiguration = {
        width: 8.27,
        height: 11.69,
        marginTop: 0,
        marginBottom: 0,
        marginLeft: 0,
        marginRight: 0,
        shouldPrintBackground: true,
      };
      const cfg: webview.PdfConfiguration = pdfConfig
        ? {
            width: pdfConfig.width ?? DEFAULT_PDF_CONFIG.width,
            height: pdfConfig.height ?? DEFAULT_PDF_CONFIG.height,
            marginTop: pdfConfig.marginTop ?? DEFAULT_PDF_CONFIG.marginTop,
            marginBottom: pdfConfig.marginBottom ?? DEFAULT_PDF_CONFIG.marginBottom,
            marginLeft: pdfConfig.marginLeft ?? DEFAULT_PDF_CONFIG.marginLeft,
            marginRight: pdfConfig.marginRight ?? DEFAULT_PDF_CONFIG.marginRight,
            shouldPrintBackground:
              pdfConfig.shouldPrintBackground ?? DEFAULT_PDF_CONFIG.shouldPrintBackground,
          }
        : DEFAULT_PDF_CONFIG;
      // #233: forward the caller-supplied print scale into the system
      // PdfConfiguration -- it was declared on WebviewPdfConfig but silently
      // dropped here, so the rendered PDF always used the system default.
      if (pdfConfig?.scale !== undefined) {
        cfg.scale = pdfConfig.scale;
      }
      const pdfData = await controller.createPdf(cfg);
      const buffer = pdfData.pdfArrayBuffer().buffer;
      if (!buffer || buffer.byteLength === 0) {
        return false;
      }
      const file = fileIo.openSync(
        path,
        fileIo.OpenMode.READ_WRITE | fileIo.OpenMode.CREATE | fileIo.OpenMode.TRUNC,
      );
      await fileIo.write(file.fd, buffer);
      fileIo.closeSync(file);
      return true;
    } catch (error) {
      console.error(`WebView create-pdf failed: ${String(error)}`);
      return false;
    }
  }

  async webPageSnapshot(
    id: string,
    callContext: BridgeCallContext,
  ): Promise<WebviewSnapshotResponse> {
    const entry = await this.controllerEntry(id, callContext);
    const controller = entry.data.controller;
    const pixelMap = await this.snapshotPixelMap(controller);
    try {
      const info = pixelMap.getImageInfoSync();
      const byteCount = pixelMap.getPixelBytesNumber();
      // Only return dimensions + byte count 鈥?transferring the full RGBA
      // buffer across NAPI would be extremely slow (1.9MB for 800脳600).
      return new WebviewSnapshotResponse(true, info.size.width, info.size.height, byteCount);
    } catch (e) {
      throw new Error(`PixelMap info failed: ${String(e)}`);
    } finally {
      this.releasePixelMap(pixelMap);
    }
  }

  async captureWebview(
    id: string,
    callContext: BridgeCallContext,
  ): Promise<WebviewCaptureResponse> {
    const entry = await this.controllerEntry(id, callContext);
    const controller = entry.data.controller;
    const pixelMap = await this.snapshotPixelMap(controller);
    try {
      const info = pixelMap.getImageInfoSync();
      const packer = image.createImagePacker();
      try {
        // quality is REQUIRED by PackingOption in the API 12 typings even for PNG.
        const packOptions: image.PackingOption = { format: "image/png", quality: 100 };
        const arrayBuffer = await packer.packing(pixelMap, packOptions);
        if (!arrayBuffer || arrayBuffer.byteLength === 0) {
          throw new Error("ImagePacker produced empty PNG buffer");
        }
        // base64 (not raw bytes) 鈥?a Vec<u8> in a napi object would cross the bridge as
        // Array<number>, inflating a multi-hundred-KB PNG ~8x in memory.
        const pngBase64 = buffer.from(arrayBuffer).toString("base64");
        return new WebviewCaptureResponse(pngBase64, info.size.width, info.size.height);
      } catch (e) {
        console.error(`[WebviewPlugin] PNG packing failed: ${String(e)}`);
        throw e as Error;
      } finally {
        try {
          packer.release();
        } catch (_packerErr) {
          // best-effort release
        }
      }
    } catch (e) {
      throw new Error(`capture-webview failed: ${String(e)}`);
    } finally {
      this.releasePixelMap(pixelMap);
    }
  }

  async pickColor(
    id: string,
    x: number,
    y: number,
    callContext: BridgeCallContext,
  ): Promise<WebviewPickColorResponse> {
    const entry = await this.controllerEntry(id, callContext);
    const controller = entry.data.controller;
    const pixelMap = await this.snapshotPixelMap(controller);
    try {
      const info = pixelMap.getImageInfoSync();
      if (x < 0 || y < 0 || x >= info.size.width || y >= info.size.height) {
        throw new Error(
          `pick-color coordinates (${x}, ${y}) out of captured bounds ` +
            `${info.size.width}x${info.size.height}`,
        );
      }
      // readPixels always writes BGRA_8888 bytes regardless of the PixelMap's own format.
      // The caller provides the destination buffer; readPixels writes into it and returns void.
      const area: image.PositionArea = {
        pixels: new ArrayBuffer(4),
        offset: 0,
        stride: 4,
        region: { x, y, size: { width: 1, height: 1 } },
      };
      await pixelMap.readPixels(area);
      const bgra = new Uint8Array(area.pixels);
      return new WebviewPickColorResponse(bgra[2], bgra[1], bgra[0], bgra[3]);
    } catch (e) {
      throw new Error(`pick-color failed: ${String(e)}`);
    } finally {
      this.releasePixelMap(pixelMap);
    }
  }

  private releasePixelMap(pixelMap: image.PixelMap): void {
    try {
      pixelMap.release();
    } catch (_releaseErr) {
      // best-effort release
    }
  }

  /**
   * Wraps the callback-based webPageSnapshot API in a Promise with retries + timeout and
   * resolves with the live PixelMap. The CALLER owns the PixelMap and must release() it
   * after consuming it. Ported from the legacy DefaultWebview.ets implementation.
   */
  private snapshotPixelMap(controller: webview.WebviewController): Promise<image.PixelMap> {
    const snapshotPromise = new Promise<image.PixelMap>((resolve, reject) => {
      let settled = false;
      const timeoutId = setTimeout(() => {
        if (!settled) {
          settled = true;
          reject(new Error("webPageSnapshot timed out after 10s"));
        }
      }, 10000);

      const done = (fn: () => void) => {
        if (!settled) {
          settled = true;
          clearTimeout(timeoutId);
          fn();
        }
      };

      const attempt = (retriesLeft: number): void => {
        if (settled) return;
        try {
          controller.webPageSnapshot(
            { id: "snapshot" },
            (error: BusinessError, result: webview.SnapshotResult) => {
              if (error) {
                if (retriesLeft > 0) {
                  console.warn(
                    `[WebviewPlugin] webPageSnapshot retry (${retriesLeft} left): ${error.message}`,
                  );
                  setTimeout(() => attempt(retriesLeft - 1), 500);
                } else {
                  console.error(
                    `[WebviewPlugin] webPageSnapshot failed: ${error.code} - ${error.message}`,
                  );
                  done(() =>
                    reject(new Error(`webPageSnapshot failed: ${error.code} - ${error.message}`)),
                  );
                }
                return;
              }
              if (!result || result.status !== true || !result.imagePixelMap) {
                console.error("[WebviewPlugin] webPageSnapshot returned empty or failed result");
                done(() => reject(new Error("webPageSnapshot returned empty or failed result")));
                return;
              }
              if (settled) {
                // A late success racing the 10s timeout: nobody will consume this
                // PixelMap 鈥?release it instead of leaking it.
                this.releasePixelMap(result.imagePixelMap);
                return;
              }
              const pixelMap = result.imagePixelMap;
              done(() => resolve(pixelMap));
            },
          );
        } catch (e) {
          if (retriesLeft > 0) {
            console.warn(
              `[WebviewPlugin] webPageSnapshot exception (${retriesLeft} left): ${String(e)}`,
            );
            setTimeout(() => attempt(retriesLeft - 1), 500);
          } else {
            console.error(`[WebviewPlugin] webPageSnapshot exception: ${String(e)}`);
            done(() => reject(new Error(`webPageSnapshot exception: ${String(e)}`)));
          }
        }
      };

      // Initial delay + up to 3 retries with 500ms intervals
      setTimeout(() => attempt(3), 500);
    });

    return snapshotPromise;
  }

  async setUserAgent(id: string, userAgent: string, callContext: BridgeCallContext): Promise<void> {
    const entry = await this.controllerEntry(id, callContext);
    try {
      entry.data.controller.setCustomUserAgent(userAgent);
    } catch (error) {
      throw new Error(`Unable to set WebView user agent: ${String(error)}`);
    }
  }

  /**
   * Merges custom-protocol names into the WebView's live https intercept protocol set. The set is
   * deduplicated. Subsequent `onInterceptRequest` callbacks matching `https://<protocol>.localhost/`
   * will dispatch through the `https-intercept` bridge event.
   */
  registerHttpsIntercept(id: string, protocols: string[]): boolean {
    const entry = this.entries.get(id);
    if (!entry) {
      return false;
    }
    for (const protocol of protocols) {
      if (typeof protocol === "string" && protocol.length > 0) {
        entry.data.httpsInterceptProtocols.add(protocol);
      }
    }
    return true;
  }

  setViewport(request: WebviewViewportRequest): boolean {
    const entry = this.entries.get(request.id);
    if (!entry) {
      return false;
    }
    entry.data.viewport = request;
    if (entry.containerNode !== null) {
      entry.containerNode.commonAttribute
        .position({ x: request.frame.x, y: request.frame.y })
        .width(request.frame.width)
        .height(request.frame.height);
    }
    entry.node.update(entry.data);
    this.syncSurfaceHitExclusions(entry);
    return true;
  }

  setBounds(id: string, x: number, y: number, width: number, height: number): boolean {
    const entry = this.entries.get(id);
    if (!entry) {
      return false;
    }
    // Per-component semantics (decision D2 full-geometry origin + the 200x200
    // cross-repo sentinel contract): width/height are applied just like x/y;
    // the pre-D2 behavior intentionally ignored them, which inflated every
    // child webview to the full container. A natural-layout webview (created
    // without explicit style.width/height) flips to explicit sizing when an
    // explicit width/height arrives, and stops following its parent container
    // on window resize, matching the desktop "set_bounds breaks auto-dock"
    // semantics.
    //
    // A component equal to WEBVIEW_BOUNDS_SENTINEL (i32::MIN) is "unspecified"
    // and keeps the webview's CURRENT geometry: the baseline is read from the
    // ArkTS-side actual layout: the style fields the builder chained (with the
    // build-time defaults: position 0, natural "100%"), never from a Rust-side
    // cached rect. Only the two partial-bounds arms of tauri-runtime-wry send
    // sentinel components (SetSize sentinels the position pair, SetPosition
    // the size pair); the auto-resize re-application arm never does - it
    // re-applies all four components with real geometry for an armed webview
    // and sends nothing for a natural-layout one. Where the Rust side has no
    // real geometry it may send its 200x200 default placeholder for a
    // component, and that still applies (only i32::MIN marks "leave the
    // current value untouched"). Auto-resize re-arming is Rust-side (issue
    // Eulogizethesun/tauri#244): disable parks the runtime rates and a later
    // enable restores them (or re-derives them from the wry bounds cache for
    // fully-explicit geometry), so the resize arm can be relied on again
    // after a disable-then-enable; the ArkTS side performs no rate
    // re-derivation of its own.
    const style = entry.data.style;
    const applyX = x !== WEBVIEW_BOUNDS_SENTINEL;
    const applyY = y !== WEBVIEW_BOUNDS_SENTINEL;
    const applyWidth = width !== WEBVIEW_BOUNDS_SENTINEL;
    const applyHeight = height !== WEBVIEW_BOUNDS_SENTINEL;
    // Skipped-axis baseline asymmetry (PR#55 review gate F5, disclosure only,
    // no behavior change): a skipped x/y falls back to 0 when the chained
    // style holds a string ("50%" collapses to 0), while a skipped
    // width/height passes the string style through (or null when absent).
    // The Rust wire always sends numbers for real components and sentinels
    // for unset ones, so the asymmetry is only reachable through a
    // hand-crafted invoke.
    const effectiveX = applyX ? x : typeof style.x === "number" ? style.x : 0;
    const effectiveY = applyY ? y : typeof style.y === "number" ? style.y : 0;
    const effectiveWidth = applyWidth ? width : (style.width ?? null);
    const effectiveHeight = applyHeight ? height : (style.height ?? null);
    // Only applied components persist into the style fields, so a later builder
    // re-run converges to the same geometry and a skipped natural-layout size
    // stays absent (no invented explicit px).
    if (applyX) {
      style.x = x;
    }
    if (applyY) {
      style.y = y;
    }
    if (applyWidth) {
      style.width = width;
    }
    if (applyHeight) {
      style.height = height;
    }
    // The modifier is the actual refresh driver (BuilderNode.update does not
    // refresh chained attributes, ohos-constraints section4.1); node.update stays for
    // the non-geometry attributes the builder re-run owns (visibility, colors).
    // Underlay hit-test region (main #132): keep the underlay bounds in sync
    // with explicit geometry; sentinel components are not finite and skip.
    if (
      entry.data.mountedUnderlay &&
      Number.isFinite(x) &&
      Number.isFinite(y) &&
      Number.isFinite(width) &&
      Number.isFinite(height) &&
      width > 0 &&
      height > 0
    ) {
      entry.data.underlayBounds = { x, y, width, height };
    }
    entry.node.update(entry.data);
    this.syncSurfaceHitExclusions(entry);
    entry.data.geometryModifier.applyGeometry(
      applyX || applyY ? effectiveX : null,
      applyX || applyY ? effectiveY : null,
      effectiveWidth,
      effectiveHeight,
    );
    hilog.info(
      0x1999,
      "WebviewSurface",
      "setBounds: id=%{public}s x=%{public}s y=%{public}s w=%{public}s h=%{public}s " +
        "(per-component; keep = sentinel i32::MIN)",
      id,
      applyX ? String(x) : "keep",
      applyY ? String(y) : "keep",
      applyWidth ? String(width) : "keep",
      applyHeight ? String(height) : "keep",
    );
    return true;
  }


  setCookie(url: string, value: string, incognito: boolean = false): boolean {
    try {
      if (deviceInfo.sdkApiVersion >= 14) {
        webview.WebCookieManager.configCookieSync(url, value, incognito, true);
      } else {
        webview.WebCookieManager.configCookieSync(url, value, incognito);
      }
      return true;
    } catch (error) {
      console.error("WebView set-cookie failed: " + String(error));
      return false;
    }
  }

  async printPdf(id: string, path: string, callContext: BridgeCallContext): Promise<boolean> {
    // The temp PDF at `path` is created by the caller (wry create_pdf) before this runs.
    // Clean it up on every exit path so it doesn't leak in the sandbox cache (mirrors
    // DefaultWebview.ets printPage cleanup). 'succeed' delays deletion because the
    // spooler reads the file asynchronously after the dialog resolves.
    const cleanup = (): void => {
      try {
        fileIo.unlinkSync(path);
      } catch (_e) {
        /* temp PDF cleanup; ignore if already gone */
      }
    };
    const ctx = callContext.abilityContext;
    if (!ctx) {
      hilog.error(PRINT_LOG_DOMAIN, PRINT_LOG_TAG, "printPdf: abilityContext missing");
      cleanup();
      return false;
    }
    // C5/R3 #23 pending check: a second concurrent printPdf on the same webview
    // would overwrite this webview's activePrintTasks entry — the only strong
    // reference to the first PrintTask — so the framework would unregister the
    // first task's callbacks and its terminal event (and print-state
    // notification) would never arrive. One in-flight print per webview; the
    // entry clears on the first terminal state (or on webview removal).
    if (activePrintTasks.has(id)) {
      hilog.warn(
        PRINT_LOG_DOMAIN,
        PRINT_LOG_TAG,
        "printPdf: a print task is already pending for webview %{public}s; refusing concurrent print",
        id,
      );
      cleanup();
      return false;
    }
    try {
      // 1) Dynamically request PRINT permission. PRINT is system_grant
      // (normal, since API 10) — granted at install, so requestPermissionsFromUser
      // returns immediately with no runtime dialog (this step is a defensive
      // guard, effectively a no-op on current SDKs). The grant check below is
      // still honored: undgranted → print fails.
      const atManager = abilityAccessCtrl.createAtManager();
      const permResult = await atManager.requestPermissionsFromUser(ctx, ["ohos.permission.PRINT"]);
      const granted =
        Array.isArray(permResult.authResults) &&
        permResult.authResults.length > 0 &&
        permResult.authResults[0] === 0;
      if (!granted) {
        hilog.warn(PRINT_LOG_DOMAIN, PRINT_LOG_TAG, "printPdf: PRINT permission denied");
        cleanup();
        return false;
      }

      // 2) Bare sandbox path 鈫?file:// URI (print files overload requires a file URI array).
      const fileUriStr = fileUri.getUriFromPath(path);
      if (!fileUriStr) {
        hilog.error(
          PRINT_LOG_DOMAIN,
          PRINT_LOG_TAG,
          "printPdf: getUriFromPath returned empty for %{public}s",
          path,
        );
        cleanup();
        return false;
      }

      // 3) Call the official API: print.print(files, context) returns Promise<PrintTask>.
      // Static named import from @kit.BasicServicesKit (API 12 / SDK 5.0.0, 2in1 supported).
      // The prior dynamic import("@ohos.print") resolved printMod.print to a non-function 鈥?      // the kit-level named export `print` is the correct entrypoint per Huawei docs.
      const task: print.PrintTask = await print.print([fileUriStr], ctx);
      if (!task) {
        hilog.error(PRINT_LOG_DOMAIN, PRINT_LOG_TAG, "printPdf: print() returned no PrintTask");
        cleanup();
        return false;
      }

      // 4) Listen for PrintTask events. Each .on is individually try/caught so a missing
      // event on some SDK level doesn't prevent the confirmed ones (succeed/fail) from
      // registering. Official event set: succeed / fail / cancel / block ('block' means
      // the printer is blocked 鈥?offline/out-of-paper 鈥?NOT "dialog shown", so it stays
      // silent in the normal flow). Each terminal state is also forwarded to Rust via
      // the "print-state" bridge event (best-effort 鈥?see notifyPrintState), so the app
      // can observe the print outcome.
      // The task is kept in activePrintTasks: if the only reference were this local,
      // GC after printPdf returns would unregister the framework callback and no
      // terminal event would ever be delivered.
      if (typeof task.on === "function") {
        try {
          task.on("succeed", () => {
            hilog.info(PRINT_LOG_DOMAIN, PRINT_LOG_TAG, "PrintTask 'succeed': job submitted");
            notifyPrintState(this.pluginContext, id, "succeed");
            // Owner-checked removal: a concurrently-rejected task's listeners
            // stay registered (see the overlap note below), and ITS terminal
            // event must never clear the slot held by the task that WON the
            // overlap — only the current holder deletes.
            if (activePrintTasks.get(id) === task) {
              activePrintTasks.delete(id);
            }
            // The spooler reads the temp PDF asynchronously after job submission; deleting
            // immediately would abort the print. Delay cleanup so the file survives the read.
            setTimeout(cleanup, 10000);
          });
        } catch (e) {
          hilog.warn(
            PRINT_LOG_DOMAIN,
            PRINT_LOG_TAG,
            "PrintTask 'succeed' registration failed: %{public}s",
            String(e),
          );
        }
        try {
          // The 'fail' callback is Callback<void> in the SDK typings — no error
          // payload in the official contract. Keep the handler zero-arg so it
          // type-checks on every API level (an err-typed handler also
          // mis-forwarded the literal "undefined" string as the message).
          task.on("fail", () => {
            hilog.error(PRINT_LOG_DOMAIN, PRINT_LOG_TAG, "PrintTask 'fail': print job failed");
            notifyPrintState(this.pluginContext, id, "fail");
            // Owner-checked removal — see the 'succeed' handler note.
            if (activePrintTasks.get(id) === task) {
              activePrintTasks.delete(id);
            }
            cleanup();
          });
        } catch (e) {
          hilog.warn(
            PRINT_LOG_DOMAIN,
            PRINT_LOG_TAG,
            "PrintTask 'fail' registration failed: %{public}s",
            String(e),
          );
        }
        try {
          task.on("cancel", () => {
            hilog.info(PRINT_LOG_DOMAIN, PRINT_LOG_TAG, "PrintTask 'cancel': user cancelled");
            notifyPrintState(this.pluginContext, id, "cancel");
            // Owner-checked removal — see the 'succeed' handler note.
            if (activePrintTasks.get(id) === task) {
              activePrintTasks.delete(id);
            }
            cleanup();
          });
        } catch (e) {
          hilog.warn(
            PRINT_LOG_DOMAIN,
            PRINT_LOG_TAG,
            "PrintTask 'cancel' registration failed: %{public}s",
            String(e),
          );
        }
        try {
          task.on("block", () => {
            hilog.info(PRINT_LOG_DOMAIN, PRINT_LOG_TAG, "PrintTask 'block': printer blocked");
            notifyPrintState(this.pluginContext, id, "block");
          });
        } catch (e) {
          hilog.warn(
            PRINT_LOG_DOMAIN,
            PRINT_LOG_TAG,
            "PrintTask 'block' registration failed: %{public}s",
            String(e),
          );
        }
        if (activePrintTasks.has(id)) {
          // Narrow racy overlap: a concurrent printPdf for the same webview
          // passed the pending check above and set its task while this call was
          // still awaiting print(). Keep the first entry (its terminal events
          // stay deliverable — this task's listeners are still registered, but
          // their owner-checked removal can never clear the first task's slot);
          // this task's strong ref is dropped here, so its terminal events may
          // never fire — attributed in the log.
          hilog.warn(
            PRINT_LOG_DOMAIN,
            PRINT_LOG_TAG,
            "printPdf: concurrent print task already held for webview %{public}s; keeping the first task, this job's terminal events may be lost",
            id,
          );
        } else {
          activePrintTasks.set(id, task);
          hilog.info(
            PRINT_LOG_DOMAIN,
            PRINT_LOG_TAG,
            "PrintTask listeners registered (succeed/fail/cancel/block), task held",
          );
        }
      } else {
        hilog.warn(PRINT_LOG_DOMAIN, PRINT_LOG_TAG, "printPdf: PrintTask has no .on method");
      }

      // 5) PrintTask obtained 鈫?framework will raise the dialog; no longer unconditionally true.
      // Safety-net cleanup: terminal states (cancel/fail/succeed) should fire and clean up, but
      // some dialog-dismiss paths on OHOS have been observed to not deliver any terminal event,
      // leaking the temp PDF AND leaving the pending slot set — which would make printPdf reject
      // every later print for this webview (issue #23 regression). The 120s unconditional net
      // clears BOTH (the slot removal is owner-checked: this timer belongs to the task that
      // armed it, so it can never clear a concurrent winner's slot) without racing the spooler
      // (succeed's 10s delay is shorter and runs first; idempotent unlink is safe twice).
      setTimeout(() => {
        if (activePrintTasks.get(id) === task) {
          activePrintTasks.delete(id);
        }
        cleanup();
      }, 120000);
      hilog.info(PRINT_LOG_DOMAIN, PRINT_LOG_TAG, "printPdf: PrintTask created, dialog pending");
      return true;
    } catch (error) {
      hilog.error(PRINT_LOG_DOMAIN, PRINT_LOG_TAG, "printPdf failed: %{public}s", String(error));
      cleanup();
      return false;
    }
  }

  setWebDebuggingAccess(enabled: boolean): boolean {
    try {
      setWebDebuggingAccessIfAvailable(enabled);
      return true;
    } catch (error) {
      console.error("WebView set-web-debugging-access failed: " + String(error));
      return false;
    }
  }

  private retireNativeEntry(entry: WebviewEntry, cleanup?: BridgePluginHookContext): void {
    entry.data.nativeActive = false;
    entry.data.nativeEpoch++;
    entry.failController("Native WebView retired");
    if (entry.data.resizeDebounceTimer) {
      clearTimeout(entry.data.resizeDebounceTimer);
      entry.data.resizeDebounceTimer = 0;
    }
    const context = cleanup ?? this.pluginContext;
    let failure: Error | undefined;
    // Remove declarations while the Ability target is still live. Retiring the
    // native edge then closes the dispatch guard and releases the retained owner.
    if (entry.data.nativeControllerAttached) {
      try {
        const receipt: NativeControllerEvent = {
          id: entry.data.id,
          targetId: entry.data.nativeTarget!,
          nativeTag: entry.data.nativeTag,
        };
        const response = context.invokeNativeSync(
          "native-controller-removed",
          "ohos.webview.NativeControllerEvent",
          EVENT_ACKNOWLEDGEMENT_TYPE,
          receipt,
        ) as BridgeAcknowledgement;
        if (response?.accepted !== true) {
          throw new Error("Native controller removal rejected");
        }
        entry.data.nativeControllerAttached = false;
      } catch (error) {
        failure = new Error(String(error));
      }
    }
    if (!failure && entry.data.nativeAttached) {
      try {
        const response = context.invokeNativeSync(
          "native-node-retiring",
          "ohos.node.NativeNodeRetiring",
          "ohos.node.Acknowledgement",
          new NativeNodeRetiringPayload(entry.data.nativeTarget!),
        ) as BridgeAcknowledgement;
        if (response?.accepted !== true) {
          throw new Error("Native WebView retirement rejected");
        }
        entry.data.nativeAttached = false;
      } catch (error) {
        failure ??= new Error(String(error));
      }
    }
    if (failure) {
      failedNativeRetirements.add(entry);
      throw failure;
    }
    try {
      entry.data.controller.stop();
    } catch {}
  }

  retireNative(cleanup: BridgePluginHookContext): void {
    this.disposed = true;
    let firstError: Error | undefined;
    for (const entry of this.entries.values()) {
      if (entry.data.nativeTarget !== null) {
        try {
          this.retireNativeEntry(entry, cleanup);
        } catch (error) {
          firstError = firstError ?? new Error(String(error));
        }
      }
    }
    if (firstError) {
      throw firstError;
    }
  }

  async updateDocumentOptions(
    options: DocumentOptionsRequest,
    context: BridgeCallContext,
  ): Promise<void> {
    const entry = await this.controllerEntry(options.id, context);
    this.assertCurrentEntry(options.id, entry, context);
    const previousJavascript = entry.data.javascriptEnabled;
    const previousScripts = entry.data.initializationScripts;
    if (options.javascriptEnabled != null) {
      entry.data.javascriptEnabled = options.javascriptEnabled;
    }
    if (options.initializationScripts != null) {
      entry.data.initializationScripts = options.initializationScripts;
    }
    try {
      entry.node.update(entry.data);
    } catch (error) {
      entry.data.javascriptEnabled = previousJavascript;
      entry.data.initializationScripts = previousScripts;
      throw new Error(String(error));
    }
    this.assertCurrentEntry(options.id, entry, context);
  }

  async configureNative(
    settings: NativeWebviewSettings,
    context: BridgeCallContext,
  ): Promise<void> {
    const entry = await this.controllerEntry(settings.id, context);
    if (entry.data.nativeTarget === null) {
      throw new Error("Controller is not natively embedded");
    }
    entry.data.nativeSettings = settings;
    entry.data.controller.setScrollable(settings.scrollEnabled);
  }

  async navigateNative(id: string, action: string, context: BridgeCallContext): Promise<void> {
    const entry = await this.controllerEntry(id, context);
    if (action === "go-back") {
      if (entry.data.controller.accessBackward()) {
        entry.data.controller.backward();
      }
    } else if (action === "go-forward") {
      if (entry.data.controller.accessForward()) {
        entry.data.controller.forward();
      }
    } else {
      entry.data.controller.stop();
    }
  }

  async canGoBack(id: string, context: BridgeCallContext): Promise<boolean> {
    const entry = await this.controllerEntry(id, context);
    return Boolean(entry.data.controller.accessBackward());
  }

  async canGoForward(id: string, context: BridgeCallContext): Promise<boolean> {
    const entry = await this.controllerEntry(id, context);
    return Boolean(entry.data.controller.accessForward());
  }

  async dispose(detachNodes: boolean = true, cleanup?: BridgePluginHookContext): Promise<void> {
    this.disposed = true;
    let firstError: Error | undefined;
    if (cleanup) {
      try {
        this.retireNative(cleanup);
      } catch (error) {
        firstError = new Error(String(error));
      }
    }
    await Promise.allSettled(Array.from(this.nativeOperations.values()));
    const results = await Promise.allSettled(
      Array.from(this.entries.keys()).map((id: string) =>
        this.removeEntry(id, undefined, detachNodes, cleanup),
      ),
    );
    if (firstError) {
      throw firstError;
    }
    for (const result of results) {
      if (result.status === "rejected") {
        throw new Error(String(result.reason));
      }
    }
  }

  private assertActive(): void {
    if (this.disposed) {
      throw new Error("WebView surface is already disposed");
    }
  }

  private async controllerEntry(id: string, callContext: BridgeCallContext): Promise<WebviewEntry> {
    this.assertActive();
    this.assertCallActive(callContext);
    const entry = this.entries.get(id);
    if (!entry) {
      throw new Error(`Unknown WebView controller '${id}'`);
    }
    await entry.waitForController(callContext.onCancel);
    this.assertCurrentEntry(id, entry, callContext);
    return entry;
  }

  private assertCurrentEntry(
    id: string,
    entry: WebviewEntry,
    callContext: BridgeCallContext,
  ): void {
    this.assertActive();
    this.assertCallActive(callContext);
    if (
      this.entries.get(id) !== entry ||
      (entry.data.nativeTarget !== null && !entry.data.nativeActive)
    ) {
      throw new Error(`WebView controller '${id}' was retired or replaced`);
    }
  }

  private assertCallActive(callContext: BridgeCallContext): void {
    if (!callContext.isActive()) {
      throw new Error("Bridge call is no longer active");
    }
  }
}

export class WebviewPlugin extends AsyncPluginBase {
  readonly id = "ohos.webview";
  readonly requires: BridgeContextRequirement[] = ["ui-context"];
  private surface?: WebviewSurface;

  override onInstall(_context: BridgePluginHookContext): void {
    this.surface = new WebviewSurface(this.getContext());
  }

  override async onLifecycle(
    event: BridgeLifecycleEvent,
    context: BridgePluginHookContext,
  ): Promise<void> {
    if (event.kind === "ui-context-destroy") {
      // BridgeHost already detached this module's component and owns its node-tree cleanup.
      const surface = this.surface;
      this.surface = undefined;
      await surface?.dispose(false, context);
      return;
    }
    if (event.kind === "ui-context-ready" && this.surface === undefined) {
      this.surface = new WebviewSurface(this.getContext());
    }
  }

  async invokeAsync(
    action: string,
    payload: BridgeTypedValue,
    context: BridgeCallContext,
  ): Promise<BridgeTypedValue> {
    if (!context.isActive()) {
      throw new Error("Bridge session is no longer active");
    }
    const surface = this.requireSurface();
    if (action === "set-pointer-events") {
      const request = parsePointerEvents(payload);
      await surface.setPointerEvents(request.id, request.enabled, context);
      return { typeName: ACKNOWLEDGEMENT_TYPE, value: new BridgeAcknowledgement(true) };
    }
    if (
      action === "default-cookies" ||
      action === "default-clear-cookies" ||
      action === "default-clear-resource-cache" ||
      action === "default-clear-web-storage" ||
      action === "default-clear-http-auth"
    ) {
      if (
        payload.typeName !== "ohos.webview.DefaultStoreRequest" ||
        !payload.value ||
        typeof payload.value !== "object"
      ) {
        throw new Error("Default store requires ohos.webview.DefaultStoreRequest");
      }
      const storePayload = payload.value as WebviewDefaultStorePayload;
      const incognito = storePayload.incognito === true;
      ensureWebEngineInitialized(context);
      if (action === "default-cookies") {
        return {
          typeName: "ohos.webview.CookiesResponse",
          value: await surface.cookiesDetails("", context, incognito),
        };
      }
      if (action === "default-clear-cookies") {
        await surface.clearCookies("", context, incognito);
      } else if (action === "default-clear-resource-cache") {
        if (incognito) {
          throw new Error("Incognito resource cache deletion is not supported separately");
        }
        if (deviceInfo.sdkApiVersion < 18) {
          throw new Error("Default resource cache deletion requires API 18");
        }
        webview.WebviewController.removeAllCache(true);
      } else if (action === "default-clear-web-storage") {
        webview.WebStorage.deleteAllData(incognito);
      } else {
        if (incognito) {
          throw new Error("Incognito HTTP auth deletion is not supported separately");
        }
        webview.WebDataBase.deleteHttpAuthCredentials();
      }
      if (!context.isActive()) {
        throw new Error("Default store operation was cancelled");
      }
      return { typeName: ACKNOWLEDGEMENT_TYPE, value: new WebviewAcceptedResponse(true) };
    }
    if (action === "create-native") {
      if (
        payload.typeName !== NATIVE_CREATE_REQUEST_TYPE ||
        !payload.value ||
        typeof payload.value !== "object"
      ) {
        throw new Error("create-native requires ohos.webview.NativeCreateRequest");
      }
      const native = payload.value as NativeCreatePayload;
      if (
        !Number.isInteger(native.targetId) ||
        native.targetId <= 0 ||
        native.targetId > 0xffffffff
      ) {
        throw new Error("Invalid native WebView target");
      }
      const create = ensureCreatePayload(
        parseCreatePayload({ typeName: CREATE_REQUEST_TYPE, value: native.webview }),
      );
      if (create.parentHandle != null || create.windowId != null) {
        throw new Error("Native WebView cannot override ArkTS parent/window");
      }
      const settings = parseNativeSettings(native.settings);
      if (settings.id !== create.id) {
        throw new Error("Native settings controller ID mismatch");
      }
      await surface.create(create, context, native.targetId, settings);
      if (!context.isActive()) {
        throw new Error("Session closed while creating native WebView");
      }
      return { typeName: CREATE_RESPONSE_TYPE, value: new WebviewCreatedResponse(create.id) };
    }
    if (action === "update-document-options") {
      await surface.updateDocumentOptions(parseDocumentOptions(payload), context);
      return { typeName: ACKNOWLEDGEMENT_TYPE, value: new WebviewAcceptedResponse(true) };
    }
    if (action === "configure-native") {
      if (payload.typeName !== "ohos.webview.NativeSettings") {
        throw new Error("configure-native requires ohos.webview.NativeSettings");
      }
      await surface.configureNative(
        parseNativeSettings(payload.value as NativeWebviewSettings),
        context,
      );
      return { typeName: ACKNOWLEDGEMENT_TYPE, value: new WebviewAcceptedResponse(true) };
    }
    if (action === "create") {
      const createPayload = ensureCreatePayload(parseCreatePayload(payload));
      await surface.create(
        createPayload,
        context,
        null,
        null,
        createPayload.nativeKeyboard === true,
      );
      if (!context.isActive()) {
        throw new Error(
          "Bridge session is no longer active after WebView controller initialization",
        );
      }
      return {
        typeName: CREATE_RESPONSE_TYPE,
        value: new WebviewCreatedResponse(createPayload.id),
      };
    }

    if (action === "evaluate-script") {
      const scriptPayload = parseScriptPayload(payload);
      const result = await surface.evaluateScript(scriptPayload.id, scriptPayload.script, context);
      return {
        typeName: SCRIPT_RESPONSE_TYPE,
        value: new WebviewScriptResponse(result),
      };
    }

    if (action === "evaluate-async-script") {
      const scriptPayload = parseScriptPayload(payload);
      return {
        typeName: ASYNC_SCRIPT_RESPONSE_TYPE,
        value: await surface.evaluateAsyncScript(
          scriptPayload.id,
          scriptPayload.script,
          context,
          scriptPayload.timeoutMs,
        ),
      };
    }

    if (action === "restore-state") {
      const request = parseRestoreStatePayload(payload);
      return {
        typeName: BOOLEAN_RESPONSE_TYPE,
        value: new WebviewBooleanResponse(
          await surface.restoreState(request.id, request.stateBase64, context),
        ),
      };
    }

    if (action === "set-audio-muted") {
      const request = parseAudioMutedPayload(payload);
      await surface.setAudioMuted(request.id, request.muted, context);
      return {
        typeName: ACKNOWLEDGEMENT_TYPE,
        value: new WebviewAcceptedResponse(true),
      };
    }

    if (action === "resolve-download") {
      const request = parseResolveDownloadPayload(payload);
      return {
        typeName: ACKNOWLEDGEMENT_TYPE,
        value: new WebviewAcceptedResponse(surface.resolveDownload(request)),
      };
    }

    if (action === "resolve-permission-request") {
      const request = parseResolvePermissionPayload(payload);
      return {
        typeName: ACKNOWLEDGEMENT_TYPE,
        value: new WebviewAcceptedResponse(surface.resolvePermissionRequest(request)),
      };
    }

    if (action === "resolve-http-auth") {
      const request = parseResolveHttpAuthPayload(payload);
      return {
        typeName: ACKNOWLEDGEMENT_TYPE,
        value: new WebviewAcceptedResponse(surface.resolveHttpAuth(request)),
      };
    }

    if (action === "resolve-ssl-error") {
      const request = parseResolveSslErrorPayload(payload);
      return {
        typeName: ACKNOWLEDGEMENT_TYPE,
        value: new WebviewAcceptedResponse(surface.resolveSslError(request)),
      };
    }

    if (action === "create-pdf") {
      const request = parsePrintRequest(payload);
      const success = await surface.createPdf(
        request.id,
        request.path,
        request.pdfConfig ?? null,
        context,
      );
      return {
        typeName: PRINT_RESPONSE_TYPE,
        value: new WebviewPrintResponse(success),
      };
    }

    if (action === "web-page-snapshot") {
      const request = parseSnapshotRequest(payload);
      const result = await surface.webPageSnapshot(request.id, context);
      return {
        typeName: SNAPSHOT_RESPONSE_TYPE,
        value: result,
      };
    }

    if (action === "set-user-agent") {
      const request = parseUserAgentRequest(payload);
      await surface.setUserAgent(request.id, request.userAgent, context);
      return {
        typeName: ACKNOWLEDGEMENT_TYPE,
        value: new WebviewAcceptedResponse(true),
      };
    }

    if (action === "register-https-intercept") {
      if (
        payload.typeName !== REGISTER_HTTPS_INTERCEPT_REQUEST_TYPE ||
        payload.value === null ||
        typeof payload.value !== "object"
      ) {
        throw new Error(
          `ohos.webview.register-https-intercept requires bridge type ${REGISTER_HTTPS_INTERCEPT_REQUEST_TYPE}`,
        );
      }
      const request = payload.value as WebviewRegisterHttpsInterceptPayload;
      if (!request?.id?.trim()) {
        throw new Error("WebView register-https-intercept id must not be empty");
      }
      if (!Array.isArray(request.protocols)) {
        throw new Error("WebView register-https-intercept protocols must be an array");
      }
      const accepted = surface.registerHttpsIntercept(request.id, request.protocols);
      return {
        typeName: ACKNOWLEDGEMENT_TYPE,
        value: new WebviewAcceptedResponse(accepted),
      };
    }

    if (action === "set-cookie" || action === "default-set-cookie") {
      const requestType =
        action === "set-cookie" ? SET_COOKIE_REQUEST_TYPE : "ohos.webview.DefaultSetCookieRequest";
      if (
        payload.typeName !== requestType ||
        payload.value === null ||
        typeof payload.value !== "object"
      ) {
        throw new Error(`ohos.webview.${action} requires bridge type ${requestType}`);
      }
      const request = payload.value as WebviewSetCookieRequest;
      if (action === "set-cookie" && !request?.id?.trim()) {
        throw new Error("WebView set-cookie id must not be empty");
      }
      if (typeof request.url !== "string" || !request.url.trim()) {
        throw new Error("WebView set-cookie url must be a non-empty string");
      }
      if (typeof request.value !== "string") {
        throw new Error("WebView set-cookie value must be a string");
      }
      if (action === "default-set-cookie") {
        ensureWebEngineInitialized(context);
      }
      const accepted =
        action === "default-set-cookie"
          ? surface.setCookie(request.url, request.value, request.incognito === true)
          : surface.setCookieFor(request.id, request.url, request.value);
      return {
        typeName: ACKNOWLEDGEMENT_TYPE,
        value: new WebviewAcceptedResponse(accepted),
      };
    }

    if (action === "print") {
      const request = parsePrintRequest(payload);
      const accepted = await surface.printPdf(request.id, request.path, context);
      return {
        typeName: ACKNOWLEDGEMENT_TYPE,
        value: new WebviewAcceptedResponse(accepted),
      };
    }

    if (action === "set-viewport") {
      if (
        payload.typeName !== "ohos.webview.ViewportRequest" ||
        payload.value === null ||
        typeof payload.value !== "object"
      ) {
        throw new Error("set-viewport requires ohos.webview.ViewportRequest");
      }
      const request = payload.value as WebviewViewportRequest;
      if (
        typeof request.id !== "string" ||
        request.id.trim().length === 0 ||
        !validWebviewRegion(request.frame) ||
        request.frame.width === 0 ||
        request.frame.height === 0 ||
        !validWebviewRegion(request.clip) ||
        !Array.isArray(request.inputRegions) ||
        request.inputRegions.length > 256 ||
        !request.inputRegions.every((r: WebviewRegion): boolean => validWebviewRegion(r))
      ) {
        throw new Error("Invalid WebView viewport");
      }
      return {
        typeName: ACKNOWLEDGEMENT_TYPE,
        value: new WebviewAcceptedResponse(surface.setViewport(request)),
      };
    }

    const controllerPayload = parseControllerPayload(payload, action);
    if (!controllerPayload?.id?.trim()) {
      throw new Error("WebView controller id must not be empty");
    }
    let accepted = false;
    if (action === "get-url") {
      return {
        typeName: STRING_RESPONSE_TYPE,
        value: new WebviewStringResponse(await surface.getUrl(controllerPayload.id, context)),
      };
    } else if (action === "capture-webview") {
      return {
        typeName: CAPTURE_RESPONSE_TYPE,
        value: await surface.captureWebview(controllerPayload.id, context),
      };
    } else if (action === "pick-color") {
      if (
        typeof controllerPayload.x !== "number" ||
        typeof controllerPayload.y !== "number" ||
        !Number.isInteger(controllerPayload.x) ||
        !Number.isInteger(controllerPayload.y)
      ) {
        throw new Error("pick-color requires x and y as integers");
      }
      return {
        typeName: PICK_COLOR_RESPONSE_TYPE,
        value: await surface.pickColor(
          controllerPayload.id,
          controllerPayload.x,
          controllerPayload.y,
          context,
        ),
      };
    } else if (action === "load-url") {
      await surface.loadUrl(
        controllerPayload.id,
        requireControllerString(controllerPayload.url, "load-url.url"),
        controllerPayload.headers,
        context,
      );
      accepted = true;
    } else if (action === "load-html") {
      await surface.loadHtml(
        controllerPayload.id,
        requireControllerString(controllerPayload.html, "load-html.html"),
        context,
      );
      accepted = true;
    } else if (action === "set-zoom") {
      if (typeof controllerPayload.zoom !== "number" || !Number.isFinite(controllerPayload.zoom)) {
        throw new Error("set-zoom.zoom must be a finite number");
      }
      await surface.setZoom(controllerPayload.id, controllerPayload.zoom, context);
      accepted = true;
    } else if (action === "go-back" || action === "go-forward" || action === "stop-loading") {
      await surface.navigateNative(controllerPayload.id, action, context);
      accepted = true;
    } else if (action === "can-go-back") {
      return {
        typeName: BOOLEAN_RESPONSE_TYPE,
        value: new WebviewBooleanResponse(await surface.canGoBack(controllerPayload.id, context)),
      };
    } else if (action === "can-go-forward") {
      return {
        typeName: BOOLEAN_RESPONSE_TYPE,
        value: new WebviewBooleanResponse(
          await surface.canGoForward(controllerPayload.id, context),
        ),
      };
    } else if (action === "reload") {
      await surface.reload(controllerPayload.id, context);
      accepted = true;
    } else if (action === "reload-ignore-cache") {
      await surface.reloadIgnoreCache(controllerPayload.id, context);
      accepted = true;
    } else if (action === "serialize-state") {
      return {
        typeName: STATE_RESPONSE_TYPE,
        value: await surface.serializeState(controllerPayload.id, context),
      };
    } else if (action === "focus") {
      await surface.focus(controllerPayload.id, context);
      accepted = true;
    } else if (action === "cookies-with-url") {
      return {
        typeName: STRING_RESPONSE_TYPE,
        value: new WebviewStringResponse(
          await surface.cookiesWithUrl(
            controllerPayload.id,
            requireControllerString(controllerPayload.url, "cookies-with-url.url"),
            context,
          ),
        ),
      };
    } else if (action === "cookies-details") {
      return {
        typeName: "ohos.webview.CookiesResponse",
        value: await surface.cookiesDetails(controllerPayload.id, context),
      };
    } else if (action === "clear-cookies") {
      await surface.clearCookies(controllerPayload.id, context);
      accepted = true;
    } else if (action === "clear-all-browsing-data") {
      await surface.clearAllBrowsingData(controllerPayload.id, context);
      accepted = true;
    } else if (action === "set-visible") {
      if (typeof controllerPayload.visible !== "boolean") {
        throw new Error("set-visible.visible must be a boolean");
      }
      accepted = surface.setVisible(controllerPayload.id, controllerPayload.visible);
    } else if (action === "set-background-color") {
      if (!controllerPayload.color) {
        throw new Error("set-background-color.color must not be empty");
      }
      accepted = surface.setBackgroundColor(controllerPayload.id, controllerPayload.color);
    } else if (action === "set-bounds") {
      // All four components stay required on the wire; an unspecified component
      // arrives as WEBVIEW_BOUNDS_SENTINEL (i32::MIN), a normal number that the
      // per-component skip logic in setBounds consumes (200x200 cross-repo
      // sentinel contract with tauri-runtime-wry).
      if (
        typeof controllerPayload.x !== "number" ||
        typeof controllerPayload.y !== "number" ||
        typeof controllerPayload.width !== "number" ||
        typeof controllerPayload.height !== "number"
      ) {
        throw new Error("set-bounds requires x, y, width, and height as numbers");
      }
      accepted = surface.setBounds(
        controllerPayload.id,
        controllerPayload.x,
        controllerPayload.y,
        controllerPayload.width,
        controllerPayload.height,
      );
    } else if (action === "set-web-debugging-access") {
      if (typeof controllerPayload.visible !== "boolean") {
        throw new Error("set-web-debugging-access.visible must be a boolean");
      }
      accepted = surface.setWebDebuggingAccess(controllerPayload.visible);
    } else if (action === "remove") {
      accepted = await surface.remove(controllerPayload.id);
    } else {
      throw new Error(`Unsupported ohos.webview action '${action}'`);
    }
    return { typeName: ACKNOWLEDGEMENT_TYPE, value: new WebviewAcceptedResponse(accepted) };
  }

  override onClosing(context: BridgePluginHookContext): void {
    this.surface?.retireNative(context);
  }

  override async onDispose(context: BridgePluginHookContext): Promise<void> {
    const surface = this.surface;
    this.surface = undefined;
    await surface?.dispose(true, context);
  }

  private requireSurface(): WebviewSurface {
    const surface = this.surface;
    if (surface === undefined) {
      throw new Error(
        "WebView surface is not installed; the ohos.webview plugin requires ui-context readiness",
      );
    }
    return surface;
  }
}

declare class WebviewController extends webview.WebviewController {}
