import { window } from "@kit.ArkUI";
import { BuilderNode, FrameNode } from "@ohos.arkui.node";
import { UIContext } from "@ohos.arkui.UIContext";
import webview from "@ohos.web.webview";
import { hilog } from "@kit.PerformanceAnalysisKit";
import { deviceInfo } from "@kit.BasicServicesKit";
import {
  BridgeAcknowledgement,
  BridgeCallContext,
  BridgePluginContext,
  BridgePluginHookContext,
  WindowManager,
} from "@ohos-rs/ability";
import { NativeWebviewSettings } from "./NativeEmbedding";
import { NewWindowDialogHost } from "./NewWindowDialog";
import { WebviewAsyncScriptResponse } from "./WebviewAsyncEval";
import { ManagedWebview, webviewBuilder, webviewComponentId, WebviewEntry } from "./WebviewBuilder";
import {
  CONTROLLER_EVENT_TYPE,
  DocumentOptionsRequest,
  EVENT_ACKNOWLEDGEMENT_TYPE,
  headersOf,
  NativeControllerEvent,
  NativeNodeRetiringPayload,
  normalizeEventOptions,
  normalizeStyle,
  WebviewCaptureResponse,
  WebviewControllerEvent,
  WebviewCookie,
  WebviewCookiesResponse,
  WebviewCreatePayload,
  WebviewPdfConfig,
  WebviewPickColorResponse,
  WebviewSetBoundsPayload,
  WebviewStateResponse,
  WebviewViewportRequest,
} from "./WebviewContracts";
import {
  allocateWebviewNativeTag,
  clearLiveWebviewControllers,
  ensureWebEngineInitialized,
  notifyNative,
  setWebDebuggingAccessIfAvailable,
  unregisterLiveWebviewController,
} from "./WebviewEngine";
import {
  buildManagedWebview,
  safeNotifyNative,
  WebviewEntryFactoryContext,
} from "./WebviewEntryFactory";
import { usesLegacyWebviewKeyboard } from "./WebviewKeyboardPolicy";
import { NATIVE_KEY_PROXY_NAME, shouldForwardWebviewKeys } from "./WebviewKeyForwarding";
import {
  applyBoundsToEntry,
  applyViewportToEntry,
  clearSurfaceHitExclusions,
  detachEntryNode,
  mountEntryNode,
  syncSurfaceHitExclusions,
} from "./WebviewLayout";
import {
  captureWebviewSnapshot,
  createPdfFromWebview,
  pickColorFromWebview,
  WebviewPrintCoordinator,
} from "./WebviewMedia";
import {
  WebviewResolveDownloadPayload,
  WebviewResolveHttpAuthPayload,
  WebviewResolvePermissionPayload,
  WebviewResolveSslErrorPayload,
} from "./WebviewPendingHandlers";
import { WebviewWindowBinding } from "./WebviewWindowBinding";

/**
 * Per-module WebView surface owned by one `WebviewPlugin` instance.
 */
export class WebviewSurface {
  private readonly entries: Map<string, WebviewEntry> = new Map();
  private readonly windowBindings: Map<number, WebviewWindowBinding> = new Map();
  private readonly windowCleanups: Map<number, () => void> = new Map();
  private readonly idOperations: Map<string, Promise<void>> = new Map();
  private readonly printCoordinator: WebviewPrintCoordinator;
  private readonly newWindowDialog: NewWindowDialogHost = new NewWindowDialogHost();
  private readonly rootFrameNode: FrameNode;
  private readonly pluginContext: BridgePluginContext;
  private readonly entryFactoryCtx: WebviewEntryFactoryContext;
  private disposed = false;

