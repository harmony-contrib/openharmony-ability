import { window } from "@kit.ArkUI";
import { bundleManager } from "@kit.AbilityKit";
import { BusinessError, deviceInfo } from "@kit.BasicServicesKit";
import { hilog } from "@kit.PerformanceAnalysisKit";
import { DOMAIN } from "../helper/constants";

interface FreeWindowModeApi {
  isInFreeWindowMode?: () => boolean;
}

interface SystemBarEnableApi {
  setWindowSystemBarEnable?: (names: Array<"status" | "navigation">) => Promise<void>;
}

interface FullscreenRestoreState {
  rect: window.Rect;
  maximized: boolean;
}

/**
 * Encapsulates OpenHarmony window-mode, target-API, maximize/fullscreen restore state,
 * and tray-focus-restore-guard policies.
 */
export class WindowModeResolver {
  private legacyTargetApiBelow14?: boolean;
  private readonly preMaximizeRects: WeakMap<window.Window, window.Rect> = new WeakMap();
  private readonly fullscreenRestoreStates: WeakMap<window.Window, FullscreenRestoreState> =
    new WeakMap();

  isLegacyTargetApiBelow14(): boolean {
    if (this.legacyTargetApiBelow14 !== undefined) {
      return this.legacyTargetApiBelow14;
    }
    this.legacyTargetApiBelow14 = false;
    try {
      const flag = bundleManager.BundleFlag.GET_BUNDLE_INFO_DEFAULT;
      const raw = bundleManager.getBundleInfoForSelfSync(flag).targetVersion;
      const api = raw >= 1000 ? raw % 1000 : raw;
      this.legacyTargetApiBelow14 = api > 0 && api < 14;
    } catch {}
    return this.legacyTargetApiBelow14;
  }

  isFreeformDesktopWindow(win: window.Window, status?: window.WindowStatusType): boolean {
    if (this.fullscreenRestoreStates.has(win)) {
      return true;
    }
    const freeApi = win as ESObject as FreeWindowModeApi;
    let threwFreeApi = false;
    if (deviceInfo.sdkApiVersion >= 22 && typeof freeApi.isInFreeWindowMode === "function") {
      try {
        return freeApi.isInFreeWindowMode();
      } catch {
        threwFreeApi = true;
      }
    }
    let s = status;
    if (s === undefined) {
      try {
        s = win.getWindowStatus();
      } catch {
        s = window.WindowStatusType.UNDEFINED;
      }
    }
    return (
      s === window.WindowStatusType.MAXIMIZE ||
      (!threwFreeApi &&
        s === window.WindowStatusType.FLOATING &&
        deviceInfo.deviceType === "tablet") ||
      (AppStorage.get<boolean>("__openharmony_ability_is_desktop__") ??
        deviceInfo.deviceType === "2in1")
    );
  }

  isWindowMaximized(win: window.Window): boolean {
    let status: window.WindowStatusType;
    try {
      status = win.getWindowStatus();
    } catch (error) {
      hilog.debug(
        DOMAIN,
        "WindowManager",
        "isWindowMaximized: getWindowStatus failed: %{public}s",
        String(error),
      );
      throw error as Error;
    }
    return (
      status === window.WindowStatusType.MAXIMIZE ||
      (status === window.WindowStatusType.FULL_SCREEN &&
        !this.fullscreenRestoreStates.has(win) &&
        this.isFreeformDesktopWindow(win, status) &&
        this.isLegacyTargetApiBelow14())
    );
  }

  capturePreMaximizeRect(win: window.Window): window.Rect | undefined {
    if (this.preMaximizeRects.has(win)) {
      return undefined;
    }
    try {
      return win.getWindowProperties().windowRect;
    } catch (error) {
      hilog.debug(
        DOMAIN,
        "WindowManager",
        "capturePreMaximizeRect: getWindowProperties failed: %{public}s",
        String(error),
      );
      return undefined;
    }
  }

  takePreMaximizeRect(win: window.Window): window.Rect | undefined {
    const saved = this.preMaximizeRects.get(win);
    if (saved !== undefined) {
      this.preMaximizeRects.delete(win);
    }
    return saved;
  }

