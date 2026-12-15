import webview from "@ohos.web.webview";

export const ASYNC_SCRIPT_RESPONSE_TYPE = "ohos.webview.AsyncScriptResponse";
export const ASYNC_EVAL_PROXY_NAME = "__abilityAsyncEval";

const DEFAULT_EVAL_TIMEOUT_MS = 55_000;
const MIN_EVAL_TIMEOUT_MS = 100;
const MAX_EVAL_TIMEOUT_MS = 300_000;

export class WebviewAsyncScriptResponse {
  readonly ok: boolean;
  readonly value?: string;
  readonly error?: string;
  readonly isSyntaxError: boolean;

  constructor(
    ok: boolean,
    value: string | undefined,
    error: string | undefined,
    isSyntaxError: boolean,
  ) {
    this.ok = ok;
    if (value !== undefined) {
      this.value = value;
    }
    if (error !== undefined) {
      this.error = error;
    }
    this.isSyntaxError = isSyntaxError;
  }
}

interface PendingAsyncEval {
  settle: (response: WebviewAsyncScriptResponse) => void;
}

class AsyncEvalJsProxy {
  private readonly onComplete: (
    token: string,
    ok: boolean,
    hasValue: boolean,
    payload: string,
  ) => void;

  constructor(
    onComplete: (token: string, ok: boolean, hasValue: boolean, payload: string) => void,
  ) {
    this.onComplete = onComplete;
  }

  complete(token: string, ok: boolean, hasValue: boolean, payload: string): void {
    this.onComplete(
      typeof token === "string" ? token : "",
      Boolean(ok),
      Boolean(hasValue),
      typeof payload === "string" ? payload : "",
    );
  }
}

function unwrapQuotedLiteral(raw: string): string {
  if (raw.length >= 2 && raw.startsWith('"') && raw.endsWith('"')) {
    return raw.slice(1, -1);
  }
  return raw;
}

function clampTimeoutMs(timeoutMs?: number | null): number {
  if (typeof timeoutMs !== "number" || !Number.isFinite(timeoutMs) || timeoutMs <= 0) {
    return DEFAULT_EVAL_TIMEOUT_MS;
  }
  return Math.min(Math.max(Math.round(timeoutMs), MIN_EVAL_TIMEOUT_MS), MAX_EVAL_TIMEOUT_MS);
}

/**
 * Event-driven async JavaScript evaluator backed by an ArkWeb JS proxy.
 *
 * Registers `__abilityAsyncEval` on controller attachment so async script
 * promises resolve immediately via a native callback without polling timers.
 */
export class WebviewAsyncEvaluator {
  private readonly pending: Map<string, PendingAsyncEval> = new Map();
  private readonly proxy: AsyncEvalJsProxy;
  private proxyRegistered = false;
  private nextToken = 1;

  constructor() {
    this.proxy = new AsyncEvalJsProxy(
      (token: string, ok: boolean, hasValue: boolean, payload: string): void => {
        const entry = this.pending.get(token);
        if (!entry) {
          return;
        }
        entry.settle(
          ok
            ? new WebviewAsyncScriptResponse(true, hasValue ? payload : undefined, undefined, false)
            : new WebviewAsyncScriptResponse(false, undefined, payload, false),
        );
      },
    );
  }

  attach(controller: webview.WebviewController): void {
    if (this.proxyRegistered) {
      return;
    }
    controller.registerJavaScriptProxy(this.proxy, ASYNC_EVAL_PROXY_NAME, ["complete"]);
    this.proxyRegistered = true;
  }

  detach(controller: webview.WebviewController): void {
    this.cancelAll("async script cancelled");
    if (this.proxyRegistered) {
      this.proxyRegistered = false;
      try {
        controller.deleteJavaScriptRegister(ASYNC_EVAL_PROXY_NAME);
      } catch {}
    }
  }

  onNavigationStart(): void {
    this.cancelAll("async script state cleared during navigation");
  }

  private cancelAll(reason: string): void {
    const entries = Array.from(this.pending.values());
    this.pending.clear();
    for (const entry of entries) {
      entry.settle(new WebviewAsyncScriptResponse(false, undefined, reason, false));
    }
  }

