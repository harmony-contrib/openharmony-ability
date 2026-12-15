import { MenuItemData, PredefinedType, AboutMetadataData } from "./menu_types";
import window from "@ohos.window";
import common from "@ohos.app.ability.common";
import { Want } from "@kit.AbilityKit";
import { hilog } from "@kit.PerformanceAnalysisKit";
import {
  WindowManager,
  DOMAIN,
  MAIN_WINDOW_ID,
  getWindowEditTarget,
  menuKeyForWindow,
} from "@ohos-rs/ability";

const windowExecutors: Map<string, PredefinedActionExecutor> = new Map();

export function registerWindowMenuExecutor(
  win: window.Window,
  executor: PredefinedActionExecutor,
): () => void {
  const key = menuKeyForWindow(win);
  windowExecutors.set(key, executor);
  return (): void => {
    if (windowExecutors.get(key) === executor) windowExecutors.delete(key);
  };
}

interface TargetWindow {
  win: window.Window | null;
  windowId: number;
}

export function getPredefinedActionExecutor(
  targetWindow?: window.Window,
): PredefinedActionExecutor | null {
  if (targetWindow !== undefined) {
    return windowExecutors.get(menuKeyForWindow(targetWindow)) ?? null;
  }
  const manager = WindowManager.getInstance();
  const target =
    manager.getLastInteractedWindow() ??
    manager.getFocusedWindow() ??
    manager.getWindow(MAIN_WINDOW_ID);
  return (target ? windowExecutors.get(menuKeyForWindow(target)) : undefined) ?? null;
}

export class PredefinedActionExecutor {
  private win: window.Window | null = null;
  private context: common.UIAbilityContext | null = null;
  private exitFn: (code: number) => void | Promise<void>;
  private showAboutFn: ((metadata: AboutMetadataData) => void) | null = null;

  constructor(exitFn: (code: number) => void | Promise<void>) {
    this.exitFn = exitFn;
  }

  setWindow(win: window.Window): void {
    this.win = win;
  }

  setContext(context: common.UIAbilityContext): void {
    this.context = context;
  }

  setShowAboutFn(fn: (metadata: AboutMetadataData) => void): void {
    this.showAboutFn = fn;
  }

  /** Hide the target window's owning Ability; other Abilities retain their state. */
  private async hideAbility(targetWin?: window.Window): Promise<void> {
    const win = targetWin ?? this.win ?? undefined;
    let owningContext: common.UIAbilityContext | undefined =
      win === this.win ? (this.context ?? undefined) : undefined;
    if (owningContext === undefined && win !== undefined) {
      try {
        const hostCtx = win.getUIContext().getHostContext() as common.UIAbilityContext | undefined;
        if (hostCtx !== undefined && hostCtx !== null) {
          owningContext = hostCtx;
        }
      } catch {}
    }
    if (owningContext === undefined) {
      owningContext = this.context ?? undefined;
    }
    await WindowManager.getInstance().hideAbility(win, owningContext);
  }

  /**
   * Restore the Ability (app) from background.
   * Called when user clicks the tray icon to bring the app back to foreground.
   * Uses startAbility() to bring the hidden Ability back to front.
   */
  async showAbility(): Promise<void> {
    if (!this.context) {
      hilog.warn(DOMAIN, "Menu", "showAbility: context not set");
      throw new Error("showAbility: Ability context is unavailable");
    }
    try {
      const bundleName = this.context.abilityInfo.bundleName;
      const abilityName = this.context.abilityInfo.name;
      const want: Want = { bundleName, abilityName };
      await this.context.startAbility(want);
    } catch (e) {
      hilog.warn(DOMAIN, "Menu", "showAbility failed: %{public}s", String(e));
      throw e instanceof Error ? e : new Error(String(e));
    }
  }

  /**
   * Restore all windows to foreground.
   * Used by showAll and bringAllToFront predefined actions.
   * On OHOS these are semantically equivalent (unlike macOS where they differ).
   */
  private async restoreAll(): Promise<void> {
    let firstError: Error | undefined = undefined;
    // 1. Restore Ability from hidden/background state
    try {
      await this.showAbility();
    } catch (e) {
      firstError = e instanceof Error ? e : new Error(String(e));
    }

    // 2. Show all windows (restore from minimized state)
    try {
      const wm = WindowManager.getInstance();
      for (const id of wm.getAllWindowIds()) {
        const w = wm.getWindow(id);
        if (w) {
          try {
            await w.showWindow();
          } catch (e) {
            hilog.warn(
              DOMAIN,
              "Menu",
              "showWindow failed for window %{public}d: %{public}s",
              id,
              String(e),
            );
            firstError = firstError ?? (e instanceof Error ? e : new Error(String(e)));
          }
        }
      }
    } catch (e) {
      hilog.warn(DOMAIN, "Menu", "restoreAll window iteration failed: %{public}s", String(e));
      firstError = firstError ?? (e instanceof Error ? e : new Error(String(e)));
    }
    if (firstError !== undefined) {
      throw firstError;
    }
  }

