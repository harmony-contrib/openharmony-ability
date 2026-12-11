import { hilog } from "@kit.PerformanceAnalysisKit";
import { deviceInfo } from "@kit.BasicServicesKit";
import { BridgeHostRegistry } from "../bridge/BridgeHost";
import { DOMAIN } from "./constants";

const CURSOR_FEED_TAG = "cursor_feed";

/**
 * Logical window IDs whose cursor coordinates are observed directly in Rust via
 * `OH_NativeWindowManager_RegisterMouseEventFilter` (`api-15`+). Windows in
 * this set skip `.onMouse` N-API forwarding altogether.
 */
const nativeMouseTrackedWindows: Set<number> = new Set();

export function setWindowNativeMouseTracked(windowId: number, tracked: boolean): void {
  if (tracked) {
    nativeMouseTrackedWindows.add(windowId);
  } else {
    nativeMouseTrackedWindows.delete(windowId);
  }
}

export function clearWindowNativeMouseTracked(windowId: number): void {
  nativeMouseTrackedWindows.delete(windowId);
}

/**
 * Feeds the active bridge session's cursor snapshot from an ArkUI `MouseEvent`
 * (`Move`/`Press`) using screen-global `vp` coordinates (`globalDisplayX`/`Y`
 * on API 20+, `displayX`/`Y` on lower API levels). Skipped when native `api-15`
 * window mouse observation is active for `windowId`.
 */
export function feedCursorFromMouse(sessionId: string, windowId: number, event: MouseEvent): void {
  if (!sessionId || nativeMouseTrackedWindows.has(windowId)) {
    return;
  }
  try {
    let gx: number;
    let gy: number;
    let adoptedField: string;
    if (deviceInfo.sdkApiVersion >= 20 && Number.isFinite(event.globalDisplayX)) {
      gx = event.globalDisplayX ?? NaN;
      gy = event.globalDisplayY ?? NaN;
      adoptedField = "globalDisplayX";
    } else {
      gx = event.displayX;
      gy = event.displayY;
      adoptedField = "displayX";
    }
    if (!Number.isFinite(gx) || !Number.isFinite(gy)) {
      return;
    }
    BridgeHostRegistry.dispatchCursorPosition(sessionId, gx, gy);
    hilog.debug(
      DOMAIN,
      CURSOR_FEED_TAG,
      "feed %{public}s=(%{public}s,%{public}s)",
      adoptedField,
      String(gx),
      String(gy),
    );
  } catch {
    // Cursor tracking is best-effort.
  }
}
