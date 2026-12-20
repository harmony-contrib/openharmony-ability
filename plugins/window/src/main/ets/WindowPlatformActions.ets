import window from "@ohos.window";
import { FrameNode } from "@ohos.arkui.node";
import { BusinessError, deviceInfo } from "@kit.BasicServicesKit";
import { hilog } from "@kit.PerformanceAnalysisKit";
// Static imports are REQUIRED here: dynamic import('@kit.NotificationKit') /
// ('@kit.IMEKit') fail to load their native so on device (libnotificationkit.z.so
// not exist) — same lesson as the print fix (2026-08-20).
import { notificationManager } from "@kit.NotificationKit";
import { inputMethod } from "@kit.IMEKit";
import { BridgeCallContext, DOMAIN } from "@ohos-rs/ability";
import {
  ImePositionRequest,
  ImePositionResponse,
  InputRawRect,
  TitleButtonRectResponse,
  WindowInputRegionRequest,
  WindowShadowRequest,
  WindowStatusBarRequest,
  colorArgbToHex,
} from "./WindowContracts";

const TAG: string = "WindowPlugin";

// Monotonic notification id for request-user-attention — avoids concurrent
// calls sharing a fixed id and overwriting each other.
let attentionNotifId: number = 0;

interface WindowShadowApi {
  setWindowShadowEnabled?: (enable: boolean) => Promise<void>;
  setWindowShadowRadius?: (radius: number) => void;
}

interface WindowTouchableAreasApi {
  setTouchableAreas?: (rects: window.Rect[]) => Promise<void>;
}

interface WindowSystemBarApi {
  setWindowSystemBarProperties?: (properties: window.SystemBarProperties) => Promise<void>;
  setSpecificSystemBarEnabled?: (
    name: window.SpecificSystemBar,
    enable: boolean,
    enableAnimation?: boolean,
  ) => Promise<void>;
}

function assertCallActive(context: BridgeCallContext): void {
  if (!context.isActive()) {
    throw new Error("Window bridge call is no longer active");
  }
}

export function requestUserAttention(windowId: number, context: BridgeCallContext): void {
  const notifId = ++attentionNotifId;
  const abilityInfo = context.abilityContext.abilityInfo;
  let appLabel = abilityInfo.label || abilityInfo.bundleName;
  if (abilityInfo.labelId > 0) {
    try {
      appLabel = context.abilityContext.resourceManager.getStringSync(abilityInfo.labelId);
    } catch (error) {
      hilog.warn(
        DOMAIN,
        TAG,
        "request-user-attention: app label lookup failed: %{public}s",
        String(error),
      );
    }
  }
  const notification: notificationManager.NotificationRequest = {
    id: notifId,
    content: {
      notificationContentType: notificationManager.ContentType.NOTIFICATION_CONTENT_BASIC_TEXT,
      normal: { title: appLabel, text: "请查看应用窗口" },
    },
  };
  const doPublish = async (retry: boolean): Promise<void> => {
    if (!context.isActive()) {
      return;
    }
    try {
      await notificationManager.publish(notification);
      hilog.info(
        DOMAIN,
        TAG,
        "request-user-attention: published OK (id=%{public}d, window=%{public}d)",
        notifId,
        windowId,
      );
    } catch (err) {
      const code = (err as BusinessError).code ?? -1;
      hilog.warn(
        DOMAIN,
        TAG,
        "request-user-attention: publish failed id=%{public}d code=%{public}s",
        notifId,
        String(code),
      );
      if (code === 1600004 && !retry && context.isActive()) {
        try {
          await notificationManager.requestEnableNotification(context.abilityContext);
          if (!context.isActive()) {
            return;
          }
          hilog.info(
            DOMAIN,
            TAG,
            "request-user-attention: enabled, retry publish (id=%{public}d)",
            notifId,
          );
          await doPublish(true);
        } catch (e2) {
          hilog.warn(
            DOMAIN,
            TAG,
            "request-user-attention: requestEnableNotification failed: %{public}s",
            String(e2),
          );
        }
      }
    }
  };
  void doPublish(false);
}

