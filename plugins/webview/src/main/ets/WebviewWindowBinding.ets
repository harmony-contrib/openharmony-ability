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
import {
  escapeJsString,
  KeySynthesisSession,
  printableKeyChar,
  unescapeJsString,
} from "./WebviewKeySynthesis";

interface FocusedWebviewEntry {
  controller: webview.WebviewController;
  usesKeySynthesis: boolean;
}

export interface WebviewShortcutPolicy {
  clipboard: boolean;
  zoomHotkeys: boolean;
}

export function resolveShortcutPolicy(
  clipboard?: boolean | null,
  zoomHotkeys?: boolean | null,
): WebviewShortcutPolicy {
  return {
    clipboard: clipboard ?? true,
    zoomHotkeys: zoomHotkeys ?? true,
  };
}

const MODIFIER_KEYCODES: Set<number> = new Set([
  2072, // KEYCODE_CTRL_LEFT
  2073, // KEYCODE_CTRL_RIGHT
  2047, // KEYCODE_SHIFT_LEFT
  2048, // KEYCODE_SHIFT_RIGHT
  2045, // KEYCODE_ALT_LEFT
  2046, // KEYCODE_ALT_RIGHT
  2076, // KEYCODE_META_LEFT
  2077, // KEYCODE_META_RIGHT
]);

const CTRL_CLIPBOARD_CHARS: Set<string> = new Set(["c", "x", "v", "a", "z", "y"]);

const CTRL_CLIPBOARD_KEYCODES: Set<number> = new Set([
  KeyCode.KEYCODE_C,
  KeyCode.KEYCODE_X,
  KeyCode.KEYCODE_V,
  KeyCode.KEYCODE_A,
  KeyCode.KEYCODE_Z,
  KeyCode.KEYCODE_Y,
]);

const CTRL_ZOOM_CHARS: Set<string> = new Set(["+", "=", "-", "0"]);

const CTRL_ZOOM_KEYCODES: Set<number> = new Set([
  KeyCode.KEYCODE_EQUALS,
  KeyCode.KEYCODE_PLUS,
  KeyCode.KEYCODE_MINUS,
  KeyCode.KEYCODE_0,
  KeyCode.KEYCODE_NUMPAD_ADD,
  KeyCode.KEYCODE_NUMPAD_SUBTRACT,
  KeyCode.KEYCODE_NUMPAD_EQUALS,
  KeyCode.KEYCODE_NUMPAD_0,
]);

function matchesClipboardKey(event: KeyEvent): boolean {
  const ch = printableKeyChar(event);
  if (ch !== null) {
    return CTRL_CLIPBOARD_CHARS.has(ch.toLowerCase());
  }
  return CTRL_CLIPBOARD_KEYCODES.has(event.keyCode);
}

