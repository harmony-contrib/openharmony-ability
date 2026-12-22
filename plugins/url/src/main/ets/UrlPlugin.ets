import { bundleManager } from "@kit.AbilityKit";
import {
  AsyncPluginBase,
  BridgeAcknowledgement,
  BridgeCallContext,
  BridgeContextRequirement,
  BridgeTypedValue,
  expectBridgeRequestType,
} from "@ohos-rs/ability";

const PLUGIN_ID = "ohos.url";
const OPEN_REQUEST_TYPE = "ohos.url.OpenRequest";
const OPEN_RESPONSE_TYPE = "ohos.url.OpenResponse";
const SCHEME_REQUEST_TYPE = "ohos.url.SchemeRequest";
const SCHEME_RESPONSE_TYPE = "ohos.url.SchemeResponse";

interface UrlOpenRequest {
  url: string;
}

interface UrlSchemeRequest {
  scheme: string;
}

class UrlSchemeResponse {
  readonly declared: boolean;

  constructor(declared: boolean) {
    this.declared = declared;
  }
}

function parseOpenRequest(payload: BridgeTypedValue): UrlOpenRequest {
  const request = expectBridgeRequestType(
    payload,
    PLUGIN_ID,
    "open-url",
    OPEN_REQUEST_TYPE,
  ) as UrlOpenRequest;
  if (typeof request.url !== "string" || !/^[A-Za-z][A-Za-z0-9+.-]*:\S+$/.test(request.url)) {
    throw new Error("open-url.url must be an absolute URL with a scheme");
  }
  return request;
}

export class UrlPlugin extends AsyncPluginBase {
  readonly id = PLUGIN_ID;
  readonly requires: BridgeContextRequirement[] = ["ability"];

  async invokeAsync(
    action: string,
    payload: BridgeTypedValue,
    context: BridgeCallContext,
  ): Promise<BridgeTypedValue> {
    if (!context.isActive()) {
      throw new Error("URL bridge session is no longer active");
    }

    if (action === "check-scheme") {
      const request = expectBridgeRequestType(
        payload,
        PLUGIN_ID,
        action,
        SCHEME_REQUEST_TYPE,
      ) as UrlSchemeRequest;
      if (typeof request.scheme !== "string" || !/^[A-Za-z][A-Za-z0-9+.-]*$/.test(request.scheme)) {
        throw new Error("check-scheme.scheme must be a URL scheme name");
      }
      const flags =
        bundleManager.BundleFlag.GET_BUNDLE_INFO_WITH_HAP_MODULE |
        bundleManager.BundleFlag.GET_BUNDLE_INFO_WITH_ABILITY |
        bundleManager.BundleFlag.GET_BUNDLE_INFO_WITH_SKILL;
      const bundle = bundleManager.getBundleInfoForSelfSync(flags);
      const abilityName = context.abilityContext.abilityInfo.name;
      const scheme = request.scheme.toLowerCase();
      const declared = (bundle.hapModulesInfo ?? []).some((module): boolean =>
        (module.abilitiesInfo ?? []).some(
          (ability): boolean =>
            ability.name === abilityName &&
            (ability.skills ?? []).some(
              (skill): boolean =>
                (skill.actions ?? []).includes("ohos.want.action.viewData") &&
                (skill.uris ?? []).some(
                  (uri): boolean => (uri.scheme ?? "").toLowerCase() === scheme,
                ),
            ),
        ),
      );
      return { typeName: SCHEME_RESPONSE_TYPE, value: new UrlSchemeResponse(declared) };
    }

    if (action === "open-url") {
      const request = parseOpenRequest(payload);
      try {
        await context.abilityContext.openLink(request.url);
      } catch (error) {
        throw new Error(`openLink failed: ${String(error)}`);
      }
      if (!context.isActive()) {
        throw new Error("Ability was destroyed while the URL was being opened");
      }
      return { typeName: OPEN_RESPONSE_TYPE, value: new BridgeAcknowledgement(true) };
    }

    throw new Error(`Unsupported ${PLUGIN_ID} action '${action}'`);
  }
}
