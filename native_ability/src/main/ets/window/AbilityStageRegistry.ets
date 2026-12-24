import { window } from "@kit.ArkUI";
import { common } from "@kit.AbilityKit";
import { deviceInfo } from "@kit.BasicServicesKit";
import { hilog } from "@kit.PerformanceAnalysisKit";
import { DOMAIN } from "../helper/constants";

// Enum of window kinds. All UIAbility windows are equal, no primary/subordinate distinction.
export enum WindowKind {
  UIAbility, // All UIAbility main windows (id=0 or id>0, equivalent)
  Float, // Float sub-window created by windowStage.createSubWindow
}

export interface StageWindowHandlers {
  createFocusListener: (
    win: window.Window,
    isStageActive: () => boolean,
  ) => (eventType: window.WindowEventType) => void;
  createCloseListener: (win: window.Window, isStageActive: () => boolean) => () => Promise<boolean>;
  onDetachWindow?: (win: window.Window) => void;
}

export interface UnregisterStageResult {
  removed: boolean;
  promotedWindowId?: number;
  promotedContext?: common.UIAbilityContext;
  removedWindow?: window.Window;
}

/**
 * Cohesive owner for all `UIAbility` (`NativeAbility` & `NativeWindowAbility`)
 * WindowStage, UIAbilityContext, and stage-window listener state.
 */
export class AbilityStageRegistry {
  private readonly activeAbilityStages: Set<window.WindowStage> = new Set();
  private readonly stageContexts: WeakMap<window.WindowStage, common.UIAbilityContext> =
    new WeakMap();
  private readonly stageMainWindows: WeakMap<window.WindowStage, window.Window> = new WeakMap();
  private readonly uiAbilityStages: Map<number, window.WindowStage> = new Map();
  private readonly uiAbilityContexts: Map<number, common.UIAbilityContext> = new Map();
  private readonly stageCloseListeners: Map<window.Window, () => Promise<boolean>> = new Map();
  private readonly stageWindowFocusListeners: Map<
    window.Window,
    (event: window.WindowEventType) => void
  > = new Map();
  private primaryWindowId: number = 0;
  private focusedStageWindowId: number = -1;

  registerStage(
    windowId: number,
    windowStage: window.WindowStage,
    context: common.UIAbilityContext,
    handlers?: StageWindowHandlers,
  ): void {
    const wid = Number(windowId);
    this.activeAbilityStages.add(windowStage);
    this.stageContexts.set(windowStage, context);
    this.uiAbilityStages.set(wid, windowStage);
    this.uiAbilityContexts.set(wid, context);
    if (wid === 0) {
      this.primaryWindowId = 0;
    } else if (this.primaryWindowId < 0 || !this.isLiveStageId(this.primaryWindowId)) {
      this.primaryWindowId = wid;
    }
    if (!handlers) {
      try {
        this.stageMainWindows.set(windowStage, windowStage.getMainWindowSync());
      } catch {}
      return;
    }
    try {
      const mainWindow = windowStage.getMainWindowSync();
      this.detachStageWindowListeners(windowStage, handlers.onDetachWindow);
      this.stageMainWindows.set(windowStage, mainWindow);
      const isStageActive = (): boolean => this.activeAbilityStages.has(windowStage);
      const focusHandler = handlers.createFocusListener(mainWindow, isStageActive);
      mainWindow.on("windowEvent", focusHandler);
      this.stageWindowFocusListeners.set(mainWindow, focusHandler);
      if (deviceInfo.sdkApiVersion >= 15 && !this.stageCloseListeners.has(mainWindow)) {
        const closeHandler = handlers.createCloseListener(mainWindow, isStageActive);
        try {
          mainWindow.on("windowWillClose", closeHandler);
          this.stageCloseListeners.set(mainWindow, closeHandler);
        } catch (error) {
          hilog.warn(
            DOMAIN,
            "WindowManager",
            "Could not intercept window close: %{public}s",
            String(error),
          );
        }
      }
    } catch (e) {
      hilog.warn(
        DOMAIN,
        "WindowManager",
        "Failed to register focus tracking for id=%{public}d: %{public}s",
        wid,
        String(e),
      );
    }
  }

