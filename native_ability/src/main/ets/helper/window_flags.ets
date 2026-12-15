import type { window } from "@kit.ArkUI";

interface WindowKeyboardFlags {
  clipboard?: boolean;
  zoomHotkeys?: boolean;
}

const nativeWindowFlags: WeakMap<window.Window, WindowKeyboardFlags> = new WeakMap();

// Per-window webview feature flags. This state is window-builder configuration
// (WebviewWindowBuilder::with_clipboard / with_zoom_hotkeys), not menu behavior,
// so it stays with the core window layer: WindowManager.setWebviewFlags is the
// only setter, and it must not depend on the menu plugin package. The menu
// plugin's key port reads the flags to decide whether clipboard shortcuts are
// forwarded to ArkWeb's native clipboard and whether zoom shortcuts are
// consumed before the page (with the flag on, the host polyfill performs the
// zoom; the engine's own Ctrl combo zoom is pinned off at webview build).
//
// rs<->ets correspondence: consumed on the Rust side by the window creation
// path in crates/ability (webview flag payload), mirrored here.

// Per-window clipboard flag: windowId -> clipboard enabled (default true = ArkWeb native).
// Set by WindowManager.setWebviewFlags (from WebviewPlugin.create's payload.clipboard); read by
// the menu plugin's key port to decide whether to block clipboard shortcuts.
// See ohos-webview-flag-clipboard spec.
const clipboardEnabledMap: Map<number, boolean> = new Map();

export function setClipboardEnabled(windowId: number, enabled: boolean, win?: window.Window): void {
  if (win) {
    const flags: WindowKeyboardFlags = nativeWindowFlags.get(win) ?? {};
    flags.clipboard = enabled;
    nativeWindowFlags.set(win, flags);
  } else clipboardEnabledMap.set(windowId, enabled);
}

export function isClipboardEnabled(windowId: number, win?: window.Window): boolean {
  // Default true (ArkWeb native clipboard) when not explicitly set.
  return (win ? nativeWindowFlags.get(win)?.clipboard : clipboardEnabledMap.get(windowId)) ?? true;
}

export function clearClipboardEnabled(windowId: number, win?: window.Window): void {
  if (win) {
    const flags = nativeWindowFlags.get(win);
    if (flags) flags.clipboard = undefined;
  } else clipboardEnabledMap.delete(windowId);
}

// Per-window zoom-hotkeys flag: windowId -> enabled (default true = keys are let
// through to the page, where the host polyfill performs the zoom).
// Set by WindowManager.setWebviewFlags (from WebviewPlugin.create's payload.zoomHotkeys); read
// by the menu plugin's key port to decide whether to block zoom hotkeys.
// See ohos-webview-flag-zoom-hotkeys spec.
const zoomHotkeysEnabledMap: Map<number, boolean> = new Map();

// WindowManager records defaults even when a WebView omits its flags. Native
// windows have no entries. Like the flags themselves, this policy lasts until
// window teardown and is shared by WebViews in the same window.
export function hasWebviewKeyboardPolicy(windowId: number, win?: window.Window): boolean {
  if (win) {
    const flags = nativeWindowFlags.get(win);
    return flags?.clipboard !== undefined || flags?.zoomHotkeys !== undefined;
  }
  return clipboardEnabledMap.has(windowId) || zoomHotkeysEnabledMap.has(windowId);
}

export function setZoomHotkeysEnabled(
  windowId: number,
  enabled: boolean,
  win?: window.Window,
): void {
  if (win) {
    const flags: WindowKeyboardFlags = nativeWindowFlags.get(win) ?? {};
    flags.zoomHotkeys = enabled;
    nativeWindowFlags.set(win, flags);
  } else zoomHotkeysEnabledMap.set(windowId, enabled);
}

export function isZoomHotkeysEnabled(windowId: number, win?: window.Window): boolean {
  // Default true (keys let through; the host polyfill performs the zoom) when
  // not explicitly set.
  return (
    (win ? nativeWindowFlags.get(win)?.zoomHotkeys : zoomHotkeysEnabledMap.get(windowId)) ?? true
  );
}

export function clearZoomHotkeysEnabled(windowId: number, win?: window.Window): void {
  if (win) {
    const flags = nativeWindowFlags.get(win);
    if (flags) flags.zoomHotkeys = undefined;
  } else zoomHotkeysEnabledMap.delete(windowId);
}
