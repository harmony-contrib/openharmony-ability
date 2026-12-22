import i18n from "@ohos.i18n";
import connection from "@ohos.net.connection";
import commonEventManager from "@ohos.commonEventManager";
import thermal from "@ohos.thermal";
import runningLock from "@ohos.runningLock";
import display from "@ohos.display";
import { batteryInfo, BusinessError, deviceInfo } from "@kit.BasicServicesKit";
import { bundleManager } from "@kit.AbilityKit";
import { backgroundTaskManager } from "@kit.BackgroundTasksKit";
import { hilog } from "@kit.PerformanceAnalysisKit";
import { ThermalSubscriptions } from "./ThermalSubscriptions";
import { NowPlayingController, SetNowPlayingRequest } from "./NowPlayingController";
import {
  AsyncPluginBase,
  BridgeAcknowledgement,
  BridgeCallContext,
  BridgeContextRequirement,
  BridgePluginHookContext,
  BridgeTypedValue,
  DOMAIN,
  expectBridgeRequestType,
} from "@ohos-rs/ability";

const PLUGIN_ID = "ohos.system-state";
const PREFERRED_LANGUAGES_REQUEST_TYPE = "ohos.system-state.PreferredLanguagesRequest";
const PREFERRED_LANGUAGES_RESPONSE_TYPE = "ohos.system-state.PreferredLanguagesResponse";
const RESOLVE_PROXY_REQUEST_TYPE = "ohos.system-state.ResolveProxyRequest";
const RESOLVE_PROXY_RESPONSE_TYPE = "ohos.system-state.ResolveProxyResponse";
const PREVENT_SLEEP_REQUEST_TYPE = "ohos.system-state.PreventSleepRequest";
const PREVENT_SLEEP_RESPONSE_TYPE = "ohos.system-state.PreventSleepResponse";
const RELEASE_SLEEP_REQUEST_TYPE = "ohos.system-state.ReleaseSleepRequest";
const RELEASE_SLEEP_RESPONSE_TYPE = "ohos.system-state.ReleaseSleepResponse";
const SUSPEND_DELAY_REQUEST_TYPE = "ohos.system-state.SuspendDelayRequest";
const SUSPEND_DELAY_RESPONSE_TYPE = "ohos.system-state.SuspendDelayResponse";
const CANCEL_SUSPEND_DELAY_REQUEST_TYPE = "ohos.system-state.CancelSuspendDelayRequest";
const CANCEL_SUSPEND_DELAY_RESPONSE_TYPE = "ohos.system-state.CancelSuspendDelayResponse";
const GET_THERMAL_LEVEL_REQUEST_TYPE = "ohos.system-state.GetThermalLevelRequest";
const GET_THERMAL_LEVEL_RESPONSE_TYPE = "ohos.system-state.GetThermalLevelResponse";
const GET_BUNDLE_CODE_DIR_REQUEST_TYPE = "ohos.system-state.GetBundleCodeDirRequest";
const GET_BUNDLE_CODE_DIR_RESPONSE_TYPE = "ohos.system-state.GetBundleCodeDirResponse";
const GET_AVAILABLE_AREA_REQUEST_TYPE = "ohos.system-state.GetAvailableAreaRequest";
const GET_AVAILABLE_AREA_RESPONSE_TYPE = "ohos.system-state.GetAvailableAreaResponse";
const GET_DISPLAYS_REQUEST_TYPE = "ohos.system-state.GetDisplaysRequest";
const GET_DISPLAYS_RESPONSE_TYPE = "ohos.system-state.GetDisplaysResponse";
const GET_LOCALE_REGION_REQUEST_TYPE = "ohos.system-state.GetLocaleRegionRequest";
const GET_LOCALE_REGION_RESPONSE_TYPE = "ohos.system-state.GetLocaleRegionResponse";
const SET_APP_PREFERRED_LANGUAGE_REQUEST_TYPE = "ohos.system-state.SetAppPreferredLanguageRequest";
const SET_APP_PREFERRED_LANGUAGE_RESPONSE_TYPE =
  "ohos.system-state.SetAppPreferredLanguageResponse";
