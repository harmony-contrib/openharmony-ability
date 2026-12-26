import { window, UIContext } from "@kit.ArkUI";
import { FrameNode } from "@ohos.arkui.node";
import { common } from "@kit.AbilityKit";
import pointer from "@ohos.multimodalInput.pointer";
import { hilog } from "@kit.PerformanceAnalysisKit";
import { BusinessError, deviceInfo } from "@kit.BasicServicesKit";
import { getMenuBarPort } from "../components/MenuBarRegistry";
import { windowTitleBarNodeId } from "../components/WindowTitleBar";
import { DOMAIN, MAIN_WINDOW_ID } from "../helper/constants";
import { clearWindowNativeMouseTracked } from "../helper/cursor_feed";
import { BridgeHostRegistry } from "../bridge/BridgeHost";
import { SessionTeardown } from "../ability/SessionTeardown";
import { BridgeSurfaceRegion, SubWindowOptions } from "../ability/type";
import {
  WindowAvoidAreaEventWrap,
  WindowEventHub,
  WindowFocusEventWrap,
  WindowRectEventWrap,
} from "./WindowEventTypes";
import { WindowAttachmentRegistry } from "./WindowAttachmentRegistry";
import {
  cloneRect,
  cloneWindowRectSnapshot,
  measureFloatTitleBarHeightPx,
  readWindowRectSnapshot,
  shouldEmitWindowRectLayoutRefresh,
  undefinedRectChangeReason,
} from "./WindowRectSampler";
import {
  WindowModeResolver,
  applySystemWindowDecorations,
  inactiveContainerColor,
  runAfterWindowActiveOrTimeout,
} from "./WindowModeResolver";
import { AbilityStageRegistry, StageWindowHandlers, WindowKind } from "./AbilityStageRegistry";
import { ManagedWindowCreator, WindowEntry, WindowOwner } from "./ManagedWindowCreator";

export interface WindowOperationOptions {
  window?: window.Window;
  beforeRun?: () => void;
}

export interface WindowRestoreOptions extends WindowOperationOptions {
  onlyIfMinimized?: boolean;
  focus?: boolean;
}

interface CloseListenerEntry {
  win: window.Window;
  listener: () => Promise<boolean>;
}

type CloseRequestInterceptor = (windowId: number, targetWindow?: window.Window) => boolean;

interface CloseRequestInterceptorEntry {
  handler: CloseRequestInterceptor;
  sessionId?: string;
}

function formatCloseError(error: Object | null | undefined): string {
  try {
    return String(error);
  } catch {
    return "<unformattable error>";
  }
}

export class WindowManager {
  private static instance: WindowManager | null = null;
  private context: common.UIAbilityContext;
  private readonly stages: AbilityStageRegistry = new AbilityStageRegistry();
  private readonly modeResolver: WindowModeResolver = new WindowModeResolver();
  private readonly attachments: WindowAttachmentRegistry = new WindowAttachmentRegistry();
  private readonly events: WindowEventHub = new WindowEventHub();
  private readonly creator: ManagedWindowCreator;

  private windows: Map<number, WindowEntry> = new Map();
  private closeInterceptors: Set<CloseRequestInterceptorEntry> = new Set();
  private closeListeners: Map<number, CloseListenerEntry> = new Map();
  private mainWindowRectSubscribed: WeakSet<window.Window> = new WeakSet();

  private transparentFlags: Map<number, boolean> = new Map();
  private windowKinds: Map<number, WindowKind> = new Map();
  private windowOpQueues: WeakMap<window.Window, Promise<void>> = new WeakMap();

  private lastFocusedWindow: window.Window | null = null;
  private lastFocusedWindowId: number = -1;
  private lastUserInteractedWindowId: number = -1;
  private lastUserInteractedWindowObj: window.Window | null = null;
  private terminatingAbilityWindows: Set<number> = new Set();

  private constructor(context: common.UIAbilityContext) {
    this.context = context;
    this.creator = new ManagedWindowCreator({
      supportsSubWindowOptions: deviceInfo.sdkApiVersion >= 12,
      getFallbackContext: (): common.UIAbilityContext => this.context,
      getStage: (windowId: number): window.WindowStage | undefined =>
        this.stages.getStage(windowId),
      getStageContext: (windowId: number): common.UIAbilityContext | undefined =>
        this.stages.getContext(windowId),
      getPrimaryStage: (): window.WindowStage | undefined => this.stages.getPrimaryStage(),
      getPrimaryContext: (): common.UIAbilityContext | undefined => this.stages.getPrimaryContext(),
      findStageContext: (stage: window.WindowStage): common.UIAbilityContext | undefined =>
        this.stages.getContextForStage(stage),
      hasStage: (windowId: number): boolean => this.stages.hasStage(windowId),
      hasWindow: (windowId: number): boolean => this.windows.has(windowId),
      getWindow: (windowId: number): window.Window | undefined => this.getWindow(windowId),
      getWindowEntry: (windowId: number): WindowEntry | undefined => this.windows.get(windowId),
      isWindowDestroying: (windowId: number): boolean => this.isWindowDestroying(windowId),
      registerWindowEntry: (windowId: number, entry: WindowEntry): void => {
        this.windows.set(windowId, entry);
        if (!this.windowKinds.has(windowId)) {
          this.windowKinds.set(windowId, WindowKind.Float);
        }
      },
      isUIAbilityMainWindow: (windowId: number): boolean => this.isUIAbilityMainWindow(windowId),
      isUIAbilityWindow: (win: window.Window, hintWindowId?: number): boolean =>
        this.isUIAbilityWindow(win, hintWindowId),
      getFocusedWindow: (): window.Window | null => this.getFocusedWindow(),
      getLastFocusedWindowId: (): number => this.lastFocusedWindowId,
      registerUIAbilityStage: (
        windowId: number,
        stage: window.WindowStage,
        ctx: common.UIAbilityContext,
        transparent: boolean,
        trackWindow: boolean,
      ): void => this.registerUIAbilityStage(windowId, stage, ctx, transparent, trackWindow),
      clearWindowState: (windowId: number): void => this.clearWindowState(windowId),
      terminateAbilityWindow: (windowId: number, cleanupAfter: boolean): Promise<void> =>
        this.terminateAbilityWindow(windowId, cleanupAfter),
      destroyFloatingWindow: (windowId: number): Promise<void> =>
        this.destroyFloatingWindow(windowId),
      registerUIContext: (windowId: number, ctx: UIContext): void =>
        this.registerUIContext(windowId, ctx),
      registerEntryFocusTracking: (
        win: window.Window,
        windowId: number,
        entry: WindowEntry,
      ): void => this.registerEntryFocusTracking(win, windowId, entry),
      registerEntryCloseListener: (
        win: window.Window,
        windowId: number,
        entry: WindowEntry,
      ): void => this.registerEntryCloseListener(win, windowId, entry),
      onSystemWindowRecover: (win: window.Window): boolean => this.onSystemWindowRecover(win),
      hasRectChangeListeners: (): boolean => this.events.rectChange.size > 0,
      emitRectChange: (event: WindowRectEventWrap): void =>
        this.events.emit(this.events.rectChange, event),
      emitAvoidAreaChange: (event: WindowAvoidAreaEventWrap): void =>
        this.events.emit(this.events.avoidAreaChange, event),
      isWindowIntakePending: (windowId: number): boolean =>
        BridgeHostRegistry.isWindowIntakePending(windowId),
      markWindowIntakeComplete: (windowId: number): void =>
        BridgeHostRegistry.markWindowIntakeComplete(windowId),
      isWindowSessionActive: (sessionId: string | undefined, windowId: number): boolean =>
        sessionId === undefined || this.isSessionWindowActive(sessionId, windowId),
    });
    BridgeHostRegistry.onSessionWindowRangeClosing(
      (minWindowId: number, maxWindowId: number): void => {
        this.creator.releaseWindowIntakeRange(minWindowId, maxWindowId);
      },
    );
  }

  static init(context: common.UIAbilityContext): void {
    if (!WindowManager.instance) {
      hilog.info(DOMAIN, "WindowManager", "WindowManager initialized");
      WindowManager.instance = new WindowManager(context);
    } else if (!WindowManager.instance.stages.hasLiveStages()) {
      WindowManager.instance.context = context;
    }
  }

  static getInstance(): WindowManager {
    if (!WindowManager.instance) {
      hilog.error(DOMAIN, "WindowManager", "WindowManager not initialized");
      throw new Error("WindowManager not initialized");
    }
    return WindowManager.instance;
  }

  static tryGetInstance(): WindowManager | null {
    return WindowManager.instance;
  }

  getContext(): common.UIAbilityContext {
    return this.context;
  }

  getPrimaryWindowId(): number {
    return this.stages.getPrimaryWindowId();
  }

