import { window } from "@kit.ArkUI";
import { FrameNode } from "@ohos.arkui.node";
import display from "@ohos.display";
import { deviceInfo } from "@kit.BasicServicesKit";
import { hilog } from "@kit.PerformanceAnalysisKit";
import { windowTitleBarNodeId } from "../components/WindowTitleBar";
import { DOMAIN } from "../helper/constants";
import { WindowRectEventWrap, WindowRectSnapshot } from "./WindowEventTypes";
import { WindowManager } from "./WindowManager";

export type TitleBarHeightSampler = (win: window.Window) => number | undefined;

export interface WindowRectSample {
  id?: number;
  snapshot?: WindowRectSnapshot;
}

export interface WindowPosition {
  x: number;
  y: number;
}

export interface WindowAvoidAreaSnapshot {
  type: window.AvoidAreaType;
  area: window.AvoidArea;
}

interface DisplayAvailableAreaApi {
  getAvailableArea?: () => Promise<display.Rect>;
}

const TYPE_FLOAT_NAVIGATION = 5 as window.AvoidAreaType;

const SEEDED_AVOID_AREA_TYPES: window.AvoidAreaType[] = [
  window.AvoidAreaType.TYPE_SYSTEM,
  window.AvoidAreaType.TYPE_CUTOUT,
  window.AvoidAreaType.TYPE_SYSTEM_GESTURE,
  window.AvoidAreaType.TYPE_KEYBOARD,
  window.AvoidAreaType.TYPE_NAVIGATION_INDICATOR,
];

const SEEDED_AVOID_AREA_TYPES_API26: window.AvoidAreaType[] = [
  window.AvoidAreaType.TYPE_SYSTEM,
  window.AvoidAreaType.TYPE_CUTOUT,
  window.AvoidAreaType.TYPE_SYSTEM_GESTURE,
  window.AvoidAreaType.TYPE_KEYBOARD,
  window.AvoidAreaType.TYPE_NAVIGATION_INDICATOR,
  TYPE_FLOAT_NAVIGATION,
];

function seededAvoidAreaTypes(): window.AvoidAreaType[] {
  return deviceInfo.sdkApiVersion >= 26 ? SEEDED_AVOID_AREA_TYPES_API26 : SEEDED_AVOID_AREA_TYPES;
}

function createEmptyAvoidRect(): window.Rect {
  return { left: 0, top: 0, width: 0, height: 0 };
}

function createEmptyAvoidArea(): window.AvoidArea {
  return {
    visible: false,
    leftRect: createEmptyAvoidRect(),
    topRect: createEmptyAvoidRect(),
    rightRect: createEmptyAvoidRect(),
    bottomRect: createEmptyAvoidRect(),
  };
}

function hasNonEmptyAvoidRect(rect: window.Rect | undefined): boolean {
  return rect !== undefined && rect !== null && rect.width > 0 && rect.height > 0;
}

function isActiveAvoidArea(
  areaType: window.AvoidAreaType,
  area: window.AvoidArea | undefined,
): boolean {
  if (area === undefined || area === null) {
    return false;
  }
  // OpenHarmony's CreateJsAvoidArea sets visible=false for TYPE_CUTOUT even when
  // cutout rects are non-empty, and sets visible=true for non-cutout types even
  // when all four rects are 0x0.
  if (areaType !== window.AvoidAreaType.TYPE_CUTOUT && area.visible !== true) {
    return false;
  }
  return (
    hasNonEmptyAvoidRect(area.leftRect) ||
    hasNonEmptyAvoidRect(area.topRect) ||
    hasNonEmptyAvoidRect(area.rightRect) ||
    hasNonEmptyAvoidRect(area.bottomRect)
  );
}

export function readWindowAvoidAreas(
  win: window.Window,
  includeInactive: boolean = false,
): Array<WindowAvoidAreaSnapshot> {
  const areaTypes = seededAvoidAreaTypes();
  if (typeof win.getWindowAvoidArea !== "function") {
    if (!includeInactive) {
      return [];
    }
    return areaTypes.map(
      (type: window.AvoidAreaType): WindowAvoidAreaSnapshot => ({
        type,
        area: createEmptyAvoidArea(),
      }),
    );
  }
  const snapshots: Array<WindowAvoidAreaSnapshot> = [];
  for (const areaType of areaTypes) {
    try {
      const area = win.getWindowAvoidArea(areaType);
      if (area !== undefined && area !== null) {
        if (includeInactive || isActiveAvoidArea(areaType, area)) {
          snapshots.push({ type: areaType, area });
        }
      } else if (includeInactive) {
        snapshots.push({ type: areaType, area: createEmptyAvoidArea() });
      }
    } catch {
      if (includeInactive) {
        snapshots.push({ type: areaType, area: createEmptyAvoidArea() });
      }
    }
  }
  return snapshots;
}

export function readActiveWindowAvoidAreas(win: window.Window): Array<WindowAvoidAreaSnapshot> {
  return readWindowAvoidAreas(win, false);
}

