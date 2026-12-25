import { ConfigurationConstant, Want } from "@kit.AbilityKit";
import { BusinessError } from "@kit.BasicServicesKit";
import { hilog } from "@kit.PerformanceAnalysisKit";
import {
  BridgeAcknowledgement,
  BridgeCallContext,
  BridgeContextRequirement,
  BridgeTypedValue,
  DOMAIN,
  expectBridgeRequestType,
  SyncPluginBase,
  WindowManager,
} from "@ohos-rs/ability";

const PLUGIN_ID = "ohos.app-control";
const TERMINATE_REQUEST_TYPE = "ohos.app_control.TerminateRequest";
const TERMINATE_RESPONSE_TYPE = "ohos.app_control.TerminateResponse";
const CLOSE_ABILITY_REQUEST_TYPE = "ohos.app_control.CloseAbilityRequest";
const CLOSE_ABILITY_RESPONSE_TYPE = "ohos.app_control.CloseAbilityResponse";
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

interface CloseAbilityRequest {
  target?: string;
  windowId?: number;
}

interface SetColorModeRequest {
  colorMode: number;
  requestId?: number;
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
  const request = expectBridgeRequestType(
    payload,
    PLUGIN_ID,
    "terminate",
    TERMINATE_REQUEST_TYPE,
  ) as TerminateRequest;
  if (!Number.isInteger(request.code)) {
    throw new Error("terminate.code must be an integer");
  }
  return request;
}

function parseCloseAbilityRequest(payload: BridgeTypedValue): CloseAbilityRequest {
  const request = expectBridgeRequestType(
    payload,
    PLUGIN_ID,
    "close-ability",
    CLOSE_ABILITY_REQUEST_TYPE,
  ) as CloseAbilityRequest;
  if (request.target !== undefined && request.target !== "main" && request.target !== "primary") {
    throw new Error("close-ability.target must be 'main' or 'primary' when present");
  }
  if (
    request.windowId !== undefined &&
    (!Number.isInteger(request.windowId) || request.windowId < 0)
  ) {
    throw new Error("close-ability.windowId must be a non-negative integer when present");
  }
  return request;
}

function parseSetColorModeRequest(payload: BridgeTypedValue): SetColorModeRequest {
  const request = expectBridgeRequestType(
    payload,
    PLUGIN_ID,
    "set-color-mode",
    SET_COLOR_MODE_REQUEST_TYPE,
  ) as SetColorModeRequest;
  if (
    !Number.isInteger(request.colorMode) ||
    (request.colorMode !== 0 && request.colorMode !== 1 && request.colorMode !== 2)
  ) {
    throw new Error("set-color-mode.colorMode must be 0 (Dark), 1 (Light), or 2 (NoSet)");
  }
  if (request.requestId !== undefined && !Number.isInteger(request.requestId)) {
    throw new Error("set-color-mode.requestId must be an integer when present");
  }
  return request;
}

export class AppControlPlugin extends SyncPluginBase {
  readonly id = PLUGIN_ID;
  readonly requires: BridgeContextRequirement[] = ["ability"];