const GET_PACKAGE_INFO_REQUEST_TYPE = "ohos.system-state.GetPackageInfoRequest";
const GET_PACKAGE_INFO_RESPONSE_TYPE = "ohos.system-state.GetPackageInfoResponse";
const GET_NETWORK_STATUS_REQUEST_TYPE = "ohos.system-state.GetNetworkStatusRequest";
const GET_NETWORK_STATUS_RESPONSE_TYPE = "ohos.system-state.GetNetworkStatusResponse";
const GET_POWER_STATUS_REQUEST_TYPE = "ohos.system-state.GetPowerStatusRequest";
const GET_POWER_STATUS_RESPONSE_TYPE = "ohos.system-state.GetPowerStatusResponse";
const GET_BATTERY_STATUS_REQUEST_TYPE = "ohos.system-state.GetBatteryStatusRequest";
const GET_BATTERY_STATUS_RESPONSE_TYPE = "ohos.system-state.GetBatteryStatusResponse";
const SET_NOW_PLAYING_REQUEST_TYPE = "ohos.system-state.NowPlayingRequest";
const SET_NOW_PLAYING_RESPONSE_TYPE = "ohos.system-state.SetNowPlayingResponse";
const CHANGED_EVENT_TYPE = "ohos.system-state.ChangedEvent";

class PreferredLanguagesResponse {
  readonly languages: string[];
  constructor(languages: string[]) {
    this.languages = languages;
  }
}

interface ResolveProxyRequest {
  url: string;
}

class ResolveProxyResponse {
  readonly directives: string;
  constructor(directives: string) {
    this.directives = directives;
  }
}

interface PreventSleepRequest {
  reason: string;
}

interface ReleaseSleepRequest {
  id: string;
}

class PreventSleepResponse {
  readonly id: string;
  constructor(id: string) {
    this.id = id;
  }
}

interface SuspendDelayRequest {
  reason: string;
}

class SuspendDelayResponse {
  readonly id: string;
  constructor(id: string) {
    this.id = id;
  }
}

interface CancelSuspendDelayRequest {
  id: string;
}

function validateReason(reason: string, label: string): void {
  if (
    typeof reason !== "string" ||
    !reason.trim() ||
    Array.from(reason).length > 256 ||
    /[\u0000-\u001f\u007f]/.test(reason)
  ) {
    throw new Error(`Invalid ${label} reason`);
  }
}

class GetThermalLevelResponse {
  readonly level: number;

  constructor(level: number) {
    this.level = level;
  }
}

class GetBundleCodeDirResponse {
  readonly path: string;

  constructor(path: string) {
    this.path = path;
  }
}

class GetAvailableAreaResponse {
  readonly area: display.Rect;

  constructor(area: display.Rect) {
    this.area = area;
  }
}

class DisplaySnapshot {
  readonly id: number;
  readonly width: number;
  readonly height: number;
  readonly densityPixels: number;
  readonly refreshRate?: number;
  readonly availableArea?: display.Rect;
  readonly isDefault: boolean;

  constructor(info: display.Display, isDefault: boolean, availableArea?: display.Rect) {
    this.id = info.id;
    this.width = info.width;
    this.height = info.height;
    this.densityPixels = info.densityPixels;
    this.refreshRate = info.refreshRate;
    this.availableArea =
      availableArea !== undefined
        ? {
            left: availableArea.left,
            top: availableArea.top,
            width: availableArea.width,
            height: availableArea.height,
          }
        : undefined;
    this.isDefault = isDefault;
  }
}

function sameOptionalNumber(a: number | undefined, b: number | undefined): boolean {
  if (a === b) {
    return true;
  }
  return a !== undefined && b !== undefined && Number.isNaN(a) && Number.isNaN(b);
}

function areDisplayRectsEqual(a: display.Rect | undefined, b: display.Rect | undefined): boolean {
  if (a === b) {
    return true;
  }
  if (a === undefined || b === undefined) {
    return false;
  }
  return (
    sameOptionalNumber(a.left, b.left) &&
    sameOptionalNumber(a.top, b.top) &&
    sameOptionalNumber(a.width, b.width) &&
    sameOptionalNumber(a.height, b.height)
  );
}

function areDisplaySnapshotsEqual(
  prev: DisplaySnapshot[] | undefined,
  next: DisplaySnapshot[],
): boolean {
  if (prev === undefined || prev.length !== next.length) {
    return false;
  }
  for (let i = 0; i < prev.length; i += 1) {
    const a = prev[i];
    const b = next[i];
    if (
      a.id !== b.id ||
      a.width !== b.width ||
      a.height !== b.height ||
      !sameOptionalNumber(a.densityPixels, b.densityPixels) ||
      !sameOptionalNumber(a.refreshRate, b.refreshRate) ||
      a.isDefault !== b.isDefault ||
      !areDisplayRectsEqual(a.availableArea, b.availableArea)
    ) {
      return false;
    }
  }
  return true;
}

class GetDisplaysResponse {
  readonly displays: DisplaySnapshot[];

  constructor(displays: DisplaySnapshot[]) {
    this.displays = displays;
  }
}

class GetLocaleRegionResponse {
  readonly locale: string;
  readonly firstWeekday: number;
  readonly hourCycle: number;
  readonly appPreferredLanguage: string;

