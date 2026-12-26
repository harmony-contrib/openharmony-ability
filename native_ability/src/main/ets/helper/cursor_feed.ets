import { hilog } from "@kit.PerformanceAnalysisKit";
import { deviceInfo } from "@kit.BasicServicesKit";
import { BridgeHostRegistry } from "../bridge/BridgeHost";
import { DOMAIN } from "./constants";

const CURSOR_FEED_TAG = "cursor_feed";

export interface MainWindowStageTarget {
  moduleName: string;
  onWindowStageCreate: (nativeWindowId: number) => boolean | void;
}

export interface PrimaryStagePromotedTarget {
  moduleName: string;
  onPrimaryStagePromoted: (windowId: number, nativeWindowId: number) => boolean | void;
}

/**
 * `(sessionId, moduleName, windowId)` tuples whose cursor coordinates are observed directly in
 * Rust via `OH_NativeWindowManager_RegisterMouseEventFilter` (`api-15`+). Scoped per session and
 * module so one Ability or creating module never suppresses another module's ArkTS fallback.
 */
const nativeMouseTrackedWindows: Set<string> = new Set();

function trackedWindowKey(sessionId: string, moduleName: string, windowId: number): string {
  return `${sessionId}:${moduleName}:${windowId}`;
}

export function setWindowNativeMouseTracked(
  sessionId: string,
  moduleName: string,
  windowId: number,
  tracked: boolean,
): void {
  if (!sessionId || !moduleName) {
    return;
  }
  const key = trackedWindowKey(sessionId, moduleName, windowId);
  if (tracked) {
    nativeMouseTrackedWindows.add(key);
  } else {
    nativeMouseTrackedWindows.delete(key);
  }
}

export function isModuleWindowNativeMouseTracked(
  sessionId: string,
  moduleName: string,
  windowId: number,
): boolean {
  if (!sessionId || !moduleName) {
    return false;
  }
  return nativeMouseTrackedWindows.has(trackedWindowKey(sessionId, moduleName, windowId));
}

export function clearWindowNativeMouseTracked(sessionId: string, windowId: number): void {
  if (!sessionId) {
    return;
  }
  const prefix = `${sessionId}:`;
  const suffix = `:${windowId}`;
  for (const key of Array.from(nativeMouseTrackedWindows)) {
    if (key.startsWith(prefix) && key.endsWith(suffix)) {
      nativeMouseTrackedWindows.delete(key);
    }
  }
}

export function clearSessionNativeMouseTracked(sessionId: string): void {
  if (!sessionId) {
    return;
  }
  const prefix = `${sessionId}:`;
  for (const key of Array.from(nativeMouseTrackedWindows)) {
    if (key.startsWith(prefix)) {
      nativeMouseTrackedWindows.delete(key);
    }
  }
}

/**
 * Notifies each module of main-window `WindowStage` creation while ensuring at most one module
 * claims OpenHarmony's single per-window native mouse filter slot
 * (`OH_NativeWindowManager_RegisterMouseEventFilter`). Only the first module returning `true`
 * for `mainNativeWindowId > 0` becomes natively tracked; subsequent modules receive `0` so
 * `feedCursorFromMouse` keeps delivering ArkTS cursor updates to them.
 */
export function notifyMainWindowStageCreated(
  sessionId: string,
  windowId: number,
  mainNativeWindowId: number,
  modules: MainWindowStageTarget[],
  onError?: (error: Error) => void,
): void {
  let mouseClaimed = false;
  for (const entry of modules) {
    let tracked = false;
    try {
      const candidateWindowId = mouseClaimed ? 0 : mainNativeWindowId;
      const result = entry.onWindowStageCreate(candidateWindowId);
      tracked = candidateWindowId > 0 && result === true;
      if (tracked) {
        mouseClaimed = true;
      }
    } catch (e) {
      onError?.(e as Error);
    }
    setWindowNativeMouseTracked(sessionId, entry.moduleName, windowId, tracked);
  }
}

/**
 * Notifies each module that a surviving independent UIAbility window became the session's primary
 * stage after the main Ability was destroyed (handoff). Mirrors `notifyMainWindowStageCreated`:
 * at most one module claims the native mouse filter slot for `windowId`.
 */
export function notifyPrimaryStagePromoted(
  sessionId: string,
  windowId: number,
  nativeWindowId: number,
  modules: PrimaryStagePromotedTarget[],
  onError?: (error: Error) => void,
): void {
  let mouseClaimed = false;
  for (const entry of modules) {
    let tracked = false;
    try {
      const candidateWindowId = mouseClaimed ? 0 : nativeWindowId;
      const result = entry.onPrimaryStagePromoted(windowId, candidateWindowId);
      tracked = candidateWindowId > 0 && result === true;
      if (tracked) {
        mouseClaimed = true;
      }
    } catch (e) {
      onError?.(e as Error);
    }
    setWindowNativeMouseTracked(sessionId, entry.moduleName, windowId, tracked);
  }
}

/**
 * Feeds the active bridge session's cursor snapshot from an ArkUI `MouseEvent`
 * (`Move`/`Press`) using screen-global `vp` coordinates (`globalDisplayX`/`Y`
 * on API 20+, `displayX`/`Y` on lower API levels). Modules whose `(sessionId, moduleName, windowId)`
 * already receives native `api-15` window mouse observation are skipped individually.
 */
export function feedCursorFromMouse(sessionId: string, windowId: number, event: MouseEvent): void {
  if (
    !sessionId ||
    BridgeHostRegistry.areAllSessionModulesTracked(sessionId, (mod: string): boolean =>
      isModuleWindowNativeMouseTracked(sessionId, mod, windowId),
    )
  ) {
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
    BridgeHostRegistry.dispatchCursorPosition(sessionId, gx, gy, (mod: string): boolean =>
      isModuleWindowNativeMouseTracked(sessionId, mod, windowId),
    );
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
