import window from "@ohos.window";
import display from "@ohos.display";
import { WindowDisplayGeometry } from "./DisplayGeometry";
import * as RawWindowPage from "./RawWindowPage";
import pointer from "@ohos.multimodalInput.pointer";
import { image } from "@kit.ImageKit";
import { setWindowIcon } from "./WindowIcon";
import { parseCustomCursor } from "./CustomCursor";
import { BusinessError, deviceInfo } from "@kit.BasicServicesKit";
import { hilog } from "@kit.PerformanceAnalysisKit";
// Static imports are REQUIRED here: dynamic import('@kit.NotificationKit') /
// ('@kit.IMEKit') fail to load their native so on device (libnotificationkit.z.so
// not exist) — same lesson as the print fix (2026-08-20).
import { notificationManager } from "@kit.NotificationKit";
import { inputMethod } from "@kit.IMEKit";
import {
  BridgeAcknowledgement,
  BridgeLifecycleEvent,
  BridgeCallContext,
  BridgeComponentTouchEvent,
  BridgePluginContext,
  BridgePluginHookContext,
  BridgeTypedValue,
  BridgeContextRequirement,
  AsyncPluginBase,
  DOMAIN,
  WindowManager,
  expectBridgeRequestType,
} from "@ohos-rs/ability";

import { PromptDialogs, WindowPromptRequest } from "./PromptDialogs";
import { PromptChoices, WindowPromptChoiceRequest } from "./PromptChoices";

const TAG: string = "WindowPlugin";
const MOVE_REQUESTED_TYPE = "ohos.window.MoveRequested";
const MOVE_RESPONSE_TYPE = "ohos.window.MoveResponse";
const CLOSE_REQUESTED_TYPE = "ohos.window.CloseRequested";
const CLOSE_RESPONSE_TYPE = "ohos.window.CloseResponse";

interface WindowCloseResponse {
  preventClose: boolean;
}

const AVOID_AREA_REQUEST_TYPE = "ohos.window.AvoidAreaRequest";
const AVOID_AREA_RESPONSE_TYPE = "ohos.window.AvoidAreaResponse";
const CREATE_REQUEST_TYPE = "ohos.window.CreateRequest";
const CREATE_RESPONSE_TYPE = "ohos.window.CreateResponse";
const WINDOW_ID_REQUEST_TYPE = "ohos.window.WindowIdRequest";
const DECORATIONS_REQUEST_TYPE = "ohos.window.DecorationsRequest";
const FULLSCREEN_REQUEST_TYPE = "ohos.window.FullscreenRequest";
const COLOR_REQUEST_TYPE = "ohos.window.ColorRequest";
const BLUR_REQUEST_TYPE = "ohos.window.BlurRequest";
const MOVE_REQUEST_TYPE = "ohos.window.MoveRequest";
const DISPLAY_BOUNDS_REQUEST_TYPE = "ohos.window.DisplayBoundsRequest";
const DISPLAY_GEOMETRY_TYPE = "ohos.window.DisplayGeometry";
const RESIZE_REQUEST_TYPE = "ohos.window.ResizeRequest";
const FOCUSABLE_REQUEST_TYPE = "ohos.window.FocusableRequest";
const TOUCHABLE_REQUEST_TYPE = "ohos.window.TouchableRequest";
const TOPMOST_REQUEST_TYPE = "ohos.window.TopmostRequest";
const TITLE_REQUEST_TYPE = "ohos.window.TitleRequest";
const LIMITS_REQUEST_TYPE = "ohos.window.LimitsRequest";
const IME_POSITION_REQUEST_TYPE = "ohos.window.ImePositionRequest";
const DRAGGABLE_REQUEST_TYPE = "ohos.window.DraggableRequest";
const KEEP_SCREEN_ON_REQUEST_TYPE = "ohos.window.KeepScreenOnRequest";
const CURSOR_ICON_REQUEST_TYPE = "ohos.window.CursorIconRequest";
const CURSOR_VISIBLE_REQUEST_TYPE = "ohos.window.CursorVisibleRequest";
const DECORATION_FLAGS_REQUEST_TYPE = "ohos.window.DecorationFlagsRequest";
const PRIVACY_REQUEST_TYPE = "ohos.window.PrivacyRequest";
const SHADOW_REQUEST_TYPE = "ohos.window.ShadowRequest";
const TITLE_BUTTON_RECT_RESPONSE_TYPE = "ohos.window.TitleButtonRectResponse";
const INPUT_REGION_REQUEST_TYPE = "ohos.window.InputRegionRequest";
const STATUS_BAR_REQUEST_TYPE = "ohos.window.StatusBarRequest";
const ACKNOWLEDGEMENT_TYPE = "ohos.window.Acknowledgement";
const STATE_RESPONSE_TYPE = "ohos.window.StateResponse";
const IME_POSITION_RESPONSE_TYPE = "ohos.window.ImePositionResponse";
const REAL_WINDOW_ID_RESPONSE_TYPE = "ohos.window.RealWindowIdResponse";
const RECTS_RESPONSE_TYPE = "ohos.window.RectsResponse";
const CLIENT_RECTS_RESPONSE_TYPE = "ohos.window.ClientRectsResponse";
const MAX_SAFE_INTEGER: number = 9007199254740991;
const MAX_WINDOW_DIMENSION: number = 2147483647;
const MAX_ARGB_COLOR: number = 0xffffffff;

// Monotonic notification id for request-user-attention — avoids concurrent
// calls sharing a fixed id and overwriting each other (upstream PR#45 review F3).
let attentionNotifId: number = 0;

function isSafeInteger(value: number): boolean {
  return Number.isInteger(value) && Math.abs(value) <= MAX_SAFE_INTEGER;
}

function isWindowId(value: number): boolean {
  return isSafeInteger(value) && value >= 0;
}

interface WindowStatusBarRequest {
  windowId: number;
  enabled: boolean;
  lightContent: boolean;
  background?: number | null;
  animated: boolean;
}

interface WindowStackRequest {
  displayId: number;
  windowIds: number[];
}

interface AvoidAreaRequest {
  areaType: number;
}

interface WindowCreateRequest {
  name: string;
  width: number;
  height: number;
  x: number;
  y: number;
  decorations: boolean;
  transparent: boolean;
  backgroundColor?: number | null;
}

interface WindowIdRequest {
  windowId: number;
}

interface WindowDecorationsRequest {
  windowId: number;
  decorations: boolean;
}

interface WindowFullscreenRequest {
  windowId: number;
  on: boolean;
}

interface WindowColorRequest {
  windowId: number;
  color: number;
}

interface WindowBlurRequest {
  windowId: number;
  radius: number;
}

interface WindowMoveRequest {
  windowId: number;
  x: number;
  y: number;
}

interface WindowDisplayBoundsRequest {
  windowId: number;
  displayId: number;
  x: number;
  y: number;
  width: number;
  height: number;
}

function parseDisplayBounds(payload: BridgeTypedValue): WindowDisplayBoundsRequest {
  if (payload.typeName !== DISPLAY_BOUNDS_REQUEST_TYPE || typeof payload.value !== "object") {
    throw new Error(`ohos.window requires bridge type ${DISPLAY_BOUNDS_REQUEST_TYPE}`);
  }
  const request = payload.value as WindowDisplayBoundsRequest;
  if (
    !request ||
    !isWindowId(request.windowId) ||
    !isWindowId(request.displayId) ||
    !Number.isInteger(request.x) ||
    request.x < -2147483648 ||
    request.x > 2147483647 ||
    !Number.isInteger(request.y) ||
    request.y < -2147483648 ||
    request.y > 2147483647 ||
    !Number.isInteger(request.width) ||
    request.width < 1 ||
    request.width > 2147483647 ||
    !Number.isInteger(request.height) ||
    request.height < 1 ||
    request.height > 2147483647
  ) {
    throw new Error("Invalid display window bounds");
  }
  return request;
}

interface WindowResizeRequest {
  windowId: number;
  width: number;
  height: number;
}

interface WindowFocusableRequest {
  windowId: number;
  focusable: boolean;
}

interface WindowTouchableRequest {
  windowId: number;
  touchable: boolean;
}

interface WindowPrivacyRequest {
  windowId: number;
  enabled: boolean;
}

interface WindowShadowRequest {
  windowId: number;
  enabled: boolean;
  radius: number;
}

class TitleButtonRectResponse {
  readonly available: boolean;
  readonly right: number;
  readonly top: number;
  readonly width: number;
  readonly height: number;

  constructor(available: boolean, right: number, top: number, width: number, height: number) {
    this.available = available;
    this.right = right;
    this.top = top;
    this.width = width;
    this.height = height;
  }
}

interface InputRawRect {
  top: number;
  left: number;
  width: number;
  height: number;
}

interface WindowInputRegionRequest {
  windowId: number;
  rects: InputRawRect[];
  reset: boolean;
}

interface WindowShadowApi {
  setWindowShadowEnabled?: (enable: boolean) => Promise<void>;
  setWindowShadowRadius?: (radius: number) => void;
}

interface WindowTouchableAreasApi {
  setTouchableAreas?: (rects: window.Rect[]) => Promise<void>;
}

interface WindowTopmostRequest {
  windowId: number;
  topmost: boolean;
}

interface WindowTitleRequest {
  windowId: number;
  title: string;
}

interface WindowLimitsRequest {
  windowId: number;
  minWidth: number;
  minHeight: number;
  maxWidth: number;
  maxHeight: number;
}

interface ImePositionRequest {
  windowId: number;
  x: number;
  y: number;
}

interface WindowDraggableRequest {
  windowId: number;
  enable: boolean;
}

interface WindowKeepScreenOnRequest {
  windowId: number;
  on: boolean;
}

interface CursorIconRequest {
  windowId: number;
  style: number;
}

interface CursorVisibleRequest {
  /** Global pointer visibility — no windowId (pointer.setPointerVisible is process-wide). */
  visible: boolean;
}

interface DecorationFlagsRequest {
  windowId: number;
  flags: number;
}

class AvoidAreaRectResponse {
  readonly top: number;
  readonly left: number;
  readonly width: number;
  readonly height: number;

  constructor(rect: window.Rect) {
    this.top = rect.top;
    this.left = rect.left;
    this.width = rect.width;
    this.height = rect.height;
  }
}

class AvoidAreaValueResponse {
  readonly visible: boolean;
  readonly leftRect: AvoidAreaRectResponse;
  readonly topRect: AvoidAreaRectResponse;
  readonly rightRect: AvoidAreaRectResponse;
  readonly bottomRect: AvoidAreaRectResponse;

  constructor(area: window.AvoidArea) {
    this.visible = area.visible;
    this.leftRect = new AvoidAreaRectResponse(area.leftRect);
    this.topRect = new AvoidAreaRectResponse(area.topRect);
    this.rightRect = new AvoidAreaRectResponse(area.rightRect);
    this.bottomRect = new AvoidAreaRectResponse(area.bottomRect);
  }
}

