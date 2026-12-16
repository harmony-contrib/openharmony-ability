import common from "@ohos.app.ability.common";
import { window, AttributeUpdater } from "@kit.ArkUI";
import { BuilderNode, FrameNode } from "@ohos.arkui.node";
import { UIContext } from "@ohos.arkui.UIContext";
import webview from "@ohos.web.webview";
import { RectShape } from "@ohos.arkui.shape";
import { hilog } from "@kit.PerformanceAnalysisKit";
import { deviceInfo } from "@kit.BasicServicesKit";
import { unifiedDataChannel, uniformTypeDescriptor, uniformDataStruct } from "@kit.ArkData";
import { NativeWebviewData } from "./NativeEmbedding";
import { WebviewAsyncEvaluator } from "./WebviewAsyncEval";
import {
  headersOf,
  nextBridgeRequestId,
  WebviewCreatePayload,
  WebviewDownloadStartResponse,
  WebviewEventOptions,
  WebviewRegion,
  WebviewStyle,
  WebviewViewportRequest,
} from "./WebviewContracts";
import { registerLiveWebviewController, unregisterLiveWebviewController } from "./WebviewEngine";
import {
  usesLegacyWebviewKeyboard,
  WebviewInitializationScript,
  webviewKeyboardScripts,
} from "./WebviewKeyboardPolicy";
import {
  NATIVE_KEY_INIT_SCRIPT,
  NATIVE_KEY_PROXY_NAME,
  NativeKeyJsProxy,
} from "./WebviewKeyForwarding";
import { handleWebviewFileSelector } from "./WebviewFileSelector";
import {
  handleWebviewAlert,
  handleWebviewBeforeUnload,
  handleWebviewConfirm,
  handleWebviewPrompt,
} from "./WebviewJsDialogs";
import { WebviewPendingHandlers } from "./WebviewPendingHandlers";
import { WebviewPointerEvents } from "./WebviewPointerEvents";

export interface ManagedWebview extends WebviewCreatePayload, NativeWebviewData {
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
  uiContext: UIContext;
  fallbackAbilityContext: common.UIAbilityContext;
  getHostWindow: () => window.Window;
  onWindowControllerAttached?: (controller: webview.WebviewController) => void;
  onFocusChanged?: (focused: boolean) => void;
  nativeNotify: (phase: string, message?: string, code?: number) => void;
  nativePageFinished: () => void;
  controller: WebviewController;
  nativeTag: string;
  /** Host module root FrameNode scoping the live-controller registry for `ohos.webview-sync`. */
  rootFrameNode: FrameNode;
  surfaceRetired: boolean;
  style: WebviewStyle;
  eventOptions: WebviewEventOptions;
  beginControllerAttach: () => boolean;
  notifyNativeControllerAttached: () => void;
  markControllerReady: () => void;
  failControllerAttach: (reason: string) => void;
  onNavigationRequest: (url: string) => boolean;
  onTitleChange: (title: string) => void;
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
  onFullScreenChange: (entering: boolean) => void;
  onNewWindow: (targetUrl: string, isAlert: boolean, isUserTrigger: boolean) => boolean;
  onShowNewWindow?: (controller: webview.WebviewController, url: string) => void;
  /** Retained from `onFullScreenEnter` so entry teardown can exit fullscreen cleanly. */
  fullScreenExitHandler: FullScreenExitHandler | null;
  mountParentHandle: number | null;
  mountedUnderlay: boolean;
  containerPositioned: boolean;
  mountedInPluginContext: boolean;
  measuredBounds?: WebviewRegion;
  onMeasuredBoundsChanged?: () => void;
  mountKey: string;
  resizeDebounceTimer: number;
  geometryModifier: WebviewGeometryModifier;
}

interface ControllerWaiter {
  resolve: () => void;
  reject: (reason: Error) => void;
}

export function webviewComponentId(data: ManagedWebview): string {
  return `__ability_webview_${data.id}`;
}

/**
 * Runtime geometry refresher for a webview's outer Stack wrapper.
 * Drives `position`/`width`/`height` and `mouseResponseRegion` directly on the native attribute.
 */
export class WebviewGeometryModifier extends AttributeUpdater<CommonAttribute> {
  initializeModifier(_instance: CommonAttribute): void {}

