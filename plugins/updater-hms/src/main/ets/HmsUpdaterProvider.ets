import { bundleManager, common } from "@kit.AbilityKit";
import { updateManager } from "@kit.AppGalleryKit";
import { BusinessError } from "@kit.BasicServicesKit";
import { hilog } from "@kit.PerformanceAnalysisKit";
import { DOMAIN } from "@ohos-rs/ability";
import type { UpdateCheckResult, UpdaterPlatformProvider } from "@ohos-rs/ability-plugin-updater";

const APPGALLERY_UPDATE_SYSCAP = "SystemCapability.AppGalleryService.Distribution.Update";
const TAG = "HmsUpdaterProvider.ets";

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

export class HmsUpdaterProvider implements UpdaterPlatformProvider {
  private ensureCapability(): void {
    if (!canIUse(APPGALLERY_UPDATE_SYSCAP)) {
      throw new Error("Unsupported: AppGallery update service is unavailable on this device");
    }
  }

  async checkForUpdate(context: common.UIAbilityContext): Promise<UpdateCheckResult> {
    this.ensureCapability();
    try {
      const checkResult = await updateManager.checkAppUpdate(context);

      if (checkResult.updateAvailable !== updateManager.UpdateAvailableCode.LATER_VERSION_EXIST) {
        hilog.info(DOMAIN, TAG, "No update available");
        const noUpdate: UpdateCheckResult = { available: false };
        return noUpdate;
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
      const result: UpdateCheckResult = { available: true };
      if (version !== undefined) {
        result.version = version;
      }
      if (versionCode !== undefined) {
        result.versionCode = versionCode;
      }
      return result;
    } catch (err) {
      const wrapped = wrapBusinessError(err);
      hilog.error(DOMAIN, TAG, "checkAppUpdate failed: %{public}s", wrapped.message);
      throw wrapped;
    }
  }

  async downloadAndInstall(context: common.UIAbilityContext): Promise<void> {
    this.ensureCapability();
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