class AvoidAreaResponse {
  readonly area: AvoidAreaValueResponse;

  constructor(area: window.AvoidArea) {
    this.area = new AvoidAreaValueResponse(area);
  }
}

class WindowCreateResponse {
  readonly windowId: number;

  constructor(windowId: number) {
    this.windowId = windowId;
  }
}

class WindowStateResponse {
  readonly value: boolean;

  constructor(value: boolean) {
    this.value = value;
  }
}

class ImePositionResponse {
  readonly ok: boolean;
  readonly code: number;
  readonly message: string;

  constructor(ok: boolean, code: number, message: string) {
    this.ok = ok;
    this.code = code;
    this.message = message;
  }
}

class RealWindowIdResponse {
  readonly windowId: number;

  constructor(windowId: number) {
    this.windowId = windowId;
  }
}

class PlainRectResponse {
  readonly top: number;
  readonly left: number;
  readonly width: number;
  readonly height: number;

  constructor(rect: window.Rect) {
    this.top = rect.top;
    this.left = rect.left;
    this.width = rect.width;
    this.height = rect.height;
  }
}

class WindowRectsResponse {
  readonly windowRect: PlainRectResponse;
  readonly drawableRect: PlainRectResponse;

  constructor(windowRect: window.Rect, drawableRect: window.Rect) {
    this.windowRect = new PlainRectResponse(windowRect);
    this.drawableRect = new PlainRectResponse(drawableRect);
  }
}

class WindowClientRectsResponse {
  readonly windowRect: PlainRectResponse;
  readonly clientRect: PlainRectResponse;

  constructor(windowRect: window.Rect, clientRect: window.Rect) {
    this.windowRect = new PlainRectResponse(windowRect);
    this.clientRect = new PlainRectResponse(clientRect);
  }
}

interface ValidatedWindowRects {
  outer: window.Rect;
  drawable: window.Rect;
}

interface ComputedClientGeometry {
  outer: window.Rect;
  client: window.Rect;
  extraWidth: number;
  extraHeight: number;
}

interface RawWindowEntry {
  win: window.Window;
  cleanups: (() => void)[];
  destroyPromise?: Promise<void>;
}

interface ResolvedWindowTarget {
  window: window.Window;
  hintWindowId: number;
  isRaw: boolean;
}

function copyLegacyRect(rect: window.Rect | undefined, label: string): window.Rect {
  if (rect === undefined || rect === null) {
    throw new Error(`${label} is unavailable`);
  }
  if (
    !Number.isFinite(rect.left) ||
    !Number.isFinite(rect.top) ||
    !Number.isFinite(rect.width) ||
    !Number.isFinite(rect.height)
  ) {
    throw new Error(`${label} contains non-finite coordinates`);
  }
  const left = Math.round(rect.left);
  const top = Math.round(rect.top);
  const width = Math.round(rect.width);
  const height = Math.round(rect.height);
  if (width < 0 || height < 0) {
    throw new Error(`${label} has negative dimensions (${width}x${height})`);
  }
  return { left, top, width, height };
}

function copyFiniteRect(rect: window.Rect | undefined, label: string): window.Rect {
  if (rect === undefined || rect === null) {
    throw new Error(`${label} is unavailable`);
  }
  if (
    !Number.isFinite(rect.left) ||
    !Number.isFinite(rect.top) ||
    !Number.isFinite(rect.width) ||
    !Number.isFinite(rect.height)
  ) {
    throw new Error(`${label} contains non-finite coordinates`);
  }
  const left = Math.round(rect.left);
  const top = Math.round(rect.top);
  const width = Math.round(rect.width);
  const height = Math.round(rect.height);
  if (width <= 0 || height <= 0) {
    throw new Error(`${label} has non-positive dimensions (${width}x${height})`);
  }
  return { left, top, width, height };
}

function validateWindowRectPair(
  rawOuter: window.Rect | undefined,
  rawDrawable: window.Rect | undefined,
): ValidatedWindowRects {
  const outer = copyFiniteRect(rawOuter, "windowRect");
  const drawable = copyFiniteRect(rawDrawable, "drawableRect");
  if (
    drawable.left < 0 ||
    drawable.top < 0 ||
    drawable.left + drawable.width > outer.width ||
    drawable.top + drawable.height > outer.height
  ) {
    throw new Error(
      `drawableRect (${drawable.left},${drawable.top},${drawable.width}x${drawable.height}) extends outside windowRect (${outer.width}x${outer.height})`,
    );
  }
  return { outer, drawable };
}

function computeClientGeometry(
  win: window.Window,
  hintWindowId: number,
  isRaw: boolean,
  manager: WindowManager,
): ComputedClientGeometry {
  // Single getWindowProperties() read; no await between properties and FrameNode measurement.
  const props = win.getWindowProperties();
  const rects = validateWindowRectPair(props?.windowRect, props?.drawableRect);
  const bar = isRaw ? 0 : manager.resolveClientTitleBarHeightPx(win, hintWindowId);
  if (!Number.isInteger(bar) || bar < 0 || bar >= rects.drawable.height) {
    throw new Error(
      `Invalid client title bar height ${bar} for drawable height ${rects.drawable.height}`,
    );
  }
  const client: window.Rect = {
    left: rects.drawable.left,
    top: rects.drawable.top + bar,
    width: rects.drawable.width,
    height: rects.drawable.height - bar,
  };
  const extraWidth = rects.outer.width - client.width;
  const extraHeight = rects.outer.height - client.height;
  if (extraWidth < 0 || extraHeight < 0) {
    throw new Error(`Computed negative chrome delta (${extraWidth}x${extraHeight})`);
  }
  return {
    outer: rects.outer,
    client,
    extraWidth,
    extraHeight,
  };
}

function parseAvoidAreaRequest(payload: BridgeTypedValue): AvoidAreaRequest {
  if (payload.typeName !== AVOID_AREA_REQUEST_TYPE || typeof payload.value !== "object") {
    throw new Error(`ohos.window.get-avoid-area requires bridge type ${AVOID_AREA_REQUEST_TYPE}`);
  }
  const request = payload.value as AvoidAreaRequest;
  if (!Number.isInteger(request?.areaType)) {
    throw new Error("get-avoid-area.areaType must be an integer");
  }
  return request;
}

function parseCreateRequest(payload: BridgeTypedValue): WindowCreateRequest {
  if (payload.typeName !== CREATE_REQUEST_TYPE || typeof payload.value !== "object") {
    throw new Error(`ohos.window.create-os-window requires bridge type ${CREATE_REQUEST_TYPE}`);
  }
  const request = payload.value as WindowCreateRequest;
  if (!request.name?.trim()) {
    throw new Error("create-os-window.name must not be empty");
  }
  if (
    !isSafeInteger(request.width) ||
    !isSafeInteger(request.height) ||
    request.width <= 0 ||
    request.height <= 0
  ) {
    throw new Error("create-os-window.width and height must be positive");
  }
  if (
    !isSafeInteger(request.x) ||
    !isSafeInteger(request.y) ||
    typeof request.decorations !== "boolean" ||
    typeof request.transparent !== "boolean"
  ) {
    throw new Error("create-os-window position and appearance fields are invalid");
  }
  if (
    request.backgroundColor !== undefined &&
    request.backgroundColor !== null &&
    (!Number.isInteger(request.backgroundColor) ||
      request.backgroundColor < 0 ||
      request.backgroundColor > MAX_ARGB_COLOR)
  ) {
    throw new Error("create-os-window.backgroundColor must be an integer in 0xAARRGGBB format");
  }
  return request;
}

function parseStatusBarRequest(payload: BridgeTypedValue): WindowStatusBarRequest {
  if (payload.typeName !== STATUS_BAR_REQUEST_TYPE || typeof payload.value !== "object") {
    throw new Error(`set-status-bar requires ${STATUS_BAR_REQUEST_TYPE}`);
  }
  const request = payload.value as WindowStatusBarRequest;
  if (
    !isWindowId(request?.windowId) ||
    typeof request.enabled !== "boolean" ||
    typeof request.lightContent !== "boolean" ||
    typeof request.animated !== "boolean" ||
    (request.background !== undefined &&
      request.background !== null &&
      (!Number.isInteger(request.background) ||
        request.background < 0 ||
        request.background > MAX_ARGB_COLOR))
  ) {
    throw new Error("Invalid status-bar settings");
  }
  return request;
}

function parseWindowIdRequest(payload: BridgeTypedValue): WindowIdRequest {
  if (payload.typeName !== WINDOW_ID_REQUEST_TYPE || typeof payload.value !== "object") {
    throw new Error(`ohos.window requires bridge type ${WINDOW_ID_REQUEST_TYPE}`);
  }
  const request = payload.value as WindowIdRequest;
  if (!isWindowId(request?.windowId)) {
    throw new Error("windowId must be a non-negative integer");
  }
  return request;
}

function parseDecorationsRequest(payload: BridgeTypedValue): WindowDecorationsRequest {
  if (payload.typeName !== DECORATIONS_REQUEST_TYPE || typeof payload.value !== "object") {
    throw new Error(`ohos.window.set-decorations requires bridge type ${DECORATIONS_REQUEST_TYPE}`);
  }
  const request = payload.value as WindowDecorationsRequest;
  if (!isWindowId(request?.windowId) || typeof request.decorations !== "boolean") {
    throw new Error("set-decorations requires a valid windowId and boolean decorations");
  }
  return request;
}

function parseFullscreenRequest(payload: BridgeTypedValue): WindowFullscreenRequest {
  if (payload.typeName !== FULLSCREEN_REQUEST_TYPE || typeof payload.value !== "object") {
    throw new Error(`ohos.window.set-fullscreen requires bridge type ${FULLSCREEN_REQUEST_TYPE}`);
  }
  const request = payload.value as WindowFullscreenRequest;
  if (!isWindowId(request?.windowId) || typeof request.on !== "boolean") {
    throw new Error("set-fullscreen requires a valid windowId and boolean on");
  }
  return request;
}

function parseColorRequest(payload: BridgeTypedValue): WindowColorRequest {
  if (payload.typeName !== COLOR_REQUEST_TYPE || typeof payload.value !== "object") {
    throw new Error(`ohos.window.set-background-color requires bridge type ${COLOR_REQUEST_TYPE}`);
  }
  const request = payload.value as WindowColorRequest;
  if (
    !isWindowId(request?.windowId) ||
    !Number.isInteger(request.color) ||
    request.color < 0 ||
    request.color > MAX_ARGB_COLOR
  ) {
    throw new Error("set-background-color requires a valid windowId and integer color");
  }
  return request;
}

