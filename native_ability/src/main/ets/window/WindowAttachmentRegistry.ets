import { UIContext, window } from "@kit.ArkUI";
import { FrameNode } from "@ohos.arkui.node";
import { hilog } from "@kit.PerformanceAnalysisKit";
import { BridgeSurfaceRegion } from "../ability/type";
import { DOMAIN } from "../helper/constants";

interface PendingComponentRootWaiter {
  resolve: (root: FrameNode) => void;
  reject: (reason: Error) => void;
}

/**
 * Per-window attachment registry, extracted from WindowManager (issue #87 major-5).
 * Owns everything that attaches to a window AFTER creation and must be dropped when
 * the window goes away:
 * - UIContexts / component root FrameNodes
 * - vibrancy state (persistent blur radius + runtime refresh callbacks)
 * - deferred componentRoot waiters/callbacks
 */
export class WindowAttachmentRegistry {
  private uiContexts: Map<number, UIContext> = new Map();
  private componentRoots: Map<number, FrameNode> = new Map();
  private underlayComponentRoots: Map<number, FrameNode> = new Map();
  private surfaceHitExclusions: Map<number, Map<string, BridgeSurfaceRegion[]>> = new Map();
  private surfaceHitExclusionCallbacks: Map<number, Set<(regions: BridgeSurfaceRegion[]) => void>> =
    new Map();
  private windowBlurRadii: Map<number, number> = new Map();
  private blurRefreshCallbacks: Map<number, (radius: number) => void> = new Map();
  private surfaceBlurCallbacks: Map<number, Set<(radius: number) => void>> = new Map();
  private windowSurfaceBlurRadii: WeakMap<window.Window, number> = new WeakMap();
  private windowSurfaceBlurCallbacks: WeakMap<window.Window, Set<(radius: number) => void>> =
    new WeakMap();
  private componentRootWaiters: Map<number, PendingComponentRootWaiter[]> = new Map();
  private windowCleanupCallbacks: Map<number, Set<() => void>> = new Map();
  private static pendingComponentRootCallbacks: Map<number, Array<() => void>> = new Map();

  static onComponentRootRegistered(windowId: number, callback: () => void): void {
    const list = WindowAttachmentRegistry.pendingComponentRootCallbacks.get(windowId) ?? [];
    list.push(callback);
    WindowAttachmentRegistry.pendingComponentRootCallbacks.set(windowId, list);
  }

  // ─── UIContext / component root ───

  // Register UIContext (main window calls in aboutToAppear, sub-window calls after loadContent)
  registerUIContext(windowId: number, ctx: UIContext): void {
    hilog.info(DOMAIN, "WindowManager", `UIContext registered for window: %{public}d`, windowId);
    this.uiContexts.set(windowId, ctx);
  }

  // Get UIContext for the specified window
  getUIContext(windowId: number): UIContext | undefined {
    return this.uiContexts.get(windowId);
  }

  // Register component root for a sub-window (called by DefaultXComponent sub-window mode)
  registerComponentRoot(windowId: number, root: FrameNode): void {
    const wid = Number(windowId);
    hilog.info(DOMAIN, "WindowManager", `Component root registered for window: %{public}d`, wid);
    this.componentRoots.set(wid, root);
    const waiters = this.componentRootWaiters.get(wid);
    if (waiters !== undefined) {
      this.componentRootWaiters.delete(wid);
      for (const waiter of waiters) {
        waiter.resolve(root);
      }
    }
    this.flushPendingComponentRootCallbacks(wid);
  }

