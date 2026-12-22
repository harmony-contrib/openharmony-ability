import abilityAccessCtrl, { Permissions } from "@ohos.abilityAccessCtrl";
import { bundleManager } from "@kit.AbilityKit";
import { deviceInfo } from "@kit.BasicServicesKit";
import common from "@ohos.app.ability.common";
import { BusinessError } from "@ohos.base";
import hilog from "@ohos.hilog";
import {
  AsyncPluginBase,
  BridgeCallContext,
  BridgeContextRequirement,
  BridgeTypedValue,
  DOMAIN,
  expectBridgeRequestType,
} from "@ohos-rs/ability";

const TAG = "PermissionBridgePlugin";
const PLUGIN_ID = "ohos.permission";
const REQUEST_FAILED = -1;
const PERMISSION_REQUEST_TYPE = "ohos.permission.PermissionRequest";
const PERMISSION_RESPONSE_TYPE = "ohos.permission.PermissionResponse";
const PERMISSION_STATUS_RESPONSE_TYPE = "ohos.permission.PermissionStatusResponse";

interface PermissionRequestPayload {
  permissions: string[];
}

class PermissionResponse {
  readonly codes: number[];

  constructor(codes: number[]) {
    this.codes = codes;
  }
}

class PermissionStatusResponse {
  readonly statuses: number[];

  constructor(statuses: number[]) {
    this.statuses = statuses;
  }
}

function parsePermissions(action: string, payload: BridgeTypedValue): string[] {
  expectBridgeRequestType(payload, PLUGIN_ID, action, PERMISSION_REQUEST_TYPE);
  const request = payload.value as PermissionRequestPayload;
  if (!request || !Array.isArray(request.permissions) || request.permissions.length === 0) {
    throw new Error("Invalid permission request: permissions must be a non-empty array");
  }
  if (
    request.permissions.some((permission) => typeof permission !== "string" || !permission.trim())
  ) {
    throw new Error("Invalid permission request: permissions must contain only non-empty strings");
  }
  return request.permissions;
}

function resolveHostAbilityContext(context: BridgeCallContext): common.UIAbilityContext {
  try {
    const hostContext = context.getWindow().getUIContext().getHostContext();
    if (hostContext !== undefined && hostContext !== null) {
      return hostContext as common.UIAbilityContext;
    }
  } catch {
    // Calling component window may not be attached yet; fall back to the Ability context.
  }
  return context.abilityContext;
}

function formatPermissionError(error: ESObject): string {
  const err = error as BusinessError;
  if (err && typeof err.code === "number") {
    return `${err.code}:${err.message ?? "Permission request failed"}`;
  }
  if (error instanceof Error) {
    return error.message;
  }
  return String(error);
}

function permissionCodes(permissions: string[], results: number[]): number[] {
  const codes: number[] = [];
  for (let index = 0; index < permissions.length; index++) {
    codes.push(results[index] ?? REQUEST_FAILED);
  }
  return codes;
}

export class PermissionPlugin extends AsyncPluginBase {
  readonly id = PLUGIN_ID;
  readonly requires: BridgeContextRequirement[] = ["ability"];

  async invokeAsync(
    action: string,
    payload: BridgeTypedValue,
    context: BridgeCallContext,
  ): Promise<BridgeTypedValue> {
    if (!context.isActive()) {
      throw new Error("Ability is no longer active");
    }
    if (action !== "request" && action !== "get-status" && action !== "request-in-settings") {
      throw new Error(`Unsupported ohos.permission action '${action}'`);
    }
    const permissions = parsePermissions(action, payload);
    const manager = abilityAccessCtrl.createAtManager();
    const abilityContext = resolveHostAbilityContext(context);

    if (action === "get-status") {
      try {
        const bundleInfo = bundleManager.getBundleInfoForSelfSync(
          bundleManager.BundleFlag.GET_BUNDLE_INFO_WITH_APPLICATION,
        );
        const tokenId = bundleInfo.appInfo.accessTokenId;
        const statuses = permissions.map((permission) =>
          manager.checkAccessTokenSync(tokenId, permission as Permissions),
        );
        if (!context.isActive()) {
          throw new Error("Ability was destroyed while permission status was being read");
        }
        return {
          typeName: PERMISSION_STATUS_RESPONSE_TYPE,
          value: new PermissionStatusResponse(statuses),
        };
      } catch (error) {
        const message = formatPermissionError(error);
        hilog.error(DOMAIN, TAG, "status failed: %{public}s", message);
        throw new Error(message);
      }
    }

    if (action === "request-in-settings") {
      if (deviceInfo.sdkApiVersion < 12) {
        throw new Error("requestPermissionOnSetting requires API 12 or newer");
      }
      try {
        const result = await manager.requestPermissionOnSetting(
          abilityContext,
          permissions as Permissions[],
        );
        if (!context.isActive()) {
          throw new Error("Ability was destroyed while settings authorization was pending");
        }
        return {
          typeName: PERMISSION_RESPONSE_TYPE,
          value: new PermissionResponse(permissionCodes(permissions, result || [])),
        };
      } catch (error) {
        const message = formatPermissionError(error);
        hilog.error(DOMAIN, TAG, "request-in-settings failed: %{public}s", message);
        throw new Error(message);
      }
    }

    let authResults: number[];
    try {
      const result = await manager.requestPermissionsFromUser(
        abilityContext,
        permissions as Permissions[],
      );
      authResults = result.authResults || [];
    } catch (error) {
      const message = formatPermissionError(error);
      hilog.error(DOMAIN, TAG, "request failed: %{public}s", message);
      throw new Error(message);
    }
    if (!context.isActive()) {
      throw new Error("Ability was destroyed while permission request was pending");
    }
    return {
      typeName: PERMISSION_RESPONSE_TYPE,
      value: new PermissionResponse(permissionCodes(permissions, authResults)),
    };
  }
}
