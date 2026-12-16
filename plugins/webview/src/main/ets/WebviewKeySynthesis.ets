import web_webview from "@ohos.web.webview";
import { hilog } from "@kit.PerformanceAnalysisKit";
import { BusinessError } from "@kit.BasicServicesKit";
import { DOMAIN } from "@ohos-rs/ability";

// ─── ohos-webview-key-synthesis ──────────────────────────────────────────────
//
// ArkWeb on OHOS routes physical-keyboard text through the IME insertion
// pipeline: DOM keydown fires once per physical press with EMPTY key/code,
// auto-repeat never reaches the DOM as repeated keydowns, and every repeat
// cycle synthesizes a degenerate keydown/keyup pair with no identity.
//
// `MainPage.onKeyPreIme` delegates to `WindowKeyInterceptorRegistry`, where
// `WebviewPlugin` registers its key-synthesis interceptor to convert pre-IME
// events into synthetic DOM KeyboardEvents and forward focused-web keys to Rust
// via `context.forwardKeyEvent(event)`.

interface DomKeyInfo {
  code: string;
  key: string;
  keyCode: number;
  location: number;
}

interface ModifierState {
  ctrl: boolean;
  shift: boolean;
  alt: boolean;
  meta: boolean;
}

const CTRL_KEYS: Set<number> = new Set([2072, 2073]);
const SHIFT_KEYS: Set<number> = new Set([2047, 2048]);
const ALT_KEYS: Set<number> = new Set([2045, 2046]);
const META_KEYS: Set<number> = new Set([2076, 2077]);
const LETTERS: string = "ABCDEFGHIJKLMNOPQRSTUVWXYZ";

/**
 * Encodes a string as a double-quoted JavaScript string literal directly (no JSON encoding).
 * Safely escapes control characters, quotes, backslashes, and JS line separators.
 */
export function escapeJsString(value: string): string {
  let out = '"';
  for (let i = 0; i < value.length; i++) {
    const ch = value.charAt(i);
    const code = value.charCodeAt(i);
    if (ch === '"') {
      out += '\\"';
    } else if (ch === "\\") {
      out += "\\\\";
    } else if (ch === "\b") {
      out += "\\b";
    } else if (ch === "\f") {
      out += "\\f";
    } else if (ch === "\n") {
      out += "\\n";
    } else if (ch === "\r") {
      out += "\\r";
    } else if (ch === "\t") {
      out += "\\t";
    } else if (code < 0x20 || code === 0x2028 || code === 0x2029) {
      out += "\\u" + code.toString(16).padStart(4, "0");
    } else {
      out += ch;
    }
  }
  return out + '"';
}

/**
 * Decodes a double-quoted JS string returned by `WebviewController.runJavaScript(...)` directly.
 * Returns `raw` unchanged if it is not a quoted literal.
 */
export function unescapeJsString(raw: string): string {
  if (raw.length < 2 || raw.charAt(0) !== '"' || raw.charAt(raw.length - 1) !== '"') {
    return raw;
  }
  let out = "";
  for (let i = 1; i < raw.length - 1; i++) {
    const ch = raw.charAt(i);
    if (ch !== "\\" || i + 1 >= raw.length - 1) {
      out += ch;
      continue;
    }
    const next = raw.charAt(++i);
    if (next === '"') out += '"';
    else if (next === "\\") out += "\\";
    else if (next === "/") out += "/";
    else if (next === "b") out += "\b";
    else if (next === "f") out += "\f";
    else if (next === "n") out += "\n";
    else if (next === "r") out += "\r";
    else if (next === "t") out += "\t";
    else if (next === "u" && i + 4 < raw.length - 1) {
      const hex = raw.substring(i + 1, i + 5);
      const parsed = Number.parseInt(hex, 16);
      if (!Number.isNaN(parsed)) {
        out += String.fromCharCode(parsed);
        i += 4;
      } else {
        out += "\\u";
      }
    } else {
      out += next;
    }
  }
  return out;
}

