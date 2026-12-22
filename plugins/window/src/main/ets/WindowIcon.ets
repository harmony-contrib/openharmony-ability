import type { common } from "@kit.AbilityKit";
import { image } from "@kit.ImageKit";
import { deviceInfo } from "@kit.BasicServicesKit";
import { BridgeCallContext, BridgeTypedValue } from "@ohos-rs/ability";

export interface WindowIconRequest {
  windowId: number;
  rgba: number[];
  size: number;
}

interface MissionWindowIconApi {
  setMissionWindowIcon?: (icon: image.PixelMap) => Promise<void>;
}

export function parseWindowIconRequest(payload: BridgeTypedValue): WindowIconRequest {
  if (
    payload.typeName !== "ohos.window.WindowIconRequest" ||
    typeof payload.value !== "object" ||
    payload.value === null
  ) {
    throw new Error("set-window-icon requires ohos.window.WindowIconRequest");
  }
  const request = payload.value as WindowIconRequest;
  if (
    !Number.isInteger(request.windowId) ||
    request.windowId < 0 ||
    !Number.isInteger(request.size) ||
    request.size < 0 ||
    request.size > 1024 ||
    !Array.isArray(request.rgba) ||
    request.rgba.length !== request.size * request.size * 4 ||
    request.rgba.some((v: number): boolean => !Number.isInteger(v) || v < 0 || v > 255)
  ) {
    throw new Error("Invalid window RGBA icon");
  }
  return request;
}

export async function applyWindowIcon(
  request: WindowIconRequest,
  ability: common.UIAbilityContext,
  context: BridgeCallContext,
): Promise<void> {
  if (
    deviceInfo.sdkApiVersion < 22 ||
    (deviceInfo.deviceType !== "2in1" && deviceInfo.deviceType !== "pc")
  ) {
    throw new Error("Runtime window icons require API 22+ on PC/2in1");
  }
  let pixels: image.PixelMap;
  if (request.size === 0) {
    const resourceId = ability.abilityInfo.iconId || ability.applicationInfo.iconId;
    let bytes: Uint8Array;
    try {
      bytes = await ability.resourceManager.getMediaContent(resourceId);
    } catch (error) {
      throw new Error(`Failed to read default window icon resource: ${String(error)}`);
    }
    const source = image.createImageSource(bytes.buffer);
    try {
      pixels = await source.createPixelMap();
    } finally {
      await source.release();
    }
  } else {
    pixels = await image.createPixelMap(new Uint8Array(request.rgba).buffer, {
      size: { width: request.size, height: request.size },
      pixelFormat: image.PixelMapFormat.RGBA_8888,
      srcPixelFormat: image.PixelMapFormat.RGBA_8888,
      alphaType: image.AlphaType.UNPREMUL,
      editable: false,
    });
  }
  try {
    if (!context.isActive()) throw new Error("Window icon call is no longer active");
    const iconApi = ability as object as MissionWindowIconApi;
    if (typeof iconApi.setMissionWindowIcon !== "function") {
      throw new Error("setMissionWindowIcon is unavailable on this device");
    }
    await iconApi.setMissionWindowIcon(pixels);
    if (!context.isActive()) throw new Error("Window icon call is no longer active");
  } catch (error) {
    throw error instanceof Error ? error : new Error(String(error));
  } finally {
    await pixels.release();
  }
}
