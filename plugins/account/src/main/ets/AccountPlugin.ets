import { common } from "@kit.AbilityKit";
import {
  AsyncPluginBase,
  BridgeAcknowledgement,
  BridgeCallContext,
  BridgeContextRequirement,
  BridgeTypedValue,
  expectBridgeRequestType,
} from "@ohos-rs/ability";

const PLUGIN_ID = "ohos.account";

const LOGIN_REQUEST_TYPE = "ohos.account.LoginRequest";
const LOGIN_RESPONSE_TYPE = "ohos.account.CredentialResponse";
const LOGOUT_REQUEST_TYPE = "ohos.account.LogoutRequest";
const LOGOUT_RESPONSE_TYPE = "ohos.account.LogoutResponse";

export interface AccountCredential {
  openId: string;
  unionId: string;
  authorizationCode: string;
  idToken?: string;
}

export interface AccountPlatformProvider {
  login(context: common.UIAbilityContext, forceLogin: boolean): Promise<AccountCredential>;
  logout(context: common.UIAbilityContext): Promise<void>;
}

export interface AccountPluginOptions {
  provider?: AccountPlatformProvider;
}

export class UnsupportedAccountPlatformProvider implements AccountPlatformProvider {
  async login(_context: common.UIAbilityContext, _forceLogin: boolean): Promise<AccountCredential> {
    throw new Error(
      "Unsupported: account authentication requires an HMS or custom AccountPlatformProvider",
    );
  }

  async logout(_context: common.UIAbilityContext): Promise<void> {
    throw new Error(
      "Unsupported: account authentication requires an HMS or custom AccountPlatformProvider",
    );
  }
}

function isAccountPlatformProvider(value: AccountPlatformProvider | AccountPluginOptions): boolean {
  const candidate = value as AccountPlatformProvider;
  return typeof candidate.login === "function" && typeof candidate.logout === "function";
}

/** Normalized credential payload returned across the N-API bridge. */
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

function normalizeCredential(credential: AccountCredential): AccountLoginResponse {
  return new AccountLoginResponse(
    credential.openId ?? "",
    credential.unionId ?? "",
    credential.authorizationCode ?? "",
    credential.idToken,
  );
}

export class AccountPlugin extends AsyncPluginBase {
  readonly id = PLUGIN_ID;
  readonly requires: BridgeContextRequirement[] = ["ability"];
  private readonly provider: AccountPlatformProvider;

  constructor(optionsOrProvider?: AccountPlatformProvider | AccountPluginOptions) {
    super();
    let resolvedProvider: AccountPlatformProvider | undefined = undefined;
    if (optionsOrProvider !== undefined) {
      if (isAccountPlatformProvider(optionsOrProvider)) {
        resolvedProvider = optionsOrProvider as AccountPlatformProvider;
      } else {
        resolvedProvider = (optionsOrProvider as AccountPluginOptions).provider;
      }
    }
    this.provider = resolvedProvider ?? new UnsupportedAccountPlatformProvider();
  }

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
      const credential = await this.provider.login(context.abilityContext, true);
      if (!context.isActive()) {
        throw new Error("Account bridge session ended during login");
      }
      return { typeName: LOGIN_RESPONSE_TYPE, value: normalizeCredential(credential) };
    }

    if (action === "silent-login") {
      expectBridgeRequestType(payload, PLUGIN_ID, action, LOGIN_REQUEST_TYPE);
      const credential = await this.provider.login(context.abilityContext, false);
      if (!context.isActive()) {
        throw new Error("Account bridge session ended during silent-login");
      }
      return { typeName: LOGIN_RESPONSE_TYPE, value: normalizeCredential(credential) };
    }

    if (action === "logout") {
      expectBridgeRequestType(payload, PLUGIN_ID, action, LOGOUT_REQUEST_TYPE);
      await this.provider.logout(context.abilityContext);
      if (!context.isActive()) {
        throw new Error("Account bridge session ended during logout");
      }
      return { typeName: LOGOUT_RESPONSE_TYPE, value: new BridgeAcknowledgement(true) };
    }

    throw new Error(`Unsupported ${PLUGIN_ID} action '${action}'`);
  }
}