  constructor(pluginContext: BridgePluginContext) {
    this.pluginContext = pluginContext;
    this.rootFrameNode = pluginContext.getRootFrameNode();
    this.printCoordinator = new WebviewPrintCoordinator(pluginContext);
    this.entryFactoryCtx = {
      pluginContext,
      rootFrameNode: this.rootFrameNode,
      newWindowDialog: this.newWindowDialog,
      isDisposed: (): boolean => this.disposed,
      isEntryActive: (id: string, data: ManagedWebview): boolean =>
        !this.disposed && this.entries.get(id)?.data === data && data.nativeActive,
      onWindowControllerAttached: (
        windowId: number,
        data: ManagedWebview,
        attachedCtrl: webview.WebviewController,
      ): void => {
        try {
          const host = data.getHostWindow();
          this.ensureWindowBinding(
            windowId,
            host,
            data.clipboard ?? undefined,
            data.zoomHotkeys ?? undefined,
          )?.attachController(attachedCtrl, data.clipboard, data.zoomHotkeys);
        } catch {}
      },
      onFocusChanged: (windowId: number, data: ManagedWebview, focused: boolean): void => {
        if (data.nativeTarget !== null) {
          return;
        }
        const binding = this.windowBindings.get(windowId);
        if (!binding) {
          return;
        }
        const ctrl = data.controller as webview.WebviewController;
        if (focused) {
          const usesSynthesis = usesLegacyWebviewKeyboard(
            data.nativeKeyboard,
            data.nativeTarget,
            windowId,
            data.forwardKeys,
          );
          binding.onEntryFocus(
            ctrl,
            usesSynthesis,
            data.clipboard ?? undefined,
            data.zoomHotkeys ?? undefined,
          );
        } else {
          binding.onEntryBlur(ctrl);
        }
      },
    };
  }

  private ensureWindowBinding(
    windowId: number,
    hostWindow: window.Window | undefined,
    clipboard?: boolean,
    zoomHotkeys?: boolean,
  ): WebviewWindowBinding | undefined {
    if (!hostWindow) {
      return undefined;
    }
    const existing = this.windowBindings.get(windowId);
    if (existing !== undefined) {
      if (existing.hostWindow === hostWindow) {
        return existing;
      }
      existing.dispose();
    }
    const binding = new WebviewWindowBinding(
      windowId,
      hostWindow,
      this.pluginContext,
      clipboard,
      zoomHotkeys,
    );
    this.windowBindings.set(windowId, binding);
    return binding;
  }

  private reconcileWindowBinding(windowId: number, removedEntry?: WebviewEntry): void {
    const binding = this.windowBindings.get(windowId);
    if (binding === undefined) {
      return;
    }
    let attachedSibling: WebviewEntry | undefined = undefined;
    let hasAnySibling = false;
    for (const candidate of this.entries.values()) {
      if (
        candidate !== removedEntry &&
        candidate.data.nativeTarget === null &&
        !candidate.isRemoving() &&
        (candidate.data.windowId ?? 0) === windowId
      ) {
        hasAnySibling = true;
        if (attachedSibling === undefined && candidate.isAttached()) {
          attachedSibling = candidate;
        }
      }
    }
    if (!hasAnySibling) {
      binding.dispose();
      this.windowBindings.delete(windowId);
      return;
    }
    if (removedEntry !== undefined) {
      binding.onEntryRemoved(
        removedEntry.data.controller as webview.WebviewController,
        attachedSibling
          ? (attachedSibling.data.controller as webview.WebviewController)
          : undefined,
        attachedSibling?.data.clipboard ?? undefined,
        attachedSibling?.data.zoomHotkeys ?? undefined,
      );
    }
  }

  private ensureWindowCleanup(windowId: number): void {
    if (windowId <= 0 || this.windowCleanups.has(windowId)) {
      return;
    }
    const unsubscribe = WindowManager.getInstance().registerWindowCleanupCallback(
      windowId,
      (): void => {
        this.windowCleanups.delete(windowId);
        this.retireSubWindowEntries(windowId);
      },
    );
    this.windowCleanups.set(windowId, unsubscribe);
  }

  private releaseWindowCleanupIfUnused(windowId: number): void {
    if (windowId <= 0) {
      return;
    }
    for (const candidate of this.entries.values()) {
      if ((candidate.data.windowId ?? 0) === windowId && !candidate.isRemoving()) {
        return;
      }
    }
    const unsubscribe = this.windowCleanups.get(windowId);
    if (unsubscribe !== undefined) {
      this.windowCleanups.delete(windowId);
      unsubscribe();
    }
  }

