import { FrameNode } from "@ohos.arkui.node";
import webview from "@ohos.web.webview";
import { BridgeAcknowledgement, BridgePluginContext } from "@ohos-rs/ability";
import {
  DOWNLOAD_START_REQUEST_TYPE,
  DOWNLOAD_START_RESPONSE_TYPE,
  ENGINE_LIFECYCLE_EVENT_TYPE,
  ENGINE_LIFECYCLE_RESPONSE_TYPE,
  EVENT_ACKNOWLEDGEMENT_TYPE,
  NAVIGATION_REQUEST_TYPE,
  NAVIGATION_RESPONSE_TYPE,
  PRINT_STATE_EVENT_TYPE,
  WebviewDownloadStartRequest,
  WebviewDownloadStartResponse,
  WebviewEngineLifecycleEvent,
  WebviewEngineLifecycleResponse,
  WebviewNavigationRequest,
  WebviewNavigationResponse,
  WebviewNewWindowResponse,
  WebviewPrintStateEvent,
  WebviewSchemeDeclaration,
} from "./WebviewContracts";

interface WebviewDebuggingApi {
  setWebDebuggingAccess?: (enabled: boolean) => void;
}

let webEngineInitialized = false;
let webEngineSchemes: WebviewSchemeDeclaration[] = [];
let nextWebviewNativeTagId = 1;

export function allocateWebviewNativeTag(sessionId: string): string {
  return `ohos.webview.${sessionId}.${nextWebviewNativeTagId++}`;
}

export function setWebDebuggingAccessIfAvailable(enabled: boolean): void {
  const debuggingApi = webview.WebviewController as ESObject as WebviewDebuggingApi;
  if (typeof debuggingApi.setWebDebuggingAccess !== "function") {
    console.warn("WebView debugging is unavailable on this ArkWeb API level");
    return;
  }
  debuggingApi.setWebDebuggingAccess(enabled);
}

/**
 * Custom schemes must be registered by Rust before this call. The handshake seals every
 * active module's scheme declarations, flushes them to ArkWeb, initializes the process-global
 * engine, and notifies every active module that initialization completed.
 */
export function ensureWebEngineInitialized(context: BridgePluginContext): void {
  if (!webEngineInitialized) {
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
  notifyWebEngineProcessWide(
    context,
    "engine-initialized",
    ENGINE_LIFECYCLE_EVENT_TYPE,
    new WebviewEngineLifecycleEvent("engine-initialized", webEngineSchemes) as ESObject,
  );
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
  for (let index = 0; index < responses.length; index++) {
    const response = responses[index] as WebviewEngineLifecycleResponse;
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

// ─── Per-host-root live controller registry for `ohos.webview-sync` ──────────
// Keyed by each host module's unique root `FrameNode` (owned by one `DefaultXComponent`
// / `BridgeSessionHost`), so sibling native modules in the same Ability session never
// collide on WebView IDs and entries are automatically GC-eligible on root disposal.
const liveControllersByRoot: WeakMap<
  FrameNode,
  Map<string, webview.WebviewController>
> = new WeakMap();

// Fallback index used by `ohos.webview-sync` after a primary handoff: the main component root is
// disposed then, so `context.getRootFrameNode()` is unavailable while independent-window
// controllers (keyed under the original root above) are still alive.
const liveControllersById: Map<string, webview.WebviewController> = new Map();

export function registerLiveWebviewController(
  rootFrameNode: FrameNode,
  id: string,
  controller: webview.WebviewController,
): void {
  let map = liveControllersByRoot.get(rootFrameNode);
  if (map === undefined) {
    map = new Map<string, webview.WebviewController>();
    liveControllersByRoot.set(rootFrameNode, map);
  }
  map.set(id, controller);
  liveControllersById.set(id, controller);
}

export function unregisterLiveWebviewController(
  rootFrameNode: FrameNode,
  id: string,
  controller: webview.WebviewController,
): void {
  const map = liveControllersByRoot.get(rootFrameNode);
  if (map === undefined || map.get(id) !== controller) {
    return;
  }
  map.delete(id);
  if (map.size === 0) {
    liveControllersByRoot.delete(rootFrameNode);
  }
  if (liveControllersById.get(id) === controller) {
    liveControllersById.delete(id);
  }
}

export function clearLiveWebviewControllers(rootFrameNode: FrameNode): void {
  const map = liveControllersByRoot.get(rootFrameNode);
  if (map !== undefined) {
    for (const pair of map.entries()) {
      if (liveControllersById.get(pair[0]) === pair[1]) {
        liveControllersById.delete(pair[0]);
      }
    }
  }
  liveControllersByRoot.delete(rootFrameNode);
}

export function liveWebviewController(
  rootFrameNode: FrameNode,
  id: string,
): webview.WebviewController | undefined {
  return liveControllersByRoot.get(rootFrameNode)?.get(id);
}

export function liveWebviewControllerById(id: string): webview.WebviewController | undefined {
  return liveControllersById.get(id);
}

// ─── Reverse ArkTS -> Rust synchronous bridge dispatch helpers ───────────────

export function notifyNative(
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

export function notifyPrintState(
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
    console.error("WebView print-state notification failed: " + String(e));
  }
}

export function navigationDecision(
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
    console.error("WebView navigation decision failed: " + String(error));
    // Navigation interception fails open so a temporarily unavailable handler cannot strand the page.
    return false;
  }
}

export function downloadStartDecision(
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
      (response.tempPath !== undefined &&
        response.tempPath !== null &&
        typeof response.tempPath !== "string")
    ) {
      throw new Error("Invalid WebView download-start response");
    }
    return response;
  } catch (error) {
    console.error("WebView download decision failed: " + String(error));
    // Download admission fails closed when native state is unavailable.
    return { allow: false };
  }
}

export function invokeNativeBool(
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
