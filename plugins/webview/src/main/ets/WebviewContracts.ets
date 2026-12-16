import { WebHeader } from "@kit.ArkUI";
import { FrameNode } from "@ohos.arkui.node";
import { BridgeTypedValue, expectBridgeRequestType } from "@ohos-rs/ability";
import { NativeWebviewSettings } from "./NativeEmbedding";
import { WebviewInitializationScript } from "./WebviewKeyboardPolicy";

export const CREATE_REQUEST_TYPE = "ohos.webview.CreateRequest";
export const NATIVE_CREATE_REQUEST_TYPE = "ohos.webview.NativeCreateRequest";
export const CREATE_RESPONSE_TYPE = "ohos.webview.CreateResponse";
export const CONTROLLER_REQUEST_TYPE = "ohos.webview.ControllerRequest";
export const SET_BOUNDS_REQUEST_TYPE = "ohos.webview.SetBoundsRequest";
export const ACKNOWLEDGEMENT_TYPE = "ohos.webview.Acknowledgement";
export const SCRIPT_REQUEST_TYPE = "ohos.webview.ScriptRequest";
export const SCRIPT_RESPONSE_TYPE = "ohos.webview.ScriptResponse";
export const STRING_RESPONSE_TYPE = "ohos.webview.StringResponse";
export const BOOLEAN_RESPONSE_TYPE = "ohos.webview.BooleanResponse";
export const NAVIGATION_REQUEST_TYPE = "ohos.webview.NavigationRequest";
export const NAVIGATION_RESPONSE_TYPE = "ohos.webview.NavigationResponse";
export const DOWNLOAD_START_REQUEST_TYPE = "ohos.webview.DownloadStartRequest";
export const DOWNLOAD_START_RESPONSE_TYPE = "ohos.webview.DownloadStartResponse";
export const DOWNLOAD_END_EVENT_TYPE = "ohos.webview.DownloadEndEvent";
export const TITLE_CHANGE_EVENT_TYPE = "ohos.webview.TitleChangeEvent";
export const SCALE_CHANGE_EVENT_TYPE = "ohos.webview.ScaleChangeEvent";
export const FULLSCREEN_CHANGE_EVENT_TYPE = "ohos.webview.FullScreenChangeEvent";
export const ENGINE_LIFECYCLE_EVENT_TYPE = "ohos.webview.EngineLifecycleEvent";
export const ENGINE_LIFECYCLE_RESPONSE_TYPE = "ohos.webview.EngineLifecycleResponse";
export const CONTROLLER_EVENT_TYPE = "ohos.webview.ControllerEvent";
export const EVENT_ACKNOWLEDGEMENT_TYPE = "ohos.webview.EventAcknowledgement";
export const PRINT_REQUEST_TYPE = "ohos.webview.PrintRequest";
export const PRINT_RESPONSE_TYPE = "ohos.webview.PrintResponse";
export const PRINT_STATE_EVENT_TYPE = "ohos.webview.PrintStateEvent";
export const CAPTURE_RESPONSE_TYPE = "ohos.webview.CaptureBytesResponse";
export const PICK_COLOR_RESPONSE_TYPE = "ohos.webview.PickColorResponse";
export const USER_AGENT_REQUEST_TYPE = "ohos.webview.UserAgentRequest";
export const DOCUMENT_OPTIONS_REQUEST_TYPE = "ohos.webview.DocumentOptionsRequest";
export const DEFAULT_STORE_REQUEST_TYPE = "ohos.webview.DefaultStoreRequest";
export const COOKIES_RESPONSE_TYPE = "ohos.webview.CookiesResponse";
export const VIEWPORT_REQUEST_TYPE = "ohos.webview.ViewportRequest";
export const DRAG_EVENT_TYPE = "ohos.webview.DragEvent";
export const DROP_EVENT_TYPE = "ohos.webview.DropEvent";
export const NEW_WINDOW_REQUEST_TYPE = "ohos.webview.NewWindowRequest";
export const NEW_WINDOW_RESPONSE_TYPE = "ohos.webview.NewWindowResponse";
export const PAGE_EVENT_TYPE = "ohos.webview.PageEvent";
export const STATE_RESPONSE_TYPE = "ohos.webview.StateBytesResponse";
export const RESTORE_STATE_REQUEST_TYPE = "ohos.webview.RestoreStateBytesRequest";
export const AUDIO_MUTED_REQUEST_TYPE = "ohos.webview.AudioMutedRequest";
export const LOAD_ERROR_EVENT_TYPE = "ohos.webview.LoadErrorEvent";
export const AUDIO_STATE_EVENT_TYPE = "ohos.webview.AudioStateEvent";
export const RENDER_EXITED_EVENT_TYPE = "ohos.webview.RenderExitedEvent";
export const PERMISSION_REQUEST_EVENT_TYPE = "ohos.webview.PermissionRequestEvent";
export const HTTP_AUTH_REQUEST_EVENT_TYPE = "ohos.webview.HttpAuthRequestEvent";
export const SSL_ERROR_EVENT_TYPE = "ohos.webview.SslErrorBytesEvent";