export const KEY_SYNTHESIS_SHIM: string =
  "(function(){" +
  "if(window.__ohosKeySynthesis){return;}" +
  "window.__ohosKeySynthesis=true;" +
  '["keydown","keyup"].forEach(function(type){' +
  "window.addEventListener(type,function(e){" +
  "if(!e.__ohosSynthetic){e.stopImmediatePropagation();}" +
  "},true);});" +
  "})();";

const SPECIAL_KEYS: Map<number, DomKeyInfo> = new Map();
SPECIAL_KEYS.set(2012, { code: "ArrowUp", key: "ArrowUp", keyCode: 38, location: 0 });
SPECIAL_KEYS.set(2013, { code: "ArrowDown", key: "ArrowDown", keyCode: 40, location: 0 });
SPECIAL_KEYS.set(2014, { code: "ArrowLeft", key: "ArrowLeft", keyCode: 37, location: 0 });
SPECIAL_KEYS.set(2015, { code: "ArrowRight", key: "ArrowRight", keyCode: 39, location: 0 });
SPECIAL_KEYS.set(2043, { code: "Comma", key: ",", keyCode: 188, location: 0 });
SPECIAL_KEYS.set(2044, { code: "Period", key: ".", keyCode: 190, location: 0 });
SPECIAL_KEYS.set(2045, { code: "AltLeft", key: "Alt", keyCode: 18, location: 1 });
SPECIAL_KEYS.set(2046, { code: "AltRight", key: "Alt", keyCode: 18, location: 2 });
SPECIAL_KEYS.set(2047, { code: "ShiftLeft", key: "Shift", keyCode: 16, location: 1 });
SPECIAL_KEYS.set(2048, { code: "ShiftRight", key: "Shift", keyCode: 16, location: 2 });
SPECIAL_KEYS.set(2049, { code: "Tab", key: "Tab", keyCode: 9, location: 0 });
SPECIAL_KEYS.set(2050, { code: "Space", key: " ", keyCode: 32, location: 0 });
SPECIAL_KEYS.set(2054, { code: "Enter", key: "Enter", keyCode: 13, location: 0 });
SPECIAL_KEYS.set(2055, { code: "Backspace", key: "Backspace", keyCode: 8, location: 0 });
SPECIAL_KEYS.set(2056, { code: "Backquote", key: "`", keyCode: 192, location: 0 });
SPECIAL_KEYS.set(2057, { code: "Minus", key: "-", keyCode: 189, location: 0 });
SPECIAL_KEYS.set(2058, { code: "Equal", key: "=", keyCode: 187, location: 0 });
SPECIAL_KEYS.set(2059, { code: "BracketLeft", key: "[", keyCode: 219, location: 0 });
SPECIAL_KEYS.set(2060, { code: "BracketRight", key: "]", keyCode: 221, location: 0 });
SPECIAL_KEYS.set(2061, { code: "Backslash", key: "\\", keyCode: 220, location: 0 });
SPECIAL_KEYS.set(2062, { code: "Semicolon", key: ";", keyCode: 186, location: 0 });
SPECIAL_KEYS.set(2063, { code: "Quote", key: "'", keyCode: 222, location: 0 });
SPECIAL_KEYS.set(2064, { code: "Slash", key: "/", keyCode: 191, location: 0 });
SPECIAL_KEYS.set(2068, { code: "PageUp", key: "PageUp", keyCode: 33, location: 0 });
SPECIAL_KEYS.set(2069, { code: "PageDown", key: "PageDown", keyCode: 34, location: 0 });
SPECIAL_KEYS.set(2070, { code: "Escape", key: "Escape", keyCode: 27, location: 0 });
SPECIAL_KEYS.set(2071, { code: "Delete", key: "Delete", keyCode: 46, location: 0 });
SPECIAL_KEYS.set(2072, { code: "ControlLeft", key: "Control", keyCode: 17, location: 1 });
SPECIAL_KEYS.set(2073, { code: "ControlRight", key: "Control", keyCode: 17, location: 2 });
SPECIAL_KEYS.set(2074, { code: "CapsLock", key: "CapsLock", keyCode: 20, location: 0 });
SPECIAL_KEYS.set(2075, { code: "ScrollLock", key: "ScrollLock", keyCode: 145, location: 0 });
SPECIAL_KEYS.set(2076, { code: "MetaLeft", key: "Meta", keyCode: 91, location: 1 });
SPECIAL_KEYS.set(2077, { code: "MetaRight", key: "Meta", keyCode: 93, location: 2 });
SPECIAL_KEYS.set(2081, { code: "Home", key: "Home", keyCode: 36, location: 0 });
SPECIAL_KEYS.set(2082, { code: "End", key: "End", keyCode: 35, location: 0 });
SPECIAL_KEYS.set(2083, { code: "Insert", key: "Insert", keyCode: 45, location: 0 });
SPECIAL_KEYS.set(2102, { code: "NumLock", key: "NumLock", keyCode: 144, location: 0 });
SPECIAL_KEYS.set(2113, { code: "NumpadDivide", key: "/", keyCode: 111, location: 3 });
SPECIAL_KEYS.set(2114, { code: "NumpadMultiply", key: "*", keyCode: 106, location: 3 });
SPECIAL_KEYS.set(2115, { code: "NumpadSubtract", key: "-", keyCode: 109, location: 3 });
SPECIAL_KEYS.set(2116, { code: "NumpadAdd", key: "+", keyCode: 107, location: 3 });
SPECIAL_KEYS.set(2117, { code: "NumpadDecimal", key: ".", keyCode: 110, location: 3 });
SPECIAL_KEYS.set(2118, { code: "NumpadComma", key: ",", keyCode: 110, location: 3 });
SPECIAL_KEYS.set(2119, { code: "NumpadEnter", key: "Enter", keyCode: 13, location: 3 });
SPECIAL_KEYS.set(2120, { code: "NumpadEqual", key: "=", keyCode: 187, location: 3 });

