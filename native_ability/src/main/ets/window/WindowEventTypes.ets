import { window } from "@kit.ArkUI";

// Typed window event payloads carried through the NAPI boundary (design.md D5: typed
// wrappers replacing ESObject, eliminating arkts-limited-esobj WARN). Every payload is
// built from field-copied values, never system object references, and is delivered
// synchronously to its consumer — there is no intermediate buffering.
export interface WindowSizeEventWrap {
  windowId: number;
  width: number;
  height: number;
}

export interface WindowRectEventWrap {
  windowId: number;
  reason: window.RectChangeReason;
  rect: window.Rect;
  /**
   * Raw OS window-relative `drawableRect` in physical px. Omitted when unreadable
   * before content load or when the window's current outer rect no longer matches `rect`.
   */
  drawable?: window.Rect;
}

/**
 * Atomic `getWindowProperties()` snapshot carrying the raw OS outer WM rect and
 * window-relative `drawableRect` in physical px.
 */
export interface WindowRectSnapshot {
  id?: number;
  rect: window.Rect;
  drawable: window.Rect;
}
