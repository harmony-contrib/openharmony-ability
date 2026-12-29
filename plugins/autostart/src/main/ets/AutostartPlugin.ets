import { autoStartupManager, Want } from "@kit.AbilityKit";
import { BusinessError } from "@kit.BasicServicesKit";
import { hilog } from "@kit.PerformanceAnalysisKit";
import deviceInfo from "@ohos.deviceInfo";
import {
  AsyncPluginBase,
  BridgeAcknowledgement,
  BridgeCallContext,
  BridgeContextRequirement,
  BridgeTypedValue,
  DOMAIN,
  expectBridgeRequestType,
} from "@ohos-rs/ability";

const PLUGIN_ID = "ohos.autostart";
const ENABLE_REQUEST_TYPE = "ohos.autostart.EnableRequest";
const DISABLE_REQUEST_TYPE = "ohos.autostart.DisableRequest";
const IS_ENABLED_REQUEST_TYPE = "ohos.autostart.IsEnabledRequest";
const ACKNOWLEDGEMENT_TYPE = "ohos.autostart.Acknowledgement";
const IS_ENABLED_RESPONSE_TYPE = "ohos.autostart.IsEnabledResponse";

class AutostartIsEnabledResponse {
  readonly enabled: boolean;

  constructor(enabled: boolean) {
    this.enabled = enabled;
  }
}

function ack(accepted: boolean): BridgeTypedValue {
  return {
    typeName: ACKNOWLEDGEMENT_TYPE,
    value: new BridgeAcknowledgement(accepted),
  };
}

function wrapBusinessError(err: ESObject): Error {
  const error = err as BusinessError;
  if (error && typeof error.code === "number") {
    return new Error(`${error.code}:${error.message ?? ""}`);
  }
  if (err instanceof Error) {
    return err as Error;
  }
  return new Error(String(err));
}

const DEFAULT_SETTINGS_WANT: Want = {
  bundleName: "com.huawei.hmos.settings",
  abilityName: "com.huawei.hmos.settings.MainAbility",
  uri: "pc_app_setup_settings",
};

export interface AutostartPluginOptions {
  settingsWant?: Want;
}

export class AutostartPlugin extends AsyncPluginBase {
  readonly id = PLUGIN_ID;
  readonly requires: BridgeContextRequirement[] = ["ability"];
  private readonly settingsWant: Want;

  constructor(options?: AutostartPluginOptions) {
    super();
    this.settingsWant = options?.settingsWant ?? DEFAULT_SETTINGS_WANT;
  }

  async invokeAsync(
    action: string,
    payload: BridgeTypedValue,
    context: BridgeCallContext,
  ): Promise<BridgeTypedValue> {
    if (!context.isActive()) {
      throw new Error("Autostart bridge session is no longer active");
    }

    if (action === "enable") {
      expectBridgeRequestType(payload, PLUGIN_ID, action, ENABLE_REQUEST_TYPE);
      return ack(await this.openAutostartSettings(context));
    }

    if (action === "disable") {
      expectBridgeRequestType(payload, PLUGIN_ID, action, DISABLE_REQUEST_TYPE);
      return ack(await this.openAutostartSettings(context));
    }

    if (action === "is-enabled") {
      expectBridgeRequestType(payload, PLUGIN_ID, action, IS_ENABLED_REQUEST_TYPE);
      const enabled = await this.queryAutostartStatus(context);
      return {
        typeName: IS_ENABLED_RESPONSE_TYPE,
        value: new AutostartIsEnabledResponse(enabled),
      };
    }

    throw new Error(`Unsupported ${PLUGIN_ID} action '${action}'`);
  }

  private async openAutostartSettings(context: BridgeCallContext): Promise<boolean> {
    if (deviceInfo.deviceType !== "2in1" && deviceInfo.deviceType !== "pc") {
      hilog.warn(
        DOMAIN,
        "Autostart",
        "settings page is PC/2in1-only; refusing startAbility on %{public}s",
        deviceInfo.deviceType,
      );
      return false;
    }
    try {
      await context.abilityContext.startAbility(this.settingsWant);
    } catch (err) {
      const wrapped = wrapBusinessError(err);
      hilog.error(DOMAIN, "Autostart", "startAbility failed: %{public}s", wrapped.message);
      throw wrapped;
    }
    if (!context.isActive()) {
      throw new Error("Autostart bridge session ended during settings launch");
    }
    return true;
  }

  private async queryAutostartStatus(context: BridgeCallContext): Promise<boolean> {
    if (deviceInfo.sdkApiVersion < 21) {
      return false;
    }
    let enabled: boolean;
    try {
      enabled = await autoStartupManager.getAutoStartupStatusForSelf();
    } catch (err) {
      const error = err as BusinessError;
      if (error && error.code === 801) {
        return false;
      }
      const wrapped = wrapBusinessError(err);
      hilog.error(
        DOMAIN,
        "Autostart",
        "getAutoStartupStatusForSelf failed: %{public}s",
        wrapped.message,
      );
      throw wrapped;
    }
    if (!context.isActive()) {
      throw new Error("Autostart bridge session ended during status query");
    }
    return enabled;
  }
}