export interface NativeCreatePayload {
  targetId: number;
  webview: WebviewCreatePayload;
  settings: NativeWebviewSettings;
}

export class NativeNodeReadyPayload {
  readonly targetId: number;
  readonly content: FrameNode;
  constructor(targetId: number, content: FrameNode) {
    this.targetId = targetId;
    this.content = content;
  }
}

export class NativeNodeRetiringPayload {
  readonly targetId: number;
  constructor(targetId: number) {
    this.targetId = targetId;
  }
}

export interface WebviewDefaultStorePayload {
  incognito?: boolean | null;
}

export interface WebviewRegion {
  x: number;
  y: number;
  width: number;
  height: number;
}

export interface WebviewViewportRequest {
  id: string;
  frame: WebviewRegion;
  clip: WebviewRegion;
  inputRegions: WebviewRegion[];
}

export interface WebviewSetBoundsPayload {
  id: string;
  x?: number | null;
  y?: number | null;
  width?: number | null;
  height?: number | null;
}

export interface WebviewStyle {
  x?: number | string | null;
  y?: number | string | null;
  width?: number | string | null;
  height?: number | string | null;
  visible?: boolean | null;
  backgroundColor?: string | null;
  blurRadius?: number | null;
}

export interface NativeControllerEvent {
  id: string;
  targetId: number;
  nativeTag: string;
  incognito?: boolean;
}

export interface WebviewEventOptions {
  navigationIntercept?: boolean | null;
  downloadStart?: boolean | null;
  downloadEnd?: boolean | null;
  titleChange?: boolean | null;
  scaleChange?: boolean | null;
  dragDrop?: boolean | null;
  newWindow?: boolean | null;
  pageBegin?: boolean | null;
  pageEnd?: boolean | null;
  loadError?: boolean | null;
  keyEvent?: boolean | null;
  audioState?: boolean | null;
  windowExit?: boolean | null;
  renderExited?: boolean | null;
  permissionRequest?: boolean | null;
  httpAuthRequest?: boolean | null;
  sslError?: boolean | null;
  fullScreenChange?: boolean | null;
}

export interface WebviewCreatePayload {
  id: string;
  parentHandle?: number | null;
  windowId?: number | null;
  url?: string | null;
  html?: string | null;
  style?: WebviewStyle | null;
  javascriptEnabled?: boolean | null;
  domStorageAccess?: boolean | null;
  devtools?: boolean | null;
  userAgent?: string | null;
  autoplay?: boolean | null;
  initializationScripts?: WebviewInitializationScript[] | null;
  headers?: Record<string, string> | null;
  transparent?: boolean | null;
  clipboard?: boolean | null;
  /**
   * Keyboard zoom-hotkey policy (Ctrl+=/-/0). When explicitly `true` the
   * chords are let through to the page, where the host polyfill applies the
   * absolute zoom targets and the engine's own combo zoom is pinned off on
   * API 22+ (`zoomControlAccess(false)`). When `false` the chords are
   * consumed; when unset the base behavior is kept (keys reach the page and
   * the engine combo zoom stays active). On APIs below 22 the attribute does
   * not exist, so even with an explicit `true` the engine combo zoom stays
   * enabled and may stack on top of the polyfill's targets (known
   * limitation).
   */
  zoomHotkeys?: boolean | null;
  dragDropOverlay?: boolean | null;
  underlay?: boolean | null;
  httpsInterceptProtocolList?: string[] | null;
  incognito?: boolean | null;
  nativeKeyboard?: boolean | null;
  eventOptions?: WebviewEventOptions | null;
}