  getPrimaryWindow(): window.Window | undefined {
    return this.stages.getPrimaryWindow();
  }

  getPrimaryStage(): window.WindowStage | undefined {
    return this.stages.getPrimaryStage();
  }

  getPrimaryContext(): common.UIAbilityContext | undefined {
    const primaryContext = this.stages.getPrimaryContext();
    if (primaryContext !== undefined) {
      return primaryContext;
    }
    // No primary stage (primaryWindowId < 0): do not fall back to the stale last-known context.
    return this.stages.getPrimaryWindowId() < 0 ? undefined : this.context;
  }

  hasLiveUIAbilityWindows(): boolean {
    return this.stages
      .getLiveStageIds()
      .some((wid: number): boolean => !this.terminatingAbilityWindows.has(wid));
  }

  hasLiveUIAbilityWindowsExcluding(excludeWindowId: number): boolean {
    const exclude = Number(excludeWindowId);
    return this.stages
      .getLiveStageIds()
      .some((wid: number): boolean => wid !== exclude && !this.terminatingAbilityWindows.has(wid));
  }

  hasAnyUIAbilityStage(): boolean {
    return this.stages.getLiveStageIds().length > 0;
  }

  promotePrimaryStage(windowId: number): boolean {
    const wid = Number(windowId);
    if (wid < 0) {
      return false;
    }
    if (this.terminatingAbilityWindows.has(wid)) {
      hilog.warn(
        DOMAIN,
        "WindowManager",
        "promotePrimaryStage: stage id=%{public}d is terminating",
        wid,
      );
      return false;
    }
    if (!this.stages.getLiveStageIds().includes(wid)) {
      hilog.warn(
        DOMAIN,
        "WindowManager",
        "promotePrimaryStage: stage id=%{public}d is not live",
        wid,
      );
      return false;
    }
    const stage = this.stages.getStage(wid);
    const context = this.stages.getContext(wid);
    if (stage === undefined || context === undefined) {
      hilog.warn(
        DOMAIN,
        "WindowManager",
        "promotePrimaryStage: no live stage/context for id=%{public}d",
        wid,
      );
      return false;
    }
    this.stages.setPrimaryWindowId(wid);
    this.context = context;
    hilog.info(DOMAIN, "WindowManager", "Primary stage promoted: id=%{public}d", wid);
    return true;
  }

  selectSurvivorWindowId(excludeWindowId?: number): number | undefined {
    return this.stages.selectSurvivorWindowId(
      excludeWindowId,
      (wid: number): boolean => !this.terminatingAbilityWindows.has(wid),
    );
  }

  getAbilityContext(windowId: number): common.UIAbilityContext | undefined {
    const wid = Number(windowId);
    if (wid === 0) {
      return this.stages.getContext(0) ?? this.getPrimaryContext();
    }
    return this.isUIAbilityMainWindow(wid)
      ? this.stages.getContext(wid)
      : this.windows.get(wid)?.ownerContext;
  }

  getAbilityContextForWindow(win: window.Window): common.UIAbilityContext | undefined {
    for (const entry of this.windows.values()) {
      if (entry.window === win) {
        return entry.ownerContext;
      }
    }
    return this.stages.getContextForWindow(win);
  }

  // ─── Close Interception ───

  registerCloseRequestInterceptor(
    handler: CloseRequestInterceptor,
    sessionId?: string,
  ): () => void {
    const entry: CloseRequestInterceptorEntry = { handler, sessionId };
    this.closeInterceptors.add(entry);
    return (): void => {
      this.closeInterceptors.delete(entry);
    };
  }

  requestWindowClose(windowId: number, targetWindow?: window.Window): boolean {
    const win = targetWindow ?? this.getWindow(windowId);
    for (const entry of Array.from(this.closeInterceptors.values())) {
      if (!this.closeInterceptors.has(entry)) {
        continue;
      }
      if (
        entry.sessionId !== undefined &&
        windowId > 0 &&
        !BridgeHostRegistry.ownsManagedWindowId(entry.sessionId, windowId)
      ) {
        continue;
      }
      try {
        if (entry.handler(windowId, win)) {
          return true;
        }
      } catch (error) {
        hilog.warn(
          DOMAIN,
          "WindowManager",
          "Close interceptor failed for window %{public}d: %{public}s",
          windowId,
          formatCloseError(error),
        );
      }
    }
    return false;
  }

  private registerEntryCloseListener(
    win: window.Window,
    windowId: number,
    registeredEntry: WindowEntry,
  ): void {
    if (deviceInfo.sdkApiVersion < 15 || this.closeListeners.has(windowId)) {
      return;
    }
    const listener = async (): Promise<boolean> => {
      const current = this.windows.get(windowId);
      if (current !== registeredEntry || current.window !== win || current.destroying) {
        return false;
      }
      return this.requestWindowClose(windowId, win);
    };
    try {
      win.on("windowWillClose", listener);
      this.closeListeners.set(windowId, { win, listener });
    } catch (error) {
      hilog.warn(
        DOMAIN,
        "WindowManager",
        "Could not intercept window close: %{public}s",
        String(error),
      );
    }
  }

  private removeCloseListener(windowId: number): void {
    const saved = this.closeListeners.get(windowId);
    if (saved) {
      try {
        saved.win.off("windowWillClose", saved.listener);
      } catch (error) {
        hilog.warn(
          DOMAIN,
          "WindowManager",
          "Could not detach window close: %{public}s",
          String(error),
        );
      }
      this.closeListeners.delete(windowId);
    }
  }

  // ─── UIAbility Stage Lifecycle (delegated to AbilityStageRegistry) ───

  registerUIAbilityStage(
    windowId: number,
    windowStage: window.WindowStage,
    context: common.UIAbilityContext,
    transparent: boolean = false,
    trackWindow: boolean = true,
  ): void {
    const wid = Number(windowId);
    if (wid === 0) {
      this.context = context;
    }
    this.windowKinds.set(wid, WindowKind.UIAbility);
    this.transparentFlags.set(wid, transparent);
    this.terminatingAbilityWindows.delete(wid);
    hilog.info(
      DOMAIN,
      "WindowManager",
      "UIAbility stage registered: id=%{public}d transparent=%{public}s",
      wid,
      String(transparent),
    );
    let handlers: StageWindowHandlers | undefined;
    if (trackWindow) {
      handlers = {
        createFocusListener: (
          win: window.Window,
          isStageActive: () => boolean,
        ): ((eventType: window.WindowEventType) => void) => {
          return (eventType: window.WindowEventType): void => {
            if (!isStageActive()) {
              return;
            }
            this.handleWindowFocusEvent(win, wid, eventType);
          };
        },
        createCloseListener: (
          win: window.Window,
          isStageActive: () => boolean,
        ): (() => Promise<boolean>) => {
          return async (): Promise<boolean> => {
            if (!isStageActive()) {
              return false;
            }
            return this.requestWindowClose(wid, win);
          };
        },
        onDetachWindow: (win: window.Window): void => this.clearTrackedWindowIfMatches(win),
      };
    }
    this.stages.registerStage(wid, windowStage, context, handlers);
    const primaryCtx = this.stages.getPrimaryContext();
    if (primaryCtx !== undefined) {
      this.context = primaryCtx;
    }
  }

  isStageCurrent(windowId: number, expectedStage?: window.WindowStage): boolean {
    return this.stages.isStageCurrent(windowId, expectedStage);
  }

  /**
   * Unregisters a UIAbility stage. Returns the window id promoted to primary by this unregister
   * (when the unregistered stage was main or primary and another eligible survivor exists).
   */
  unregisterUIAbilityStage(
    windowId: number,
    expectedStage?: window.WindowStage,
  ): number | undefined {
    const wid = Number(windowId);
    this.terminatingAbilityWindows.delete(wid);
    const result = this.stages.unregisterStage(
      wid,
      expectedStage,
      (stage: window.WindowStage): void => this.creator.cancelDeferredForStage(stage),
      (): void => this.creator.cancelUnownedDeferred(),
      (win: window.Window): void => this.clearTrackedWindowIfMatches(win),
      (candidate: number): boolean => !this.terminatingAbilityWindows.has(candidate),
    );
    if (!result.removed) {
      return undefined;
    }
    this.removeCloseListener(wid);
    this.clearWindowState(wid, result.removedWindow);
    this.creator.cancelPendingWindow(wid);
    const primaryCtx = this.stages.getPrimaryContext();
    if (primaryCtx !== undefined) {
      this.context = primaryCtx;
    }
    if (result.promotedWindowId !== undefined) {
      hilog.info(
        DOMAIN,
        "WindowManager",
        "Primary stage promoted on unregister: id=%{public}d",
        result.promotedWindowId,
      );
    }
    hilog.info(DOMAIN, "WindowManager", "UIAbility stage unregistered: id=%{public}d", wid);
    return result.promotedWindowId;
  }

