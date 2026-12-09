import {
  BridgeCallContext,
  BridgeTypedValue,
  BridgeContextRequirement,
  expectBridgeRequestType,
  SyncPluginBase,
} from "@ohos-rs/ability";
import { liveWebviewController } from "./WebviewPlugin";

const GET_URL_REQUEST_TYPE = "ohos.webview_sync.UrlGetRequest";
const GET_URL_RESPONSE_TYPE = "ohos.webview_sync.UrlGetResponse";

interface GetUrlRequest {
  id: string;
}

class GetUrlResponse {
  readonly url: string;

  constructor(url: string) {
    this.url = url;
  }
}

/**
 * Synchronous WebView bridge plugin for ArkTS.
 *
 * `WebviewController.getUrl()` is a synchronous ArkTS API, but the async
 * `ohos.webview` plugin cannot serve it to a main-thread caller (the TSFN
 * round-trip needs that same main thread to pump, i.e. deadlock), so
 * synchronous reads live in this dedicated `MainThreadSync` plugin: the call
 * always executes on the UI thread, exactly where the controller API requires
 * it. The plugin is the general sync surface for the WebView domain; `get-url`
 * is currently its only action and future synchronous reads belong here rather
 * than in new plugins. The controller is resolved from the per-session
 * live-controller index maintained by `WebviewPlugin.ets` (register on attach,
 * unregister on remove and on `onClosing` of the owning surface).
 *
 * Plugin ID: `ohos.webview-sync` (matches the Rust `WebviewSyncBridgePlugin`)
 * Required contexts: none
 */
export class WebviewSyncPlugin extends SyncPluginBase {
  readonly id = "ohos.webview-sync";
  readonly requires: BridgeContextRequirement[] = [];

  invokeSync(
    action: string,
    payload: BridgeTypedValue,
    context: BridgeCallContext,
  ): BridgeTypedValue {
    if (!context.isActive()) {
      throw new Error("WebView sync bridge session is no longer active");
    }

    if (action === "get-url") {
      const request = expectBridgeRequestType(
        payload,
        "ohos.webview-sync",
        action,
        GET_URL_REQUEST_TYPE,
      ) as GetUrlRequest;
      if (typeof request.id !== "string" || request.id.trim().length === 0) {
        throw new Error("get-url.id must be a non-empty string");
      }
      const controller = liveWebviewController(context.sessionId, request.id);
      if (controller === undefined) {
        throw new Error(`Unknown WebView controller '${request.id}'`);
      }
      try {
        const url = controller.getUrl();
        return {
          typeName: GET_URL_RESPONSE_TYPE,
          value: new GetUrlResponse(url),
        };
      } catch (error) {
        throw new Error(`Unable to get WebView URL: ${String(error)}`);
      }
    }

    throw new Error(`Unsupported ohos.webview-sync action '${action}'`);
  }
}