export interface ControllerPayload {
  id: string;
  visible?: boolean | null;
  color?: string | null;
  url?: string | null;
  html?: string | null;
  headers?: Record<string, string> | null;
  zoom?: number | null;
  x?: number | null;
  y?: number | null;
}

export interface ScriptPayload {
  id: string;
  script: string;
  timeoutMs?: number | null;
}

export interface DocumentOptionsRequest {
  id: string;
  javascriptEnabled?: boolean | null;
  initializationScripts?: WebviewInitializationScript[] | null;
}

export interface WebviewUserAgentRequest {
  id: string;
  userAgent: string;
}

export interface WebviewRestoreStatePayload {
  id: string;
  state: Uint8Array;
}

export interface WebviewAudioMutedPayload {
  id: string;
  muted: boolean;
}

export interface WebviewPdfConfig {
  width?: number;
  height?: number;
  marginTop?: number;
  marginBottom?: number;
  marginLeft?: number;
  marginRight?: number;
  scale?: number;
  shouldPrintBackground?: boolean;
}

export interface WebviewPrintRequest {
  id: string;
  path: string;
  pdfConfig?: WebviewPdfConfig | null;
}

export interface WebviewCookie {
  name: string;
  value: string;
  domain: string;
  path: string;
  secure: boolean;
  httpOnly: boolean;
  sameSite: string;
  expires?: number;
}

export interface WebviewNavigationResponse {
  intercept: boolean;
}

export interface WebviewDownloadStartResponse {
  allow: boolean;
  tempPath?: string;
  deferStart?: boolean | null;
}

export interface WebviewNewWindowResponse {
  allow: boolean;
}

export interface WebviewSchemeDeclaration {
  scheme: string;
  options: number;
}

export interface WebviewEngineLifecycleResponse {
  accepted: boolean;
  schemes: WebviewSchemeDeclaration[];
}

export class WebviewCreatedResponse {
  readonly id: string;
  constructor(id: string) {
    this.id = id;
  }
}

export class WebviewAcceptedResponse {
  readonly accepted: boolean;
  constructor(accepted: boolean) {
    this.accepted = accepted;
  }
}

export class WebviewScriptResponse {
  readonly result: string | null;
  constructor(result: string | null) {
    this.result = result;
  }
}

export class WebviewCookiesResponse {
  readonly cookies: WebviewCookie[];
  constructor(cookies: WebviewCookie[]) {
    this.cookies = cookies;
  }
}

export class WebviewStringResponse {
  readonly value: string | null;
  constructor(value: string | null) {
    this.value = value;
  }
}

export class WebviewBooleanResponse {
  readonly value: boolean;
  constructor(value: boolean) {
    this.value = value;
  }
}

export class WebviewNavigationRequest {
  readonly id: string;
  readonly nativeTag: string;
  readonly url: string;
  constructor(id: string, nativeTag: string, url: string) {
    this.id = id;
    this.nativeTag = nativeTag;
    this.url = url;
  }
}

export class WebviewDownloadStartRequest {
  readonly id: string;
  readonly nativeTag: string;
  readonly url: string;
  readonly tempPath?: string;
  readonly suggestedName?: string;
  readonly downloadId?: string;
  constructor(
    id: string,
    nativeTag: string,
    url: string,
    tempPath: string | null,
    suggestedName?: string,
    downloadId?: string,
  ) {
    this.id = id;
    this.nativeTag = nativeTag;
    this.url = url;
    if (suggestedName !== undefined) this.suggestedName = suggestedName;
    if (downloadId !== undefined) this.downloadId = downloadId;
    if (tempPath !== null && tempPath !== undefined) this.tempPath = tempPath;
  }
}

export class WebviewDownloadEndEvent {
  readonly id: string;
  readonly nativeTag: string;
  readonly url: string;
  readonly tempPath?: string;
  readonly success: boolean;
  constructor(
    id: string,
    nativeTag: string,
    url: string,
    tempPath: string | null,
    success: boolean,
  ) {
    this.id = id;
    this.nativeTag = nativeTag;
    this.url = url;
    if (tempPath !== null && tempPath !== undefined) this.tempPath = tempPath;
    this.success = success;
  }
}