function copyValidRect(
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

function isDrawableContainedInOuter(outer: window.Rect, drawable: window.Rect): boolean {
  return (
    drawable.left >= 0 &&
    drawable.top >= 0 &&
    drawable.width > 0 &&
    drawable.height > 0 &&
    drawable.left + drawable.width <= outer.width &&
    drawable.top + drawable.height <= outer.height
  );
}

function sameRect(a: window.Rect, b: window.Rect): boolean {
  return a.left === b.left && a.top === b.top && a.width === b.width && a.height === b.height;
}

export function undefinedRectChangeReason(): window.RectChangeReason {
  try {
    return window.RectChangeReason.UNDEFINED;
  } catch {
    return 0 as window.RectChangeReason;
  }
}

export function cloneRect(rect: window.Rect): window.Rect {
  return {
    left: rect.left,
    top: rect.top,
    width: rect.width,
    height: rect.height,
  };
}

export function cloneWindowRectSnapshot(
  rect: window.Rect,
  drawable?: window.Rect,
  id?: number,
): WindowRectSnapshot {
  return {
    id,
    rect: cloneRect(rect),
    drawable: drawable !== undefined ? cloneRect(drawable) : undefined,
  };
}

export function sameOptionalRect(a?: window.Rect, b?: window.Rect): boolean {
  if (a === undefined && b === undefined) {
    return true;
  }
  if (a === undefined || b === undefined) {
    return false;
  }
  return sameRect(a, b);
}

export function hasWindowRectSnapshotChanged(
  previous: WindowRectSnapshot | undefined,
  next: WindowRectSnapshot,
): boolean {
  if (previous === undefined) {
    return true;
  }
  return !sameRect(previous.rect, next.rect) || !sameOptionalRect(previous.drawable, next.drawable);
}

export function shouldEmitWindowRectLayoutRefresh(
  previous: WindowRectSnapshot | undefined,
  next: WindowRectSnapshot,
): boolean {
  if (!hasWindowRectSnapshotChanged(previous, next)) {
    return false;
  }
  if (previous !== undefined && next.drawable === undefined && sameRect(previous.rect, next.rect)) {
    return false;
  }
  return true;
}

function defaultSampleClientTitleBarHeightPx(win: window.Window): number | undefined {
  const manager = WindowManager.tryGetInstance();
  return manager !== null ? manager.sampleClientTitleBarHeightPx(win) : 0;
}

export function readWindowRectSample(
  win: window.Window,
  sampleTitleBarHeightPx: TitleBarHeightSampler = defaultSampleClientTitleBarHeightPx,
): WindowRectSample {
  try {
    const props = win.getWindowProperties();
    const id = typeof props?.id === "number" ? props.id : undefined;
    const outer = copyValidRect(props?.windowRect, true);
    if (!outer) {
      return { id };
    }
    const rawDrawable = copyValidRect(props?.drawableRect, true);
    let drawable: window.Rect | undefined;
    if (rawDrawable !== undefined && isDrawableContainedInOuter(outer, rawDrawable)) {
      const bar = sampleTitleBarHeightPx(win);
      if (bar !== undefined && Number.isInteger(bar) && bar >= 0 && bar < rawDrawable.height) {
        drawable =
          bar === 0
            ? rawDrawable
            : {
                left: rawDrawable.left,
                top: rawDrawable.top + bar,
                width: rawDrawable.width,
                height: rawDrawable.height - bar,
              };
      }
    }
    return { id, snapshot: { id, rect: outer, drawable } };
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

export function readWindowRectSnapshot(
  win: window.Window,
  sampleTitleBarHeightPx?: TitleBarHeightSampler,
): WindowRectSnapshot | undefined {
  return readWindowRectSample(win, sampleTitleBarHeightPx).snapshot;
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
    snapshot !== undefined && snapshot.drawable !== undefined && sameRect(snapshot.rect, rect)
      ? snapshot.drawable
      : undefined;
  return {
    windowId,
    reason,
    rect,
    drawable,
  };
}

/** Resolve a requested move after resize. Omitted coordinates keep the system placement. */
export async function resolveWindowPosition(
  win: window.Window,
  x: number | undefined,
  y: number | undefined,
  displayId?: number,
): Promise<WindowPosition | undefined> {
  if (x === undefined || y === undefined) {
    if (displayId === undefined) {
      return undefined;
    }
    let props: window.WindowProperties;
    try {
      props = win.getWindowProperties();
    } catch (error) {
      hilog.warn(
        DOMAIN,
        "WindowManager",
        "resolveWindowPosition: getWindowProperties failed: %{public}s",
        String(error),
      );
      throw error as Error;
    }
    if (props.displayId === displayId) {
      return undefined;
    }
    return { x: props.windowRect.left, y: props.windowRect.top };
  }
  // Explicit display moves use global coordinates. Do not clamp them against a
  // default display's local rectangle; desktop/freeform positions are also retained.
  if (deviceInfo.deviceType !== "phone" || displayId !== undefined) {
    return { x, y };
  }
  let area: display.Rect;
  let rect: window.Rect;
  try {
    const defaultDisplay = display.getDefaultDisplaySync();
    const availableAreaApi = defaultDisplay as object as DisplayAvailableAreaApi;
    if (deviceInfo.sdkApiVersion >= 26 && typeof availableAreaApi.getAvailableArea === "function") {
      area = await availableAreaApi.getAvailableArea();
    } else {
      area = { left: 0, top: 0, width: defaultDisplay.width, height: defaultDisplay.height };
    }
    rect = win.getWindowProperties().windowRect;
  } catch (error) {
    hilog.warn(
      DOMAIN,
      "WindowManager",
      "resolveWindowPosition: phone bounds lookup failed: %{public}s",
      String(error),
    );
    throw error as Error;
  }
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
  let node: FrameNode | null | undefined;
  try {
    node = win.getUIContext().getFrameNodeById(windowTitleBarNodeId(managedId));
  } catch (error) {
    throw new Error(`Float window ${managedId} UIContext is unavailable: ${String(error)}`);
  }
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
