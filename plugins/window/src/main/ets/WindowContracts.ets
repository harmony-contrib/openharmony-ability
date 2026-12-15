import window from "@ohos.window";
import { BridgeTypedValue, expectBridgeRequestType } from "@ohos-rs/ability";
import { WindowPromptRequest } from "./PromptDialogs";
import { WindowPromptChoiceRequest } from "./PromptChoices";

export const MOVE_REQUESTED_TYPE = "ohos.window.MoveRequested";
export const MOVE_RESPONSE_TYPE = "ohos.window.MoveResponse";
export const CLOSE_REQUESTED_TYPE = "ohos.window.CloseRequested";
export const CLOSE_RESPONSE_TYPE = "ohos.window.CloseResponse";

export const AVOID_AREA_REQUEST_TYPE = "ohos.window.AvoidAreaRequest";
export const AVOID_AREA_RESPONSE_TYPE = "ohos.window.AvoidAreaResponse";
export const WINDOW_ID_REQUEST_TYPE = "ohos.window.WindowIdRequest";
export const DECORATIONS_REQUEST_TYPE = "ohos.window.DecorationsRequest";
export const FULLSCREEN_REQUEST_TYPE = "ohos.window.FullscreenRequest";
export const COLOR_REQUEST_TYPE = "ohos.window.ColorRequest";
export const BLUR_REQUEST_TYPE = "ohos.window.BlurRequest";
export const MOVE_REQUEST_TYPE = "ohos.window.MoveRequest";
export const DISPLAY_BOUNDS_REQUEST_TYPE = "ohos.window.DisplayBoundsRequest";
export const DISPLAY_GEOMETRY_TYPE = "ohos.window.DisplayGeometry";
export const RESIZE_REQUEST_TYPE = "ohos.window.ResizeRequest";
export const FOCUSABLE_REQUEST_TYPE = "ohos.window.FocusableRequest";
export const TOUCHABLE_REQUEST_TYPE = "ohos.window.TouchableRequest";
export const TOPMOST_REQUEST_TYPE = "ohos.window.TopmostRequest";
export const TITLE_REQUEST_TYPE = "ohos.window.TitleRequest";
export const LIMITS_REQUEST_TYPE = "ohos.window.LimitsRequest";
export const IME_POSITION_REQUEST_TYPE = "ohos.window.ImePositionRequest";
export const DRAGGABLE_REQUEST_TYPE = "ohos.window.DraggableRequest";
export const KEEP_SCREEN_ON_REQUEST_TYPE = "ohos.window.KeepScreenOnRequest";
export const CURSOR_ICON_REQUEST_TYPE = "ohos.window.CursorIconRequest";
export const CURSOR_VISIBLE_REQUEST_TYPE = "ohos.window.CursorVisibleRequest";
export const DECORATION_FLAGS_REQUEST_TYPE = "ohos.window.DecorationFlagsRequest";
export const PRIVACY_REQUEST_TYPE = "ohos.window.PrivacyRequest";
export const SHADOW_REQUEST_TYPE = "ohos.window.ShadowRequest";
export const TITLE_BUTTON_RECT_RESPONSE_TYPE = "ohos.window.TitleButtonRectResponse";
export const INPUT_REGION_REQUEST_TYPE = "ohos.window.InputRegionRequest";
export const STATUS_BAR_REQUEST_TYPE = "ohos.window.StatusBarRequest";
export const STACK_REQUEST_TYPE = "ohos.window.StackRequest";
export const STACK_RESPONSE_TYPE = "ohos.window.StackResponse";
export const PROMPT_CHOICE_REQUEST_TYPE = "ohos.window.PromptChoiceRequest";
export const PROMPT_CHOICE_RESPONSE_TYPE = "ohos.window.PromptChoiceResponse";
export const PROMPT_REQUEST_TYPE = "ohos.window.PromptRequest";
export const PROMPT_RESPONSE_TYPE = "ohos.window.PromptResponse";
export const ACKNOWLEDGEMENT_TYPE = "ohos.window.Acknowledgement";
export const STATE_RESPONSE_TYPE = "ohos.window.StateResponse";
export const IME_POSITION_RESPONSE_TYPE = "ohos.window.ImePositionResponse";
export const REAL_WINDOW_ID_RESPONSE_TYPE = "ohos.window.RealWindowIdResponse";
export const RECTS_RESPONSE_TYPE = "ohos.window.RectsResponse";
export const CLIENT_RECTS_RESPONSE_TYPE = "ohos.window.ClientRectsResponse";

