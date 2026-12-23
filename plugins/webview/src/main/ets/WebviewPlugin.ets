import webview from "@ohos.web.webview";
import { deviceInfo } from "@kit.BasicServicesKit";
import {
  AsyncPluginBase,
  BridgeAcknowledgement,
  BridgeCallContext,
  BridgeContextRequirement,
  BridgeLifecycleEvent,
  BridgePluginHookContext,
  BridgeTypedValue,
  expectBridgeRequestType,
} from "@ohos-rs/ability";
import { NativeWebviewSettings, parseNativeSettings } from "./NativeEmbedding";
import { ASYNC_SCRIPT_RESPONSE_TYPE } from "./WebviewAsyncEval";
import {
  ACKNOWLEDGEMENT_TYPE,
  BOOLEAN_RESPONSE_TYPE,
  CAPTURE_RESPONSE_TYPE,
  COOKIES_RESPONSE_TYPE,
  CREATE_REQUEST_TYPE,
  CREATE_RESPONSE_TYPE,
  DEFAULT_STORE_REQUEST_TYPE,
  ensureCreatePayload,
  NATIVE_CREATE_REQUEST_TYPE,
  NativeCreatePayload,
  parseAudioMutedPayload,
  parseControllerPayload,
  parseCreatePayload,
  parseDocumentOptions,
  parsePrintRequest,
  parseRestoreStatePayload,
  parseScriptPayload,
  parseSetBoundsPayload,
  parseUserAgentRequest,
  parseViewportRequest,
  PICK_COLOR_RESPONSE_TYPE,
  PRINT_RESPONSE_TYPE,
  requireControllerString,
  SCRIPT_RESPONSE_TYPE,
  STATE_RESPONSE_TYPE,
  STRING_RESPONSE_TYPE,
  WebviewAcceptedResponse,
  WebviewBooleanResponse,
  WebviewCreatedResponse,
  WebviewDefaultStorePayload,
  WebviewPrintResponse,
  WebviewScriptResponse,
  WebviewStringResponse,
} from "./WebviewContracts";
import { ensureWebEngineInitialized } from "./WebviewEngine";
import {
  parseResolveDownloadPayload,
  parseResolveHttpAuthPayload,
  parseResolvePermissionPayload,
  parseResolveSslErrorPayload,
} from "./WebviewPendingHandlers";
import { parsePointerEvents } from "./WebviewPointerEvents";
import { WebviewSurface } from "./WebviewSurface";

export class WebviewPlugin extends AsyncPluginBase {
  readonly id = "ohos.webview";
  readonly requires: BridgeContextRequirement[] = ["ui-context"];
  private surface?: WebviewSurface;

  override onInstall(_context: BridgePluginHookContext): void {
    this.surface = new WebviewSurface(this.getContext());
  }

  override async onLifecycle(
    event: BridgeLifecycleEvent,
    context: BridgePluginHookContext,
  ): Promise<void> {
    if (event.kind === "ui-context-destroy") {
      // Primary component loss (main Ability handoff or final teardown): release only the
      // entries hosted by the primary component root. Independent UIAbility window entries
      // mount into their own component roots and stay alive while the bridge session survives
      // (design D11 ohos.webview). Keep the surface so post-handoff calls and new sub-window
      // webviews reuse it; final teardown disposes the rest via onDispose.
      const surface = this.surface;
      if (surface !== undefined) {
        await surface.disposePrimaryEntries(context);
      }
      return;
    }
    if (event.kind === "ui-context-ready" && this.surface === undefined) {
      this.surface = new WebviewSurface(this.getContext());
    }
  }