  /**
   * Resolves immediately when the component root for `windowId` is already mounted; otherwise
   * waits until `registerComponentRoot(windowId, root)` runs, rejecting if cancelled or if
   * `clearWindow(windowId)` destroys the window first.
   */
  waitForComponentRoot(
    windowId: number,
    onCancel?: (cb: () => void) => (() => void) | void,
  ): Promise<FrameNode> {
    const wid = Number(windowId);
    const existing = this.componentRoots.get(wid);
    if (existing !== undefined) {
      return Promise.resolve(existing);
    }
    return new Promise<FrameNode>((resolve, reject) => {
      let settled = false;
      let unsubscribe: () => void = (): void => {};
      const waiter: PendingComponentRootWaiter = {
        resolve: (root: FrameNode): void => {
          if (settled) return;
          settled = true;
          unsubscribe();
          resolve(root);
        },
        reject: (reason: Error): void => {
          if (settled) return;
          settled = true;
          unsubscribe();
          reject(reason);
        },
      };
      let list = this.componentRootWaiters.get(wid);
      if (!list) {
        list = [];
        this.componentRootWaiters.set(wid, list);
      }
      list.push(waiter);
      if (onCancel !== undefined) {
        const unsub = onCancel((): void => {
          if (settled) return;
          this.removeComponentRootWaiter(wid, waiter);
          waiter.reject(new Error(`Waiting for component root of window ${wid} was cancelled`));
        });
        if (typeof unsub === "function") {
          unsubscribe = unsub;
        }
      }
    });
  }

  private removeComponentRootWaiter(wid: number, waiter: PendingComponentRootWaiter): void {
    const list = this.componentRootWaiters.get(wid);
    if (!list) return;
    const index = list.indexOf(waiter);
    if (index >= 0) {
      list.splice(index, 1);
    }
    if (list.length === 0) {
      this.componentRootWaiters.delete(wid);
    }
  }

  unregisterComponentRoot(windowId: number): void {
    this.componentRoots.delete(windowId);
  }

  // Get component root for a sub-window (called by WebviewSurface.create)
  getComponentRoot(windowId: number): FrameNode | undefined {
    const root = this.componentRoots.get(windowId);
    hilog.info(
      DOMAIN,
      "WindowManager",
      "getComponentRoot windowId=%{public}d found=%{public}s",
      windowId,
      root !== undefined ? "true" : "false",
    );
    return root;
  }

  registerUnderlayComponentRoot(windowId: number, root: FrameNode): void {
    this.underlayComponentRoots.set(Number(windowId), root);
  }

  unregisterUnderlayComponentRoot(windowId: number): void {
    this.underlayComponentRoots.delete(Number(windowId));
  }

  getUnderlayComponentRoot(windowId: number): FrameNode | undefined {
    return this.underlayComponentRoots.get(Number(windowId));
  }

  registerSurfaceHitExclusionCallback(
    windowId: number,
    cb: (regions: BridgeSurfaceRegion[]) => void,
  ): () => void {
    const wid = Number(windowId);
    let callbacks = this.surfaceHitExclusionCallbacks.get(wid);
    if (!callbacks) {
      callbacks = new Set();
      this.surfaceHitExclusionCallbacks.set(wid, callbacks);
    }
    const owned = callbacks;
    owned.add(cb);
    cb(this.collectSurfaceHitExclusions(wid));
    return (): void => {
      owned.delete(cb);
      if (owned.size === 0 && this.surfaceHitExclusionCallbacks.get(wid) === owned) {
        this.surfaceHitExclusionCallbacks.delete(wid);
      }
    };
  }

  setSurfaceHitExclusions(windowId: number, key: string, regions: BridgeSurfaceRegion[]): void {
    const wid = Number(windowId);
    let map = this.surfaceHitExclusions.get(wid);
    if (regions.length === 0) {
      if (!map || !map.has(key)) {
        return;
      }
      map.delete(key);
      if (map.size === 0) {
        this.surfaceHitExclusions.delete(wid);
      }
    } else {
      if (!map) {
        map = new Map();
        this.surfaceHitExclusions.set(wid, map);
      }
      map.set(key, regions.slice());
    }
    this.fireSurfaceHitExclusions(wid);
  }

  clearSurfaceHitExclusions(windowId: number, key: string): void {
    this.setSurfaceHitExclusions(windowId, key, []);
  }

