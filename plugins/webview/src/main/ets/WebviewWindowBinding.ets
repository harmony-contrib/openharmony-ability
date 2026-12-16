import { window } from "@kit.ArkUI";
import webview from "@ohos.web.webview";
import { pasteboard } from "@kit.BasicServicesKit";
import { KeyCode } from "@kit.InputKit";
import { hilog } from "@kit.PerformanceAnalysisKit";
import {
  BridgePluginContext,
  DOMAIN,
  getWindowEditTarget,
  MAIN_WINDOW_ID,
  registerWindowEditTarget,
  registerWindowKeyPreImeInterceptor,
  type WindowEditTarget,
} from "@ohos-rs/ability";
import { escapeJsString, KeySynthesisSession, unescapeJsString } from "./WebviewKeySynthesis";

interface FocusedWebviewEntry {
  controller: webview.WebviewController;
  usesKeySynthesis: boolean;
}

export interface WebviewShortcutPolicy {
  clipboard: boolean;
  zoomHotkeys: boolean;
  zoomHotkeysExplicit?: boolean;
}

export function resolveShortcutPolicy(
  clipboard?: boolean | null,
  zoomHotkeys?: boolean | null,
): WebviewShortcutPolicy {
  return {
    clipboard: clipboard ?? true,
    zoomHotkeys: zoomHotkeys ?? true,
    zoomHotkeysExplicit: zoomHotkeys === true,
  };
}

const CTRL_CLIPBOARD_KEYCODES: Set<number> = new Set([
  KeyCode.KEYCODE_C,
  KeyCode.KEYCODE_X,
  KeyCode.KEYCODE_V,
  KeyCode.KEYCODE_A,
  KeyCode.KEYCODE_Z,
  KeyCode.KEYCODE_Y,
]);

const CTRL_ZOOM_KEYCODES: Set<number> = new Set([
  KeyCode.KEYCODE_EQUALS,
  KeyCode.KEYCODE_MINUS,
  KeyCode.KEYCODE_0,
  KeyCode.KEYCODE_NUMPAD_ADD,
  KeyCode.KEYCODE_NUMPAD_SUBTRACT,
  KeyCode.KEYCODE_NUMPAD_0,
]);

function isCtrlPressed(event: KeyEvent): boolean {
  try {
    return event.getModifierKeyState?.(["Ctrl"]) === true;
  } catch {
    return false;
  }
}

/**
 * Per-window WebView integration binding: registers a UI-agnostic `WindowEditTarget` (for
 * Menu/Tray predefined clipboard & edit commands and clipboard/zoom policy) plus a priority-50
 * `onKeyPreIme` interceptor (for main-window Rust key forwarding + focus-scoped DOM key synthesis
 * + fallback clipboard/zoom blocking when `MenuPlugin` is not installed).
 */
export class WebviewWindowBinding implements WindowEditTarget {
  readonly windowId: number;
  readonly hostWindow: window.Window;
  private controller: webview.WebviewController | undefined = undefined;
  private focusedEntry: FocusedWebviewEntry | undefined = undefined;
  private readonly entryPolicies: Map<webview.WebviewController, WebviewShortcutPolicy> = new Map();
  private readonly keySynthesis: KeySynthesisSession = new KeySynthesisSession();
  private clipboard: boolean = true;
  private zoomHotkeys: boolean = true;
  private zoomHotkeysExplicit: boolean = false;
  private disposed: boolean = false;
  private releaseEditTarget: () => void = (): void => {};
  private releaseKeyInterceptor: () => void;

  /**
   * Key-up events for keys held when this window loses focus are delivered to
   * the newly focused window, so the synthesizer's held-key and modifier
   * state would otherwise stay stuck: a plain `=` would synthesize with a
   * stale ctrlKey and the page's zoom polyfill would treat it as Ctrl+=.
   * Reset on WINDOW_INACTIVE; WINDOW_ACTIVE repeats the reset as a harmless
   * fallback (leaving the app and returning delivers the presses outside the
   * app, and an outage in the INACTIVE delivery — e.g. during startup —
   * would otherwise leave the state stuck for good). Keys pressed after the
   * reset send fresh key-down events and are tracked normally; a modifier
   * still physically held across the focus change stays untracked until it
   * is pressed again — the accepted tradeoff, since no key-up reaches us and
   * the synthesizer deliberately does not poll the modifier state.
   */
  private readonly onHostWindowEvent = (eventType: window.WindowEventType): void => {
    if (
      eventType === window.WindowEventType.WINDOW_INACTIVE ||
      eventType === window.WindowEventType.WINDOW_ACTIVE
    ) {
      this.keySynthesis.resetHeldKeys();
    }
  };