const MAX_SAFE_INTEGER: number = 9007199254740991;
export const MAX_WINDOW_DIMENSION: number = 2147483647;
const MAX_ARGB_COLOR: number = 0xffffffff;

export function isSafeInteger(value: number): boolean {
  return Number.isInteger(value) && Math.abs(value) <= MAX_SAFE_INTEGER;
}

export function isWindowId(value: number): boolean {
  return isSafeInteger(value) && value >= 0;
}

export function colorArgbToHex(color: number): string {
  return `#${(color >>> 0).toString(16).padStart(8, "0")}`;
}

export interface WindowCloseResponse {
  preventClose: boolean;
}

export interface WindowMoveResponse {
  startMoving: boolean;
}

export interface WindowStatusBarRequest {
  windowId: number;
  enabled: boolean;
  lightContent: boolean;
  background?: number | null;
  animated: boolean;
}

export interface WindowStackRequest {
  displayId: number;
  windowIds: number[];
}

export interface AvoidAreaRequest {
  areaType: number;
  windowId?: number | null;
}

export interface ParsedAvoidAreaRequest {
  areaType: number;
  windowId: number;
}

export interface WindowIdRequest {
  windowId: number;
}

export interface WindowDecorationsRequest {
  windowId: number;
  decorations: boolean;
}

export interface WindowFullscreenRequest {
  windowId: number;
  on: boolean;
}

export interface WindowColorRequest {
  windowId: number;
  color: number;
}

export interface WindowBlurRequest {
  windowId: number;
  radius: number;
}

export interface WindowMoveRequest {
  windowId: number;
  x: number;
  y: number;
}

export interface WindowDisplayBoundsRequest {
  windowId: number;
  displayId: number;
  x: number;
  y: number;
  width: number;
  height: number;
}

export interface WindowResizeRequest {
  windowId: number;
  width: number;
  height: number;
}

export interface WindowFocusableRequest {
  windowId: number;
  focusable: boolean;
}

export interface WindowTouchableRequest {
  windowId: number;
  touchable: boolean;
}

export interface WindowPrivacyRequest {
  windowId: number;
  enabled: boolean;
}

export interface WindowShadowRequest {
  windowId: number;
  enabled: boolean;
  radius: number;
}

export interface InputRawRect {
  top: number;
  left: number;
  width: number;
  height: number;
}

export interface WindowInputRegionRequest {
  windowId: number;
  rects: InputRawRect[];
  reset: boolean;
}

export interface WindowTopmostRequest {
  windowId: number;
  topmost: boolean;
}

export interface WindowTitleRequest {
  windowId: number;
  title: string;
}

export interface WindowLimitsRequest {
  windowId: number;
  minWidth: number;
  minHeight: number;
  maxWidth: number;
  maxHeight: number;
}

export interface ImePositionRequest {
  windowId: number;
  x: number;
  y: number;
}

export interface WindowDraggableRequest {
  windowId: number;
  enable: boolean;
}

export interface WindowKeepScreenOnRequest {
  windowId: number;
  on: boolean;
}

export interface CursorIconRequest {
  windowId: number;
  style: number;
}

export interface CursorVisibleRequest {
  /** Global pointer visibility — no windowId (pointer.setPointerVisible is process-wide). */
  visible: boolean;
}

export interface DecorationFlagsRequest {
  windowId: number;
  flags: number;
}

export class TitleButtonRectResponse {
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

export class AvoidAreaRectResponse {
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

export class AvoidAreaValueResponse {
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

export class AvoidAreaResponse {
  readonly area: AvoidAreaValueResponse;