export class WebviewPrintStateEvent {
  readonly id: string;
  readonly state: string;
  readonly error?: string;
  constructor(id: string, state: string, error?: string) {
    this.id = id;
    this.state = state;
    if (error !== undefined && error !== null) this.error = error;
  }
}

export class WebviewTitleChangeEvent {
  readonly id: string;
  readonly nativeTag: string;
  readonly title: string;
  constructor(id: string, nativeTag: string, title: string) {
    this.id = id;
    this.nativeTag = nativeTag;
    this.title = title;
  }
}

export class WebviewScaleChangeEvent {
  readonly id: string;
  readonly nativeTag: string;
  readonly oldScale: number;
  readonly newScale: number;
  constructor(id: string, nativeTag: string, oldScale: number, newScale: number) {
    this.id = id;
    this.nativeTag = nativeTag;
    this.oldScale = oldScale;
    this.newScale = newScale;
  }
}

export class WebviewFullScreenChangeEvent {
  readonly id: string;
  readonly nativeTag: string;
  readonly entering: boolean;
  constructor(id: string, nativeTag: string, entering: boolean) {
    this.id = id;
    this.nativeTag = nativeTag;
    this.entering = entering;
  }
}

export class WebviewEngineLifecycleEvent {
  readonly phase: string;
  readonly schemes: WebviewSchemeDeclaration[];
  constructor(phase: string, schemes: WebviewSchemeDeclaration[]) {
    this.phase = phase;
    this.schemes = schemes;
  }
}

export class WebviewControllerEvent {
  readonly id: string;
  readonly nativeTag: string;
  readonly incognito: boolean;
  constructor(id: string, nativeTag: string, incognito: boolean = false) {
    this.id = id;
    this.nativeTag = nativeTag;
    this.incognito = incognito;
  }
}

export class WebviewDragEventPayload {
  readonly id: string;
  readonly nativeTag: string;
  readonly x: number;
  readonly y: number;
  constructor(id: string, nativeTag: string, x: number, y: number) {
    this.id = id;
    this.nativeTag = nativeTag;
    this.x = x;
    this.y = y;
  }
}

export class WebviewDropEventPayload {
  readonly id: string;
  readonly nativeTag: string;
  readonly x: number;
  readonly y: number;
  readonly paths: string[];
  constructor(id: string, nativeTag: string, x: number, y: number, paths: string[]) {
    this.id = id;
    this.nativeTag = nativeTag;
    this.x = x;
    this.y = y;
    this.paths = paths;
  }
}

export class WebviewNewWindowRequestPayload {
  readonly id: string;
  readonly nativeTag: string;
  readonly targetUrl: string;
  readonly isAlert: boolean;
  readonly isUserTrigger: boolean;
  constructor(
    id: string,
    nativeTag: string,
    targetUrl: string,
    isAlert: boolean,
    isUserTrigger: boolean,
  ) {
    this.id = id;
    this.nativeTag = nativeTag;
    this.targetUrl = targetUrl;
    this.isAlert = isAlert;
    this.isUserTrigger = isUserTrigger;
  }
}

export class WebviewPageEventPayload {
  readonly id: string;
  readonly nativeTag: string;
  readonly url: string;
  constructor(id: string, nativeTag: string, url: string) {
    this.id = id;
    this.nativeTag = nativeTag;
    this.url = url;
  }
}

export class WebviewPrintResponse {
  readonly success: boolean;
  constructor(success: boolean) {
    this.success = success;
  }
}

export class WebviewCaptureResponse {
  readonly png: Uint8Array;
  readonly width: number;
  readonly height: number;
  constructor(png: Uint8Array, width: number, height: number) {
    this.png = png;
    this.width = width;
    this.height = height;
  }
}

export class WebviewPickColorResponse {
  readonly r: number;
  readonly g: number;
  readonly b: number;
  readonly a: number;
  constructor(r: number, g: number, b: number, a: number) {
    this.r = r;
    this.g = g;
    this.b = b;
    this.a = a;
  }
}

