import { bundleManager, common } from "@kit.AbilityKit";
import { updateManager } from "@kit.AppGalleryKit";
import { BusinessError } from "@kit.BasicServicesKit";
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

const PLUGIN_ID = "ohos.updater";
const TAG = "UpdaterPlugin.ets";

const CHECK_REQUEST_TYPE = "ohos.updater.CheckRequest";
const CHECK_RESPONSE_TYPE = "ohos.updater.UpdateStatusResponse";
const DOWNLOAD_AND_INSTALL_REQUEST_TYPE = "ohos.updater.DownloadAndInstallRequest";
const DOWNLOAD_AND_INSTALL_RESPONSE_TYPE = "ohos.updater.DownloadAndInstallResponse";

/** Result of probing AppGallery for a newer release. */
class UpdaterCheckResponse {
  readonly available: boolean;
  // Omit absent optional fields (never null) so derived napi-ohos decoding maps them to None.
  readonly version?: string;
  readonly versionCode?: number;

  constructor(available: boolean, version?: string, versionCode?: number) {
    this.available = available;
    if (version !== undefined && version.length > 0) {
      this.version = version;
    }
    if (
      versionCode !== undefined &&
      Number.isInteger(versionCode) &&
      versionCode >= 0 &&
      versionCode <= 0xffffffff
    ) {
      this.versionCode = versionCode;
    }
  }
}

interface VersionedCheckResult {
  versionName?: string;
  versionCode?: number;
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

export class UpdaterPlugin extends AsyncPluginBase {
  readonly id = PLUGIN_ID;
  readonly requires: BridgeContextRequirement[] = ["ability"];

  async invokeAsync(
    action: string,
    payload: BridgeTypedValue,
    context: BridgeCallContext,
  ): Promise<BridgeTypedValue> {
    if (!context.isActive()) {
      throw new Error("Updater bridge session is no longer active");
    }

    if (action === "check") {
      expectBridgeRequestType(payload, PLUGIN_ID, action, CHECK_REQUEST_TYPE);
      const result = await this.checkForUpdate(context.abilityContext);
      if (!context.isActive()) {
        throw new Error("Updater bridge session ended during check");
      }
      return { typeName: CHECK_RESPONSE_TYPE, value: result };
    }

    if (action === "download-and-install") {
      expectBridgeRequestType(payload, PLUGIN_ID, action, DOWNLOAD_AND_INSTALL_REQUEST_TYPE);
      await this.showUpdateDialog(context.abilityContext);
      if (!context.isActive()) {
        throw new Error("Updater bridge session ended during download-and-install");
      }
      return {
        typeName: DOWNLOAD_AND_INSTALL_RESPONSE_TYPE,
        value: new BridgeAcknowledgement(true),
      };
    }

    throw new Error(`Unsupported ${PLUGIN_ID} action '${action}'`);
  }

  private async checkForUpdate(context: common.UIAbilityContext): Promise<UpdaterCheckResponse> {
    try {
      const checkResult = await updateManager.checkAppUpdate(context);

      if (checkResult.updateAvailable !== updateManager.UpdateAvailableCode.LATER_VERSION_EXIST) {
        hilog.info(DOMAIN, TAG, "No update available");
        return new UpdaterCheckResponse(false);
      }

      let currentVersion = "";
      try {
        const bundleInfo = bundleManager.getBundleInfoForSelfSync(
          bundleManager.BundleFlag.GET_BUNDLE_INFO_DEFAULT,
        );
        currentVersion = bundleInfo.versionName || "";
      } catch (err) {
        hilog.warn(DOMAIN, TAG, "Failed to read current bundle info: %{public}s", String(err));
      }

      const versioned = checkResult as VersionedCheckResult;
      const version =
        typeof versioned.versionName === "string" && versioned.versionName.length > 0
          ? versioned.versionName
          : undefined;
      const versionCode =
        typeof versioned.versionCode === "number" ? versioned.versionCode : undefined;

      hilog.info(
        DOMAIN,
        TAG,
        "Update available: current=%{public}s target=%{public}s",
        currentVersion || "(unknown)",
        version ?? "(unspecified)",
      );
      return new UpdaterCheckResponse(true, version, versionCode);
    } catch (err) {
      const wrapped = wrapBusinessError(err);
      hilog.error(DOMAIN, TAG, "checkAppUpdate failed: %{public}s", wrapped.message);
      throw wrapped;
    }
  }

  private async showUpdateDialog(context: common.UIAbilityContext): Promise<void> {
    try {
      const resultCode = await updateManager.showUpdateDialog(context);
      if (resultCode !== updateManager.ShowUpdateResultCode.SHOW_DIALOG_SUCCESS) {
        throw new Error(`showUpdateDialog returned failure code: ${resultCode}`);
      }
      hilog.info(DOMAIN, TAG, "Update dialog shown successfully");
    } catch (err) {
      const wrapped = wrapBusinessError(err);
      hilog.error(DOMAIN, TAG, "showUpdateDialog failed: %{public}s", wrapped.message);
      throw wrapped;
    }
  }
}