  private clearTrackedWindowIfMatches(win: window.Window, fallbackWindowId?: number): void {
    if (this.lastFocusedWindow === win) {
      this.lastFocusedWindow = null;
      this.lastFocusedWindowId = -1;
    }
    if (
      this.lastUserInteractedWindowObj === win ||
      (fallbackWindowId !== undefined &&
        this.lastUserInteractedWindowObj === null &&
        this.lastUserInteractedWindowId === fallbackWindowId &&
        this.getWindow(fallbackWindowId) === win)
    ) {
      this.resetUserInteractionTracking();
    }
  }

  private clearWindowState(wid: number, knownWindow?: window.Window): void {
    const hadKind = this.windowKinds.has(wid);
    const win = knownWindow ?? this.getWindow(wid);
    if (win) {
      this.windowOpQueues.delete(win);
      this.modeResolver.clearWindow(win);
      this.attachments.clearWindowSurfaceBlur(win);
      this.clearTrackedWindowIfMatches(win);
    }
    this.stages.deleteContext(wid);
    this.windowKinds.delete(wid);
    this.transparentFlags.delete(wid);
    this.attachments.clearWindow(wid);
    if (
      this.lastFocusedWindowId === wid &&
      (win === undefined || this.lastFocusedWindow === null || this.lastFocusedWindow === win)
    ) {
      this.lastFocusedWindowId = -1;
      this.lastFocusedWindow = null;
    }
    if (
      this.lastUserInteractedWindowId === wid &&
      (win === undefined ||
        this.lastUserInteractedWindowObj === null ||
        this.lastUserInteractedWindowObj === win)
    ) {
      this.resetUserInteractionTracking();
    }
    if (wid > 0 && hadKind) {
      this.events.emitWindowClosed(wid);
    }
    if (wid > 0) {
      const sessionId = this.windows.get(wid)?.storage?.get<string>("bridgeSessionId") ?? "";
      if (sessionId) {
        clearWindowNativeMouseTracked(sessionId, wid);
      }
    }
  }

  onWindowClosed(listener: (windowId: number) => void): () => void {
    return this.events.subscribeWindowClosed(listener);
  }

  setMainWindowRectSubscribed(win: window.Window, subscribed: boolean): void {
    if (subscribed) {
      this.mainWindowRectSubscribed.add(win);
    } else {
      this.mainWindowRectSubscribed.delete(win);
    }
  }

  hasManagedRectRecoverOwner(win: window.Window): boolean {
    if (this.mainWindowRectSubscribed.has(win)) {
      return true;
    }
    for (const entry of this.windows.values()) {
      if (entry.window === win && !entry.destroying && entry.rectChangeHandler !== undefined) {
        return true;
      }
    }
    return false;
  }

  isCurrentWindow(windowId: number, win: window.Window | null | undefined): boolean {
    const entry = win ? this.windows.get(Number(windowId)) : undefined;
    return entry !== undefined && entry.window === win && !entry.destroying;
  }

  isWindowDestroying(windowId: number): boolean {
    return this.windows.get(Number(windowId))?.destroying === true;
  }

  isSessionWindowActive(sessionId: string, windowId: number): boolean {
    return !sessionId || BridgeHostRegistry.isSessionWindowActive(sessionId, windowId);
  }

  isWindowObjDestroying(win: window.Window, hintWindowId?: number): boolean {
    if (hintWindowId !== undefined && hintWindowId > 0) {
      const entry = this.windows.get(Number(hintWindowId));
      if (entry !== undefined && entry.window === win) {
        return entry.destroying === true;
      }
    }
    for (const entry of this.windows.values()) {
      if (entry.window === win) {
        return entry.destroying === true;
      }
    }
    return false;
  }

  findManagedWindowId(win: window.Window): number | undefined {
    for (const pair of this.windows.entries()) {
      if (pair[1].window === win) {
        return pair[0];
      }
    }
    return this.stages.findStageWindowId(win);
  }

  private resolveManagedWindowId(win: window.Window, hintWindowId: number): number | undefined {
    return hintWindowId > 0 && this.windows.get(hintWindowId)?.window === win
      ? hintWindowId
      : this.findManagedWindowId(win);
  }

  isUIAbilityMainWindow(windowId: number): boolean {
    return this.stages.isUIAbilityMainWindow(windowId, this.windowKinds);
  }

  isUIAbilityWindow(win: window.Window, hintWindowId?: number): boolean {
    return this.stages.isUIAbilityWindow(win, this.windowKinds, hintWindowId);
  }

  isTransparent(windowId: number): boolean {
    return this.transparentFlags.get(Number(windowId)) === true;
  }

  resolveClientTitleBarHeightPx(win: window.Window, hintWindowId?: number): number {
    if (this.isWindowObjDestroying(win, hintWindowId)) {
      throw new Error(`Window '${hintWindowId ?? 0}' is closing`);
    }
    if (this.isUIAbilityWindow(win, hintWindowId)) {
      return 0;
    }
    let managedId: number | undefined;
    let entry: WindowEntry | undefined;
    if (hintWindowId !== undefined && hintWindowId > 0) {
      const wid = Number(hintWindowId);
      const candidate = this.windows.get(wid);
      if (candidate === undefined) {
        return 0;
      }
      if (candidate.window !== win) {
        throw new Error(`Window '${wid}' handle no longer matches its registered Float window`);
      }
      if (candidate.destroying) {
        throw new Error(`Window '${wid}' is closing`);
      }
      managedId = wid;
      entry = candidate;
    } else {
      for (const pair of this.windows.entries()) {
        if (pair[1].window === win) {
          if (pair[1].destroying) {
            throw new Error(`Window '${pair[0]}' is closing`);
          }
          managedId = pair[0];
          entry = pair[1];
          break;
        }
      }
      if (managedId === undefined || entry === undefined) {
        return 0;
      }
    }
    if (this.isUIAbilityMainWindow(managedId)) {
      return 0;
    }
    return measureFloatTitleBarHeightPx(win, managedId, entry.storage);
  }

  sampleClientTitleBarHeightPx(win: window.Window): number | undefined {
    if (this.isWindowObjDestroying(win)) {
      return undefined;
    }
    if (this.isUIAbilityWindow(win)) {
      return 0;
    }
    let managedId: number | undefined;
    let entry: WindowEntry | undefined;
    for (const pair of this.windows.entries()) {
      if (pair[1].window === win) {
        managedId = pair[0];
        entry = pair[1];
        break;
      }
    }
    if (managedId === undefined || entry === undefined) {
      return 0;
    }
    if (entry.destroying) {
      return undefined;
    }
    if (this.isUIAbilityMainWindow(managedId)) {
      return 0;
    }
    const decorations = entry.storage?.get<boolean>("decorations") ?? true;
    const fullscreen = entry.storage?.get<boolean>("fullscreen") ?? false;
    if (!(decorations && !fullscreen)) {
      return 0;
    }
    try {
      const uiContext = win.getUIContext();
      if (uiContext === undefined || uiContext === null) {
        return undefined;
      }
      const node = uiContext.getFrameNodeById(windowTitleBarNodeId(managedId));
      if (node !== null && node !== undefined && node.getUniqueId() > 0) {
        const rawHeight = node.getMeasuredSize().height;
        const barPx = Math.round(rawHeight);
        if (Number.isFinite(rawHeight) && barPx > 0) {
          return barPx;
        }
      }
      return undefined;
    } catch {
      return undefined;
    }
  }

