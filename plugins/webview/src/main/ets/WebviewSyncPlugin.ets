import webview from "@ohos.web.webview";
import {
  BridgeCallContext,
  BridgeTypedValue,
  BridgeContextRequirement,
  expectBridgeRequestType,
  SyncPluginBase,
} from "@ohos-rs/ability";
import { liveWebviewController, liveWebviewControllerById } from "./WebviewEngine";

const GET_URL_REQUEST_TYPE = "ohos.webview-sync.UrlGetRequest";
const GET_URL_RESPONSE_TYPE = "ohos.webview-sync.UrlGetResponse";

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
 * Scoped to `ui-context` so live controller lookup resolves against this host module's own
 * component root (`context.getRootFrameNode()`), preventing ID collisions across modules.
 *
 * Plugin ID: `ohos.webview-sync` (matches Rust `WebviewSyncBridgePlugin`)
 * Required contexts: `["ui-context"]`
 */
export class WebviewSyncPlugin extends SyncPluginBase {
  readonly id = "ohos.webview-sync";
  readonly requires: BridgeContextRequirement[] = ["ui-context"];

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
      // After a primary handoff the main component root is disposed and getRootFrameNode() throws,
      // while independent-window controllers stay alive; fall back to the id index then.
      let controller: webview.WebviewController | undefined = undefined;
      try {
        controller = liveWebviewController(context.getRootFrameNode(), request.id);
      } catch {
        controller = undefined;
      }
      if (controller === undefined) {
        controller = liveWebviewControllerById(request.id);
      }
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