  private retireSubWindowEntries(windowId: number): void {
    if (this.disposed) {
      return;
    }
    for (const pair of Array.from(this.entries.entries())) {
      const id = pair[0];
      const entry = pair[1];
      if ((entry.data.windowId ?? 0) === windowId) {
        void this.removeEntry(id, entry, true);
      }
    }
  }

  private serializeById<T>(id: string, task: () => Promise<T>): Promise<T> {
    const previous = this.idOperations.get(id) ?? Promise.resolve();
    const result = previous.then(task);
    const settled = result.then(
      (): void => {},
      (): void => {},
    );
    this.idOperations.set(id, settled);
    settled.then((): void => {
      if (this.idOperations.get(id) === settled) {
        this.idOperations.delete(id);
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
    return this.serializeById(
      payload.id,
      (): Promise<void> =>
        this.createEntry(payload, callContext, nativeTarget, nativeSettings, nativeKeyboard),
    );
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

    const windowId = payload.windowId ?? 0;
    const isSubWindow = windowId > 0;
    const wm = isSubWindow ? WindowManager.getInstance() : null;

    // Sub-window readiness guard: await the sub-window's component root before building or
    // mounting the BuilderNode so `create` never resolves before `this.entries` and controller
    // attachment complete.
    let subRoot: FrameNode | undefined = undefined;
    if (isSubWindow && wm !== null) {
      subRoot = wm.getComponentRoot(windowId);
      if (subRoot === undefined) {
        hilog.info(
          0x1999,
          "WebviewSurface",
          "create: awaiting componentRoot for windowId=%{public}d",
          windowId,
        );
        subRoot = await wm.waitForComponentRoot(windowId, callContext.onCancel);
        this.assertActive();
        this.assertCallActive(callContext);
        if (this.entries.has(payload.id)) {
          await this.removeEntry(payload.id);
          this.assertActive();
          this.assertCallActive(callContext);
        }
      }
    }

    let hostWin: window.Window | undefined;
    if (nativeTarget === null) {
      try {
        hostWin = isSubWindow ? wm?.getWindow(windowId) : this.pluginContext.getWindow();
      } catch {}
    }

    const style = normalizeStyle(payload.style, payload.transparent);
    const pendingBlur =
      nativeTarget === null
        ? WindowManager.getInstance().getPendingSurfaceBlur(windowId, hostWin)
        : 0;
    if (pendingBlur > 0 && (style.blurRadius === undefined || style.blurRadius === null)) {
      style.blurRadius = pendingBlur;
    }

    const eventOptions = normalizeEventOptions(payload.eventOptions);
    const parentHandle = payload.parentHandle ?? null;
    const nativeTag = allocateWebviewNativeTag(this.pluginContext.sessionId);
    let builderUiCtx: UIContext;
    if (isSubWindow) {
      const subUiCtx = wm?.getUIContext(windowId);
      if (subUiCtx === undefined) {
        throw new Error(`UIContext is not registered for sub-window ${windowId}`);
      }
      builderUiCtx = subUiCtx;
    } else {
      builderUiCtx = this.pluginContext.getUIContext();
    }
    const forwardKeys = shouldForwardWebviewKeys(
      eventOptions.keyEvent,
      nativeSettings?.forwardKeyEvents,
    );

    const data: ManagedWebview = buildManagedWebview(
      this.entryFactoryCtx,
      payload,
      style,
      eventOptions,
      parentHandle,
      windowId,
      nativeTag,
      nativeTarget,
      nativeSettings,
      nativeKeyboard,
      forwardKeys,
      builderUiCtx,
    );

    ensureWebEngineInitialized(callContext);
    if (payload.devtools) {
      setWebDebuggingAccessIfAvailable(true);
    }

    const node = new BuilderNode<[ManagedWebview]>(builderUiCtx);
    const entry = new WebviewEntry(data, node, builderUiCtx);
    this.wireEntryLifecycle(data, entry, nativeTarget, callContext);

    let registered = false;
    try {
      if (nativeTarget === null) {
        this.ensureWindowBinding(
          windowId,
          hostWin,
          payload.clipboard ?? undefined,
          payload.zoomHotkeys ?? undefined,
        );
      }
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
      if (isSubWindow) {
        this.ensureWindowCleanup(windowId);
      }
      mountEntryNode(
        this.pluginContext,
        entry,
        data,
        frameNode,
        nativeTarget,
        parentHandle,
        isSubWindow,
        windowId,
        wm,
        subRoot,
        builderUiCtx,
      );
    } catch (error) {
      if (registered) {
        await this.removeEntry(payload.id, entry);
      } else {
        data.surfaceRetired = true;
        this.cleanupPending(entry);
        unregisterLiveWebviewController(data.rootFrameNode, data.id, data.controller);
        if (nativeTarget === null) {
          this.reconcileWindowBinding(windowId, entry);
        }
        try {
          node.dispose();
        } catch {}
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

    syncSurfaceHitExclusions(this.pluginContext, entry);
    if (
      nativeTarget === null &&
      !this.disposed &&
      !entry.isRemoving() &&
      this.entries.get(payload.id) === entry
    ) {
      const blurManager = WindowManager.getInstance();
      entry.setBlurSubscription(
        blurManager.registerWindowSurfaceBlurCallback(windowId, hostWin, (radius: number): void => {
          if (this.disposed || entry.isRemoving() || entry.data.surfaceRetired) {
            return;
          }
          entry.data.style.blurRadius = radius > 0 ? radius : null;
          entry.node.update(entry.data);
        }),
      );
      const latestBlur = blurManager.getPendingSurfaceBlur(windowId, hostWin);
      if (
        latestBlur !== (entry.data.style.blurRadius ?? 0) &&
        (payload.style?.blurRadius === undefined || payload.style?.blurRadius === null)
      ) {
        entry.data.style.blurRadius = latestBlur > 0 ? latestBlur : null;
        entry.node.update(entry.data);
      }
    }
  }

  private wireEntryLifecycle(
    data: ManagedWebview,
    entry: WebviewEntry,
    nativeTarget: number | null,
    callContext: BridgeCallContext,
  ): void {
    data.beginControllerAttach = (): boolean => entry.beginControllerAttach();
    data.notifyNativeControllerAttached = (): void => {
      if (nativeTarget !== null) {
        data.nativeControllerAttached = true;
        const receipt: NativeControllerEvent = {
          id: data.id,
          targetId: nativeTarget,
          nativeTag: data.nativeTag,
          incognito: data.incognito === true,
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
        new WebviewControllerEvent(data.id, data.nativeTag, data.incognito === true) as ESObject,
      );
    };
    data.markControllerReady = (): void => entry.markControllerReady();
    data.failControllerAttach = (reason: string): void => entry.failController(reason);
    data.onMeasuredBoundsChanged = (): void => {
      if (!this.disposed && !entry.isRemoving() && this.pluginContext.isActive()) {
        syncSurfaceHitExclusions(this.pluginContext, entry);
      }
    };
  }

  setVisible(id: string, visible: boolean): boolean {
    const entry = this.entries.get(id);
    if (!entry || !this.isEntryLive(id, entry)) return false;
    entry.data.style.visible = visible;
    if (entry.containerNode !== null) {
      entry.containerNode.commonAttribute.visibility(
        visible ? Visibility.Visible : Visibility.Hidden,
      );
    }
    entry.node.update(entry.data);
    syncSurfaceHitExclusions(this.pluginContext, entry);
    return true;
  }

  setBackgroundColor(id: string, color: string): boolean {
    const entry = this.entries.get(id);
    if (!entry || !this.isEntryLive(id, entry)) return false;
    entry.data.style.backgroundColor = color;
    entry.node.update(entry.data);
    return true;
  }

  async getUrl(id: string, callContext: BridgeCallContext): Promise<string> {
    const entry = await this.controllerEntry(id, callContext);
    this.assertCurrentEntry(id, entry, callContext);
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
    this.assertCurrentEntry(id, entry, callContext);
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
        await new Promise<void>((resolve) => {
          const timer = setTimeout((): void => {
            unsub();
            resolve();
          }, 16);
          const unsub = callContext.onCancel((): void => {
            clearTimeout(timer);
            resolve();
          });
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
    this.assertCurrentEntry(id, entry, callContext);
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
    this.assertCurrentEntry(id, entry, callContext);
    try {
      entry.data.controller.zoom(zoom);
    } catch (error) {
      throw new Error(`Unable to set WebView zoom: ${String(error)}`);
    }
  }

  async reload(id: string, callContext: BridgeCallContext): Promise<void> {
    const entry = await this.controllerEntry(id, callContext);
    this.assertCurrentEntry(id, entry, callContext);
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
    this.assertCurrentEntry(id, entry, callContext);
    entry.data.pointerEvents.enabled = enabled;
  }

  async focus(id: string, callContext: BridgeCallContext): Promise<void> {
    const entry = await this.controllerEntry(id, callContext);
    this.assertCurrentEntry(id, entry, callContext);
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
      this.assertCurrentEntry(id, entry, callContext);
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

  async clearAllBrowsingData(id: string, callContext: BridgeCallContext): Promise<void> {
    const entry = await this.controllerEntry(id, callContext);
    this.assertCurrentEntry(id, entry, callContext);
    const incognito = entry.data.incognito === true;
    try {
      webview.WebStorage.deleteAllData(incognito);
      webview.WebDataBase.deleteHttpAuthCredentials();
      entry.data.controller.removeCache(true);
      entry.data.controller.clearHistory();
    } catch (error) {
      throw new Error(`Unable to clear WebView browsing data: ${String(error)}`);
    }
  }

  async remove(id: string, callContext?: BridgeCallContext): Promise<boolean> {
    return this.serializeById(id, async (): Promise<boolean> => {
      if (callContext !== undefined) {
        this.assertActive();
        this.assertCallActive(callContext);
      }
      return await this.removeEntry(id);
    });
  }

  private cleanupPending(entry: WebviewEntry): void {
    entry.releaseBlur();
    const data = entry.data;
    data.onMeasuredBoundsChanged = undefined;
    if (data.resizeDebounceTimer) {
      clearTimeout(data.resizeDebounceTimer);
      data.resizeDebounceTimer = 0;
    }
    const exitHandler = data.fullScreenExitHandler;
    data.fullScreenExitHandler = null;
    if (exitHandler !== null) {
      try {
        exitHandler.exitFullScreen();
      } catch {}
    }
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
    entry.markRemoving();
    entry.data.pointerEvents.enabled = false;
    this.cleanupPending(entry);
    unregisterLiveWebviewController(entry.data.rootFrameNode, id, entry.data.controller);
    this.printCoordinator.cancelEntry(id);

    const wid = entry.data.windowId ?? 0;
    if (entry.data.nativeTarget === null) {
      this.reconcileWindowBinding(wid, entry);
    }
    clearSurfaceHitExclusions(this.pluginContext, entry);
    entry.failController(`WebView '${id}' was removed before its controller attached`);

    if (entry.data.nativeTarget !== null) {
      this.retireNativeEntry(entry, cleanup);
      await Promise.allSettled(Array.from(entry.data.nativeTasks));
      try {
        entry.node.dispose();
      } catch (error) {
        console.error("Native WebView node dispose failed: " + String(error));
      }
    } else if (detachNode) {
      detachEntryNode(this.pluginContext, entry, wid);
    }

    if (this.entries.get(id) === entry) {
      this.entries.delete(id);
    }
    this.releaseWindowCleanupIfUnused(wid);
    if (entry.data.nativeTarget === null) {
      safeNotifyNative(
        this.pluginContext,
        "controller-removed",
        CONTROLLER_EVENT_TYPE,
        new WebviewControllerEvent(id, entry.data.nativeTag) as ESObject,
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
    this.assertCurrentEntry(id, entry, callContext);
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
    this.assertCurrentEntry(id, entry, callContext);
    return await entry.data.asyncEvaluator.evaluate(
      entry.data.controller,
      script,
      (): boolean => callContext.isActive() && this.isEntryLive(id, entry),
      callContext.onCancel,
      timeoutMs,
    );
  }

  async reloadIgnoreCache(id: string, callContext: BridgeCallContext): Promise<void> {
    const entry = await this.controllerEntry(id, callContext);
    this.assertCurrentEntry(id, entry, callContext);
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
    this.assertCurrentEntry(id, entry, callContext);
    try {
      const bytes = entry.data.controller.serializeWebState();
      if (!bytes || bytes.byteLength === 0) return new WebviewStateResponse(undefined);
      const copy = new Uint8Array(bytes.byteLength);
      copy.set(bytes);
      return new WebviewStateResponse(copy);
    } catch (error) {
      throw new Error(`Unable to serialize WebView state: ${String(error)}`);
    }
  }

  async restoreState(
    id: string,
    state: Uint8Array,
    callContext: BridgeCallContext,
  ): Promise<boolean> {
    const entry = await this.controllerEntry(id, callContext);
    this.assertCurrentEntry(id, entry, callContext);
    if (!state || state.byteLength === 0) return false;
    try {
      const copy = new Uint8Array(state.byteLength);
      copy.set(state);
      entry.data.controller.restoreWebState(copy);
      return true;
    } catch {
      return false;
    }
  }

  async setAudioMuted(id: string, muted: boolean, callContext: BridgeCallContext): Promise<void> {
    const entry = await this.controllerEntry(id, callContext);
    this.assertCurrentEntry(id, entry, callContext);
    try {
      entry.data.controller.setAudioMuted(muted);
    } catch (error) {
      throw new Error(`Unable to set WebView audio muted: ${String(error)}`);
    }
  }

  resolveDownload(request: WebviewResolveDownloadPayload): boolean {
    return this.entries.get(request.id)?.data.pending.resolveDownload(request) ?? false;
  }

  resolvePermissionRequest(request: WebviewResolvePermissionPayload): boolean {
    return this.entries.get(request.id)?.data.pending.resolvePermission(request) ?? false;
  }

  resolveHttpAuth(request: WebviewResolveHttpAuthPayload): boolean {
    return this.entries.get(request.id)?.data.pending.resolveHttpAuth(request) ?? false;
  }

  resolveSslError(request: WebviewResolveSslErrorPayload): boolean {
    return this.entries.get(request.id)?.data.pending.resolveSslError(request) ?? false;
  }

  async createPdf(
    id: string,
    path: string,
    pdfConfig: WebviewPdfConfig | null,
    callContext: BridgeCallContext,
  ): Promise<boolean> {
    const entry = await this.controllerEntry(id, callContext);
    this.assertCurrentEntry(id, entry, callContext);
    return await createPdfFromWebview(
      entry.data.controller,
      path,
      pdfConfig,
      callContext,
      (): boolean => this.isEntryLive(id, entry),
    );
  }

  async printPdf(id: string, path: string, callContext: BridgeCallContext): Promise<boolean> {
    const entry = this.entries.get(id);
    if (!entry || !this.isEntryLive(id, entry)) return false;
    return await this.printCoordinator.printPdf(id, path, callContext, (): boolean =>
      this.isEntryLive(id, entry),
    );
  }

  async captureWebview(
    id: string,
    callContext: BridgeCallContext,
  ): Promise<WebviewCaptureResponse> {
    const entry = await this.controllerEntry(id, callContext);
    this.assertCurrentEntry(id, entry, callContext);
    return await captureWebviewSnapshot(
      entry.data.controller,
      callContext,
      (): boolean => this.isEntryLive(id, entry),
      (listener: () => void): (() => void) => entry.onRemove(listener),
    );
  }

  async pickColor(
    id: string,
    x: number,
    y: number,
    callContext: BridgeCallContext,
  ): Promise<WebviewPickColorResponse> {
    const entry = await this.controllerEntry(id, callContext);
    this.assertCurrentEntry(id, entry, callContext);
    return await pickColorFromWebview(
      entry.data.controller,
      x,
      y,
      callContext,
      (): boolean => this.isEntryLive(id, entry),
      (listener: () => void): (() => void) => entry.onRemove(listener),
    );
  }

  async setUserAgent(id: string, userAgent: string, callContext: BridgeCallContext): Promise<void> {
    const entry = await this.controllerEntry(id, callContext);
    this.assertCurrentEntry(id, entry, callContext);
    try {
      entry.data.controller.setCustomUserAgent(userAgent);
    } catch (error) {
      throw new Error(`Unable to set WebView user agent: ${String(error)}`);
    }
  }

  setViewport(request: WebviewViewportRequest): boolean {
    const entry = this.entries.get(request.id);
    if (!entry || !this.isEntryLive(request.id, entry)) return false;
    return applyViewportToEntry(this.pluginContext, entry, request);
  }

  setBounds(request: WebviewSetBoundsPayload): boolean {
    const entry = this.entries.get(request.id);
    if (!entry || !this.isEntryLive(request.id, entry)) return false;
    return applyBoundsToEntry(this.pluginContext, entry, request);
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
    this.cleanupPending(entry);
    const context = cleanup ?? this.pluginContext;
    if (entry.data.nativeControllerAttached) {
      entry.data.nativeControllerAttached = false;
      try {
        const receipt: NativeControllerEvent = {
          id: entry.data.id,
          targetId: entry.data.nativeTarget!,
          nativeTag: entry.data.nativeTag,
          incognito: entry.data.incognito === true,
        };
        context.invokeNativeSync(
          "native-controller-removed",
          "ohos.webview.NativeControllerEvent",
          EVENT_ACKNOWLEDGEMENT_TYPE,
          receipt,
        );
      } catch (error) {
        console.error("WebView native-controller-removed failed: " + String(error));
      }
    }
    if (entry.data.nativeAttached) {
      entry.data.nativeAttached = false;
      try {
        context.invokeNativeSync(
          "native-node-retiring",
          "ohos.node.NativeNodeRetiring",
          "ohos.node.Acknowledgement",
          new NativeNodeRetiringPayload(entry.data.nativeTarget!),
        );
      } catch (error) {
        console.error("WebView native-node-retiring failed: " + String(error));
      }
    }
    try {
      entry.data.controller.stop();
    } catch {}
    unregisterLiveWebviewController(entry.data.rootFrameNode, entry.data.id, entry.data.controller);
  }

  retireNative(cleanup: BridgePluginHookContext): void {
    this.disposed = true;
    clearLiveWebviewControllers(this.rootFrameNode);
    for (const entry of this.entries.values()) {
      entry.data.surfaceRetired = true;
    }
    for (const binding of this.windowBindings.values()) {
      binding.dispose();
    }
    this.windowBindings.clear();
    for (const entry of this.entries.values()) {
      if (entry.data.nativeTarget !== null) {
        this.retireNativeEntry(entry, cleanup);
      }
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
    if (options.javascriptEnabled != null) entry.data.javascriptEnabled = options.javascriptEnabled;
    if (options.initializationScripts != null)
      entry.data.initializationScripts = options.initializationScripts;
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
    return this.serializeById(settings.id, async (): Promise<void> => {
      const entry = await this.controllerEntry(settings.id, context);
      this.assertCurrentEntry(settings.id, entry, context);
      if (entry.data.nativeTarget === null) {
        throw new Error("Controller is not natively embedded");
      }
      entry.data.nativeSettings = settings;
      entry.data.controller.setScrollable(settings.scrollEnabled);
    });
  }

  async navigateNative(id: string, action: string, context: BridgeCallContext): Promise<void> {
    const entry = await this.controllerEntry(id, context);
    this.assertCurrentEntry(id, entry, context);
    if (action === "go-back") {
      if (entry.data.controller.accessBackward()) entry.data.controller.backward();
    } else if (action === "go-forward") {
      if (entry.data.controller.accessForward()) entry.data.controller.forward();
    } else {
      entry.data.controller.stop();
    }
  }

  async canGoBack(id: string, context: BridgeCallContext): Promise<boolean> {
    const entry = await this.controllerEntry(id, context);
    this.assertCurrentEntry(id, entry, context);
    return Boolean(entry.data.controller.accessBackward());
  }

  async canGoForward(id: string, context: BridgeCallContext): Promise<boolean> {
    const entry = await this.controllerEntry(id, context);
    this.assertCurrentEntry(id, entry, context);
    return Boolean(entry.data.controller.accessForward());
  }

  /**
   * Releases only the entries hosted by the primary window's attached component: entries with
   * windowId <= 0 (main-window entries, including parent-handle mounts and native-embedded
   * targets attached to the primary component) plus entries mounted through a parent handle
   * (`mountParentHandle !== null`), which `mountEntryNode` always appends to the primary plugin
   * context's frame node regardless of windowId. Sub-window / independent UIAbility window
   * entries (windowId > 0 without a parent handle) mount into their own component roots and must
   * survive a primary stage handoff (main Ability destroyed while independent windows stay); the
   * surface stays usable for them afterwards.
   */
  async disposePrimaryEntries(cleanup?: BridgePluginHookContext): Promise<void> {
    const primaryEntries = Array.from(this.entries.entries()).filter(
      (pair): boolean =>
        (pair[1].data.windowId ?? 0) <= 0 || pair[1].data.mountParentHandle !== null,
    );
    await Promise.allSettled(
      primaryEntries.map((pair) => {
        const entry = pair[1];
        const shouldDetach =
          entry.data.mountParentHandle !== null || !entry.data.mountedInPluginContext;
        return this.removeEntry(pair[0], entry, shouldDetach, cleanup);
      }),
    );
    const primaryBinding = this.windowBindings.get(0);
    if (primaryBinding !== undefined) {
      primaryBinding.dispose();
      this.windowBindings.delete(0);
    }
  }

  async dispose(detachNodes: boolean = true, cleanup?: BridgePluginHookContext): Promise<void> {
    this.disposed = true;
    this.newWindowDialog.dispose();
    this.printCoordinator.dispose();
    clearLiveWebviewControllers(this.rootFrameNode);
    if (cleanup) {
      this.retireNative(cleanup);
    }
    for (const unsubscribe of this.windowCleanups.values()) {
      unsubscribe();
    }
    this.windowCleanups.clear();
    await Promise.allSettled(Array.from(this.idOperations.values()));
    await Promise.allSettled(
      Array.from(this.entries.entries()).map((pair) => {
        const id = pair[0];
        const entry = pair[1];
        const shouldDetach =
          detachNodes ||
          (entry.data.windowId ?? 0) > 0 ||
          entry.data.mountParentHandle !== null ||
          !entry.data.mountedInPluginContext;
        return this.removeEntry(id, entry, shouldDetach, cleanup);
      }),
    );
    for (const binding of this.windowBindings.values()) {
      binding.dispose();
    }
    this.windowBindings.clear();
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

  private isEntryLive(id: string, entry: WebviewEntry): boolean {
    return (
      !this.disposed &&
      this.entries.get(id) === entry &&
      !entry.isRemoving() &&
      (entry.data.nativeTarget === null || entry.data.nativeActive)
    );
  }

  private assertCurrentEntry(
    id: string,
    entry: WebviewEntry,
    callContext: BridgeCallContext,
  ): void {
    this.assertActive();
    this.assertCallActive(callContext);
    if (!this.isEntryLive(id, entry)) {
      throw new Error(`WebView controller '${id}' was retired or replaced`);
    }
  }

  private assertCallActive(callContext: BridgeCallContext): void {
    if (!callContext.isActive()) {
      throw new Error("Bridge call is no longer active");
    }
  }
}
