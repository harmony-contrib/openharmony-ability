import { window } from "@kit.ArkUI";
import { FrameNode } from "@ohos.arkui.node";
import { UIContext } from "@ohos.arkui.UIContext";
import webview from "@ohos.web.webview";
import { deviceInfo } from "@kit.BasicServicesKit";
import { BridgePluginContext, WindowManager } from "@ohos-rs/ability";
import { nativeEvent, NativeWebviewSettings, trackNativePageEnd } from "./NativeEmbedding";
import { NewWindowDialogHost } from "./NewWindowDialog";
import { WebviewAsyncEvaluator } from "./WebviewAsyncEval";
import { ManagedWebview, WebviewGeometryModifier } from "./WebviewBuilder";
import {
  AUDIO_STATE_EVENT_TYPE,
  CONTROLLER_EVENT_TYPE,
  DOWNLOAD_END_EVENT_TYPE,
  DRAG_EVENT_TYPE,
  DROP_EVENT_TYPE,
  FULLSCREEN_CHANGE_EVENT_TYPE,
  HTTP_AUTH_REQUEST_EVENT_TYPE,
  LOAD_ERROR_EVENT_TYPE,
  NEW_WINDOW_REQUEST_TYPE,
  NEW_WINDOW_RESPONSE_TYPE,
  nextBridgeRequestId,
  PAGE_EVENT_TYPE,
  PERMISSION_REQUEST_EVENT_TYPE,
  RENDER_EXITED_EVENT_TYPE,
  SCALE_CHANGE_EVENT_TYPE,
  SSL_ERROR_EVENT_TYPE,
  TITLE_CHANGE_EVENT_TYPE,
  WebviewAudioStateEventPayload,
  WebviewControllerEvent,
  WebviewCreatePayload,
  WebviewDownloadEndEvent,
  WebviewDownloadStartResponse,
  WebviewDragEventPayload,
  WebviewDropEventPayload,
  WebviewEventOptions,
  WebviewFullScreenChangeEvent,
  WebviewHttpAuthRequestEventPayload,
  WebviewLoadErrorEventPayload,
  WebviewNewWindowRequestPayload,
  WebviewPageEventPayload,
  WebviewPermissionRequestEventPayload,
  WebviewRenderExitedEventPayload,
  WebviewScaleChangeEvent,
  WebviewSslErrorEventPayload,
  WebviewStyle,
  WebviewTitleChangeEvent,
} from "./WebviewContracts";
import {
  downloadStartDecision,
  invokeNativeBool,
  navigationDecision,
  notifyNative,
} from "./WebviewEngine";
import {
  NATIVE_KEY_EVENT_TYPE,
  NativeKeyJsProxy,
  WebviewNativeKeyEventPayload,
} from "./WebviewKeyForwarding";
import { WebviewPendingHandlers } from "./WebviewPendingHandlers";
import {
  POINTER_EVENT_TYPE,
  WebviewPointerEvent,
  WebviewPointerEvents,
} from "./WebviewPointerEvents";

export interface WebviewEntryFactoryContext {
  pluginContext: BridgePluginContext;
  rootFrameNode: FrameNode;
  newWindowDialog: NewWindowDialogHost;
  isDisposed: () => boolean;
  isEntryActive: (id: string, data: ManagedWebview) => boolean;
  onWindowControllerAttached: (
    windowId: number,
    data: ManagedWebview,
    attachedCtrl: webview.WebviewController,
  ) => void;
  onFocusChanged: (windowId: number, data: ManagedWebview, focused: boolean) => void;
}

export function safeNotifyNative(
  pluginContext: BridgePluginContext,
  event: string,
  typeName: string,
  payload: ESObject,
): void {
  try {
    notifyNative(pluginContext, event, typeName, payload);
  } catch (error) {
    console.error(`WebView ${event} notification failed: ${String(error)}`);
  }
}