export class WebviewStateResponse {
  readonly state?: Uint8Array;
  constructor(state?: Uint8Array) {
    if (state !== undefined) this.state = state;
  }
}

export class WebviewLoadErrorEventPayload {
  readonly id: string;
  readonly nativeTag: string;
  readonly url: string;
  readonly code: number;
  readonly description: string;
  constructor(id: string, nativeTag: string, url: string, code: number, description: string) {
    this.id = id;
    this.nativeTag = nativeTag;
    this.url = url;
    this.code = code;
    this.description = description;
  }
}

export class WebviewAudioStateEventPayload {
  readonly id: string;
  readonly nativeTag: string;
  readonly playing: boolean;
  constructor(id: string, nativeTag: string, playing: boolean) {
    this.id = id;
    this.nativeTag = nativeTag;
    this.playing = playing;
  }
}

export class WebviewRenderExitedEventPayload {
  readonly id: string;
  readonly nativeTag: string;
  readonly reason: string;
  readonly reasonCode: number;
  constructor(id: string, nativeTag: string, reason: string, reasonCode: number) {
    this.id = id;
    this.nativeTag = nativeTag;
    this.reason = reason;
    this.reasonCode = reasonCode;
  }
}

export class WebviewPermissionRequestEventPayload {
  readonly id: string;
  readonly nativeTag: string;
  readonly requestId: string;
  readonly origin: string;
  readonly resources: string[];
  constructor(
    id: string,
    nativeTag: string,
    requestId: string,
    origin: string,
    resources: string[],
  ) {
    this.id = id;
    this.nativeTag = nativeTag;
    this.requestId = requestId;
    this.origin = origin;
    this.resources = resources;
  }
}

export class WebviewHttpAuthRequestEventPayload {
  readonly id: string;
  readonly nativeTag: string;
  readonly requestId: string;
  readonly host: string;
  readonly realm: string;
  constructor(id: string, nativeTag: string, requestId: string, host: string, realm: string) {
    this.id = id;
    this.nativeTag = nativeTag;
    this.requestId = requestId;
    this.host = host;
    this.realm = realm;
  }
}

export class WebviewSslErrorEventPayload {
  readonly id: string;
  readonly nativeTag: string;
  readonly requestId: string;
  readonly url: string;
  readonly errorCode: number;
  readonly errorName: string;
  readonly isMainFrame: boolean;
  readonly certDer?: Uint8Array;
  constructor(
    id: string,
    nativeTag: string,
    requestId: string,
    url: string,
    errorCode: number,
    errorName: string,
    isMainFrame: boolean,
    certDer?: Uint8Array,
  ) {
    this.id = id;
    this.nativeTag = nativeTag;
    this.requestId = requestId;
    this.url = url;
    this.errorCode = errorCode;
    this.errorName = errorName;
    this.isMainFrame = isMainFrame;
    if (certDer !== undefined) this.certDer = certDer;
  }
}

let nextWebviewAsyncId = 1;

export function nextBridgeRequestId(prefix: string): string {
  return prefix + "-" + String(nextWebviewAsyncId++);
}

export function validWebviewRegion(r: WebviewRegion): boolean {
  return (
    r !== undefined &&
    r !== null &&
    Number.isFinite(r.x) &&
    Number.isFinite(r.y) &&
    Number.isFinite(r.width) &&
    Number.isFinite(r.height) &&
    r.width >= 0 &&
    r.height >= 0 &&
    r.width <= 16384 &&
    r.height <= 16384
  );
}

export function validateDocumentOptions(
  javascriptEnabled: boolean | null | undefined,
  scripts: WebviewInitializationScript[] | null | undefined,
): void {
  if (javascriptEnabled != null && typeof javascriptEnabled !== "boolean") {
    throw new Error("WebView javascriptEnabled must be a boolean");
  }
  if (scripts == null) {
    return;
  }
  if (!Array.isArray(scripts)) {
    throw new Error("WebView initializationScripts must be an array");
  }
  for (const item of scripts) {
    if (
      !item ||
      typeof item !== "object" ||
      typeof item.script !== "string" ||
      !Array.isArray(item.scriptRules)
    ) {
      throw new Error("WebView initialization script requires script and scriptRules");
    }
    for (const rule of item.scriptRules) {
      if (typeof rule !== "string") {
        throw new Error("WebView initialization script rules must be strings");
      }
    }
  }
}

