import { window, UIContext } from "@kit.ArkUI";
import { FrameNode } from "@ohos.arkui.node";
import { bundleManager, common } from "@kit.AbilityKit";
import pointer from "@ohos.multimodalInput.pointer";
import { hilog } from "@kit.PerformanceAnalysisKit";
import { BusinessError, deviceInfo } from "@kit.BasicServicesKit";
import display from "@ohos.display";
import * as FloatPage from "../components/FloatPage";
import { windowTitleBarNodeId } from "../components/WindowTitleBar";
import { getMenuBarPort } from "../components/MenuBarSlot";
import { DOMAIN } from "../helper/constants";
import {
  clearClipboardEnabled,
  clearZoomHotkeysEnabled,
  isClipboardEnabled,
  isZoomHotkeysEnabled,
  setClipboardEnabled,
  setZoomHotkeysEnabled,
} from "../helper/window_flags";
import { unregisterKeySynthesisController, unregisterWebFocus } from "../helper/key_synthesis";
import { clearWindowNativeMouseTracked } from "../helper/cursor_feed";
import web_webview from "@ohos.web.webview";
import { WindowRectEventWrap, WindowRectSnapshot, WindowSizeEventWrap } from "./WindowEventTypes";
import { WindowAttachmentRegistry } from "./WindowAttachmentRegistry";
import { BridgeSurfaceRegion, SubWindowOptions } from "../ability/type";

export { SubWindowOptions } from "../ability/type";
export { WindowRectEventWrap, WindowRectSnapshot, WindowSizeEventWrap } from "./WindowEventTypes";

export interface WindowFocusEventWrap {
  windowId: number;
  focused: boolean;
  sourceWindow?: window.Window;
}

export interface WindowAvoidAreaEventWrap {
  windowId: number;
  type: number;
  area: object;
}

interface WindowEntry {
  window: window.Window;
  storage?: LocalStorage;
  focusOnShow?: boolean;
  // Phase 2 (design.md D3): per-window windowRectChange handler reference, stored so
  // destroyWindow/removeWindow can call win.off("windowRectChange", handler) to avoid
  // leaking the listener past window destruction.
  rectChangeHandler?: (options: window.RectChangeOptions) => void;
  avoidAreaChangeHandler?: (options: window.AvoidAreaOptions) => void;
  focusChangeHandler?: (eventType: window.WindowEventType) => void;
  // Set to true while destroyWindow() is in flight so callbacks and queries for a
  // closing window fail/ignore promptly instead of mutating tearing-down state.
  destroying: boolean;
  destroyPromise?: Promise<void>;
}

export interface WindowRectSample {
  id?: number;
  snapshot?: WindowRectSnapshot;
}

export const INDEPENDENT_WINDOW_ID_PARAMETER = "openharmony.ability.windowId";

export interface WindowOwner {
  ownerStage?: window.WindowStage;
  ownerContext?: common.UIAbilityContext;
  hasModuleOwner?: boolean;
  independentWindowAbility?: string;
}

interface DeferredAbilityWindow extends WindowOwner {
  options: SubWindowOptions;
  start: () => void;
  cancel: () => void;
}

interface PendingAbilityWindow {
  options: SubWindowOptions;
  resolve: () => void;
  reject: (error: Error) => void;
  claimed: boolean;
  canceled: boolean;
}

export interface WindowOperationOptions {
  window?: window.Window;
  beforeRun?: () => void;
}

export interface WindowRestoreOptions extends WindowOperationOptions {
  onlyIfMinimized?: boolean;
  focus?: boolean;
}

interface FullscreenRestoreState {
  rect: window.Rect;
  maximized: boolean;
}

interface FreeWindowModeApi {
  isInFreeWindowMode?: () => boolean;
}

export interface WindowPosition {
  x: number;
  y: number;
}

// Enum of window kinds. All UIAbility windows are equal, no primary/subordinate distinction.
export enum WindowKind {
  UIAbility, // All UIAbility main windows (id=0 or id>0, equivalent)
  Float, // Float sub-window created by windowStage.createSubWindow
}

interface CloseListenerEntry {
  win: window.Window;
  listener: () => Promise<boolean>;
}

type CloseRequestInterceptor = (windowId: number, targetWindow?: window.Window) => boolean;

export class WindowManager {
  private static instance: WindowManager | null = null;
  private context: common.UIAbilityContext;
  private activeAbilityStages: Set<window.WindowStage> = new Set();
  private stageContexts: WeakMap<window.WindowStage, common.UIAbilityContext> = new WeakMap();
  private uiAbilityStages: Map<number, window.WindowStage> = new Map();
  // Per-instance UIAbilityContext (keyed by windowId). Needed to terminate a
  // specific secondary instance via context.terminateSelf() — the process-level
  // `this.context` only refers to the first instance, so without this map a
  // secondary instance cannot be truly closed (only hidden via hideAbility).
  private uiAbilityContexts: Map<number, common.UIAbilityContext> = new Map();
  private windows: Map<number, WindowEntry> = new Map();
  private creatingWindows: Map<number, Promise<number>> = new Map();
  private independentWindowAbility?: string;
  private pendingAbilityWindows: Map<number, PendingAbilityWindow> = new Map();
  private deferredAbilityWindows: Map<number, DeferredAbilityWindow> = new Map();
  private closeInterceptors: Set<CloseRequestInterceptor> = new Set();
  private closeListeners: Map<number, CloseListenerEntry> = new Map();
  private stageCloseListeners: Map<window.Window, () => Promise<boolean>> = new Map();
  private stageWindowFocusListeners: Map<window.Window, (event: window.WindowEventType) => void> =
    new Map();
  private mainWindowRectSubscribed: WeakSet<window.Window> = new WeakSet();
  private windowCloseSubscribers: Set<(windowId: number) => void> = new Set();

  pendingWindowModuleName(windowId: number): string | undefined {
    return this.pendingAbilityWindows.get(windowId)?.options.nativeModuleName;
  }

  registerCloseRequestInterceptor(
    handler: (windowId: number, targetWindow?: window.Window) => boolean,
  ): () => void {
    this.closeInterceptors.add(handler);
    return (): void => {
      this.closeInterceptors.delete(handler);
    };
  }

  requestWindowClose(windowId: number, targetWindow?: window.Window): boolean {
    const win = targetWindow ?? this.getWindow(windowId);
    for (const handler of this.closeInterceptors.values()) {
      try {
        if (handler(windowId, win)) {
          hilog.info(
            0x1999,
            "WindowManager",
            "window close intercepted windowId=%{public}d handlers=%{public}d",
            windowId,
            this.closeInterceptors.size,
          );
          return true;
        }
      } catch (error) {
        hilog.warn(
          0x1999,
          "WindowManager",
          "close interceptor failed windowId=%{public}d: %{public}s",
          windowId,
          String(error),
        );
      }
    }
    hilog.info(
      0x1999,
      "WindowManager",
      "window close not intercepted windowId=%{public}d handlers=%{public}d",
      windowId,
      this.closeInterceptors.size,
    );
    return false;
  }