  private collectSurfaceHitExclusions(wid: number): BridgeSurfaceRegion[] {
    const map = this.surfaceHitExclusions.get(wid);
    if (!map || map.size === 0) {
      return [];
    }
    const combined: BridgeSurfaceRegion[] = [];
    for (const list of map.values()) {
      for (const r of list) {
        combined.push(r);
      }
    }
    return combined;
  }

  private fireSurfaceHitExclusions(wid: number): void {
    const callbacks = this.surfaceHitExclusionCallbacks.get(wid);
    if (!callbacks) {
      return;
    }
    const regions = this.collectSurfaceHitExclusions(wid);
    for (const cb of Array.from(callbacks)) {
      if (!callbacks.has(cb)) {
        continue;
      }
      try {
        cb(regions);
      } catch (error) {
        hilog.warn(
          DOMAIN,
          "WindowManager",
          "Surface hit-exclusion callback failed: %{public}s",
          String(error),
        );
      }
    }
  }

  private flushPendingComponentRootCallbacks(windowId: number): void {
    const callbacks = WindowAttachmentRegistry.pendingComponentRootCallbacks.get(windowId);
    if (callbacks === undefined || callbacks.length === 0) {
      return;
    }
    WindowAttachmentRegistry.pendingComponentRootCallbacks.delete(windowId);
    hilog.info(
      DOMAIN,
      "WindowManager",
      "Flushing %{public}d pending componentRoot callbacks for window %{public}d",
      callbacks.length,
      windowId,
    );
    for (const cb of callbacks) {
      cb();
    }
  }

  // ─── Vibrancy (blur) ───

  // Persist the blur radius for a window; read by WebviewPlugin's BuildWebview at
  // webview creation time. Returns 0 if no blur was set.
  setBlurRadius(windowId: number, radius: number): void {
    this.windowBlurRadii.set(Number(windowId), radius);
  }

  getBlurRadius(windowId: number): number {
    return this.windowBlurRadii.get(Number(windowId)) ?? 0;
  }

  /** Register a runtime blur refresh callback for a window (WebviewPlugin path). Called
   *  by WebviewSurface when a webview is created so later set-blur commands reach it. */
  registerBlurRefreshCallback(windowId: number, cb: (radius: number) => void): void {
    this.blurRefreshCallbacks.set(Number(windowId), cb);
  }

  unregisterBlurRefreshCallback(windowId: number): void {
    this.blurRefreshCallbacks.delete(Number(windowId));
  }

  registerSurfaceBlurCallback(windowId: number, cb: (radius: number) => void): () => void {
    const wid = Number(windowId);
    let callbacks = this.surfaceBlurCallbacks.get(wid);
    if (!callbacks) {
      callbacks = new Set();
      this.surfaceBlurCallbacks.set(wid, callbacks);
    }
    const ownedCallbacks = callbacks;
    ownedCallbacks.add(cb);
    return (): void => {
      ownedCallbacks.delete(cb);
      if (ownedCallbacks.size === 0 && this.surfaceBlurCallbacks.get(wid) === ownedCallbacks) {
        this.surfaceBlurCallbacks.delete(wid);
      }
    };
  }

  fireSurfaceBlurRefresh(windowId: number, radius: number): void {
    const callbacks = this.surfaceBlurCallbacks.get(Number(windowId));
    if (!callbacks) {
      return;
    }
    for (const callback of Array.from(callbacks)) {
      if (!callbacks.has(callback)) {
        continue;
      }
      try {
        callback(radius);
      } catch (error) {
        hilog.warn(
          DOMAIN,
          "WindowManager",
          "Surface blur callback failed: %{public}s",
          String(error),
        );
      }
    }
  }