export function parseDocumentOptions(payload: BridgeTypedValue): DocumentOptionsRequest {
  const value = expectBridgeRequestType(
    payload,
    "ohos.webview",
    "update-document-options",
    DOCUMENT_OPTIONS_REQUEST_TYPE,
  ) as DocumentOptionsRequest;
  if (typeof value.id !== "string" || !value.id.trim()) {
    throw new Error("WebView document options controller id must not be empty");
  }
  validateDocumentOptions(value.javascriptEnabled, value.initializationScripts);
  return {
    id: value.id,
    javascriptEnabled: value.javascriptEnabled,
    initializationScripts: value.initializationScripts?.map(
      (item: WebviewInitializationScript): WebviewInitializationScript => ({
        script: item.script,
        scriptRules: item.scriptRules.slice(),
      }),
    ),
  };
}

export function parseCreatePayload(payload: BridgeTypedValue): WebviewCreatePayload {
  return expectBridgeRequestType(
    payload,
    "ohos.webview",
    "create",
    CREATE_REQUEST_TYPE,
  ) as WebviewCreatePayload;
}

export function parseControllerPayload(
  payload: BridgeTypedValue,
  action: string,
): ControllerPayload {
  return expectBridgeRequestType(
    payload,
    "ohos.webview",
    action,
    CONTROLLER_REQUEST_TYPE,
  ) as ControllerPayload;
}

export function parseSetBoundsPayload(payload: BridgeTypedValue): WebviewSetBoundsPayload {
  const request = expectBridgeRequestType(
    payload,
    "ohos.webview",
    "set-bounds",
    SET_BOUNDS_REQUEST_TYPE,
  ) as WebviewSetBoundsPayload;
  if (!request?.id?.trim()) {
    throw new Error("WebView set-bounds controller id must not be empty");
  }
  if (
    request.x !== undefined &&
    request.x !== null &&
    (typeof request.x !== "number" || !Number.isFinite(request.x))
  ) {
    throw new Error("WebView set-bounds.x must be a finite number");
  }
  if (
    request.y !== undefined &&
    request.y !== null &&
    (typeof request.y !== "number" || !Number.isFinite(request.y))
  ) {
    throw new Error("WebView set-bounds.y must be a finite number");
  }
  if (
    request.width !== undefined &&
    request.width !== null &&
    (typeof request.width !== "number" || !Number.isFinite(request.width) || request.width < 0)
  ) {
    throw new Error("WebView set-bounds.width must be a finite non-negative number");
  }
  if (
    request.height !== undefined &&
    request.height !== null &&
    (typeof request.height !== "number" || !Number.isFinite(request.height) || request.height < 0)
  ) {
    throw new Error("WebView set-bounds.height must be a finite non-negative number");
  }
  return request;
}

export function parseScriptPayload(payload: BridgeTypedValue, action: string): ScriptPayload {
  const request = expectBridgeRequestType(
    payload,
    "ohos.webview",
    action,
    SCRIPT_REQUEST_TYPE,
  ) as ScriptPayload;
  if (!request?.id?.trim()) {
    throw new Error("WebView script controller id must not be empty");
  }
  if (typeof request.script !== "string") {
    throw new Error("WebView script must be a string");
  }
  if (
    request.timeoutMs !== undefined &&
    request.timeoutMs !== null &&
    (typeof request.timeoutMs !== "number" ||
      !Number.isFinite(request.timeoutMs) ||
      request.timeoutMs <= 0)
  ) {
    throw new Error("WebView script timeoutMs must be a positive finite number");
  }
  return request;
}

export function requireControllerString(
  value: string | null | undefined,
  description: string,
): string {
  if (typeof value !== "string") {
    throw new Error(`${description} must be a string`);
  }
  return value;
}

export function parsePrintRequest(payload: BridgeTypedValue, action: string): WebviewPrintRequest {
  const request = expectBridgeRequestType(
    payload,
    "ohos.webview",
    action,
    PRINT_REQUEST_TYPE,
  ) as WebviewPrintRequest;
  if (!request?.id?.trim()) {
    throw new Error("WebView print controller id must not be empty");
  }
  if (typeof request.path !== "string" || !request.path.trim()) {
    throw new Error("WebView print path must be a non-empty string");
  }
  return request;
}