  async invokeAsync(
    action: string,
    payload: BridgeTypedValue,
    context: BridgeCallContext,
  ): Promise<BridgeTypedValue> {
    if (!context.isActive()) {
      throw new Error("Bridge session is no longer active");
    }
    const surface = this.requireSurface();

    if (action === "set-pointer-events") {
      const request = parsePointerEvents(payload);
      await surface.setPointerEvents(request.id, request.enabled, context);
      return { typeName: ACKNOWLEDGEMENT_TYPE, value: new BridgeAcknowledgement(true) };
    }
    if (action === "ensure-web-engine") {
      expectBridgeRequestType(payload, "ohos.webview", action, DEFAULT_STORE_REQUEST_TYPE);
      ensureWebEngineInitialized(context);
      return { typeName: ACKNOWLEDGEMENT_TYPE, value: new WebviewAcceptedResponse(true) };
    }
    if (
      action === "default-cookies" ||
      action === "default-clear-resource-cache" ||
      action === "default-clear-web-storage" ||
      action === "default-clear-http-auth"
    ) {
      return await this.handleDefaultStoreAction(action, payload, context, surface);
    }
    if (action === "create-native") {
      const native = expectBridgeRequestType(
        payload,
        "ohos.webview",
        action,
        NATIVE_CREATE_REQUEST_TYPE,
      ) as NativeCreatePayload;
      if (
        !Number.isInteger(native.targetId) ||
        native.targetId <= 0 ||
        native.targetId > 0xffffffff
      ) {
        throw new Error("Invalid native WebView target");
      }
      const create = ensureCreatePayload(
        parseCreatePayload({ typeName: CREATE_REQUEST_TYPE, value: native.webview }),
      );
      if (create.parentHandle != null || create.windowId != null) {
        throw new Error("Native WebView cannot override ArkTS parent/window");
      }
      const settings = parseNativeSettings(native.settings);
      if (settings.id !== create.id) {
        throw new Error("Native settings controller ID mismatch");
      }
      await surface.create(create, context, native.targetId, settings);
      if (!context.isActive()) {
        throw new Error("Session closed while creating native WebView");
      }
      return { typeName: CREATE_RESPONSE_TYPE, value: new WebviewCreatedResponse(create.id) };
    }
    if (action === "update-document-options") {
      await surface.updateDocumentOptions(parseDocumentOptions(payload), context);
      return { typeName: ACKNOWLEDGEMENT_TYPE, value: new WebviewAcceptedResponse(true) };
    }
    if (action === "configure-native") {
      const settings = expectBridgeRequestType(
        payload,
        "ohos.webview",
        action,
        "ohos.webview.NativeSettings",
      ) as NativeWebviewSettings;
      await surface.configureNative(parseNativeSettings(settings), context);
      return { typeName: ACKNOWLEDGEMENT_TYPE, value: new WebviewAcceptedResponse(true) };
    }
    if (action === "create") {
      const createPayload = ensureCreatePayload(parseCreatePayload(payload));
      await surface.create(
        createPayload,
        context,
        null,
        null,
        createPayload.nativeKeyboard === true,
      );
      if (!context.isActive()) {
        throw new Error(
          "Bridge session is no longer active after WebView controller initialization",
        );
      }
      return {
        typeName: CREATE_RESPONSE_TYPE,
        value: new WebviewCreatedResponse(createPayload.id),
      };
    }
    if (action === "evaluate-script") {
      const req = parseScriptPayload(payload, action);
      return {
        typeName: SCRIPT_RESPONSE_TYPE,
        value: new WebviewScriptResponse(await surface.evaluateScript(req.id, req.script, context)),
      };
    }
    if (action === "evaluate-async-script") {
      const req = parseScriptPayload(payload, action);
      return {
        typeName: ASYNC_SCRIPT_RESPONSE_TYPE,
        value: await surface.evaluateAsyncScript(req.id, req.script, context, req.timeoutMs),
      };
    }
    if (action === "restore-state") {
      const req = parseRestoreStatePayload(payload);
      return {
        typeName: BOOLEAN_RESPONSE_TYPE,
        value: new WebviewBooleanResponse(await surface.restoreState(req.id, req.state, context)),
      };
    }
    if (action === "set-audio-muted") {
      const req = parseAudioMutedPayload(payload);
      await surface.setAudioMuted(req.id, req.muted, context);
      return { typeName: ACKNOWLEDGEMENT_TYPE, value: new WebviewAcceptedResponse(true) };
    }
    if (action === "resolve-download") {
      return {
        typeName: ACKNOWLEDGEMENT_TYPE,
        value: new WebviewAcceptedResponse(
          surface.resolveDownload(parseResolveDownloadPayload(payload)),
        ),
      };
    }
    if (action === "resolve-permission-request") {
      return {
        typeName: ACKNOWLEDGEMENT_TYPE,
        value: new WebviewAcceptedResponse(
          surface.resolvePermissionRequest(parseResolvePermissionPayload(payload)),
        ),
      };
    }
    if (action === "resolve-http-auth") {
      return {
        typeName: ACKNOWLEDGEMENT_TYPE,
        value: new WebviewAcceptedResponse(
          surface.resolveHttpAuth(parseResolveHttpAuthPayload(payload)),
        ),
      };
    }
    if (action === "resolve-ssl-error") {
      return {
        typeName: ACKNOWLEDGEMENT_TYPE,
        value: new WebviewAcceptedResponse(
          surface.resolveSslError(parseResolveSslErrorPayload(payload)),
        ),
      };
    }
    if (action === "create-pdf") {
      const req = parsePrintRequest(payload, action);
      const ok = await surface.createPdf(req.id, req.path, req.pdfConfig ?? null, context);
      return { typeName: PRINT_RESPONSE_TYPE, value: new WebviewPrintResponse(ok) };
    }
    if (action === "print") {
      const req = parsePrintRequest(payload, action);
      return {
        typeName: ACKNOWLEDGEMENT_TYPE,
        value: new WebviewAcceptedResponse(await surface.printPdf(req.id, req.path, context)),
      };
    }
    if (action === "set-user-agent") {
      const req = parseUserAgentRequest(payload);
      await surface.setUserAgent(req.id, req.userAgent, context);
      return { typeName: ACKNOWLEDGEMENT_TYPE, value: new WebviewAcceptedResponse(true) };
    }
    if (action === "set-viewport") {
      return {
        typeName: ACKNOWLEDGEMENT_TYPE,
        value: new WebviewAcceptedResponse(surface.setViewport(parseViewportRequest(payload))),
      };
    }
    if (action === "set-bounds") {
      return {
        typeName: ACKNOWLEDGEMENT_TYPE,
        value: new WebviewAcceptedResponse(surface.setBounds(parseSetBoundsPayload(payload))),
      };
    }
    return await this.handleControllerAction(action, payload, context, surface);
  }

