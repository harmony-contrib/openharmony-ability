import { hilog } from "@kit.PerformanceAnalysisKit";
import { deviceInfo } from "@kit.BasicServicesKit";
import { Module } from "../ability/type";
import { DOMAIN } from "./constants";

const CURSOR_FEED_TAG = "cursor_feed";

/**
 * Feeds the process cursor snapshot from an ArkUI `MouseEvent` (`Move`/`Press`)
 * using screen-global `vp` coordinates (`globalDisplayX`/`Y` on API 20+,
 * `displayX`/`Y` on lower API levels). Non-finite coordinates are skipped so
 * they never poison the last valid snapshot.
 */
export function feedCursorFromMouse(module: Module | null | undefined, event: MouseEvent): void {
  try {
    if (typeof module?.updateCursorPosition !== "function") {
      return;
    }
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
    module.updateCursorPosition(gx, gy);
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