  constructor(
    windowId: number,
    hostWindow: window.Window,
    pluginContext: BridgePluginContext,
    clipboard?: boolean | null,
    zoomHotkeys?: boolean | null,
  ) {
    this.windowId = windowId;
    this.hostWindow = hostWindow;
    this.applyPolicy(resolveShortcutPolicy(clipboard, zoomHotkeys));

    this.releaseKeyInterceptor = registerWindowKeyPreImeInterceptor(
      hostWindow,
      50,
      (event: KeyEvent, _wid: number): boolean => {
        if (this.disposed || getWindowEditTarget(this.hostWindow) !== this) {
          return false;
        }
        if (event.type === KeyType.Down && isCtrlPressed(event)) {
          if (!this.clipboard && CTRL_CLIPBOARD_KEYCODES.has(event.keyCode)) {
            return true;
          }
          if (!this.zoomHotkeys && CTRL_ZOOM_KEYCODES.has(event.keyCode)) {
            return true;
          }
        }
        const focused = this.focusedEntry;
        if (focused === undefined) {
          return false;
        }
        if (
          this.windowId === MAIN_WINDOW_ID &&
          (event.type === KeyType.Down || event.type === KeyType.Up)
        ) {
          try {
            pluginContext.forwardKeyEvent(event);
          } catch (error) {
            hilog.warn(
              DOMAIN,
              "WebviewWindowBinding",
              "key event forward failed: %{public}s",
              String(error),
            );
          }
        }
        if (focused.usesKeySynthesis) {
          this.keySynthesis.synthesize(
            event,
            focused.controller,
            (unbound: webview.WebviewController): void => {
              this.onEntryBlur(unbound);
            },
          );
        }
        return false;
      },
    );

    try {
      hostWindow.on("windowEvent", this.onHostWindowEvent);
    } catch (error) {
      hilog.warn(
        DOMAIN,
        "WebviewWindowBinding",
        "windowEvent subscribe failed: %{public}s",
        String(error),
      );
    }
  }

  private applyPolicy(policy: WebviewShortcutPolicy): void {
    this.clipboard = policy.clipboard;
    this.zoomHotkeys = policy.zoomHotkeys;
    this.zoomHotkeysExplicit = policy.zoomHotkeysExplicit === true;
  }

  attachController(
    controller: webview.WebviewController,
    clipboard?: boolean | null,
    zoomHotkeys?: boolean | null,
  ): void {
    if (this.disposed) return;
    const policy = resolveShortcutPolicy(clipboard, zoomHotkeys);
    this.entryPolicies.set(controller, policy);
    if (this.focusedEntry === undefined || this.focusedEntry.controller === controller) {
      this.controller = controller;
      this.applyPolicy(policy);
    }
    if (getWindowEditTarget(this.hostWindow) === undefined) {
      this.releaseEditTarget = registerWindowEditTarget(this.hostWindow, this);
    }
  }

  getController(): webview.WebviewController | undefined {
    return this.controller;
  }

  onEntryFocus(
    controller: webview.WebviewController,
    usesKeySynthesis: boolean,
    clipboard?: boolean | null,
    zoomHotkeys?: boolean | null,
  ): void {
    if (this.disposed) return;
    if (this.focusedEntry?.controller !== controller) {
      this.keySynthesis.reset();
    }
    this.controller = controller;
    this.focusedEntry = { controller, usesKeySynthesis };
    const policy = resolveShortcutPolicy(clipboard, zoomHotkeys);
    this.entryPolicies.set(controller, policy);
    this.applyPolicy(policy);
    this.releaseEditTarget = registerWindowEditTarget(this.hostWindow, this);
  }

  onEntryBlur(controller: webview.WebviewController): void {
    if (this.disposed) return;
    if (this.focusedEntry?.controller === controller) {
      this.focusedEntry = undefined;
      this.keySynthesis.reset();
    }
  }

  onEntryRemoved(
    controller: webview.WebviewController,
    fallbackController?: webview.WebviewController,
    clipboard?: boolean | null,
    zoomHotkeys?: boolean | null,
  ): void {
    if (this.disposed) return;
    this.entryPolicies.delete(controller);
    if (this.focusedEntry?.controller === controller) {
      this.focusedEntry = undefined;
      this.keySynthesis.reset();
    }
    if (this.controller === controller) {
      this.controller = fallbackController;
      if (fallbackController !== undefined) {
        this.applyPolicy(
          this.entryPolicies.get(fallbackController) ??
            resolveShortcutPolicy(clipboard, zoomHotkeys),
        );
      } else {
        this.applyPolicy(resolveShortcutPolicy(clipboard, zoomHotkeys));
      }
    }
  }

  isClipboardAllowed(): boolean {
    return this.clipboard;
  }

