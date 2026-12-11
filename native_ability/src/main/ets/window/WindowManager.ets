import { FrameCallback, window, UIContext } from "@kit.ArkUI";
import { FrameNode } from "@ohos.arkui.node";
import { common } from "@kit.AbilityKit";
import pointer from "@ohos.multimodalInput.pointer";
import { hilog } from "@kit.PerformanceAnalysisKit";
import { BusinessError, deviceInfo } from "@kit.BasicServicesKit";
import display from "@ohos.display";
import * as FloatPage from "../components/FloatPage";
import { getMenuBarPort } from "../components/MenuBarSlot";
import { WINDOW_TITLE_BAR_HEIGHT } from "../components/WindowTitleBar";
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
import {
  EdgeInsets,
  REGISTRY_THROTTLE_CHANNEL,
  RectThrottle,
  WindowGeometrySnapshot,
  WindowRectEventWrap,
  WindowRectSnapshot,
  WindowSizeEventWrap,
  ZERO_EDGE_INSETS,
} from "./RectThrottle";
import { WindowAttachmentRegistry } from "./WindowAttachmentRegistry";
import { BridgeSurfaceRegion, SubWindowOptions } from "../ability/type";

export { SubWindowOptions } from "../ability/type";

// Event payload types moved to RectThrottle (issue #87 major-5); re-exported here so
// existing importers (`import {...} from "../window/WindowManager"`) keep working.
export {
  EdgeInsets,
  WindowGeometrySnapshot,
  WindowRectEventWrap,
  WindowRectSnapshot,
  WindowSizeEventWrap,
  ZERO_EDGE_INSETS,
} from "./RectThrottle";

class PostLayoutFrameCallback extends FrameCallback {
  private readonly callback: () => void;

  constructor(callback: () => void) {
    super();
    this.callback = callback;
  }

  override onIdle(_timeLeftInNano: number): void {}

  override onFrame(_frameTimeInNano: number): void {
    this.callback();
  }
}

export interface WindowFocusEventWrap {
  windowId: number;
  focused: boolean;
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
  // Phase 3 (design.md D4): set to true just before destroyWindow()/closeWindow Float
  // path calls win.destroyWindow(). throttledRectDispatch checks this to discard
  // in-flight events for a window being torn down (no consumers left).
  destroying: boolean;
}

export const INDEPENDENT_WINDOW_ID_PARAMETER = "openharmony.ability.windowId";

interface DeferredAbilityWindow {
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

type WindowDecorationMode = "system" | "csd";

/**
 * Single source of truth for one window's frame chrome. For `csd` windows the
 * `FloatPage` LocalStorage keys `decorations` / `fullscreen` are a write-only
 * projection of `csdDecorated` / `csdFullscreen` (see `updateCsdChrome`); geometry
 * never reads them back.
 */
interface ManagedWindowChrome {
  mode: WindowDecorationMode;
  /** Logical windowId in `WindowManager` when owned by core (`0` or `NEXT_WINDOW_ID`). */
  windowId?: number;
  /** Whether system container-modal decorations are enabled on SSD windows. */
  systemDecorated?: boolean;
  /** CSD windows: whether `FloatPage` should render its in-page title bar. */
  csdDecorated?: boolean;
  /** CSD windows: immersive fullscreen (title bar and edge resize handles hidden). */
  csdFullscreen?: boolean;
  /** Exact ArkUI layout-measured CSD insets reported by `FloatPage`, when mounted. */
  measuredCsdInsets?: EdgeInsets;
}

interface CsdChromeUpdate {
  decorated?: boolean;
  fullscreen?: boolean;
}

const SYNTHETIC_RECT_REASON: window.RectChangeReason = window.RectChangeReason.UNDEFINED;

function copyRect(rect: window.Rect): window.Rect {
  return {
    left: rect.left,
    top: rect.top,
    width: rect.width,
    height: rect.height,
  };
}

function copyEdgeInsets(insets: EdgeInsets): EdgeInsets {
  return {
    top: insets.top,
    right: insets.right,
    bottom: insets.bottom,
    left: insets.left,
  };
}

function sameEdgeInsets(a: EdgeInsets, b: EdgeInsets): boolean {
  return a.top === b.top && a.right === b.right && a.bottom === b.bottom && a.left === b.left;
}

interface FullscreenRestoreState {
  rect: window.Rect;
  maximized: boolean;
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

export class WindowManager {
  private static instance: WindowManager | null = null;
  private context: common.UIAbilityContext;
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
  private closeInterceptors: Set<(windowId: number) => boolean> = new Set();
  private closeListeners: Map<number, () => Promise<boolean>> = new Map();

  pendingWindowModuleName(windowId: number): string | undefined {
    return this.pendingAbilityWindows.get(windowId)?.options.nativeModuleName;
  }

  registerCloseRequestInterceptor(handler: (windowId: number) => boolean): () => void {
    this.closeInterceptors.add(handler);
    return (): void => {
      this.closeInterceptors.delete(handler);
    };
  }

  requestWindowClose(windowId: number): boolean {
    for (const handler of this.closeInterceptors.values()) {
      if (handler(windowId)) {
        return true;
      }
    }
    return false;
  }