export function parseUserAgentRequest(payload: BridgeTypedValue): WebviewUserAgentRequest {
  const request = expectBridgeRequestType(
    payload,
    "ohos.webview",
    "set-user-agent",
    USER_AGENT_REQUEST_TYPE,
  ) as WebviewUserAgentRequest;
  if (!request?.id?.trim()) {
    throw new Error("WebView user-agent controller id must not be empty");
  }
  if (typeof request.userAgent !== "string") {
    throw new Error("WebView user-agent must be a string");
  }
  return request;
}

export function parseRestoreStatePayload(payload: BridgeTypedValue): WebviewRestoreStatePayload {
  const request = expectBridgeRequestType(
    payload,
    "ohos.webview",
    "restore-state",
    RESTORE_STATE_REQUEST_TYPE,
  ) as WebviewRestoreStatePayload;
  if (!request?.id?.trim() || !(request.state instanceof Uint8Array)) {
    throw new Error("WebView restore-state requires id and Uint8Array state");
  }
  return request;
}

export function parseAudioMutedPayload(payload: BridgeTypedValue): WebviewAudioMutedPayload {
  const request = expectBridgeRequestType(
    payload,
    "ohos.webview",
    "set-audio-muted",
    AUDIO_MUTED_REQUEST_TYPE,
  ) as WebviewAudioMutedPayload;
  if (!request?.id?.trim() || typeof request.muted !== "boolean") {
    throw new Error("WebView set-audio-muted requires id and boolean muted");
  }
  return request;
}

export function parseViewportRequest(payload: BridgeTypedValue): WebviewViewportRequest {
  const request = expectBridgeRequestType(
    payload,
    "ohos.webview",
    "set-viewport",
    VIEWPORT_REQUEST_TYPE,
  ) as WebviewViewportRequest;
  if (
    typeof request.id !== "string" ||
    request.id.trim().length === 0 ||
    !validWebviewRegion(request.frame) ||
    request.frame.width === 0 ||
    request.frame.height === 0 ||
    !validWebviewRegion(request.clip) ||
    !Array.isArray(request.inputRegions) ||
    request.inputRegions.length > 256 ||
    !request.inputRegions.every((r: WebviewRegion): boolean => validWebviewRegion(r))
  ) {
    throw new Error("Invalid WebView viewport");
  }
  return request;
}

export function ensureCreatePayload(payload: WebviewCreatePayload): WebviewCreatePayload {
  validateDocumentOptions(payload.javascriptEnabled, payload.initializationScripts);
  if (!payload?.id?.trim()) {
    throw new Error("WebView id must not be empty");
  }
  if (!!payload.url === !!payload.html) {
    throw new Error("WebView requires exactly one source: url or html");
  }
  if (payload.headers !== undefined && payload.headers !== null) {
    for (const key of Object.keys(payload.headers)) {
      const value = payload.headers[key];
      if (!key.trim() || typeof value !== "string") {
        throw new Error("WebView headers must contain non-empty string names and string values");
      }
    }
  }
  if (
    payload.transparent !== undefined &&
    payload.transparent !== null &&
    typeof payload.transparent !== "boolean"
  ) {
    throw new Error("WebView transparent must be a boolean");
  }
  if (
    payload.nativeKeyboard !== undefined &&
    payload.nativeKeyboard !== null &&
    typeof payload.nativeKeyboard !== "boolean"
  ) {
    throw new Error("WebView nativeKeyboard must be a boolean");
  }
  if (
    payload.parentHandle !== undefined &&
    payload.parentHandle !== null &&
    (typeof payload.parentHandle !== "number" ||
      !Number.isInteger(payload.parentHandle) ||
      payload.parentHandle <= 0)
  ) {
    throw new Error("WebView parentHandle must be a positive integer ohos.node handle");
  }
  normalizeEventOptions(payload.eventOptions);
  return payload;
}

function optionalEventFlag(value: boolean | null | undefined, description: string): boolean {
  if (value === undefined || value === null) return false;
  if (typeof value !== "boolean") throw new Error(description + " must be a boolean");
  return value;
}