  async evaluate(
    controller: webview.WebviewController,
    script: string,
    isActive: () => boolean,
    onCancel: (listener: () => void) => () => void,
    timeoutMs?: number | null,
  ): Promise<WebviewAsyncScriptResponse> {
    if (!isActive()) {
      return new WebviewAsyncScriptResponse(false, undefined, "async script cancelled", false);
    }
    const token = `aeval_${this.nextToken++}`;
    const effectiveTimeout = clampTimeoutMs(timeoutMs);

    let settled = false;
    let timer: number | undefined;
    let unsubscribeCancel: () => void = (): void => {};
    let resolvePromise: (response: WebviewAsyncScriptResponse) => void = (): void => {};

    const resultPromise = new Promise<WebviewAsyncScriptResponse>((resolve) => {
      resolvePromise = resolve;
    });

    const settle = (response: WebviewAsyncScriptResponse): void => {
      if (settled) {
        return;
      }
      settled = true;
      this.pending.delete(token);
      if (timer !== undefined) {
        clearTimeout(timer);
        timer = undefined;
      }
      unsubscribeCancel();
      resolvePromise(response);
    };

    this.pending.set(token, { settle });
    timer = setTimeout((): void => {
      settle(new WebviewAsyncScriptResponse(false, undefined, "async script timed out", false));
    }, effectiveTimeout);
    unsubscribeCancel = onCancel((): void => {
      settle(new WebviewAsyncScriptResponse(false, undefined, "async script cancelled", false));
    });
    if (settled) {
      return await resultPromise;
    }

    const starter =
      `(function(){` +
      `var p=globalThis.${ASYNC_EVAL_PROXY_NAME};` +
      `if(!p||typeof p.complete!=="function"){return "no-proxy";}` +
      `Promise.resolve().then(async function(){\n${script}\n}).then(` +
      `function(v){var h=v!==undefined;p.complete("${token}",true,h,h?String(v):"");},` +
      `function(e){var r=e&&e.stack?String(e.stack):String(e);p.complete("${token}",false,false,r);});` +
      `return "started";})();`;

    const settledMarker = "__aeval_settled__";
    const settledRace = resultPromise.then((): string => settledMarker);

    let mode = "";
    let startError = "";
    let rawStarted = "";
    try {
      const starterPromise = controller.runJavaScript(starter);
      starterPromise.catch((): void => {});
      rawStarted = await Promise.race([starterPromise, settledRace]);
      if (rawStarted !== settledMarker) {
        mode = unwrapQuotedLiteral(rawStarted);
      }
    } catch (error) {
      startError = String(error);
    }

    if (settled || rawStarted === settledMarker) {
      return await resultPromise;
    }
    if (!isActive()) {
      settle(new WebviewAsyncScriptResponse(false, undefined, "async script cancelled", false));
      return await resultPromise;
    }

    if (mode === "no-proxy") {
      settle(
        new WebviewAsyncScriptResponse(
          false,
          undefined,
          "WebView async eval proxy is unavailable on the current document",
          false,
        ),
      );
      return await resultPromise;
    }

    if (mode !== "started") {
      if (settled) {
        return await resultPromise;
      }
      if (!isActive()) {
        settle(new WebviewAsyncScriptResponse(false, undefined, "async script cancelled", false));
        return await resultPromise;
      }
      let sanityOk = false;
      let probeRaw = "";
      try {
        const probePromise = controller.runJavaScript('"ok"');
        probePromise.catch((): void => {});
        probeRaw = await Promise.race([probePromise, settledRace]);
        if (settled || probeRaw === settledMarker) {
          return await resultPromise;
        }
        sanityOk = unwrapQuotedLiteral(probeRaw) === "ok";
      } catch {
        if (settled) {
          return await resultPromise;
        }
      }
      if (settled) {
        return await resultPromise;
      }
      if (!isActive()) {
        settle(new WebviewAsyncScriptResponse(false, undefined, "async script cancelled", false));
        return await resultPromise;
      }
      if (sanityOk) {
        settle(
          new WebviewAsyncScriptResponse(
            false,
            undefined,
            `SyntaxError: ${startError || "failed to compile async script"}`,
            true,
          ),
        );
        return await resultPromise;
      }
      settle(new WebviewAsyncScriptResponse(false, undefined, "start failed", false));
      throw new Error(
        `Unable to start async WebView script: ${startError || `rawStarted=${rawStarted} probe=${probeRaw}`}`,
      );
    }

    return await resultPromise;
  }
}
