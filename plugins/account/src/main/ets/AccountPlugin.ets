import { authentication } from "@kit.AccountKit";
import { util } from "@kit.ArkTS";
import { hilog } from "@kit.PerformanceAnalysisKit";
import { common } from "@kit.AbilityKit";
import { BusinessError } from "@kit.BasicServicesKit";
import {
  AsyncPluginBase,
  BridgeAcknowledgement,
  BridgeCallContext,
  BridgeContextRequirement,
  BridgeTypedValue,
  DOMAIN,
  expectBridgeRequestType,
} from "@ohos-rs/ability";

const PLUGIN_ID = "ohos.account";
const TAG = "AccountPlugin.ets";

const LOGIN_REQUEST_TYPE = "ohos.account.LoginRequest";
const LOGIN_RESPONSE_TYPE = "ohos.account.CredentialResponse";
const LOGOUT_REQUEST_TYPE = "ohos.account.LogoutRequest";
const LOGOUT_RESPONSE_TYPE = "ohos.account.LogoutResponse";

const CODE_STATE_MISMATCH = 1001502002;

/** Credential fields returned by Account Kit's LoginWithHuaweiIDCredential. */
class AccountLoginResponse {
  readonly openId: string;
  readonly unionId: string;
  readonly authorizationCode: string;
  // Omit when absent so napi-ohos decodes Option<String> = None cleanly (never null).
  readonly idToken?: string;

  constructor(openId: string, unionId: string, authorizationCode: string, idToken?: string) {
    this.openId = openId;
    this.unionId = unionId;
    this.authorizationCode = authorizationCode;
    if (idToken !== undefined && idToken.length > 0) {
      this.idToken = idToken;
    }
  }
}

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

async function loginWithHuaweiID(
  forceLogin: boolean,
  abilityContext: common.UIAbilityContext,
): Promise<AccountLoginResponse> {
  try {
    const request = new authentication.HuaweiIDProvider().createLoginWithHuaweiIDRequest();
    request.forceLogin = forceLogin;
    request.state = util.generateRandomUUID();

    const controller = new authentication.AuthenticationController(abilityContext);
    const response = (await controller.executeRequest(
      request,
    )) as authentication.LoginWithHuaweiIDResponse;

    if (response.state && request.state !== response.state) {
      throw new Error(`${CODE_STATE_MISMATCH}:state mismatch (possible CSRF)`);
    }

    const credential = response.data;
    return new AccountLoginResponse(
      credential?.openID ?? "",
      credential?.unionID ?? "",
      credential?.authorizationCode ?? "",
      credential?.idToken,
    );
  } catch (err) {
    logError("loginWithHuaweiID", err);
    throw normalizeError(err);
  }
}

export class AccountPlugin extends AsyncPluginBase {
  readonly id = PLUGIN_ID;
  readonly requires: BridgeContextRequirement[] = ["ability"];

  async invokeAsync(
    action: string,
    payload: BridgeTypedValue,
    context: BridgeCallContext,
  ): Promise<BridgeTypedValue> {
    if (!context.isActive()) {
      throw new Error("Account bridge session is no longer active");
    }

    if (action === "login") {
      expectBridgeRequestType(payload, PLUGIN_ID, action, LOGIN_REQUEST_TYPE);
      const info = await loginWithHuaweiID(true, context.abilityContext);
      if (!context.isActive()) {
        throw new Error("Account bridge session ended during login");
      }
      return { typeName: LOGIN_RESPONSE_TYPE, value: info };
    }

    if (action === "silent-login") {
      expectBridgeRequestType(payload, PLUGIN_ID, action, LOGIN_REQUEST_TYPE);
      const info = await loginWithHuaweiID(false, context.abilityContext);
      if (!context.isActive()) {
        throw new Error("Account bridge session ended during silent-login");
      }
      return { typeName: LOGIN_RESPONSE_TYPE, value: info };
    }

    if (action === "logout") {
      expectBridgeRequestType(payload, PLUGIN_ID, action, LOGOUT_REQUEST_TYPE);
      await this.performLogout(context.abilityContext);
      if (!context.isActive()) {
        throw new Error("Account bridge session ended during logout");
      }
      return { typeName: LOGOUT_RESPONSE_TYPE, value: new BridgeAcknowledgement(true) };
    }

    throw new Error(`Unsupported ${PLUGIN_ID} action '${action}'`);
  }

  private async performLogout(abilityContext: common.UIAbilityContext): Promise<void> {
    try {
      const request = new authentication.HuaweiIDProvider().createCancelAuthorizationRequest();
      const controller = new authentication.AuthenticationController(abilityContext);
      await controller.executeRequest(request);
    } catch (err) {
      logError("logout", err);
      throw normalizeError(err);
    }
  }
}