function matchesZoomKey(event: KeyEvent): boolean {
  const ch = printableKeyChar(event);
  if (ch !== null) {
    return CTRL_ZOOM_CHARS.has(ch.toLowerCase());
  }
  const text = event.keyText?.toLowerCase();
  if (text === "equals" || text === "minus") {
    return true;
  }
  return CTRL_ZOOM_KEYCODES.has(event.keyCode);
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
  private lastSynthesizedController: webview.WebviewController | undefined = undefined;
  private readonly entryPolicies: Map<webview.WebviewController, WebviewShortcutPolicy> = new Map();
  private readonly keySynthesis: KeySynthesisSession = new KeySynthesisSession();
  private readonly pressedModifiers: Set<number> = new Set();
  private clipboard: boolean = true;
  private zoomHotkeys: boolean = true;
  private disposed: boolean = false;
  private subscribedWindowEvent: boolean = false;
  private releaseEditTarget: () => void = (): void => {};
  private releaseKeyInterceptor: () => void;

  private readonly onWindowEvent = (eventType: window.WindowEventType): void => {
    if (this.disposed) {
      return;
    }
    if (
      eventType === window.WindowEventType.WINDOW_INACTIVE ||
      eventType === window.WindowEventType.WINDOW_HIDDEN ||
      eventType === window.WindowEventType.WINDOW_ACTIVE
    ) {
      this.pressedModifiers.clear();
      this.keySynthesis.resetModifiersAndPressedKeys();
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

    if (typeof hostWindow.on === "function") {
      try {
        hostWindow.on("windowEvent", this.onWindowEvent);
        this.subscribedWindowEvent = true;
      } catch {}
    }

    this.releaseKeyInterceptor = registerWindowKeyPreImeInterceptor(
      hostWindow,
      50,
      (event: KeyEvent, _wid: number): boolean => {
        if (this.disposed) {
          return false;
        }
        this.trackModifiers(event);
        if (getWindowEditTarget(this.hostWindow) !== this) {
          return false;
        }
        if (
          event.type === KeyType.Down &&
          !MODIFIER_KEYCODES.has(event.keyCode) &&
          this.isModifierPressed(event, "Ctrl")
        ) {
          if (!this.clipboard && matchesClipboardKey(event)) {
            return true;
          }
          if (
            !this.zoomHotkeys &&
            !this.isModifierPressed(event, "Alt") &&
            !this.isModifierPressed(event, "Super") &&
            matchesZoomKey(event)
          ) {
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
          this.lastSynthesizedController = focused.controller;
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
  }

  private trackModifiers(event: KeyEvent): void {
    const code = event.keyCode;
    if (
      code !== 2072 &&
      code !== 2073 &&
      code !== 2045 &&
      code !== 2046 &&
      code !== 2076 &&
      code !== 2077
    ) {
      return;
    }
    if (event.type === KeyType.Down) {
      this.pressedModifiers.add(code);
    } else if (event.type === KeyType.Up) {
      this.pressedModifiers.delete(code);
    }
  }

  private isModifierPressed(event: KeyEvent, modifier: "Ctrl" | "Alt" | "Super"): boolean {
    if (modifier !== "Super") {
      try {
        if (event.getModifierKeyState?.([modifier]) === true) {
          return true;
        }
      } catch {}
    }
    if (modifier === "Ctrl") {
      return this.pressedModifiers.has(2072) || this.pressedModifiers.has(2073);
    }
    if (modifier === "Alt") {
      return this.pressedModifiers.has(2045) || this.pressedModifiers.has(2046);
    }
    return this.pressedModifiers.has(2076) || this.pressedModifiers.has(2077);
  }

  private applyPolicy(policy: WebviewShortcutPolicy): void {
    this.clipboard = policy.clipboard;
    this.zoomHotkeys = policy.zoomHotkeys;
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
    if (
      this.lastSynthesizedController !== undefined &&
      this.lastSynthesizedController !== controller
    ) {
      this.keySynthesis.reset();
    } else if (this.focusedEntry?.controller !== controller) {
      this.keySynthesis.resetModifiersAndPressedKeys();
    }
    this.lastSynthesizedController = controller;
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
      this.keySynthesis.resetModifiersAndPressedKeys();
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
    const wasFocused = this.focusedEntry?.controller === controller;
    if (wasFocused) {
      this.focusedEntry = undefined;
    }
    if (wasFocused || this.lastSynthesizedController === controller) {
      this.lastSynthesizedController = undefined;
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
    this.lastSynthesizedController = undefined;
    this.entryPolicies.clear();
    this.pressedModifiers.clear();
    this.keySynthesis.reset();
    if (this.subscribedWindowEvent && typeof this.hostWindow.off === "function") {
      this.subscribedWindowEvent = false;
      try {
        this.hostWindow.off("windowEvent", this.onWindowEvent);
      } catch {}
    }
    try {
      this.releaseKeyInterceptor();
    } catch {}
    try {
      this.releaseEditTarget();
    } catch {}
  }
}