  constructor(
    locale: string,
    firstWeekday: number,
    hourCycle: number,
    appPreferredLanguage: string,
  ) {
    this.locale = locale;
    this.firstWeekday = firstWeekday;
    this.hourCycle = hourCycle;
    this.appPreferredLanguage = appPreferredLanguage;
  }
}

interface SetAppPreferredLanguageRequest {
  tag: string;
}

class SetAppPreferredLanguageResponse {
  readonly kept: boolean;

  constructor(kept: boolean) {
    this.kept = kept;
  }
}

class GetPackageInfoResponse {
  readonly identifier: string;
  readonly name: string;
  readonly version: string;

  constructor(identifier: string, name: string, version: string) {
    this.identifier = identifier;
    this.name = name;
    this.version = version;
  }
}

class GetNetworkStatusResponse {
  readonly online: boolean;
  readonly metered: boolean;

  constructor(online: boolean, metered: boolean) {
    this.online = online;
    this.metered = metered;
  }
}

class GetPowerStatusResponse {
  readonly onBattery: boolean;
  readonly hasBattery: boolean;

  constructor(onBattery: boolean, hasBattery: boolean) {
    this.onBattery = onBattery;
    this.hasBattery = hasBattery;
  }
}

class GetBatteryStatusResponse {
  readonly batteryPercent: number;
  readonly chargingState: number;
  readonly pluggedType: number;

  constructor(batteryPercent: number, chargingState: number, pluggedType: number) {
    this.batteryPercent = batteryPercent;
    this.chargingState = chargingState;
    this.pluggedType = pluggedType;
  }
}

interface I18nFirstDayApi {
  getFirstDayOfWeek?: () => number;
}

interface I18nAppLanguageApi {
  getAppPreferredLanguage?: () => string;
  setAppPreferredLanguage?: (language: string) => void;
}

export class SystemStatePlugin extends AsyncPluginBase {
  readonly id = PLUGIN_ID;
  readonly requires: BridgeContextRequirement[] = ["ability"];

  private subscriber: commonEventManager.CommonEventSubscriber | null = null;
  private subscriberPromise: Promise<commonEventManager.CommonEventSubscriber | null> | null = null;
  private active = false;
  private disposed = false;
  private sleepLocks: Map<string, runningLock.RunningLock> = new Map();
  private nextSleepLock: number = 0;
  private sleepEpoch: number = 0;
  private forcedSleep: boolean = false;
  private unsubscribeThermal?: () => void;
  private currentDisplay: display.Display | null = null;
  private availableAreaCallback: (area: display.Rect) => void = (): void => {};
  private displayChangeCallback: (id: number) => void = (): void => {};
  private displayRefreshSeq: number = 0;
  private latestHandledDisplaySeq: number = 0;
  private lastEmittedDisplays?: DisplaySnapshot[];
  private netConn: connection.NetConnection | null = null;
  private suspendDelays: Map<string, number> = new Map();
  private readonly nowPlaying = new NowPlayingController();

  onInstall(_context: BridgePluginHookContext): void {
    if (this.active) {
      return;
    }
    this.active = true;
    this.disposed = false;
    this.latestHandledDisplaySeq = ++this.displayRefreshSeq;
    this.lastEmittedDisplays = undefined;
    this.nowPlaying.reset();
    try {
      this.unsubscribeThermal = ThermalSubscriptions.subscribe(
        (level: thermal.ThermalLevel): void => {
          this.emit("thermal", level);
        },
      );
    } catch (error) {
      hilog.warn(DOMAIN, "SystemState", "thermal registration failed: %{public}s", String(error));
    }
    this.bindDefaultDisplay();
    this.displayChangeCallback = (_id: number): void => {
      if (this.disposed || !this.active) {
        return;
      }
      this.bindDefaultDisplay();
      this.refreshDisplays();
    };
    try {
      // The add/remove/change overloads exist since API 7. oxk currently
      // resolves the newer API 22 overload when linting these calls.
      display.on("add", this.displayChangeCallback);
      display.on("remove", this.displayChangeCallback);
      display.on("change", this.displayChangeCallback);
    } catch (error) {
      hilog.warn(
        DOMAIN,
        "SystemState",
        "display change registration failed: %{public}s",
        String(error),
      );
    }

    // Start creating the common event subscriber eagerly; prevent-sleep also
    // awaits this promise lazily so early calls never race startup.
    void this.ensureCommonEventSubscriber();

    try {
      const netConn = connection.createNetConnection();
      netConn.on("netAvailable", (): void => {
        this.emit("network");
      });
      netConn.on("netCapabilitiesChange", (): void => {
        this.emit("network");
      });
      netConn.on("netLost", (): void => {
        this.emit("network");
      });
      netConn.on("netUnavailable", (): void => {
        this.emit("network");
      });
      netConn.register((err): void => {
        if (err) {
          hilog.warn(
            DOMAIN,
            "SystemState",
            "netConnection register failed: %{public}s",
            String(err),
          );
        }
      });
      this.netConn = netConn;
    } catch (error) {
      hilog.warn(DOMAIN, "SystemState", "netConnection creation failed: %{public}s", String(error));
    }
  }