  constructor(area: window.AvoidArea) {
    this.area = new AvoidAreaValueResponse(area);
  }
}

export class WindowStateResponse {
  readonly value: boolean;

  constructor(value: boolean) {
    this.value = value;
  }
}

export class WindowStackResponse {
  readonly windowIds: number[];

  constructor(windowIds: number[]) {
    this.windowIds = windowIds;
  }
}

export class WindowPromptResponse {
  readonly index: number;

  constructor(index: number) {
    this.index = index;
  }
}

export class ImePositionResponse {
  readonly ok: boolean;
  readonly code: number;
  readonly message: string;

  constructor(ok: boolean, code: number, message: string) {
    this.ok = ok;
    this.code = code;
    this.message = message;
  }
}

export class WindowRealIdResponse {
  readonly windowId: number;

  constructor(windowId: number) {
    this.windowId = windowId;
  }
}

export class PlainRectResponse {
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

export class WindowRectsResponse {
  readonly windowRect: PlainRectResponse;
  readonly drawableRect: PlainRectResponse;

  constructor(windowRect: window.Rect, drawableRect: window.Rect) {
    this.windowRect = new PlainRectResponse(windowRect);
    this.drawableRect = new PlainRectResponse(drawableRect);
  }
}

export class WindowClientRectsResponse {
  readonly windowRect: PlainRectResponse;
  readonly clientRect: PlainRectResponse;

