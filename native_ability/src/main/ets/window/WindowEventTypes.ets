import { window } from "@kit.ArkUI";

// Typed window event payloads carried through the NAPI boundary (design.md D5: typed
// wrappers replacing ESObject, eliminating arkts-limited-esobj WARN). Every payload is
// built from field-copied values, never system object references, and is delivered
// synchronously to its consumer — there is no intermediate buffering.
export interface EdgeInsets {
  top: number;
  right: number;
  bottom: number;
  left: number;
}

export const ZERO_EDGE_INSETS: EdgeInsets = {
  top: 0,
  right: 0,
  bottom: 0,
  left: 0,
};

export interface WindowGeometrySnapshot {
  /** Window-manager outer rectangle in display physical px. */
  outerRect: window.Rect;
  /** Raw OS `getWindowProperties().drawableRect` (window-relative physical px). */
  osDrawableRect: window.Rect;
  /**
   * Normalized client rectangle (window-relative physical px), deducting both
   * system (SSD) and framework client-side (CSD, e.g. FloatPage title bar) chrome.
   */
  clientRect: window.Rect;
  /** Client-side decoration insets in physical px (non-zero only for active CSD chrome). */
  csdInsets: EdgeInsets;
  /** Total window chrome insets `(outer - osDrawable) + csdInsets` in physical px. */
  chromeInsets: EdgeInsets;
  /** Native OHOS window ID (`getWindowProperties().id`), or 0 when unavailable. */
  realWindowId: number;
}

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
   * Normalized window-relative client rect in physical px (`osDrawableRect`
   * inset by `csdInsets`). Omitted when unreadable before content load.
   */
  drawable?: window.Rect;
  /** Client-side decoration insets in physical px, synced atomically to Rust. */
  csdInsets?: EdgeInsets;
  /** Native OHOS window ID (`getWindowProperties().id`), when > 0. */
  realWindowId?: number;
}

/**
 * Atomic `getWindowProperties()` snapshot carrying the outer WM rect, the
 * normalized window-relative client rect, active CSD insets, and native window ID.
 */
export interface WindowRectSnapshot {
  rect: window.Rect;
  drawable: window.Rect;
  csdInsets?: EdgeInsets;
  realWindowId?: number;
}
