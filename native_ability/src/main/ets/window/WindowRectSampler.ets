import { window } from "@kit.ArkUI";
import display from "@ohos.display";
import { deviceInfo } from "@kit.BasicServicesKit";
import { hilog } from "@kit.PerformanceAnalysisKit";
import { windowTitleBarNodeId } from "../components/WindowTitleBar";
import { DOMAIN } from "../helper/constants";
import { WindowRectEventWrap, WindowRectSnapshot } from "./WindowEventTypes";

export interface WindowRectSample {
  id?: number;
  snapshot?: WindowRectSnapshot;
}

export interface WindowPosition {
  x: number;
  y: number;
}

export function copyValidRect(
  rect: window.Rect | undefined,
  requirePositiveSize: boolean,
): window.Rect | undefined {
  if (rect === undefined || rect === null) {
    return undefined;
  }
  const left = rect.left;
  const top = rect.top;
  const width = rect.width;
  const height = rect.height;
  if (
    !Number.isFinite(left) ||
    !Number.isFinite(top) ||
    !Number.isFinite(width) ||
    !Number.isFinite(height)
  ) {
    return undefined;
  }
  if (requirePositiveSize ? width <= 0 || height <= 0 : width < 0 || height < 0) {
    return undefined;
  }
  return {
    left: Math.round(left),
    top: Math.round(top),
    width: Math.round(width),
    height: Math.round(height),
  };
}

export function isDrawableContainedInOuter(outer: window.Rect, drawable: window.Rect): boolean {
  return (
    drawable.left >= 0 &&
    drawable.top >= 0 &&
    drawable.width > 0 &&
    drawable.height > 0 &&
    drawable.left + drawable.width <= outer.width &&
    drawable.top + drawable.height <= outer.height
  );
}

export function sameRect(a: window.Rect, b: window.Rect): boolean {
  return a.left === b.left && a.top === b.top && a.width === b.width && a.height === b.height;
}

export function readWindowRectSample(win: window.Window): WindowRectSample {
  try {
    const props = win.getWindowProperties();
    const id = typeof props?.id === "number" ? props.id : undefined;
    const outer = copyValidRect(props?.windowRect, true);
    const drawable = copyValidRect(props?.drawableRect, true);
    if (outer && drawable && isDrawableContainedInOuter(outer, drawable)) {
      return { id, snapshot: { id, rect: outer, drawable } };
    }
    return { id };
  } catch (e) {
    hilog.debug(
      DOMAIN,
      "WindowManager",
      "readWindowRectSnapshot: getWindowProperties unavailable: %{public}s",
      String(e),
    );
    return {};
  }
}

export function readWindowRectSnapshot(win: window.Window): WindowRectSnapshot | undefined {
  return readWindowRectSample(win).snapshot;
}

export function buildRectEventWrapFromSnapshot(
  windowId: number,
  reason: window.RectChangeReason,
  outerRect: window.Rect,
  snapshot?: WindowRectSnapshot,
): WindowRectEventWrap {
  const rect: window.Rect = copyValidRect(outerRect, false) ?? {
    left: 0,
    top: 0,
    width: 0,
    height: 0,
  };
  const drawable =
    snapshot !== undefined && sameRect(snapshot.rect, rect) ? snapshot.drawable : undefined;
  return {
    windowId,
    reason,
    rect,
    drawable,
  };
}

export function buildRectEventWrap(
  windowId: number,
  reason: window.RectChangeReason,
  outerRect: window.Rect,
  win: window.Window,
): WindowRectEventWrap {
  return buildRectEventWrapFromSnapshot(windowId, reason, outerRect, readWindowRectSnapshot(win));
}

/** Bound phone-local placement using the resized window's physical dimensions. */
export async function resolveWindowPosition(
  win: window.Window,
  x: number,
  y: number,
  displayId?: number,
): Promise<WindowPosition> {
  // Explicit display moves use global coordinates. Do not clamp them against a
  // default display's local rectangle; desktop/freeform positions are also retained.
  if (deviceInfo.deviceType !== "phone" || displayId !== undefined) {
    return { x, y };
  }
  const area = await display.getDefaultDisplaySync().getAvailableArea();
  const rect = win.getWindowProperties().windowRect;
  return {
    x: Math.max(area.left, Math.min(x, area.left + Math.max(0, area.width - rect.width))),
    y: Math.max(area.top, Math.min(y, area.top + Math.max(0, area.height - rect.height))),
  };
}

/**
 * Measure the visible FloatPage CSD title-bar height in physical px from the window's
 * live ArkUI `UIContext`. Returns 0 when chrome is intentionally hidden.
 */
export function measureFloatTitleBarHeightPx(
  win: window.Window,
  managedId: number,
  storage?: LocalStorage,
): number {
  const decorations = storage?.get<boolean>("decorations") ?? true;
  const fullscreen = storage?.get<boolean>("fullscreen") ?? false;
  const expectedVisible = decorations && !fullscreen;
  const node = win.getUIContext().getFrameNodeById(windowTitleBarNodeId(managedId));
  if (!expectedVisible) {
    if (node !== null && node !== undefined && node.getUniqueId() > 0) {
      const rawHeight = node.getMeasuredSize().height;
      if (Number.isFinite(rawHeight) && Math.round(rawHeight) > 0) {
        throw new Error(
          `Float window ${managedId} title bar layout has not settled after hiding chrome`,
        );
      }
    }
    return 0;
  }
  if (node === null || node === undefined || node.getUniqueId() <= 0) {
    throw new Error(`Float window ${managedId} title bar FrameNode is not mounted or laid out`);
  }
  const rawHeight = node.getMeasuredSize().height;
  const barPx = Math.round(rawHeight);
  if (!Number.isFinite(rawHeight) || barPx <= 0) {
    throw new Error(
      `Float window ${managedId} title bar height is not measured yet (${rawHeight})`,
    );
  }
  return barPx;
}