  invokeSync(
    action: string,
    payload: BridgeTypedValue,
    context: BridgeCallContext,
  ): BridgeTypedValue {
    if (!context.isActive()) {
      throw new Error("App-control bridge session is no longer active");
    }

    if (action === "restart") {
      expectBridgeRequestType(payload, PLUGIN_ID, action, RESTART_REQUEST_TYPE);
      const wm = WindowManager.tryGetInstance();
      const ability =
        wm !== null ? (wm.getPrimaryContext() ?? context.abilityContext) : context.abilityContext;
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
      try {
        applicationContext.restartApp(want);
      } catch (error) {
        hilog.error(DOMAIN, "AppControl", "restartApp failed: %{public}s", String(error));
        throw error as Error;
      }
      return { typeName: RESTART_RESPONSE_TYPE, value: new BridgeAcknowledgement(true) };
    }

    if (action === "terminate") {
      const request = parseTerminateRequest(payload);
      hilog.info(
        DOMAIN,
        "AppControl",
        "terminate requested: terminating all UIAbility windows (exit code %{public}d is advisory)",
        request.code,
      );
      const wm = WindowManager.tryGetInstance();
      if (wm !== null) {
        // Fire-and-forget: terminateAllAbilityWindows schedules on setTimeout(0) internally.
        wm.terminateAllAbilityWindows().catch((e: Error): void => {
          hilog.error(
            DOMAIN,
            "AppControl",
            "terminateAllAbilityWindows failed: %{public}s",
            String(e),
          );
        });
      } else {
        const ctx = context.abilityContext;
        setTimeout((): void => {
          try {
            ctx.terminateSelf().catch((e: BusinessError): void => {
              hilog.error(
                DOMAIN,
                "AppControl",
                "terminateSelf failed: %{public}d %{public}s",
                e.code,
                e.message,
              );
            });
          } catch (err) {
            hilog.error(DOMAIN, "AppControl", "terminateSelf threw: %{public}s", String(err));
          }
        }, 0);
      }
      return { typeName: TERMINATE_RESPONSE_TYPE, value: new BridgeAcknowledgement(true) };
    }

    if (action === "close-ability") {
      const request = parseCloseAbilityRequest(payload);
      const wm = WindowManager.tryGetInstance();
      if (wm === null) {
        throw new Error("close-ability requires WindowManager to be initialized");
      }
      // Resolve the target stage explicitly. An explicit windowId always wins (including
      // windowId 0 = main). Otherwise `main` (the default) must never fall back to the promoted
      // primary survivor when stage 0 is already gone (e.g. the system destroyed the main
      // Ability): that would terminate a surviving independent window. Only an explicit
      // `primary` request targets the current primary stage.
      let targetWindowId: number;
      if (request.windowId !== undefined) {
        targetWindowId = request.windowId;
      } else if (request.target === "primary") {
        targetWindowId = wm.getPrimaryWindowId();
      } else {
        targetWindowId = 0;
      }
      if (!wm.closeAbility(targetWindowId)) {
        throw new Error(
          `close-ability target context is unavailable (target=${request.target ?? "main"}, windowId=${request.windowId ?? "main"})`,
        );
      }
      return { typeName: CLOSE_ABILITY_RESPONSE_TYPE, value: new BridgeAcknowledgement(true) };
    }

    if (action === "set-color-mode") {
      const request = parseSetColorModeRequest(payload);
      this.setAppColorMode(request.colorMode, request.requestId, context);
      return { typeName: SET_COLOR_MODE_RESPONSE_TYPE, value: new BridgeAcknowledgement(true) };
    }

    if (action === "hide-ability") {
      expectBridgeRequestType(payload, PLUGIN_ID, action, HIDE_ABILITY_REQUEST_TYPE);
      const wm = WindowManager.tryGetInstance();
      const ctx =
        wm !== null ? (wm.getPrimaryContext() ?? context.abilityContext) : context.abilityContext;
      ctx.hideAbility().catch((e: BusinessError): void => {
        hilog.error(
          DOMAIN,
          "AppControl",
          "hideAbility failed: %{public}d %{public}s",
          e.code,
          e.message,
        );
      });
      return { typeName: HIDE_ABILITY_RESPONSE_TYPE, value: new BridgeAcknowledgement(true) };
    }

    if (action === "show-ability") {
      expectBridgeRequestType(payload, PLUGIN_ID, action, SHOW_ABILITY_REQUEST_TYPE);
      const wm = WindowManager.tryGetInstance();
      const ctx =
        wm !== null ? (wm.getPrimaryContext() ?? context.abilityContext) : context.abilityContext;
      const want: Want = {
        bundleName: ctx.abilityInfo.bundleName,
        moduleName: ctx.abilityInfo.moduleName,
        abilityName: ctx.abilityInfo.name,
      };
      ctx.startAbility(want).catch((e: BusinessError): void => {
        hilog.error(
          DOMAIN,
          "AppControl",
          "showAbility failed: %{public}d %{public}s",
          e.code,
          e.message,
        );
      });
      return { typeName: SHOW_ABILITY_RESPONSE_TYPE, value: new BridgeAcknowledgement(true) };
    }

    throw new Error(`Unsupported ${PLUGIN_ID} action '${action}'`);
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
      case 2:
        colorMode = ConfigurationConstant.ColorMode.COLOR_MODE_NOT_SET;
        break;
      default:
        throw new Error(`Invalid colorMode ${code}`);
    }

    const wm = WindowManager.tryGetInstance();
    const abilityContext =
      wm !== null ? (wm.getPrimaryContext() ?? context.abilityContext) : context.abilityContext;
    const applicationContext = abilityContext.getApplicationContext();

    // Defer setColorMode to the next event-loop tick to avoid N-API re-entrancy
    // deadlock (setColorMode synchronously fires onConfigurationUpdate).
    setTimeout((): void => {
      try {
        const pluginCtx = this.getContext();
        if (!pluginCtx.isActive()) {
          return;
        }
        applicationContext.setColorMode(colorMode);
        if (requestId !== undefined && pluginCtx.isActive()) {
          try {
            pluginCtx.invokeNativeSync(
              "set-color-mode-completed",
              SET_COLOR_MODE_COMPLETED_EVENT_TYPE,
              "std.bool",
              new SetColorModeCompletedPayload(requestId, true, 0, ""),
            );
          } catch (notifyErr) {
            hilog.error(
              DOMAIN,
              "AppControl",
              "setColorMode success notify failed: %{public}s",
              String(notifyErr),
            );
          }
        }
      } catch (e) {
        hilog.error(
          DOMAIN,
          "AppControl",
          "setColorMode failed: %{public}d %{public}s",
          errorCode(e),
          errorMessage(e),
        );
        if (requestId !== undefined) {
          try {
            const pluginCtx = this.getContext();
            if (pluginCtx.isActive()) {
              pluginCtx.invokeNativeSync(
                "set-color-mode-completed",
                SET_COLOR_MODE_COMPLETED_EVENT_TYPE,
                "std.bool",
                new SetColorModeCompletedPayload(requestId, false, errorCode(e), errorMessage(e)),
              );
            }
          } catch (notifyErr) {
            hilog.error(
              DOMAIN,
              "AppControl",
              "setColorMode failure notify failed: %{public}s",
              String(notifyErr),
            );
          }
        }
      }
    }, 0);
  }
}