  // Fire the registered refresh callback so a live webview's backdropBlur updates.
  fireBlurRefresh(windowId: number, radius: number): void {
    const refreshCb = this.blurRefreshCallbacks.get(Number(windowId));
    if (refreshCb) {
      hilog.info(
        DOMAIN,
        "WindowManager",
        "applyWindowBlur: blurRefreshCb FOUND, invoking id=%{public}d",
        windowId,
      );
      try {
        refreshCb(radius);
      } catch (e) {
        hilog.warn(
          DOMAIN,
          "WindowManager",
          "applyWindowBlur refresh callback failed: %{public}s",
          String(e),
        );
      }
    } else {
      hilog.warn(
        DOMAIN,
        "WindowManager",
        "applyWindowBlur: NO blurRefreshCb registered id=%{public}d (webview not created yet, or path mismatch)",
        windowId,
      );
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
      return this.windowSurfaceBlurRadii.get(hostWindow) ?? 0;
    }
    return this.getBlurRadius(windowId);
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

  applyWindowBlurForWindow(
    win: window.Window,
    hintWindowId: number,
    radius: number,
    matchesWindow: boolean,
  ): void {
    const id = Number(hintWindowId);
    this.windowSurfaceBlurRadii.set(win, radius);
    this.fireWindowSurfaceBlurCallbacks(win, radius);
    if (id >= 0 && matchesWindow) {
      this.setBlurRadius(id, radius);
      this.fireBlurRefresh(id, radius);
      this.fireSurfaceBlurRefresh(id, radius);
    }
  }

  clearWindowSurfaceBlur(win: window.Window): void {
    this.windowSurfaceBlurRadii.delete(win);
    this.windowSurfaceBlurCallbacks.delete(win);
  }

  // ─── Cleanup ───

  // Clean up controller and UIContext only (used by DefaultXComponent aboutToDisappear).
  // Does NOT clear blur state (persists for the window's lifetime) or pending
  // componentRoot callbacks (the window itself still exists).
  removeControllerAndUIContext(windowId: number): void {
    const wid = Number(windowId);
    this.uiContexts.delete(wid);
    this.componentRoots.delete(wid);
    this.underlayComponentRoots.delete(wid);
  }

  registerWindowCleanupCallback(windowId: number, cb: () => void): () => void {
    const wid = Number(windowId);
    let callbacks = this.windowCleanupCallbacks.get(wid);
    if (!callbacks) {
      callbacks = new Set();
      this.windowCleanupCallbacks.set(wid, callbacks);
    }
    const owned = callbacks;
    owned.add(cb);
    return (): void => {
      owned.delete(cb);
      if (owned.size === 0 && this.windowCleanupCallbacks.get(wid) === owned) {
        this.windowCleanupCallbacks.delete(wid);
      }
    };
  }

  // Drop ALL per-window attachment state. Called from WindowManager.clearWindowState
  // (single source of truth for both unregisterUIAbilityStage and removeWindow).
  clearWindow(windowId: number): void {
    const wid = Number(windowId);
    const cleanupCallbacks = this.windowCleanupCallbacks.get(wid);
    if (cleanupCallbacks !== undefined) {
      this.windowCleanupCallbacks.delete(wid);
      for (const cb of Array.from(cleanupCallbacks)) {
        try {
          cb();
        } catch (error) {
          hilog.warn(
            DOMAIN,
            "WindowManager",
            "Window cleanup callback failed for %{public}d: %{public}s",
            wid,
            String(error),
          );
        }
      }
    }
    this.uiContexts.delete(wid);
    this.componentRoots.delete(wid);
    this.underlayComponentRoots.delete(wid);
    this.surfaceHitExclusions.delete(wid);
    this.surfaceHitExclusionCallbacks.delete(wid);
    this.windowBlurRadii.delete(wid);
    this.blurRefreshCallbacks.delete(wid);
    this.surfaceBlurCallbacks.delete(wid);
    WindowAttachmentRegistry.pendingComponentRootCallbacks.delete(wid);
    const waiters = this.componentRootWaiters.get(wid);
    if (waiters !== undefined) {
      this.componentRootWaiters.delete(wid);
      const reason = new Error(`Window ${wid} was destroyed before its component root mounted`);
      for (const waiter of waiters) {
        waiter.reject(reason);
      }
    }
  }

  get blurRefreshCallbackCount(): number {
    return this.blurRefreshCallbacks.size;
  }
}