  private bindDefaultDisplay(): void {
    try {
      const nextDefault = display.getDefaultDisplaySync();
      if (this.currentDisplay !== null && this.currentDisplay.id === nextDefault.id) {
        return;
      }
      if (this.currentDisplay !== null) {
        try {
          this.currentDisplay.off("availableAreaChange", this.availableAreaCallback);
        } catch (error) {
          hilog.warn(
            DOMAIN,
            "SystemState",
            "available area unregister failed: %{public}s",
            String(error),
          );
        }
        this.currentDisplay = null;
      }
      this.availableAreaCallback = (area: display.Rect): void => {
        this.emit("available-area", undefined, area);
      };
      nextDefault.on("availableAreaChange", this.availableAreaCallback);
      this.currentDisplay = nextDefault;
    } catch (error) {
      hilog.warn(
        DOMAIN,
        "SystemState",
        "available area registration failed: %{public}s",
        String(error),
      );
    }
  }

  private ensureCommonEventSubscriber(): Promise<commonEventManager.CommonEventSubscriber | null> {
    if (this.subscriber !== null) {
      return Promise.resolve(this.subscriber);
    }
    if (this.subscriberPromise !== null) {
      return this.subscriberPromise;
    }
    if (!this.active || this.disposed) {
      return Promise.resolve(null);
    }
    const info: commonEventManager.CommonEventSubscribeInfo = {
      events: [
        commonEventManager.Support.COMMON_EVENT_SCREEN_OFF,
        commonEventManager.Support.COMMON_EVENT_SCREEN_ON,
        commonEventManager.Support.COMMON_EVENT_ENTER_FORCE_SLEEP,
        commonEventManager.Support.COMMON_EVENT_EXIT_FORCE_SLEEP,
        commonEventManager.Support.COMMON_EVENT_SCREEN_LOCKED,
        commonEventManager.Support.COMMON_EVENT_SCREEN_UNLOCKED,
        commonEventManager.Support.COMMON_EVENT_LOCALE_CHANGED,
        commonEventManager.Support.COMMON_EVENT_POWER_CONNECTED,
        commonEventManager.Support.COMMON_EVENT_POWER_DISCONNECTED,
      ],
    };
    const pending = commonEventManager
      .createSubscriber(info)
      .then((subscriber): commonEventManager.CommonEventSubscriber | null => {
        if (!this.active || this.disposed || !this.getContext().isActive()) {
          // Subscriber was never subscribed — do not call unsubscribe on a fresh handle.
          return null;
        }
        commonEventManager.subscribe(subscriber, (error, data): void => {
          if (error) {
            this.releaseAllSleep();
            this.subscriber = null;
            this.subscriberPromise = null;
            hilog.warn(DOMAIN, "SystemState", "common event failed: %{public}s", String(error));
            return;
          }
          const event = data.event;
          if (event === commonEventManager.Support.COMMON_EVENT_ENTER_FORCE_SLEEP) {
            this.forcedSleep = true;
            this.releaseAllSleep();
          } else if (event === commonEventManager.Support.COMMON_EVENT_EXIT_FORCE_SLEEP) {
            this.forcedSleep = false;
          }
          if (
            event === commonEventManager.Support.COMMON_EVENT_SCREEN_OFF ||
            event === commonEventManager.Support.COMMON_EVENT_ENTER_FORCE_SLEEP
          ) {
            this.emit("sleep");
          } else if (
            event === commonEventManager.Support.COMMON_EVENT_SCREEN_ON ||
            event === commonEventManager.Support.COMMON_EVENT_EXIT_FORCE_SLEEP
          ) {
            this.emit("wake");
          } else if (event === commonEventManager.Support.COMMON_EVENT_SCREEN_LOCKED) {
            this.emit("lock-screen");
          } else if (event === commonEventManager.Support.COMMON_EVENT_SCREEN_UNLOCKED) {
            this.emit("unlock-screen");
          } else if (event === commonEventManager.Support.COMMON_EVENT_LOCALE_CHANGED) {
            this.emit("locale");
          } else if (
            event === commonEventManager.Support.COMMON_EVENT_POWER_CONNECTED ||
            event === commonEventManager.Support.COMMON_EVENT_POWER_DISCONNECTED
          ) {
            this.emit("power-source");
          }
        });
        this.subscriber = subscriber;
        return subscriber;
      })
      .catch((error: Error): null => {
        this.subscriberPromise = null;
        hilog.warn(
          DOMAIN,
          "SystemState",
          "common event registration failed: %{public}s",
          String(error),
        );
        return null;
      });
    this.subscriberPromise = pending;
    return pending;
  }