  private registerCloseListener(
    win: window.Window,
    windowId: number,
    registeredEntry?: WindowEntry,
    expectedStage?: window.WindowStage,
  ): void {
    if (deviceInfo.sdkApiVersion < 15) return;
    if (expectedStage ? this.stageCloseListeners.has(win) : this.closeListeners.has(windowId)) {
      return;
    }
    const listener = async (): Promise<boolean> => {
      hilog.info(0x1999, "WindowManager", "windowWillClose fired windowId=%{public}d", windowId);
      if (registeredEntry !== undefined) {
        const current = this.windows.get(windowId);
        if (current !== registeredEntry || current.window !== win || current.destroying) {
          hilog.info(
            0x1999,
            "WindowManager",
            "windowWillClose ignored windowId=%{public}d (entry/stage mismatch)",
            windowId,
          );
          return false;
        }
      } else if (expectedStage !== undefined && !this.activeAbilityStages.has(expectedStage)) {
        hilog.info(
          0x1999,
          "WindowManager",
          "windowWillClose ignored windowId=%{public}d (stage inactive)",
          windowId,
        );
        return false;
      }
      return this.requestWindowClose(windowId, win);
    };
    try {
      win.on("windowWillClose", listener);
      if (expectedStage !== undefined) {
        this.stageCloseListeners.set(win, listener);
      } else {
        this.closeListeners.set(windowId, { win, listener });
      }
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
  // Per-window attachments (WebviewControllers / UIContexts / component roots /
  // vibrancy state / deferred componentRoot callbacks). Extracted to its own class
  // (issue #87 major-5); facade methods below keep the WindowManager API unchanged.
  private attachments: WindowAttachmentRegistry = new WindowAttachmentRegistry();
  // transparentFlags tracks each UIAbility window's transparent flag (keyed by windowId).
  // Set in registerUIAbilityStage, queried by DefaultXComponent.aboutToAppear to apply
  // setWindowBackgroundColor/setWindowContainerColor after the window is fully ready.
  private transparentFlags: Map<number, boolean> = new Map();

  // windowKinds tracks each window's kind (UIAbility or Float) by windowId.
  // Used by isUIAbilityMainWindow() — windowId=0 is NOT special, all UIAbility
  // windows (id=0 or id>0) are equal and system-managed.
  private windowKinds: Map<number, WindowKind> = new Map();

  // windowOpQueues: Per-window operation serialization queue. Window operations (maximize, recover,
  // fullscreen, minimize) are async Promises that must not overlap — e.g., calling
  // maximize while a fullscreen-exit recover() is still pending causes race conditions.
  // Each window gets its own Promise chain; new ops are appended via .then().
  private windowOpQueues: WeakMap<window.Window, Promise<void>> = new WeakMap();

  // preMaximizeRects: floating rect captured right before maximize(). WMS recover()
  // re-computes the floating position via GetFullScreenToFloatingRect (pointer-anchored —
  // designed for drag-off-titlebar unmaximize), so a programmatic recover() lands the
  // window near the cursor (top-right when triggered from the ❐ title-bar button) instead
  // of the pre-maximize position. recoverWindow() moveTo()s back to the saved rect.
  // has()-guarded on save: a second maximize while already maximized keeps the FIRST
  // floating rect (the current rect would be the maximized one). Cleared on use and in
  // removeWindow.
  private preMaximizeRects: WeakMap<window.Window, window.Rect> = new WeakMap();
  private fullscreenRestoreStates: WeakMap<window.Window, FullscreenRestoreState> = new WeakMap();
  private legacyTargetApiBelow14?: boolean;
  private windowSurfaceBlurRadii: WeakMap<window.Window, number> = new WeakMap();
  private windowSurfaceBlurCallbacks: WeakMap<window.Window, Set<(radius: number) => void>> =
    new WeakMap();

  // Track the last focused window via WINDOW_ACTIVE (kept for backward compat / debugging)
  private lastFocusedWindow: window.Window | null = null;
  private lastFocusedWindowId: number = -1;

  // Track the window the user last physically touched (onTouch-based).
  // Unlike WINDOW_ACTIVE, onTouch only fires on actual user touch — immune to
  // cascade broadcasts, GoForeground events, and programmatic showWindow().
  // Semantically equivalent to macOS Key Window / Windows Foreground Window.
  private lastUserInteractedWindowId: number = -1;

  // Pending window action for StatusBar menu race condition fix
  // When a tray menu item is clicked, the system triggers onNewWant → GoForeground
  // which can undo our window operations (minimize/hide/close).
  // Solution: defer window operations until WINDOW_ACTIVE/WINDOW_SHOWN event fires.
  private pendingAction: (() => void) | null = null;
  private cleanupTimer: number | null = null;

  private rectChangeCallbacks: Set<(options: WindowRectEventWrap) => void> = new Set();
  private focusChangeCallbacks: Set<(options: WindowFocusEventWrap) => void> = new Set();
  private avoidAreaChangeCallbacks: Set<(options: WindowAvoidAreaEventWrap) => void> = new Set();
  private windowClosedCallbacks: Set<(windowId: number) => void> = new Set();
  private windowCloseRequestedCallbacks: Set<(windowId: number) => void> = new Set();
  private windowStatusChangeCallbacks: Set<(windowId: number, status: number) => void> = new Set();

  private constructor(context: common.UIAbilityContext) {
    this.context = context;
  }

  static init(context: common.UIAbilityContext): void {
    if (!WindowManager.instance) {
      hilog.info(DOMAIN, "WindowManager", "WindowManager initialized");
      WindowManager.instance = new WindowManager(context);
    } else if (!WindowManager.instance.uiAbilityStages.has(0)) {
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

  // Exposes the UIAbilityContext so NativeAbility.startUIAbility can call
  // context.startAbility without holding its own reference (WindowManager is the
  // shared singleton across EntryAbility instances in the same process).
  getContext(): common.UIAbilityContext {
    return this.context;
  }

  // Whether the primary (first-instance) WindowStage has been registered.
  // Unified registration for all UIAbility WindowStages (id=0 first instance
  // or id>0 subsequent instances — equal, no primary/subordinate distinction).
  // Stores stage in uiAbilityStages, sets windowKinds, and registers focus tracking.
  registerUIAbilityStage(
    windowId: number,
    windowStage: window.WindowStage,
    context: common.UIAbilityContext,
    transparent: boolean = false,
    trackWindow: boolean = true,
  ): void {
    const wid = Number(windowId);
    this.activeAbilityStages.add(windowStage);
    this.stageContexts.set(windowStage, context);
    this.uiAbilityStages.set(wid, windowStage);
    this.uiAbilityContexts.set(wid, context);
    if (wid === 0) this.context = context;
    this.windowKinds.set(wid, WindowKind.UIAbility);
    this.transparentFlags.set(wid, transparent);
    hilog.info(
      DOMAIN,
      "WindowManager",
      "UIAbility stage registered: id=%{public}d transparent=%{public}s",
      wid,
      String(transparent),
    );

    // Register focus tracking for this window
    try {
      const mainWindow = windowStage.getMainWindowSync();
      if (trackWindow) {
        this.detachStageWindowListeners(windowStage);
        this.registerFocusTracking(mainWindow, wid, undefined, windowStage);
        this.registerCloseListener(mainWindow, wid, undefined, windowStage);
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

    // Transparency is applied in createWebview (when data.transparent=true),
    // not here — onWindowStageCreate is too early (setWindowBackgroundColor
    // fails with "window state is abnormal"). createWebview runs after the
    // window is fully ready, so setWindowContainerColor succeeds there.
  }

  private detachStageWindowListeners(stage: window.WindowStage): void {
    try {
      const win = stage.getMainWindowSync();
      const focus = this.stageWindowFocusListeners.get(win);
      if (focus !== undefined) {
        this.stageWindowFocusListeners.delete(win);
        try {
          win.off("windowEvent", focus);
        } catch {}
      }
      const close = this.stageCloseListeners.get(win);
      if (close !== undefined) {
        this.stageCloseListeners.delete(win);
        try {
          win.off("windowWillClose", close);
        } catch {}
      }
      if (this.lastFocusedWindow === win) {
        this.lastFocusedWindow = null;
        this.lastFocusedWindowId = -1;
      }
    } catch {}
  }

  isStageCurrent(windowId: number, expectedStage?: window.WindowStage): boolean {
    const wid = Number(windowId);
    const stage = this.uiAbilityStages.get(wid);
    if (stage === undefined) {
      return false;
    }
    return expectedStage === undefined || stage === expectedStage;
  }

  unregisterUIAbilityStage(windowId: number, expectedStage?: window.WindowStage): void {
    const wid = Number(windowId);
    const currentStage = this.uiAbilityStages.get(wid);
    const cancelDeferredForStage = (stage: window.WindowStage): void => {
      for (const pair of Array.from(this.deferredAbilityWindows.entries())) {
        if (pair[1].ownerStage === stage) this.cancelDeferredWindowCreation(pair[0]);
      }
    };
    if (expectedStage !== undefined && currentStage !== expectedStage) {
      cancelDeferredForStage(expectedStage);
      if (this.activeAbilityStages.delete(expectedStage)) {
        this.detachStageWindowListeners(expectedStage);
      }
      return;
    }
    const targetStage = expectedStage ?? currentStage;
    if (targetStage !== undefined) {
      cancelDeferredForStage(targetStage);
      this.activeAbilityStages.delete(targetStage);
      this.detachStageWindowListeners(targetStage);
    }
    if (wid === 0) {
      const boundStages = Array.from(this.uiAbilityStages.values());
      for (const candidate of this.activeAbilityStages) {
        if (!boundStages.includes(candidate)) {
          this.uiAbilityStages.set(0, candidate);
          const ctx = this.stageContexts.get(candidate);
          if (ctx !== undefined) {
            this.uiAbilityContexts.set(0, ctx);
            this.context = ctx;
          }
          return;
        }
      }
      for (const pair of Array.from(this.deferredAbilityWindows.entries())) {
        if (pair[1].ownerStage === undefined) {
          this.cancelDeferredWindowCreation(pair[0]);
        }
      }
    }
    this.removeCloseListener(wid);
    this.clearWindowState(wid);
    this.uiAbilityStages.delete(wid);
    const pending = this.pendingAbilityWindows.get(wid);
    if (pending && !pending.canceled) {
      // A native setter or content load can outlive its destroyed WindowStage.
      pending.canceled = true;
      pending.reject(new Error(`Ability window ${wid} creation was canceled`));
    }
    hilog.info(DOMAIN, "WindowManager", "UIAbility stage unregistered: id=%{public}d", wid);
  }

  // Single source of truth for per-window state cleanup (issue #87 major-5): both
  // unregisterUIAbilityStage and removeWindow delegate here, so the two paths can
  // never drift apart again (they had diverged: one cleared transparentFlags/
  // windowKinds, the other preMaximizeRects).
  private clearWindowState(wid: number): void {
    const hadKind = this.windowKinds.has(wid);
    const win = this.getWindow(wid);
    if (win) {
      this.windowOpQueues.delete(win);
      this.preMaximizeRects.delete(win);
      this.fullscreenRestoreStates.delete(win);
      this.windowSurfaceBlurRadii.delete(win);
      this.windowSurfaceBlurCallbacks.delete(win);
      clearClipboardEnabled(wid, win);
      clearZoomHotkeysEnabled(wid, win);
    }
    clearClipboardEnabled(wid);
    clearZoomHotkeysEnabled(wid);
    this.uiAbilityContexts.delete(wid);
    this.windowKinds.delete(wid);
    this.transparentFlags.delete(wid);
    this.attachments.clearWindow(wid);
    if (this.lastFocusedWindowId === wid) {
      this.lastFocusedWindowId = -1;
      this.lastFocusedWindow = null;
    }
    if (this.lastUserInteractedWindowId === wid) {
      this.lastUserInteractedWindowId = -1;
    }
    if (wid > 0 && hadKind) {
      this.emitCallback(this.windowClosedCallbacks, wid);
      for (const subscriber of Array.from(this.windowCloseSubscribers)) {
        try {
          subscriber(wid);
        } catch {}
      }
    }
    clearWindowNativeMouseTracked(wid);
    unregisterKeySynthesisController(wid);
    unregisterWebFocus(wid);
  }

  onWindowClosed(listener: (windowId: number) => void): () => void {
    this.windowCloseSubscribers.add(listener);
    return (): void => {
      this.windowCloseSubscribers.delete(listener);
    };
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
    for (const pair of this.uiAbilityStages.entries()) {
      try {
        if (pair[1].getMainWindowSync() === win) {
          return pair[0];
        }
      } catch {}
    }
    return undefined;
  }

  private resolveManagedWindowId(win: window.Window, hintWindowId: number): number | undefined {
    return hintWindowId > 0 && this.windows.get(hintWindowId)?.window === win
      ? hintWindowId
      : this.findManagedWindowId(win);
  }

  isUIAbilityWindow(win: window.Window, hintWindowId?: number): boolean {
    if (hintWindowId !== undefined && hintWindowId > 0) {
      const wid = Number(hintWindowId);
      if (this.isUIAbilityMainWindow(wid)) {
        const stageWin = this.getWindow(wid);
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
    const decorations = entry.storage?.get<boolean>("decorations") ?? true;
    const fullscreen = entry.storage?.get<boolean>("fullscreen") ?? false;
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

  // Whether the given window is a UIAbility main window.
  // Such windows are system-managed: win.resize()/moveWindowTo() return 1300002,
  // decorations are system-provided, and per-button enable flags are no-ops.
  // windowId=0 alone must NOT be used for this judgement — a subsequent UIAbility
  // instance has id>0 but is still a system-managed main window.
  isUIAbilityMainWindow(windowId: number): boolean {
    const wid = Number(windowId);
    return this.windowKinds.get(wid) === WindowKind.UIAbility;
  }

  // Query whether a UIAbility window was created with transparent=true.
  isTransparent(windowId: number): boolean {
    const wid = Number(windowId);
    return this.transparentFlags.get(wid) === true;
  }

  /** API 20 requires an opaque inactive color; composite against the window's theme. */
  inactiveContainerColor(win: window.Window, color: number): string {
    const alpha = (color >>> 24) / 255;
    let background = 0xff000000;
    if (alpha < 1) {
      try {
        background =
          win
            .getUIContext()
            .getHostContext()
            ?.resourceManager.getColorSync($r("sys.color.comp_background_primary").id) ??
          background;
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

  /** Bound phone-local placement using the resized window's physical dimensions. */
  async resolveWindowPosition(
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

  // Serialize an async window operation per-window. Each window gets its own Promise
  // chain; new ops are appended via .then() so they wait for the previous op to settle.
  // Errors in one op do NOT block subsequent ops (the chain always continues via .catch).
  // This prevents race conditions like fullscreen-exit (recover) racing with a subsequent
  // maximize call.
  serializeOp(
    windowId: number,
    op: () => Promise<void>,
    win: window.Window | undefined = this.getWindow(windowId),
  ): Promise<void> {
    const wid = Number(windowId);
    if (!win) {
      return Promise.reject(new Error(`Window ${wid} is not ready for an operation`));
    }
    // Logical zero is local to a component host. Native Window objects retain
    // independent queues and snapshots even when callers use the same alias.
    const prev = this.windowOpQueues.get(win) ?? Promise.resolve();
    hilog.debug(
      DOMAIN,
      "WindowManager",
      "serializeOp: window %{public}d queued (had prior=%{public}s)",
      wid,
      String(this.windowOpQueues.has(win)),
    );
    // Return the actual result to awaitable callers. Only the queue tail recovers
    // failures, so a rejected operation does not block later operations.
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

  // Apply transparent background + container color to a UIAbility main window.
  // Called by DefaultXComponent.aboutToAppear (window fully ready there).
  // Active is transparent; inactive uses the opaque theme background required by API 20.
  async applyTransparentBackground(windowId: number): Promise<void> {
    const wid = Number(windowId);
    const isTrans = this.isTransparent(wid);
    hilog.debug(
      DOMAIN,
      "WindowManager",
      "applyTransparentBackground: windowId=%{public}d isTransparent=%{public}s",
      wid,
      String(isTrans),
    );
    if (!isTrans) {
      return;
    }
    const stage = this.uiAbilityStages.get(wid);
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
          mainWindow.setWindowContainerColor(
            "#00000000",
            this.inactiveContainerColor(mainWindow, 0),
          );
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

  // Register WINDOW_ACTIVE listener for focus tracking
  // Also listens for RESUMED/WINDOW_ACTIVE to consume pending actions
  private registerFocusTracking(
    win: window.Window,
    windowId: number,
    registeredEntry?: WindowEntry,
    expectedStage?: window.WindowStage,
  ): void {
    const handler = (eventType: window.WindowEventType): void => {
      if (registeredEntry !== undefined) {
        const current = this.windows.get(windowId);
        if (current !== registeredEntry || current.window !== win || current.destroying) {
          return;
        }
        if (eventType === window.WindowEventType.WINDOW_DESTROYED) {
          this.removeWindow(windowId, win);
          return;
        }
      } else if (expectedStage !== undefined && !this.activeAbilityStages.has(expectedStage)) {
        return;
      }
      // Track last focused window
      if (eventType === window.WindowEventType.WINDOW_ACTIVE) {
        this.lastFocusedWindow = win;
        this.lastFocusedWindowId = windowId;
        // Keep tray-menu window targeting in sync with activation. Clicks inside
        // the web content area are consumed by the embedded webview surface before
        // ArkUI bubbles them (MainPage/FloatPage root onTouch only sees title-bar /
        // non-web clicks), so onTouch alone can miss every interaction with a
        // window whose user focus came via the web page. WINDOW_ACTIVE is the
        // platform-level signal that this window is the one the user brought
        // forward; tray predefined actions (copy/cut/selectAll/...) then target it.
        this.lastUserInteractedWindowId = windowId;
        hilog.info(DOMAIN, "WindowManager", "Last focused window updated: id=%{public}d", windowId);
        this.emitCallback<WindowFocusEventWrap>(this.focusChangeCallbacks, {
          windowId,
          focused: true,
          sourceWindow: win,
        });
      } else if (eventType === window.WindowEventType.WINDOW_INACTIVE) {
        this.emitCallback<WindowFocusEventWrap>(this.focusChangeCallbacks, {
          windowId,
          focused: false,
          sourceWindow: win,
        });
      }
      if (
        eventType === window.WindowEventType.WINDOW_INACTIVE ||
        eventType === window.WindowEventType.WINDOW_HIDDEN
      ) {
        getMenuBarPort(win)?.onWindowFocusLost?.(windowId);
      }

      // Consume pending action when system foreground transition completes
      // WINDOW_ACTIVE: window gained focus (marks end of foreground transition)
      // WINDOW_SHOWN: window is visible (alternative trigger)
      if (
        eventType === window.WindowEventType.WINDOW_ACTIVE ||
        eventType === window.WindowEventType.WINDOW_SHOWN
      ) {
        if (this.hasPendingAction()) {
          hilog.info(
            DOMAIN,
            "WindowManager",
            "System foreground transition complete (event: %{public}s), executing pending action",
            eventType === window.WindowEventType.WINDOW_ACTIVE ? "WINDOW_ACTIVE" : "WINDOW_SHOWN",
          );
          this.consumePendingAction();
        }
      }
    };
    win.on("windowEvent", handler);
    if (registeredEntry !== undefined) {
      registeredEntry.focusChangeHandler = handler;
    } else if (expectedStage !== undefined) {
      this.stageWindowFocusListeners.set(win, handler);
    }
  }

  // Get the last focused window via WINDOW_ACTIVE (kept for backward compat)
  getFocusedWindow(): window.Window | null {
    return this.lastFocusedWindow;
  }

  // Get the last focused window ID
  getFocusedWindowId(): number {
    return this.lastFocusedWindowId;
  }

  // ─── User Interaction Tracking (onTouch-based window targeting) ───
  //
  // Called from page root Stack.onTouch() (MainPage/FloatPage, D8) when the user physically touches a window.
  // ArkUI onTouch bubbles from child to parent, covering MenuBarComponent + webview + drag bars.
  // Used by tray menu to determine which window to operate on.
  setUserInteractedWindow(windowId: number): void {
    this.lastUserInteractedWindowId = windowId;
    hilog.info(DOMAIN, "WindowManager", "User interacted with window: id=%{public}d", windowId);
  }

  // Get the window the user last physically touched (for Tray menu path)
  getUserInteractedWindow(): window.Window | null {
    if (this.lastUserInteractedWindowId < 0) {
      return null;
    }
    return this.getWindow(this.lastUserInteractedWindowId) ?? null;
  }

  // Get the ID of the window the user last physically touched
  getUserInteractedWindowId(): number {
    return this.lastUserInteractedWindowId;
  }

  // Reset user interaction tracking after window becomes invisible (minimize/hide/close).
  // Subsequent tray menu operations will fall back to main window.
  resetUserInteractionTracking(): void {
    this.lastUserInteractedWindowId = -1;
  }

  // ─── Window Operation Wrappers ───
  // These wrappers ensure resetUserInteractionTracking() is called after operations
  // that make a window invisible (minimize/hide/close).

  /**
   * Minimize with guard against OHOS system focus restoration.
   *
   * When a status-bar tray menu closes, the system may automatically restore
   * focus to the main window (WINDOW_ACTIVE). If win.minimize() runs
   * immediately, the system's focus restoration can race ahead and pop the
   * window back ("flash": shrink then restore). Defer minimize() until
   * WINDOW_ACTIVE settles; if it never fires, a 50ms timeout falls back to
   * direct minimize. Mirrors the fb33ff1 minimizeWithRestoreGuard.
   *
   * Returns a Promise that resolves only after win.minimize() settles, so the
   * serializeOp slot stays held for the whole deferred minimize — a subsequent
   * queued op (maximize/recover) cannot reorder ahead of it.
   */
  private minimizeWithRestoreGuard(win: window.Window, windowId: number): Promise<void> {
    return new Promise<void>((resolve) => {
      let consumed = false;
      const finish = () => {
        try {
          win.off("windowEvent", onWindowEvent);
        } catch (_) {}
      };
      const doMinimize = () => {
        if (consumed) return;
        consumed = true;
        finish();
        hilog.info(DOMAIN, "WindowManager", "minimizeWithRestoreGuard: minimizing (settled)");
        win
          .minimize()
          .then(() => resolve())
          .catch((err: ESObject) => {
            hilog.warn(
              DOMAIN,
              "WindowManager",
              "minimizeWithRestoreGuard minimize failed (window %{public}d): %{public}s",
              windowId,
              String(err),
            );
            resolve();
          });
      };
      const onWindowEvent = (eventType: window.WindowEventType) => {
        if (!consumed && eventType === window.WindowEventType.WINDOW_ACTIVE) {
          hilog.info(DOMAIN, "WindowManager", "minimizeWithRestoreGuard: WINDOW_ACTIVE fired");
          doMinimize();
        }
      };
      try {
        win.on("windowEvent", onWindowEvent);
      } catch (_) {
        hilog.warn(
          DOMAIN,
          "WindowManager",
          "minimizeWithRestoreGuard: windowEvent unsupported, direct minimize",
        );
        win
          .minimize()
          .then(() => resolve())
          .catch(() => resolve());
        return;
      }
      hilog.info(
        DOMAIN,
        "WindowManager",
        "minimizeWithRestoreGuard: waiting for WINDOW_ACTIVE (50ms fallback)",
      );
      setTimeout(doMinimize, 50);
    });
  }

  minimizeWindow(windowId: number): void {
    // 拦截:FLAG_MINIMIZABLE 为 0 时,不允许最小化(问题四:语义错位修复)
    if (!this.getDecorationFlag(windowId, "minimizable")) {
      hilog.warn(
        DOMAIN,
        "WindowManager",
        "minimizeWindow blocked: minimizable flag not set (window %{public}d)",
        windowId,
      );
      return;
    }
    this.withWindow(windowId, "minimizeWindow", (win: window.Window) => {
      // Serialize: minimize can race with maximize/recover/fullscreen. The guard's
      // Promise keeps the serialization slot held until the deferred minimize
      // settles, preserving op ordering.
      this.serializeOp(windowId, () =>
        this.minimizeWithRestoreGuard(win, windowId).then(() => {
          // Only reset tracking if the minimized window was the last interacted one
          if (this.lastUserInteractedWindowId === windowId) {
            this.resetUserInteractionTracking();
          }
        }),
      );
    });
  }

  focusWindow(windowId: number): void {
    this.withWindow(windowId, "focusWindow", (win: window.Window) => {
      this.fireAndForget(win.raiseToAppTop(), "focusWindow", windowId, () => {
        hilog.debug(
          DOMAIN,
          "WindowManager",
          "focusWindow: window %{public}d raised to top",
          windowId,
        );
      });
    });
  }

  setWindowFocusable(windowId: number, focusable: boolean): void {
    this.withWindow(windowId, "setWindowFocusable", (win: window.Window) => {
      this.fireAndForget(win.setWindowFocusable(focusable), "setWindowFocusable", windowId, () => {
        hilog.debug(
          DOMAIN,
          "WindowManager",
          "setWindowFocusable: window %{public}d focusable=%{public}s",
          windowId,
          String(focusable),
        );
      });
    });
  }

  setWindowTouchable(windowId: number, touchable: boolean): void {
    // setWindowTouchable returns a Promise; 401/1300002/1300003 reject asynchronously;
    // the unified fireAndForget catch prevents the unhandled-reject crash (Rust does
    // not perceive the failure — TSFN fire-and-forget, see set_window_touchable docs).
    this.withWindow(windowId, "setWindowTouchable", (win: window.Window) => {
      this.fireAndForget(win.setWindowTouchable(touchable), "setWindowTouchable", windowId, () => {
        hilog.debug(
          DOMAIN,
          "WindowManager",
          "setWindowTouchable: window %{public}d touchable=%{public}s",
          windowId,
          String(touchable),
        );
      });
    });
  }

  // ─── Window operations (ohos-window-ops) ───

  moveWindowTo(windowId: number, x: number, y: number): void {
    this.withWindow(windowId, "moveWindowTo", (win: window.Window) => {
      this.fireAndForget(win.moveWindowTo(x, y), "moveWindowTo", Number(windowId));
    });
  }

  resizeWindow(windowId: number, width: number, height: number): void {
    this.withWindow(windowId, "resizeWindow", (win: window.Window) => {
      this.fireAndForget(win.resize(width, height), "resizeWindow", Number(windowId));
    });
  }

  // --- pre-maximize rect snapshot helpers (shared with WindowPlugin's tao bridge path) ---
  // WMS recover() re-anchors the floating rect to the pointer (GetFullScreenToFloatingRect);
  // these snapshot/restore the pre-maximize position so any maximize→recover pair —
  // FloatPage title-bar buttons OR the tao set_maximized bridge (WindowPlugin.windowCommand,
  // which cannot delegate to maximizeWindow/recoverWindow without losing its await
  // completion semantics) — lands back where it started.
  snapshotPreMaximizeRect(_windowId: number, win: window.Window): void {
    // has-guard: if already maximized, keep the first snapshot — the live rect
    // would be the maximized fullscreen one.
    if (!this.preMaximizeRects.has(win)) {
      this.preMaximizeRects.set(win, win.getWindowProperties().windowRect);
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
      // Position restore is best-effort: the caller's recover() already succeeded —
      // a moveWindowTo failure must not surface as a recover failure.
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
        this.snapshotPreMaximizeRect(windowId, win);
        await win.maximize(window.MaximizePresentation.FOLLOW_APP_IMMERSIVE_SETTING);
        hilog.info(DOMAIN, "WindowManager", "maximizeWindow %{public}d OK", windowId);
      },
      win,
    );
  }

  async setWindowTopmost(windowId: number, topmost: boolean): Promise<void> {
    const win = this.getWindow(windowId);
    if (!win) {
      throw new Error(`setWindowTopmost: window ${windowId} not found`);
    }
    await this.setWindowTopmostForWindow(win, windowId, topmost);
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
    await win.setWindowTopmost(topmost);
    hilog.info(
      DOMAIN,
      "WindowManager",
      "setWindowTopmost %{public}d topmost=%{public}s OK",
      hintWindowId,
      String(topmost),
    );
  }

  async setWindowTitle(windowId: number, title: string): Promise<void> {
    const win = this.getWindow(windowId);
    if (!win) {
      throw new Error(`setWindowTitle: window ${windowId} not found`);
    }
    await this.setWindowTitleForWindow(win, windowId, title);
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
    await win.setWindowTitle(title);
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
    const actual = await win.setWindowLimits(limits);
    // Local test instrumentation (manual suite M36 min-size family greps this
    // OK echo to prove the call reached the system; the echo values are the
    // system's post-clamp result, not the dispatched contract).
    hilog.info(
      DOMAIN,
      "WindowManager",
      "setWindowLimits %{public}d OK: min=%{public}dx%{public}d max=%{public}dx%{public}d",
      this.resolveManagedWindowId(win, 0) ?? 0,
      actual.minWidth,
      actual.minHeight,
      actual.maxWidth,
      actual.maxHeight,
    );
  }

  setWindowLimits(windowId: number, minW: number, minH: number, maxW: number, maxH: number): void {
    this.withWindow(windowId, "setWindowLimits", (win: window.Window) => {
      this.fireAndForget(
        this.setWindowLimitsForWindow(win, minW, minH, maxW, maxH),
        "setWindowLimits",
        windowId,
      );
    });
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
        // Inspect the state after earlier maximize/recover/minimize operations settle.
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
    this.withWindow(windowId, "recoverWindow", (win: window.Window) => {
      // Serialize: recover can race with a pending maximize or fullscreen-enter.
      this.serializeOp(windowId, async (): Promise<void> => {
        // Capture pre-maximize rect before recover() so a synchronous RECOVER
        // callback fired inside WMS cannot clear this operation's snapshot.
        const saved = this.takePreMaximizeRect(win);
        try {
          // FOLLOW_APP_IMMERSIVE_SETTING preserves the existing fullscreen layout,
          // so no setWindowLayoutFullScreen(true) needed after recover.
          await win.recover();
        } catch (err) {
          this.restorePreMaximizeRectIfAbsent(win, saved);
          throw err as Error;
        }
        if (saved !== undefined) {
          await this.restorePreMaximizeRect(windowId, win, saved);
          hilog.info(
            DOMAIN,
            "WindowManager",
            "recoverWindow %{public}d OK (restored pre-maximize rect)",
            windowId,
          );
        } else {
          hilog.info(
            DOMAIN,
            "WindowManager",
            "recoverWindow %{public}d OK (no pre-maximize rect; WMS default position)",
            windowId,
          );
        }
      });
    });
  }

  async showWindowMethod(windowId: number): Promise<void> {
    if (this.isUIAbilityMainWindow(windowId)) {
      if (this.isMinimized(windowId)) {
        await this.restoreWindow(windowId, { onlyIfMinimized: true });
        return;
      }
      const win = this.getWindow(windowId);
      if (!win) {
        throw new Error(`showWindowMethod: window ${windowId} not found`);
      }
      await win.showWindow();
      hilog.info(DOMAIN, "WindowManager", "showWindowMethod raise %{public}d OK", windowId);
      return;
    }
    const win = this.getWindow(windowId);
    if (!win) {
      throw new Error(`showWindowMethod: window ${windowId} not found`);
    }
    await win.showWindow();
    hilog.info(DOMAIN, "WindowManager", "showWindowMethod %{public}d OK", windowId);
  }

  setFullscreen(windowId: number, on: boolean): void {
    this.fireAndForget(this.setFullscreenAsync(windowId, on), "setFullscreen", windowId);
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
        let sampledId: number | undefined;
        if (this.isFreeformDesktopWindow(win)) {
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
              options.beforeRun?.();
              await win.setTitleAndDockHoverShown(false, false);
            }
          } else {
            const previous = this.fullscreenRestoreStates.get(win);
            const savedPreMax = previous?.maximized ? this.preMaximizeRects.get(win) : undefined;
            await win.recover();
            this.fullscreenRestoreStates.delete(win);
            options.beforeRun?.();
            if (previous?.maximized) {
              await win.maximize(window.MaximizePresentation.EXIT_IMMERSIVE);
              this.restorePreMaximizeRectIfAbsent(win, savedPreMax);
            } else if (previous && previous.rect.width > 0 && previous.rect.height > 0) {
              // WMS recover() places the floating window near the pointer. Fullscreen
              // exit must instead restore the bounds from before entering fullscreen.
              await win.resize(previous.rect.width, previous.rect.height);
              options.beforeRun?.();
              await win.moveWindowTo(previous.rect.left, previous.rect.top);
            }
            if (isAbility) {
              options.beforeRun?.();
              await win.setTitleAndDockHoverShown(true, true);
            }
          }
        } else {
          try {
            await win.setWindowLayoutFullScreen(on);
            options.beforeRun?.();
            await win.setWindowSystemBarEnable(on ? [] : ["status", "navigation"]);
          } catch (error) {
            options.beforeRun?.();
            hilog.warn(
              DOMAIN,
              "WindowManager",
              "Fullscreen layout failed, trying window mode: %{public}s",
              String(error),
            );
            if (on) {
              await win.maximize(window.MaximizePresentation.ENTER_IMMERSIVE);
            } else {
              await win.recover();
            }
          }
        }
        options.beforeRun?.();
        if (floatEntry?.window === win) floatEntry.storage?.setOrCreate("fullscreen", on);
        try {
          const menuPort = getMenuBarPort(win, sampledId, false);
          menuPort?.onMenubarVisibility(targetId, !on);
          if (on) menuPort?.onMenuShown(targetId, false);
        } catch {}
      },
      win,
    );
  }

  // Group D decoration button bitfield: bit0 closable, bit1 maximizable, bit2 minimizable, bit3 resizable.
  // Only applies to Float sub-windows (writes LocalStorage); UIAbility main window is a no-op
  // (decorations are system-provided).
  // Read a decoration flag from LocalStorage (问题四: 拦截 API 执行路径)
  // key: 'closable' | 'maximizable' | 'minimizable' | 'resizable'
  // Returns true if not set (default = all available, backward compatible)
  getDecorationFlag(windowId: number, key: string): boolean {
    const entry = this.windows.get(windowId);
    if (!entry || !entry.storage) {
      return true; // default: allowed (no storage = main window or not yet initialized)
    }
    const val = entry.storage.get<boolean>(key);
    return val === undefined ? true : val;
  }

  setDecorationFlags(windowId: number, flags: number): void {
    const win = this.getWindow(windowId);
    if (!win) {
      throw new Error(`setDecorationFlags: window ${windowId} not found`);
    }
    this.setDecorationFlagsForWindow(win, windowId, flags);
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
    await pointer.setPointerVisible(visible);
  }

  setPointerStyle(windowId: number, style: number): void {
    // pointer.setPointerStyleSync needs the REAL OHOS window ID (from getWindowProperties().id),
    // not tao's placeholder windowId (0 for main window). Passing 0 succeeds but has no effect.
    // NOTE: called from Rust via NAPI func.call (via ArkHelper.setPointerStyle) — bare hilog
    // in this sync body throws "Argc mismatch" (NAPI re-entrancy, C5): the success log would
    // turn a success into a reported failure, and the catch log would swallow the original err.
    // Use console fallback (same escape hatch as safeLogError / getRealWindowId below).
    const win = this.getWindow(windowId);
    if (!win) {
      console.warn(`[WindowManager] setPointerStyle: window ${windowId} not found`);
      return;
    }
    try {
      const realWindowId = win.getWindowProperties().id;
      pointer.setPointerStyleSync(realWindowId, style as pointer.PointerStyle);
      console.info(
        `[WindowManager] setPointerStyle taoId=${windowId} realId=${realWindowId} style=${style} OK`,
      );
    } catch (err) {
      console.error(`[WindowManager] setPointerStyle ${windowId} failed: ${String(err)}`);
    }
  }

  // Resolve tao's windowId (0 = main window placeholder) to the REAL OHOS window ID
  // (getWindowProperties().id) required by native OH_WindowManager_* C APIs.
  // NOTE: called from Rust via NAPI func.call — hilog is FORBIDDEN in this body
  // (NAPI re-entrancy throws "Argc mismatch"); failure is expressed as -1.
  getRealWindowId(windowId: number): number {
    try {
      const win = this.getWindow(windowId);
      if (!win) {
        return -1;
      }
      const id = win.getWindowProperties().id;
      return typeof id === "number" ? id : -1;
    } catch (_err) {
      return -1;
    }
  }

  private isLegacyTargetApiBelow14(): boolean {
    if (this.legacyTargetApiBelow14 !== undefined) return this.legacyTargetApiBelow14;
    this.legacyTargetApiBelow14 = false;
    try {
      const flag = bundleManager.BundleFlag.GET_BUNDLE_INFO_DEFAULT;
      const raw = bundleManager.getBundleInfoForSelfSync(flag).targetVersion;
      const api = raw >= 1000 ? raw % 1000 : raw;
      this.legacyTargetApiBelow14 = api > 0 && api < 14;
    } catch {}
    return this.legacyTargetApiBelow14;
  }

  private isFreeformDesktopWindow(win: window.Window, status?: window.WindowStatusType): boolean {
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
    const s = status ?? win.getWindowStatus();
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
    const status = win.getWindowStatus();
    return (
      status === window.WindowStatusType.MAXIMIZE ||
      (status === window.WindowStatusType.FULL_SCREEN &&
        !this.fullscreenRestoreStates.has(win) &&
        this.isFreeformDesktopWindow(win, status) &&
        this.isLegacyTargetApiBelow14())
    );
  }

  isMaximized(windowId: number): boolean {
    const win = this.getWindow(windowId);
    if (!win) {
      return false;
    }
    return this.isWindowMaximized(win);
  }

  isMinimized(windowId: number): boolean {
    const win = this.getWindow(windowId);
    if (!win) {
      return false;
    }
    return win.getWindowStatus() === window.WindowStatusType.MINIMIZE;
  }

  // Destroy a window and clean up all resources.
  // Works for both main window (id=0) and sub-windows.
  async destroyWindow(windowId: number): Promise<void> {
    // 拦截:FLAG_CLOSABLE 为 0 时,不允许关闭(问题四:语义错位修复)
    if (!this.getDecorationFlag(windowId, "closable")) {
      throw new Error(`Window ${windowId} is not closable`);
    }
    if (this.isUIAbilityMainWindow(windowId)) {
      const wid = Number(windowId);
      const context = this.uiAbilityContexts.get(wid);
      if (!context) {
        throw new Error(`No Ability context for window ${windowId}`);
      }
      const stage = this.uiAbilityStages.get(wid);
      await context.terminateSelf();
      if (this.uiAbilityContexts.get(wid) === context) {
        this.removeWindow(wid, undefined, stage);
        this.unregisterUIAbilityStage(wid, stage);
      }
      return;
    }
    await this.destroyFloatingWindow(windowId);
  }

  // Close a window for real (not hide).
  // - UIAbility main window (id=0 first instance or id>0 subsequent instance):
  //   terminate the Ability instance via context.terminateSelf(). This truly
  //   closes the instance (removed from recent tasks), distinct from hideAbility
  //   which only backgrounds it. The first instance (id=0) terminating == app
  //   exit; secondary instances (id>0) terminating == that instance only exits.
  // - Float sub-window: win.destroyWindow() + removeWindow cleanup.
  async closeWindow(windowId: number): Promise<void> {
    if (this.isUIAbilityMainWindow(windowId)) {
      const context = this.uiAbilityContexts.get(windowId);
      if (!context) {
        throw new Error(`No Ability context for window ${windowId}`);
      }
      await context.terminateSelf();
      return;
    }
    await this.destroyFloatingWindow(windowId);
  }

  private async destroyFloatingWindow(windowId: number): Promise<void> {
    const entry = this.windows.get(windowId);
    if (!entry) return;
    if (entry.destroyPromise !== undefined) return entry.destroyPromise;
    entry.destroying = true;
    const promise = (async (): Promise<void> => {
      try {
        await entry.window.destroyWindow();
        if (this.windows.get(windowId) === entry) this.removeWindow(windowId, entry.window);
      } catch (error) {
        entry.destroying = false;
        throw error as Error;
      }
    })();
    entry.destroyPromise = promise;
    try {
      await promise;
    } finally {
      if (entry.destroyPromise === promise) entry.destroyPromise = undefined;
    }
  }

  private logNotFound(op: string, windowId: number): void {
    hilog.warn(DOMAIN, "WindowManager", `%{public}s: window %{public}d not found`, op, windowId);
  }

  // ─── Boilerplate helpers (issue #87 major-5) ───
  // Centralize the two repeated patterns that used to be hand-written at every
  // window-op site: (1) getWindow null-check + warn + return; (2) fire-and-forget
  // Promise .then(ok-log).catch(warn-log).

  // Run `fn` with the window handle if it exists; otherwise warn-and-return.
  // The windowId is normalized (i64→BigInt NAPI marshalling) once, here.
  private withWindow(windowId: number, op: string, fn: (win: window.Window) => void): void {
    const wid = Number(windowId);
    const win = this.getWindow(wid);
    if (!win) {
      this.logNotFound(op, wid);
      return;
    }
    fn(win);
  }

  // Fire-and-forget a window-op Promise: optional success callback, unified failure
  // warn. The .catch runs in a Promise async callback (NOT a NAPI-reentrant call
  // stack), so hilog is safe here. The catch prevents unhandled-reject crashes;
  // Rust does not perceive the failure (TSFN fire-and-forget).
  private fireAndForget<T>(
    p: Promise<T>,
    op: string,
    windowId: number,
    onSuccess?: (v: T) => void,
  ): void {
    p.then((v: T) => {
      if (onSuccess) {
        onSuccess(v);
      }
    }).catch((err: ESObject) => {
      hilog.warn(
        DOMAIN,
        "WindowManager",
        "%{public}s %{public}d failed: %{public}s",
        op,
        windowId,
        String(err),
      );
    });
  }

  // Hide the entire Ability (app) to background.
  // Equivalent to macOS Cmd+H (hide:) — all windows become invisible, process stays alive.
  async hideAbility(): Promise<void> {
    await this.hideWithRestoreGuard();
  }

  /**
   * Hide with guard against OHOS system focus restoration.
   *
   * Same race as minimizeWithRestoreGuard, but for context.hideAbility(): when a
   * status-bar tray menu closes, the system restores focus to the app
   * (startSceneFromOther, focusedOnShow:true → RequestSceneSessionActivation).
   * If hideAbility() runs immediately, that activation can land AFTER the hide
   * request and pull the scene back to the foreground, undoing the hide.
   * Defer the hide until the main window's WINDOW_ACTIVE settles; if it never
   * fires, a 50ms timeout falls back to direct hide. Mirrors the proven
   * minimizeWithRestoreGuard pattern. Intentionally NOT wrapped in
   * serializeOp: hide is an AbilityManager-level app op, not a per-window
   * WMS op.
   */
  private hideWithRestoreGuard(): Promise<void> {
    return new Promise<void>((resolve) => {
      const win = this.getWindow(0);
      if (!win) {
        hilog.warn(
          DOMAIN,
          "WindowManager",
          "hideWithRestoreGuard: main window not found, direct hide",
        );
        this.doHideAbility()
          .then(() => resolve())
          .catch(() => resolve());
        return;
      }
      let consumed = false;
      const finish = () => {
        try {
          win.off("windowEvent", onWindowEvent);
        } catch (_) {}
      };
      const doHide = () => {
        if (consumed) return;
        consumed = true;
        finish();
        hilog.info(DOMAIN, "WindowManager", "hideWithRestoreGuard: hiding (settled)");
        this.doHideAbility()
          .then(() => resolve())
          .catch(() => resolve());
      };
      const onWindowEvent = (eventType: window.WindowEventType) => {
        if (!consumed && eventType === window.WindowEventType.WINDOW_ACTIVE) {
          hilog.info(DOMAIN, "WindowManager", "hideWithRestoreGuard: WINDOW_ACTIVE fired");
          doHide();
        }
      };
      try {
        win.on("windowEvent", onWindowEvent);
      } catch (_) {
        hilog.warn(
          DOMAIN,
          "WindowManager",
          "hideWithRestoreGuard: windowEvent unsupported, direct hide",
        );
        this.doHideAbility()
          .then(() => resolve())
          .catch(() => resolve());
        return;
      }
      hilog.info(
        DOMAIN,
        "WindowManager",
        "hideWithRestoreGuard: waiting for WINDOW_ACTIVE (50ms fallback)",
      );
      setTimeout(doHide, 50);
    });
  }

  private async doHideAbility(): Promise<void> {
    if (!this.context) {
      hilog.warn(DOMAIN, "WindowManager", "hideAbility: context not set");
      return;
    }
    try {
      await this.context.hideAbility();
      this.resetUserInteractionTracking();
    } catch (e) {
      hilog.warn(DOMAIN, "WindowManager", "hideAbility failed: %{public}s", String(e));
    }
  }

  // ─── Pending Action Management (StatusBar menu race condition) ───
  //
  // When a tray menu item is clicked, the system triggers onNewWant → GoForeground
  // which can undo window operations executed in the menu click callback.
  //
  // Solution: defer window operations until RESUMED/WINDOW_ACTIVE event fires,
  // indicating the system's foreground transition is complete.
  //
  // Flow:
  // 1. Tray menu click → setPendingAction(action) + start 2s cleanup timer
  // 2. System triggers onNewWant → cancelCleanupTimer()
  // 3. RESUMED/WINDOW_ACTIVE fires → consumePendingAction() executes the action
  // 4. If onNewWant never fires (edge case), cleanup timer clears state after 2s

  setPendingAction(action: () => void): void {
    // Clear any existing pending action
    this.clearPendingAction();

    this.pendingAction = action;
    hilog.info(
      DOMAIN,
      "WindowManager",
      "Pending action set, waiting for system foreground transition",
    );

    // Start safety net cleanup timer (2s)
    this.cleanupTimer = setTimeout(() => {
      if (this.pendingAction) {
        hilog.warn(DOMAIN, "WindowManager", "Pending action timeout (2s), cleaning up stale state");
        this.pendingAction = null;
      }
      this.cleanupTimer = null;
    }, 2000);
  }

  consumePendingAction(): boolean {
    if (!this.pendingAction) {
      return false;
    }

    const action = this.pendingAction;
    this.pendingAction = null;

    // Cancel cleanup timer since we're executing the action
    this.cancelCleanupTimer();

    hilog.info(
      DOMAIN,
      "WindowManager",
      "Consuming pending action after system foreground transition",
    );
    try {
      action();
      return true;
    } catch (e) {
      hilog.error(
        DOMAIN,
        "WindowManager",
        "Failed to execute pending action: %{public}s",
        String(e),
      );
      return false;
    }
  }

  hasPendingAction(): boolean {
    return this.pendingAction !== null;
  }

  cancelCleanupTimer(): void {
    if (this.cleanupTimer !== null) {
      clearTimeout(this.cleanupTimer);
      this.cleanupTimer = null;
      hilog.info(DOMAIN, "WindowManager", "Cleanup timer cancelled");
    }
  }

  clearPendingAction(): void {
    if (this.pendingAction) {
      hilog.info(DOMAIN, "WindowManager", "Clearing pending action without execution");
      this.pendingAction = null;
    }
    this.cancelCleanupTimer();
  }

  async waitForWindowCreation(windowId: number): Promise<void> {
    if (this.isWindowCreationDeferred(windowId)) {
      throw new Error(`Window ${windowId} is not ready: show the deferred window first`);
    }
    const creation = this.creatingWindows.get(windowId);
    if (creation) {
      await creation;
    }
  }

  async createSubWindow(opts: SubWindowOptions, owner?: WindowOwner): Promise<number> {
    if (this.creatingWindows.has(opts.windowId)) {
      throw new Error(`Window ${opts.windowId} is already being created`);
    }
    const creation = this.createSubWindowImpl(opts, owner);
    this.creatingWindows.set(opts.windowId, creation);
    try {
      return await creation;
    } finally {
      this.creatingWindows.delete(opts.windowId);
    }
  }

  setIndependentWindowAbility(abilityName: string | undefined): void {
    this.independentWindowAbility = abilityName?.trim() || undefined;
  }

  hasPendingAbilityWindow(windowId: number): boolean {
    const pending = this.pendingAbilityWindows.get(windowId);
    return pending !== undefined && !pending.claimed && !pending.canceled;
  }

  isWindowCreationDeferred(windowId: number): boolean {
    return this.deferredAbilityWindows.has(windowId);
  }

  /** Mutate creation parameters without foregrounding a hidden Ability. */
  configureDeferredWindow(
    windowId: number,
    configure: (options: SubWindowOptions) => void,
  ): boolean {
    const deferred = this.deferredAbilityWindows.get(windowId);
    if (!deferred) {
      return false;
    }
    configure(deferred.options);
    return true;
  }

  startDeferredWindowCreation(windowId: number): void {
    const deferred = this.deferredAbilityWindows.get(windowId);
    if (deferred) {
      this.deferredAbilityWindows.delete(windowId);
      deferred.start();
    }
  }

  cancelDeferredWindowCreation(windowId: number): void {
    const deferred = this.deferredAbilityWindows.get(windowId);
    if (deferred) {
      this.deferredAbilityWindows.delete(windowId);
      deferred.cancel();
    }
  }

  private async createAbilityWindow(
    opts: SubWindowOptions,
    abilityName: string,
    owner?: WindowOwner,
  ): Promise<number> {
    if (opts.show === false) {
      // startAbility foregrounds a main window even if its content never calls
      // showWindow. Keep hidden workspaces logical until the caller shows them.
      const requested = await new Promise<boolean>((resolve) => {
        this.deferredAbilityWindows.set(opts.windowId, {
          options: opts,
          ownerStage: owner?.ownerStage ?? this.uiAbilityStages.get(0),
          ownerContext: owner?.ownerContext,
          start: (): void => resolve(true),
          cancel: (): void => resolve(false),
        });
      });
      if (!requested) {
        return opts.windowId;
      }
    }
    let contentReady = false;
    let launchComplete = false;
    const ready = new Promise<void>((resolve, reject) => {
      this.pendingAbilityWindows.set(opts.windowId, {
        options: opts,
        resolve: (): void => {
          contentReady = true;
          // Keep creation rejectable if its stage closes before startAbility finishes.
          if (launchComplete) {
            resolve();
          }
        },
        reject,
        claimed: false,
        canceled: false,
      });
    });
    const pending = this.pendingAbilityWindows.get(opts.windowId);
    if (!pending) {
      throw new Error(`Missing creation request for Ability window ${opts.windowId}`);
    }
    const timeout = setTimeout(() => {
      pending.canceled = true;
      pending.reject(new Error(`Timed out creating Ability window ${opts.windowId}`));
    }, 30000);
    try {
      const previousFocusedWindowId =
        this.lastFocusedWindowId >= 0 && this.lastFocusedWindowId !== opts.windowId
          ? this.lastFocusedWindowId
          : 0;
      const parameters: Record<string, Object> = {};
      parameters[INDEPENDENT_WINDOW_ID_PARAMETER] = opts.windowId;
      const launchContext = owner?.ownerContext ?? this.uiAbilityContexts.get(0) ?? this.context;
      await Promise.all([
        ready,
        launchContext
          .startAbility(
            {
              bundleName: launchContext.abilityInfo.bundleName,
              moduleName: launchContext.abilityInfo.moduleName,
              abilityName,
              parameters,
            },
            {
              withAnimation: false,
              hideStartWindow: deviceInfo.sdkApiVersion >= 20 ? true : undefined,
              windowLeft: opts.x,
              windowTop: opts.y,
              windowWidth: opts.width,
              windowHeight: opts.height,
              displayId: opts.displayId,
            },
          )
          .then((): void => {
            launchComplete = true;
            if (contentReady) {
              pending.resolve();
            }
          }),
      ]);
      if (pending.canceled) {
        throw new Error(`Ability window ${opts.windowId} creation was canceled`);
      }
      if (
        opts.focus === false &&
        previousFocusedWindowId !== opts.windowId &&
        (this.lastFocusedWindowId < 0 ||
          this.lastFocusedWindowId === opts.windowId ||
          this.lastFocusedWindowId === previousFocusedWindowId)
      ) {
        await this.restorePreviousFocusAfterAbilityLaunch(opts.windowId, previousFocusedWindowId);
      }
      return opts.windowId;
    } catch (error) {
      pending.canceled = true;
      const context = this.uiAbilityContexts.get(opts.windowId);
      if (context) {
        try {
          await context.terminateSelf();
        } catch (cleanupError) {
          hilog.warn(
            DOMAIN,
            "WindowManager",
            "Ability window rollback failed: %{public}s",
            String(cleanupError),
          );
        }
        this.removeWindow(opts.windowId);
        this.unregisterUIAbilityStage(opts.windowId);
      }
      throw error as Error;
    } finally {
      clearTimeout(timeout);
      this.pendingAbilityWindows.delete(opts.windowId);
    }
  }

  private async restorePreviousFocusAfterAbilityLaunch(
    launchedWindowId: number,
    previousWindowId: number,
  ): Promise<void> {
    const previousWindow = this.getWindow(previousWindowId);
    if (!previousWindow) {
      return;
    }
    try {
      if (previousWindow.getWindowStatus() === window.WindowStatusType.MINIMIZE) {
        return;
      }
    } catch {
      // Ignore window status lookup failures and still try focus restoration.
    }
    const launchedWindow = this.getWindow(launchedWindowId);
    if (launchedWindow) {
      try {
        const sourceId = launchedWindow.getWindowProperties().id;
        const targetId = previousWindow.getWindowProperties().id;
        if (sourceId > 0 && targetId > 0 && sourceId !== targetId) {
          await window.shiftAppWindowFocus(sourceId, targetId);
        }
      } catch (error) {
        hilog.debug(
          DOMAIN,
          "WindowManager",
          "shiftAppWindowFocus after non-activating launch failed: %{public}s",
          String(error),
        );
      }
    }
    try {
      if (deviceInfo.sdkApiVersion >= 20 && !this.isUIAbilityMainWindow(previousWindowId)) {
        await previousWindow.showWindow({ focusOnShow: true });
      } else {
        await previousWindow.showWindow();
      }
    } catch (error) {
      hilog.warn(
        DOMAIN,
        "WindowManager",
        "Restoring focus to window %{public}d after non-activating launch failed: %{public}s",
        previousWindowId,
        String(error),
      );
    }
  }

  async attachAbilityWindow(
    windowId: number,
    stage: window.WindowStage,
    context: common.UIAbilityContext,
  ): Promise<void> {
    const pending = this.pendingAbilityWindows.get(windowId);
    if (!pending || pending.claimed || pending.canceled) {
      throw new Error(`No pending creation for Ability window ${windowId}`);
    }
    pending.claimed = true;
    try {
      // The shared content initializer owns this window's listeners. The new
      // UIAbility supplies a separate termination callback, not another Rust app.
      this.registerUIAbilityStage(
        windowId,
        stage,
        context,
        pending.options.transparent ?? false,
        false,
      );
      await this.initializeSubWindow(stage.getMainWindowSync(), pending.options);
      if (pending.canceled) {
        throw new Error(`Ability window ${windowId} creation was canceled`);
      }
      pending.resolve();
    } catch (error) {
      pending.reject(error as Error);
    }
  }

  private async createSubWindowImpl(opts: SubWindowOptions, owner?: WindowOwner): Promise<number> {
    const name = opts.name;
    const windowId = opts.windowId;

    // Reject unsupported requests before creating or registering any platform resource.
    if (opts.displayId !== undefined && deviceInfo.sdkApiVersion < 15) {
      throw new Error("Moving a sub-window to a display requires API 15");
    }
    if (opts.displayId !== undefined) {
      if (!Number.isSafeInteger(opts.displayId) || opts.displayId < 0) {
        throw new Error("Invalid sub-window display ID");
      }
      // The native move API silently uses the current display for unknown IDs.
      // Creation must not succeed on a different monitor from the requested one.
      display.getDisplayByIdSync(opts.displayId);
    }
    if (this.windows.has(windowId) || this.uiAbilityStages.has(windowId)) {
      throw new Error(`Window ${windowId} already exists`);
    }

    // Validate windowId: sub-window ID must be greater than 0
    if (windowId <= 0) {
      hilog.error(
        DOMAIN,
        "WindowManager",
        `Invalid windowId: %{public}d. Sub-window creation requires windowId > 0.`,
        windowId,
      );
      throw new Error(`Invalid windowId: ${windowId}. Must be greater than 0.`);
    }

    // Check if windowStage has been set
    if (owner?.hasModuleOwner === true && owner.ownerStage === undefined) {
      hilog.error(DOMAIN, "WindowManager", "WindowStage not ready for module");
      throw new Error("WindowStage not ready for module");
    }
    const mainStage = owner?.ownerStage ?? this.uiAbilityStages.get(0);
    if (!mainStage) {
      hilog.error(DOMAIN, "WindowManager", "WindowStage not set. Call setWindowStage() first.");
      throw new Error("WindowStage not set");
    }

    const independentAbility =
      owner?.independentWindowAbility?.trim() || this.independentWindowAbility;
    if (
      opts.independent &&
      opts.modal !== true &&
      opts.nativeModuleName &&
      independentAbility &&
      (deviceInfo.deviceType === "2in1" || deviceInfo.deviceType === "tablet")
    ) {
      return this.createAbilityWindow(opts, independentAbility, owner);
    }

    hilog.info(
      DOMAIN,
      "WindowManager",
      `Creating sub-window via windowStage: %{public}s, id: %{public}d`,
      name,
      windowId,
    );

    let win: window.Window;
    try {
      // Use windowStage.createSubWindow(name) instead of window.createWindow(config)
      // API19+: use createSubWindowWithOptions with maximizeSupported:true — win.maximize()
      // on a sub-window is rejected by WMS (1300004 "Only support main or sub Window")
      // unless the sub-window declared maximize capability at creation
      // (SubWindowOptions.maximizeSupported defaults to false). title/decorEnabled are
      // required fields (API11+); decorEnabled:false keeps the system decoration off —
      // FloatPage draws its own title bar. On non-2in1/Tablet devices maximizeSupported
      // is silently ignored (documented no-op), so it is safe to always pass on API19+.
      // This also unlocks maximize for the menu PredefinedMenuItem 'maximize' path and
      // setFullscreen's maximize(ENTER_IMMERSIVE) on sub-windows (same WMS gate).
      if (deviceInfo.sdkApiVersion >= 19) {
        const windowOptions: window.SubWindowOptions = {
          title: "",
          decorEnabled: false,
          maximizeSupported: true,
          isModal: opts.modal ?? false,
        };
        if (deviceInfo.sdkApiVersion >= 26 && opts.independent === true) {
          windowOptions.zLevelAboveParentLoosened = true;
        }
        win = await mainStage.createSubWindowWithOptions(name, windowOptions);
      } else {
        // API<19: maximizeSupported does not exist in the SDK typings — plain path.
        win = await mainStage.createSubWindow(name);
      }
      hilog.info(DOMAIN, "WindowManager", `Sub-window created successfully: %{public}d`, windowId);
    } catch (err) {
      hilog.error(DOMAIN, "WindowManager", `Failed to create sub-window: %{public}s`, String(err));
      throw err as Error;
    }

    try {
      return await this.initializeSubWindow(win, opts);
    } catch (error) {
      const entry = this.windows.get(windowId);
      if (entry) {
        entry.destroying = true;
      }
      // Rollback is not a user close action: decoration flags must not veto it.
      try {
        await win.destroyWindow();
      } catch (cleanupError) {
        hilog.warn(
          DOMAIN,
          "WindowManager",
          "Sub-window %{public}d rollback failed: %{public}s",
          windowId,
          String(cleanupError),
        );
      } finally {
        this.removeWindow(windowId);
        if (this.lastFocusedWindow === win) {
          this.lastFocusedWindow = null;
          this.lastFocusedWindowId = -1;
        }
      }
      throw error as Error;
    }
  }

  private async initializeSubWindow(win: window.Window, opts: SubWindowOptions): Promise<number> {
    const windowId = opts.windowId;
    const pending = this.pendingAbilityWindows.get(windowId);
    const ensureCreationActive = (): void => {
      if (pending && (pending.canceled || !this.uiAbilityStages.has(windowId))) {
        throw new Error(`Ability window ${windowId} creation was canceled`);
      }
    };
    const width = opts.width ?? 800;
    const height = opts.height ?? 600;
    const x = opts.x ?? 100;
    const y = opts.y ?? 100;
    const displayId = opts.displayId;
    const decorations = opts.decorations ?? true;
    const transparent = opts.transparent ?? false;
    const backgroundColor = opts.backgroundColor;

    // Use LocalStorage to pass windowId and decorations, ensuring isolation between windows
    let storage = new LocalStorage();
    storage.setOrCreate("windowId", windowId);
    storage.setOrCreate("nativeModuleName", opts.nativeModuleName ?? "");
    storage.setOrCreate("decorations", this.isUIAbilityMainWindow(windowId) ? false : decorations);
    storage.setOrCreate("fullscreen", false);
    // D group decoration flags default (all available; setDecorationFlags updates them)
    storage.setOrCreate("closable", true);
    storage.setOrCreate("maximizable", true);
    storage.setOrCreate("minimizable", true);
    storage.setOrCreate("resizable", true);
    // Title (set by setWindowTitle → updates this via setWindowTitle impl)
    storage.setOrCreate("title", "");
    const registeredEntry: WindowEntry = {
      window: win,
      storage,
      focusOnShow: opts.modal === true ? undefined : (opts.focus ?? true),
      destroying: false,
    };
    this.windows.set(windowId, registeredEntry);
    if (!this.windowKinds.has(windowId)) {
      this.windowKinds.set(windowId, WindowKind.Float);
    }

    const isEntryLive = (): boolean => {
      const current = this.windows.get(windowId);
      return current === registeredEntry && current.window === win && !current.destroying;
    };

    let rectChangeHandler: ((options: window.RectChangeOptions) => void) | undefined = (
      options: window.RectChangeOptions,
    ): void => {
      if (!isEntryLive()) {
        return;
      }
      try {
        const hasListeners = this.rectChangeCallbacks.size > 0;
        const sample = hasListeners ? WindowManager.readWindowRectSample(win) : undefined;
        if (options.reason === window.RectChangeReason.RECOVER && this.onSystemWindowRecover(win)) {
          try {
            getMenuBarPort(win, sample?.id, false)?.onMenubarVisibility(windowId, true);
          } catch {}
        }
        if (!hasListeners) {
          return;
        }
        const wrapped = WindowManager.buildRectEventWrapFromSnapshot(
          windowId,
          options.reason,
          options.rect,
          sample?.snapshot,
        );
        // Local test instrumentation (manual suite M36-09 greps this).
        hilog.info(
          DOMAIN,
          "WindowManager",
          "rectEvt %{public}d: evt=%{public}s snapRect=%{public}s snapDrawable=%{public}s wrappedDrawable=%{public}s",
          windowId,
          JSON.stringify(options.rect),
          JSON.stringify(sample?.snapshot?.rect),
          JSON.stringify(sample?.snapshot?.drawable),
          JSON.stringify(wrapped.drawable),
        );
        if (!isEntryLive()) {
          return;
        }
        this.emitCallback(this.rectChangeCallbacks, wrapped);
      } catch (e) {
        hilog.warn(
          DOMAIN,
          "WindowManager",
          `Sub-window rectChange handler failed for %{public}d: %{public}s`,
          windowId,
          String(e),
        );
      }
    };
    try {
      win.on("windowRectChange", rectChangeHandler);
    } catch (e) {
      hilog.warn(
        DOMAIN,
        "WindowManager",
        `Failed to register windowRectChange for sub-window %{public}d: %{public}s`,
        windowId,
        String(e),
      );
      rectChangeHandler = undefined;
    }
    if (rectChangeHandler) {
      registeredEntry.rectChangeHandler = rectChangeHandler;
    }

    const avoidAreaChangeHandler = (options: window.AvoidAreaOptions): void => {
      if (!isEntryLive()) {
        return;
      }
      this.emitCallback<WindowAvoidAreaEventWrap>(this.avoidAreaChangeCallbacks, {
        windowId,
        type: options.type,
        area: options.area,
      });
    };
    try {
      win.on("avoidAreaChange", avoidAreaChangeHandler);
      registeredEntry.avoidAreaChangeHandler = avoidAreaChangeHandler;
    } catch (error) {
      hilog.warn(
        DOMAIN,
        "WindowManager",
        "Failed to register avoidAreaChange for sub-window %{public}d: %{public}s",
        windowId,
        String(error),
      );
    }

    // Register focus tracking for sub-window
    this.registerFocusTracking(win, windowId, registeredEntry);
    this.registerCloseListener(win, windowId, registeredEntry);

    try {
      hilog.info(
        DOMAIN,
        "WindowManager",
        `Loading content: FloatPage for window %{public}d`,
        windowId,
      );
      await win.loadContentByName(FloatPage.RouteName, storage);
      ensureCreationActive();
      if (this.isUIAbilityMainWindow(windowId) && opts.decorations !== undefined) {
        this.applySystemWindowDecorations(win, opts.decorations, true);
      }
      hilog.info(
        DOMAIN,
        "WindowManager",
        `UI content loaded successfully for window: %{public}d`,
        windowId,
      );

      // Seed outer + drawable rect caches right after content load (synchronous).
      try {
        if (isEntryLive() && this.rectChangeCallbacks.size > 0) {
          const snapshot = WindowManager.readWindowRectSnapshot(win);
          // Local test instrumentation (manual suite M36-09 greps this).
          hilog.info(
            DOMAIN,
            "WindowManager",
            "rectSeed %{public}d: snapRect=%{public}s snapDrawable=%{public}s",
            windowId,
            JSON.stringify(snapshot?.rect),
            JSON.stringify(snapshot?.drawable),
          );
          if (snapshot && isEntryLive()) {
            const wrapped: WindowRectEventWrap = {
              windowId,
              reason: window.RectChangeReason.UNDEFINED,
              rect: snapshot.rect,
              drawable: snapshot.drawable,
            };
            this.emitCallback(this.rectChangeCallbacks, wrapped);
          }
        }
      } catch (e) {
        hilog.warn(
          DOMAIN,
          "WindowManager",
          `Rect cache seed failed for window %{public}d: %{public}s`,
          windowId,
          String(e),
        );
      }

      // Register sub-window's UIContext
      try {
        const uiCtx = win.getUIContext();
        if (uiCtx) {
          this.registerUIContext(windowId, uiCtx);
          hilog.info(
            DOMAIN,
            "WindowManager",
            `Sub-window UIContext registered for window: %{public}d`,
            windowId,
          );
        }
      } catch (e) {
        hilog.warn(
          DOMAIN,
          "WindowManager",
          `Failed to get UIContext for window %{public}d: %{public}s`,
          windowId,
          String(e),
        );
      }
    } catch (err) {
      hilog.error(
        DOMAIN,
        "WindowManager",
        `Failed to load content for window %{public}d: %{public}s`,
        windowId,
        String(err),
      );
      throw err as Error;
    }

    try {
      // Apply transparent/backgroundColor settings
      if (transparent) {
        hilog.info(
          DOMAIN,
          "WindowManager",
          `Setting Float window %{public}d to transparent`,
          windowId,
        );
        await win.setWindowBackgroundColor("#00000000");
        ensureCreationActive();
        // Float sub-windows ALSO have a window container layer. Without setting
        // it transparent, an opaque container sits between the window background
        // and ArkUI content — blocking backdropBlur from sampling through the
        // transparent window to content behind it (vibrancy/frosted glass effect).
        // This was removed in aca6b53 by mistake (comment incorrectly claimed
        // sub-windows have no container); restoring the original behavior.
        if (deviceInfo.sdkApiVersion >= 20) {
          try {
            win.setWindowContainerColor("#00000000", this.inactiveContainerColor(win, 0));
            hilog.info(
              DOMAIN,
              "WindowManager",
              `Float window %{public}d container color set to transparent (API %{public}d)`,
              windowId,
              deviceInfo.sdkApiVersion,
            );
          } catch (containerErr) {
            const error = containerErr as BusinessError;
            if (error.code === 801) {
              hilog.debug(
                DOMAIN,
                "WindowManager",
                "setWindowContainerColor not supported (error 801)",
              );
            } else if (error.code === 201) {
              hilog.error(
                DOMAIN,
                "WindowManager",
                "setWindowContainerColor permission denied (error 201): missing ohos.permission.SET_WINDOW_TRANSPARENT",
              );
            } else {
              hilog.warn(
                DOMAIN,
                "WindowManager",
                `Float window container color failed: code=%{public}d`,
                error.code,
              );
            }
          }
        }
      } else if (backgroundColor !== undefined) {
        const colorStr = "#" + backgroundColor.toString(16).padStart(8, "0");
        hilog.info(
          DOMAIN,
          "WindowManager",
          `Setting window %{public}d background color to %{public}s`,
          windowId,
          colorStr,
        );
        await win.setWindowBackgroundColor(colorStr);
        ensureCreationActive();
      }

      const canPlace =
        !this.isUIAbilityMainWindow(windowId) ||
        win.getWindowStatus() === window.WindowStatusType.FLOATING;
      const position = canPlace
        ? await this.resolveWindowPosition(win, x, y, displayId)
        : undefined;
      ensureCreationActive();
      if (canPlace) {
        await win.resize(width, height);
        ensureCreationActive();
      }
      const applyPosition = async (): Promise<void> => {
        if (!position) {
          return;
        }
        if (displayId === undefined) {
          await win.moveWindowTo(position.x, position.y);
        } else {
          await win.moveWindowToGlobal(position.x, position.y, { displayId });
        }
        ensureCreationActive();
      };
      await applyPosition();
      if (opts.show !== false) {
        if (deviceInfo.sdkApiVersion >= 20 && opts.modal !== true) {
          await win.showWindow({ focusOnShow: opts.focus ?? true });
          ensureCreationActive();
        } else {
          await win.showWindow();
          ensureCreationActive();
        }
      }
      // Showing a floating window can reposition it on 2in1.
      await applyPosition();
      hilog.info(DOMAIN, "WindowManager", `Window initialized: %{public}d`, windowId);
      // The first post-show windowRectChange can fire before the CSD title bar
      // has been laid out (getFrameNodeById().getMeasuredSize() not available
      // yet), which makes the client-drawable conversion unavailable and leaves
      // the Rust inner-rect cache empty (innerSize() then reports the outer
      // size). Re-push one fresh snapshot after ArkUI has laid the page out; the
      // Rust rect dedup suppresses the push when nothing changed.
      if (opts.show !== false && !this.isUIAbilityMainWindow(windowId)) {
        const pushClientSample = (): void => {
          try {
            if (!isEntryLive() || this.rectChangeCallbacks.size === 0) {
              return;
            }
            const snapshot = WindowManager.readWindowRectSnapshot(win);
            if (snapshot) {
              this.emitCallback(this.rectChangeCallbacks, {
                windowId,
                reason: window.RectChangeReason.UNDEFINED,
                rect: snapshot.rect,
                drawable: snapshot.drawable,
              });
            }
          } catch {}
        };
        setTimeout(pushClientSample, 120);
        setTimeout(pushClientSample, 400);
      }
    } catch (err) {
      hilog.error(
        DOMAIN,
        "WindowManager",
        `Failed to resize/move/show window: %{public}s`,
        String(err),
      );
      throw err as Error;
    }

    return windowId;
  }

  focusOnShow(windowId: number): boolean | undefined {
    return this.windows.get(windowId)?.focusOnShow;
  }

  getWindow(id: number): window.Window | undefined {
    // Normalize i64→BigInt marshalling from Rust NAPI: Number() is a no-op when id
    // arrives as a number, but fixes the main-window (id=0) lookup when id arrives as
    // BigInt (0n === 0 is false in JS, which would silently miss the windowStage branch
    // and the number-keyed Map). Centralizing here covers all callers.
    const wid = Number(id);
    // First main window (id=0) lives on the primary windowStage.
    if (wid === 0 && this.uiAbilityStages.has(0)) {
      try {
        return this.uiAbilityStages.get(0)?.getMainWindowSync();
      } catch (e) {
        hilog.warn(DOMAIN, "WindowManager", "Failed to get main window: %{public}s", String(e));
        return undefined;
      }
    }
    // Subsequent UIAbility instance main windows live on their own WindowStage.
    const secStage = this.uiAbilityStages.get(wid);
    if (secStage) {
      try {
        return secStage.getMainWindowSync();
      } catch (e) {
        hilog.warn(
          DOMAIN,
          "WindowManager",
          "Failed to get subsequent main window %{public}d: %{public}s",
          wid,
          String(e),
        );
        return undefined;
      }
    }
    const entry = this.windows.get(wid);
    return entry?.window;
  }

  getAllWindowIds(): number[] {
    const ids = Array.from(this.windows.keys());
    // Include main window (id=0) if windowStage is set
    if (this.uiAbilityStages.has(0) && !ids.includes(0)) {
      ids.unshift(0);
    }
    // Include subsequent UIAbility main windows
    for (const sid of this.uiAbilityStages.keys()) {
      if (!ids.includes(sid)) {
        ids.push(sid);
      }
    }
    return ids;
  }

  applySystemWindowDecorations(
    win: window.Window,
    decorations: boolean,
    allowUnsupported: boolean = false,
  ): void {
    // System-decorated window (UIAbility main window, independent NativeWindowAbility,
    // unmanaged component window, or plugin raw window): setWindowDecorVisible failure
    // MUST propagate (unless 801 is explicitly allowed) and must NOT be masked by
    // setWindowTitleButtonVisible succeeding.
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

  // setDecorations: controls visibility of window decorations (title bar).
  // Main UIAbility window: win.setWindowDecorVisible(decorations) — PC/2in1 window decoration API (since API 20).
  //   Reference implementation: demo3signature/entry/src/main/ets/pages/Index.ets toggleWindowDecor.
  //   The old implementation used hideSystemBar/showSystemBar (status bar, since deleted),
  //   which was wrong — status bar != title bar.
  //   May be unsupported on phones (throws 801); the catch fallback does not affect other logic.
  // Float sub-window: LocalStorage setOrCreate('decorations') — FloatPage @LocalStorageProp reactively re-renders.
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
        hilog.info(
          DOMAIN,
          "WindowManager",
          `Decorations set to %{public}s for sub-window %{public}d (LocalStorage)`,
          String(decorations),
          managedId,
        );
        return;
      }
    }
    this.applySystemWindowDecorations(win, decorations, false);
  }

  setDecorations(windowId: number, decorations: boolean): boolean {
    const win = this.getWindow(windowId);
    if (!win) {
      hilog.warn(DOMAIN, "WindowManager", "setDecorations: window %{public}d not found", windowId);
      return false;
    }
    try {
      this.setDecorationsForWindow(win, windowId, decorations);
      return true;
    } catch (err) {
      hilog.warn(
        DOMAIN,
        "WindowManager",
        "setDecorations %{public}d failed: %{public}s",
        windowId,
        String(err),
      );
      return false;
    }
  }

  setWindowBackgroundColor(windowId: number, color: number): void {
    const colorStr = "#" + color.toString(16).padStart(8, "0");
    hilog.info(
      DOMAIN,
      "WindowManager",
      `setWindowBackgroundColor: windowId=%{public}d, color=%{public}s`,
      windowId,
      colorStr,
    );
    // UIAbility main windows (first id=0 or subsequent id>0): set on the stage's main window
    if (this.isUIAbilityMainWindow(windowId)) {
      try {
        const mainWindow = this.getWindow(windowId);
        if (!mainWindow) {
          hilog.warn(
            DOMAIN,
            "WindowManager",
            `setWindowBackgroundColor: main window %{public}d not found`,
            windowId,
          );
          return;
        }
        mainWindow.setWindowBackgroundColor(colorStr);
        // NOTE: setWindowContainerColor is NOT called here — it controls the window
        // container layer (incl. title bar area) and is only set at creation time
        // (applyTransparentBackground). Calling it at runtime with the same color
        // for active+inactive overwrites the title bar. setWindowBackgroundColor
        // only affects the window background, not the container.
      } catch (e) {
        hilog.error(
          DOMAIN,
          "WindowManager",
          `Failed to set main window background: %{public}s`,
          String(e),
        );
      }
    } else {
      const entry = this.windows.get(windowId);
      if (entry?.window) {
        try {
          entry.window.setWindowBackgroundColor(colorStr);
        } catch (err) {
          hilog.error(
            DOMAIN,
            "WindowManager",
            `Sub-window %{public}d background failed: %{public}s`,
            windowId,
            String(err),
          );
        }
      }
    }
  }

  private fireWindowSurfaceBlurCallbacks(win: window.Window, radius: number): void {
    const callbacks = this.windowSurfaceBlurCallbacks.get(win);
    if (callbacks === undefined) {
      return;
    }
    for (const cb of Array.from(callbacks)) {
      try {
        cb(radius);
      } catch {}
    }
  }

  getPendingSurfaceBlur(windowId: number, hostWindow?: window.Window): number {
    if (hostWindow !== undefined) {
      const cached = this.windowSurfaceBlurRadii.get(hostWindow);
      if (cached !== undefined) {
        return cached;
      }
      return this.getWindow(windowId) === hostWindow ? this.getPendingBlur(windowId) : 0;
    }
    return this.getPendingBlur(windowId);
  }

  registerWindowSurfaceBlurCallback(
    windowId: number,
    hostWindow: window.Window | undefined,
    cb: (radius: number) => void,
  ): () => void {
    if (hostWindow === undefined) {
      return this.registerSurfaceBlurCallback(windowId, cb);
    }
    let callbacks = this.windowSurfaceBlurCallbacks.get(hostWindow);
    if (callbacks === undefined) {
      callbacks = new Set();
      this.windowSurfaceBlurCallbacks.set(hostWindow, callbacks);
    }
    callbacks.add(cb);
    return (): void => {
      const current = this.windowSurfaceBlurCallbacks.get(hostWindow);
      if (current === undefined) {
        return;
      }
      current.delete(cb);
      if (current.size === 0) {
        this.windowSurfaceBlurCallbacks.delete(hostWindow);
      }
    };
  }

  applyWindowBlurForWindow(win: window.Window, hintWindowId: number, radius: number): void {
    const id = Number(hintWindowId);
    this.windowSurfaceBlurRadii.set(win, radius);
    this.fireWindowSurfaceBlurCallbacks(win, radius);
    if (id >= 0 && this.getWindow(id) === win) {
      this.attachments.setBlurRadius(id, radius);
      this.attachments.fireBlurRefresh(id, radius);
      this.attachments.fireSurfaceBlurRefresh(id, radius);
    }
  }

  // Persist the per-window blur radius for WebView and the native XComponent.
  // Each surface consumes the pending radius on attach and receives live updates.
  applyWindowBlur(windowId: number, radius: number): void {
    // windowId arrives from Rust NAPI as i64 → BigInt (1n). Normalize to number
    // so it matches the ArkTS number keys used by the per-window Maps.
    const id = Number(windowId);
    hilog.info(
      DOMAIN,
      "WindowManager",
      "applyWindowBlur: ENTER rawWindowId=%{public}s id=%{public}d radius=%{public}f blurCbSize=%{public}d",
      String(windowId),
      id,
      radius,
      this.attachments.blurRefreshCallbackCount,
    );
    const win = this.getWindow(id);
    if (win !== undefined) {
      this.windowSurfaceBlurRadii.set(win, radius);
      this.fireWindowSurfaceBlurCallbacks(win, radius);
    }
    this.attachments.setBlurRadius(id, radius);
    this.attachments.fireBlurRefresh(id, radius);
    this.attachments.fireSurfaceBlurRefresh(id, radius);
  }

  /** Register a runtime blur refresh callback for a window (WebviewPlugin path). Called
   *  by WebviewSurface when a webview is created so later set-blur commands reach it. */
  registerBlurRefreshCallback(windowId: number, cb: (radius: number) => void): void {
    this.attachments.registerBlurRefreshCallback(windowId, cb);
  }

  unregisterBlurRefreshCallback(windowId: number): void {
    this.attachments.unregisterBlurRefreshCallback(windowId);
  }

  registerSurfaceBlurCallback(windowId: number, cb: (radius: number) => void): () => void {
    return this.attachments.registerSurfaceBlurCallback(windowId, cb);
  }

  private removeCallback<T>(set: Set<T>, cb?: T): void {
    if (cb !== undefined) set.delete(cb);
    else set.clear();
  }

  private emitCallback<T>(set: Set<(value: T) => void>, value: T): void {
    for (const cb of Array.from(set)) {
      try {
        cb(value);
      } catch {}
    }
  }

  registerRectChangeCallback(cb: (options: WindowRectEventWrap) => void): void {
    this.rectChangeCallbacks.add(cb);
  }

  registerFocusChangeCallback(cb: (options: WindowFocusEventWrap) => void): void {
    this.focusChangeCallbacks.add(cb);
  }

  unregisterFocusChangeCallback(cb?: (options: WindowFocusEventWrap) => void): void {
    this.removeCallback(this.focusChangeCallbacks, cb);
  }

  registerAvoidAreaChangeCallback(cb: (options: WindowAvoidAreaEventWrap) => void): void {
    this.avoidAreaChangeCallbacks.add(cb);
  }

  unregisterAvoidAreaChangeCallback(cb?: (options: WindowAvoidAreaEventWrap) => void): void {
    this.removeCallback(this.avoidAreaChangeCallbacks, cb);
  }

  unregisterRectChangeCallback(cb?: (options: WindowRectEventWrap) => void): void {
    this.removeCallback(this.rectChangeCallbacks, cb);
  }

  registerWindowClosedCallback(cb: (windowId: number) => void): void {
    this.windowClosedCallbacks.add(cb);
  }

  unregisterWindowClosedCallback(cb?: (windowId: number) => void): void {
    this.removeCallback(this.windowClosedCallbacks, cb);
  }

  registerWindowCloseRequestedCallback(cb: (windowId: number) => void): void {
    this.windowCloseRequestedCallbacks.add(cb);
  }

  unregisterWindowCloseRequestedCallback(cb?: (windowId: number) => void): void {
    this.removeCallback(this.windowCloseRequestedCallbacks, cb);
  }

  notifyWindowCloseRequested(windowId: number): void {
    this.emitCallback(this.windowCloseRequestedCallbacks, windowId);
  }

  registerWindowStatusChangeCallback(cb: (windowId: number, status: number) => void): void {
    this.windowStatusChangeCallbacks.add(cb);
  }

  unregisterWindowStatusChangeCallback(cb?: (windowId: number, status: number) => void): void {
    this.removeCallback(this.windowStatusChangeCallbacks, cb);
  }

  notifyWindowStatusChange(windowId: number, status: number): void {
    for (const cb of Array.from(this.windowStatusChangeCallbacks)) {
      try {
        cb(windowId, status);
      } catch {}
    }
  }

  private static copyValidRect(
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

  private static isDrawableContainedInOuter(outer: window.Rect, drawable: window.Rect): boolean {
    return (
      drawable.left >= 0 &&
      drawable.top >= 0 &&
      drawable.width > 0 &&
      drawable.height > 0 &&
      drawable.left + drawable.width <= outer.width &&
      drawable.top + drawable.height <= outer.height
    );
  }

  private static sameRect(a: window.Rect, b: window.Rect): boolean {
    return a.left === b.left && a.top === b.top && a.width === b.width && a.height === b.height;
  }

  /**
   * Converts a system drawableRect into the CLIENT rect used by the unified
   * geometry (#148, computeClientGeometry in the window plugin): CSD Float
   * windows draw their own title bar INSIDE the system drawable area, so the
   * raw drawableRect still covers the bar and is treated as chrome
   * (client = drawable − bar). Folding the measured bar in here keeps the
   * setter side (resize-inner / set-limits, which already subtract the bar)
   * and the getter side (innerSize / innerPosition / Resized via the Rust
   * outer/drawable cache) on the same client rect — otherwise innerSize() on a
   * decorated Float window reports the full outer size, one title-bar too tall
   * (manual case §36.5 setInnerSize read-back drift).
   *
   * Returns undefined when the bar height is not measurable yet (title bar
   * FrameNode not mounted/laid out): callers omit the drawable rather than
   * publish a full-window (wrong) client rect; the Rust cache keeps its
   * previous chrome-adjusted value.
   */
  private static clientDrawableFor(
    win: window.Window,
    drawable: window.Rect,
  ): window.Rect | undefined {
    let bar = 0;
    try {
      bar = WindowManager.getInstance().resolveClientTitleBarHeightPx(win);
    } catch (e) {
      hilog.debug(
        DOMAIN,
        "WindowManager",
        "clientDrawableFor: title bar height unavailable: %{public}s",
        String(e),
      );
      return undefined;
    }
    if (!Number.isInteger(bar) || bar < 0) {
      return undefined;
    }
    if (bar === 0) {
      return drawable;
    }
    if (bar >= drawable.height) {
      return undefined;
    }
    return {
      left: drawable.left,
      top: drawable.top + bar,
      width: drawable.width,
      height: drawable.height - bar,
    };
  }

  static readWindowRectSample(win: window.Window): WindowRectSample {
    try {
      const props = win.getWindowProperties();
      const id = typeof props?.id === "number" ? props.id : undefined;
      const outer = WindowManager.copyValidRect(props?.windowRect, true);
      const rawDrawable = WindowManager.copyValidRect(props?.drawableRect, true);
      if (outer && rawDrawable) {
        const drawable = WindowManager.clientDrawableFor(win, rawDrawable);
        // Local test instrumentation (manual suite M36-09 greps this).
        hilog.info(
          DOMAIN,
          "WindowManager",
          "rectSample %{public}d: raw=%{public}s client=%{public}s",
          id ?? -1,
          JSON.stringify(rawDrawable),
          JSON.stringify(drawable),
        );
        if (drawable !== undefined && WindowManager.isDrawableContainedInOuter(outer, drawable)) {
          return { id, snapshot: { id, rect: outer, drawable } };
        }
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

  static readWindowRectSnapshot(win: window.Window): WindowRectSnapshot | undefined {
    return WindowManager.readWindowRectSample(win).snapshot;
  }

  static buildRectEventWrapFromSnapshot(
    windowId: number,
    reason: window.RectChangeReason,
    outerRect: window.Rect,
    snapshot?: WindowRectSnapshot,
  ): WindowRectEventWrap {
    const rect: window.Rect = WindowManager.copyValidRect(outerRect, false) ?? {
      left: 0,
      top: 0,
      width: 0,
      height: 0,
    };
    const drawable =
      snapshot !== undefined && WindowManager.sameRect(snapshot.rect, rect)
        ? snapshot.drawable
        : undefined;
    return {
      windowId,
      reason,
      rect,
      drawable,
    };
  }

  static buildRectEventWrap(
    windowId: number,
    reason: window.RectChangeReason,
    outerRect: window.Rect,
    win: window.Window,
  ): WindowRectEventWrap {
    return WindowManager.buildRectEventWrapFromSnapshot(
      windowId,
      reason,
      outerRect,
      WindowManager.readWindowRectSnapshot(win),
    );
  }

  /** Get the current blur radius for a window (set by applyWindowBlur). Used by WebviewPlugin
   *  BuildWebview to apply the blur at webview creation time. Returns 0 if no blur was set. */
  getPendingBlur(windowId: number): number {
    return this.attachments.getBlurRadius(windowId);
  }

  // ─── Per-window attachment facades (implementation in WindowAttachmentRegistry) ───

  // Register the per-window *attached* raw WebviewController. Called from
  // WebviewPlugin.handleControllerAttached (onControllerAttached callback) — by then
  // the controller is attached to a live Web component and runJavaScript is usable.
  // Only sub-windows (windowId > 0) are registered: the main window (id=0) keeps the
  // one-shot primaryWebviewControllerCallback path unchanged (captured first-attach main
  // controller into executor.controller), so this map never diverges from main behavior.
  registerWebviewController(windowId: number, controller: web_webview.WebviewController): void {
    this.attachments.registerWebviewController(windowId, controller);
  }

  // Lookup for menu.getTargetController. Returns undefined for main window (id=0) and
  // any not-yet-attached sub-window — caller falls back to executor.controller.
  getWebviewController(windowId: number): web_webview.WebviewController | undefined {
    return this.attachments.getWebviewController(windowId);
  }

  // Owner-checked removal counterpart of registerWebviewController: drops
  // the per-window attached controller only when it is still the caller's, so a
  // sibling webview's later registration is never cleared by an earlier remove.
  unregisterWebviewController(windowId: number, controller: web_webview.WebviewController): void {
    this.attachments.unregisterWebviewController(windowId, controller);
  }

  // Register UIContext (main window calls in aboutToAppear, sub-window calls after loadContent)
  registerUIContext(windowId: number, ctx: UIContext): void {
    this.attachments.registerUIContext(windowId, ctx);
  }

  // Get UIContext for the specified window
  getUIContext(windowId: number): UIContext | undefined {
    return this.attachments.getUIContext(windowId);
  }

  // Register component root for a sub-window (called by DefaultXComponent sub-window mode)
  registerComponentRoot(windowId: number, root: FrameNode): void {
    this.attachments.registerComponentRoot(windowId, root);
  }

  unregisterComponentRoot(windowId: number): void {
    this.attachments.unregisterComponentRoot(windowId);
  }

  // Static facade over WindowAttachmentRegistry.onComponentRootRegistered (used by
  // WebviewPlugin to replay deferred webview creates — timing race: webview bridge
  // create arrives ~3ms after TSFN dispatch, but FloatPage.aboutToAppear which
  // registers the componentRoot takes ~69ms). Static so it works exactly as before.
  static onComponentRootRegistered(windowId: number, callback: () => void): void {
    WindowAttachmentRegistry.onComponentRootRegistered(windowId, callback);
  }

  // Get component root for a sub-window (called by WebviewSurface.create)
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

  // Clean up controller and UIContext only (used by DefaultXComponent aboutToDisappear)
  // Does not remove from windows Map (managed by FloatPage's destroyWindow path)
  removeControllerAndUIContext(windowId: number): void {
    this.attachments.removeControllerAndUIContext(windowId);
    hilog.info(
      DOMAIN,
      "WindowManager",
      "Controller and UIContext removed for windowId: %{public}d",
      windowId,
    );
  }

  // Apply per-webview clipboard / zoom-hotkey intercept flags for a window.
  // Called from WebviewPlugin.create (sub-window path) using payload.clipboard /
  // payload.zoomHotkeys. Undefined leaves the default (true = ArkWeb native).
  // Clearing happens in removeWindow; do not clear per-webview (siblings share a window).
  // Cross-platform note: on OHOS `clipboard=false` blocks keyboard Ctrl+C/X/V (onKeyPreIme
  // swallows them), whereas on Windows (webview2) the `clipboard` property only gates JS
  // execCommand clipboard access, not keyboard. Sub-windows needing Ctrl+C must call
  // .enable_clipboard_access(). This matches the spec intent (see audit APPROVED WITH NOTES).
  // See ohos-webview-flag-clipboard / ohos-webview-flag-zoom-hotkeys specs.
  setWebviewFlags(
    windowId: number,
    clipboard?: boolean,
    zoomHotkeys?: boolean,
    win?: window.Window,
  ): void {
    // Record the WebView policy even for omitted flags. Preserve any policy
    // already configured by another WebView in this window.
    const resolvedClipboard = clipboard ?? isClipboardEnabled(windowId, win);
    const resolvedZoom = zoomHotkeys ?? isZoomHotkeysEnabled(windowId, win);
    setClipboardEnabled(windowId, resolvedClipboard, win);
    setZoomHotkeysEnabled(windowId, resolvedZoom, win);
    setClipboardEnabled(windowId, resolvedClipboard);
    setZoomHotkeysEnabled(windowId, resolvedZoom);
  }

  // Remove window: clean up all per-window state to prevent memory leaks.
  // The shared cleanup list lives in clearWindowState (also used by
  // unregisterUIAbilityStage); this method additionally detaches the
  // window-registry-specific pieces (rect listener, entry, accelerator flags).
  removeWindow(
    windowId: number,
    expectedWindow?: window.Window,
    expectedStage?: window.WindowStage,
  ): void {
    const wid = Number(windowId);
    const entry = this.windows.get(wid);
    if (expectedWindow !== undefined && entry !== undefined && entry.window !== expectedWindow) {
      return;
    }
    if (
      expectedStage !== undefined &&
      this.uiAbilityStages.has(wid) &&
      this.uiAbilityStages.get(wid) !== expectedStage
    ) {
      return;
    }
    if (
      (expectedWindow !== undefined || expectedStage !== undefined) &&
      entry === undefined &&
      !this.uiAbilityStages.has(wid)
    ) {
      return;
    }
    this.removeCloseListener(wid);
    hilog.info(DOMAIN, "WindowManager", `Removing window %{public}d from all maps`, wid);
    // Detach this window's listeners before dropping the Window reference so the native
    // side stops delivering callbacks for a window that no longer exists.
    if (entry?.focusChangeHandler) {
      try {
        entry.window.off("windowEvent", entry.focusChangeHandler);
      } catch (error) {
        hilog.warn(
          DOMAIN,
          "WindowManager",
          "off windowEvent failed for %{public}d: %{public}s",
          wid,
          String(error),
        );
      }
    }
    if (entry?.rectChangeHandler) {
      try {
        entry.window.off("windowRectChange", entry.rectChangeHandler);
      } catch (e) {
        hilog.warn(
          DOMAIN,
          "WindowManager",
          `off windowRectChange failed for %{public}d: %{public}s`,
          wid,
          String(e),
        );
      }
    }
    if (entry?.avoidAreaChangeHandler) {
      try {
        entry.window.off("avoidAreaChange", entry.avoidAreaChangeHandler);
      } catch (error) {
        hilog.warn(
          DOMAIN,
          "WindowManager",
          "off avoidAreaChange failed for %{public}d: %{public}s",
          wid,
          String(error),
        );
      }
    }
    // Clear user interaction tracking if this window was the last interacted one
    if (this.lastUserInteractedWindowId === wid) {
      this.lastUserInteractedWindowId = -1;
      hilog.info(DOMAIN, "WindowManager", "Cleared lastUserInteractedWindowId (removed window)");
    }
    // Shared per-window state (kinds/attachments/op-queues/pre-maximize).
    this.clearWindowState(wid);
    this.windows.delete(wid);
    clearClipboardEnabled(wid);
    clearZoomHotkeysEnabled(wid);
  }
}