  /**
   * Get the target window for window-level operations (Minimize, CloseWindow).
   *
   * Strategy depends on call source:
   * - Window Menu Bar (targetWindowId has value): Use the menu's parent window directly
   * - Tray Menu (targetWindowId is undefined): Use lastUserInteractedWindow (onTouch-based)
   *
   * Fallback chain:
   * 1. targetWindowId (if provided) — Window Menu Bar path
   * 2. WindowManager.getLastInteractedWindow() — last physically touched window (Tray path)
   * 3. Main window (this.win) — final fallback
   */
  private getTargetWindow(targetWindowId?: number): TargetWindow {
    const wm = WindowManager.getInstance();

    if (targetWindowId === MAIN_WINDOW_ID) {
      const managedId = this.win ? wm.findManagedWindowId(this.win) : undefined;
      return { win: this.win, windowId: managedId ?? MAIN_WINDOW_ID };
    }
    // Strategy 1: Use targetWindowId if provided (Window Menu Bar path)
    if (targetWindowId !== undefined && targetWindowId > 0) {
      const win = wm.getWindow(targetWindowId);
      if (win) {
        hilog.info(DOMAIN, "Menu", "Using targetWindowId: %{public}d", targetWindowId);
        return { win, windowId: targetWindowId };
      }
    }

    // Strategy 2: Use lastUserInteractedWindow (onTouch-based window targeting)
    // Unlike WINDOW_ACTIVE, onTouch is immune to cascade broadcasts and system events
    const lastInteracted = wm.getLastInteractedWindow();
    if (lastInteracted) {
      const lastInteractedId = wm.getUserInteractedWindowId();
      hilog.info(DOMAIN, "Menu", "Using lastUserInteractedWindow: id=%{public}d", lastInteractedId);
      return { win: lastInteracted, windowId: lastInteractedId };
    }

    // Strategy 3: Fallback to main window
    hilog.info(DOMAIN, "Menu", "Using main window fallback");
    const fallbackManagedId = this.win ? wm.findManagedWindowId(this.win) : undefined;
    return { win: this.win, windowId: fallbackManagedId ?? MAIN_WINDOW_ID };
  }

  /**
   * Minimize the target window (macOS-like: window-level operation).
   * - Window Menu Bar: minimize the menu's parent window (targetWindowId provided)
   * - Tray Menu: minimize the last focused window (targetWindowId undefined)
   */
  private async minimizeWindow(target: TargetWindow): Promise<void> {
    const win = target.win;
    const windowId = target.windowId;
    if (!win) {
      return;
    }

    const manager = WindowManager.getInstance();
    const managedId = manager.findManagedWindowId(win) ?? windowId;
    if (managedId > 0 && !manager.getDecorationFlag(managedId, "minimizable")) {
      return;
    }
    await manager.minimizeTargetWindow(win, managedId);
  }

  /**
   * Close the target window (macOS-like: window-level operation).
   * - Sub-window (id > 0): notify Rust + destroyWindow via WindowManager
   * - Main window (id = 0): hideAbility() — cannot destroy main window (WindowStage becomes invalid)
   *
   * Target determination:
   * - Window Menu Bar: close the menu's parent window (targetWindowId provided)
   * - Tray Menu: close the last focused window (targetWindowId undefined)
   */
  private async closeWindow(target: TargetWindow): Promise<void> {
    const win = target.win;
    const windowId = target.windowId;
    if (!win) {
      return;
    }

    const isSubWindow = windowId > 0;
    const wm = WindowManager.getInstance();

    if (isSubWindow) {
      // Sub-window: honor closable flag and close-request veto before notifying/destroying.
      if (!wm.getDecorationFlag(windowId, "closable")) {
        return;
      }
      if (!wm.isWindowDestroying(windowId)) {
        if (wm.requestWindowClose(windowId, win)) {
          return;
        }
        wm.notifyWindowCloseRequested(windowId);
      }
      try {
        await wm.closeWindow(windowId);
      } catch (e) {
        hilog.warn(DOMAIN, "Menu", "Close sub-window failed: %{public}s", String(e));
        throw e instanceof Error ? e : new Error(String(e));
      }
    } else if (!wm.isUIAbilityWindow(win)) {
      // Component sub-window using local windowId 0 that is not the Ability main window.
      if (wm.requestWindowClose(0, win)) {
        return;
      }
      try {
        await win.destroyWindow();
      } catch (e) {
        hilog.warn(DOMAIN, "Menu", "Close component window failed: %{public}s", String(e));
        throw e instanceof Error ? e : new Error(String(e));
      }
    } else {
      // Main window: hideAbility (cannot destroyWindow as WindowStage becomes invalid)
      await this.hideAbility(win);
    }
  }

