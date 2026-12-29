import { common } from "@kit.AbilityKit";
import {
  AsyncPluginBase,
  BridgeAcknowledgement,
  BridgeCallContext,
  BridgeContextRequirement,
  BridgeTypedValue,
  expectBridgeRequestType,
} from "@ohos-rs/ability";

const PLUGIN_ID = "ohos.updater";

const CHECK_REQUEST_TYPE = "ohos.updater.CheckRequest";
const CHECK_RESPONSE_TYPE = "ohos.updater.UpdateStatusResponse";
const DOWNLOAD_AND_INSTALL_REQUEST_TYPE = "ohos.updater.DownloadAndInstallRequest";
const DOWNLOAD_AND_INSTALL_RESPONSE_TYPE = "ohos.updater.DownloadAndInstallResponse";

export interface UpdateCheckResult {
  available: boolean;
  version?: string;
  versionCode?: number;
}

export interface UpdaterPlatformProvider {
  checkForUpdate(context: common.UIAbilityContext): Promise<UpdateCheckResult>;
  downloadAndInstall(context: common.UIAbilityContext): Promise<void>;
}

export interface UpdaterPluginOptions {
  provider?: UpdaterPlatformProvider;
}

export class UnsupportedUpdaterPlatformProvider implements UpdaterPlatformProvider {
  async checkForUpdate(_context: common.UIAbilityContext): Promise<UpdateCheckResult> {
    throw new Error("Unsupported: app update requires an HMS or custom UpdaterPlatformProvider");
  }

  async downloadAndInstall(_context: common.UIAbilityContext): Promise<void> {
    throw new Error("Unsupported: app update requires an HMS or custom UpdaterPlatformProvider");
  }
}

function isUpdaterPlatformProvider(value: UpdaterPlatformProvider | UpdaterPluginOptions): boolean {
  const candidate = value as UpdaterPlatformProvider;
  return (
    typeof candidate.checkForUpdate === "function" &&
    typeof candidate.downloadAndInstall === "function"
  );
}

/** Normalized result of probing an update backend for a newer release. */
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

function normalizeUpdateResult(result: UpdateCheckResult): UpdaterCheckResponse {
  return new UpdaterCheckResponse(Boolean(result.available), result.version, result.versionCode);
}

export class UpdaterPlugin extends AsyncPluginBase {
  readonly id = PLUGIN_ID;
  readonly requires: BridgeContextRequirement[] = ["ability"];
  private readonly provider: UpdaterPlatformProvider;

  constructor(optionsOrProvider?: UpdaterPlatformProvider | UpdaterPluginOptions) {
    super();
    let resolvedProvider: UpdaterPlatformProvider | undefined = undefined;
    if (optionsOrProvider !== undefined) {
      if (isUpdaterPlatformProvider(optionsOrProvider)) {
        resolvedProvider = optionsOrProvider as UpdaterPlatformProvider;
      } else {
        resolvedProvider = (optionsOrProvider as UpdaterPluginOptions).provider;
      }
    }
    this.provider = resolvedProvider ?? new UnsupportedUpdaterPlatformProvider();
  }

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
      const result = await this.provider.checkForUpdate(context.abilityContext);
      if (!context.isActive()) {
        throw new Error("Updater bridge session ended during check");
      }
      return { typeName: CHECK_RESPONSE_TYPE, value: normalizeUpdateResult(result) };
    }

    if (action === "download-and-install") {
      expectBridgeRequestType(payload, PLUGIN_ID, action, DOWNLOAD_AND_INSTALL_REQUEST_TYPE);
      await this.provider.downloadAndInstall(context.abilityContext);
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
}