  notifyFloatTitleBarLayout(windowId: number): void {
    const wid = Number(windowId);
    if (!Number.isSafeInteger(wid) || wid <= 0) {
      return;
    }
    const entry = this.windows.get(wid);
    if (entry === undefined || entry.destroying || this.isUIAbilityWindow(entry.window, wid)) {
      return;
    }
    const hasManagerListeners = this.events.rectChange.size > 0;
    const hasBoundComponent = BridgeHostRegistry.hasComponentBoundToWindow(entry.window);
    if (!hasManagerListeners && !hasBoundComponent) {
      return;
    }
    const snapshot = readWindowRectSnapshot(entry.window);
    if (snapshot === undefined) {
      return;
    }
    const shouldEmitManager =
      hasManagerListeners && shouldEmitWindowRectLayoutRefresh(entry.lastRectSnapshot, snapshot);
    const shouldEmitComponent =
      hasBoundComponent &&
      BridgeHostRegistry.needsComponentWindowRectRefresh(entry.window, snapshot);
    if (!shouldEmitManager && !shouldEmitComponent) {
      return;
    }
    const shouldBumpRevision = shouldEmitManager || !hasManagerListeners;
    const rev = shouldBumpRevision
      ? (entry.rectLayoutRevision ?? 0) + 1
      : (entry.rectLayoutRevision ?? 0);
    if (shouldBumpRevision) {
      entry.rectLayoutRevision = rev;
    }
    const isCurrent = (): boolean =>
      this.windows.get(wid) === entry &&
      !entry.destroying &&
      (entry.rectLayoutRevision ?? 0) === rev;
    if (shouldEmitManager) {
      entry.lastRectSnapshot = cloneWindowRectSnapshot(
        snapshot.rect,
        snapshot.drawable,
        snapshot.id,
      );
      const event: WindowRectEventWrap = {
        windowId: wid,
        reason: undefinedRectChangeReason(),
        rect: cloneRect(snapshot.rect),
        drawable: snapshot.drawable !== undefined ? cloneRect(snapshot.drawable) : undefined,
        isCurrent,
      };
      for (const cb of Array.from(this.events.rectChange)) {
        if (!this.events.rectChange.has(cb)) {
          continue;
        }
        if (!isCurrent()) {
          return;
        }
        try {
          cb(event);
        } catch {}
      }
    }
    if (!shouldEmitComponent || !isCurrent()) {
      return;
    }
    BridgeHostRegistry.refreshComponentWindowRect(entry.window, snapshot, isCurrent);
  }

  onSystemWindowRecover(win: window.Window): boolean {
    if (!this.modeResolver.onSystemWindowRecover(win)) {
      return false;
    }
    for (const entry of this.windows.values()) {
      if (entry.window === win && !entry.destroying) {
        if (entry.storage?.get<boolean>("fullscreen") === true) {
          entry.storage.setOrCreate("fullscreen", false);
        }
        break;
      }
    }
    return true;
  }

  inactiveContainerColor(win: window.Window, color: number): string {
    return inactiveContainerColor(win, color);
  }

  // ─── Per-Window Operation Serialization ───

  serializeOp(
    windowId: number,
    op: () => Promise<void>,
    win: window.Window | undefined = this.getWindow(windowId),
  ): Promise<void> {
    const wid = Number(windowId);
    if (!win) {
      return Promise.reject(new Error(`Window ${wid} is not ready for an operation`));
    }
    const prev = this.windowOpQueues.get(win) ?? Promise.resolve();
    hilog.debug(
      DOMAIN,
      "WindowManager",
      "serializeOp: window %{public}d queued (had prior=%{public}s)",
      wid,
      String(this.windowOpQueues.has(win)),
    );
    const result = prev.then(op);
    const next = result.catch((err: ESObject) => {
      hilog.warn(
        DOMAIN,
        "WindowManager",
        "serializeOp: window %{public}d op failed: %{public}s",
        wid,
        String(err?.message ?? err),
      );
    });
    this.windowOpQueues.set(win, next);
    return result;
  }

  runSerializedWindowOp(
    windowId: number,
    op: () => Promise<void>,
    win: window.Window | undefined = this.getWindow(windowId),
  ): Promise<void> {
    return this.serializeOp(windowId, op, win);
  }

  async applyTransparentBackground(windowId: number): Promise<void> {
    const wid = Number(windowId);
    if (!this.isTransparent(wid)) {
      return;
    }
    const stage = this.stages.getStage(wid);
    if (!stage) {
      hilog.warn(
        DOMAIN,
        "WindowManager",
        "applyTransparentBackground: no stage for id=%{public}d",
        wid,
      );
      return;
    }
    try {
      const mainWindow = await stage.getMainWindow();
      mainWindow.setWindowBackgroundColor("#00000000");
      hilog.info(
        DOMAIN,
        "WindowManager",
        "applyTransparentBackground: windowId=%{public}d setWindowBackgroundColor transparent OK",
        wid,
      );
      if (deviceInfo.sdkApiVersion >= 20) {
        try {
          mainWindow.setWindowContainerColor("#00000000", inactiveContainerColor(mainWindow, 0));
          hilog.info(
            DOMAIN,
            "WindowManager",
            "applyTransparentBackground: windowId=%{public}d setWindowContainerColor OK (active=transparent inactive=theme)",
            wid,
          );
        } catch (containerErr) {
          const error = containerErr as BusinessError;
          hilog.warn(
            DOMAIN,
            "WindowManager",
            "applyTransparentBackground: windowId=%{public}d setWindowContainerColor failed: code=%{public}d",
            wid,
            error.code,
          );
        }
      }
    } catch (e) {
      hilog.warn(
        DOMAIN,
        "WindowManager",
        "applyTransparentBackground: windowId=%{public}d failed: %{public}s",
        wid,
        String(e),
      );
    }
  }

  // ─── Focus & User Interaction Tracking ───

  private handleWindowFocusEvent(
    win: window.Window,
    windowId: number,
    eventType: window.WindowEventType,
  ): void {
    if (eventType === window.WindowEventType.WINDOW_ACTIVE) {
      this.lastFocusedWindow = win;
      this.lastFocusedWindowId = windowId;
      this.stages.noteStageFocus(windowId);
      // Web content clicks are consumed by ArkWeb before page onTouch; sync interaction
      // tracking on WINDOW_ACTIVE as well so tray/menu actions follow focused web windows.
      this.lastUserInteractedWindowId = windowId;
      this.lastUserInteractedWindowObj = win;
      hilog.info(DOMAIN, "WindowManager", "Last focused window updated: id=%{public}d", windowId);
      this.events.emit<WindowFocusEventWrap>(this.events.focusChange, {
        windowId,
        focused: true,
        sourceWindow: win,
      });
    } else if (eventType === window.WindowEventType.WINDOW_INACTIVE) {
      this.events.emit<WindowFocusEventWrap>(this.events.focusChange, {
        windowId,
        focused: false,
        sourceWindow: win,
      });
    }
    if (
      eventType === window.WindowEventType.WINDOW_INACTIVE ||
      eventType === window.WindowEventType.WINDOW_HIDDEN ||
      eventType === window.WindowEventType.WINDOW_ACTIVE
    ) {
      getMenuBarPort(win)?.onWindowFocusLost?.(windowId);
    }
  }

  private registerEntryFocusTracking(
    win: window.Window,
    windowId: number,
    registeredEntry: WindowEntry,
  ): void {
    const handler = (eventType: window.WindowEventType): void => {
      const current = this.windows.get(windowId);
      if (current !== registeredEntry || current.window !== win || current.destroying) {
        return;
      }
      if (eventType === window.WindowEventType.WINDOW_DESTROYED) {
        this.notifyWindowCloseRequested(windowId);
        this.removeWindow(windowId, win);
        return;
      }
      this.handleWindowFocusEvent(win, windowId, eventType);
    };
    win.on("windowEvent", handler);
    registeredEntry.focusChangeHandler = handler;
  }

  getFocusedWindow(): window.Window | null {
    return this.lastFocusedWindow ?? this.getLastInteractedWindow();
  }

  notifyUnmanagedComponentWindowEvent(win: window.Window, eventType: window.WindowEventType): void {
    if (win === this.getWindow(MAIN_WINDOW_ID) || this.findManagedWindowId(win) !== undefined) {
      return;
    }
    if (eventType === window.WindowEventType.WINDOW_ACTIVE) {
      this.lastFocusedWindow = win;
      this.lastFocusedWindowId = MAIN_WINDOW_ID;
      this.lastUserInteractedWindowId = MAIN_WINDOW_ID;
      this.lastUserInteractedWindowObj = win;
      getMenuBarPort(win)?.onWindowFocusLost?.(MAIN_WINDOW_ID);
    } else if (
      eventType === window.WindowEventType.WINDOW_INACTIVE ||
      eventType === window.WindowEventType.WINDOW_HIDDEN
    ) {
      if (this.lastFocusedWindow === win) {
        this.lastFocusedWindow = null;
      }
      getMenuBarPort(win)?.onWindowFocusLost?.(MAIN_WINDOW_ID);
    }
  }

  notifyUnmanagedComponentWindowDetached(win: window.Window): void {
    if (BridgeHostRegistry.hasComponentBoundToWindow(win)) {
      return;
    }
    if (win === this.getWindow(MAIN_WINDOW_ID) || this.findManagedWindowId(win) !== undefined) {
      return;
    }
    if (this.lastFocusedWindow === win) {
      this.lastFocusedWindow = null;
    }
    if (this.lastUserInteractedWindowObj === win) {
      this.lastUserInteractedWindowObj = null;
      this.lastUserInteractedWindowId = MAIN_WINDOW_ID;
    }
  }

  setUserInteractedWindow(windowId: number, win?: window.Window): void {
    this.lastUserInteractedWindowId = windowId;
    this.lastUserInteractedWindowObj = win ?? this.getWindow(windowId) ?? null;
    hilog.info(DOMAIN, "WindowManager", "User interacted with window: id=%{public}d", windowId);
  }

