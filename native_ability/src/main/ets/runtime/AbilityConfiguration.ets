import { Configuration, ConfigurationConstant, Want } from "@kit.AbilityKit";
import common from "@ohos.app.ability.common";
import { deviceInfo } from "@kit.BasicServicesKit";
import { AbilityInitContext, NormalizedConfiguration, WantParameterEntry } from "../ability/type";

export function normalizeConfiguration(
  primary?: Configuration,
  fallback?: Configuration,
): NormalizedConfiguration {
  return {
    language: primary?.language ?? fallback?.language ?? "",
    colorMode:
      primary?.colorMode ??
      fallback?.colorMode ??
      ConfigurationConstant.ColorMode.COLOR_MODE_NOT_SET,
    direction:
      primary?.direction ??
      fallback?.direction ??
      ConfigurationConstant.Direction.DIRECTION_NOT_SET,
    screenDensity:
      primary?.screenDensity ??
      fallback?.screenDensity ??
      ConfigurationConstant.ScreenDensity.SCREEN_DENSITY_NOT_SET,
    displayId: primary?.displayId ?? fallback?.displayId ?? 0,
    hasPointerDevice: primary?.hasPointerDevice ?? fallback?.hasPointerDevice ?? false,
    fontSizeScale: primary?.fontSizeScale ?? fallback?.fontSizeScale ?? 1,
    fontWeightScale: primary?.fontWeightScale ?? fallback?.fontWeightScale ?? 1,
    mcc: primary?.mcc ?? fallback?.mcc ?? "",
    mnc: primary?.mnc ?? fallback?.mnc ?? "",
  };
}

function nonEmptyString(value: string | undefined): string | undefined {
  return typeof value === "string" && value.length > 0 ? value : undefined;
}

export function createInitContext(
  context: common.UIAbilityContext,
  moduleName: string,
): AbilityInitContext {
  const configuration = normalizeConfiguration(context?.config);
  return {
    basePath: nonEmptyString(context?.filesDir),
    cachePath: nonEmptyString(context?.cacheDir),
    tempPath: nonEmptyString(context?.tempDir),
    prefPath: nonEmptyString(context?.preferencesDir),
    preferredLocales: configuration.language,
    moduleName,
    hapModuleName: context?.currentHapModuleInfo?.name ?? "",
    resourceManager: context?.resourceManager,
    configuration,
  };
}

const INTERNAL_WANT_PARAMETER_KEYS: Set<string> = new Set([
  "continuationData",
  "ohos.rs.ability.application.state",
  "ohos.ability.params.abilityRecoveryRestart",
]);

/**
 * Extracts the typed `continuationData` string parameter from a `Want` without JSON serialization.
 */
export function extractContinuationData(want: Want): string | undefined {
  const raw = want.parameters?.["continuationData"];
  return typeof raw === "string" ? raw : undefined;
}

/**
 * Extracts typed scalar entries (`string`, finite `number`, `boolean`) from `want.parameters`
 * without JSON serialization, excluding internal recovery/continuation keys.
 */
export function extractWantParameters(want: Want): WantParameterEntry[] {
  const params = want.parameters;
  if (!params) {
    return [];
  }
  const entries: WantParameterEntry[] = [];
  for (const key of Object.keys(params)) {
    if (INTERNAL_WANT_PARAMETER_KEYS.has(key)) {
      continue;
    }
    const raw = params[key];
    if (typeof raw === "string") {
      entries.push({ key, stringValue: raw });
    } else if (typeof raw === "number" && Number.isFinite(raw)) {
      entries.push({ key, numberValue: raw });
    } else if (typeof raw === "boolean") {
      entries.push({ key, booleanValue: raw });
    }
  }
  return entries;
}

/**
 * Publishes the desktop form-factor flag read by `FloatPage` to gate resize handles and
 * desktop-decorated menubar visibility.
 */
export function publishDesktopFlag(lifecycleIsDesktop?: boolean): void {
  const isDesktop =
    typeof lifecycleIsDesktop === "boolean" ? lifecycleIsDesktop : deviceInfo.deviceType === "2in1";
  AppStorage.setOrCreate("__openharmony_ability_is_desktop__", isDesktop);
}