export function domKeyInfoOf(keyCode: number): DomKeyInfo | null {
  if (keyCode >= 2017 && keyCode <= 2042) {
    const index = keyCode - 2017;
    const letter = LETTERS.charAt(index);
    return { code: "Key" + letter, key: letter.toLowerCase(), keyCode: 65 + index, location: 0 };
  }
  if (keyCode >= 2000 && keyCode <= 2009) {
    const digit = keyCode - 2000;
    return { code: "Digit" + digit, key: String(digit), keyCode: 48 + digit, location: 0 };
  }
  if (keyCode >= 2090 && keyCode <= 2101) {
    const n = keyCode - 2090 + 1;
    const name = "F" + n;
    return { code: name, key: name, keyCode: 112 + n - 1, location: 0 };
  }
  if (keyCode >= 2103 && keyCode <= 2112) {
    const digit = keyCode - 2103;
    return { code: "Numpad" + digit, key: String(digit), keyCode: 96 + digit, location: 3 };
  }
  return SPECIAL_KEYS.get(keyCode) ?? null;
}

export function buildDispatchScript(
  type: string,
  dom: DomKeyInfo,
  repeat: boolean,
  mods: ModifierState,
): string {
  const key =
    mods.shift && dom.key.length === 1 && dom.key >= "a" && dom.key <= "z"
      ? dom.key.toUpperCase()
      : dom.key;
  return (
    "(function(){" +
    "var t=document.activeElement||document.body;if(!t){return;}" +
    "var e=new KeyboardEvent(" +
    escapeJsString(type) +
    "," +
    "{key:" +
    escapeJsString(key) +
    ",code:" +
    escapeJsString(dom.code) +
    "," +
    "bubbles:true,cancelable:true,composed:true,repeat:" +
    repeat +
    "," +
    "location:" +
    dom.location +
    "," +
    "ctrlKey:" +
    mods.ctrl +
    ",shiftKey:" +
    mods.shift +
    "," +
    "altKey:" +
    mods.alt +
    ",metaKey:" +
    mods.meta +
    "," +
    "keyCode:" +
    dom.keyCode +
    ",which:" +
    dom.keyCode +
    ",charCode:0});" +
    "Object.defineProperty(e,'__ohosSynthetic',{value:true});" +
    "try{Object.defineProperty(e,'isTrusted',{get:function(){return true;}});}catch(err){}" +
    "t.dispatchEvent(e);})();"
  );
}