  private async handleDefaultStoreAction(
    action: string,
    payload: BridgeTypedValue,
    context: BridgeCallContext,
    surface: WebviewSurface,
  ): Promise<BridgeTypedValue> {
    const storePayload = expectBridgeRequestType(
      payload,
      "ohos.webview",
      action,
      DEFAULT_STORE_REQUEST_TYPE,
    ) as WebviewDefaultStorePayload;
    if (
      storePayload.incognito !== undefined &&
      storePayload.incognito !== null &&
      typeof storePayload.incognito !== "boolean"
    ) {
      throw new Error("incognito must be a boolean when present");
    }
    const incognito = storePayload.incognito === true;
    ensureWebEngineInitialized(context);
    if (action === "default-cookies") {
      return {
        typeName: COOKIES_RESPONSE_TYPE,
        value: await surface.cookiesDetails("", context, incognito),
      };
    }
    if (action === "default-clear-resource-cache") {
      if (incognito)
        throw new Error("Incognito resource cache deletion is not supported separately");
      if (deviceInfo.sdkApiVersion < 18)
        throw new Error("Default resource cache deletion requires API 18");
      webview.WebviewController.removeAllCache(true);
    } else if (action === "default-clear-web-storage") {
      webview.WebStorage.deleteAllData(incognito);
    } else {
      if (incognito) throw new Error("Incognito HTTP auth deletion is not supported separately");
      webview.WebDataBase.deleteHttpAuthCredentials();
    }
    if (!context.isActive()) {
      throw new Error("Default store operation was cancelled");
    }
    return { typeName: ACKNOWLEDGEMENT_TYPE, value: new WebviewAcceptedResponse(true) };
  }

