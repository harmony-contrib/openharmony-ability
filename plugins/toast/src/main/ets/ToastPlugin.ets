import { BusinessError } from "@ohos.base";
import { hilog } from "@kit.PerformanceAnalysisKit";
import {
  AsyncPluginBase,
  BridgeAcknowledgement,
  BridgeCallContext,
  BridgeContextRequirement,
  BridgeTypedValue,
  DOMAIN,
  expectBridgeRequestType,
} from "@ohos-rs/ability";

const TAG = "ToastBridgePlugin";
const PLUGIN_ID = "ohos.toast";
const SHOW_REQUEST_TYPE = "ohos.toast.ShowToastRequest";
const ACKNOWLEDGEMENT_TYPE = "ohos.toast.Acknowledgement";
const MIN_DURATION_MS = 1500;
const MAX_DURATION_MS = 10000;

interface ShowToastRequest {
  message: string;
  durationMs?: number;
}

function formatPlatformError(error: ESObject): string {
  const platformError = error as BusinessError;
  if (platformError && typeof platformError.code === "number") {
    return `${platformError.code}: ${platformError.message ?? "Toast request failed"}`;
  }
  if (error instanceof Error) {
    return error.message;
  }
  return String(error);
}

export class ToastPlugin extends AsyncPluginBase {
  readonly id = PLUGIN_ID;
  readonly requires: BridgeContextRequirement[] = ["ui-context"];

  async invokeAsync(
    action: string,
    payload: BridgeTypedValue,
    context: BridgeCallContext,
  ): Promise<BridgeTypedValue> {
    if (!context.isActive()) {
      throw new Error("Toast bridge session is no longer active");
    }
    if (action !== "show") {
      throw new Error(`Unsupported ohos.toast action '${action}'`);
    }
    expectBridgeRequestType(payload, PLUGIN_ID, action, SHOW_REQUEST_TYPE);
    const request = payload.value as ShowToastRequest;
    if (typeof request.message !== "string" || request.message.trim().length === 0) {
      throw new Error("Invalid toast request: message must be a non-empty plain string");
    }

    let duration: number | undefined;
    if (request.durationMs !== undefined) {
      if (
        typeof request.durationMs !== "number" ||
        !Number.isInteger(request.durationMs) ||
        request.durationMs < MIN_DURATION_MS ||
        request.durationMs > MAX_DURATION_MS
      ) {
        throw new Error(
          `Invalid toast duration: must be an integer from ${MIN_DURATION_MS} to ${MAX_DURATION_MS} milliseconds`,
        );
      }
      duration = request.durationMs;
    }

    try {
      const prompt = context.getUIContext().getPromptAction();
      if (duration === undefined) {
        prompt.showToast({ message: request.message });
      } else {
        prompt.showToast({ message: request.message, duration });
      }
    } catch (error) {
      const message = formatPlatformError(error);
      hilog.error(DOMAIN, TAG, "show failed: %{public}s", message);
      throw new Error(message);
    }

    if (!context.isActive()) {
      throw new Error("Toast bridge session became inactive while showing");
    }
    return {
      typeName: ACKNOWLEDGEMENT_TYPE,
      value: new BridgeAcknowledgement(true),
    };
  }
}