  isZoomAllowed(): boolean {
    return this.zoomHotkeys;
  }

  isZoomHotkeysExplicit(): boolean {
    return this.zoomHotkeysExplicit;
  }

  private activeEditController(): webview.WebviewController | undefined {
    return this.focusedEntry?.controller ?? this.controller;
  }

  private isCurrentEditTarget(target: webview.WebviewController): boolean {
    return (
      !this.disposed &&
      getWindowEditTarget(this.hostWindow) === this &&
      this.activeEditController() === target
    );
  }

  async copy(): Promise<void> {
    const target = this.activeEditController();
    if (target === undefined || !this.isCurrentEditTarget(target)) {
      return;
    }
    try {
      const raw = await target.runJavaScript("window.getSelection().toString()");
      if (!this.isCurrentEditTarget(target)) {
        return;
      }
      if (raw) {
        const text = unescapeJsString(raw);
        if (text) {
          const pasteData = pasteboard.createData(pasteboard.MIMETYPE_TEXT_PLAIN, text);
          await pasteboard.getSystemPasteboard().setData(pasteData);
        }
      }
    } catch (e) {
      hilog.warn(DOMAIN, "WebviewWindowBinding", "Clipboard copy failed: %{public}s", String(e));
      throw e instanceof Error ? e : new Error(String(e));
    }
  }

  async cut(): Promise<void> {
    const target = this.activeEditController();
    if (target === undefined || !this.isCurrentEditTarget(target)) {
      return;
    }
    try {
      const raw = await target.runJavaScript("window.getSelection().toString()");
      if (!this.isCurrentEditTarget(target)) {
        return;
      }
      if (raw) {
        const text = unescapeJsString(raw);
        if (text) {
          const pasteData = pasteboard.createData(pasteboard.MIMETYPE_TEXT_PLAIN, text);
          await pasteboard.getSystemPasteboard().setData(pasteData);
          if (!this.isCurrentEditTarget(target)) {
            return;
          }
          await target.runJavaScript('document.execCommand("delete")');
        }
      }
    } catch (e) {
      hilog.warn(DOMAIN, "WebviewWindowBinding", "Clipboard cut failed: %{public}s", String(e));
      throw e instanceof Error ? e : new Error(String(e));
    }
  }

  async paste(): Promise<void> {
    const target = this.activeEditController();
    if (target === undefined || !this.isCurrentEditTarget(target)) {
      return;
    }
    try {
      const pasteData = await pasteboard.getSystemPasteboard().getData();
      if (!this.isCurrentEditTarget(target)) {
        return;
      }
      const text = pasteData.getPrimaryText();
      if (text) {
        const safeText = escapeJsString(text);
        await target.runJavaScript(`document.execCommand("insertText", false, ${safeText})`);
      }
    } catch (e) {
      hilog.warn(DOMAIN, "WebviewWindowBinding", "Clipboard paste failed: %{public}s", String(e));
      throw e instanceof Error ? e : new Error(String(e));
    }
  }

  async selectAll(): Promise<void> {
    const target = this.activeEditController();
    if (target === undefined || !this.isCurrentEditTarget(target)) {
      return;
    }
    try {
      await target.runJavaScript('document.execCommand("selectAll")');
    } catch (e) {
      hilog.warn(DOMAIN, "WebviewWindowBinding", "selectAll failed: %{public}s", String(e));
      throw e instanceof Error ? e : new Error(String(e));
    }
  }

  async undo(): Promise<void> {
    const target = this.activeEditController();
    if (target === undefined || !this.isCurrentEditTarget(target)) {
      return;
    }
    try {
      await target.runJavaScript('document.execCommand("undo")');
    } catch (e) {
      hilog.warn(DOMAIN, "WebviewWindowBinding", "undo failed: %{public}s", String(e));
      throw e instanceof Error ? e : new Error(String(e));
    }
  }

  async redo(): Promise<void> {
    const target = this.activeEditController();
    if (target === undefined || !this.isCurrentEditTarget(target)) {
      return;
    }
    try {
      await target.runJavaScript('document.execCommand("redo")');
    } catch (e) {
      hilog.warn(DOMAIN, "WebviewWindowBinding", "redo failed: %{public}s", String(e));
      throw e instanceof Error ? e : new Error(String(e));
    }
  }

  dispose(): void {
    if (this.disposed) {
      return;
    }
    this.disposed = true;
    this.controller = undefined;
    this.focusedEntry = undefined;
    this.entryPolicies.clear();
    this.keySynthesis.reset();
    try {
      this.hostWindow.off("windowEvent", this.onHostWindowEvent);
    } catch {}
    try {
      this.releaseKeyInterceptor();
    } catch {}
    try {
      this.releaseEditTarget();
    } catch {}
  }
}