  getLastInteractedWindow(): window.Window | null {
    return (
      this.lastUserInteractedWindowObj ??
      (this.lastUserInteractedWindowId >= 0
        ? (this.getWindow(this.lastUserInteractedWindowId) ?? null)
        : null)
    );
  }

  getUserInteractedWindowId(): number {
    return this.lastUserInteractedWindowId;
  }

  resetUserInteractionTracking(): void {
    this.lastUserInteractedWindowId = -1;
    this.lastUserInteractedWindowObj = null;
  }

  // ─── Window Operations ───

  minimizeTargetWindow(
    win: window.Window,
    windowIdHint: number = 0,
    options: WindowOperationOptions = {},
  ): Promise<void> {
    const wid = Number(windowIdHint);
    const targetId = this.resolveManagedWindowId(win, wid) ?? wid;
    return this.serializeOp(
      targetId,
      async (): Promise<void> => {
        options.beforeRun?.();
        await runAfterWindowActiveOrTimeout(
          win,
          `minimizeWithRestoreGuard(window ${targetId})`,
          async (): Promise<void> => {
            options.beforeRun?.();
            await win.minimize();
          },
        );
        this.clearTrackedWindowIfMatches(win, targetId);
      },
      win,
    );
  }

  minimizeWindow(windowId: number): void {
    const wid = Number(windowId);
    if (!this.getDecorationFlag(wid, "minimizable")) {
      hilog.warn(DOMAIN, "WindowManager", "minimizeWindow blocked (window %{public}d)", wid);
      return;
    }
    const win = this.getWindow(wid);
    if (!win) {
      hilog.warn(DOMAIN, "WindowManager", "minimizeWindow: window %{public}d not found", wid);
      return;
    }
    void this.minimizeTargetWindow(win, wid).catch((): void => {});
  }

  capturePreMaximizeRect(win: window.Window): window.Rect | undefined {
    return this.modeResolver.capturePreMaximizeRect(win);
  }

  takePreMaximizeRect(win: window.Window): window.Rect | undefined {
    return this.modeResolver.takePreMaximizeRect(win);
  }

  restorePreMaximizeRectIfAbsent(win: window.Window, rect: window.Rect | undefined): void {
    this.modeResolver.restorePreMaximizeRectIfAbsent(win, rect);
  }

  async restorePreMaximizeRect(
    windowId: number,
    win: window.Window,
    saved: window.Rect | undefined = this.takePreMaximizeRect(win),
  ): Promise<void> {
    const wid = Number(windowId);
    if (!saved) {
      return;
    }
    try {
      await win.moveWindowTo(saved.left, saved.top);
    } catch (err) {
      hilog.warn(
        DOMAIN,
        "WindowManager",
        "restorePreMaximizeRect %{public}d moveWindowTo failed: %{public}s",
        wid,
        String(err),
      );
    }
  }

  maximizeWindow(windowId: number, options: WindowOperationOptions = {}): Promise<void> {
    if (!this.getDecorationFlag(windowId, "maximizable")) {
      hilog.warn(
        DOMAIN,
        "WindowManager",
        "maximizeWindow blocked: maximizable flag not set (window %{public}d)",
        windowId,
      );
      return Promise.resolve();
    }
    const win = options.window ?? this.getWindow(windowId);
    return this.serializeOp(
      windowId,
      async (): Promise<void> => {
        options.beforeRun?.();
        if (!win) {
          throw new Error(`maximizeWindow: window ${windowId} not found`);
        }
        const preMaxRect = this.capturePreMaximizeRect(win);
        await win.maximize(window.MaximizePresentation.FOLLOW_APP_IMMERSIVE_SETTING);
        this.restorePreMaximizeRectIfAbsent(win, preMaxRect);
        hilog.info(DOMAIN, "WindowManager", "maximizeWindow %{public}d OK", windowId);
      },
      win,
    );
  }

  async setWindowTopmostForWindow(
    win: window.Window,
    hintWindowId: number,
    topmost: boolean,
  ): Promise<void> {
    if (deviceInfo.sdkApiVersion < 14) {
      hilog.warn(
        DOMAIN,
        "WindowManager",
        "setWindowTopmost: API14+ required, current %{public}d; no-op",
        deviceInfo.sdkApiVersion,
      );
      return;
    }
    try {
      await win.setWindowTopmost(topmost);
    } catch (error) {
      hilog.warn(
        DOMAIN,
        "WindowManager",
        "setWindowTopmost %{public}d topmost=%{public}s failed: %{public}s",
        hintWindowId,
        String(topmost),
        String(error),
      );
      throw error as Error;
    }
    hilog.info(
      DOMAIN,
      "WindowManager",
      "setWindowTopmost %{public}d topmost=%{public}s OK",
      hintWindowId,
      String(topmost),
    );
  }

  async setWindowTitleForWindow(
    win: window.Window,
    hintWindowId: number,
    title: string,
  ): Promise<void> {
    const managedId = this.resolveManagedWindowId(win, hintWindowId);
    if (managedId !== undefined && !this.isUIAbilityWindow(win, managedId)) {
      const entry = this.windows.get(managedId);
      if (entry && entry.window === win && entry.storage) {
        entry.storage.setOrCreate("title", title);
        return;
      }
    }
    try {
      await win.setWindowTitle(title);
    } catch (error) {
      hilog.warn(
        DOMAIN,
        "WindowManager",
        "setWindowTitle %{public}d (len=%{public}d) failed: %{public}s",
        hintWindowId,
        title.length,
        String(error),
      );
      throw error as Error;
    }
    hilog.info(
      DOMAIN,
      "WindowManager",
      'setWindowTitle %{public}d title="%{public}s" OK',
      hintWindowId,
      title,
    );
  }

  async setWindowLimitsForWindow(
    win: window.Window,
    minWidth: number,
    minHeight: number,
    maxWidth: number,
    maxHeight: number,
  ): Promise<void> {
    const limits: window.WindowLimits = {
      minWidth: Math.max(minWidth, 1),
      minHeight: Math.max(minHeight, 1),
      maxWidth: maxWidth === 0 ? 0x7fffffff : maxWidth,
      maxHeight: maxHeight === 0 ? 0x7fffffff : maxHeight,
    };
    try {
      await win.setWindowLimits(limits);
    } catch (error) {
      hilog.warn(DOMAIN, "WindowManager", "setWindowLimits failed: %{public}s", String(error));
      throw error as Error;
    }
  }

  restoreWindow(windowId: number, options: WindowRestoreOptions = {}): Promise<void> {
    const win = options.window ?? this.getWindow(windowId);
    return this.serializeOp(
      windowId,
      async (): Promise<void> => {
        options.beforeRun?.();
        if (!win) {
          throw new Error(`restoreWindow: window ${windowId} not found`);
        }
        const managedId = this.resolveManagedWindowId(win, windowId);
        if (!this.isUIAbilityWindow(win, managedId)) {
          if (
            options.onlyIfMinimized &&
            win.getWindowStatus() !== window.WindowStatusType.MINIMIZE
          ) {
            if (options.focus) {
              await win.showWindow();
            }
            return;
          }
          await win.showWindow();
          hilog.info(DOMAIN, "WindowManager", "restoreWindow (child) %{public}d OK", windowId);
          return;
        }
        if (options.onlyIfMinimized && win.getWindowStatus() !== window.WindowStatusType.MINIMIZE) {
          if (options.focus) {
            await win.showWindow();
          }
          return;
        }
        if (deviceInfo.sdkApiVersion < 14) {
          throw new Error("Restoring a window requires API 14 or later");
        }
        await win.restore();
        hilog.info(DOMAIN, "WindowManager", "restoreWindow %{public}d OK", windowId);
      },
      win,
    );
  }

  recoverWindow(windowId: number): void {
    const wid = Number(windowId);
    const win = this.getWindow(wid);
    if (!win) {
      hilog.warn(DOMAIN, "WindowManager", "recoverWindow: window %{public}d not found", wid);
      return;
    }
    void this.serializeOp(
      wid,
      async (): Promise<void> => {
        const saved = this.takePreMaximizeRect(win);
        try {
          await win.recover();
        } catch (err) {
          this.restorePreMaximizeRectIfAbsent(win, saved);
          throw err as Error;
        }
        if (saved !== undefined) {
          await this.restorePreMaximizeRect(wid, win, saved);
          hilog.info(
            DOMAIN,
            "WindowManager",
            "recoverWindow %{public}d OK (restored pre-maximize rect)",
            wid,
          );
        } else {
          hilog.info(
            DOMAIN,
            "WindowManager",
            "recoverWindow %{public}d OK (no pre-maximize rect; WMS default position)",
            wid,
          );
        }
      },
      win,
    ).catch(() => {});
  }