  restorePreMaximizeRectIfAbsent(win: window.Window, rect: window.Rect | undefined): void {
    if (rect !== undefined && !this.preMaximizeRects.has(win)) {
      this.preMaximizeRects.set(win, rect);
    }
  }

  clearWindow(win: window.Window): void {
    this.preMaximizeRects.delete(win);
    this.fullscreenRestoreStates.delete(win);
  }

  onSystemWindowRecover(win: window.Window): boolean {
    if (this.fullscreenRestoreStates.has(win)) {
      try {
        if (win.getWindowStatus() === window.WindowStatusType.FULL_SCREEN) {
          return false;
        }
      } catch {}
    }
    this.fullscreenRestoreStates.delete(win);
    let maximized = false;
    try {
      maximized = this.isWindowMaximized(win);
    } catch {}
    if (!maximized) {
      this.preMaximizeRects.delete(win);
    }
    return true;
  }

  async applyFullscreenTransition(
    win: window.Window,
    isAbility: boolean,
    on: boolean,
    beforeRun?: () => void,
  ): Promise<number | undefined> {
    let sampledId: number | undefined;
    if (this.isFreeformDesktopWindow(win)) {
      try {
        if (on) {
          let previous = this.fullscreenRestoreStates.get(win);
          if (previous === undefined) {
            const props = win.getWindowProperties();
            sampledId = typeof props?.id === "number" ? props.id : undefined;
            previous = { rect: props.windowRect, maximized: this.isWindowMaximized(win) };
          }
          await win.maximize(window.MaximizePresentation.ENTER_IMMERSIVE);
          this.fullscreenRestoreStates.set(win, previous);
          if (isAbility) {
            beforeRun?.();
            await win.setTitleAndDockHoverShown(false, false);
          }
        } else {
          const previous = this.fullscreenRestoreStates.get(win);
          const savedPreMax = previous?.maximized ? this.preMaximizeRects.get(win) : undefined;
          await win.recover();
          this.fullscreenRestoreStates.delete(win);
          beforeRun?.();
          if (previous?.maximized) {
            await win.maximize(window.MaximizePresentation.EXIT_IMMERSIVE);
            this.restorePreMaximizeRectIfAbsent(win, savedPreMax);
          } else if (previous && previous.rect.width > 0 && previous.rect.height > 0) {
            await win.resize(previous.rect.width, previous.rect.height);
            beforeRun?.();
            await win.moveWindowTo(previous.rect.left, previous.rect.top);
          }
          if (isAbility) {
            beforeRun?.();
            await win.setTitleAndDockHoverShown(true, true);
          }
        }
      } catch (error) {
        hilog.warn(
          DOMAIN,
          "WindowManager",
          "Freeform fullscreen transition (on=%{public}s) failed: %{public}s",
          String(on),
          String(error),
        );
        throw error as Error;
      }
    } else {
      try {
        await win.setWindowLayoutFullScreen(on);
        beforeRun?.();
        const systemBarApi = win as object as SystemBarEnableApi;
        if (
          deviceInfo.deviceType !== "2in1" &&
          typeof systemBarApi.setWindowSystemBarEnable === "function"
        ) {
          await systemBarApi.setWindowSystemBarEnable(on ? [] : ["status", "navigation"]);
        }
      } catch (error) {
        beforeRun?.();
        hilog.warn(
          DOMAIN,
          "WindowManager",
          "Fullscreen layout failed, trying window mode: %{public}s",
          String(error),
        );
        try {
          if (on) {
            await win.maximize(window.MaximizePresentation.ENTER_IMMERSIVE);
          } else {
            await win.recover();
          }
        } catch (fallbackError) {
          hilog.warn(
            DOMAIN,
            "WindowManager",
            "Fullscreen window mode fallback (on=%{public}s) failed: %{public}s",
            String(on),
            String(fallbackError),
          );
          throw fallbackError as Error;
        }
      }
    }
    return sampledId;
  }
}

/**
 * Defer a minimize/hide action until `WINDOW_ACTIVE` settles or `timeoutMs` elapses.
 *
 * When a status-bar tray menu closes, OHOS may restore focus to the application window
 * (`WINDOW_ACTIVE` / `RequestSceneSessionActivation`), which races with an immediate
 * `minimize()` or `hideAbility()` and pops the window back to the foreground.
 */
