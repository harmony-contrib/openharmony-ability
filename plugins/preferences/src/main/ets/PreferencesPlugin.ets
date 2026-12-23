import { preferences } from "@kit.ArkData";
import { BusinessError } from "@kit.BasicServicesKit";
import {
  AsyncPluginBase,
  BridgeAcknowledgement,
  BridgeCallContext,
  BridgeContextRequirement,
  BridgeTypedValue,
  expectBridgeRequestType,
} from "@ohos-rs/ability";

const PLUGIN_ID = "ohos.preferences";
const GET_REQUEST_TYPE = "ohos.preferences.GetRequest";
const PUT_REQUEST_TYPE = "ohos.preferences.PutRequest";
const FLUSH_REQUEST_TYPE = "ohos.preferences.FlushRequest";
const DELETE_REQUEST_TYPE = "ohos.preferences.DeleteRequest";
const GET_RESPONSE_TYPE = "ohos.preferences.GetResponse";
const ACKNOWLEDGEMENT_TYPE = "ohos.preferences.Acknowledgement";

interface PreferencesGetRequest {
  name: string;
  key: string;
  kind: string;
  stringDefault?: string | null;
  boolDefault?: boolean | null;
  numberDefault?: number | null;
}

interface PreferencesPutRequest {
  name: string;
  key: string;
  kind: string;
  stringValue?: string | null;
  boolValue?: boolean | null;
  numberValue?: number | null;
}

interface PreferencesFlushRequest {
  name: string;
}

interface PreferencesDeleteRequest {
  name: string;
  key: string;
}

class PreferencesGetResponse {
  readonly kind: string;
  readonly stringValue?: string;
  readonly boolValue?: boolean;
  readonly numberValue?: number;

  constructor(kind: string, stringValue?: string, boolValue?: boolean, numberValue?: number) {
    this.kind = kind;
    // Omit absent fields so napi-ohos decodes the matching Rust Option as None.
    if (stringValue !== undefined) {
      this.stringValue = stringValue;
    }
    if (boolValue !== undefined) {
      this.boolValue = boolValue;
    }
    if (numberValue !== undefined) {
      this.numberValue = numberValue;
    }
  }
}

function ack(): BridgeTypedValue {
  return {
    typeName: ACKNOWLEDGEMENT_TYPE,
    value: new BridgeAcknowledgement(true),
  };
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

function requireText(field: string, value: ESObject): string {
  if (typeof value !== "string" || value.length === 0) {
    throw new Error(`Preferences ${field} must be a non-empty string`);
  }
  if (field === "name" && value.includes("/")) {
    throw new Error("Preferences name must not contain '/'");
  }
  return value as string;
}

function ensureActive(context: BridgeCallContext, stage: string): void {
  if (!context.isActive()) {
    throw new Error(`Preferences bridge session is no longer active (${stage})`);
  }
}

export class PreferencesPlugin extends AsyncPluginBase {
  readonly id = PLUGIN_ID;
  readonly requires: BridgeContextRequirement[] = ["ability"];

  async invokeAsync(
    action: string,
    payload: BridgeTypedValue,
    context: BridgeCallContext,
  ): Promise<BridgeTypedValue> {
    ensureActive(context, "entry");
    try {
      if (action === "get") {
        const request = expectBridgeRequestType(
          payload,
          PLUGIN_ID,
          action,
          GET_REQUEST_TYPE,
        ) as PreferencesGetRequest;
        const name = requireText("name", request.name);
        const key = requireText("key", request.key);
        const pref = await preferences.getPreferences(context.abilityContext, name);
        ensureActive(context, "after getPreferences");
        if (request.kind === "string") {
          if (typeof request.stringDefault !== "string") {
            throw new Error("Preferences get for kind string requires stringDefault");
          }
          const value = await pref.get(key, request.stringDefault);
          ensureActive(context, "after get");
          if (typeof value !== "string") {
            throw new Error("Preferences string lookup returned another value type");
          }
          return {
            typeName: GET_RESPONSE_TYPE,
            value: new PreferencesGetResponse("string", value),
          };
        }
        if (request.kind === "bool") {
          if (typeof request.boolDefault !== "boolean") {
            throw new Error("Preferences get for kind bool requires boolDefault");
          }
          const value = await pref.get(key, request.boolDefault);
          ensureActive(context, "after get");
          if (typeof value !== "boolean") {
            throw new Error("Preferences bool lookup returned another value type");
          }
          return {
            typeName: GET_RESPONSE_TYPE,
            value: new PreferencesGetResponse("bool", undefined, value),
          };
        }
        if (request.kind === "number") {
          if (
            typeof request.numberDefault !== "number" ||
            !Number.isFinite(request.numberDefault)
          ) {
            throw new Error("Preferences get for kind number requires a finite numberDefault");
          }
          const value = await pref.get(key, request.numberDefault);
          ensureActive(context, "after get");
          if (typeof value !== "number" || !Number.isFinite(value)) {
            throw new Error("Preferences number lookup returned another value type");
          }
          return {
            typeName: GET_RESPONSE_TYPE,
            value: new PreferencesGetResponse("number", undefined, undefined, value),
          };
        }
        throw new Error(`Unsupported preferences value kind '${request.kind}'`);
      }

      if (action === "put") {
        const request = expectBridgeRequestType(
          payload,
          PLUGIN_ID,
          action,
          PUT_REQUEST_TYPE,
        ) as PreferencesPutRequest;
        const name = requireText("name", request.name);
        const key = requireText("key", request.key);
        const pref = await preferences.getPreferences(context.abilityContext, name);
        ensureActive(context, "after getPreferences");
        if (request.kind === "string") {
          if (typeof request.stringValue !== "string") {
            throw new Error("Preferences put for kind string requires stringValue");
          }
          await pref.put(key, request.stringValue);
        } else if (request.kind === "bool") {
          if (typeof request.boolValue !== "boolean") {
            throw new Error("Preferences put for kind bool requires boolValue");
          }
          await pref.put(key, request.boolValue);
        } else if (request.kind === "number") {
          if (typeof request.numberValue !== "number" || !Number.isFinite(request.numberValue)) {
            throw new Error("Preferences put for kind number requires a finite numberValue");
          }
          await pref.put(key, request.numberValue);
        } else {
          throw new Error(`Unsupported preferences value kind '${request.kind}'`);
        }
        ensureActive(context, "after put");
        return ack();
      }

      if (action === "flush") {
        const request = expectBridgeRequestType(
          payload,
          PLUGIN_ID,
          action,
          FLUSH_REQUEST_TYPE,
        ) as PreferencesFlushRequest;
        const name = requireText("name", request.name);
        const pref = await preferences.getPreferences(context.abilityContext, name);
        ensureActive(context, "after getPreferences");
        await pref.flush();
        ensureActive(context, "after flush");
        return ack();
      }

      if (action === "delete") {
        const request = expectBridgeRequestType(
          payload,
          PLUGIN_ID,
          action,
          DELETE_REQUEST_TYPE,
        ) as PreferencesDeleteRequest;
        const name = requireText("name", request.name);
        const key = requireText("key", request.key);
        const pref = await preferences.getPreferences(context.abilityContext, name);
        ensureActive(context, "after getPreferences");
        await pref.delete(key);
        ensureActive(context, "after delete");
        return ack();
      }

      throw new Error(`Unsupported ${PLUGIN_ID} action '${action}'`);
    } catch (error) {
      throw wrapBusinessError(error);
    }
  }
}