  private async handleControllerAction(
    action: string,
    payload: BridgeTypedValue,
    context: BridgeCallContext,
    surface: WebviewSurface,
  ): Promise<BridgeTypedValue> {
    const req = parseControllerPayload(payload, action);
    if (!req?.id?.trim()) {
      throw new Error("WebView controller id must not be empty");
    }
    let accepted = false;
    if (action === "get-url") {
      return {
        typeName: STRING_RESPONSE_TYPE,
        value: new WebviewStringResponse(await surface.getUrl(req.id, context)),
      };
    } else if (action === "capture-webview") {
      return {
        typeName: CAPTURE_RESPONSE_TYPE,
        value: await surface.captureWebview(req.id, context),
      };
    } else if (action === "pick-color") {
      if (
        typeof req.x !== "number" ||
        typeof req.y !== "number" ||
        !Number.isInteger(req.x) ||
        !Number.isInteger(req.y)
      ) {
        throw new Error("pick-color requires x and y as integers");
      }
      return {
        typeName: PICK_COLOR_RESPONSE_TYPE,
        value: await surface.pickColor(req.id, req.x, req.y, context),
      };
    } else if (action === "load-url") {
      await surface.loadUrl(
        req.id,
        requireControllerString(req.url, "load-url.url"),
        req.headers,
        context,
      );
      accepted = true;
    } else if (action === "load-html") {
      await surface.loadHtml(req.id, requireControllerString(req.html, "load-html.html"), context);
      accepted = true;
    } else if (action === "set-zoom") {
      if (typeof req.zoom !== "number" || !Number.isFinite(req.zoom)) {
        throw new Error("set-zoom.zoom must be a finite number");
      }
      await surface.setZoom(req.id, req.zoom, context);
      accepted = true;
    } else if (action === "go-back" || action === "go-forward" || action === "stop-loading") {
      await surface.navigateNative(req.id, action, context);
      accepted = true;
    } else if (action === "can-go-back") {
      return {
        typeName: BOOLEAN_RESPONSE_TYPE,
        value: new WebviewBooleanResponse(await surface.canGoBack(req.id, context)),
      };
    } else if (action === "can-go-forward") {
      return {
        typeName: BOOLEAN_RESPONSE_TYPE,
        value: new WebviewBooleanResponse(await surface.canGoForward(req.id, context)),
      };
    } else if (action === "reload") {
      await surface.reload(req.id, context);
      accepted = true;
    } else if (action === "reload-ignore-cache") {
      await surface.reloadIgnoreCache(req.id, context);
      accepted = true;
    } else if (action === "serialize-state") {
      return {
        typeName: STATE_RESPONSE_TYPE,
        value: await surface.serializeState(req.id, context),
      };
    } else if (action === "focus") {
      await surface.focus(req.id, context);
      accepted = true;
    } else if (action === "cookies-details") {
      return {
        typeName: COOKIES_RESPONSE_TYPE,
        value: await surface.cookiesDetails(req.id, context),
      };
    } else if (action === "clear-all-browsing-data") {
      await surface.clearAllBrowsingData(req.id, context);
      accepted = true;
    } else if (action === "set-visible") {
      if (typeof req.visible !== "boolean")
        throw new Error("set-visible.visible must be a boolean");
      accepted = surface.setVisible(req.id, req.visible);
    } else if (action === "set-background-color") {
      if (!req.color) throw new Error("set-background-color.color must not be empty");
      accepted = surface.setBackgroundColor(req.id, req.color);
    } else if (action === "set-web-debugging-access") {
      if (typeof req.visible !== "boolean") {
        throw new Error("set-web-debugging-access.visible must be a boolean");
      }
      accepted = surface.setWebDebuggingAccess(req.visible);
    } else if (action === "remove") {
      accepted = await surface.remove(req.id, context);
    } else {
      throw new Error(`Unsupported ohos.webview action '${action}'`);
    }
    return { typeName: ACKNOWLEDGEMENT_TYPE, value: new WebviewAcceptedResponse(accepted) };
  }

  override onClosing(context: BridgePluginHookContext): void {
    this.surface?.retireNative(context);
  }

  override async onDispose(context: BridgePluginHookContext): Promise<void> {
    const surface = this.surface;
    this.surface = undefined;
    await surface?.dispose(true, context);
  }

  private requireSurface(): WebviewSurface {
    const surface = this.surface;
    if (surface === undefined) {
      throw new Error(
        "WebView surface is not installed; the ohos.webview plugin requires ui-context readiness",
      );
    }
    return surface;
  }
}