  async onDispose(): Promise<void> {
    this.active = false;
    this.disposed = true;
    this.latestHandledDisplaySeq = ++this.displayRefreshSeq;
    this.lastEmittedDisplays = undefined;
    this.subscriberPromise = null;
    this.releaseAllSleep();
    for (const reqId of Array.from(this.suspendDelays.values())) {
      try {
        backgroundTaskManager.cancelSuspendDelay(reqId);
      } catch {}
    }
    this.suspendDelays.clear();
    if (this.netConn !== null) {
      const conn = this.netConn;
      this.netConn = null;
      try {
        conn.unregister((): void => {});
      } catch {}
    }
    await this.nowPlaying.dispose();
    try {
      this.unsubscribeThermal?.();
    } catch (error) {
      hilog.warn(DOMAIN, "SystemState", "thermal unregister failed: %{public}s", String(error));
    } finally {
      this.unsubscribeThermal = undefined;
    }
    if (this.currentDisplay !== null) {
      try {
        this.currentDisplay.off("availableAreaChange", this.availableAreaCallback);
      } catch (error) {
        hilog.warn(
          DOMAIN,
          "SystemState",
          "available area unregister failed: %{public}s",
          String(error),
        );
      }
      this.currentDisplay = null;
    }
    try {
      display.off("add", this.displayChangeCallback);
      display.off("remove", this.displayChangeCallback);
      display.off("change", this.displayChangeCallback);
    } catch (error) {
      hilog.warn(
        DOMAIN,
        "SystemState",
        "display change unregister failed: %{public}s",
        String(error),
      );
    }
    if (this.subscriber !== null) {
      const subscriber = this.subscriber;
      this.subscriber = null;
      await this.unsubscribeSubscriber(subscriber);
    }
  }

  private releaseSleep(id: string): void {
    const lock = this.sleepLocks.get(id);
    if (lock !== undefined) {
      lock.unhold();
      this.sleepLocks.delete(id);
    }
  }

  private releaseAllSleep(): void {
    this.sleepEpoch++;
    for (const id of Array.from(this.sleepLocks.keys())) {
      try {
        this.releaseSleep(id);
      } catch (error) {
        hilog.warn(DOMAIN, "SystemState", "sleep release failed: %{public}s", String(error));
      }
    }
  }

  private unsubscribeSubscriber(
    subscriber: commonEventManager.CommonEventSubscriber,
  ): Promise<void> {
    return new Promise<void>((resolve) => {
      try {
        commonEventManager.unsubscribe(subscriber, (error): void => {
          if (error) {
            hilog.warn(
              DOMAIN,
              "SystemState",
              "common event unregister failed: %{public}s",
              String(error),
            );
          }
          resolve();
        });
      } catch (error) {
        hilog.warn(
          DOMAIN,
          "SystemState",
          "common event unregister failed: %{public}s",
          String(error),
        );
        resolve();
      }
    });
  }

  private assertActive(context: BridgeCallContext): void {
    if (this.disposed || !this.active || !context.isActive()) {
      throw new Error("System state bridge session is no longer active");
    }
  }