export function normalizeEventOptions(
  options: WebviewEventOptions | null | undefined,
): WebviewEventOptions {
  return {
    navigationIntercept: optionalEventFlag(
      options?.navigationIntercept,
      "WebView eventOptions.navigationIntercept",
    ),
    downloadStart: optionalEventFlag(options?.downloadStart, "WebView eventOptions.downloadStart"),
    downloadEnd: optionalEventFlag(options?.downloadEnd, "WebView eventOptions.downloadEnd"),
    titleChange: optionalEventFlag(options?.titleChange, "WebView eventOptions.titleChange"),
    scaleChange: optionalEventFlag(options?.scaleChange, "WebView eventOptions.scaleChange"),
    dragDrop: optionalEventFlag(options?.dragDrop, "WebView eventOptions.dragDrop"),
    newWindow: optionalEventFlag(options?.newWindow, "WebView eventOptions.newWindow"),
    pageBegin: optionalEventFlag(options?.pageBegin, "WebView eventOptions.pageBegin"),
    pageEnd: optionalEventFlag(options?.pageEnd, "WebView eventOptions.pageEnd"),
    loadError: optionalEventFlag(options?.loadError, "WebView eventOptions.loadError"),
    keyEvent: optionalEventFlag(options?.keyEvent, "WebView eventOptions.keyEvent"),
    audioState: optionalEventFlag(options?.audioState, "WebView eventOptions.audioState"),
    windowExit: optionalEventFlag(options?.windowExit, "WebView eventOptions.windowExit"),
    renderExited: optionalEventFlag(options?.renderExited, "WebView eventOptions.renderExited"),
    permissionRequest: optionalEventFlag(
      options?.permissionRequest,
      "WebView eventOptions.permissionRequest",
    ),
    httpAuthRequest: optionalEventFlag(
      options?.httpAuthRequest,
      "WebView eventOptions.httpAuthRequest",
    ),
    sslError: optionalEventFlag(options?.sslError, "WebView eventOptions.sslError"),
    fullScreenChange: optionalEventFlag(
      options?.fullScreenChange,
      "WebView eventOptions.fullScreenChange",
    ),
  };
}

function styleLength(
  value: number | string | null | undefined,
  description: string,
): number | string | null {
  if (value === undefined || value === null) return null;
  if (typeof value !== "number" && typeof value !== "string") {
    throw new Error(description + " must be a number or an ArkUI length string");
  }
  if (typeof value === "number" && !Number.isFinite(value)) {
    throw new Error(description + " must be finite");
  }
  return value;
}

export function normalizeStyle(
  style: WebviewStyle | null | undefined,
  transparent: boolean | null | undefined,
): WebviewStyle {
  const normalized: WebviewStyle = {};
  if (style === undefined || style === null) {
    if (transparent === true) normalized.backgroundColor = "#00000000";
    return normalized;
  }
  if (style.x !== undefined && style.x !== null) normalized.x = style.x;
  if (style.y !== undefined && style.y !== null) normalized.y = style.y;
  const width = styleLength(style.width, "WebView style.width");
  if (width !== null) normalized.width = width;
  const height = styleLength(style.height, "WebView style.height");
  if (height !== null) normalized.height = height;
  if (style.visible !== undefined && style.visible !== null) normalized.visible = style.visible;
  if (style.backgroundColor !== undefined && style.backgroundColor !== null) {
    normalized.backgroundColor = style.backgroundColor;
  }
  if (style.blurRadius !== undefined && style.blurRadius !== null) {
    normalized.blurRadius = style.blurRadius;
  }
  if (transparent === true && !normalized.backgroundColor) {
    normalized.backgroundColor = "#00000000";
  }
  return normalized;
}

export function headersOf(headers?: Record<string, string> | null): WebHeader[] {
  const result: WebHeader[] = [];
  if (headers === undefined || headers === null) return result;
  for (const key of Object.keys(headers)) {
    const value = headers[key];
    if (!key.trim() || typeof value !== "string") {
      throw new Error("WebView headers must contain non-empty string names and string values");
    }
    result.push({ headerKey: key, headerValue: value });
  }
  return result;
}
