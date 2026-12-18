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
   * Client-area window-relative drawable rect in physical px (OS drawableRect minus any
   * visible FloatPage CSD title bar). Omitted when unreadable before content layout or
   * when the window's current outer rect no longer matches `rect`.
   */
  drawable?: window.Rect;
  isCurrent?: () => boolean;
}

/**
 * Atomic `getWindowProperties()` snapshot carrying the raw OS outer WM rect and
 * client-area window-relative drawable rect in physical px.
 */
export interface WindowRectSnapshot {
  id?: number;
  rect: window.Rect;
  /**
   * Client-area window-relative drawable rect in physical px (OS drawableRect minus any
   * visible FloatPage CSD title bar). Omitted when unreadable before content layout.
   */
  drawable?: window.Rect;
}

export interface WindowFocusEventWrap {
  windowId: number;
  focused: boolean;
  sourceWindow?: window.Window;
}

export interface WindowAvoidAreaEventWrap {
  windowId: number;
  type: number;
  area: object;
}

/**
 * Cohesive pub/sub hub for `WindowManager` lifecycle, focus, geometry, and avoid-area events.
 */
export class WindowEventHub {
  readonly rectChange: Set<(options: WindowRectEventWrap) => void> = new Set();
  readonly focusChange: Set<(options: WindowFocusEventWrap) => void> = new Set();
  readonly avoidAreaChange: Set<(options: WindowAvoidAreaEventWrap) => void> = new Set();
  readonly windowClosed: Set<(windowId: number) => void> = new Set();
  readonly windowCloseRequested: Set<(windowId: number) => void> = new Set();
  readonly windowStatusChange: Set<(windowId: number, status: number) => void> = new Set();
  readonly closeSubscribers: Set<(windowId: number) => void> = new Set();

  remove<T>(set: Set<T>, cb?: T): void {
    if (cb !== undefined) {
      set.delete(cb);
    } else {
      set.clear();
    }
  }

  emit<T>(set: Set<(value: T) => void>, value: T): void {
    for (const cb of Array.from(set)) {
      try {
        cb(value);
      } catch {}
    }
  }

  emitStatusChange(windowId: number, status: number): void {
    for (const cb of Array.from(this.windowStatusChange)) {
      try {
        cb(windowId, status);
      } catch {}
    }
  }

  subscribeWindowClosed(listener: (windowId: number) => void): () => void {
    this.closeSubscribers.add(listener);
    return (): void => {
      this.closeSubscribers.delete(listener);
    };
  }

  emitWindowClosed(windowId: number): void {
    this.emit(this.windowClosed, windowId);
    this.emit(this.closeSubscribers, windowId);
  }
}