  async setFullscreenAsync(
    windowId: number,
    on: boolean,
    options: WindowOperationOptions = {},
  ): Promise<void> {
    await this.waitForWindowCreation(windowId);
    const win = options.window ?? this.getWindow(windowId);
    if (!win) {
      throw new Error(`setFullscreen: window ${windowId} not found`);
    }
    return this.setFullscreenForWindow(win, windowId, on, options);
  }

  async setFullscreenForWindow(
    win: window.Window,
    hintWindowId: number,
    on: boolean,
    options: WindowOperationOptions = {},
  ): Promise<void> {
    const managedId = this.resolveManagedWindowId(win, hintWindowId);
    const targetId = managedId ?? hintWindowId;
    const isAbility = this.isUIAbilityWindow(win, managedId);
    const floatEntry =
      managedId !== undefined && !isAbility ? this.windows.get(managedId) : undefined;
    return this.serializeOp(
      targetId,
      async (): Promise<void> => {
        options.beforeRun?.();
        const sampledId = await this.modeResolver.applyFullscreenTransition(
          win,
          isAbility,
          on,
          options.beforeRun,
        );
        options.beforeRun?.();
        if (floatEntry?.window === win && managedId !== undefined) {
          floatEntry.storage?.setOrCreate("fullscreen", on);
          this.notifyFloatTitleBarLayout(managedId);
        }
        try {
          const menuPort = getMenuBarPort(win, sampledId, false);
          menuPort?.onMenubarVisibility(targetId, !on);
          if (on) {
            menuPort?.onMenuShown(targetId, false);
          }
        } catch {}
      },
      win,
    );
  }

  getDecorationFlag(windowId: number, key: string): boolean {
    const entry = this.windows.get(windowId);
    if (!entry || !entry.storage) {
      return true;
    }
    const val = entry.storage.get<boolean>(key);
    return val === undefined ? true : val;
  }

  setDecorationFlagsForWindow(win: window.Window, hintWindowId: number, flags: number): void {
    const managedId = this.resolveManagedWindowId(win, hintWindowId);
    if (this.isUIAbilityWindow(win, managedId)) {
      throw new Error(
        `Decoration button flags are not supported on the OpenHarmony main window (id=${managedId ?? hintWindowId})`,
      );
    }
    const entry = managedId !== undefined ? this.windows.get(managedId) : undefined;
    if (!entry || entry.window !== win || !entry.storage) {
      throw new Error(`setDecorationFlags: window ${hintWindowId} not found`);
    }
    entry.storage.setOrCreate("closable", (flags & 1) !== 0);
    entry.storage.setOrCreate("maximizable", (flags & 2) !== 0);
    entry.storage.setOrCreate("minimizable", (flags & 4) !== 0);
    entry.storage.setOrCreate("resizable", (flags & 8) !== 0);
  }

  syncFloatResizableFlag(win: window.Window, hintWindowId: number, resizable: boolean): void {
    const managedId = this.resolveManagedWindowId(win, hintWindowId);
    if (managedId === undefined || this.isUIAbilityWindow(win, managedId)) {
      return;
    }
    const entry = this.windows.get(managedId);
    if (entry !== undefined && entry.window === win && !entry.destroying && entry.storage) {
      entry.storage.setOrCreate("resizable", resizable);
    }
  }

  async setPointerVisible(visible: boolean): Promise<void> {
    try {
      await pointer.setPointerVisible(visible);
    } catch (error) {
      throw error as Error;
    }
  }

  getRealWindowId(windowId: number): number {
    try {
      const win = this.getWindow(windowId);
      if (!win) {
        return -1;
      }
      const id = win.getWindowProperties().id;
      return typeof id === "number" ? id : -1;
    } catch {
      return -1;
    }
  }

  isWindowMaximized(win: window.Window): boolean {
    return this.modeResolver.isWindowMaximized(win);
  }

  async destroyWindow(windowId: number): Promise<void> {
    if (!this.getDecorationFlag(windowId, "closable")) {
      throw new Error(`Window ${windowId} is not closable`);
    }
    if (this.isUIAbilityMainWindow(windowId)) {
      await this.terminateAbilityWindow(windowId, true);
      return;
    }
    await this.destroyFloatingWindow(windowId);
  }

  async closeWindow(windowId: number): Promise<void> {
    if (this.isUIAbilityMainWindow(windowId)) {
      await this.terminateAbilityWindow(windowId, false);
      return;
    }
    await this.destroyFloatingWindow(windowId);
  }

  private tryClaimAbilityTermination(windowId: number): boolean {
    const wid = Number(windowId);
    if (this.terminatingAbilityWindows.has(wid)) {
      return false;
    }
    this.terminatingAbilityWindows.add(wid);
    return true;
  }

  private releaseAbilityTermination(windowId: number): void {
    this.terminatingAbilityWindows.delete(Number(windowId));
  }

  /**
   * Terminates one UIAbility stage (default: main if alive, otherwise current primary).
   * An explicit target id (including 0 = main) never falls back to the promoted primary survivor:
   * an explicit main request fails when stage 0 is already gone.
   * Fire-and-forget: does not wait for `terminateSelf()`, and never sweeps other stages.
   */
  closeAbility(targetWindowId?: number): boolean {
    let targetId: number;
    if (targetWindowId === undefined) {
      targetId = this.stages.hasStage(0) ? 0 : this.stages.getPrimaryWindowId();
    } else {
      targetId = Number(targetWindowId);
      if (!Number.isInteger(targetId) || targetId < 0) {
        hilog.warn(DOMAIN, "WindowManager", "closeAbility: invalid target id");
        return false;
      }
      if (targetId === 0 && !this.stages.hasStage(0)) {
        hilog.info(
          DOMAIN,
          "WindowManager",
          "closeAbility: main stage (id=0) is already gone; refusing to fall back to primary",
        );
        return false;
      }
    }
    if (targetId < 0) {
      hilog.warn(DOMAIN, "WindowManager", "closeAbility: no target stage available");
      return false;
    }
    const ctx = this.stages.getContext(targetId);
    if (ctx === undefined) {
      hilog.warn(
        DOMAIN,
        "WindowManager",
        "closeAbility: no Ability context for id=%{public}d",
        targetId,
      );
      return false;
    }
    if (!this.tryClaimAbilityTermination(targetId)) {
      hilog.info(
        DOMAIN,
        "WindowManager",
        "closeAbility: stage id=%{public}d is already terminating",
        targetId,
      );
      return true;
    }
    hilog.info(DOMAIN, "WindowManager", "closeAbility requested: id=%{public}d", targetId);
    const claimedContext = ctx;
    setTimeout((): void => {
      try {
        ctx
          .terminateSelf()
          .then((): void => {
            // terminateSelf resolving normally is followed by onWindowStageDestroy/unregister.
            // If the stage is still registered under the same context after a short grace
            // window, release the claim so the stage is not stuck "terminating" forever.
            setTimeout((): void => {
              if (this.stages.getContext(targetId) === claimedContext) {
                this.releaseAbilityTermination(targetId);
                hilog.warn(
                  DOMAIN,
                  "WindowManager",
                  "closeAbility: stage id=%{public}d still registered 1500ms after terminateSelf resolved; releasing termination claim",
                  targetId,
                );
              }
            }, 1500);
          })
          .catch((e: BusinessError): void => {
            this.releaseAbilityTermination(targetId);
            hilog.error(
              DOMAIN,
              "WindowManager",
              "closeAbility terminateSelf failed id=%{public}d: %{public}d %{public}s",
              targetId,
              e.code,
              e.message,
            );
          });
      } catch (err) {
        this.releaseAbilityTermination(targetId);
        hilog.error(
          DOMAIN,
          "WindowManager",
          "closeAbility terminateSelf threw id=%{public}d: %{public}s",
          targetId,
          String(err),
        );
      }
    }, 0);
    return true;
  }