export async function setImePosition(request: ImePositionRequest): Promise<ImePositionResponse> {
  const cursorInfo: inputMethod.CursorInfo = {
    left: Math.round(request.x),
    top: Math.round(request.y),
    width: 1,
    height: 24,
  };
  try {
    await inputMethod.getController().updateCursor(cursorInfo);
    hilog.info(
      DOMAIN,
      TAG,
      "set-ime-position: updateCursor OK window=%{public}d x=%{public}d y=%{public}d",
      request.windowId,
      request.x,
      request.y,
    );
    return new ImePositionResponse(true, 0, "OK");
  } catch (error) {
    const code = (error as BusinessError).code ?? -1;
    hilog.warn(DOMAIN, TAG, "set-ime-position: updateCursor failed code=%{public}s", String(code));
    return new ImePositionResponse(false, code as number, String(error));
  }
}

export async function applyWindowShadow(
  win: window.Window,
  isAbilityMain: boolean,
  request: WindowShadowRequest,
  context: BridgeCallContext,
): Promise<boolean> {
  assertCallActive(context);
  const shadowApi = win as ESObject as WindowShadowApi;
  if (isAbilityMain) {
    if (deviceInfo.sdkApiVersion >= 20 && typeof shadowApi.setWindowShadowEnabled === "function") {
      try {
        await shadowApi.setWindowShadowEnabled(request.enabled);
        assertCallActive(context);
        return true;
      } catch (error) {
        const code = (error as BusinessError).code;
        if (code !== 201 && code !== 801 && code !== 1300004) {
          throw error as Error;
        }
      }
    }
    return false;
  }
  if (deviceInfo.sdkApiVersion >= 17 && typeof shadowApi.setWindowShadowRadius === "function") {
    try {
      shadowApi.setWindowShadowRadius(request.enabled ? request.radius : 0.0);
      return true;
    } catch (error) {
      const code = (error as BusinessError).code;
      if (code !== 801 && code !== 1300004) {
        throw error as Error;
      }
    }
  }
  return false;
}