function parseBlurRequest(payload: BridgeTypedValue): WindowBlurRequest {
  if (payload.typeName !== BLUR_REQUEST_TYPE || typeof payload.value !== "object") {
    throw new Error(`ohos.window.set-blur requires bridge type ${BLUR_REQUEST_TYPE}`);
  }
  const request = payload.value as WindowBlurRequest;
  if (
    !isWindowId(request?.windowId) ||
    typeof request.radius !== "number" ||
    !Number.isFinite(request.radius) ||
    request.radius < 0
  ) {
    throw new Error("set-blur.radius must be a non-negative finite number");
  }
  return request;
}

function parseMoveRequest(payload: BridgeTypedValue): WindowMoveRequest {
  if (payload.typeName !== MOVE_REQUEST_TYPE || typeof payload.value !== "object") {
    throw new Error(`ohos.window.move-to requires bridge type ${MOVE_REQUEST_TYPE}`);
  }
  const request = payload.value as WindowMoveRequest;
  if (!isWindowId(request?.windowId) || !isSafeInteger(request.x) || !isSafeInteger(request.y)) {
    throw new Error("move-to requires a valid windowId and finite coordinates");
  }
  return request;
}

function parseResizeRequest(
  payload: BridgeTypedValue,
  action: string = "resize",
): WindowResizeRequest {
  if (payload.typeName !== RESIZE_REQUEST_TYPE || typeof payload.value !== "object") {
    throw new Error(`ohos.window.${action} requires bridge type ${RESIZE_REQUEST_TYPE}`);
  }
  const request = payload.value as WindowResizeRequest;
  if (
    !isWindowId(request?.windowId) ||
    !isSafeInteger(request.width) ||
    !isSafeInteger(request.height) ||
    request.width <= 0 ||
    request.height <= 0 ||
    request.width > MAX_WINDOW_DIMENSION ||
    request.height > MAX_WINDOW_DIMENSION
  ) {
    throw new Error(`${action}.width and height must be positive 32-bit integers`);
  }
  return request;
}

function parseFocusableRequest(payload: BridgeTypedValue): WindowFocusableRequest {
  if (payload.typeName !== FOCUSABLE_REQUEST_TYPE || typeof payload.value !== "object") {
    throw new Error(`ohos.window.set-focusable requires bridge type ${FOCUSABLE_REQUEST_TYPE}`);
  }
  const request = payload.value as WindowFocusableRequest;
  if (!isWindowId(request?.windowId) || typeof request.focusable !== "boolean") {
    throw new Error("set-focusable.focusable must be a boolean");
  }
  return request;
}

function parseTouchableRequest(payload: BridgeTypedValue): WindowTouchableRequest {
  if (payload.typeName !== TOUCHABLE_REQUEST_TYPE || typeof payload.value !== "object") {
    throw new Error(`ohos.window.set-touchable requires bridge type ${TOUCHABLE_REQUEST_TYPE}`);
  }
  const request = payload.value as WindowTouchableRequest;
  if (!isWindowId(request?.windowId) || typeof request.touchable !== "boolean") {
    throw new Error("set-touchable.touchable must be a boolean");
  }
  return request;
}

function parseTopmostRequest(payload: BridgeTypedValue): WindowTopmostRequest {
  if (payload.typeName !== TOPMOST_REQUEST_TYPE || typeof payload.value !== "object") {
    throw new Error(`ohos.window.set-topmost requires bridge type ${TOPMOST_REQUEST_TYPE}`);
  }
  const request = payload.value as WindowTopmostRequest;
  if (!isWindowId(request?.windowId) || typeof request.topmost !== "boolean") {
    throw new Error("set-topmost requires a valid windowId and boolean topmost");
  }
  return request;
}

function parseTitleRequest(payload: BridgeTypedValue): WindowTitleRequest {
  if (payload.typeName !== TITLE_REQUEST_TYPE || typeof payload.value !== "object") {
    throw new Error(`ohos.window.set-title requires bridge type ${TITLE_REQUEST_TYPE}`);
  }
  const request = payload.value as WindowTitleRequest;
  if (!isWindowId(request?.windowId) || typeof request.title !== "string") {
    throw new Error("set-title requires a valid windowId and string title");
  }
  return request;
}

function parseLimitsRequest(
  payload: BridgeTypedValue,
  action: string = "set-limits",
): WindowLimitsRequest {
  if (payload.typeName !== LIMITS_REQUEST_TYPE || typeof payload.value !== "object") {
    throw new Error(`ohos.window.${action} requires bridge type ${LIMITS_REQUEST_TYPE}`);
  }
  const request = payload.value as WindowLimitsRequest;
  if (
    !isWindowId(request?.windowId) ||
    !isSafeInteger(request.minWidth) ||
    !isSafeInteger(request.minHeight) ||
    !isSafeInteger(request.maxWidth) ||
    !isSafeInteger(request.maxHeight) ||
    request.minWidth < 0 ||
    request.minHeight < 0 ||
    request.maxWidth < 0 ||
    request.maxHeight < 0 ||
    request.minWidth > MAX_WINDOW_DIMENSION ||
    request.minHeight > MAX_WINDOW_DIMENSION ||
    request.maxWidth > MAX_WINDOW_DIMENSION ||
    request.maxHeight > MAX_WINDOW_DIMENSION
  ) {
    throw new Error(`${action} requires a valid windowId and non-negative 32-bit integer limits`);
  }
  if (
    (request.minWidth > 0 && request.maxWidth > 0 && request.minWidth > request.maxWidth) ||
    (request.minHeight > 0 && request.maxHeight > 0 && request.minHeight > request.maxHeight)
  ) {
    throw new Error(`${action} min limits must not exceed max limits`);
  }
  return request;
}

function parseImePositionRequest(payload: BridgeTypedValue): ImePositionRequest {
  if (payload.typeName !== IME_POSITION_REQUEST_TYPE || typeof payload.value !== "object") {
    throw new Error(
      `ohos.window.set-ime-position requires bridge type ${IME_POSITION_REQUEST_TYPE}`,
    );
  }
  const request = payload.value as ImePositionRequest;
  if (!isWindowId(request?.windowId) || !isSafeInteger(request?.x) || !isSafeInteger(request?.y)) {
    throw new Error("set-ime-position requires a valid windowId and integer x/y");
  }
  return request;
}

function parseDraggableRequest(payload: BridgeTypedValue): WindowDraggableRequest {
  if (payload.typeName !== DRAGGABLE_REQUEST_TYPE || typeof payload.value !== "object") {
    throw new Error(`ohos.window.set-draggable requires bridge type ${DRAGGABLE_REQUEST_TYPE}`);
  }
  const request = payload.value as WindowDraggableRequest;
  if (!isWindowId(request?.windowId) || typeof request.enable !== "boolean") {
    throw new Error("set-draggable requires a valid windowId and boolean enable");
  }
  return request;
}

function parseKeepScreenOnRequest(payload: BridgeTypedValue): WindowKeepScreenOnRequest {
  if (payload.typeName !== KEEP_SCREEN_ON_REQUEST_TYPE || typeof payload.value !== "object") {
    throw new Error(
      `ohos.window.set-keep-screen-on requires bridge type ${KEEP_SCREEN_ON_REQUEST_TYPE}`,
    );
  }
  const request = payload.value as WindowKeepScreenOnRequest;
  if (!isWindowId(request?.windowId) || typeof request.on !== "boolean") {
    throw new Error("set-keep-screen-on requires a valid windowId and boolean on");
  }
  return request;
}

function parseCursorIconRequest(payload: BridgeTypedValue): CursorIconRequest {
  if (payload.typeName !== CURSOR_ICON_REQUEST_TYPE || typeof payload.value !== "object") {
    throw new Error(`ohos.window.set-cursor-icon requires bridge type ${CURSOR_ICON_REQUEST_TYPE}`);
  }
  const request = payload.value as CursorIconRequest;
  if (!isWindowId(request?.windowId) || !isSafeInteger(request?.style)) {
    throw new Error("set-cursor-icon requires a valid windowId and integer style");
  }
  return request;
}

function parseCursorVisibleRequest(payload: BridgeTypedValue): CursorVisibleRequest {
  if (payload.typeName !== CURSOR_VISIBLE_REQUEST_TYPE || typeof payload.value !== "object") {
    throw new Error(
      `ohos.window.set-cursor-visible requires bridge type ${CURSOR_VISIBLE_REQUEST_TYPE}`,
    );
  }
  const request = payload.value as CursorVisibleRequest;
  if (typeof request?.visible !== "boolean") {
    throw new Error("set-cursor-visible requires a boolean visible");
  }
  return request;
}

function parseDecorationFlagsRequest(payload: BridgeTypedValue): DecorationFlagsRequest {
  if (payload.typeName !== DECORATION_FLAGS_REQUEST_TYPE || typeof payload.value !== "object") {
    throw new Error(
      `ohos.window.set-decoration-flags requires bridge type ${DECORATION_FLAGS_REQUEST_TYPE}`,
    );
  }
  const request = payload.value as DecorationFlagsRequest;
  // FLAG bit-field: closable=1, maximizable=2, minimizable=4, resizable=8 (max 15).
  if (
    !isWindowId(request?.windowId) ||
    !isSafeInteger(request?.flags) ||
    request.flags < 0 ||
    request.flags > 15
  ) {
    throw new Error("set-decoration-flags requires a valid windowId and flags in [0, 15]");
  }
  return request;
}

interface WindowMoveResponse {
  startMoving: boolean;
}

/** One host-scoped implementation. Repeated calls are isolated by the platform window id. */
export class WindowPlugin extends AsyncPluginBase {
  readonly id = "ohos.window";
  readonly requires: BridgeContextRequirement[] = ["ui-context"];
  private readonly prompts: PromptDialogs = new PromptDialogs();
  private readonly promptChoices: PromptChoices = new PromptChoices();
  private readonly rawWindows: Map<number, RawWindowEntry> = new Map();
  private readonly destroyingRawWindows: Set<number> = new Set();
  private readonly rawWindowCloseSubscribers: Set<(windowId: number) => void> = new Set();
  private removeCloseInterceptor?: () => void;

  private subscribeRawWindowClose(windowId: number, cancel: () => void): () => void {
    const listener = (closedId: number): void => {
      if (closedId === windowId) {
        cancel();
      }
    };
    this.rawWindowCloseSubscribers.add(listener);
    return (): void => {
      this.rawWindowCloseSubscribers.delete(listener);
    };
  }

  private hasRawWindowId(windowId: number): boolean {
    return (
      windowId > 0 && (this.rawWindows.has(windowId) || this.destroyingRawWindows.has(windowId))
    );
  }