  private resolveStageWindow(stage: window.WindowStage): window.Window | undefined {
    const cached = this.stageMainWindows.get(stage);
    if (cached !== undefined) {
      return cached;
    }
    try {
      return stage.getMainWindowSync();
    } catch {
      return undefined;
    }
  }

  private detachStageWindowListeners(
    stage: window.WindowStage,
    onDetachWindow?: (win: window.Window) => void,
  ): void {
    const win = this.resolveStageWindow(stage);
    if (win === undefined) {
      return;
    }
    const focus = this.stageWindowFocusListeners.get(win);
    this.stageWindowFocusListeners.delete(win);
    if (focus !== undefined) {
      try {
        win.off("windowEvent", focus);
      } catch {}
    }
    const close = this.stageCloseListeners.get(win);
    this.stageCloseListeners.delete(win);
    if (close !== undefined) {
      try {
        win.off("windowWillClose", close);
      } catch {}
    }
    try {
      onDetachWindow?.(win);
    } catch {}
  }

  unregisterStage(
    windowId: number,
    expectedStage: window.WindowStage | undefined,
    onCancelDeferredForStage: (stage: window.WindowStage) => void,
    onCancelUnownedDeferred: () => void,
    onDetachWindow?: (win: window.Window) => void,
    isEligibleStage?: (windowId: number) => boolean,
  ): UnregisterStageResult {
    const wid = Number(windowId);
    const currentStage = this.uiAbilityStages.get(wid);
    if (expectedStage !== undefined && currentStage !== expectedStage) {
      onCancelDeferredForStage(expectedStage);
      if (this.activeAbilityStages.delete(expectedStage)) {
        this.detachStageWindowListeners(expectedStage, onDetachWindow);
      }
      this.stageMainWindows.delete(expectedStage);
      return { removed: false };
    }
    const targetStage = expectedStage ?? currentStage;
    let removedWindow: window.Window | undefined;
    if (targetStage !== undefined) {
      removedWindow = this.resolveStageWindow(targetStage);
      onCancelDeferredForStage(targetStage);
      this.activeAbilityStages.delete(targetStage);
      this.detachStageWindowListeners(targetStage, onDetachWindow);
      this.stageMainWindows.delete(targetStage);
    }
    this.uiAbilityStages.delete(wid);
    this.uiAbilityContexts.delete(wid);
    if (this.focusedStageWindowId === wid) {
      this.focusedStageWindowId = -1;
    }
    let promotedWindowId: number | undefined;
    let promotedContext: common.UIAbilityContext | undefined;
    if (wid === 0 || wid === this.primaryWindowId) {
      const survivor = this.selectSurvivorWindowId(undefined, isEligibleStage);
      if (survivor !== undefined) {
        this.primaryWindowId = survivor;
        promotedWindowId = survivor;
        promotedContext = this.uiAbilityContexts.get(survivor);
      } else {
        this.primaryWindowId = -1;
        if (wid === 0) {
          onCancelUnownedDeferred();
        }
      }
    }
    return { removed: true, promotedWindowId, promotedContext, removedWindow };
  }

  isStageCurrent(windowId: number, expectedStage?: window.WindowStage): boolean {
    const wid = Number(windowId);
    const stage = this.uiAbilityStages.get(wid);
    if (stage === undefined) {
      return false;
    }
    return expectedStage === undefined || stage === expectedStage;
  }

  private isLiveStageId(windowId: number): boolean {
    const stage = this.uiAbilityStages.get(windowId);
    return stage !== undefined && this.activeAbilityStages.has(stage);
  }

  noteStageFocus(windowId: number): void {
    this.focusedStageWindowId = Number(windowId);
  }

  setPrimaryWindowId(windowId: number): void {
    this.primaryWindowId = Number(windowId);
  }

  getPrimaryWindowId(): number {
    return this.primaryWindowId;
  }

  getPrimaryStage(): window.WindowStage | undefined {
    if (this.primaryWindowId < 0) {
      return undefined;
    }
    return this.getStage(this.primaryWindowId);
  }

