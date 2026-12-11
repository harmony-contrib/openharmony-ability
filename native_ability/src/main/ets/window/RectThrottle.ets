import { hilog } from "@kit.PerformanceAnalysisKit";
import { window } from "@kit.ArkUI";
import { DOMAIN } from "../helper/constants";

// Phase 3 (design.md D5): typed wrappers replacing ESObject, eliminating
// arkts-limited-esobj WARN. These carry windowId through the NAPI boundary.
// Lives here (not WindowManager) so the throttle owns its payload types;
// WindowManager re-exports both for its existing importers.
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

/**
 * Phase 3 (design.md D2/D4/D6): per-window leading+trailing throttle for
 * rect/size events. Extracted from WindowManager (issue #87 major-5) — this
 * class owns ONLY the throttle state machine; window lifetime (the `destroying`
 * flag) is injected as a callback so the class stays decoupled from the window
 * registry.
 *
 * - Slots: throttle state is keyed by `(kind, channel, windowId)`. A channel names one
 *   delivery target (the WindowManager per-window registry, one NativeAbility main-window
 *   fan-out, one BridgeHost component binding). Two sources that both address logical
 *   windowId 0 but observe different native windows or deliver to different lifecycles
 *   therefore never coalesce into each other's slot.
 * - Leading: first event within a 16ms window fires immediately (hilog edge=leading).
 * - Trailing: subsequent events within the window are stored as pending; when the timer
 *   fires, only the last pending payload is dispatched (hilog edge=trailing) through the
 *   dispatch function supplied with THAT payload (never the leading caller's function).
 * - destroying guard: if the injected isDestroying(windowId) returns true (set by
 *   destroyWindow/closeWindow before win.destroyWindow()), events are discarded.
 *   Main window (id=0) is not in the windows Map; undefined→falsy→unaffected.
 *
 * Callers MUST create the payload with field-copied values (not system object refs),
 * per design.md D5 (pending payload deep-copy). dispatch() itself does not re-copy —
 * it stores the caller-constructed wrapped object reference, which is safe because
 * the caller already deep-copied rect fields.
 *
 * Q1 (design.md Open Questions): stale listeners after onWindowStageDestroy may still
 * fire — the try/catch around dispatch swallows errors. If hilog shows stale triggers,
 * add win.off() in unregisterUIAbilityStage.
 */
interface ThrottlePending {
  payload: object;
  dispatchFn: (w: object) => void;
}

interface ThrottleSlot {
  windowId: number;
  channel: string;
  timer: number;
  pending?: ThrottlePending;
}

/** Channel used by WindowManager's per-window registry (logical window IDs are unique). */
export const REGISTRY_THROTTLE_CHANNEL: string = "registry";

export class RectThrottle {
  private static readonly THROTTLE_MS: number = 16;
  private slots: Map<string, ThrottleSlot> = new Map();

  // Injected window-lifetime probe: true = window is being torn down, discard events.
  private readonly isDestroying: (windowId: number) => boolean;

  constructor(isDestroying: (windowId: number) => boolean) {
    this.isDestroying = isDestroying;
  }

  private static slotKey(kind: string, channel: string, windowId: number): string {
    return `${kind}|${channel}|${windowId}`;
  }

  dispatch(
    windowId: number,
    payload: object,
    dispatchFn: (w: object) => void,
    kind: string,
    channel: string = REGISTRY_THROTTLE_CHANNEL,
  ): void {
    hilog.debug(
      DOMAIN,
      "WindowManager",
      `[THROTTLE-IN] wid=${windowId} kind=${kind} channel=${channel}`,
    );
    // Discard events for windows being destroyed (main window id=0 not in Map → unaffected)
    if (this.isDestroying(windowId)) {
      return;
    }

    const key = RectThrottle.slotKey(kind, channel, windowId);
    const existing = this.slots.get(key);
    if (existing !== undefined) {
      // Trailing: keep only the latest payload together with its own delivery target.
      existing.pending = { payload, dispatchFn };
      return;
    }

    // Leading: first event in the window fires immediately.
    hilog.debug(
      DOMAIN,
      "WindowManager",
      `[THROTTLE-OUT] wid=${windowId} kind=${kind} channel=${channel} edge=leading`,
    );
    try {
      dispatchFn(payload);
    } catch (e) {
      hilog.warn(
        DOMAIN,
        "WindowManager",
        `[THROTTLE] leading dispatch failed wid=${windowId} kind=${kind}: ${String(e)}`,
      );
    }
    const slot: ThrottleSlot = { windowId, channel, timer: -1 };
    slot.timer = setTimeout(() => {
      // Only the slot that armed this timer may flush/delete it.
      if (this.slots.get(key) !== slot) {
        return;
      }
      this.slots.delete(key);
      if (this.isDestroying(windowId)) {
        return;
      }
      const pending = slot.pending;
      if (pending === undefined) {
        return;
      }
      hilog.debug(
        DOMAIN,
        "WindowManager",
        `[THROTTLE-OUT] wid=${windowId} kind=${kind} channel=${channel} edge=trailing`,
      );
      try {
        pending.dispatchFn(pending.payload);
      } catch (e) {
        hilog.warn(
          DOMAIN,
          "WindowManager",
          `[THROTTLE] trailing dispatch failed wid=${windowId} kind=${kind}: ${String(e)}`,
        );
      }
    }, RectThrottle.THROTTLE_MS);
    this.slots.set(key, slot);
  }

  // Clear all throttle state (timers + pending) for a logical window in every channel.
  // clearTimeout is the "already removed" guard (ArkTS single-threaded event loop
  // guarantees timer callback cannot interleave with a synchronous clear).
  clearWindow(windowId: number): void {
    this.clearWhere((slot: ThrottleSlot): boolean => slot.windowId === windowId);
  }

  // Clear all throttle state owned by one delivery channel (e.g. a detached BridgeHost
  // component binding), discarding its pending trailing payloads.
  clearChannel(channel: string): void {
    this.clearWhere((slot: ThrottleSlot): boolean => slot.channel === channel);
  }

  private clearWhere(predicate: (slot: ThrottleSlot) => boolean): void {
    const keys: string[] = [];
    this.slots.forEach((slot: ThrottleSlot, key: string): void => {
      if (predicate(slot)) {
        keys.push(key);
      }
    });
    for (const key of keys) {
      const slot = this.slots.get(key);
      if (slot !== undefined) {
        clearTimeout(slot.timer);
        this.slots.delete(key);
      }
    }
  }
}