  private isAbilityMainWindow(
    target: ResolvedWindowTarget,
    context: BridgeCallContext,
    manager: WindowManager,
  ): boolean {
    if (target.isRaw) return false;
    if (manager.isUIAbilityWindow(target.window, target.hintWindowId)) return true;
    try {
      return context.getWindowStage().getMainWindowSync() === target.window;
    } catch {
      return false;
    }
  }

  private invokeCloseRequested(windowId: number, context: BridgePluginContext): boolean {
    if (!context.isActive()) return false;
    try {
      const response = context.invokeNativeSync(
        "close-requested",
        CLOSE_REQUESTED_TYPE,
        CLOSE_RESPONSE_TYPE,
        { windowId },
      ) as WindowCloseResponse;
      if (typeof response?.preventClose !== "boolean") {
        throw new Error("Invalid window close response");
      }
      return response.preventClose;
    } catch (error) {
      hilog.error(DOMAIN, TAG, "Window close request failed: %{public}s", String(error));
      return true;
    }
  }

  private detachRawWindow(windowId: number, entry: RawWindowEntry): void {
    if (this.rawWindows.get(windowId) === entry) this.rawWindows.delete(windowId);
    for (const cleanup of entry.cleanups.splice(0)) {
      try {
        cleanup();
      } catch {}
    }
    for (const subscriber of Array.from(this.rawWindowCloseSubscribers)) {
      try {
        subscriber(windowId);
      } catch {}
    }
  }

  private async destroyRawWindowEntry(windowId: number, entry: RawWindowEntry): Promise<void> {
    if (entry.destroyPromise !== undefined) return entry.destroyPromise;
    this.destroyingRawWindows.add(windowId);
    const promise = (async (): Promise<void> => {
      try {
        await entry.win.destroyWindow();
        this.detachRawWindow(windowId, entry);
      } finally {
        this.destroyingRawWindows.delete(windowId);
      }
    })();
    entry.destroyPromise = promise;
    try {
      await promise;
    } finally {
      if (entry.destroyPromise === promise) entry.destroyPromise = undefined;
    }
  }

  private async disposeRawWindows(): Promise<void> {
    const entries = Array.from(this.rawWindows.entries());
    await Promise.all(
      entries.map(async (pair: [number, RawWindowEntry]): Promise<void> => {
        try {
          await this.destroyRawWindowEntry(pair[0], pair[1]);
        } catch {
          this.detachRawWindow(pair[0], pair[1]);
        }
      }),
    );
  }

  private subscribePromptTargetClose(
    target: ResolvedWindowTarget,
  ): ((cancel: () => void) => () => void) | undefined {
    if (target.isRaw) {
      return (cancel: () => void): (() => void) =>
        this.subscribeRawWindowClose(target.hintWindowId, cancel);
    }
    if (target.hintWindowId > 0) {
      const targetId = target.hintWindowId;
      return (cancel: () => void): (() => void) =>
        WindowManager.getInstance().onWindowClosed((closedId: number): void => {
          if (closedId === targetId) {
            cancel();
          }
        });
    }
    return undefined;
  }

  onComponentTouch(event: BridgeComponentTouchEvent, context: BridgePluginContext): void {
    if (
      !context.isActive() ||
      (event.touch.type !== TouchType.Down && event.touch.type !== TouchType.Move)
    ) {
      return;
    }
    const response = context.invokeNativeSync(
      "move-requested",
      MOVE_REQUESTED_TYPE,
      MOVE_RESPONSE_TYPE,
      { windowId: event.windowId },
    ) as WindowMoveResponse;
    if (typeof response?.startMoving !== "boolean") {
      throw new Error("Invalid window move response");
    }
    if (response.startMoving) {
      // The platform needs the current pointer callback to capture subsequent movement.
      event.window.startMoving().catch((error: Error) => {
        hilog.error(DOMAIN, TAG, "Window move failed: %{public}s", String(error));
      });
    }
  }

  override onLifecycle(
    event: BridgeLifecycleEvent,
    context: BridgePluginHookContext,
  ): void | Promise<void> {
    if (event.kind === "window-stage-create") {
      this.removeCloseInterceptor?.();
      this.removeCloseInterceptor = WindowManager.getInstance().registerCloseRequestInterceptor(
        (windowId: number, targetWindow?: window.Window): boolean => {
          if (!context.isActive()) {
            return false;
          }
          if (windowId === 0 && targetWindow !== undefined) {
            try {
              if (context.getWindow() !== targetWindow) return false;
            } catch {
              return false;
            }
          }
          return this.invokeCloseRequested(windowId, context);
        },
      );
    } else if (event.kind === "window-stage-destroy") {
      this.removeCloseInterceptor?.();
      this.removeCloseInterceptor = undefined;
      return this.disposeRawWindows();
    }
  }