  applyGeometry(
    x: number | string | null,
    y: number | string | null,
    width: number | string | null,
    height: number | string | null,
  ): void {
    const attribute = this.attribute;
    if (!attribute) {
      return;
    }
    if (x !== null || y !== null) {
      attribute.position({ x: x ?? 0, y: y ?? 0 });
    }
    if (width !== null) {
      attribute.width(width);
    }
    if (height !== null) {
      attribute.height(height);
    }
  }

  applyHitRegion(regions: Rectangle[]): void {
    const attribute = this.attribute;
    if (!attribute) {
      return;
    }
    attribute.mouseResponseRegion(regions);
  }
}

export class WebviewEntry {
  readonly data: ManagedWebview;
  readonly node: BuilderNode<[ManagedWebview]>;
  readonly uiContext: UIContext;
  containerNode: FrameNode | null = null;
  releaseBlurCallback: (() => void) | null = null;
  private attaching = false;
  private attached = false;
  private removing = false;
  private controllerFailure: Error | null = null;
  private nativeReady: boolean;
  private controllerObserved = false;
  private readonly controllerWaiters: ControllerWaiter[] = [];
  private readonly removeListeners: Set<() => void> = new Set();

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

  isAttached(): boolean {
    return this.attached;
  }

  isRemoving(): boolean {
    return this.removing;
  }

  onRemove(listener: () => void): () => void {
    if (this.removing) {
      try {
        listener();
      } catch {}
      return (): void => {};
    }
    this.removeListeners.add(listener);
    return (): void => {
      this.removeListeners.delete(listener);
    };
  }

  markRemoving(): void {
    if (this.removing) {
      return;
    }
    this.removing = true;
    const listeners = Array.from(this.removeListeners);
    this.removeListeners.clear();
    for (const listener of listeners) {
      try {
        listener();
      } catch {}
    }
  }

  setBlurSubscription(release: () => void): void {
    this.releaseBlur();
    this.releaseBlurCallback = release;
  }

  releaseBlur(): void {
    const release = this.releaseBlurCallback;
    this.releaseBlurCallback = null;
    if (release !== null) {
      try {
        release();
      } catch {}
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
          if (settled) return;
          settled = true;
          unsubscribe();
          resolve();
        },
        reject: (reason: Error): void => {
          if (settled) return;
          settled = true;
          unsubscribe();
          reject(reason);
        },
      };
      this.controllerWaiters.push(waiter);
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

// ─── Viewport hit-test regions ───────────────────────────────────────────────

function viewportRegions(data: ManagedWebview): Rectangle[] {
  if (data.viewport === undefined) {
    return [{ x: 0, y: 0, width: "100%", height: "100%" }];
  }
  if (data.viewport.frame.width <= 0 || data.viewport.frame.height <= 0) {
    return [];
  }
  if (data.viewport.inputRegions.length === 0) {
    return [{ x: 0, y: 0, width: 0, height: 0 }];
  }
  return data.viewport.inputRegions.map(
    (r: WebviewRegion): Rectangle => ({ x: r.x, y: r.y, width: r.width, height: r.height }),
  );
}

export function wrapperViewportRegions(data: ManagedWebview): Rectangle[] {
  const viewport = data.viewport;
  if (viewport === undefined || data.containerPositioned) {
    return viewportRegions(data);
  }
  if (viewport.frame.width <= 0 || viewport.frame.height <= 0) {
    return [];
  }
  if (viewport.inputRegions.length === 0) {
    return [{ x: 0, y: 0, width: 0, height: 0 }];
  }
  const frameX = viewport.frame.x;
  const frameY = viewport.frame.y;
  return viewport.inputRegions.map(
    (r: WebviewRegion): Rectangle => ({
      x: r.x + frameX,
      y: r.y + frameY,
      width: r.width,
      height: r.height,
    }),
  );
}

// ─── Drag & UDMF helpers ─────────────────────────────────────────────────────

function stripDragScheme(raw: string): string {
  if (raw.startsWith("file://")) return raw.substring("file://".length);
  if (raw.startsWith("datashare://")) return raw.substring("datashare://".length);
  return raw;
}

function pathFromFileUrl(url: string): string {
  const raw = url.startsWith("file://") ? url.substring("file://".length) : url;
  try {
    return stripDragScheme(decodeURIComponent(raw));
  } catch {
    return stripDragScheme(raw);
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
  } catch {}
  return "";
}

function extractDragPaths(dragEvent: DragEvent): string[] {
  try {
    const ud: unifiedDataChannel.UnifiedData = dragEvent.getData();
    if (!ud) return [];
    const records: Array<unifiedDataChannel.UnifiedRecord> = ud.getRecords();
    if (!records || records.length === 0) return [];
    const uris: Array<string> = [];
    for (let i = 0; i < records.length; i++) {
      const uri = extractRecordUri(records[i]);
      if (uri.length > 0) uris.push(uri);
    }
    return uris;
  } catch {
    return [];
  }
}

function readDragX(dragEvent: DragEvent): number {
  try {
    return dragEvent.getX();
  } catch {
    return 0;
  }
}

function readDragY(dragEvent: DragEvent): number {
  try {
    return dragEvent.getY();
  } catch {
    return 0;
  }
}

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
    data.onDrop(readDragX(dragEvent), readDragY(dragEvent), extractDragPaths(dragEvent));
  }
}