export async function applyWindowInputRegion(
  win: window.Window,
  rootNode: FrameNode | undefined,
  request: WindowInputRegionRequest,
  context: BridgeCallContext,
): Promise<boolean> {
  assertCallActive(context);
  if (!request.reset && request.rects.length === 0) {
    try {
      await win.setWindowTouchable(false);
    } catch (error) {
      hilog.warn(DOMAIN, TAG, "setWindowTouchable(false) failed: %{public}s", String(error));
      throw error as Error;
    }
    assertCallActive(context);
    return true;
  }
  try {
    await win.setWindowTouchable(true);
  } catch (error) {
    hilog.warn(DOMAIN, TAG, "setWindowTouchable(true) failed: %{public}s", String(error));
    throw error as Error;
  }
  assertCallActive(context);
  const touchAreasApi = win as ESObject as WindowTouchableAreasApi;
  if (
    deviceInfo.sdkApiVersion >= 26 &&
    typeof touchAreasApi.setTouchableAreas === "function" &&
    (request.reset || request.rects.length <= 10)
  ) {
    let windowRect: window.Rect;
    try {
      windowRect = win.getWindowProperties().windowRect;
    } catch (error) {
      hilog.warn(
        DOMAIN,
        TAG,
        "applyWindowInputRegion getWindowProperties failed: %{public}s",
        String(error),
      );
      throw error as Error;
    }
    const areas: window.Rect[] = request.reset
      ? [{ left: 0, top: 0, width: windowRect.width, height: windowRect.height }]
      : request.rects.map(
          (r: InputRawRect): window.Rect => ({
            left: r.left,
            top: r.top,
            width: r.width,
            height: r.height,
          }),
        );
    try {
      await touchAreasApi.setTouchableAreas(areas);
      assertCallActive(context);
      if (rootNode !== undefined) {
        const fullRegion: Rectangle[] = [{ x: 0, y: 0, width: "100%", height: "100%" }];
        rootNode.commonAttribute.responseRegion(fullRegion).mouseResponseRegion(fullRegion);
      }
      return true;
    } catch (error) {
      const code = (error as BusinessError).code;
      if (code !== 201 && code !== 801) {
        throw error as Error;
      }
    }
  }
  assertCallActive(context);
  if (rootNode !== undefined) {
    if (
      deviceInfo.sdkApiVersion >= 26 &&
      typeof touchAreasApi.setTouchableAreas === "function" &&
      !request.reset &&
      request.rects.length > 10
    ) {
      let windowRect: window.Rect;
      try {
        windowRect = win.getWindowProperties().windowRect;
      } catch (error) {
        hilog.warn(
          DOMAIN,
          TAG,
          "applyWindowInputRegion getWindowProperties failed: %{public}s",
          String(error),
        );
        throw error as Error;
      }
      try {
        await touchAreasApi.setTouchableAreas([
          { left: 0, top: 0, width: windowRect.width, height: windowRect.height },
        ]);
      } catch (error) {
        const code = (error as BusinessError).code;
        if (code !== 201 && code !== 801) {
          throw error as Error;
        }
      }
      assertCallActive(context);
    }
    let regions: Rectangle[];
    if (request.reset) {
      regions = [{ x: 0, y: 0, width: "100%", height: "100%" }];
    } else {
      let uiCtx: UIContext;
      try {
        uiCtx = win.getUIContext();
      } catch (error) {
        hilog.warn(
          DOMAIN,
          TAG,
          "applyWindowInputRegion getUIContext failed: %{public}s",
          String(error),
        );
        throw error as Error;
      }
      regions = request.rects.map(
        (r: InputRawRect): Rectangle => ({
          x: uiCtx.px2vp(r.left),
          y: uiCtx.px2vp(r.top),
          width: uiCtx.px2vp(r.width),
          height: uiCtx.px2vp(r.height),
        }),
      );
    }
    rootNode.commonAttribute.responseRegion(regions).mouseResponseRegion(regions);
    return true;
  }
  return request.reset;
}

export async function applyWindowStatusBar(
  win: window.Window,
  request: WindowStatusBarRequest,
  context: BridgeCallContext,
): Promise<void> {
  assertCallActive(context);
  const systemBarApi = win as object as WindowSystemBarApi;
  if (
    deviceInfo.deviceType === "2in1" ||
    deviceInfo.deviceType === "pc" ||
    typeof systemBarApi.setWindowSystemBarProperties !== "function" ||
    typeof systemBarApi.setSpecificSystemBarEnabled !== "function"
  ) {
    throw new Error("Window status bar API is unavailable on this device");
  }
  const properties: window.SystemBarProperties = {
    statusBarContentColor: request.lightContent ? "#ffffffff" : "#ff000000",
  };
  if (request.background !== undefined && request.background !== null) {
    properties.statusBarColor = colorArgbToHex(request.background);
  }
  try {
    await systemBarApi.setWindowSystemBarProperties(properties);
    assertCallActive(context);
    await systemBarApi.setSpecificSystemBarEnabled("status", request.enabled, request.animated);
    assertCallActive(context);
  } catch (error) {
    hilog.warn(DOMAIN, TAG, "applyWindowStatusBar failed: %{public}s", String(error));
    throw error as Error;
  }
}

export function readTitleButtonRect(win: window.Window): TitleButtonRectResponse {
  try {
    const rect = win.getTitleButtonRect();
    return new TitleButtonRectResponse(true, rect.right, rect.top, rect.width, rect.height);
  } catch (error) {
    const code = (error as BusinessError).code;
    if (code === 801 || code === 1300004) {
      return new TitleButtonRectResponse(false, 0, 0, 0, 0);
    }
    throw error as Error;
  }
}
