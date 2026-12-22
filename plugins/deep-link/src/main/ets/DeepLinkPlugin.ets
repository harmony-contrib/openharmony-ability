import {
  AsyncPluginBase,
  BridgeCallContext,
  BridgeContextRequirement,
  BridgeTypedValue,
  expectBridgeRequestType,
} from "@ohos-rs/ability";

const PLUGIN_ID = "ohos.deep-link";
const GET_URI_REQUEST_TYPE = "ohos.deep-link.GetUriRequest";
const GET_URI_RESPONSE_TYPE = "ohos.deep-link.GetUriResponse";

class DeepLinkUriResponse {
  // Omit when empty (never null) so derived napi-ohos decoding maps it to None.
  readonly uri?: string;

  constructor(uri: string) {
    if (uri.length > 0) {
      this.uri = uri;
    }
  }
}

export class DeepLinkPlugin extends AsyncPluginBase {
  readonly id = PLUGIN_ID;
  readonly requires: BridgeContextRequirement[] = ["ability"];

  async invokeAsync(
    action: string,
    payload: BridgeTypedValue,
    context: BridgeCallContext,
  ): Promise<BridgeTypedValue> {
    if (!context.isActive()) {
      throw new Error("Deep-link bridge session is no longer active");
    }

    if (action === "get-initial-uri") {
      expectBridgeRequestType(payload, PLUGIN_ID, action, GET_URI_REQUEST_TYPE);
      return {
        typeName: GET_URI_RESPONSE_TYPE,
        value: new DeepLinkUriResponse(context.getInitialWantUri()),
      };
    }

    if (action === "get-latest-uri") {
      expectBridgeRequestType(payload, PLUGIN_ID, action, GET_URI_REQUEST_TYPE);
      return {
        typeName: GET_URI_RESPONSE_TYPE,
        value: new DeepLinkUriResponse(context.getLatestWantUri()),
      };
    }

    throw new Error(`Unsupported ${PLUGIN_ID} action '${action}'`);
  }
}