  /**
   * Terminates every live UIAbility stage (non-primary first, primary last). Used by explicit
   * exit paths; fire-and-forget with a bounded 1500ms guard.
   */
  terminateAllAbilityWindows(): Promise<void> {
    // Explicit exit: latch process exit before any async teardown so a UIAbility the system
    // launches into this process during the teardown (e.g. the tray-menu click's unconditional
    // startAbility) terminates itself instead of initializing a session against a dead runtime.
    // The latch is one-way by design (see BridgeHostRegistry.markProcessExiting).
    BridgeHostRegistry.markProcessExiting();
    return new Promise<void>((resolve: () => void): void => {
      setTimeout((): void => {
        const run = async (): Promise<void> => {
          const primaryId = this.stages.getPrimaryWindowId();
          const liveIds = this.stages.getLiveStageIds();
          const ordered: number[] = liveIds
            .filter((wid: number): boolean => wid !== primaryId)
            .concat(liveIds.filter((wid: number): boolean => wid === primaryId));
          for (const wid of ordered) {
            if (!this.tryClaimAbilityTermination(wid)) {
              hilog.info(
                DOMAIN,
                "WindowManager",
                "terminateAll: skipping id=%{public}d (already terminating)",
                wid,
              );
              continue;
            }
            // Bound every step (primary included) so a hanging terminateSelf cannot keep the
            // loop from finishing (the outer 1500ms guard only resolves the returned promise,
            // it does not cancel this loop). A timed-out step releases its termination claim so
            // the stage is not stuck "terminating" forever; `settled` keeps a late rejection
            // from releasing a claim that was already released and possibly re-taken.
            let settled = false;
            const attempt = this.terminateAbilityWindow(wid, true).then(
              (): boolean => {
                settled = true;
                return true;
              },
              (err: Error): boolean => {
                if (!settled) {
                  settled = true;
                  this.releaseAbilityTermination(wid);
                }
                hilog.error(
                  DOMAIN,
                  "WindowManager",
                  "terminateAll: terminate id=%{public}d failed: %{public}s",
                  wid,
                  String(err),
                );
                return false;
              },
            );
            let timer = 0;
            const stepTimeout = new Promise<boolean>((res: (value: boolean) => void): void => {
              timer = setTimeout((): void => {
                if (!settled) {
                  settled = true;
                  this.releaseAbilityTermination(wid);
                }
                hilog.warn(
                  DOMAIN,
                  "WindowManager",
                  "terminateAll: terminate id=%{public}d timed out; continuing",
                  wid,
                );
                res(false);
              }, 500);
            });
            await Promise.race([attempt, stepTimeout]);
            if (timer !== 0) {
              clearTimeout(timer);
            }
          }
          // Explicit exit must not leave the bridge session alive behind a UIAbility stage that
          // is still registered after the loop -- whether its terminateSelf failed, timed out,
          // or was skipped because a concurrent closeAbility already claimed it. Such a stage
          // can no longer be handed the session as a survivor, so finalize the session once all
          // termination attempts finish.
          const failedLiveIds = this.stages
            .getLiveStageIds()
            .filter((wid: number): boolean => this.stages.getContext(wid) !== undefined);
          if (failedLiveIds.length > 0) {
            hilog.warn(
              DOMAIN,
              "WindowManager",
              "terminateAll: %{public}d UIAbility stage(s) still live after termination; finalizing session",
              failedLiveIds.length,
            );
            const sessionId = BridgeHostRegistry.findActiveSessionId();
            if (sessionId) {
              await SessionTeardown.finalize(sessionId);
            }
          }
        };
        const timeout = new Promise<void>((res: () => void): void => {
          setTimeout((): void => {
            hilog.warn(
              DOMAIN,
              "WindowManager",
              "terminateAllAbilityWindows timed out after 1500ms",
            );
            res();
          }, 1500);
        });
        Promise.race([run(), timeout])
          .then((): void => resolve())
          .catch((): void => resolve());
      }, 0);
    });
  }

  /**
   * Cleanup after `terminateSelf` resolves can unregister the stage before the system delivers
   * `onWindowStageDestroy`; if that unregister promoted a survivor, propagate the promotion here
   * (the later `onWindowStageDestroy` sees the stage already removed and cannot propagate it).
   */
  private propagatePromotedPrimary(promotedWindowId: number | undefined): void {
    if (promotedWindowId !== undefined) {
      SessionTeardown.propagatePrimaryPromotion(promotedWindowId);
    }
  }

  private async terminateAbilityWindow(windowId: number, cleanupAfter: boolean): Promise<void> {
    const wid = Number(windowId);
    const entry = this.windows.get(wid);
    const context = this.stages.getContext(wid);
    const stage = this.stages.getStage(wid);
    if (entry?.destroyPromise !== undefined) {
      await entry.destroyPromise;
      if (cleanupAfter && context !== undefined && this.stages.getContext(wid) === context) {
        this.removeWindow(wid, undefined, stage);
        this.propagatePromotedPrimary(this.unregisterUIAbilityStage(wid, stage));
      }
      return;
    }
    if (!context) {
      throw new Error(`No Ability context for window ${windowId}`);
    }
    if (entry) {
      entry.destroying = true;
    }
    let promise: Promise<void> | undefined = undefined;
    promise = (async (): Promise<void> => {
      try {
        await context.terminateSelf();
        if (cleanupAfter && this.stages.getContext(wid) === context) {
          this.removeWindow(wid, undefined, stage);
          this.propagatePromotedPrimary(this.unregisterUIAbilityStage(wid, stage));
        }
      } catch (error) {
        if (entry && this.windows.get(wid) === entry) {
          entry.destroying = false;
        }
        if (entry && entry.destroyPromise === promise) {
          entry.destroyPromise = undefined;
        }
        throw error as Error;
      }
    })();
    if (entry && entry.destroying) {
      entry.destroyPromise = promise;
    }
    await promise;
  }

  private async destroyFloatingWindow(windowId: number): Promise<void> {
    const entry = this.windows.get(windowId);
    if (!entry) return;
    if (entry.destroyPromise !== undefined) return entry.destroyPromise;
    entry.destroying = true;
    let promise: Promise<void> | undefined = undefined;
    promise = (async (): Promise<void> => {
      try {
        await entry.window.destroyWindow();
        if (this.windows.get(windowId) === entry) {
          this.removeWindow(windowId, entry.window);
        }
      } catch (error) {
        if (this.windows.get(windowId) === entry) {
          entry.destroying = false;
        }
        if (entry.destroyPromise === promise) {
          entry.destroyPromise = undefined;
        }
        throw error as Error;
      }
    })();
    if (entry.destroying) {
      entry.destroyPromise = promise;
    }
    await promise;
  }

  async hideAbility(
    targetWindow?: window.Window,
    targetContext?: common.UIAbilityContext,
  ): Promise<void> {
    const win = targetWindow ?? this.getWindow(0);
    let ctx = targetContext;
    if (ctx === undefined && win !== undefined) {
      try {
        const hostCtx = win.getUIContext().getHostContext() as common.UIAbilityContext | undefined;
        if (hostCtx !== undefined && hostCtx !== null) {
          ctx = hostCtx;
        }
      } catch {}
      if (ctx === undefined) {
        ctx = this.getAbilityContextForWindow(win);
      }
      if (ctx === undefined) {
        const wid = this.findManagedWindowId(win);
        if (wid !== undefined) {
          ctx = this.getAbilityContext(wid);
        }
      }
    }
    if (ctx === undefined) {
      ctx = this.context ?? undefined;
    }
    if (!ctx) {
      throw new Error("hideAbility: Ability context is unavailable");
    }
    const capturedContext = ctx;
    await runAfterWindowActiveOrTimeout(win, "hideWithRestoreGuard", async (): Promise<void> => {
      await capturedContext.hideAbility();
    });
    if (win !== undefined) {
      const hintId = this.resolveManagedWindowId(win, 0) ?? 0;
      this.clearTrackedWindowIfMatches(win, hintId);
    }
  }

  // ─── Sub-Window & Independent Ability Window Creation (delegated to ManagedWindowCreator) ───

  notifyWindowIntake(windowId: number): void {
    this.creator.notifyWindowIntake(windowId);
  }

  waitForWindowCreation(windowId: number): Promise<void> {
    return this.creator.waitForWindowCreation(windowId);
  }

  waitForWindowCreationAfterIntake(windowId: number, afterIntake: () => boolean): Promise<boolean> {
    return this.creator.waitForWindowCreationAfterIntake(windowId, afterIntake);
  }

  cancelDeferredOrWaitForCreation(windowId: number, beforeCancel?: () => void): Promise<boolean> {
    return this.creator.cancelDeferredOrWaitForCreation(windowId, beforeCancel);
  }

  createSubWindow(opts: SubWindowOptions, owner?: WindowOwner): Promise<number> {
    return this.creator.createSubWindow(opts, owner);
  }

  hasPendingAbilityWindow(windowId: number): boolean {
    return this.creator.hasPendingAbilityWindow(windowId);
  }

  isWindowCreationDeferred(windowId: number): boolean {
    return this.creator.isWindowCreationDeferred(windowId);
  }

  configureDeferredWindow(
    windowId: number,
    configure: (options: SubWindowOptions) => void,
  ): boolean {
    return this.creator.configureDeferredWindow(windowId, configure);
  }

  startDeferredWindowCreation(windowId: number): void {
    this.creator.startDeferredWindowCreation(windowId);
  }

