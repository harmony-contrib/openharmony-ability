import { ConfigurationConstant, Want } from "@kit.AbilityKit";
import { BusinessError } from "@kit.BasicServicesKit";
import {
  BridgeCallContext,
  BridgeTypedValue,
  BridgeContextRequirement,
  SyncPluginBase,
} from "@ohos-rs/ability";

const TERMINATE_REQUEST_TYPE = "ohos.app_control.TerminateRequest";
const TERMINATE_RESPONSE_TYPE = "ohos.app_control.TerminateResponse";
const RESTART_REQUEST_TYPE = "ohos.app_control.RestartRequest";
const RESTART_RESPONSE_TYPE = "ohos.app_control.RestartResponse";
const SET_COLOR_MODE_REQUEST_TYPE = "ohos.app_control.SetColorModeRequest";
const SET_COLOR_MODE_RESPONSE_TYPE = "ohos.app_control.SetColorModeResponse";
const SET_COLOR_MODE_COMPLETED_EVENT_TYPE = "ohos.app_control.SetColorModeCompletedEvent";
const HIDE_ABILITY_REQUEST_TYPE = "ohos.app_control.HideAbilityRequest";
const HIDE_ABILITY_RESPONSE_TYPE = "ohos.app_control.HideAbilityResponse";
const SHOW_ABILITY_REQUEST_TYPE = "ohos.app_control.ShowAbilityRequest";
const SHOW_ABILITY_RESPONSE_TYPE = "ohos.app_control.ShowAbilityResponse";

interface TerminateRequest {
  code: number;
}

interface SetColorModeRequest {
  colorMode: number;
  requestId?: number;
}

class TerminateResponse {
  readonly accepted: boolean;

  constructor(accepted: boolean) {
    this.accepted = accepted;
  }
}

class RestartResponse {
  readonly accepted: boolean;

  constructor(accepted: boolean) {
    this.accepted = accepted;
  }
}

class SetColorModeResponse {
  readonly accepted: boolean;

  constructor(accepted: boolean) {
    this.accepted = accepted;
  }
}

class SetColorModeCompletedPayload {
  readonly requestId: number;
  readonly success: boolean;
  readonly code: number;
  readonly message: string;

  constructor(requestId: number, success: boolean, code: number, message: string) {
    this.requestId = requestId;
    this.success = success;
    this.code = code;
    this.message = message;
  }
}

class HideAbilityResponse {
  readonly accepted: boolean;

  constructor(accepted: boolean) {
    this.accepted = accepted;
  }
}

class ShowAbilityResponse {
  readonly accepted: boolean;

  constructor(accepted: boolean) {
    this.accepted = accepted;
  }
}

function errorCode(err: ESObject): number {
  const code = (err as BusinessError)?.code;
  return typeof code === "number" ? code : -1;
}

function errorMessage(err: ESObject): string {
  const message = (err as BusinessError)?.message;
  if (typeof message === "string") {
    return message;
  }
  return String(err);
}

function parseTerminateRequest(payload: BridgeTypedValue): TerminateRequest {
  if (payload.typeName !== TERMINATE_REQUEST_TYPE || typeof payload.value !== "object") {
    throw new Error(`ohos.app-control.terminate requires bridge type ${TERMINATE_REQUEST_TYPE}`);
  }
  const request = payload.value as TerminateRequest;
  if (!Number.isInteger(request?.code)) {
    throw new Error("terminate.code must be an integer");
  }
  return request;
}

function parseSetColorModeRequest(payload: BridgeTypedValue): SetColorModeRequest {
  if (payload.typeName !== SET_COLOR_MODE_REQUEST_TYPE || typeof payload.value !== "object") {
    throw new Error(
      `ohos.app-control.set-color-mode requires bridge type ${SET_COLOR_MODE_REQUEST_TYPE}`,
    );
  }
  const request = payload.value as SetColorModeRequest;
  if (!Number.isInteger(request?.colorMode)) {
    throw new Error("set-color-mode.colorMode must be an integer");
  }
  if (request.requestId !== undefined && !Number.isInteger(request.requestId)) {
    throw new Error("set-color-mode.requestId must be an integer when present");
  }
  return request;
}

export class AppControlPlugin extends SyncPluginBase {
  readonly id = "ohos.app-control";
  readonly requires: BridgeContextRequirement[] = ["ability"];