export function runAfterWindowActiveOrTimeout(
  win: window.Window | undefined,
  tag: string,
  action: () => Promise<void>,
  timeoutMs: number = 50,
): Promise<void> {
  const invoke = async (): Promise<void> => {
    try {
      await action();
    } catch (err) {
      hilog.warn(DOMAIN, "WindowManager", "%{public}s failed: %{public}s", tag, String(err));
      throw err instanceof Error ? err : new Error(String(err));
    }
  };
  if (!win) {
    hilog.warn(DOMAIN, "WindowManager", "%{public}s: window unavailable, running directly", tag);
    return invoke();
  }
  return new Promise<void>((resolve, reject) => {
    let consumed = false;
    let timer: number | undefined;
    const cleanup = (): void => {
      if (timer !== undefined) {
        clearTimeout(timer);
        timer = undefined;
      }
      try {
        win.off("windowEvent", onWindowEvent);
      } catch {}
    };
    const run = (): void => {
      if (consumed) {
        return;
      }
      consumed = true;
      cleanup();
      hilog.info(DOMAIN, "WindowManager", "%{public}s: executing (settled)", tag);
      void invoke().then(
        (): void => resolve(),
        (err: Error): void => reject(err),
      );
    };
    const onWindowEvent = (eventType: window.WindowEventType): void => {
      if (!consumed && eventType === window.WindowEventType.WINDOW_ACTIVE) {
        hilog.info(DOMAIN, "WindowManager", "%{public}s: WINDOW_ACTIVE fired", tag);
        run();
      }
    };
    try {
      win.on("windowEvent", onWindowEvent);
    } catch {
      hilog.warn(
        DOMAIN,
        "WindowManager",
        "%{public}s: windowEvent unsupported, running directly",
        tag,
      );
      void invoke().then(
        (): void => resolve(),
        (err: Error): void => reject(err),
      );
      return;
    }
    hilog.info(
      DOMAIN,
      "WindowManager",
      "%{public}s: waiting for WINDOW_ACTIVE (%{public}dms fallback)",
      tag,
      timeoutMs,
    );
    timer = setTimeout(run, timeoutMs);
  });
}

/** API 20 requires an opaque inactive color; composite against the window's theme. */
export function inactiveContainerColor(win: window.Window, color: number): string {
  const alpha = (color >>> 24) / 255;
  let background = 0xff000000;
  if (alpha < 1) {
    try {
      background =
        win
          .getUIContext()
          .getHostContext()
          ?.resourceManager.getColorSync($r("sys.color.comp_background_primary").id) ?? background;
    } catch (error) {
      hilog.warn(
        DOMAIN,
        "WindowManager",
        "Inactive window theme lookup failed: %{public}s",
        String(error),
      );
    }
  }
  const red = Math.round(
    ((color >>> 16) & 255) * alpha + ((background >>> 16) & 255) * (1 - alpha),
  );
  const green = Math.round(
    ((color >>> 8) & 255) * alpha + ((background >>> 8) & 255) * (1 - alpha),
  );
  const blue = Math.round((color & 255) * alpha + (background & 255) * (1 - alpha));
  return (
    "#" + ((0xff000000 | (red << 16) | (green << 8) | blue) >>> 0).toString(16).padStart(8, "0")
  );
}

/** Apply system-provided window decoration visibility on a UIAbility or unmanaged window. */
export function applySystemWindowDecorations(
  win: window.Window,
  decorations: boolean,
  allowUnsupported: boolean = false,
): void {
  try {
    win.setWindowDecorVisible(decorations);
  } catch (err) {
    if (!allowUnsupported || (err as BusinessError).code !== 801) {
      throw err as Error;
    }
    return;
  }
  if (deviceInfo.sdkApiVersion >= 14) {
    try {
      win.setWindowTitleButtonVisible(decorations, decorations, decorations);
    } catch (err) {
      hilog.warn(
        DOMAIN,
        "WindowManager",
        "applySystemWindowDecorations setWindowTitleButtonVisible failed: %{public}s",
        String(err),
      );
    }
  }
}