  async invokeAsync(
    action: string,
    payload: BridgeTypedValue,
    context: BridgeCallContext,
  ): Promise<BridgeTypedValue> {
    this.assertActive(context);

    if (action === "preferred-languages") {
      expectBridgeRequestType(payload, this.id, action, PREFERRED_LANGUAGES_REQUEST_TYPE);
      return {
        typeName: PREFERRED_LANGUAGES_RESPONSE_TYPE,
        value: new PreferredLanguagesResponse(i18n.System.getPreferredLanguageList()),
      };
    }

    if (action === "resolve-proxy") {
      const request = expectBridgeRequestType(
        payload,
        this.id,
        action,
        RESOLVE_PROXY_REQUEST_TYPE,
      ) as ResolveProxyRequest;
      if (
        typeof request.url !== "string" ||
        !/^https?:\/\/[^/]+/.test(request.url) ||
        /[\u0000-\u0020\u007f]/.test(request.url)
      ) {
        throw new Error("Invalid proxy target URL");
      }
      const directives = connection.findProxyForUrl(request.url);
      if (!directives.trim()) {
        throw new Error("System PAC policy unavailable on this device");
      }
      return {
        typeName: RESOLVE_PROXY_RESPONSE_TYPE,
        value: new ResolveProxyResponse(directives),
      };
    }

    if (action === "prevent-sleep") {
      const request = expectBridgeRequestType(
        payload,
        this.id,
        action,
        PREVENT_SLEEP_REQUEST_TYPE,
      ) as PreventSleepRequest;
      validateReason(request.reason, "sleep prevention");
      const epoch = this.sleepEpoch;
      // Await lazy subscriber readiness before checking the forced-sleep contract.
      const subscriber = await this.ensureCommonEventSubscriber();
      this.assertActive(context);
      const supported = await runningLock.isSupported(
        runningLock.RunningLockType.BACKGROUND_USER_IDLE,
      );
      this.assertActive(context);
      if (this.forcedSleep || subscriber === null || this.subscriber === null || !supported) {
        throw new Error("Idle sleep prevention is unavailable");
      }
      const lock = await runningLock.create(
        request.reason,
        runningLock.RunningLockType.BACKGROUND_USER_IDLE,
      );
      if (
        this.disposed ||
        !this.active ||
        !context.isActive() ||
        this.forcedSleep ||
        this.sleepEpoch !== epoch ||
        this.subscriber === null
      ) {
        throw new Error("Sleep prevention request cancelled");
      }
      lock.hold(-1);
      if (this.disposed || !context.isActive()) {
        lock.unhold();
        throw new Error("Sleep prevention request cancelled while acquiring");
      }
      if (!lock.isHolding()) {
        lock.unhold();
        throw new Error("System refused idle sleep prevention");
      }
      const id = `sleep-${++this.nextSleepLock}`;
      this.sleepLocks.set(id, lock);
      return {
        typeName: PREVENT_SLEEP_RESPONSE_TYPE,
        value: new PreventSleepResponse(id),
      };
    }

    if (action === "release-sleep") {
      const request = expectBridgeRequestType(
        payload,
        this.id,
        action,
        RELEASE_SLEEP_REQUEST_TYPE,
      ) as ReleaseSleepRequest;
      if (typeof request.id !== "string" || !request.id) {
        throw new Error("Invalid sleep prevention id");
      }
      this.releaseSleep(request.id);
      return {
        typeName: RELEASE_SLEEP_RESPONSE_TYPE,
        value: new BridgeAcknowledgement(true),
      };
    }

    if (action === "get-thermal-level") {
      expectBridgeRequestType(payload, this.id, action, GET_THERMAL_LEVEL_REQUEST_TYPE);
      return {
        typeName: GET_THERMAL_LEVEL_RESPONSE_TYPE,
        value: new GetThermalLevelResponse(thermal.getLevel()),
      };
    }

    if (action === "get-bundle-code-dir") {
      expectBridgeRequestType(payload, this.id, action, GET_BUNDLE_CODE_DIR_REQUEST_TYPE);
      return {
        typeName: GET_BUNDLE_CODE_DIR_RESPONSE_TYPE,
        value: new GetBundleCodeDirResponse(context.abilityContext.bundleCodeDir),
      };
    }

    if (action === "get-available-area") {
      expectBridgeRequestType(payload, this.id, action, GET_AVAILABLE_AREA_REQUEST_TYPE);
      const area = await display.getDefaultDisplaySync().getAvailableArea();
      this.assertActive(context);
      return {
        typeName: GET_AVAILABLE_AREA_RESPONSE_TYPE,
        value: new GetAvailableAreaResponse(area),
      };
    }

    if (action === "get-displays") {
      expectBridgeRequestType(payload, this.id, action, GET_DISPLAYS_REQUEST_TYPE);
      const displays = await this.loadDisplays();
      this.assertActive(context);
      return {
        typeName: GET_DISPLAYS_RESPONSE_TYPE,
        value: new GetDisplaysResponse(displays),
      };
    }

    if (action === "get-locale-region") {
      expectBridgeRequestType(payload, this.id, action, GET_LOCALE_REGION_REQUEST_TYPE);
      const sys = i18n.System;
      let locale = "";
      try {
        locale = sys.getSystemLocale() || sys.getSystemLanguage();
      } catch {
        locale = sys.getSystemLanguage();
      }
      let firstWeekday = -1;
      const firstDayApi = sys as ESObject as I18nFirstDayApi;
      if (deviceInfo.sdkApiVersion >= 18 && typeof firstDayApi.getFirstDayOfWeek === "function") {
        try {
          firstWeekday = firstDayApi.getFirstDayOfWeek() % 7;
        } catch {}
      }
      const hourCycle = sys.is24HourClock() ? 24 : 12;
      let appLang = "";
      const appLangApi = sys as ESObject as I18nAppLanguageApi;
      if (typeof appLangApi.getAppPreferredLanguage === "function") {
        try {
          const val = appLangApi.getAppPreferredLanguage();
          if (val && val !== "default") {
            appLang = val;
          }
        } catch {}
      }
      return {
        typeName: GET_LOCALE_REGION_RESPONSE_TYPE,
        value: new GetLocaleRegionResponse(locale, firstWeekday, hourCycle, appLang),
      };
    }

    if (action === "set-app-preferred-language") {
      const req = expectBridgeRequestType(
        payload,
        this.id,
        action,
        SET_APP_PREFERRED_LANGUAGE_REQUEST_TYPE,
      ) as SetAppPreferredLanguageRequest;
      const appLangApi = i18n.System as ESObject as I18nAppLanguageApi;
      if (typeof appLangApi.setAppPreferredLanguage !== "function") {
        return {
          typeName: SET_APP_PREFERRED_LANGUAGE_RESPONSE_TYPE,
          value: new SetAppPreferredLanguageResponse(false),
        };
      }
      appLangApi.setAppPreferredLanguage(req.tag === "" ? "default" : req.tag);
      return {
        typeName: SET_APP_PREFERRED_LANGUAGE_RESPONSE_TYPE,
        value: new SetAppPreferredLanguageResponse(true),
      };
    }

    if (action === "get-package-info") {
      expectBridgeRequestType(payload, this.id, action, GET_PACKAGE_INFO_REQUEST_TYPE);
      const info = bundleManager.getBundleInfoForSelfSync(
        bundleManager.BundleFlag.GET_BUNDLE_INFO_WITH_APPLICATION,
      );
      let name = info.appInfo.label || info.name;
      if (info.appInfo.labelId > 0) {
        try {
          name = context.abilityContext.resourceManager.getStringSync(info.appInfo.labelId) || name;
        } catch {}
      }
      return {
        typeName: GET_PACKAGE_INFO_RESPONSE_TYPE,
        value: new GetPackageInfoResponse(info.name, name, info.versionName),
      };
    }

    if (action === "get-network-status") {
      expectBridgeRequestType(payload, this.id, action, GET_NETWORK_STATUS_REQUEST_TYPE);
      let online = false;
      let metered = false;
      try {
        if (connection.hasDefaultNetSync()) {
          const net = connection.getDefaultNetSync();
          const caps = connection.getNetCapabilitiesSync(net);
          const list = caps.networkCap ?? [];
          online =
            list.includes(connection.NetCap.NET_CAPABILITY_INTERNET) ||
            list.includes(connection.NetCap.NET_CAPABILITY_VALIDATED);
          metered = online && !list.includes(connection.NetCap.NET_CAPABILITY_NOT_METERED);
        }
      } catch (error) {
        const err = error as BusinessError;
        const message =
          typeof err?.code === "number"
            ? `get-network-status failed (${err.code}): ${err.message}`
            : `get-network-status failed: ${String(error)}`;
        throw new Error(message);
      }
      return {
        typeName: GET_NETWORK_STATUS_RESPONSE_TYPE,
        value: new GetNetworkStatusResponse(online, metered),
      };
    }

    if (action === "get-power-status") {
      expectBridgeRequestType(payload, this.id, action, GET_POWER_STATUS_REQUEST_TYPE);
      const hasBattery =
        typeof batteryInfo.isBatteryPresent === "boolean"
          ? batteryInfo.isBatteryPresent
          : batteryInfo.batterySOC >= 0;
      const onBattery =
        hasBattery && batteryInfo.pluggedType === batteryInfo.BatteryPluggedType.NONE;
      return {
        typeName: GET_POWER_STATUS_RESPONSE_TYPE,
        value: new GetPowerStatusResponse(onBattery, hasBattery),
      };
    }

    if (action === "get-battery-status") {
      expectBridgeRequestType(payload, this.id, action, GET_BATTERY_STATUS_REQUEST_TYPE);
      if (batteryInfo.isBatteryPresent === false) {
        throw new Error("Battery is not present on this device");
      }
      const batteryPercent = batteryInfo.batterySOC;
      if (!Number.isInteger(batteryPercent) || batteryPercent < 0 || batteryPercent > 100) {
        throw new Error(`Invalid battery state of charge: ${batteryPercent}`);
      }
      return {
        typeName: GET_BATTERY_STATUS_RESPONSE_TYPE,
        value: new GetBatteryStatusResponse(
          batteryPercent,
          batteryInfo.chargingStatus,
          batteryInfo.pluggedType,
        ),
      };
    }

    if (action === "request-suspend-delay") {
      const req = expectBridgeRequestType(
        payload,
        this.id,
        action,
        SUSPEND_DELAY_REQUEST_TYPE,
      ) as SuspendDelayRequest;
      validateReason(req.reason, "suspend delay");
      const key = `suspend-${++this.nextSleepLock}`;
      let requestId = -1;
      const info = backgroundTaskManager.requestSuspendDelay(req.reason, (): void => {
        const activeId = this.suspendDelays.get(key) ?? requestId;
        this.suspendDelays.delete(key);
        if (activeId >= 0) {
          try {
            backgroundTaskManager.cancelSuspendDelay(activeId);
          } catch {}
        }
        this.emit("suspend-delay-expired");
      });
      requestId = info.requestId;
      this.suspendDelays.set(key, info.requestId);
      return {
        typeName: SUSPEND_DELAY_RESPONSE_TYPE,
        value: new SuspendDelayResponse(key),
      };
    }

    if (action === "cancel-suspend-delay") {
      const req = expectBridgeRequestType(
        payload,
        this.id,
        action,
        CANCEL_SUSPEND_DELAY_REQUEST_TYPE,
      ) as CancelSuspendDelayRequest;
      if (typeof req.id !== "string" || !req.id) {
        throw new Error("Invalid suspend delay id");
      }
      const reqId = this.suspendDelays.get(req.id);
      if (reqId !== undefined) {
        this.suspendDelays.delete(req.id);
        backgroundTaskManager.cancelSuspendDelay(reqId);
      }
      return {
        typeName: CANCEL_SUSPEND_DELAY_RESPONSE_TYPE,
        value: new BridgeAcknowledgement(true),
      };
    }

    if (action === "set-now-playing") {
      const req = expectBridgeRequestType(
        payload,
        this.id,
        action,
        SET_NOW_PLAYING_REQUEST_TYPE,
      ) as SetNowPlayingRequest;
      const accepted = await this.nowPlaying.apply(
        req,
        context.abilityContext,
        this.getContext(),
        (): boolean => context.isActive(),
      );
      this.assertActive(context);
      return {
        typeName: SET_NOW_PLAYING_RESPONSE_TYPE,
        value: new BridgeAcknowledgement(accepted),
      };
    }

    throw new Error(`Unsupported ${this.id} action '${action}'`);
  }