  constructor(windowRect: window.Rect, clientRect: window.Rect) {
    this.windowRect = new PlainRectResponse(windowRect);
    this.clientRect = new PlainRectResponse(clientRect);
  }
}

export function parseDisplayBounds(payload: BridgeTypedValue): WindowDisplayBoundsRequest {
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

export function parseAvoidAreaRequest(payload: BridgeTypedValue): ParsedAvoidAreaRequest {
  if (payload.typeName !== AVOID_AREA_REQUEST_TYPE || typeof payload.value !== "object") {
    throw new Error(`ohos.window.get-avoid-area requires bridge type ${AVOID_AREA_REQUEST_TYPE}`);
  }
  const request = payload.value as AvoidAreaRequest;
  if (!Number.isInteger(request?.areaType)) {
    throw new Error("get-avoid-area.areaType must be an integer");
  }
  const rawWindowId = request.windowId;
  let windowId = 0;
  if (rawWindowId !== undefined && rawWindowId !== null) {
    if (!isWindowId(rawWindowId)) {
      throw new Error("get-avoid-area.windowId must be a non-negative integer");
    }
    windowId = rawWindowId;
  }
  return { areaType: request.areaType, windowId };
}

export function parseStatusBarRequest(payload: BridgeTypedValue): WindowStatusBarRequest {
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

export function parseStackRequest(payload: BridgeTypedValue): WindowStackRequest {
  if (payload.typeName !== STACK_REQUEST_TYPE || typeof payload.value !== "object") {
    throw new Error(`get-window-stack requires ${STACK_REQUEST_TYPE}`);
  }
  const request = payload.value as WindowStackRequest;
  if (
    !isWindowId(request?.displayId) ||
    !Array.isArray(request?.windowIds) ||
    request.windowIds.some((id: number) => !isWindowId(id))
  ) {
    throw new Error("Invalid window stack request");
  }
  return request;
}

export function parsePromptChoiceRequest(payload: BridgeTypedValue): WindowPromptChoiceRequest {
  if (payload.typeName !== PROMPT_CHOICE_REQUEST_TYPE || typeof payload.value !== "object") {
    throw new Error(`show-prompt-choice requires ${PROMPT_CHOICE_REQUEST_TYPE}`);
  }
  const request = payload.value as WindowPromptChoiceRequest;
  if (!isWindowId(request?.windowId)) {
    throw new Error("Invalid prompt choice window");
  }
  return request;
}

export function parsePromptDialogRequest(payload: BridgeTypedValue): WindowPromptRequest {
  if (payload.typeName !== PROMPT_REQUEST_TYPE || typeof payload.value !== "object") {
    throw new Error(`show-prompt requires ${PROMPT_REQUEST_TYPE}`);
  }
  const request = payload.value as WindowPromptRequest;
  if (!isWindowId(request?.windowId)) {
    throw new Error("Invalid prompt window");
  }
  return request;
}

export function parseWindowIdRequest(payload: BridgeTypedValue): WindowIdRequest {
  if (payload.typeName !== WINDOW_ID_REQUEST_TYPE || typeof payload.value !== "object") {
    throw new Error(`ohos.window requires bridge type ${WINDOW_ID_REQUEST_TYPE}`);
  }
  const request = payload.value as WindowIdRequest;
  if (!isWindowId(request?.windowId)) {
    throw new Error("windowId must be a non-negative integer");
  }
  return request;
}

export function parseDecorationsRequest(payload: BridgeTypedValue): WindowDecorationsRequest {
  if (payload.typeName !== DECORATIONS_REQUEST_TYPE || typeof payload.value !== "object") {
    throw new Error(`ohos.window.set-decorations requires bridge type ${DECORATIONS_REQUEST_TYPE}`);
  }
  const request = payload.value as WindowDecorationsRequest;
  if (!isWindowId(request?.windowId) || typeof request.decorations !== "boolean") {
    throw new Error("set-decorations requires a valid windowId and boolean decorations");
  }
  return request;
}

export function parseFullscreenRequest(payload: BridgeTypedValue): WindowFullscreenRequest {
  if (payload.typeName !== FULLSCREEN_REQUEST_TYPE || typeof payload.value !== "object") {
    throw new Error(`ohos.window.set-fullscreen requires bridge type ${FULLSCREEN_REQUEST_TYPE}`);
  }
  const request = payload.value as WindowFullscreenRequest;
  if (!isWindowId(request?.windowId) || typeof request.on !== "boolean") {
    throw new Error("set-fullscreen requires a valid windowId and boolean on");
  }
  return request;
}

export function parseColorRequest(payload: BridgeTypedValue): WindowColorRequest {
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

export function parseBlurRequest(payload: BridgeTypedValue): WindowBlurRequest {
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

export function parseMoveRequest(payload: BridgeTypedValue): WindowMoveRequest {
  if (payload.typeName !== MOVE_REQUEST_TYPE || typeof payload.value !== "object") {
    throw new Error(`ohos.window.move-to requires bridge type ${MOVE_REQUEST_TYPE}`);
  }
  const request = payload.value as WindowMoveRequest;
  if (!isWindowId(request?.windowId) || !isSafeInteger(request.x) || !isSafeInteger(request.y)) {
    throw new Error("move-to requires a valid windowId and finite coordinates");
  }
  return request;
}

export function parseResizeRequest(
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

export function parseFocusableRequest(payload: BridgeTypedValue): WindowFocusableRequest {
  if (payload.typeName !== FOCUSABLE_REQUEST_TYPE || typeof payload.value !== "object") {
    throw new Error(`ohos.window.set-focusable requires bridge type ${FOCUSABLE_REQUEST_TYPE}`);
  }
  const request = payload.value as WindowFocusableRequest;
  if (!isWindowId(request?.windowId) || typeof request.focusable !== "boolean") {
    throw new Error("set-focusable.focusable must be a boolean");
  }
  return request;
}

export function parseTouchableRequest(payload: BridgeTypedValue): WindowTouchableRequest {
  if (payload.typeName !== TOUCHABLE_REQUEST_TYPE || typeof payload.value !== "object") {
    throw new Error(`ohos.window.set-touchable requires bridge type ${TOUCHABLE_REQUEST_TYPE}`);
  }
  const request = payload.value as WindowTouchableRequest;
  if (!isWindowId(request?.windowId) || typeof request.touchable !== "boolean") {
    throw new Error("set-touchable.touchable must be a boolean");
  }
  return request;
}

export function parseTopmostRequest(payload: BridgeTypedValue): WindowTopmostRequest {
  if (payload.typeName !== TOPMOST_REQUEST_TYPE || typeof payload.value !== "object") {
    throw new Error(`ohos.window.set-topmost requires bridge type ${TOPMOST_REQUEST_TYPE}`);
  }
  const request = payload.value as WindowTopmostRequest;
  if (!isWindowId(request?.windowId) || typeof request.topmost !== "boolean") {
    throw new Error("set-topmost requires a valid windowId and boolean topmost");
  }
  return request;
}

export function parseTitleRequest(payload: BridgeTypedValue): WindowTitleRequest {
  if (payload.typeName !== TITLE_REQUEST_TYPE || typeof payload.value !== "object") {
    throw new Error(`ohos.window.set-title requires bridge type ${TITLE_REQUEST_TYPE}`);
  }
  const request = payload.value as WindowTitleRequest;
  if (!isWindowId(request?.windowId) || typeof request.title !== "string") {
    throw new Error("set-title requires a valid windowId and string title");
  }
  return request;
}

export function parseLimitsRequest(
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

export function parseImePositionRequest(payload: BridgeTypedValue): ImePositionRequest {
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

export function parseDraggableRequest(payload: BridgeTypedValue): WindowDraggableRequest {
  if (payload.typeName !== DRAGGABLE_REQUEST_TYPE || typeof payload.value !== "object") {
    throw new Error(`ohos.window.set-draggable requires bridge type ${DRAGGABLE_REQUEST_TYPE}`);
  }
  const request = payload.value as WindowDraggableRequest;
  if (!isWindowId(request?.windowId) || typeof request.enable !== "boolean") {
    throw new Error("set-draggable requires a valid windowId and boolean enable");
  }
  return request;
}

export function parseResizeByDragRequest(payload: BridgeTypedValue): WindowDraggableRequest {
  return parseDraggableRequest(payload);
}

export function parseFlagRequest(payload: BridgeTypedValue): WindowKeepScreenOnRequest {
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

export function parseCursorIconRequest(payload: BridgeTypedValue): CursorIconRequest {
  if (payload.typeName !== CURSOR_ICON_REQUEST_TYPE || typeof payload.value !== "object") {
    throw new Error(`ohos.window.set-cursor-icon requires bridge type ${CURSOR_ICON_REQUEST_TYPE}`);
  }
  const request = payload.value as CursorIconRequest;
  if (!isWindowId(request?.windowId) || !isSafeInteger(request?.style)) {
    throw new Error("set-cursor-icon requires a valid windowId and integer style");
  }
  return request;
}

export function parsePointerVisibleRequest(payload: BridgeTypedValue): CursorVisibleRequest {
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

export function parseDecorationFlagsRequest(payload: BridgeTypedValue): DecorationFlagsRequest {
  if (payload.typeName !== DECORATION_FLAGS_REQUEST_TYPE || typeof payload.value !== "object") {
    throw new Error(
      `ohos.window.set-decoration-flags requires bridge type ${DECORATION_FLAGS_REQUEST_TYPE}`,
    );
  }
  const request = payload.value as DecorationFlagsRequest;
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

export function parseWindowPrivacyRequest(
  payload: BridgeTypedValue,
  pluginId: string,
  action: string,
): WindowPrivacyRequest {
  const request = expectBridgeRequestType(
    payload,
    pluginId,
    action,
    PRIVACY_REQUEST_TYPE,
  ) as WindowPrivacyRequest;
  if (!isWindowId(request?.windowId) || typeof request?.enabled !== "boolean") {
    throw new Error("set-privacy-mode requires a valid windowId and boolean enabled");
  }
  return request;
}

export function parseShadowRequest(
  payload: BridgeTypedValue,
  pluginId: string,
  action: string,
): WindowShadowRequest {
  const request = expectBridgeRequestType(
    payload,
    pluginId,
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
  return request;
}

export function parseInputRegionRequest(
  payload: BridgeTypedValue,
  pluginId: string,
  action: string,
): WindowInputRegionRequest {
  const request = expectBridgeRequestType(
    payload,
    pluginId,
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
  return request;
}
