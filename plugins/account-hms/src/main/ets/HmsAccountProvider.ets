import { common } from "@kit.AbilityKit";
import { authentication } from "@kit.AccountKit";
import { util } from "@kit.ArkTS";
import { BusinessError } from "@kit.BasicServicesKit";
import { hilog } from "@kit.PerformanceAnalysisKit";
import { DOMAIN } from "@ohos-rs/ability";
import type { AccountCredential, AccountPlatformProvider } from "@ohos-rs/ability-plugin-account";

const ACCOUNT_AUTH_SYSCAP = "SystemCapability.AuthenticationServices.HuaweiID.Auth";
const TAG = "HmsAccountProvider.ets";
const CODE_STATE_MISMATCH = 1001502002;

function logError(op: string, err: ESObject): void {
  const e = err as BusinessError;
  const msg =
    e && e.code !== undefined && e.message !== undefined ? `${e.code}:${e.message}` : String(err);
  try {
    hilog.error(DOMAIN, TAG, "%{public}s failed: %{public}s", op, msg);
  } catch {
    console.error(`[${TAG}] ${op} failed: ${msg}`);
  }
}

function normalizeError(err: ESObject): Error {
  const e = err as BusinessError;
  if (e && e.code !== undefined && e.message !== undefined) {
    return new Error(`${e.code}:${e.message}`);
  }
  if (err instanceof Error) {
    return err as Error;
  }
  return new Error(String(err));
}

export class HmsAccountProvider implements AccountPlatformProvider {
  private ensureCapability(): void {
    if (!canIUse(ACCOUNT_AUTH_SYSCAP)) {
      throw new Error("Unsupported: Huawei Account authentication is unavailable on this device");
    }
  }

  async login(context: common.UIAbilityContext, forceLogin: boolean): Promise<AccountCredential> {
    this.ensureCapability();
    try {
      const request = new authentication.HuaweiIDProvider().createLoginWithHuaweiIDRequest();
      request.forceLogin = forceLogin;
      request.state = util.generateRandomUUID();

      const controller = new authentication.AuthenticationController(context);
      const response = (await controller.executeRequest(
        request,
      )) as authentication.LoginWithHuaweiIDResponse;

      if (response.state && request.state !== response.state) {
        throw new Error(`${CODE_STATE_MISMATCH}:state mismatch (possible CSRF)`);
      }

      const credential = response.data;
      const result: AccountCredential = {
        openId: credential?.openID ?? "",
        unionId: credential?.unionID ?? "",
        authorizationCode: credential?.authorizationCode ?? "",
      };
      if (credential?.idToken !== undefined && credential.idToken.length > 0) {
        result.idToken = credential.idToken;
      }
      return result;
    } catch (err) {
      logError("loginWithHuaweiID", err);
      throw normalizeError(err);
    }
  }

  async logout(context: common.UIAbilityContext): Promise<void> {
    this.ensureCapability();
    try {
      const request = new authentication.HuaweiIDProvider().createCancelAuthorizationRequest();
      const controller = new authentication.AuthenticationController(context);
      await controller.executeRequest(request);
    } catch (err) {
      logError("logout", err);
      throw normalizeError(err);
    }
  }
}