  cancelDeferredWindowCreation(windowId: number): boolean {
    return this.creator.cancelDeferredWindowCreation(windowId);
  }

  attachAbilityWindow(
    windowId: number,
    stage: window.WindowStage,
    context: common.UIAbilityContext,
  ): Promise<void> {
    return this.creator.attachAbilityWindow(windowId, stage, context);
  }

  focusOnShow(windowId: number): boolean | undefined {
    return this.windows.get(windowId)?.focusOnShow;
  }

  getWindow(id: number): window.Window | undefined {
    const wid = Number(id);
    if (this.stages.hasStage(wid)) {
      return this.stages.getMainWindow(wid);
    }
    return this.windows.get(wid)?.window;
  }

  getAllWindowIds(): number[] {
    const ids = Array.from(this.windows.keys());
    if (this.stages.hasStage(0) && !ids.includes(0)) {
      ids.unshift(0);
    }
    for (const sid of this.stages.getStageIds()) {
      if (!ids.includes(sid)) {
        ids.push(sid);
      }
    }
    return ids;
  }

  setDecorationsForWindow(win: window.Window, hintWindowId: number, decorations: boolean): void {
    const managedId = this.resolveManagedWindowId(win, hintWindowId);
    if (managedId !== undefined && !this.isUIAbilityWindow(win, managedId)) {
      const entry = this.windows.get(managedId);
      if (entry && entry.window === win) {
        if (entry.destroying) {
          throw new Error(`Window '${managedId}' is closing`);
        }
        if (!entry.storage) {
          throw new Error(`setDecorations: Float window ${managedId} storage unavailable`);
        }
        entry.storage.setOrCreate("decorations", decorations);
        this.notifyFloatTitleBarLayout(managedId);
        hilog.info(
          DOMAIN,
          "WindowManager",
          "Decorations set to %{public}s for sub-window %{public}d (LocalStorage)",
          String(decorations),
          managedId,
        );
        return;
      }
    }
    applySystemWindowDecorations(win, decorations, false);
  }

  // ─── Event Callback Subscribers (delegated to WindowEventHub) ───

  registerRectChangeCallback(cb: (options: WindowRectEventWrap) => void): void {
    this.events.rectChange.add(cb);
  }

  unregisterRectChangeCallback(cb?: (options: WindowRectEventWrap) => void): void {
    this.events.remove(this.events.rectChange, cb);
  }

  registerFocusChangeCallback(cb: (options: WindowFocusEventWrap) => void): void {
    this.events.focusChange.add(cb);
  }

  unregisterFocusChangeCallback(cb?: (options: WindowFocusEventWrap) => void): void {
    this.events.remove(this.events.focusChange, cb);
  }

  registerAvoidAreaChangeCallback(cb: (options: WindowAvoidAreaEventWrap) => void): void {
    this.events.avoidAreaChange.add(cb);
  }

  unregisterAvoidAreaChangeCallback(cb?: (options: WindowAvoidAreaEventWrap) => void): void {
    this.events.remove(this.events.avoidAreaChange, cb);
  }

  registerWindowClosedCallback(cb: (windowId: number) => void): void {
    this.events.windowClosed.add(cb);
  }

  unregisterWindowClosedCallback(cb?: (windowId: number) => void): void {
    this.events.remove(this.events.windowClosed, cb);
  }

  registerWindowCloseRequestedCallback(cb: (windowId: number) => void): void {
    this.events.windowCloseRequested.add(cb);
  }

  unregisterWindowCloseRequestedCallback(cb?: (windowId: number) => void): void {
    this.events.remove(this.events.windowCloseRequested, cb);
  }

  notifyWindowCloseRequested(windowId: number): void {
    this.events.emit(this.events.windowCloseRequested, windowId);
  }

  registerWindowStatusChangeCallback(cb: (windowId: number, status: number) => void): void {
    this.events.windowStatusChange.add(cb);
  }

  unregisterWindowStatusChangeCallback(cb?: (windowId: number, status: number) => void): void {
    this.events.remove(this.events.windowStatusChange, cb);
  }

  notifyWindowStatusChange(windowId: number, status: number): void {
    this.events.emitStatusChange(windowId, status);
  }

  // ─── Per-Window Attachment & Blur Facades (delegated to WindowAttachmentRegistry) ───

  getPendingSurfaceBlur(windowId: number, hostWindow?: window.Window): number {
    return this.attachments.getPendingSurfaceBlur(windowId, hostWindow);
  }

  registerWindowSurfaceBlurCallback(
    windowId: number,
    hostWindow: window.Window | undefined,
    cb: (radius: number) => void,
  ): () => void {
    return this.attachments.registerWindowSurfaceBlurCallback(windowId, hostWindow, cb);
  }

  applyWindowBlurForWindow(win: window.Window, hintWindowId: number, radius: number): void {
    const id = Number(hintWindowId);
    this.attachments.applyWindowBlurForWindow(
      win,
      id,
      radius,
      id >= 0 && this.getWindow(id) === win,
    );
  }

  registerUIContext(windowId: number, ctx: UIContext): void {
    this.attachments.registerUIContext(windowId, ctx);
  }

  getUIContext(windowId: number): UIContext | undefined {
    return this.attachments.getUIContext(windowId);
  }

  registerComponentRoot(windowId: number, root: FrameNode): void {
    this.attachments.registerComponentRoot(windowId, root);
  }

  unregisterComponentRoot(windowId: number): void {
    this.attachments.unregisterComponentRoot(windowId);
  }

  waitForComponentRoot(
    windowId: number,
    onCancel?: (cb: () => void) => (() => void) | void,
  ): Promise<FrameNode> {
    return this.attachments.waitForComponentRoot(windowId, onCancel);
  }

  getComponentRoot(windowId: number): FrameNode | undefined {
    return this.attachments.getComponentRoot(windowId);
  }

  registerUnderlayComponentRoot(windowId: number, root: FrameNode): void {
    this.attachments.registerUnderlayComponentRoot(windowId, root);
  }

  unregisterUnderlayComponentRoot(windowId: number): void {
    this.attachments.unregisterUnderlayComponentRoot(windowId);
  }

  getUnderlayComponentRoot(windowId: number): FrameNode | undefined {
    return this.attachments.getUnderlayComponentRoot(windowId);
  }

  registerSurfaceHitExclusionCallback(
    windowId: number,
    cb: (regions: BridgeSurfaceRegion[]) => void,
  ): () => void {
    return this.attachments.registerSurfaceHitExclusionCallback(windowId, cb);
  }

  registerWindowCleanupCallback(windowId: number, cb: () => void): () => void {
    return this.attachments.registerWindowCleanupCallback(windowId, cb);
  }

  setWindowSurfaceHitExclusions(
    windowId: number,
    key: string,
    regions: BridgeSurfaceRegion[],
  ): void {
    this.attachments.setSurfaceHitExclusions(windowId, key, regions);
  }

  clearWindowSurfaceHitExclusions(windowId: number, key: string): void {
    this.attachments.clearSurfaceHitExclusions(windowId, key);
  }

  removeWindow(
    windowId: number,
    expectedWindow?: window.Window,
    expectedStage?: window.WindowStage,
  ): void {
    const wid = Number(windowId);
    const entry = this.windows.get(wid);
    const stage = this.stages.getStage(wid);
    if (expectedWindow !== undefined && entry !== undefined && entry.window !== expectedWindow) {
      return;
    }
    if (expectedStage !== undefined && stage !== undefined && stage !== expectedStage) {
      return;
    }
    if (
      (expectedWindow !== undefined || expectedStage !== undefined) &&
      entry === undefined &&
      stage === undefined
    ) {
      return;
    }
    this.removeCloseListener(wid);
    hilog.info(DOMAIN, "WindowManager", "Removing window %{public}d from all maps", wid);
    if (entry) {
      const detach = (name: string, fn: () => void): void => {
        try {
          fn();
        } catch (error) {
          hilog.warn(
            DOMAIN,
            "WindowManager",
            "off %{public}s failed for %{public}d: %{public}s",
            name,
            wid,
            String(error),
          );
        }
      };
      if (entry.focusChangeHandler) {
        const handler = entry.focusChangeHandler;
        detach("windowEvent", (): void => entry.window.off("windowEvent", handler));
      }
      if (entry.rectChangeHandler) {
        const handler = entry.rectChangeHandler;
        detach("windowRectChange", (): void => entry.window.off("windowRectChange", handler));
      }
      if (entry.avoidAreaChangeHandler) {
        const handler = entry.avoidAreaChangeHandler;
        detach("avoidAreaChange", (): void => entry.window.off("avoidAreaChange", handler));
      }
    }
    this.clearWindowState(wid, entry?.window ?? expectedWindow);
    this.windows.delete(wid);
  }
}