  private registerCloseListener(win: window.Window, windowId: number): void {
    if (deviceInfo.sdkApiVersion < 15 || this.closeListeners.has(windowId)) {
      return;
    }
    const listener = async (): Promise<boolean> => this.requestWindowClose(windowId);
    try {
      win.on("windowWillClose", listener);
      this.closeListeners.set(windowId, listener);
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
    const listener = this.closeListeners.get(windowId);
    if (listener) {
      try {
        this.getWindow(windowId)?.off("windowWillClose", listener);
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
  // Per-window rect/size event throttle (leading+trailing 16ms). Extracted to its
  // own class (issue #87 major-5); throttledRectDispatch below is a facade.
  private rectThrottle: RectThrottle;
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
  private windowChromeStates: WeakMap<window.Window, ManagedWindowChrome> = new WeakMap();
  // Per-native-window synthetic rect refresh observers. Every owner of a native
  // `windowRectChange` subscription (NativeAbility main-window fan-out, BridgeHost
  // component bindings) registers here, so geometry changes that WMS does not report
  // (decoration toggles, CSD title-bar measurement, fullscreen chrome) reach exactly
  // the consumers that observe that native window, under the logical windowId each
  // of them uses.
  private rectRefreshObservers: WeakMap<window.Window, Set<() => void>> = new WeakMap();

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

  // Phase 2 (design.md D3 注入小节): single rect-change callback that createSubWindow's
  // per-window windowRectChange handler invokes. WindowManager doesn't hold a lifecycle
  // reference, so NativeAbility.onWindowStageCreate registers a callback here that fans
  // out to every lifecycle.windowStageEventCallback.onWindowRectChange(wrapped). The
  // wrapped options carry the windowId (main window = 0, sub-window = the createSubWindow
  // windowId parameter).
  private rectChangeCallback?: (options: WindowRectEventWrap) => void;
  private focusChangeCallback?: (options: WindowFocusEventWrap) => void;
  private avoidAreaChangeCallback?: (options: WindowAvoidAreaEventWrap) => void;
  private windowClosedCallback?: (windowId: number) => void;
  private windowCloseRequestedCallback?: (windowId: number) => void;
  private windowStatusChangeCallback?: (windowId: number, status: number) => void;

  private constructor(context: common.UIAbilityContext) {
    this.context = context;
    // The throttle only needs the window-lifetime `destroying` flag — injected as a
    // probe so RectThrottle stays decoupled from this class's window registry.
    this.rectThrottle = new RectThrottle((wid: number): boolean => {
      const entry = this.windows.get(wid);
      return entry?.destroying === true;
    });
  }

  static init(context: common.UIAbilityContext): void {
    if (!WindowManager.instance) {
      hilog.info(DOMAIN, "WindowManager", "WindowManager initialized");
      WindowManager.instance = new WindowManager(context);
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
    this.uiAbilityStages.set(wid, windowStage);
    this.uiAbilityContexts.set(wid, context);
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
      this.windowChromeStates.set(mainWindow, {
        mode: "system",
        windowId: wid,
        systemDecorated: true,
      });
      if (trackWindow) {
        this.registerFocusTracking(mainWindow, wid);
        this.registerCloseListener(mainWindow, wid);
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

  unregisterUIAbilityStage(windowId: number): void {
    const wid = Number(windowId);
    if (wid === 0) {
      for (const deferredId of Array.from(this.deferredAbilityWindows.keys())) {
        this.cancelDeferredWindowCreation(deferredId);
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
    const win = this.getWindow(wid);
    if (win) {
      this.windowOpQueues.delete(win);
      this.preMaximizeRects.delete(win);
      this.fullscreenRestoreStates.delete(win);
      this.windowChromeStates.delete(win);
      clearClipboardEnabled(wid, win);
      clearZoomHotkeysEnabled(wid, win);
    }
    clearClipboardEnabled(wid);
    clearZoomHotkeysEnabled(wid);
    this.uiAbilityContexts.delete(wid);
    this.windowKinds.delete(wid);
    this.transparentFlags.delete(wid);
    this.attachments.clearWindow(wid);
    this.rectThrottle.clearWindow(wid);
    if (this.lastFocusedWindowId === wid) {
      this.lastFocusedWindowId = -1;
      this.lastFocusedWindow = null;
    }
    if (this.lastUserInteractedWindowId === wid) {
      this.lastUserInteractedWindowId = -1;
    }
    if (wid > 0) {
      this.windowClosedCallback?.(wid);
    }
    clearWindowNativeMouseTracked(wid);
    unregisterKeySynthesisController(wid);
    unregisterWebFocus(wid);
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
  private registerFocusTracking(win: window.Window, windowId: number): void {
    const handler = (eventType: window.WindowEventType): void => {
      // Track last focused window
      if (eventType === window.WindowEventType.WINDOW_ACTIVE) {
        this.lastFocusedWindow = win;
        this.lastFocusedWindowId = windowId;
        hilog.info(DOMAIN, "WindowManager", "Last focused window updated: id=%{public}d", windowId);
        this.focusChangeCallback?.({ windowId, focused: true });
      } else if (eventType === window.WindowEventType.WINDOW_INACTIVE) {
        this.focusChangeCallback?.({ windowId, focused: false });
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
    const entry = this.windows.get(windowId);
    if (entry) {
      entry.focusChangeHandler = handler;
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

  async restorePreMaximizeRect(windowId: number, win: window.Window): Promise<void> {
    const wid = Number(windowId);
    const saved = this.preMaximizeRects.get(win);
    if (!saved) {
      return;
    }
    this.preMaximizeRects.delete(win);
    try {
      await win.moveTo(saved.left, saved.top);
    } catch (err) {
      // Position restore is best-effort: the caller's recover() already succeeded —
      // a moveTo failure must not surface as a recover failure.
      hilog.warn(
        DOMAIN,
        "WindowManager",
        "restorePreMaximizeRect %{public}d moveTo failed: %{public}s",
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
    if (deviceInfo.sdkApiVersion < 14) {
      hilog.warn(
        DOMAIN,
        "WindowManager",
        "setWindowTopmost: API14+ required, current %{public}d; no-op",
        deviceInfo.sdkApiVersion,
      );
      return;
    }
    const win = this.getWindow(windowId);
    if (!win) {
      throw new Error(`setWindowTopmost: window ${windowId} not found`);
    }
    await win.setWindowTopmost(topmost);
    hilog.info(
      DOMAIN,
      "WindowManager",
      "setWindowTopmost %{public}d topmost=%{public}s OK",
      windowId,
      String(topmost),
    );
  }

  async setWindowTitle(windowId: number, title: string): Promise<void> {
    const win = this.getWindow(windowId);
    if (!win) {
      throw new Error(`setWindowTitle: window ${windowId} not found`);
    }
    const entry = this.windows.get(windowId);
    if (entry?.storage) {
      entry.storage.setOrCreate("title", title);
    }
    await win.setWindowTitle(title);
    hilog.info(
      DOMAIN,
      "WindowManager",
      'setWindowTitle %{public}d title="%{public}s" OK',
      windowId,
      title,
    );
  }

  setWindowLimits(windowId: number, minW: number, minH: number, maxW: number, maxH: number): void {
    // win.setWindowLimits() is API11+. Params are px (0 = no limit / system default).
    // WindowLimits fields: minWidth/minHeight/maxWidth/maxHeight (NOT minWindowWidth etc.)
    // ⚠️ Triggers OnSizeChange — caller must not invoke frequently on main window (appfreeze risk).
    //
    // Min slots 0→1 translation: the system treats minWidth/minHeight = 0 as "keep
    // the current limits", NOT as "lift them" (verified on HAD-W32 PC / API 23:
    // setWindowLimits({minWidth: 0, ...}) returns the previous min unchanged, so
    // tao's set_min_inner_size(None) — which dispatches 0 — could never lift a
    // previously-set minimum). 1px is clamped by the system to its product-level
    // absolute minimum (608×136 outer on the reference PC), which IS the semantic
    // "no app-level minimum" under the intersection-of-limits model. Max slots keep
    // 0 — the system maps maxWidth/maxHeight = 0 to its own default ceiling
    // (7296×7296 on the reference PC), so no translation is needed there.
    this.withWindow(windowId, "setWindowLimits", (win: window.Window) => {
      const limits: window.WindowLimits = {
        minWidth: Math.max(minW, 1),
        minHeight: Math.max(minH, 1),
        maxWidth: maxW,
        maxHeight: maxH,
      };
      this.fireAndForget(
        win.setWindowLimits(limits),
        "setWindowLimits",
        windowId,
        (actual: window.WindowLimits) => {
          hilog.info(
            DOMAIN,
            "WindowManager",
            "setWindowLimits %{public}d OK: min=%{public}dx%{public}d max=%{public}dx%{public}d",
            windowId,
            actual.minWidth,
            actual.minHeight,
            actual.maxWidth,
            actual.maxHeight,
          );
        },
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
      this.serializeOp(windowId, () =>
        // FOLLOW_APP_IMMERSIVE_SETTING preserves the existing fullscreen layout,
        // so no setWindowLayoutFullScreen(true) needed after recover.
        win.recover().then(async () => {
          // recover() positions the restored floating window via WMS
          // GetFullScreenToFloatingRect — pointer-anchored, designed for drag-off-
          // titlebar unmaximize — NOT the pre-maximize rect (device-verified: a
          // window created at [0,0] came back at [1913,0], i.e. under the cursor /
          // top-right where the ❐ button was clicked). moveTo() the rect snapshotted
          // in maximizeWindow() to restore the original position. Size is NOT
          // re-applied: GetFullScreenToFloatingRect preserves the floating w/h.
          if (this.preMaximizeRects.has(win)) {
            await this.restorePreMaximizeRect(windowId, win);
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
        }),
      );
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
    return this.serializeOp(
      windowId,
      async (): Promise<void> => {
        options.beforeRun?.();
        if (!win) {
          throw new Error(`setFullscreen: window ${windowId} not found`);
        }
        const isDesktop = display.getDefaultDisplaySync().width > 800;
        if (isDesktop) {
          if (on) {
            const previous = this.fullscreenRestoreStates.get(win) ?? {
              rect: win.getWindowProperties().windowRect,
              maximized: win.getWindowStatus() === window.WindowStatusType.MAXIMIZE,
            };
            await win.maximize(window.MaximizePresentation.ENTER_IMMERSIVE);
            this.fullscreenRestoreStates.set(win, previous);
            await win.setTitleAndDockHoverShown(false, false);
          } else {
            const previous = this.fullscreenRestoreStates.get(win);
            await win.recover();
            if (previous?.maximized) {
              await win.maximize(window.MaximizePresentation.EXIT_IMMERSIVE);
            } else if (previous && previous.rect.width > 0 && previous.rect.height > 0) {
              // WMS recover() places the floating window near the pointer. Fullscreen
              // exit must instead restore the bounds from before entering fullscreen.
              await win.resize(previous.rect.width, previous.rect.height);
              await win.moveWindowTo(previous.rect.left, previous.rect.top);
            }
            await win.setTitleAndDockHoverShown(true, true);
            this.fullscreenRestoreStates.delete(win);
          }
        } else {
          try {
            await win.setWindowLayoutFullScreen(on);
            await win.setWindowSystemBarEnable(on ? [] : ["status", "navigation"]);
          } catch (error) {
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
        const menuPort = getMenuBarPort(win);
        menuPort?.onMenubarVisibility(windowId, !on);
        if (on) {
          menuPort?.onMenuShown(windowId, false);
        }
        // CSD windows hide the FloatPage title bar while immersive; SSD windows'
        // container-modal chrome is reflected by WMS drawableRect. Either way the
        // client rect changed, so refresh every observer of this native window.
        this.updateCsdChrome(win, { fullscreen: on });
        this.scheduleRectRefresh(windowId, win);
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
    if (this.isUIAbilityMainWindow(windowId)) {
      throw new Error(
        `Decoration button flags are not supported on the OpenHarmony main window (id=${windowId})`,
      );
    }
    const entry = this.windows.get(windowId);
    if (!entry || !entry.storage) {
      throw new Error(`setDecorationFlags: window ${windowId} not found`);
    }
    entry.storage.setOrCreate("closable", (flags & 1) !== 0);
    entry.storage.setOrCreate("maximizable", (flags & 2) !== 0);
    entry.storage.setOrCreate("minimizable", (flags & 4) !== 0);
    entry.storage.setOrCreate("resizable", (flags & 8) !== 0);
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

  isMaximized(windowId: number): boolean {
    const win = this.getWindow(windowId);
    if (!win) {
      return false;
    }
    return win.getWindowStatus() === window.WindowStatusType.MAXIMIZE;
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
      const context = this.uiAbilityContexts.get(Number(windowId));
      if (!context) {
        throw new Error(`No Ability context for window ${windowId}`);
      }
      await context.terminateSelf();
      if (this.uiAbilityContexts.get(windowId) === context) {
        this.removeWindow(windowId);
        this.unregisterUIAbilityStage(windowId);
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
    if (!entry) {
      return;
    }
    entry.destroying = true;
    try {
      await entry.window.destroyWindow();
    } catch (error) {
      entry.destroying = false;
      throw error as Error;
    }
    // Native teardown can unregister the window before its Promise settles.
    if (this.windows.get(windowId) === entry) {
      this.removeWindow(windowId);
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

  async createSubWindow(opts: SubWindowOptions): Promise<number> {
    if (this.creatingWindows.has(opts.windowId)) {
      throw new Error(`Window ${opts.windowId} is already being created`);
    }
    const creation = this.createSubWindowImpl(opts);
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

  private async createAbilityWindow(opts: SubWindowOptions, abilityName: string): Promise<number> {
    if (opts.show === false) {
      // startAbility foregrounds a main window even if its content never calls
      // showWindow. Keep hidden workspaces logical until the caller shows them.
      const requested = await new Promise<boolean>((resolve) => {
        this.deferredAbilityWindows.set(opts.windowId, {
          options: opts,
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
      await Promise.all([
        ready,
        this.context
          .startAbility(
            {
              bundleName: this.context.abilityInfo.bundleName,
              moduleName: this.context.abilityInfo.moduleName,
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

  private async createSubWindowImpl(opts: SubWindowOptions): Promise<number> {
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
    const mainStage = this.uiAbilityStages.get(0);
    if (!mainStage) {
      hilog.error(DOMAIN, "WindowManager", "WindowStage not set. Call setWindowStage() first.");
      throw new Error("WindowStage not set");
    }

    if (
      opts.independent &&
      opts.modal !== true &&
      opts.nativeModuleName &&
      this.independentWindowAbility &&
      (deviceInfo.deviceType === "2in1" || deviceInfo.deviceType === "tablet")
    ) {
      return this.createAbilityWindow(opts, this.independentWindowAbility);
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
    const isAbilityMainWin = this.isUIAbilityMainWindow(windowId);
    let storage = new LocalStorage();
    storage.setOrCreate("windowId", windowId);
    storage.setOrCreate("nativeModuleName", opts.nativeModuleName ?? "");
    // `decorations` / `fullscreen` are a projection of ManagedWindowChrome (see
    // updateCsdChrome); FloatPage renders from them, geometry never reads them back.
    storage.setOrCreate("decorations", isAbilityMainWin ? false : decorations);
    storage.setOrCreate("fullscreen", false);
    // D group decoration flags default (all available; setDecorationFlags updates them)
    storage.setOrCreate("closable", true);
    storage.setOrCreate("maximizable", true);
    storage.setOrCreate("minimizable", true);
    storage.setOrCreate("resizable", true);
    // Title (set by setWindowTitle → updates this via setWindowTitle impl)
    storage.setOrCreate("title", "");
    this.windows.set(windowId, {
      window: win,
      storage,
      focusOnShow: opts.modal === true ? undefined : (opts.focus ?? true),
      destroying: false,
    });
    if (!this.windowKinds.has(windowId)) {
      this.windowKinds.set(windowId, WindowKind.Float);
    }
    this.windowChromeStates.set(
      win,
      isAbilityMainWin
        ? { mode: "system", windowId, systemDecorated: decorations }
        : { mode: "csd", windowId, csdDecorated: decorations, csdFullscreen: false },
    );

    // Phase 2 (design.md D3): register this sub-window's windowRectChange handler.
    // This is the only clean registration point for Float sub-windows — createSubWindow
    // holds both `win` and `windowId`. The handler wraps { windowId, reason, rect } and
    // invokes the single rectChangeCallback (registered by NativeAbility.onWindowStageCreate
    // to fan out to lifecycles), so the Rust window_rect_change closure routes the rect
    // into the per-window HashMap at key windowId (design.md D2/D4). Registered BEFORE
    // loadContentByName so early rect changes (resize to target size) are captured.
    // The handler reference is stored in the WindowEntry so destroyWindow/removeWindow
    // can win.off("windowRectChange", handler) to avoid leaking the listener.
    let rectChangeHandler: ((options: window.RectChangeOptions) => void) | undefined = (
      options: window.RectChangeOptions,
    ): void => {
      try {
        if (options.reason === window.RectChangeReason.RECOVER) {
          // A system-driven recover leaves immersive fullscreen without going through
          // setFullscreenAsync. Restore the CSD title bar, then refresh every observer
          // of this window: other native listeners (BridgeHost bindings) may already
          // have sampled the pre-recover chrome for this same WMS event.
          if (this.updateCsdChrome(win, { fullscreen: false })) {
            this.scheduleRectRefresh(windowId, win);
          }
          getMenuBarPort(win)?.onMenubarVisibility(windowId, true);
        }
        // Phase 3 (design.md D5): deep-copy rect fields — do not store system object ref.
        // Phase 3 (design.md D3): route through per-window throttle (leading+trailing 16ms).
        const wrapped = WindowManager.buildRectEventWrap(
          windowId,
          options.reason,
          options.rect,
          win,
        );
        this.throttledRectDispatch(
          windowId,
          wrapped,
          (w: object) => {
            this.rectChangeCallback?.(w as WindowRectEventWrap);
          },
          "rect",
        );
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
      let entry = this.windows.get(windowId);
      if (entry) {
        entry.rectChangeHandler = rectChangeHandler;
      }
    }

    const avoidAreaChangeHandler = (options: window.AvoidAreaOptions): void => {
      this.avoidAreaChangeCallback?.({
        windowId,
        type: options.type,
        area: options.area,
      });
    };
    try {
      win.on("avoidAreaChange", avoidAreaChangeHandler);
      const entry = this.windows.get(windowId);
      if (entry) {
        entry.avoidAreaChangeHandler = avoidAreaChangeHandler;
      }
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
    this.registerFocusTracking(win, windowId);
    this.registerCloseListener(win, windowId);

    try {
      hilog.info(
        DOMAIN,
        "WindowManager",
        `Loading content: FloatPage for window %{public}d`,
        windowId,
      );
      await win.loadContentByName(FloatPage.RouteName, storage);
      ensureCreationActive();
      hilog.info(
        DOMAIN,
        "WindowManager",
        `UI content loaded successfully for window: %{public}d`,
        windowId,
      );

      // Seed outer + drawable rect caches right after content load.
      if (isAbilityMainWin && !decorations) {
        this.applySystemDecorations(win, windowId, false);
      }
      try {
        const snapshot = WindowManager.readWindowRectSnapshot(win);
        if (snapshot) {
          const wrapped: WindowRectEventWrap = {
            windowId,
            reason: window.RectChangeReason.UNDEFINED,
            rect: snapshot.rect,
            drawable: snapshot.drawable,
            csdInsets: snapshot.csdInsets,
            realWindowId: snapshot.realWindowId,
          };
          this.throttledRectDispatch(
            windowId,
            wrapped,
            (w: object) => {
              this.rectChangeCallback?.(w as WindowRectEventWrap);
            },
            "rect",
          );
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
        let targetWidth = width;
        let targetHeight = height;
        if (opts.sizeSpace === "client") {
          const chrome = this.resolveChromeInsetsForLimits(win, windowId);
          targetWidth = width + chrome.left + chrome.right;
          targetHeight = height + chrome.top + chrome.bottom;
        }
        await win.resize(targetWidth, targetHeight);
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

  // setDecorations: controls visibility of window decorations (title bar).
  // Main UIAbility window: win.setWindowDecorVisible(decorations) — PC/2in1 window decoration API (since API 20).
  //   Reference implementation: demo3signature/entry/src/main/ets/pages/Index.ets toggleWindowDecor.
  //   The old implementation used hideSystemBar/showSystemBar (status bar, since deleted),
  //   which was wrong — status bar != title bar.
  //   May be unsupported on phones (throws 801); the catch fallback does not affect other logic.
  // Float sub-window: LocalStorage setOrCreate('decorations') — FloatPage @LocalStorageProp reactively re-renders.
  setDecorations(windowId: number, decorations: boolean): boolean {
    hilog.info(
      DOMAIN,
      "WindowManager",
      "setDecorations %{public}d decorations=%{public}s ENTER",
      windowId,
      String(decorations),
    );
    // UIAbility main windows (primary id 0 and NativeWindowAbility windows) control
    // system title-bar decorations directly. Check this BEFORE `this.windows` so an
    // independent NativeWindowAbility (which also registers a `windows` entry) is
    // routed to the system decoration API rather than LocalStorage.
    if (this.isUIAbilityMainWindow(windowId)) {
      const win = this.getWindow(windowId);
      if (!win) {
        hilog.warn(
          DOMAIN,
          "WindowManager",
          "setDecorations: main window %{public}d not found",
          windowId,
        );
        return false;
      }
      if (!this.applySystemDecorations(win, windowId, decorations)) {
        return false;
      }
      hilog.info(
        DOMAIN,
        "WindowManager",
        "setDecorations %{public}d setWindowDecorVisible(%{public}s) OK",
        windowId,
        String(decorations),
      );
      // Toggling system decorations changes `drawableRect` without changing `windowRect`,
      // so WMS does not emit `windowRectChange`. Refresh immediately and on the next
      // rendered ArkUI frame once container-modal layout settles.
      this.scheduleRectRefresh(windowId, win);
      return true;
    }
    const wid = Number(windowId);
    const entry = this.windows.get(wid);
    if (entry && entry.storage) {
      // Float sub-window: FloatPage's in-page title bar (CSD). updateCsdChrome owns the
      // state and projects it into the FloatPage LocalStorage.
      this.updateCsdChrome(entry.window, { decorated: decorations });
      hilog.info(
        DOMAIN,
        "WindowManager",
        `Decorations set to %{public}s for sub-window %{public}d (LocalStorage)`,
        String(decorations),
        wid,
      );
      this.scheduleRectRefresh(wid, entry.window);
      return true;
    }
    return false;
  }

  private applySystemDecorations(
    win: window.Window,
    windowId: number,
    decorations: boolean,
  ): boolean {
    let decorApplied = false;
    let titleButtonsApplied = false;
    try {
      win.setWindowDecorVisible(decorations);
      decorApplied = true;
    } catch (err) {
      hilog.warn(
        DOMAIN,
        "WindowManager",
        "setDecorations %{public}d setWindowDecorVisible failed: %{public}s",
        windowId,
        String(err),
      );
    }
    if (deviceInfo.sdkApiVersion >= 14) {
      try {
        win.setWindowTitleButtonVisible(decorations, decorations, decorations);
        titleButtonsApplied = true;
      } catch (err) {
        hilog.warn(
          DOMAIN,
          "WindowManager",
          "setDecorations %{public}d setWindowTitleButtonVisible failed: %{public}s",
          windowId,
          String(err),
        );
      }
    }
    if (!decorApplied && !titleButtonsApplied) {
      return false;
    }
    this.setSystemWindowDecorated(win, decorations, Number(windowId));
    return true;
  }

  private scheduleRectRefresh(windowId: number, win: window.Window): void {
    const wid = Number(windowId);
    this.pushSyntheticRectChange(wid, win);
    try {
      win
        .getUIContext()
        .postFrameCallback(
          new PostLayoutFrameCallback(() => this.pushSyntheticRectChange(wid, win)),
        );
    } catch {
      setTimeout(() => this.pushSyntheticRectChange(wid, win), 0);
    }
  }

  /**
   * Registers a synthetic rect refresh observer for one native window. The owner of
   * a native `windowRectChange` subscription re-samples and delivers the window's
   * geometry under its own logical windowId and throttle channel when invoked.
   * Returns an idempotent disposer.
   */
  addRectRefreshObserver(win: window.Window, observer: () => void): () => void {
    let observers = this.rectRefreshObservers.get(win);
    if (observers === undefined) {
      observers = new Set();
      this.rectRefreshObservers.set(win, observers);
    }
    observers.add(observer);
    return (): void => {
      const current = this.rectRefreshObservers.get(win);
      if (current === undefined) {
        return;
      }
      current.delete(observer);
      if (current.size === 0) {
        this.rectRefreshObservers.delete(win);
      }
    };
  }

  /** Synthetic `windowRectChange` options for `win`'s current outer rect. */
  static syntheticRectChangeOptions(win: window.Window): window.RectChangeOptions {
    return {
      rect: copyRect(win.getWindowProperties().windowRect),
      reason: SYNTHETIC_RECT_REASON,
    };
  }

  private notifyRectRefreshObservers(win: window.Window): void {
    const observers = this.rectRefreshObservers.get(win);
    if (observers === undefined) {
      return;
    }
    for (const observer of Array.from(observers)) {
      try {
        observer();
      } catch (e) {
        hilog.warn(DOMAIN, "WindowManager", "rect refresh observer failed: %{public}s", String(e));
      }
    }
  }

  /**
   * Re-samples `win` and delivers it to every consumer of that native window:
   * registered refresh observers (NativeAbility main-window fan-out, BridgeHost
   * component bindings) and, for registry windows (Float sub-windows and
   * NativeWindowAbility windows), the per-window registry callback under the
   * window's logical id. The primary UIAbility main window is not a registry window,
   * so it is never broadcast as logical windowId 0 from here.
   */
  private pushSyntheticRectChange(windowId: number, win: window.Window): void {
    this.notifyRectRefreshObservers(win);
    const wid = Number(windowId);
    const entry = this.windows.get(wid);
    if (entry === undefined || entry.window !== win) {
      return;
    }
    try {
      const snapshot = WindowManager.readWindowRectSnapshot(win);
      if (!snapshot) {
        return;
      }
      const wrapped: WindowRectEventWrap = {
        windowId: wid,
        reason: SYNTHETIC_RECT_REASON,
        rect: snapshot.rect,
        drawable: snapshot.drawable,
        csdInsets: snapshot.csdInsets,
        realWindowId: snapshot.realWindowId,
      };
      this.throttledRectDispatch(
        wid,
        wrapped,
        (w: object) => {
          this.rectChangeCallback?.(w as WindowRectEventWrap);
        },
        "rect",
      );
    } catch (e) {
      hilog.warn(
        DOMAIN,
        "WindowManager",
        "pushSyntheticRectChange %{public}d failed: %{public}s",
        wid,
        String(e),
      );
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

  /**
   * Phase 3 (design.md D2/D4/D6): per-window leading+trailing throttle for rect/size
   * events. Implementation lives in RectThrottle (extracted, issue #87 major-5).
   * `channel` names the delivery target: the per-window registry (default) uses the
   * unique logical windowId, while NativeAbility main-window fan-outs and BridgeHost
   * component bindings — which all address their window as logical id 0 — each pass
   * their own channel so events of different native windows never coalesce.
   */
  throttledRectDispatch(
    windowId: number,
    payload: object,
    dispatchFn: (w: object) => void,
    kind: string,
    channel: string = REGISTRY_THROTTLE_CHANNEL,
  ): void {
    this.rectThrottle.dispatch(windowId, payload, dispatchFn, kind, channel);
  }

  /**
   * Drops pending throttled rect/size payloads of one delivery channel (a detached
   * BridgeHost component binding or a torn-down NativeAbility main-window fan-out).
   */
  clearThrottleChannel(channel: string): void {
    this.rectThrottle.clearChannel(channel);
  }

  /** Phase 2 (design.md D3 注入小节): register the single rect-change fan-out callback.
   *  Called by NativeAbility.onWindowStageCreate; createSubWindow's per-window
   *  windowRectChange handler wraps { windowId, reason, rect } and invokes it, which
   *  forwards to every lifecycle.windowStageEventCallback.onWindowRectChange. */
  registerRectChangeCallback(cb: (options: WindowRectEventWrap) => void): void {
    this.rectChangeCallback = cb;
  }

  registerFocusChangeCallback(cb: (options: WindowFocusEventWrap) => void): void {
    this.focusChangeCallback = cb;
  }

  unregisterFocusChangeCallback(): void {
    this.focusChangeCallback = undefined;
  }

  registerAvoidAreaChangeCallback(cb: (options: WindowAvoidAreaEventWrap) => void): void {
    this.avoidAreaChangeCallback = cb;
  }

  unregisterAvoidAreaChangeCallback(): void {
    this.avoidAreaChangeCallback = undefined;
  }

  unregisterRectChangeCallback(): void {
    this.rectChangeCallback = undefined;
  }

  registerWindowClosedCallback(cb: (windowId: number) => void): void {
    this.windowClosedCallback = cb;
  }

  unregisterWindowClosedCallback(): void {
    this.windowClosedCallback = undefined;
  }

  registerWindowCloseRequestedCallback(cb: (windowId: number) => void): void {
    this.windowCloseRequestedCallback = cb;
  }

  unregisterWindowCloseRequestedCallback(): void {
    this.windowCloseRequestedCallback = undefined;
  }

  notifyWindowCloseRequested(windowId: number): void {
    this.windowCloseRequestedCallback?.(windowId);
  }

  registerWindowStatusChangeCallback(cb: (windowId: number, status: number) => void): void {
    this.windowStatusChangeCallback = cb;
  }

  unregisterWindowStatusChangeCallback(): void {
    this.windowStatusChangeCallback = undefined;
  }

  notifyWindowStatusChange(windowId: number, status: number): void {
    this.syncCsdFullscreenWithStatus(windowId, status);
    this.windowStatusChangeCallback?.(windowId, status);
  }

  /**
   * Leaves CSD immersive fullscreen when WMS reports the window floating again
   * through a path that bypassed `setFullscreenAsync` (system recover, gesture,
   * keyboard shortcut). Entry is never inferred from `FULL_SCREEN`: apps targeting
   * API < 14 also receive `FULL_SCREEN` for plain maximized windows, which must
   * keep their title bar.
   */
  private syncCsdFullscreenWithStatus(windowId: number, status: number): void {
    if (status !== window.WindowStatusType.FLOATING) {
      return;
    }
    const wid = Number(windowId);
    const entry = this.windows.get(wid);
    if (entry === undefined) {
      return;
    }
    if (this.updateCsdChrome(entry.window, { fullscreen: false })) {
      this.scheduleRectRefresh(wid, entry.window);
    }
  }

  private static csdTitleBarVisible(state: ManagedWindowChrome): boolean {
    return state.mode === "csd" && state.csdDecorated === true && state.csdFullscreen !== true;
  }

  /**
   * Applies one CSD chrome transition to the single source of truth and projects
   * it into the FloatPage LocalStorage (`decorations` / `fullscreen`). A hidden
   * title bar drops its stale measurement so a remount (possibly on a display with
   * a different density) is re-measured. Returns whether title-bar visibility —
   * and therefore the client rect — changed; callers own the rect refresh.
   */
  private updateCsdChrome(win: window.Window, update: CsdChromeUpdate): boolean {
    const state = this.windowChromeStates.get(win);
    if (state === undefined || state.mode !== "csd") {
      return false;
    }
    const wasVisible = WindowManager.csdTitleBarVisible(state);
    if (update.decorated !== undefined) {
      state.csdDecorated = update.decorated;
    }
    if (update.fullscreen !== undefined) {
      state.csdFullscreen = update.fullscreen;
    }
    const visible = WindowManager.csdTitleBarVisible(state);
    if (!visible) {
      state.measuredCsdInsets = undefined;
    }
    const entry = state.windowId !== undefined ? this.windows.get(state.windowId) : undefined;
    if (entry?.storage !== undefined && entry.window === win) {
      entry.storage.setOrCreate("decorations", state.csdDecorated === true);
      entry.storage.setOrCreate("fullscreen", state.csdFullscreen === true);
    }
    return wasVisible !== visible;
  }

  setSystemWindowDecorated(win: window.Window, decorated: boolean, windowId?: number): void {
    const existing = this.windowChromeStates.get(win);
    if (existing && existing.mode === "system") {
      existing.systemDecorated = decorated;
      if (windowId !== undefined) {
        existing.windowId = windowId;
      }
      return;
    }
    this.windowChromeStates.set(win, {
      mode: "system",
      windowId,
      systemDecorated: decorated,
    });
  }

  clearWindowChromeState(win: window.Window): void {
    this.windowChromeStates.delete(win);
  }

  private isSystemWindowDecorated(win: window.Window): boolean {
    const state = this.windowChromeStates.get(win);
    return state?.mode === "system" && state.systemDecorated === true;
  }

  private decoratedSystemChromeHeightPx(win: window.Window): number {
    try {
      const decorVp = win.getWindowDecorHeight();
      if (!Number.isFinite(decorVp) || decorVp <= 0) {
        return 0;
      }
      return Math.round(win.getUIContext().vp2px(decorVp));
    } catch (error) {
      hilog.warn(
        DOMAIN,
        "WindowManager",
        "title-bar height fallback failed: %{public}s",
        String(error),
      );
      return 0;
    }
  }

  /**
   * Reports ArkUI layout-measured client-side decoration insets (physical px)
   * from `FloatPage`'s mounted title bar. When the effective CSD inset changes
   * (first layout replacing the `vp2px` estimate, cross-DPI monitor move), every
   * observer of the window is refreshed so Rust `inner_rect_for` stays pixel-exact.
   *
   * Stateless change detection: the effective inset is resolved before and after
   * applying the measurement. Every other input of `resolveCsdInsets` (decorations,
   * fullscreen) already refreshes through `updateCsdChrome` callers, so consumers
   * always hold the "before" value when this runs.
   */
  reportCsdInsets(windowId: number, insets: EdgeInsets): void {
    const wid = Number(windowId);
    const entry = this.windows.get(wid);
    if (!entry) {
      return;
    }
    const state = this.windowChromeStates.get(entry.window);
    if (!state || !WindowManager.csdTitleBarVisible(state)) {
      // Late layout callbacks of an unmounting title bar must not seed a stale value.
      return;
    }
    const normalized: EdgeInsets = {
      top: Math.max(0, Math.round(insets.top)),
      right: Math.max(0, Math.round(insets.right)),
      bottom: Math.max(0, Math.round(insets.bottom)),
      left: Math.max(0, Math.round(insets.left)),
    };
    const before = this.resolveCsdInsets(entry.window, false);
    state.measuredCsdInsets =
      normalized.top === 0 &&
      normalized.right === 0 &&
      normalized.bottom === 0 &&
      normalized.left === 0
        ? undefined
        : normalized;
    const after = this.resolveCsdInsets(entry.window, false);
    if (!sameEdgeInsets(before, after)) {
      this.pushSyntheticRectChange(wid, entry.window);
    }
  }

  /**
   * Resolves the active client-side decoration (CSD) insets in integer physical px.
   *
   * Non-zero only for `FloatPage` windows whose in-page title bar is currently
   * visible (`csdDecorated && !csdFullscreen` in `ManagedWindowChrome`). Prefers
   * the exact ArkUI layout measurement reported by `WindowTitleBar`, falling back
   * to `Math.round(uiContext.vp2px(WINDOW_TITLE_BAR_HEIGHT))` before the first
   * rendered frame.
   */
  resolveCsdInsets(win: window.Window, requirePrecise: boolean = false): EdgeInsets {
    const state = this.windowChromeStates.get(win);
    if (!state || !WindowManager.csdTitleBarVisible(state)) {
      return copyEdgeInsets(ZERO_EDGE_INSETS);
    }
    if (state.measuredCsdInsets && state.measuredCsdInsets.top > 0) {
      return copyEdgeInsets(state.measuredCsdInsets);
    }
    try {
      const topPx = Math.round(win.getUIContext().vp2px(WINDOW_TITLE_BAR_HEIGHT));
      if (!Number.isFinite(topPx) || topPx <= 0) {
        if (requirePrecise) {
          throw new Error(
            `no precise client-side decor available for window ${state.windowId} (vp2px=${topPx})`,
          );
        }
        return copyEdgeInsets(ZERO_EDGE_INSETS);
      }
      return {
        top: topPx,
        right: 0,
        bottom: 0,
        left: 0,
      };
    } catch (e) {
      if (requirePrecise) {
        throw new Error(
          `no precise client-side decor available for window ${state.windowId}: ${String(e)}`,
        );
      }
      hilog.warn(
        DOMAIN,
        "WindowManager",
        "resolveCsdInsets %{public}d: UIContext unavailable (%{public}s)",
        state.windowId,
        String(e),
      );
      return copyEdgeInsets(ZERO_EDGE_INSETS);
    }
  }

  /**
   * Computes a single atomic geometry snapshot for `win`, normalizing both
   * system container-modal chrome (SSD) and in-page `FloatPage` chrome (CSD)
   * into `clientRect` and `chromeInsets`.
   */
  resolveWindowGeometry(
    win: window.Window,
    requirePreciseChrome: boolean = false,
  ): WindowGeometrySnapshot {
    const props = win.getWindowProperties();
    const outer = copyRect(props.windowRect);
    const osDrawable = copyRect(props.drawableRect);
    const realWindowId = typeof props.id === "number" && props.id > 0 ? props.id : 0;
    let sysLeft = 0;
    let sysTop = 0;
    let sysRight = 0;
    let sysBottom = 0;
    if (osDrawable.width > 0 && osDrawable.height > 0) {
      if (outer.width <= 0 || outer.height <= 0) {
        throw new Error(
          `degenerate window rect (${outer.width}x${outer.height} — window state abnormal)`,
        );
      }
      const sysWidth = outer.width - osDrawable.width;
      const sysHeight = outer.height - osDrawable.height;
      if (sysWidth < 0 || sysHeight < 0) {
        throw new Error(
          `drawable rect (${osDrawable.width}x${osDrawable.height}) exceeds window rect (${outer.width}x${outer.height})`,
        );
      }
      sysLeft = Math.max(0, Math.min(osDrawable.left, sysWidth));
      sysTop = Math.max(0, Math.min(osDrawable.top, sysHeight));
      sysRight = sysWidth - sysLeft;
      sysBottom = sysHeight - sysTop;
    } else if (requirePreciseChrome && this.isSystemWindowDecorated(win)) {
      const state = this.windowChromeStates.get(win);
      const label =
        state?.windowId !== undefined && this.isUIAbilityMainWindow(state.windowId)
          ? ""
          : ` for decorated window ${realWindowId}`;
      throw new Error(
        `no precise decor available${label} (outer=${outer.width}x${outer.height}, drawable=${osDrawable.width}x${osDrawable.height} — content not loaded / window state abnormal)`,
      );
    }
    const csd = this.resolveCsdInsets(win, requirePreciseChrome);
    const chromeInsets: EdgeInsets = {
      top: sysTop + csd.top,
      right: sysRight + csd.right,
      bottom: sysBottom + csd.bottom,
      left: sysLeft + csd.left,
    };
    const clientRect: window.Rect =
      osDrawable.width > 0 && osDrawable.height > 0
        ? {
            left: osDrawable.left + csd.left,
            top: osDrawable.top + csd.top,
            width: Math.max(0, osDrawable.width - csd.left - csd.right),
            height: Math.max(0, osDrawable.height - csd.top - csd.bottom),
          }
        : { left: 0, top: 0, width: 0, height: 0 };
    return {
      outerRect: outer,
      osDrawableRect: osDrawable,
      clientRect,
      csdInsets: csd,
      chromeInsets,
      realWindowId,
    };
  }

  /**
   * Resolves total window chrome insets for inner window-limit calculations,
   * degrading gracefully to `getWindowDecorHeight()` + `resolveCsdInsets()` when
   * `drawableRect` is not yet populated.
   */
  resolveChromeInsetsForLimits(win: window.Window, windowId: number = -1): EdgeInsets {
    try {
      const geometry = this.resolveWindowGeometry(win, false);
      if (geometry.osDrawableRect.width > 0 && geometry.osDrawableRect.height > 0) {
        return geometry.chromeInsets;
      }
      const sysTop = this.isSystemWindowDecorated(win)
        ? this.decoratedSystemChromeHeightPx(win)
        : 0;
      const csd = geometry.csdInsets;
      return {
        top: sysTop + csd.top,
        right: csd.right,
        bottom: csd.bottom,
        left: csd.left,
      };
    } catch (error) {
      const sysTop = this.isSystemWindowDecorated(win)
        ? this.decoratedSystemChromeHeightPx(win)
        : 0;
      const csd = this.resolveCsdInsets(win, false);
      const degraded: EdgeInsets = {
        top: sysTop + csd.top,
        right: csd.right,
        bottom: csd.bottom,
        left: csd.left,
      };
      hilog.warn(
        DOMAIN,
        "WindowManager",
        "set-limits %{public}d: chrome compensation degraded (%{public}s) — chrome=%{public}dx%{public}d",
        windowId,
        String(error),
        degraded.left + degraded.right,
        degraded.top + degraded.bottom,
      );
      return degraded;
    }
  }

  static buildRectEventWrap(
    windowId: number,
    reason: window.RectChangeReason,
    outerRect: window.Rect,
    win: window.Window,
  ): WindowRectEventWrap {
    const wrapped: WindowRectEventWrap = {
      windowId,
      reason,
      rect: copyRect(outerRect),
    };
    const snapshot = WindowManager.readWindowRectSnapshot(win);
    if (snapshot) {
      wrapped.drawable = snapshot.drawable;
      wrapped.csdInsets = snapshot.csdInsets;
      wrapped.realWindowId = snapshot.realWindowId;
    }
    return wrapped;
  }

  static readDrawableRect(win: window.Window): window.Rect | undefined {
    const snapshot = WindowManager.readWindowRectSnapshot(win);
    return snapshot?.drawable;
  }

  static readWindowRectSnapshot(win: window.Window): WindowRectSnapshot | undefined {
    try {
      const manager = WindowManager.instance;
      if (manager) {
        const geometry = manager.resolveWindowGeometry(win, false);
        if (
          geometry.outerRect.width > 0 &&
          geometry.outerRect.height > 0 &&
          geometry.osDrawableRect.width > 0 &&
          geometry.osDrawableRect.height > 0
        ) {
          // Pure read: delivery bookkeeping never lives here, so seeds, queries and
          // throttled (possibly coalesced) events cannot suppress later refreshes.
          return {
            rect: geometry.outerRect,
            drawable: geometry.clientRect,
            csdInsets: geometry.csdInsets,
            realWindowId: geometry.realWindowId > 0 ? geometry.realWindowId : undefined,
          };
        }
        return undefined;
      }
      const props = win.getWindowProperties();
      const outer = props.windowRect;
      const drawable = props.drawableRect;
      if (outer.width > 0 && outer.height > 0 && drawable.width > 0 && drawable.height > 0) {
        return {
          rect: copyRect(outer),
          drawable: copyRect(drawable),
          csdInsets: copyEdgeInsets(ZERO_EDGE_INSETS),
          realWindowId: typeof props.id === "number" && props.id > 0 ? props.id : undefined,
        };
      }
    } catch (e) {
      hilog.debug(
        DOMAIN,
        "WindowManager",
        "readWindowRectSnapshot: getWindowProperties unavailable: %{public}s",
        String(e),
      );
    }
    return undefined;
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
  removeWindow(windowId: number): void {
    this.removeCloseListener(windowId);
    hilog.info(DOMAIN, "WindowManager", `Removing window %{public}d from all maps`, windowId);
    // Phase 2 (design.md D3): detach this window's windowRectChange listener before
    // dropping the Window reference so the native side stops delivering rect changes
    // for a window that no longer exists (prevents post-destroy callbacks / leaks).
    const entry = this.windows.get(windowId);
    if (entry?.focusChangeHandler) {
      try {
        entry.window.off("windowEvent", entry.focusChangeHandler);
      } catch (error) {
        hilog.warn(
          DOMAIN,
          "WindowManager",
          "off windowEvent failed for %{public}d: %{public}s",
          windowId,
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
          windowId,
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
          windowId,
          String(error),
        );
      }
    }
    // Clear user interaction tracking if this window was the last interacted one
    if (this.lastUserInteractedWindowId === windowId) {
      this.lastUserInteractedWindowId = -1;
      hilog.info(DOMAIN, "WindowManager", "Cleared lastUserInteractedWindowId (removed window)");
    }
    // Shared per-window state (kinds/attachments/op-queues/pre-maximize/throttle).
    this.clearWindowState(windowId);
    this.windows.delete(windowId);
    // Clear per-window accelerator flags (clipboard / zoom-hotkey intercepts).
    // These are keyed by windowId and set in WebviewPlugin.create; without
    // clearing here they leak past window destruction. removeWindow is the
    // window-lifetime sink — not removeWebview (per-webview), which would
    // prematurely clear flags still in use by sibling webviews in the same window.
    clearClipboardEnabled(windowId);
    clearZoomHotkeysEnabled(windowId);
  }
}