  getPrimaryContext(): common.UIAbilityContext | undefined {
    if (this.primaryWindowId < 0) {
      return undefined;
    }
    return this.getContext(this.primaryWindowId);
  }

  getPrimaryWindow(): window.Window | undefined {
    if (this.primaryWindowId < 0) {
      return undefined;
    }
    return this.getMainWindow(this.primaryWindowId);
  }

  getLiveStageIds(): number[] {
    const ids: number[] = [];
    for (const wid of this.uiAbilityStages.keys()) {
      if (this.isLiveStageId(wid)) {
        ids.push(wid);
      }
    }
    ids.sort((a, b) => a - b);
    return ids;
  }

  hasLiveStages(): boolean {
    return this.getLiveStageIds().length > 0;
  }

  selectSurvivorWindowId(
    excludeWindowId?: number,
    isEligible?: (windowId: number) => boolean,
  ): number | undefined {
    const exclude = excludeWindowId !== undefined ? Number(excludeWindowId) : undefined;
    const eligible = (wid: number): boolean => isEligible === undefined || isEligible(wid);
    if (
      this.focusedStageWindowId >= 0 &&
      this.focusedStageWindowId !== exclude &&
      this.isLiveStageId(this.focusedStageWindowId) &&
      eligible(this.focusedStageWindowId)
    ) {
      return this.focusedStageWindowId;
    }
    const live = this.getLiveStageIds().filter(
      (wid: number): boolean => wid !== exclude && eligible(wid),
    );
    return live.length > 0 ? live[0] : undefined;
  }

  isUIAbilityMainWindow(windowId: number, windowKinds: Map<number, WindowKind>): boolean {
    const wid = Number(windowId);
    return windowKinds.get(wid) === WindowKind.UIAbility;
  }

  isUIAbilityWindow(
    win: window.Window,
    windowKinds: Map<number, WindowKind>,
    hintWindowId?: number,
  ): boolean {
    if (hintWindowId !== undefined && hintWindowId > 0) {
      const wid = Number(hintWindowId);
      if (this.isUIAbilityMainWindow(wid, windowKinds)) {
        const stageWin = this.getMainWindow(wid);
        if (stageWin === undefined || stageWin === win) {
          return true;
        }
      }
    }
    for (const stage of this.activeAbilityStages) {
      try {
        if (stage.getMainWindowSync() === win) {
          return true;
        }
      } catch {}
    }
    return false;
  }

  findStageWindowId(win: window.Window): number | undefined {
    for (const pair of this.uiAbilityStages.entries()) {
      try {
        if (pair[1].getMainWindowSync() === win) {
          return pair[0];
        }
      } catch {}
    }
    return undefined;
  }

  hasStage(windowId: number): boolean {
    return this.uiAbilityStages.has(Number(windowId));
  }

  getStage(windowId: number): window.WindowStage | undefined {
    return this.uiAbilityStages.get(Number(windowId));
  }

  getContext(windowId: number): common.UIAbilityContext | undefined {
    return this.uiAbilityContexts.get(Number(windowId));
  }

  getContextForStage(stage: window.WindowStage): common.UIAbilityContext | undefined {
    return this.stageContexts.get(stage);
  }

  getContextForWindow(win: window.Window): common.UIAbilityContext | undefined {
    for (const stage of this.activeAbilityStages) {
      if (this.resolveStageWindow(stage) === win) {
        return this.stageContexts.get(stage);
      }
    }
    return undefined;
  }

  deleteContext(windowId: number): void {
    this.uiAbilityContexts.delete(Number(windowId));
  }

  getMainWindow(windowId: number): window.Window | undefined {
    const wid = Number(windowId);
    const stage = this.uiAbilityStages.get(wid);
    if (!stage) {
      return undefined;
    }
    try {
      return stage.getMainWindowSync();
    } catch (e) {
      hilog.warn(
        DOMAIN,
        "WindowManager",
        "Failed to get UIAbility main window %{public}d: %{public}s",
        wid,
        String(e),
      );
      return undefined;
    }
  }

  getStageIds(): number[] {
    return Array.from(this.uiAbilityStages.keys());
  }
}
