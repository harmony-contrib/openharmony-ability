import { KeyCode } from "@kit.InputKit";
import { isClipboardEnabled, isZoomHotkeysEnabled } from "./window_flags";

/**
 * Pre-IME keyboard policy for WebView-hosted windows.
 *
 * `WebviewWindowBuilder::with_clipboard(false)` / `with_zoom_hotkeys(false)`
 * are per-window WebView settings recorded by WindowManager.setWebviewFlags
 * (window_flags.ets). Their documented effect — swallow the matching keyboard
 * shortcuts so ArkWeb does not copy/paste or zoom — must hold for every window
 * that hosts a WebView, including native FloatPage windows that never attach a
 * menu. The menu plugin's MenuBarPort enforces the same policy for windows it
 * owns, but a port only exists after that window binds a menu; looking the port
 * up alone (FloatPage/MainPage onKeyPreIme) silently skips the policy on
 * windows without one (M27-05 regression). Pages therefore run this policy
 * themselves, before delegating to any MenuBarPort.
 *
 * Held-modifier recovery: key-up events for keys held when the window loses
 * focus are delivered to the newly focused window, so the physical Ctrl bit
 * would stay stuck. Pages call resetModifiers() on WINDOW_INACTIVE — without
 * it a lost Ctrl key-up made plain zoom/clipboard keys get swallowed until
 * the next Ctrl press/release (default zoom_hotkeys=false: `=`, `-`, `0` in
 * any webview; clipboard=false windows: c/x/v/a/z/y).
 *
 * Matching mirrors plugins/menu accelerator_matcher.ets: printable keyText
 * first (non-US layouts), then the ohos keyCode fallback for chords whose
 * keyText is a control character (Ctrl+C arrives as an ASCII control character on some devices).
 */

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

const CTRL_KEYCODES: Set<number> = new Set([2072, 2073]);

const CLIPBOARD_KEYS: Set<string> = new Set(["c", "x", "v", "a", "z", "y"]);

const ZOOM_KEYS: Set<string> = new Set(["+", "=", "equals", "0", "-", "minus"]);

/** Per-window helper instance; pages own one and feed every pre-IME event. */
export class WebviewKeyPolicy {
  // Physical modifier Down/Up tracking: some ArkUI events lose the modifier
  // snapshot (see accelerator_matcher isModifierPressed).
  private ctrlDown: boolean = false;

  /** Feed EVERY event (Down and Up) so a Ctrl key-up always clears the bit. */
  trackModifiers(event: KeyEvent): void {
    if (!CTRL_KEYCODES.has(event.keyCode)) {
      return;
    }
    if (event.type === KeyType.Down) {
      this.ctrlDown = true;
    } else if (event.type === KeyType.Up) {
      this.ctrlDown = false;
    }
  }

  /**
   * Clear the physical modifier state. Call when this policy's window goes
   * inactive: the Ctrl key-up for a modifier held during the focus change is
   * delivered to the newly focused window, so without this reset ctrlDown
   * stays true and every later plain zoom/clipboard key is consumed.
   */
  resetModifiers(): void {
    this.ctrlDown = false;
  }

  /**
   * True when the event must be consumed before ArkWeb sees it: a clipboard
   * accelerator in a clipboard-disabled window, or a zoom hotkey in a
   * zoom-hotkeys-disabled window. Reads the windowId flag maps (the same
   * records WindowManager.setWebviewFlags writes for every WebView).
   */
  shouldBlock(event: KeyEvent, windowId: number): boolean {
    if (event.type !== KeyType.Down) {
      return false;
    }
    if (MODIFIER_KEYCODES.has(event.keyCode)) {
      return false;
    }
    if (!this.isCtrlPressed(event)) {
      return false;
    }
    const keyText = this.getKeyText(event);
    if (!keyText) {
      return false;
    }
    const k = keyText.toLowerCase();
    if (CLIPBOARD_KEYS.has(k) && !isClipboardEnabled(windowId)) {
      return true;
    }
    if (ZOOM_KEYS.has(k) && !isZoomHotkeysEnabled(windowId)) {
      return true;
    }
    return false;
  }

  private isCtrlPressed(event: KeyEvent): boolean {
    try {
      if (event.getModifierKeyState?.(["Ctrl"])) {
        return true;
      }
    } catch (e) {
      // Fall through to physical tracking.
    }
    return this.ctrlDown;
  }

  private getKeyText(event: KeyEvent): string | null {
    const text = event.keyText;
    if (text && Array.from(text).length === 1 && text.charCodeAt(0) >= 32 && text !== "\u007f") {
      return text === " " ? "Space" : text;
    }
    if (event.keyCode >= KeyCode.KEYCODE_A && event.keyCode <= KeyCode.KEYCODE_Z) {
      return String.fromCharCode(97 + event.keyCode - KeyCode.KEYCODE_A);
    }
    if (event.keyCode >= KeyCode.KEYCODE_0 && event.keyCode <= KeyCode.KEYCODE_9) {
      return String(event.keyCode - KeyCode.KEYCODE_0);
    }
    switch (event.keyCode) {
      case KeyCode.KEYCODE_MINUS:
        return "-";
      case KeyCode.KEYCODE_EQUALS:
        return "=";
    }
    return null;
  }
}