  private async loadDisplays(): Promise<DisplaySnapshot[]> {
    const defaultId = display.getDefaultDisplaySync().id;
    const all = await display.getAllDisplays();
    const alive = all
      .filter((item: display.Display): boolean => item.alive)
      .sort((a: display.Display, b: display.Display): number => a.id - b.id);
    return Promise.all(
      alive.map(async (item: display.Display): Promise<DisplaySnapshot> => {
        let area: display.Rect | undefined;
        try {
          area = await item.getAvailableArea();
        } catch (error) {
          hilog.warn(
            DOMAIN,
            "SystemState",
            "available area for display %{public}d failed: %{public}s",
            item.id,
            String(error),
          );
        }
        return new DisplaySnapshot(item, item.id === defaultId, area);
      }),
    );
  }

  private refreshDisplays(): void {
    const seq = ++this.displayRefreshSeq;
    this.loadDisplays()
      .then((displays: DisplaySnapshot[]): void => {
        if (this.disposed || !this.active || seq <= this.latestHandledDisplaySeq) {
          return;
        }
        this.latestHandledDisplaySeq = seq;
        if (areDisplaySnapshotsEqual(this.lastEmittedDisplays, displays)) {
          return;
        }
        if (
          this.emit("displays", undefined, undefined, displays) &&
          !this.disposed &&
          this.active &&
          this.latestHandledDisplaySeq === seq
        ) {
          this.lastEmittedDisplays = displays;
        }
      })
      .catch((error: Error): void => {
        if (this.disposed || !this.active || seq <= this.latestHandledDisplaySeq) {
          return;
        }
        hilog.warn(DOMAIN, "SystemState", "display enumeration failed: %{public}s", String(error));
      });
  }

  private emit(
    kind: string,
    thermalLevel?: number,
    availableArea?: display.Rect,
    displays?: DisplaySnapshot[],
  ): boolean {
    if (this.disposed || !this.active) {
      return false;
    }
    try {
      const ctx = this.getContext();
      if (!ctx.isActive()) {
        return false;
      }
      ctx.invokeNativeSync("state-changed", CHANGED_EVENT_TYPE, "std.bool", {
        kind,
        thermalLevel,
        availableArea,
        displays,
      });
      return true;
    } catch (error) {
      hilog.warn(DOMAIN, "SystemState", "state dispatch failed: %{public}s", String(error));
      return false;
    }
  }
}