  async execute(
    type: PredefinedType,
    aboutMetadata?: AboutMetadataData,
    targetWindowId?: number,
  ): Promise<void> {
    try {
      // Resolve target window for window operations
      // getTargetWindow() handles both Menu Bar (targetWindowId provided) and Tray (undefined → lastUserInteractedWindow)
      const target = this.getTargetWindow(targetWindowId);
      const win = target.win;
      const resolvedWindowId = target.windowId;

      hilog.info(
        DOMAIN,
        "Menu",
        "[TrayCopyDiag] T1 execute type=%{public}s targetWindowIdParam=%{public}s resolvedWindowId=%{public}d",
        String(type),
        targetWindowId === undefined ? "undefined(tray)" : String(targetWindowId),
        resolvedWindowId,
      );

      // Delegate editing actions to the window's registered WindowEditTarget (if any).
      const editTarget = getWindowEditTarget(win);

      switch (type) {
        case "copy":
          await editTarget?.copy();
          break;
        case "cut":
          await editTarget?.cut();
          break;
        case "paste":
          await editTarget?.paste();
          break;
        case "selectAll":
          await editTarget?.selectAll();
          break;
        case "undo":
          await editTarget?.undo();
          break;
        case "redo":
          await editTarget?.redo();
          break;
        case "minimize":
          await this.minimizeWindow(target);
          break;
        case "hide":
          // Hide this menu's owning Ability.
          await this.hideAbility();
          break;
        case "close":
          // Close the target window — equivalent to macOS Cmd+W (window-level)
          await this.closeWindow(target);
          break;
        case "maximize":
          if (!win) throw new Error("Maximize target window is unavailable");
          await WindowManager.getInstance().maximizeWindow(resolvedWindowId, { window: win });
          break;
        case "fullscreen": {
          // Delegate to WindowManager.setFullscreen so predefined fullscreen
          // matches the window-API (WindowPlugin set-fullscreen) behaviour:
          // desktop maximize(ENTER_IMMERSIVE) + hide title bar/Dock hover,
          // mobile layout fullscreen + hide system bars, serializeOp-guarded,
          // and the Tauri menubar hides via MW-5 callbacks (centralized in
          // WindowManager.setFullscreen). The previous inline version only did
          // a bare immersive maximize on desktop — the system title bar / Dock
          // stayed visible, diverging from set_fullscreen().
          if (!win) throw new Error("Fullscreen target window is unavailable");
          await WindowManager.getInstance().setFullscreenAsync(resolvedWindowId, true, {
            window: win,
          });
          break;
        }
        case "recover": {
          // Exit via the same dual-path (desktop recover() + restore title
          // bar/Dock hover; mobile exit layout fullscreen + restore system
          // bars; menubar restored via MW-5 callbacks). Harmless when the
          // window is not fullscreen — the desktop recover() also serves the
          // plain un-maximize case.
          if (!win) throw new Error("Recover target window is unavailable");
          await WindowManager.getInstance().setFullscreenAsync(resolvedWindowId, false, {
            window: win,
          });
          break;
        }
        case "quit":
          await this.exitFn(0);
          break;
        case "hideOthers":
          break;
        case "showAll":
        case "bringAllToFront":
          await this.restoreAll();
          break;
        case "about":
          this.showAboutFn?.(aboutMetadata ?? ({} as AboutMetadataData));
          break;
        case "restore":
          break;
      }
    } catch (e) {
      hilog.warn(
        DOMAIN,
        "Menu",
        "execute(%{public}s) unhandled error: %{public}s",
        String(type),
        String(e),
      );
      throw e instanceof Error ? e : new Error(String(e));
    }
  }
}

export class MenuManager {
  private executor: PredefinedActionExecutor;
  private emitMenuEventFn: (menuId: string, windowId?: string) => void;
  private currentWindowId: string = "main";

  constructor(
    executor: PredefinedActionExecutor,
    emitMenuEventFn: (menuId: string, windowId?: string) => void,
  ) {
    this.executor = executor;
    this.emitMenuEventFn = emitMenuEventFn;
  }

  handleItemClick(item: MenuItemData, windowId: string = this.currentWindowId): void {
    hilog.info(
      DOMAIN,
      "Menu",
      "handleItemClick ENTER id=%{public}s type=%{public}s predefinedType=%{public}s",
      item.id,
      item.type,
      item.predefinedType ?? "none",
    );
    if (item.type === "predefined" && item.predefinedType) {
      this.executor
        .execute(
          item.predefinedType,
          item.aboutMetadata,
          windowId === "main" ? MAIN_WINDOW_ID : Number(windowId),
        )
        .catch((e: Error): void => {
          hilog.warn(
            DOMAIN,
            "Menu",
            "handleItemClick execute(%{public}s) failed: %{public}s",
            String(item.predefinedType),
            String(e),
          );
        });
    } else {
      this.emitMenuEventFn(item.id, windowId);
    }
  }
}