  async invokeAsync(
    action: string,
    payload: BridgeTypedValue,
    context: BridgeCallContext,
  ): Promise<BridgeTypedValue> {
    this.assertCallActive(context);
    if (action === "set-status-bar") {
      const request = parseStatusBarRequest(payload);
      const target = await this.resolveTargetWindow(request.windowId, context);
      const win = target.window;
      this.assertCallActive(context);
      const properties: window.SystemBarProperties = {
        statusBarContentColor: request.lightContent ? "#ffffffff" : "#ff000000",
      };
      if (request.background !== undefined && request.background !== null) {
        properties.statusBarColor = this.colorString(request.background);
      }
      await win.setWindowSystemBarProperties(properties);
      this.assertCallActive(context);
      await win.setSpecificSystemBarEnabled("status", request.enabled, request.animated);
      this.assertCallActive(context);
      return { typeName: ACKNOWLEDGEMENT_TYPE, value: new BridgeAcknowledgement(true) };
    }
    if (action === "get-window-stack") {
      if (payload.typeName !== "ohos.window.StackRequest" || typeof payload.value !== "object") {
        throw new Error("get-window-stack requires ohos.window.StackRequest");
      }
      const request = payload.value as WindowStackRequest;
      if (
        !isWindowId(request.displayId) ||
        !Array.isArray(request.windowIds) ||
        request.windowIds.some((id: number) => !isWindowId(id))
      ) {
        throw new Error("Invalid window stack request");
      }
      const aliases: Map<number, number> = new Map();
      for (const id of request.windowIds) {
        if (!this.hasRawWindowId(id) && WindowManager.getInstance().isWindowCreationDeferred(id)) {
          continue;
        }
        try {
          const target = await this.resolveTargetWindow(id, context);
          aliases.set(target.window.getWindowProperties().id, id);
        } catch (error) {
          hilog.warn(
            DOMAIN,
            TAG,
            "get-window-stack skipped window %{public}d: %{public}s",
            id,
            String(error),
          );
        }
      }
      if (deviceInfo.sdkApiVersion < 14) {
        throw new Error("get-window-stack requires API 14 or later");
      }
      // Negative/omitted coordinates query all visible windows belonging to this app.
      const ordered = await window.getWindowsByCoordinate(request.displayId);
      this.assertCallActive(context);
      const ids: number[] = [];
      for (const win of ordered) {
        const id = aliases.get(win.getWindowProperties().id);
        if (id !== undefined && !ids.includes(id)) {
          ids.push(id);
        }
      }
      return { typeName: "ohos.window.StackResponse", value: { windowIds: ids } };
    }

    if (action === "show-prompt-choice") {
      if (
        payload.typeName !== "ohos.window.PromptChoiceRequest" ||
        typeof payload.value !== "object"
      ) {
        throw new Error("show-prompt-choice requires ohos.window.PromptChoiceRequest");
      }
      const request = payload.value as WindowPromptChoiceRequest;
      if (!isWindowId(request?.windowId)) {
        throw new Error("Invalid prompt choice window");
      }
      const target = await this.resolveTargetWindow(request.windowId, context);
      const result = await this.promptChoices.show(
        target.window,
        request,
        context,
        this.subscribePromptTargetClose(target),
      );
      this.assertCallActive(context);
      return { typeName: "ohos.window.PromptChoiceResponse", value: result };
    }

    if (action === "show-prompt") {
      if (payload.typeName !== "ohos.window.PromptRequest" || typeof payload.value !== "object") {
        throw new Error("show-prompt requires ohos.window.PromptRequest");
      }
      const request = payload.value as WindowPromptRequest;
      if (!isWindowId(request?.windowId)) {
        throw new Error("Invalid prompt window");
      }
      const target = await this.resolveTargetWindow(request.windowId, context);
      const index = await this.prompts.show(
        target.window,
        request,
        context,
        this.subscribePromptTargetClose(target),
      );
      this.assertCallActive(context);
      return { typeName: "ohos.window.PromptResponse", value: { index } };
    }

    if (action === "get-avoid-area") {
      const request = parseAvoidAreaRequest(payload);
      const target = await this.resolveTargetWindow(0, context);
      try {
        const areaType = request.areaType as window.AvoidAreaType;
        const response = new AvoidAreaResponse(target.window.getWindowAvoidArea(areaType));
        this.assertCallActive(context);
        return { typeName: AVOID_AREA_RESPONSE_TYPE, value: response };
      } catch (error) {
        throw new Error(`Unable to get window avoid area: ${String(error)}`);
      }
    }

    if (action === "create-os-window") {
      const request = parseCreateRequest(payload);
      hilog.info(
        DOMAIN,
        TAG,
        "create-os-window bounds x=%{public}d y=%{public}d w=%{public}d h=%{public}d",
        request.x,
        request.y,
        request.width,
        request.height,
      );
      let created: window.Window | undefined;
      try {
        const name = request.name.trim();
        const stage = context.getWindowStage();
        if (typeof stage.createSubWindowWithOptions === "function") {
          try {
            const options: window.SubWindowOptions = { title: "", decorEnabled: true };
            if (deviceInfo.sdkApiVersion >= 19) options.maximizeSupported = true;
            created = await stage.createSubWindowWithOptions(name, options);
          } catch (error) {
            const code = (error as BusinessError).code;
            if (code !== 801 && code !== 1300002) {
              throw error as Error;
            }
            created = await stage.createSubWindow(name);
          }
        } else {
          created = await stage.createSubWindow(name);
        }
        this.assertCallActive(context);
        await created.loadContentByName(RawWindowPage.RouteName);
        this.assertCallActive(context);
        const manager = WindowManager.getInstance();
        manager.applySystemWindowDecorations(created, request.decorations, !request.decorations);
        const backgroundColor = request.transparent
          ? "#00000000"
          : this.colorString(request.backgroundColor ?? 0xffffffff);
        created.setWindowBackgroundColor(backgroundColor);
        // Float sub-windows also have a window container layer. Without making
        // it transparent, an opaque container sits between the window background
        // and ArkUI content — blocking backgroundBlurStyle from sampling through
        // the transparent window (vibrancy/frosted glass effect invisible).
        if (request.transparent && deviceInfo.sdkApiVersion >= 20) {
          try {
            created.setWindowContainerColor(
              "#00000000",
              manager.inactiveContainerColor(created, 0),
            );
          } catch (containerErr) {
            const error = containerErr as BusinessError;
            if (error.code !== 801) {
              hilog.warn(DOMAIN, TAG, "setWindowContainerColor failed: %{public}s", String(error));
            }
          }
        }
        await created.resize(request.width, request.height);
        this.assertCallActive(context);
        const position = await manager.resolveWindowPosition(created, request.x, request.y);
        this.assertCallActive(context);
        await created.moveWindowTo(position.x, position.y);
        this.assertCallActive(context);
        await created.showWindow();
        this.assertCallActive(context);
        // showWindow() can reset a newly created float window to the origin.
        // Apply the requested GPUI bounds after the window is visible.
        await created.moveWindowTo(position.x, position.y);
        this.assertCallActive(context);
        const props = created.getWindowProperties();
        const actualRect = props.windowRect;
        hilog.info(
          DOMAIN,
          TAG,
          "create-os-window shown at x=%{public}d y=%{public}d",
          actualRect.left,
          actualRect.top,
        );
        const windowId = props.id;
        if (!Number.isInteger(windowId) || windowId < 1 || windowId > MAX_WINDOW_DIMENSION) {
          throw new Error(`createSubWindow returned invalid window id '${windowId}'`);
        }
        const replaced = this.rawWindows.get(windowId);
        if (replaced !== undefined && replaced.win !== created) {
          this.detachRawWindow(windowId, replaced);
          try {
            await replaced.win.destroyWindow();
          } catch {}
        }
        const entry: RawWindowEntry = { win: created, cleanups: [] };
        this.rawWindows.set(windowId, entry);
        const onWindowEvent = (eventType: window.WindowEventType): void => {
          if (
            eventType === window.WindowEventType.WINDOW_DESTROYED &&
            this.rawWindows.get(windowId) === entry &&
            !this.destroyingRawWindows.has(windowId)
          ) {
            this.detachRawWindow(windowId, entry);
          }
        };
        try {
          created.on("windowEvent", onWindowEvent);
          entry.cleanups.push((): void => entry.win.off("windowEvent", onWindowEvent));
        } catch (error) {
          hilog.warn(
            DOMAIN,
            TAG,
            "create-os-window %{public}d: windowEvent listener unavailable: %{public}s",
            windowId,
            String(error),
          );
        }
        const onRectChange = (options: window.RectChangeOptions): void => {
          if (
            this.rawWindows.get(windowId) === entry &&
            options.reason === window.RectChangeReason.RECOVER
          ) {
            WindowManager.getInstance().onSystemWindowRecover(entry.win);
          }
        };
        try {
          created.on("windowRectChange", onRectChange);
          entry.cleanups.push((): void => entry.win.off("windowRectChange", onRectChange));
        } catch {}
        const onStatusChange = (status: window.WindowStatusType): void => {
          if (
            this.rawWindows.get(windowId) === entry &&
            status === window.WindowStatusType.FLOATING
          ) {
            WindowManager.getInstance().onSystemWindowRecover(entry.win);
          }
        };
        try {
          created.on("windowStatusChange", onStatusChange);
          entry.cleanups.push((): void => entry.win.off("windowStatusChange", onStatusChange));
        } catch {}
        if (deviceInfo.sdkApiVersion >= 15) {
          const onWillClose = async (): Promise<boolean> =>
            this.rawWindows.get(windowId) === entry && !this.destroyingRawWindows.has(windowId)
              ? this.invokeCloseRequested(windowId, context)
              : false;
          try {
            created.on("windowWillClose", onWillClose);
            entry.cleanups.push((): void => entry.win.off("windowWillClose", onWillClose));
          } catch {}
        }
        return { typeName: CREATE_RESPONSE_TYPE, value: new WindowCreateResponse(windowId) };
      } catch (error) {
        if (created !== undefined) {
          try {
            await created.destroyWindow();
          } catch {}
        }
        throw new Error(`createSubWindow failed: ${String(error)}`);
      }
    }

    if (action === "set-decorations") {
      const request = parseDecorationsRequest(payload);
      const target = await this.resolveTargetWindow(request.windowId, context);
      const manager = WindowManager.getInstance();
      try {
        if (target.isRaw) {
          manager.applySystemWindowDecorations(target.window, request.decorations, false);
        } else {
          manager.setDecorationsForWindow(target.window, target.hintWindowId, request.decorations);
        }
      } catch (error) {
        throw new Error(`set-decorations failed: window ${request.windowId}: ${String(error)}`);
      }
      this.assertCallActive(context);
      return { typeName: ACKNOWLEDGEMENT_TYPE, value: new BridgeAcknowledgement(true) };
    }

    if (action === "set-fullscreen") {
      const request = parseFullscreenRequest(payload);
      const target = await this.resolveTargetWindow(request.windowId, context);
      await WindowManager.getInstance().setFullscreenForWindow(
        target.window,
        target.hintWindowId,
        request.on,
        {
          beforeRun: (): void => this.assertCallActive(context),
        },
      );
      this.assertCallActive(context);
      return { typeName: ACKNOWLEDGEMENT_TYPE, value: new BridgeAcknowledgement(true) };
    }

    if (action === "set-background-color") {
      const request = parseColorRequest(payload);
      const manager = WindowManager.getInstance();
      if (
        !this.hasRawWindowId(request.windowId) &&
        manager.configureDeferredWindow(request.windowId, (options): void => {
          options.transparent = false;
          options.backgroundColor = request.color;
        })
      ) {
        return { typeName: ACKNOWLEDGEMENT_TYPE, value: new BridgeAcknowledgement(true) };
      }
      const target = await this.resolveTargetWindow(request.windowId, context);
      const win = target.window;
      try {
        const color = this.colorString(request.color);
        win.setWindowBackgroundColor(color);
        if (this.isAbilityMainWindow(target, context, manager) && deviceInfo.sdkApiVersion >= 20) {
          // The main window has a separate container layer. A transparent content
          // background alone leaves that layer opaque and hides the blur beneath.
          try {
            win.setWindowContainerColor(color, manager.inactiveContainerColor(win, request.color));
          } catch (containerError) {
            if ((containerError as BusinessError).code !== 801) {
              throw containerError as Error;
            }
            hilog.debug(
              DOMAIN,
              TAG,
              "setWindowContainerColor unavailable; window background applied",
            );
          }
        }
        this.assertCallActive(context);
        return { typeName: ACKNOWLEDGEMENT_TYPE, value: new BridgeAcknowledgement(true) };
      } catch (error) {
        throw new Error(`set window background failed: ${String(error)}`);
      }
    }

    if (action === "set-blur") {
      const request = parseBlurRequest(payload);
      const target = await this.resolveTargetWindow(request.windowId, context);
      hilog.info(
        DOMAIN,
        TAG,
        "set-blur: ENTER windowId=%{public}d radius=%{public}f",
        Number(target.hintWindowId),
        request.radius,
      );
      // Refresh both WebView and the native XComponent background layer.
      WindowManager.getInstance().applyWindowBlurForWindow(
        target.window,
        target.hintWindowId,
        request.radius,
      );
      this.assertCallActive(context);
      hilog.info(DOMAIN, TAG, "set-blur: applyWindowBlur returned, ack=true");
      return { typeName: ACKNOWLEDGEMENT_TYPE, value: new BridgeAcknowledgement(true) };
    }

    if (action === "focus") {
      const request = parseWindowIdRequest(payload);
      const manager = WindowManager.getInstance();
      if (!this.hasRawWindowId(request.windowId)) {
        manager.configureDeferredWindow(request.windowId, (options): void => {
          options.focus = true;
        });
        manager.startDeferredWindowCreation(request.windowId);
      }
      const target = await this.resolveTargetWindow(request.windowId, context);
      const win = target.window;
      try {
        if (this.isAbilityMainWindow(target, context, manager)) {
          await manager.restoreWindow(target.hintWindowId, {
            window: win,
            onlyIfMinimized: true,
            focus: true,
            beforeRun: (): void => this.assertCallActive(context),
          });
          this.assertCallActive(context);
          // Transfer intra-stage focus when focusing the primary window (id 0)
          // while a child sub-window on the same WindowStage holds focus.
          // Independent NativeWindowAbility windows own a separate WindowStage,
          // so never pass them to shiftAppWindowFocus.
          if (target.hintWindowId === 0 && deviceInfo.sdkApiVersion >= 12) {
            const lastInteracted = manager.getUserInteractedWindowId();
            if (lastInteracted > 0 && !manager.isUIAbilityMainWindow(lastInteracted)) {
              const targetRealId = win.getWindowProperties().id;
              const sourceRealId = manager.getRealWindowId(lastInteracted);
              if (sourceRealId >= 0 && targetRealId >= 0 && sourceRealId !== targetRealId) {
                await window.shiftAppWindowFocus(sourceRealId, targetRealId);
              }
            }
          }
        } else {
          await manager.serializeOp(
            target.hintWindowId,
            async (): Promise<void> => {
              this.assertCallActive(context);
              // showWindow restores hidden windows and raises independent child
              // windows. For an already-visible sub-window it does not restack
              // (verified on device: setFocus left the window below a
              // later-created sibling), so follow it with raiseToAppTop, which
              // the SDK documents for child windows of the same type under the
              // same parent. Windows whose parent constraint is loosened
              // (independent multi-UIAbility windows) reject it — best-effort.
              if (deviceInfo.sdkApiVersion >= 20) {
                await win.showWindow({ focusOnShow: true });
              } else {
                await win.showWindow();
              }
              if (deviceInfo.sdkApiVersion >= 14) {
                try {
                  await win.raiseToAppTop();
                } catch (error) {
                  hilog.debug(
                    DOMAIN,
                    TAG,
                    "focus: raiseToAppTop unavailable for %{public}d: %{public}s",
                    target.hintWindowId,
                    String(error),
                  );
                }
              }
            },
            win,
          );
        }
        this.assertCallActive(context);
        return { typeName: ACKNOWLEDGEMENT_TYPE, value: new BridgeAcknowledgement(true) };
      } catch (error) {
        throw new Error(`focus failed: ${String(error)}`);
      }
    }

    if (action === "set-focusable") {
      const request = parseFocusableRequest(payload);
      const target = await this.resolveTargetWindow(request.windowId, context);
      try {
        await target.window.setFocusable(request.focusable);
        this.assertCallActive(context);
        return { typeName: ACKNOWLEDGEMENT_TYPE, value: new BridgeAcknowledgement(true) };
      } catch (error) {
        throw new Error(`setFocusable failed: ${String(error)}`);
      }
    }

    if (action === "set-touchable") {
      const request = parseTouchableRequest(payload);
      const target = await this.resolveTargetWindow(request.windowId, context);
      try {
        await target.window.setWindowTouchable(request.touchable);
        this.assertCallActive(context);
        return { typeName: ACKNOWLEDGEMENT_TYPE, value: new BridgeAcknowledgement(true) };
      } catch (error) {
        throw new Error(`set-touchable failed: ${String(error)}`);
      }
    }

    if (action === "get-geometry-on-display") {
      const request = parseWindowIdRequest(payload);
      const target = await this.resolveTargetWindow(request.windowId, context);
      this.assertCallActive(context);
      const root =
        request.windowId === 0
          ? context.getRootFrameNode()
          : target.isRaw
            ? undefined
            : WindowManager.getInstance().getComponentRoot(target.hintWindowId);
      return {
        typeName: DISPLAY_GEOMETRY_TYPE,
        value: new WindowDisplayGeometry(target.window, root),
      };
    }

    if (action === "set-bounds-on-display") {
      const request = parseDisplayBounds(payload);
      if (deviceInfo.sdkApiVersion < 15) {
        throw new Error("set-bounds-on-display requires API 15");
      }
      // An unknown target otherwise silently falls back to the current display.
      display.getDisplayByIdSync(request.displayId);
      const manager = WindowManager.getInstance();
      if (
        !this.hasRawWindowId(request.windowId) &&
        manager.configureDeferredWindow(request.windowId, (options): void => {
          options.displayId = request.displayId;
          options.x = request.x;
          options.y = request.y;
          options.width = request.width;
          options.height = request.height;
        })
      ) {
        return { typeName: ACKNOWLEDGEMENT_TYPE, value: new BridgeAcknowledgement(true) };
      }
      const target = await this.resolveTargetWindow(request.windowId, context);
      const win = target.window;
      this.assertCallActive(context);
      await manager.serializeOp(
        target.hintWindowId,
        async (): Promise<void> => {
          this.assertCallActive(context);
          await win.moveWindowToGlobal(request.x, request.y, { displayId: request.displayId });
          this.assertCallActive(context);
          await win.resize(request.width, request.height);
        },
        win,
      );
      this.assertCallActive(context);
      return { typeName: ACKNOWLEDGEMENT_TYPE, value: new BridgeAcknowledgement(true) };
    }

    if (action === "move-to") {
      const request = parseMoveRequest(payload);
      if (
        !this.hasRawWindowId(request.windowId) &&
        WindowManager.getInstance().configureDeferredWindow(request.windowId, (options): void => {
          options.x = request.x;
          options.y = request.y;
        })
      ) {
        return { typeName: ACKNOWLEDGEMENT_TYPE, value: new BridgeAcknowledgement(true) };
      }
      const target = await this.resolveTargetWindow(request.windowId, context);
      try {
        await target.window.moveWindowTo(request.x, request.y);
        this.assertCallActive(context);
        return { typeName: ACKNOWLEDGEMENT_TYPE, value: new BridgeAcknowledgement(true) };
      } catch (error) {
        throw new Error(`moveWindowTo failed: ${String(error)}`);
      }
    }

    if (action === "resize") {
      const request = parseResizeRequest(payload);
      if (
        !this.hasRawWindowId(request.windowId) &&
        WindowManager.getInstance().configureDeferredWindow(request.windowId, (options): void => {
          options.width = request.width;
          options.height = request.height;
        })
      ) {
        return { typeName: ACKNOWLEDGEMENT_TYPE, value: new BridgeAcknowledgement(true) };
      }
      const target = await this.resolveTargetWindow(request.windowId, context);
      try {
        await target.window.resize(request.width, request.height);
        this.assertCallActive(context);
        return { typeName: ACKNOWLEDGEMENT_TYPE, value: new BridgeAcknowledgement(true) };
      } catch (error) {
        throw new Error(`resize failed: ${String(error)}`);
      }
    }

    if (action === "get-client-rects") {
      const request = parseWindowIdRequest(payload);
      const target = await this.resolveTargetWindow(request.windowId, context);
      try {
        const geom = computeClientGeometry(
          target.window,
          target.hintWindowId,
          target.isRaw,
          WindowManager.getInstance(),
        );
        this.assertCallActive(context);
        return {
          typeName: CLIENT_RECTS_RESPONSE_TYPE,
          value: new WindowClientRectsResponse(geom.outer, geom.client),
        };
      } catch (error) {
        throw new Error(`get-client-rects failed: ${String(error)}`);
      }
    }

    if (action === "resize-inner") {
      const request = parseResizeRequest(payload, "resize-inner");
      const target = await this.resolveTargetWindow(request.windowId, context);
      try {
        const geom = computeClientGeometry(
          target.window,
          target.hintWindowId,
          target.isRaw,
          WindowManager.getInstance(),
        );
        const targetWidth = request.width + geom.extraWidth;
        const targetHeight = request.height + geom.extraHeight;
        if (targetWidth > MAX_WINDOW_DIMENSION || targetHeight > MAX_WINDOW_DIMENSION) {
          throw new Error(
            `computed outer resize dimensions (${targetWidth}x${targetHeight}) exceed i32::MAX`,
          );
        }
        await target.window.resize(targetWidth, targetHeight);
        this.assertCallActive(context);
        return { typeName: ACKNOWLEDGEMENT_TYPE, value: new BridgeAcknowledgement(true) };
      } catch (error) {
        throw new Error(`resize-inner failed: ${String(error)}`);
      }
    }

    if (action === "get-window-rects") {
      const request = parseWindowIdRequest(payload);
      const target = await this.resolveTargetWindow(request.windowId, context);
      try {
        const props = target.window.getWindowProperties();
        const outer = copyLegacyRect(props?.windowRect, "windowRect");
        const drawable = copyLegacyRect(props?.drawableRect, "drawableRect");
        this.assertCallActive(context);
        return {
          typeName: RECTS_RESPONSE_TYPE,
          value: new WindowRectsResponse(outer, drawable),
        };
      } catch (error) {
        throw new Error(`get-window-rects failed: ${String(error)}`);
      }
    }

    if (action === "minimize") {
      return await this.windowCommand("minimize", payload, context);
    }
    if (action === "maximize") {
      return await this.windowCommand("maximize", payload, context);
    }
    if (action === "restore") {
      return await this.windowCommand("restore", payload, context);
    }
    if (action === "recover") {
      return await this.windowCommand("recover", payload, context);
    }
    if (action === "show") {
      return await this.windowCommand("show", payload, context);
    }
    if (action === "destroy-window") {
      return await this.windowCommand("destroy-window", payload, context);
    }
    if (action === "is-maximized") {
      return this.windowState("is-maximized", payload, context);
    }
    if (action === "is-minimized") {
      return this.windowState("is-minimized", payload, context);
    }

    if (action === "set-topmost") {
      const request = parseTopmostRequest(payload);
      const target = await this.resolveTargetWindow(request.windowId, context);
      try {
        await WindowManager.getInstance().setWindowTopmostForWindow(
          target.window,
          target.hintWindowId,
          request.topmost,
        );
        this.assertCallActive(context);
      } catch (error) {
        throw new Error(`set-topmost failed: ${String(error)}`);
      }
      return { typeName: ACKNOWLEDGEMENT_TYPE, value: new BridgeAcknowledgement(true) };
    }

    if (action === "set-title") {
      const request = parseTitleRequest(payload);
      try {
        // Resolve INSIDE the try: an unknown target window must surface as the
        // tracked "set-title failed: ..." rejection (issue #219 M3 contract in
        // examples/api tracked_reject_probe), not as a bare resolve error.
        const target = await this.resolveTargetWindow(request.windowId, context);
        await WindowManager.getInstance().setWindowTitleForWindow(
          target.window,
          target.hintWindowId,
          request.title,
        );
        this.assertCallActive(context);
      } catch (error) {
        throw new Error(`set-title failed: ${String(error)}`);
      }
      return { typeName: ACKNOWLEDGEMENT_TYPE, value: new BridgeAcknowledgement(true) };
    }

    if (action === "set-limits") {
      // Restores 1.0.0-beta.8 outer-frame semantics (0 getWindowProperties() reads)
      // while applying directly to the resolved target Window and awaiting completion.
      const request = parseLimitsRequest(payload, "set-limits");
      const target = await this.resolveTargetWindow(request.windowId, context);
      try {
        await WindowManager.getInstance().setWindowLimitsForWindow(
          target.window,
          request.minWidth,
          request.minHeight,
          request.maxWidth,
          request.maxHeight,
        );
        this.assertCallActive(context);
      } catch (error) {
        throw new Error(`set-limits failed: ${String(error)}`);
      }
      return { typeName: ACKNOWLEDGEMENT_TYPE, value: new BridgeAcknowledgement(true) };
    }

    if (action === "set-client-limits") {
      const request = parseLimitsRequest(payload, "set-client-limits");
      const target = await this.resolveTargetWindow(request.windowId, context);
      const manager = WindowManager.getInstance();
      try {
        if (
          request.minWidth === 0 &&
          request.minHeight === 0 &&
          request.maxWidth === 0 &&
          request.maxHeight === 0
        ) {
          // Clearing all limits skips geometry reads (§4.2).
          // Local test instrumentation (manual suite M36 min-size family greps
          // this dispatch line as the product contract; the OK echo logged by
          // WindowManager is the system's post-clamp result).
          hilog.info(
            DOMAIN,
            TAG,
            "set-client-limits %{public}d: clearing all limits -> outer min=0x0 max=0x0",
            request.windowId,
          );
          await manager.setWindowLimitsForWindow(target.window, 0, 0, 0, 0);
        } else {
          const geom = computeClientGeometry(
            target.window,
            target.hintWindowId,
            target.isRaw,
            manager,
          );
          const minW = request.minWidth > 0 ? request.minWidth + geom.extraWidth : 0;
          const minH = request.minHeight > 0 ? request.minHeight + geom.extraHeight : 0;
          const maxW = request.maxWidth > 0 ? request.maxWidth + geom.extraWidth : 0;
          const maxH = request.maxHeight > 0 ? request.maxHeight + geom.extraHeight : 0;
          if (
            minW > MAX_WINDOW_DIMENSION ||
            minH > MAX_WINDOW_DIMENSION ||
            maxW > MAX_WINDOW_DIMENSION ||
            maxH > MAX_WINDOW_DIMENSION
          ) {
            throw new Error(
              `computed outer limits (${minW}x${minH}..${maxW}x${maxH}) exceed i32::MAX`,
            );
          }
          // Local test instrumentation (manual suite M36 min-size family greps
          // this dispatch line as the product contract; the OK echo logged by
          // WindowManager is the system's post-clamp result).
          hilog.info(
            DOMAIN,
            TAG,
            "set-client-limits %{public}d: inner min=%{public}dx%{public}d max=%{public}dx%{public}d chrome=%{public}dx%{public}d -> outer min=%{public}dx%{public}d max=%{public}dx%{public}d",
            request.windowId,
            request.minWidth,
            request.minHeight,
            request.maxWidth,
            request.maxHeight,
            geom.extraWidth,
            geom.extraHeight,
            minW,
            minH,
            maxW,
            maxH,
          );
          await manager.setWindowLimitsForWindow(target.window, minW, minH, maxW, maxH);
        }
        this.assertCallActive(context);
      } catch (error) {
        throw new Error(`set-client-limits failed: ${String(error)}`);
      }
      return { typeName: ACKNOWLEDGEMENT_TYPE, value: new BridgeAcknowledgement(true) };
    }

    if (action === "request-user-attention") {
      // OHOS has no window-layer requestAttention API; emulate via a notification
      // (upstream PR#45). Fire-and-forget: publish failure is non-fatal and the
      // 1600004 (notification disabled) path pops the system authorization dialog
      // then retries. Unlike the old ArkHelper version we run in an async bridge
      // context, so hilog is safe everywhere here.
      const request = parseWindowIdRequest(payload);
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
        try {
          await notificationManager.publish(notification);
          hilog.info(
            DOMAIN,
            TAG,
            "request-user-attention: published OK (id=%{public}d, window=%{public}d)",
            notifId,
            request.windowId,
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
          // 1600004 = notification not enabled → pop the system authorization
          // dialog (requestEnableNotification) and retry once.
          if (code === 1600004 && !retry) {
            try {
              await notificationManager.requestEnableNotification(context.abilityContext);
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
      return { typeName: ACKNOWLEDGEMENT_TYPE, value: new BridgeAcknowledgement(true) };
    }

    if (action === "set-ime-position") {
      // Notifies the IME of the cursor rect via updateCursor (API10+). tao passes
      // physical pixels; CursorInfo left/top are px too — pass through directly.
      // Requires a focused editor (an HTML input counts — ArkWeb goes through the
      // system IME framework); without one the call fails with 12800009, which is
      // normal for any app. D3.8: awaits updateCursor and returns the result
      // directly instead of the old ArkHelper poll/getImePositionResult scheme.
      const request = parseImePositionRequest(payload);
      const cursorInfo: ESObject = {
        left: Math.round(request.x),
        top: Math.round(request.y),
        width: 1, // cursor width (px)
        height: 24, // cursor height (px, approximates line height)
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
        return {
          typeName: IME_POSITION_RESPONSE_TYPE,
          value: new ImePositionResponse(true, 0, "OK"),
        };
      } catch (error) {
        const code = (error as BusinessError).code ?? -1;
        // 12800009 = input method client detached — no focused editor; caller decides severity.
        hilog.warn(
          DOMAIN,
          TAG,
          "set-ime-position: updateCursor failed code=%{public}s",
          String(code),
        );
        return {
          typeName: IME_POSITION_RESPONSE_TYPE,
          value: new ImePositionResponse(false, code as number, String(error)),
        };
      }
    }

    if (action === "set-draggable") {
      const request = parseDraggableRequest(payload);
      if (deviceInfo.sdkApiVersion < 20) {
        throw new Error(`set-draggable requires API20+, current ${deviceInfo.sdkApiVersion}`);
      }
      const target = await this.resolveTargetWindow(request.windowId, context);
      try {
        await target.window.enableDrag(request.enable);
        this.assertCallActive(context);
        return { typeName: ACKNOWLEDGEMENT_TYPE, value: new BridgeAcknowledgement(true) };
      } catch (error) {
        throw new Error(`set-draggable failed: ${String(error)}`);
      }
    }

    if (action === "set-keep-screen-on") {
      const request = parseKeepScreenOnRequest(payload);
      const target = await this.resolveTargetWindow(request.windowId, context);
      await target.window.setWindowKeepScreenOn(request.on);
      this.assertCallActive(context);
      return { typeName: ACKNOWLEDGEMENT_TYPE, value: new BridgeAcknowledgement(true) };
    }

    if (action === "set-resize-by-drag") {
      const request = parseDraggableRequest(payload);
      const manager = WindowManager.getInstance();
      const target = await this.resolveTargetWindow(request.windowId, context);
      const win = target.window;
      try {
        if (this.isAbilityMainWindow(target, context, manager)) {
          if (deviceInfo.sdkApiVersion < 14) {
            throw new Error(
              `setResizeByDragEnabled requires API14+, current ${deviceInfo.sdkApiVersion}`,
            );
          }
          await win.setResizeByDragEnabled(request.enable);
        } else {
          if (deviceInfo.sdkApiVersion < 20) {
            throw new Error(
              `enableDrag requires API20+ for float sub-windows, current ${deviceInfo.sdkApiVersion}`,
            );
          }
          await win.enableDrag(request.enable);
          if (!target.isRaw) {
            manager.syncFloatResizableFlag(win, target.hintWindowId, request.enable);
          }
        }
        this.assertCallActive(context);
        return { typeName: ACKNOWLEDGEMENT_TYPE, value: new BridgeAcknowledgement(true) };
      } catch (error) {
        throw new Error(`set-resize-by-drag failed: ${String(error)}`);
      }
    }

    if (action === "get-real-window-id") {
      // §4.1 & G2: read getWindowProperties().id directly from the resolved target Window.
      const request = parseWindowIdRequest(payload);
      const target = await this.resolveTargetWindow(request.windowId, context);
      const realId = target.window.getWindowProperties().id;
      if (!Number.isInteger(realId) || realId < 1 || realId > MAX_WINDOW_DIMENSION) {
        throw new Error(
          `get-real-window-id: window ${request.windowId} returned invalid id '${realId}'`,
        );
      }
      this.assertCallActive(context);
      return { typeName: REAL_WINDOW_ID_RESPONSE_TYPE, value: new RealWindowIdResponse(realId) };
    }

    if (action === "set-window-icon") {
      await setWindowIcon(payload, context);
      return { typeName: ACKNOWLEDGEMENT_TYPE, value: new BridgeAcknowledgement(true) };
    }
    if (action === "set-custom-cursor") {
      const request = parseCustomCursor(payload);
      const target = await this.resolveTargetWindow(request.windowId, context);
      const win = target.window;
      const bytes = new Uint8Array(request.rgba);
      const pixelMap = await image.createPixelMap(bytes.buffer, {
        size: { width: request.width, height: request.height },
        pixelFormat: image.PixelMapFormat.RGBA_8888,
        srcPixelFormat: image.PixelMapFormat.RGBA_8888,
        alphaType: image.AlphaType.UNPREMUL,
        editable: false,
      });
      try {
        this.assertCallActive(context);
        const nativeId = win.getWindowProperties().id;
        await pointer.setCustomCursor(nativeId, pixelMap, request.hotspotX, request.hotspotY);
        this.assertCallActive(context);
      } catch (error) {
        try {
          await pixelMap.release();
        } catch (releaseError) {
          console.warn(`Cursor release failed: ${String(releaseError)}`);
        }
        throw error as Error;
      }
      await pixelMap.release();
      this.assertCallActive(context);
      return { typeName: ACKNOWLEDGEMENT_TYPE, value: new BridgeAcknowledgement(true) };
    }

    if (action === "set-cursor-icon") {
      const request = parseCursorIconRequest(payload);
      const target = await this.resolveTargetWindow(request.windowId, context);
      try {
        pointer.setPointerStyleSync(
          target.window.getWindowProperties().id,
          request.style as pointer.PointerStyle,
        );
        this.assertCallActive(context);
        return { typeName: ACKNOWLEDGEMENT_TYPE, value: new BridgeAcknowledgement(true) };
      } catch (error) {
        throw new Error(`set-cursor-icon failed: ${String(error)}`);
      }
    }

    if (action === "set-cursor-visible") {
      const request = parseCursorVisibleRequest(payload);
      // The caller serializes visibility changes using this acknowledgement.
      // Returning before native completion can restore a cursor after newer input.
      let accepted = true;
      try {
        await WindowManager.getInstance().setPointerVisible(request.visible);
      } catch (error) {
        if ((error as BusinessError).code !== 801) {
          throw error as Error;
        }
        accepted = false;
      }
      this.assertCallActive(context);
      return { typeName: ACKNOWLEDGEMENT_TYPE, value: new BridgeAcknowledgement(accepted) };
    }

    if (action === "set-decoration-flags") {
      const request = parseDecorationFlagsRequest(payload);
      const target = await this.resolveTargetWindow(request.windowId, context);
      if (target.isRaw) {
        throw new Error(
          `set-decoration-flags failed: raw OS window ${request.windowId} has no framework title bar`,
        );
      }
      try {
        WindowManager.getInstance().setDecorationFlagsForWindow(
          target.window,
          target.hintWindowId,
          request.flags,
        );
        this.assertCallActive(context);
      } catch (error) {
        throw new Error(`set-decoration-flags failed: ${String(error)}`);
      }
      return { typeName: ACKNOWLEDGEMENT_TYPE, value: new BridgeAcknowledgement(true) };
    }

    if (action === "set-privacy-mode") {
      const request = expectBridgeRequestType(
        payload,
        this.id,
        action,
        PRIVACY_REQUEST_TYPE,
      ) as WindowPrivacyRequest;
      if (!isWindowId(request?.windowId) || typeof request?.enabled !== "boolean") {
        throw new Error("set-privacy-mode requires a valid windowId and boolean enabled");
      }
      const target = await this.resolveTargetWindow(request.windowId, context);
      await target.window.setWindowPrivacyMode(request.enabled);
      this.assertCallActive(context);
      return { typeName: ACKNOWLEDGEMENT_TYPE, value: new BridgeAcknowledgement(true) };
    }

    if (action === "set-shadow") {
      const request = expectBridgeRequestType(
        payload,
        this.id,
        action,
        SHADOW_REQUEST_TYPE,
      ) as WindowShadowRequest;
      if (
        !isWindowId(request?.windowId) ||
        typeof request?.enabled !== "boolean" ||
        typeof request?.radius !== "number" ||
        !Number.isFinite(request.radius) ||
        request.radius < 0
      ) {
        throw new Error("set-shadow requires a valid windowId, enabled, and radius >= 0");
      }
      const target = await this.resolveTargetWindow(request.windowId, context);
      const win = target.window;
      this.assertCallActive(context);
      const shadowApi = win as ESObject as WindowShadowApi;
      let accepted = false;
      if (this.isAbilityMainWindow(target, context, WindowManager.getInstance())) {
        if (
          deviceInfo.sdkApiVersion >= 20 &&
          typeof shadowApi.setWindowShadowEnabled === "function"
        ) {
          try {
            await shadowApi.setWindowShadowEnabled(request.enabled);
            this.assertCallActive(context);
            accepted = true;
          } catch (error) {
            const code = (error as BusinessError).code;
            if (code !== 201 && code !== 801 && code !== 1300004) {
              throw error as Error;
            }
          }
        }
      } else if (
        deviceInfo.sdkApiVersion >= 17 &&
        typeof shadowApi.setWindowShadowRadius === "function"
      ) {
        try {
          shadowApi.setWindowShadowRadius(request.enabled ? request.radius : 0.0);
          accepted = true;
        } catch (error) {
          const code = (error as BusinessError).code;
          if (code !== 801 && code !== 1300004) {
            throw error as Error;
          }
        }
      }
      return { typeName: ACKNOWLEDGEMENT_TYPE, value: new BridgeAcknowledgement(accepted) };
    }

    if (action === "get-title-button-rect") {
      const request = parseWindowIdRequest(payload);
      const target = await this.resolveTargetWindow(request.windowId, context);
      this.assertCallActive(context);
      try {
        const rect = target.window.getTitleButtonRect();
        return {
          typeName: TITLE_BUTTON_RECT_RESPONSE_TYPE,
          value: new TitleButtonRectResponse(true, rect.right, rect.top, rect.width, rect.height),
        };
      } catch (error) {
        const code = (error as BusinessError).code;
        if (code === 801 || code === 1300004) {
          return {
            typeName: TITLE_BUTTON_RECT_RESPONSE_TYPE,
            value: new TitleButtonRectResponse(false, 0, 0, 0, 0),
          };
        }
        throw error as Error;
      }
    }

    if (action === "set-input-region") {
      const request = expectBridgeRequestType(
        payload,
        this.id,
        action,
        INPUT_REGION_REQUEST_TYPE,
      ) as WindowInputRegionRequest;
      if (
        !isWindowId(request?.windowId) ||
        !Array.isArray(request?.rects) ||
        request.rects.length > 256 ||
        typeof request?.reset !== "boolean"
      ) {
        throw new Error("set-input-region requires a valid windowId, rects array, and reset");
      }
      for (const rect of request.rects) {
        if (
          !rect ||
          !Number.isInteger(rect.left) ||
          !Number.isInteger(rect.top) ||
          !Number.isInteger(rect.width) ||
          !Number.isInteger(rect.height) ||
          rect.width < 0 ||
          rect.height < 0
        ) {
          throw new Error(
            "set-input-region rectangles require integer coordinates and non-negative sizes",
          );
        }
      }
      const target = await this.resolveTargetWindow(request.windowId, context);
      const win = target.window;
      this.assertCallActive(context);
      if (!request.reset && request.rects.length === 0) {
        await win.setWindowTouchable(false);
        this.assertCallActive(context);
        return { typeName: ACKNOWLEDGEMENT_TYPE, value: new BridgeAcknowledgement(true) };
      }
      await win.setWindowTouchable(true);
      this.assertCallActive(context);
      const manager = WindowManager.getInstance();
      const rootNode =
        request.windowId === 0
          ? context.getRootFrameNode?.()
          : target.isRaw
            ? undefined
            : manager.getComponentRoot(target.hintWindowId);
      const touchAreasApi = win as ESObject as WindowTouchableAreasApi;
      if (
        deviceInfo.sdkApiVersion >= 26 &&
        typeof touchAreasApi.setTouchableAreas === "function" &&
        (request.reset || request.rects.length <= 10)
      ) {
        const windowRect = win.getWindowProperties().windowRect;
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
          this.assertCallActive(context);
          if (rootNode !== undefined) {
            const fullRegion: Rectangle[] = [{ x: 0, y: 0, width: "100%", height: "100%" }];
            rootNode.commonAttribute.responseRegion(fullRegion).mouseResponseRegion(fullRegion);
          }
          return { typeName: ACKNOWLEDGEMENT_TYPE, value: new BridgeAcknowledgement(true) };
        } catch (error) {
          const code = (error as BusinessError).code;
          if (code !== 201 && code !== 801) {
            throw error as Error;
          }
        }
      }
      if (rootNode !== undefined) {
        let regions: Rectangle[];
        if (request.reset) {
          regions = [{ x: 0, y: 0, width: "100%", height: "100%" }];
        } else {
          const uiCtx = win.getUIContext();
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
        return { typeName: ACKNOWLEDGEMENT_TYPE, value: new BridgeAcknowledgement(true) };
      }
      return { typeName: ACKNOWLEDGEMENT_TYPE, value: new BridgeAcknowledgement(request.reset) };
    }

    throw new Error(`Unsupported ohos.window action '${action}'`);
  }

  private async windowCommand(
    action: string,
    payload: BridgeTypedValue,
    context: BridgeCallContext,
  ): Promise<BridgeTypedValue> {
    const request = parseWindowIdRequest(payload);

    // destroy-window is idempotent: a window closed via FloatPage ✕ / system X
    // (`notifyWindowCloseRequested` + `removeWindow` + `destroyWindow`) is already
    // destroyed by the time the Rust event loop's close handler spawns its safety
    // destroy_window bridge call.
    if (action === "destroy-window") {
      if (request.windowId === 0) throw new Error("Cannot destroy the main Ability window (id 0)");
      let raw = this.rawWindows.get(request.windowId);
      if (raw === undefined) {
        const manager = WindowManager.getInstance();
        manager.cancelDeferredWindowCreation(request.windowId);
        await manager.waitForWindowCreation(request.windowId);
        this.assertCallActive(context);
        raw = this.rawWindows.get(request.windowId);
        if (raw === undefined) await manager.destroyWindow(request.windowId);
      }
      if (raw !== undefined) await this.destroyRawWindowEntry(request.windowId, raw);
      this.assertCallActive(context);
      return { typeName: ACKNOWLEDGEMENT_TYPE, value: new BridgeAcknowledgement(true) };
    }

    const manager = WindowManager.getInstance();
    if ((action === "show" || action === "restore") && !this.hasRawWindowId(request.windowId)) {
      manager.startDeferredWindowCreation(request.windowId);
    }
    const target = await this.resolveTargetWindow(request.windowId, context);
    const win = target.window;
    try {
      if (
        action === "restore" ||
        (action === "show" && this.isAbilityMainWindow(target, context, manager))
      ) {
        await manager.restoreWindow(target.hintWindowId, {
          window: win,
          onlyIfMinimized: action === "show",
          beforeRun: (): void => this.assertCallActive(context),
        });
      } else {
        await manager.runSerializedWindowOp(
          target.hintWindowId,
          async (): Promise<void> => {
            this.assertCallActive(context);
            if (action === "minimize") {
              await win.minimize();
            } else if (action === "maximize") {
              manager.snapshotPreMaximizeRect(target.hintWindowId, win);
              await win.maximize(window.MaximizePresentation.FOLLOW_APP_IMMERSIVE_SETTING);
            } else if (action === "recover") {
              const saved = manager.takePreMaximizeRect(win);
              try {
                await win.recover();
              } catch (err) {
                manager.restorePreMaximizeRectIfAbsent(win, saved);
                throw err as Error;
              }
              this.assertCallActive(context);
              await manager.restorePreMaximizeRect(target.hintWindowId, win, saved);
            } else if (action === "show") {
              const focusOnShow = target.isRaw
                ? undefined
                : manager.focusOnShow(target.hintWindowId);
              if (deviceInfo.sdkApiVersion >= 20 && focusOnShow !== undefined) {
                await win.showWindow({ focusOnShow });
              } else {
                await win.showWindow();
              }
            }
          },
          win,
        );
      }
      this.assertCallActive(context);
      return { typeName: ACKNOWLEDGEMENT_TYPE, value: new BridgeAcknowledgement(true) };
    } catch (error) {
      throw new Error(`${action} failed: ${String(error)}`);
    }
  }

  private async windowState(
    action: string,
    payload: BridgeTypedValue,
    context: BridgeCallContext,
  ): Promise<BridgeTypedValue> {
    const request = parseWindowIdRequest(payload);
    const target = await this.resolveTargetWindow(request.windowId, context);
    try {
      const value: boolean =
        action === "is-maximized"
          ? WindowManager.getInstance().isWindowMaximized(target.window)
          : target.window.getWindowStatus() === window.WindowStatusType.MINIMIZE;
      this.assertCallActive(context);
      return { typeName: STATE_RESPONSE_TYPE, value: new WindowStateResponse(value) };
    } catch (error) {
      throw new Error(`${action} failed: ${String(error)}`);
    }
  }

  private async resolveTargetWindow(
    windowId: number,
    context: BridgeCallContext,
  ): Promise<ResolvedWindowTarget> {
    this.assertCallActive(context);
    const manager = WindowManager.getInstance();
    if (windowId === 0) {
      // §4.1: Component logical ID 0 MUST resolve through BridgeHost's actual component Window;
      // never silently fall back to WindowManager.getWindow(0) (Ability main window).
      const win = context.getWindow();
      const managedId = manager.findManagedWindowId(win);
      if (managedId !== undefined && manager.isWindowDestroying(managedId)) {
        throw new Error(`Window '${managedId}' is closing`);
      }
      return { window: win, hintWindowId: managedId ?? 0, isRaw: false };
    }
    if (this.destroyingRawWindows.has(windowId)) {
      throw new Error(`Window '${windowId}' is closing`);
    }
    const raw = this.rawWindows.get(windowId);
    if (raw !== undefined) {
      return { window: raw.win, hintWindowId: windowId, isRaw: true };
    }
    if (manager.isWindowDestroying(windowId)) {
      throw new Error(`Window '${windowId}' is closing`);
    }
    // Rust can enqueue operations while createSubWindow is awaiting ArkUI content loading.
    await manager.waitForWindowCreation(windowId);
    this.assertCallActive(context);
    if (this.destroyingRawWindows.has(windowId)) {
      throw new Error(`Window '${windowId}' is closing`);
    }
    const rawAfterWait = this.rawWindows.get(windowId);
    if (rawAfterWait !== undefined) {
      return { window: rawAfterWait.win, hintWindowId: windowId, isRaw: true };
    }
    if (manager.isWindowDestroying(windowId)) {
      throw new Error(`Window '${windowId}' is closing`);
    }
    const win = manager.getWindow(windowId);
    if (win === undefined) {
      throw new Error(`Unknown OS window '${windowId}' for this plugin instance`);
    }
    return { window: win, hintWindowId: windowId, isRaw: false };
  }

  private assertCallActive(context: BridgeCallContext): void {
    if (!context.isActive()) {
      throw new Error("Window bridge call is no longer active");
    }
  }

  private colorString(color: number): string {
    return `#${(color >>> 0).toString(16).padStart(8, "0")}`;
  }

  override async onDispose(): Promise<void> {
    this.removeCloseInterceptor?.();
    this.removeCloseInterceptor = undefined;
    await this.prompts.dispose();
    this.promptChoices.dispose();
    await this.disposeRawWindows();
  }
}