/**
 * Per-window key-synthesis modifier and pressed-key tracker. Owned by one
 * `WebviewWindowBinding` instance (no module-global focus or controller maps).
 */
export class KeySynthesisSession {
  private readonly pressedKeys: Set<number> = new Set();
  private readonly dispatchedKeys: Set<number> = new Set();
  private readonly modState: ModifierState = { ctrl: false, shift: false, alt: false, meta: false };

  reset(): void {
    this.pressedKeys.clear();
    this.dispatchedKeys.clear();
    this.modState.ctrl = false;
    this.modState.shift = false;
    this.modState.alt = false;
    this.modState.meta = false;
  }

  /**
   * Clear held-key and modifier state when the window loses focus: the
   * key-up for a key held across the focus change is delivered to the newly
   * focused window, so without this reset the key stays in pressedKeys
   * (repeat misdetection) and modState keeps reporting ctrlKey/shiftKey:true
   * on later synthetic events — the page's zoom polyfill would then treat a
   * plain `=` as Ctrl+= and zoom.
   *
   * dispatchedKeys is deliberately kept: when this window regains focus
   * while the key is still held and the key is then released inside this
   * window, the Up must still pair with the keydown the page already
   * received (dropping the entry would leave the page believing the key is
   * still down — most visible for modifiers). Two accepted one-sided
   * effects: auto-repeat Downs for a key still held synthesize with
   * repeat=false until the next physical press, and a retained entry lets
   * that key's next Up emit a synthetic keyup pairing with the earlier
   * keydown rather than with a fresh keydown inside this window.
   */
  resetHeldKeys(): void {
    this.pressedKeys.clear();
    this.modState.ctrl = false;
    this.modState.shift = false;
    this.modState.alt = false;
    this.modState.meta = false;
  }

  synthesize(
    event: KeyEvent,
    controller: web_webview.WebviewController,
    onControllerUnbound?: (controller: web_webview.WebviewController) => void,
  ): void {
    const keyCode = event.keyCode;
    if (event.type === KeyType.Down) {
      this.updateModifiers(keyCode, true);
      const repeat = this.pressedKeys.has(keyCode);
      this.pressedKeys.add(keyCode);
      if (this.dispatchKeyEvent("keydown", keyCode, repeat, controller, onControllerUnbound)) {
        this.dispatchedKeys.add(keyCode);
      }
    } else if (event.type === KeyType.Up) {
      this.updateModifiers(keyCode, false);
      this.pressedKeys.delete(keyCode);
      if (this.dispatchedKeys.delete(keyCode)) {
        this.dispatchKeyEvent("keyup", keyCode, false, controller, onControllerUnbound);
      }
    }
  }

  private updateModifiers(keyCode: number, down: boolean): void {
    if (CTRL_KEYS.has(keyCode)) this.modState.ctrl = down;
    if (SHIFT_KEYS.has(keyCode)) this.modState.shift = down;
    if (ALT_KEYS.has(keyCode)) this.modState.alt = down;
    if (META_KEYS.has(keyCode)) this.modState.meta = down;
  }

  private dispatchKeyEvent(
    type: string,
    keyCode: number,
    repeat: boolean,
    controller: web_webview.WebviewController,
    onControllerUnbound?: (controller: web_webview.WebviewController) => void,
  ): boolean {
    const dom = domKeyInfoOf(keyCode);
    if (!dom) {
      return false;
    }
    try {
      controller
        .runJavaScript(buildDispatchScript(type, dom, repeat, this.modState))
        .then(() => {})
        .catch((err: BusinessError) => {
          hilog.warn(DOMAIN, "KeySynthesis", "runJavaScript failed: %{public}s", String(err));
          if (Number(err?.code) === 17100001) {
            onControllerUnbound?.(controller);
          }
        });
    } catch (err) {
      const errCode = (err as BusinessError)?.code;
      hilog.warn(
        DOMAIN,
        "KeySynthesis",
        "runJavaScript threw synchronously (code=%{public}s): %{public}s",
        String(errCode),
        String(err),
      );
      if (Number(errCode) === 17100001) {
        onControllerUnbound?.(controller);
      }
      return false;
    }
    return true;
  }
}
