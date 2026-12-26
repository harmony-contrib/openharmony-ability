import {
  AsyncPluginBase,
  BridgeCallContext,
  BridgeContextRequirement,
  BridgeTypedValue,
} from "@ohos-rs/ability";

/** Registration compatibility only. All HUKS operations use the native Rust facade. */
export class HuksPlugin extends AsyncPluginBase {
  readonly id = "ohos.huks";
  readonly requires: BridgeContextRequirement[] = [];

  async invokeAsync(
    action: string,
    _payload: BridgeTypedValue,
    context: BridgeCallContext,
  ): Promise<BridgeTypedValue> {
    if (!context.isActive()) {
      throw new Error("Bridge session is no longer active");
    }
    throw new Error(`Unsupported ohos.huks action '${action}': use the native Rust HUKS facade`);
  }
}