export function buildManagedWebview(
  factoryCtx: WebviewEntryFactoryContext,
  payload: WebviewCreatePayload,
  style: WebviewStyle,
  eventOptions: WebviewEventOptions,
  parentHandle: number | null,
  windowId: number,
  nativeTag: string,
  nativeTarget: number | null,
  nativeSettings: NativeWebviewSettings | null,
  nativeKeyboard: boolean,
  forwardKeys: boolean,
  dialogUiCtx: UIContext,
): ManagedWebview {
  const pluginContext = factoryCtx.pluginContext;
  const controller = new webview.WebviewController(nativeTag) as WebviewController;
  const data: ManagedWebview = {
    nativeKeyboard,
    forwardKeys,
    incognito: payload.incognito === true,
    allowedFileUrl: payload.url && payload.url.startsWith("file://") ? payload.url : null,
    keyProxyRegistered: false,
    keyProxy: undefined,
    pending: new WebviewPendingHandlers(),
    asyncEvaluator: new WebviewAsyncEvaluator(),
    pointerEvents: new WebviewPointerEvents(
      payload.id,
      nativeTag,
      (): boolean => factoryCtx.isEntryActive(payload.id, data),
      (event: WebviewPointerEvent): void => {
        notifyNative(pluginContext, "pointer-down", POINTER_EVENT_TYPE, event as ESObject);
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
      nativeEvent(pluginContext, data, phase, message, code);
    },
    nativePageFinished: (): void => {
      trackNativePageEnd(pluginContext, data);
    },
    mountKey: `ohos.webview.${nativeTag}`,
    nativeTag,
    resizeDebounceTimer: 0,
    fullScreenExitHandler: null,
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
    controller,
    sessionId: pluginContext.sessionId,
    rootFrameNode: factoryCtx.rootFrameNode,
    surfaceRetired: false,
    style,
    geometryModifier: new WebviewGeometryModifier(),
    didInitialLoad: false,
    beginControllerAttach: (): boolean => false,
    notifyNativeControllerAttached: (): void => {},
    uiContext: dialogUiCtx,
    fallbackAbilityContext: pluginContext.abilityContext,
    getHostWindow: (): window.Window => {
      const host =
        windowId > 0 ? WindowManager.getInstance().getWindow(windowId) : pluginContext.getWindow();
      if (!host) {
        throw new Error(`WebView window ${windowId} is unavailable`);
      }
      return host;
    },
    onWindowControllerAttached: (attachedCtrl: webview.WebviewController): void => {
      factoryCtx.onWindowControllerAttached(windowId, data, attachedCtrl);
    },
    onFocusChanged: (focused: boolean): void => {
      factoryCtx.onFocusChanged(windowId, data, focused);
    },
    markControllerReady: (): void => {},
    failControllerAttach: (_reason: string): void => {},
    onNavigationRequest: (url: string): boolean => {
      if (eventOptions.navigationIntercept !== true) {
        return false;
      }
      return navigationDecision(pluginContext, payload.id, nativeTag, url);
    },
    onTitleChange: (title: string): void => {
      if (eventOptions.titleChange !== true) {
        return;
      }
      safeNotifyNative(
        pluginContext,
        "title-change",
        TITLE_CHANGE_EVENT_TYPE,
        new WebviewTitleChangeEvent(payload.id, nativeTag, title) as ESObject,
      );
    },
    onDownloadStart: (
      url: string,
      tempPath: string | null,
      suggestedName: string | undefined,
      downloadId: string | undefined,
    ): WebviewDownloadStartResponse =>
      downloadStartDecision(
        pluginContext,
        payload.id,
        nativeTag,
        url,
        tempPath,
        suggestedName,
        downloadId,
      ),
    onLoadError: (url: string, code: number, description: string): void => {
      safeNotifyNative(
        pluginContext,
        "load-error",
        LOAD_ERROR_EVENT_TYPE,
        new WebviewLoadErrorEventPayload(payload.id, nativeTag, url, code, description) as ESObject,
      );
    },
    onAudioStateChanged: (playing: boolean): void => {
      safeNotifyNative(
        pluginContext,
        "audio-state-changed",
        AUDIO_STATE_EVENT_TYPE,
        new WebviewAudioStateEventPayload(payload.id, nativeTag, playing) as ESObject,
      );
    },
    onWindowExit: (): void => {
      safeNotifyNative(
        pluginContext,
        "window-exit",
        CONTROLLER_EVENT_TYPE,
        new WebviewControllerEvent(payload.id, nativeTag) as ESObject,
      );
    },
    onRenderExited: (reasonCode: number): void => {
      const reason =
        reasonCode === 0
          ? "abnormal"
          : reasonCode === 1
            ? "killed"
            : reasonCode === 2
              ? "crashed"
              : reasonCode === 3
                ? "oom"
                : "unknown";
      safeNotifyNative(
        pluginContext,
        "render-exited",
        RENDER_EXITED_EVENT_TYPE,
        new WebviewRenderExitedEventPayload(payload.id, nativeTag, reason, reasonCode) as ESObject,
      );
    },
    onPermissionRequest: (request: PermissionRequest): void => {
      const requestId = nextBridgeRequestId("perm");
      if (!data.pending.trackPermission(requestId, request)) {
        return;
      }
      try {
        notifyNative(
          pluginContext,
          "permission-request",
          PERMISSION_REQUEST_EVENT_TYPE,
          new WebviewPermissionRequestEventPayload(
            payload.id,
            nativeTag,
            requestId,
            request.getOrigin() ?? "",
            request.getAccessibleResource() ?? [],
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
      if (!data.pending.trackHttpAuth(requestId, handler)) {
        return false;
      }
      try {
        notifyNative(
          pluginContext,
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
      if (!data.pending.trackSslError(requestId, event.handler)) {
        return;
      }
      const errorCode = Number(event.error ?? 0);
      const errorName =
        errorCode === 1
          ? "host-mismatch"
          : errorCode === 2
            ? "date-invalid"
            : errorCode === 3
              ? "untrusted"
              : "invalid";
      let certDer: Uint8Array | undefined = undefined;
      try {
        if (
          deviceInfo.sdkApiVersion >= 20 &&
          event.certChainData &&
          event.certChainData.length > 0
        ) {
          const leaf = event.certChainData[0];
          if (leaf && leaf.byteLength > 0) {
            const copy = new Uint8Array(leaf.byteLength);
            copy.set(leaf);
            certDer = copy;
          }
        }
      } catch {}
      try {
        notifyNative(
          pluginContext,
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
            certDer,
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
      safeNotifyNative(
        pluginContext,
        "scale-change",
        SCALE_CHANGE_EVENT_TYPE,
        new WebviewScaleChangeEvent(payload.id, nativeTag, oldScale, newScale) as ESObject,
      );
    },
    onDownloadEnd: (url: string, tempPath: string | null, success: boolean): void => {
      if (eventOptions.downloadEnd !== true) {
        return;
      }
      safeNotifyNative(
        pluginContext,
        "download-end",
        DOWNLOAD_END_EVENT_TYPE,
        new WebviewDownloadEndEvent(payload.id, nativeTag, url, tempPath, success) as ESObject,
      );
    },
    onDragEnter: (x: number, y: number): void => {
      safeNotifyNative(
        pluginContext,
        "drag-enter",
        DRAG_EVENT_TYPE,
        new WebviewDragEventPayload(payload.id, nativeTag, x, y) as ESObject,
      );
    },
    onDragMove: (x: number, y: number): void => {
      safeNotifyNative(
        pluginContext,
        "drag-over",
        DRAG_EVENT_TYPE,
        new WebviewDragEventPayload(payload.id, nativeTag, x, y) as ESObject,
      );
    },
    onDrop: (x: number, y: number, paths: string[]): void => {
      safeNotifyNative(
        pluginContext,
        "drag-drop",
        DROP_EVENT_TYPE,
        new WebviewDropEventPayload(payload.id, nativeTag, x, y, paths) as ESObject,
      );
    },
    onDragLeave: (x: number, y: number): void => {
      safeNotifyNative(
        pluginContext,
        "drag-leave",
        DRAG_EVENT_TYPE,
        new WebviewDragEventPayload(payload.id, nativeTag, x, y) as ESObject,
      );
    },
    onPageBegin: (url: string): void => {
      safeNotifyNative(
        pluginContext,
        "page-begin",
        PAGE_EVENT_TYPE,
        new WebviewPageEventPayload(payload.id, nativeTag, url) as ESObject,
      );
    },
    onPageEnd: (url: string): void => {
      safeNotifyNative(
        pluginContext,
        "page-end",
        PAGE_EVENT_TYPE,
        new WebviewPageEventPayload(payload.id, nativeTag, url) as ESObject,
      );
    },
    onFullScreenChange: (entering: boolean): void => {
      safeNotifyNative(
        pluginContext,
        "fullscreen-change",
        FULLSCREEN_CHANGE_EVENT_TYPE,
        new WebviewFullScreenChangeEvent(payload.id, nativeTag, entering) as ESObject,
      );
    },
    onNewWindow: (targetUrl: string, isAlert: boolean, isUserTrigger: boolean): boolean =>
      invokeNativeBool(
        pluginContext,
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
        false,
      ),
    onShowNewWindow: (popupCtrl: webview.WebviewController, targetUrl: string): void => {
      if (factoryCtx.isDisposed()) {
        return;
      }
      try {
        factoryCtx.newWindowDialog.open(
          dialogUiCtx,
          pluginContext.abilityContext,
          data.getHostWindow,
          data.windowId ?? 0,
          popupCtrl,
          targetUrl,
        );
      } catch (err) {
        console.error("[NEWWIN] show dialog failed: " + String(err));
      }
    },
  };

  if (forwardKeys) {
    data.keyProxy = new NativeKeyJsProxy(
      (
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
        if (!factoryCtx.isEntryActive(payload.id, data)) {
          return;
        }
        safeNotifyNative(
          pluginContext,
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
      },
    );
  }
  return data;
}