function dispatchWebviewDragLeave(data: ManagedWebview, dragEvent: DragEvent): void {
  if (data.eventOptions.dragDrop === true) {
    data.onDragLeave(readDragX(dragEvent), readDragY(dragEvent));
  }
}

// ─── Shared Web component callback handlers ──────────────────────────────────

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
        if (s) suggestedName = s;
      } catch {}
      let guid = "";
      try {
        guid = event.getGuid();
      } catch {}
      if (!guid) guid = nextBridgeRequestId("dl");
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

function handleControllerAttached(data: ManagedWebview): void {
  if (data.surfaceRetired) return;
  if (!data.beginControllerAttach()) return;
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
    if (data.nativeTarget === null) {
      data.onWindowControllerAttached?.(data.controller as webview.WebviewController);
    }

    if (data.url) {
      data.controller.loadUrl(data.url, headersOf(data.headers));
    } else {
      data.controller.loadData(
        data.html ?? "",
        "text/html",
        "UTF-8",
        data.nativeTarget !== null ? (data.nativeSettings?.htmlBaseUrl ?? "about:blank") : " ",
        " ",
      );
    }
    data.markControllerReady();
    registerLiveWebviewController(
      data.rootFrameNode,
      data.id,
      data.controller as webview.WebviewController,
    );
  } catch (error) {
    const reason = `WebView '${data.id}' controller initialization failed: ${String(error)}`;
    console.error(reason);
    unregisterLiveWebviewController(data.rootFrameNode, data.id, data.controller);
    data.failControllerAttach(reason);
  }
}

function handleLoadIntercept(data: ManagedWebview, url: string): boolean {
  if (url && url.startsWith("file://")) {
    if (data.allowedFileUrl !== url) {
      if (data.eventOptions.dragDrop === true) {
        data.onDrop(0, 0, [pathFromFileUrl(url)]);
        return true;
      }
      if (data.eventOptions.navigationIntercept === true) {
        return data.onNavigationRequest(url);
      }
      return true;
    }
  }
  return data.onNavigationRequest(url);
}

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
      data.controller.runJavaScript('window.dispatchEvent(new Event("resize"));').catch(() => {});
    } catch {}
  }, 50);
}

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

