import window from "@ohos.window";
import { WindowManager } from "@ohos-rs/ability";

interface ValidatedWindowRects {
  outer: window.Rect;
  drawable: window.Rect;
}

export interface ComputedClientGeometry {
  outer: window.Rect;
  client: window.Rect;
  extraWidth: number;
  extraHeight: number;
}

export function copyLegacyRect(rect: window.Rect | undefined, label: string): window.Rect {
  if (rect === undefined || rect === null) {
    throw new Error(`${label} is unavailable`);
  }
  if (
    !Number.isFinite(rect.left) ||
    !Number.isFinite(rect.top) ||
    !Number.isFinite(rect.width) ||
    !Number.isFinite(rect.height)
  ) {
    throw new Error(`${label} contains non-finite coordinates`);
  }
  const left = Math.round(rect.left);
  const top = Math.round(rect.top);
  const width = Math.round(rect.width);
  const height = Math.round(rect.height);
  if (width < 0 || height < 0) {
    throw new Error(`${label} has negative dimensions (${width}x${height})`);
  }
  return { left, top, width, height };
}

function copyFiniteRect(rect: window.Rect | undefined, label: string): window.Rect {
  if (rect === undefined || rect === null) {
    throw new Error(`${label} is unavailable`);
  }
  if (
    !Number.isFinite(rect.left) ||
    !Number.isFinite(rect.top) ||
    !Number.isFinite(rect.width) ||
    !Number.isFinite(rect.height)
  ) {
    throw new Error(`${label} contains non-finite coordinates`);
  }
  const left = Math.round(rect.left);
  const top = Math.round(rect.top);
  const width = Math.round(rect.width);
  const height = Math.round(rect.height);
  if (width <= 0 || height <= 0) {
    throw new Error(`${label} has non-positive dimensions (${width}x${height})`);
  }
  return { left, top, width, height };
}

function validateWindowRectPair(
  rawOuter: window.Rect | undefined,
  rawDrawable: window.Rect | undefined,
): ValidatedWindowRects {
  const outer = copyFiniteRect(rawOuter, "windowRect");
  const drawable = copyFiniteRect(rawDrawable, "drawableRect");
  if (
    drawable.left < 0 ||
    drawable.top < 0 ||
    drawable.left + drawable.width > outer.width ||
    drawable.top + drawable.height > outer.height
  ) {
    throw new Error(
      `drawableRect (${drawable.left},${drawable.top},${drawable.width}x${drawable.height}) extends outside windowRect (${outer.width}x${outer.height})`,
    );
  }
  return { outer, drawable };
}

export function computeClientGeometry(
  win: window.Window,
  hintWindowId: number,
  manager: WindowManager,
): ComputedClientGeometry {
  // Single getWindowProperties() read; no await between properties and FrameNode measurement.
  let props: window.WindowProperties;
  try {
    props = win.getWindowProperties();
  } catch (error) {
    throw new Error(`getWindowProperties failed: ${String(error)}`);
  }
  const rects = validateWindowRectPair(props?.windowRect, props?.drawableRect);
  const bar = manager.resolveClientTitleBarHeightPx(win, hintWindowId);
  if (!Number.isInteger(bar) || bar < 0 || bar >= rects.drawable.height) {
    throw new Error(
      `Invalid client title bar height ${bar} for drawable height ${rects.drawable.height}`,
    );
  }
  const client: window.Rect = {
    left: rects.drawable.left,
    top: rects.drawable.top + bar,
    width: rects.drawable.width,
    height: rects.drawable.height - bar,
  };
  const extraWidth = rects.outer.width - client.width;
  const extraHeight = rects.outer.height - client.height;
  if (extraWidth < 0 || extraHeight < 0) {
    throw new Error(`Computed negative chrome delta (${extraWidth}x${extraHeight})`);
  }
  return {
    outer: rects.outer,
    client,
    extraWidth,
    extraHeight,
  };
}