  invokeSync(
    action: string,
    payload: BridgeTypedValue,
    context: BridgeCallContext,
  ): BridgeTypedValue {
    if (action === "restart") {
      if (!context.isActive()) {
        throw new Error("App-control bridge session is no longer active");
      }
      if (
        payload.typeName !== RESTART_REQUEST_TYPE ||
        typeof payload.value !== "object" ||
        payload.value === null
      ) {
        throw new Error(`ohos.app-control.restart requires bridge type ${RESTART_REQUEST_TYPE}`);
      }
      const ability = context.abilityContext;
      const want: Want = {
        bundleName: ability.abilityInfo.bundleName,
        moduleName: ability.abilityInfo.moduleName,
        abilityName: ability.abilityInfo.name,
      };
      const applicationContext = ability.getApplicationContext();
      if (typeof applicationContext.restartApp !== "function") {
        throw new Error(
          "restart requires API level 12+ on OpenHarmony (restartApp is unavailable)",
        );
      }
      applicationContext.restartApp(want);
      return { typeName: RESTART_RESPONSE_TYPE, value: new RestartResponse(true) };
    }

    if (action === "terminate") {
      const request = parseTerminateRequest(payload);
      const ctx = context.abilityContext;
      console.info(`[AppControl] terminateSelf requested (exit code ${request.code} is advisory)`);
      setTimeout(() => {
        try {
          ctx.terminateSelf().catch((e: BusinessError) => {
            console.error(`[AppControl] terminateSelf failed: ${e.code} ${e.message}`);
          });
        } catch (err) {
          console.error(`[AppControl] terminateSelf threw: ${String(err)}`);
        }
      }, 0);
      return { typeName: TERMINATE_RESPONSE_TYPE, value: new TerminateResponse(true) };
    }

    if (action === "set-color-mode") {
      const request = parseSetColorModeRequest(payload);
      this.setAppColorMode(request.colorMode, request.requestId, context);
      return { typeName: SET_COLOR_MODE_RESPONSE_TYPE, value: new SetColorModeResponse(true) };
    }

    if (action === "hide-ability") {
      const ctx = context.abilityContext;
      ctx.hideAbility();
      return { typeName: HIDE_ABILITY_RESPONSE_TYPE, value: new HideAbilityResponse(true) };
    }

    if (action === "show-ability") {
      const ctx = context.abilityContext;
      const want: Want = {
        bundleName: ctx.abilityInfo.bundleName,
        abilityName: ctx.abilityInfo.name,
      };
      ctx.startAbility(want).catch((e: BusinessError) => {
        console.error(`[AppControl] showAbility failed: ${e.code} ${e.message}`);
      });
      return { typeName: SHOW_ABILITY_RESPONSE_TYPE, value: new ShowAbilityResponse(true) };
    }

    throw new Error(`Unsupported ohos.app-control action '${action}'`);
  }

  private setAppColorMode(
    code: number,
    requestId: number | undefined,
    context: BridgeCallContext,
  ): void {
    let colorMode: ConfigurationConstant.ColorMode;
    switch (code) {
      case 0:
        colorMode = ConfigurationConstant.ColorMode.COLOR_MODE_DARK;
        break;
      case 1:
        colorMode = ConfigurationConstant.ColorMode.COLOR_MODE_LIGHT;
        break;
      default:
        colorMode = ConfigurationConstant.ColorMode.COLOR_MODE_NOT_SET;
        break;
    }

    const applicationContext = context.abilityContext.getApplicationContext();

    // Defer setColorMode to the next event-loop tick to avoid N-API re-entrancy
    // deadlock (setColorMode synchronously fires onConfigurationUpdate).
    setTimeout(() => {
      try {
        applicationContext.setColorMode(colorMode);
        if (requestId !== undefined) {
          try {
            this.getContext().invokeNativeSync(
              "set-color-mode-completed",
              SET_COLOR_MODE_COMPLETED_EVENT_TYPE,
              "std.bool",
              new SetColorModeCompletedPayload(requestId, true, 0, ""),
            );
          } catch (notifyErr) {
            console.error(`[AppControl] setColorMode success notify failed: ${String(notifyErr)}`);
          }
        }
      } catch (e) {
        console.error(`[AppControl] setColorMode failed: ${errorCode(e)} ${errorMessage(e)}`);
        if (requestId !== undefined) {
          try {
            this.getContext().invokeNativeSync(
              "set-color-mode-completed",
              SET_COLOR_MODE_COMPLETED_EVENT_TYPE,
              "std.bool",
              new SetColorModeCompletedPayload(requestId, false, errorCode(e), errorMessage(e)),
            );
          } catch (notifyErr) {
            console.error(`[AppControl] setColorMode failure notify failed: ${String(notifyErr)}`);
          }
        }
      }
    }, 0);
  }
}