function handleWebviewFullScreenEnter(
  data: ManagedWebview,
  handler: FullScreenExitHandler | null,
): void {
  data.fullScreenExitHandler = handler;
  hilog.info(
    0x1999,
    "WebviewSurface",
    "web fullscreen enter: id=%{public}s handler=%{public}s",
    data.id,
    handler !== null ? "yes" : "no",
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

function handleWebviewWindowNew(data: ManagedWebview, e: OnWindowNewEvent): void {
  if (data.eventOptions.newWindow !== true) {
    e.handler.setWebController(null);
    return;
  }
  const allow = data.onNewWindow(e.targetUrl ?? "", e.isAlert ?? false, e.isUserTrigger ?? false);
  e.handler.setWebController(null);
  if (allow) {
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
  const rules: Set<string> = new Set();
  for (const item of base) {
    for (const rule of item.scriptRules) rules.add(rule);
  }
  if (rules.size === 0) rules.add("*");
  const keyScript: WebviewInitializationScript = {
    script: NATIVE_KEY_INIT_SCRIPT,
    scriptRules: Array.from(rules),
  };
  return [keyScript].concat(base);
}

@Extend(Web)
function managedWebviewAttributes(data: ManagedWebview) {
  .id(webviewComponentId(data))
  .focusable(true)
  .width(data.viewport?.frame.width ?? "100%")
  .height(data.viewport?.frame.height ?? "100%")
  .position({
    x: data.viewport !== undefined ? (data.containerPositioned ? 0 : data.viewport.frame.x) : 0,
    y: data.viewport !== undefined ? (data.containerPositioned ? 0 : data.viewport.frame.y) : 0,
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
  .backgroundColor(
    data.style.backgroundColor ?? (data.transparent === true ? Color.Transparent : undefined),
  )
  .visibility(data.style.visible === false ? Visibility.Hidden : Visibility.Visible)
  .backdropBlur(data.style.blurRadius ?? 0)
  .onAreaChange((oldArea: Area, newArea: Area) => {
    handleWebviewAreaChange(data, oldArea, newArea);
  })
  .javaScriptAccess(data.javascriptEnabled ?? true)
  .domStorageAccess(data.domStorageAccess ?? true)
  .fileAccess(data.allowedFileUrl !== null)
  .mediaPlayGestureAccess(data.autoplay === true ? false : true)
  // Gesture and programmatic zoom stay enabled. When the host explicitly
  // opts into keyboard zoom hotkeys (`zoomHotkeys === true`), BuildWebview
  // pins the engine's own keyboard/mouse-wheel combo zoom off on API 22+
  // (`zoomControlAccess(false)`), because it applies relative steps late
  // and asynchronously, double-stacking with the page polyfill that executes
  // the Ctrl+=/-/0 targets.
  .zoomAccess(true)
  .multiWindowAccess(data.eventOptions.newWindow === true)
  .allowWindowOpenMethod(data.eventOptions.newWindow === true)
  .onControllerAttached(() => {
    handleControllerAttached(data);
  })
  .onLoadIntercept((event) => handleLoadIntercept(data, event.data.getRequestUrl()))
  .onTitleReceive((event) => {
    data.onTitleChange(event.title);
    data.nativeNotify("title");
  })
  .onMouse((event: MouseEvent) => data.pointerEvents.mouse(event))
  .onTouch((event: TouchEvent) => data.pointerEvents.touch(event))
  .onScaleChange((event) => data.onScaleChange(event.oldScale, event.newScale))
  .focusOnTouch(true)
  .onFocus(() => {
    hilog.info(
      0x1999,
      "WebviewSurface",
      "web focus gained: id=%{public}s windowId=%{public}d",
      data.id,
      data.windowId ?? 0,
    );
    data.onFocusChanged?.(true);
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
    data.onFocusChanged?.(false);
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
    handleWebviewFullScreenEnter(data, event.handler);
  })
  .onFullScreenExit(() => {
    handleWebviewFullScreenExit(data);
  })
  .onWindowNew((e) => {
    handleWebviewWindowNew(data, e);
  })
  .onAlert((event: OnAlertEvent): boolean =>
    handleWebviewAlert(data.uiContext, data.pending, event),
  )
  .onConfirm((event: OnConfirmEvent): boolean =>
    handleWebviewConfirm(data.uiContext, data.pending, event),
  )
  .onBeforeUnload((event: OnBeforeUnloadEvent): boolean =>
    handleWebviewBeforeUnload(data.uiContext, data.pending, event),
  )
  .onPrompt((event: OnPromptEvent): boolean =>
    handleWebviewPrompt(data.uiContext, data.pending, event),
  )
  .onShowFileSelector((event: OnShowFileSelectorEvent): boolean =>
    handleWebviewFileSelector(
      data.uiContext,
      data.fallbackAbilityContext,
      data.getHostWindow,
      data.windowId ?? 0,
      data.pending,
      event,
    ),
  )
  .onDragEnter((dragEvent: DragEvent) => {
    if (data.dragDropOverlay !== true) {
      dispatchWebviewDragEnter(data, dragEvent);
    }
  })
  .onDragMove((dragEvent: DragEvent) => {
    if (data.dragDropOverlay !== true) {
      dispatchWebviewDragMove(data, dragEvent);
    }
  })
  .onDrop((dragEvent: DragEvent) => {
    if (data.dragDropOverlay !== true) {
      dispatchWebviewDragDrop(data, dragEvent);
    }
  })
  .onDragLeave((dragEvent: DragEvent) => {
    if (data.dragDropOverlay !== true) {
      dispatchWebviewDragLeave(data, dragEvent);
    }
  });
}

// AttributeModifier receives ArkWebComponent, whose Web-specific methods
// (including runJavaScriptOnDocumentStart / javaScriptOnDocumentStart) may be
// missing on the runtime modifier proxy even when the declarative API exists.
// Keep API selection in the builder so both paths call the real Web attributes
// before managedWebviewAttributes installs onControllerAttached / first navigation.
/**
 * Unified declarative WebView builder (single `@Builder` for both direct and
 * drag-overlay modes, with declarative API 12+/15+/22+ variants).
 */
@Builder
function BuildWebview(data: ManagedWebview) {
  Stack() {
    if (deviceInfo.sdkApiVersion >= 22) {
      Web({
        src: "",
        controller: data.controller as webview.WebviewController,
        renderMode:
          data.nativeTarget !== null || data.transparent === true
            ? RenderMode.SYNC_RENDER
            : RenderMode.ASYNC_RENDER,
        incognitoMode: data.incognito === true,
      })
        .runJavaScriptOnDocumentStart(keySynthesisScripts(data))
        .managedWebviewAttributes(data)
        // The engine's own Ctrl combo zoom applies relative steps late and
        // asynchronously, stacking on the page polyfill's absolute targets.
        // Pin it off only when the host explicitly enables the keyboard zoom
        // hotkeys (`zoomHotkeys === true`), the only case where the page
        // polyfill also runs; the default/false hosts keep the base engine
        // path (the attribute's default is true). `zoomAccess(true)` above
        // keeps gesture and programmatic zoom. On older APIs the attribute
        // does not exist and the engine combo path stays enabled.
        .zoomControlAccess(data.zoomHotkeys !== true);
    } else if (deviceInfo.sdkApiVersion >= 15) {
      Web({
        src: "",
        controller: data.controller as webview.WebviewController,
        renderMode:
          data.nativeTarget !== null || data.transparent === true
            ? RenderMode.SYNC_RENDER
            : RenderMode.ASYNC_RENDER,
        incognitoMode: data.incognito === true,
      })
        .runJavaScriptOnDocumentStart(keySynthesisScripts(data))
        .managedWebviewAttributes(data);
    } else {
      Web({
        src: "",
        controller: data.controller as webview.WebviewController,
        renderMode:
          data.nativeTarget !== null || data.transparent === true
            ? RenderMode.SYNC_RENDER
            : RenderMode.ASYNC_RENDER,
        incognitoMode: data.incognito === true,
      })
        .javaScriptOnDocumentStart(keySynthesisScripts(data))
        .managedWebviewAttributes(data);
    }
    if (data.eventOptions.dragDrop === true && data.dragDropOverlay === true) {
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
        });
    }
  }
  .width(data.viewport !== undefined ? "100%" : (data.style.width ?? "100%"))
  .height(data.viewport !== undefined ? "100%" : (data.style.height ?? "100%"))
  .position({
    x: data.viewport !== undefined ? 0 : (data.style.x ?? 0),
    y: data.viewport !== undefined ? 0 : (data.style.y ?? 0),
  })
  .attributeModifier(data.geometryModifier)
  .mouseResponseRegion(wrapperViewportRegions(data))
  .hitTestBehavior(HitTestMode.Transparent)
  .visibility(data.style.visible === false ? Visibility.Hidden : Visibility.Visible)
  .onAreaChange((_oldArea: Area, newArea: Area) => {
    const next: WebviewRegion = {
      x: Number(newArea.position.x ?? 0),
      y: Number(newArea.position.y ?? 0),
      width: Number(newArea.width ?? 0),
      height: Number(newArea.height ?? 0),
    };
    if (
      !Number.isFinite(next.x) ||
      !Number.isFinite(next.y) ||
      !Number.isFinite(next.width) ||
      !Number.isFinite(next.height)
    ) {
      return;
    }
    const prev = data.measuredBounds;
    if (
      prev === undefined ||
      prev.x !== next.x ||
      prev.y !== next.y ||
      prev.width !== next.width ||
      prev.height !== next.height
    ) {
      data.measuredBounds = next;
      data.onMeasuredBoundsChanged?.();
    }
  })
  .onMouse((event: MouseEvent) => {
    if (event.action === MouseAction.Press && event.button === MouseButton.Left) {
      hilog.info(
        0x1999,
        "WebviewSurface",
        "web focus gate open (mouse): id=%{public}s windowId=%{public}d",
        data.id,
        data.windowId ?? 0,
      );
      data.onFocusChanged?.(true);
    }
  });
}

export const webviewBuilder = wrapBuilder<[ManagedWebview]>(BuildWebview);
