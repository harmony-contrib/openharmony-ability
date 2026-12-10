import { NodeContent } from "@kit.ArkUI";
import window from "@ohos.window";
import { FrameNode, NodeController } from "@ohos.arkui.node";
import { UIContext } from "@ohos.arkui.UIContext";
import { hilog } from "@kit.PerformanceAnalysisKit";
import { BridgeSurfaceRegion, Module } from "../ability/type";
import { BridgeHostRegistry } from "../bridge/BridgeHost";
import { NativeModuleLoader } from "../runtime/NativeModuleLoader";
import { WindowManager } from "../window/WindowManager";

export const RouteName = "NativeAbility";

let nextRenderOwnerId: number = 1;

/**
 * Hook invoked once the primary webview controller has attached. WebviewPlugin.
 * handleControllerAttached calls `notifyPrimaryWebviewController` after the controller is
 * attached and verified, injecting it into PredefinedActionExecutor so that Tray
 * right-click predefined actions (Copy/Cut/Paste/SelectAll/Undo/Redo) can reach the
 * live webview controller instead of no-op'ing. The callback itself is registered by
 * MenuPlugin via `setPrimaryWebviewControllerCallback`, scoped to its window.
 */
let primaryWebviewControllerCallback: ((controller: ESObject) => void) | null = null;
const windowControllerCallbacks: Map<number, (controller: ESObject) => void> = new Map();

export function setPrimaryWebviewControllerCallback(
  cb: (controller: ESObject) => void,
  win?: window.Window,
): () => void {
  if (win) {
    const id = win.getWindowProperties().id;
    windowControllerCallbacks.set(id, cb);
    return (): void => {
      if (windowControllerCallbacks.get(id) === cb) windowControllerCallbacks.delete(id);
    };
  }
  primaryWebviewControllerCallback = cb;
  return (): void => {
    if (primaryWebviewControllerCallback === cb) primaryWebviewControllerCallback = null;
  };
}
export function clearPrimaryWebviewControllerCallback(): void {
  primaryWebviewControllerCallback = null;
}

/**
 * Invoker for `primaryWebviewControllerCallback`. Called by WebviewPlugin.
 * handleControllerAttached to forward the freshly-attached webview controller to
 * the menu window's PredefinedActionExecutor. Kept as a same-module wrapper rather than
 * exporting the `let` directly: cross-module live-binding of a `let` is unreliable,
 * whereas an exported function closes over the module-local binding stably.
 */
export function notifyPrimaryWebviewController(controller: ESObject, win?: window.Window): void {
  if (win) {
    const id = win.getWindowProperties().id;
    const callback = windowControllerCallbacks.get(id);
    windowControllerCallbacks.delete(id);
    callback?.(controller);
  }
  if (primaryWebviewControllerCallback) {
    primaryWebviewControllerCallback(controller);
    // one-shot: clear after injecting so only the first-attached webview (=main)
    // controller is captured. Without this, every sub-window attach overwrites
    // executor.controller, so Tray Copy/Cut run getSelection() on the wrong window.
    // Mirrors origin/ohdev ArkHelper.ets:411 (lost during bridge refactor).
    clearPrimaryWebviewControllerCallback();
  }
}

interface ComponentAttachment {
  sessionId: string;
  moduleName: string;
  renderOwner: string;
  nativeModule: Module;
  nativeSubWindow: boolean;
  componentWindow: window.Window;
}

/**
 * Mounts only the Rust XComponent render surface and module root. The generic bridge transport
 * already belongs to the NativeAbility/module session, so ability-only capabilities do not wait
 * for this component. A capability that needs ArkUI content (for example WebView) owns a plugin
 * and mounts its own FrameNode into the root this component provides.
 *
 * Every instance must use its own native module. One Ability may host multiple instances (in the
 * same window or different windows) by declaring and assigning a distinct module to each one.
 */
@Component
export struct DefaultXComponent {
  // Main window mode: moduleName is non-empty
  @Prop moduleName: string = "";
  // Sub-window mode: windowId is non-zero
  @Prop windowId: number = 0;

  private rootSlot = new NodeContent();
  private nodeController = new BridgeRootNodeController();
  private underlayNodeController = new BridgeRootNodeController();
  // Bridge session id, passed down from MainPage's per-instance LocalStorage
  // (design.md D6). Was @StorageProp — a process-global AppStorage single value
  // that a spawned instance would overwrite before the primary's component
  // finished attaching. @Prop keeps it per-instance; the primary passes its own
  // session, a joined instance passes the shared session id (D12).
  @Prop bridgeSessionId: string = "";
  @StorageProp("loadMode") loadMode: "async" | "sync" = "async";
  @State private blurRadius: number = 0;
  private surfaceHitExclusions: BridgeSurfaceRegion[] = [];
  private surfaceWidth: number = 0;
  private surfaceHeight: number = 0;
  private appearanceGeneration: number = 0;
  private attachment?: ComponentAttachment;
  private releasePromise?: Promise<void>;
  private releaseSurfaceBlur?: () => void;
  private releaseSurfaceHitExclusions?: () => void;
  private hasNativeResponseRegions: boolean = false;

  async aboutToAppear(): Promise<void> {
    const generation = ++this.appearanceGeneration;
    if (this.releasePromise !== undefined) {
      await this.releasePromise;
    }
    if (generation !== this.appearanceGeneration) {
      return;
    }
    const moduleName = this.moduleName.trim();
    hilog.info(
      0xa01999,
      "DefaultXComponent",
      'aboutToAppear: moduleName="%{public}s" windowId=%{public}d',
      moduleName,
      this.windowId,
    );

    // Sub-window mode: no moduleName, but windowId > 0.
    // Create root FrameNodes for webviews to mount into, register with WindowManager.
    // No bridge host / NativeModule needed — the webview plugin handles rendering.
    if (!moduleName && this.windowId > 0) {
      const root = this.nodeController.makeNode(this.getUIContext());
      const underlayRoot = this.underlayNodeController.makeNode(this.getUIContext());
      WindowManager.getInstance().registerUnderlayComponentRoot(this.windowId, underlayRoot);
      WindowManager.getInstance().registerComponentRoot(this.windowId, root);
      hilog.info(
        0xa01999,
        "DefaultXComponent",
        "sub-window mode: root registered for windowId=%{public}d",
        this.windowId,
      );
      return;
    }

    // Spawned UIAbility-instance window (design.md OQ3 multi-root): moduleName
    // is set (same process modules) AND windowId > 0 (pre-allocated by tao).
    // The window's webview content mounts through the same WindowManager
    // multi-root path as sub-windows - register the component root and
    // UIContext keyed by this window id so WebviewSurface.create can build its
    // BuilderNode against them. No native render happens here: the spawned
    // tauri window's content is its webview (WebviewSurface mounts the ArkWeb
    // component into this root), and the native render tree plus render-owner
    // claim stay with the primary instance. the main tree's renderWindow entry
    // (render_for_window → app.rs sub_surfaces, keyed by window id rather than
    // the single render-owner claim) remains exported via type.ets and the
    // Rust side for standalone consumers, but has no ArkTS caller in this
    // tree — the float page's webview mount superseded it.
    if (moduleName && this.windowId > 0) {
      // Populate the page's ContentSlot before yielding when the module is ready.
      // First-time loading and pending teardown still need to finish first.
      const nativeModule =
        NativeModuleLoader.getLoaded(moduleName) ??
        (await NativeModuleLoader.load(moduleName, this.loadMode));
      if (generation !== this.appearanceGeneration) {
        return;
      }
      if (!nativeModule.renderWindow) {
        throw new Error(`Native module '${moduleName}' does not support sub-window rendering`);
      }
      const sessionId = this.resolveBridgeSessionId();
      const renderOwner = `${sessionId}:${moduleName}:${nextRenderOwnerId++}`;
      const componentWindow = window.findWindow(this.getUIContext().getWindowName());
      const nativeWindowId = componentWindow.getWindowProperties().id;
      nativeModule.renderWindow(this.rootSlot, renderOwner, this.windowId, nativeWindowId);
      if (generation !== this.appearanceGeneration) {
        nativeModule.disposeRender(renderOwner);
        return;
      }
      const root = this.nodeController.makeNode(this.getUIContext());
      const underlayRoot = this.underlayNodeController.makeNode(this.getUIContext());
      const wm = WindowManager.getInstance();
      wm.registerUnderlayComponentRoot(this.windowId, underlayRoot);
      wm.registerComponentRoot(this.windowId, root);
      // Mirror the main path's per-window registrations: WebviewSurface.create
      // resolves the UIContext through WindowManager.getUIContext(windowId), so
      // without this a spawned instance's webview falls back to the primary
      // plugin's UIContext. aboutToDisappear's removeControllerAndUIContext
      // already unregisters this pair. The transparent flag (delivered through
      // "openharmony.ability.transparent" and stored by
      // registerUIAbilityStage) is likewise applied here because this path
      // returns before the main path's applyTransparentBackground call.
      wm.registerUIContext(this.windowId, this.getUIContext());
      wm.applyTransparentBackground(this.windowId);
      this.releaseSurfaceHitExclusions?.();
      this.releaseSurfaceHitExclusions = wm.registerSurfaceHitExclusionCallback(
        this.windowId,
        (regions: BridgeSurfaceRegion[]): void => {
          if (generation === this.appearanceGeneration) {
            this.surfaceHitExclusions = regions.slice();
            this.syncNativeSurfaceResponseRegions();
          }
        },
      );
      this.attachment = {
        sessionId,
        moduleName,
        renderOwner,
        nativeModule,
        nativeSubWindow: true,
        componentWindow,
      };
      this.syncNativeSurfaceResponseRegions();
      this.attachSurfaceBlur(generation);
      return;
    }

    if (!moduleName) {
      throw new Error("DefaultXComponent.moduleName is required");
    }

    const nativeModule =
      NativeModuleLoader.getLoaded(moduleName) ??
      (await NativeModuleLoader.load(moduleName, this.loadMode));
    if (generation !== this.appearanceGeneration) {
      return;
    }

    // Apply transparent background + container color for main windows that were
    // created with transparent=true. This was dead code after the pluginize refactor
    // (the old aboutToAppear called it, but the new one didn't). Without this,
    // backdrop blur on transparent windows has no visible effect because
    // the container remains opaque.
    hilog.debug(
      0xa01999,
      "DefaultXComponent",
      "aboutToAppear: calling applyTransparentBackground(windowId=%{public}d)",
      this.windowId,
    );
    WindowManager.getInstance().applyTransparentBackground(this.windowId);

    const sessionId = this.resolveBridgeSessionId();
    if (!sessionId) {
      throw new Error(
        "DefaultXComponent cannot render before NativeAbility finishes creating its bridge session",
      );
    }
    // NativeAbility owns the module/session sinks from ability-create onward. The component only
    // supplies the render surface and UI root; ability-only plugins never depend on appearance.
    const renderOwner = `${sessionId}:${moduleName}:${nextRenderOwnerId++}`;
    const componentWindow = window.findWindow(this.getUIContext().getWindowName());
    const nativeWindowId = componentWindow.getWindowProperties().id;
    nativeModule.render(this.rootSlot, renderOwner, nativeWindowId);

    if (generation !== this.appearanceGeneration) {
      nativeModule.disposeRender(renderOwner);
      return;
    }

    const attachment: ComponentAttachment = {
      sessionId,
      moduleName,
      renderOwner,
      nativeModule,
      nativeSubWindow: false,
      componentWindow,
    };
    this.attachment = attachment;
    try {
      // Create this module's root eagerly (NodeContainer asks the controller lazily) so it exists
      // before `ui-context-ready`. Keep it inside the render transaction: FrameNode construction
      // failure must release the native RootNode/render owner as well.
      const root = this.nodeController.makeNode(this.getUIContext());
      const underlayRoot = this.underlayNodeController.makeNode(this.getUIContext());
      await BridgeHostRegistry.attachComponent(
        sessionId,
        moduleName,
        renderOwner,
        this.getUIContext(),
        root,
        underlayRoot,
        (regions: BridgeSurfaceRegion[]): void => {
          if (generation === this.appearanceGeneration) {
            this.surfaceHitExclusions = regions.slice();
            this.syncNativeSurfaceResponseRegions();
          }
        },
      );
      if (generation !== this.appearanceGeneration) {
        await this.releasePromise;
        return;
      }
      this.syncNativeSurfaceResponseRegions();
      this.attachSurfaceBlur(generation);
    } catch (error) {
      if (generation !== this.appearanceGeneration) {
        await this.releasePromise;
        return;
      }
      const release = this.releaseAttachment(attachment);
      this.releasePromise = release;
      await release;
      throw new Error(String(error));
    }
  }

  aboutToDisappear(): void {
    this.appearanceGeneration += 1;
    this.releaseSurfaceBlur?.();
    this.releaseSurfaceBlur = undefined;
    this.releaseSurfaceHitExclusions?.();
    this.releaseSurfaceHitExclusions = undefined;
    this.surfaceHitExclusions = [];
    this.hasNativeResponseRegions = false;
    // Sub-window mode cleanup: unregister the component roots. The FrameNodes
    // and (when present) the native render owner are released by
    // releaseAttachment below — never return early here, or the underlay root
    // and the spawned-instance render owner would leak.
    if (!this.moduleName.trim() && this.windowId > 0) {
      WindowManager.getInstance().unregisterComponentRoot(this.windowId);
      WindowManager.getInstance().unregisterUnderlayComponentRoot(this.windowId);
    } else if (this.moduleName.trim() && this.windowId > 0) {
      // Spawned UIAbility-instance mode cleanup (OQ3 multi-root): mirror the
      // registration pair. removeControllerAndUIContext drops the componentRoot
      // and UIContext entries (plus the webview-controller caches keyed by this
      // id); releaseAttachment (nativeSubWindow=true) then disposes the render
      // owner, re-unregisters the roots (idempotent) and disposes BOTH
      // FrameNode roots.
      WindowManager.getInstance().removeControllerAndUIContext(this.windowId);
    }
    this.releasePromise = this.releaseAttachment(this.attachment);
  }

  /**
   * The per-instance @Prop (design.md D6) wins; when a caller does not thread
   * it (pre-D6 consumers, FloatPage's spawned-window path) fall back to the
   * process-wide AppStorage value NativeAbility publishes only after the
   * session is fully initialized. Never invents a value: an unknown session
   * stays "" and the render paths report it.
   */
  private resolveBridgeSessionId(): string {
    if (this.bridgeSessionId) {
      return this.bridgeSessionId;
    }
    return AppStorage.get<string>("bridgeSessionId") ?? "";
  }

  private releaseAttachment(expected?: ComponentAttachment): Promise<void> {
    if (expected !== undefined && this.attachment !== expected) {
      return this.releasePromise ?? Promise.resolve();
    }
    this.releaseSurfaceBlur?.();
    this.releaseSurfaceBlur = undefined;
    this.releaseSurfaceHitExclusions?.();
    this.releaseSurfaceHitExclusions = undefined;
    this.surfaceHitExclusions = [];
    this.hasNativeResponseRegions = false;
    const attachment = expected ?? this.attachment;
    this.attachment = undefined;
    if (attachment === undefined) {
      this.nodeController.disposeRoot();
      this.underlayNodeController.disposeRoot();
      return Promise.resolve();
    }
    // RootNode owns the ContentSlot handle and must be dropped synchronously while this component
    // still owns a live NodeContent. Host/plugin cleanup may continue asynchronously afterwards.
    attachment.nativeModule.disposeRender(attachment.renderOwner);
    if (attachment.nativeSubWindow) {
      WindowManager.getInstance().unregisterComponentRoot(this.windowId);
      WindowManager.getInstance().unregisterUnderlayComponentRoot(this.windowId);
      this.nodeController.disposeRoot();
      this.underlayNodeController.disposeRoot();
      return Promise.resolve();
    }
    return BridgeHostRegistry.detachComponent(
      attachment.sessionId,
      attachment.moduleName,
      attachment.renderOwner,
    )
      .catch(() => {})
      .finally(() => {
        this.nodeController.disposeRoot();
        this.underlayNodeController.disposeRoot();
      });
  }

  private attachSurfaceBlur(generation: number): void {
    if (generation !== this.appearanceGeneration) {
      return;
    }
    const manager = WindowManager.getInstance();
    this.blurRadius = manager.getPendingBlur(this.windowId);
    this.releaseSurfaceBlur?.();
    this.releaseSurfaceBlur = manager.registerSurfaceBlurCallback(
      this.windowId,
      (radius: number): void => {
        if (generation === this.appearanceGeneration) {
          this.blurRadius = radius;
        }
      },
    );
  }

  private dispatchTouch(event: TouchEvent): void {
    const attachment = this.attachment;
    if (attachment === undefined) {
      return;
    }
    try {
      BridgeHostRegistry.dispatchComponentTouch(attachment.sessionId, attachment.moduleName, {
        windowId: this.windowId,
        window: attachment.componentWindow,
        touch: event,
      });
    } catch (error) {
      hilog.error(0xa01999, "DefaultXComponent", "Input hook failed: %{public}s", String(error));
    }
  }

  private syncNativeSurfaceResponseRegions(): void {
    const attachment = this.attachment;
    if (
      attachment === undefined ||
      attachment.nativeModule.setSurfaceResponseRegions === undefined
    ) {
      return;
    }
    if (this.surfaceHitExclusions.length === 0) {
      if (this.hasNativeResponseRegions) {
        attachment.nativeModule.setSurfaceResponseRegions(this.windowId, 0, 0, []);
        this.hasNativeResponseRegions = false;
      }
      return;
    }
    if (this.surfaceWidth <= 0 || this.surfaceHeight <= 0) {
      return;
    }
    const regions = computeSubtractedSurfaceRegions(
      this.surfaceWidth,
      this.surfaceHeight,
      this.surfaceHitExclusions,
    );
    attachment.nativeModule.setSurfaceResponseRegions(
      this.windowId,
      this.surfaceWidth,
      this.surfaceHeight,
      regions,
    );
    this.hasNativeResponseRegions = true;
  }

  build() {
    Stack() {
      // Blur the pixels behind this window before the transparent GPUI surface is composed.
      Row()
        .width("100%")
        .height("100%")
        .hitTestBehavior(HitTestMode.None)
        .backgroundColor(Color.Transparent)
        .backdropBlur(this.blurRadius)
      // Underlay plugin content (for example embedded WebViews rendered behind native UI
      // with transparent hole-punching). Empty and hit-test-transparent unless a plugin
      // explicitly mounts an underlay child.
      NodeContainer(this.underlayNodeController)
        .width("100%")
        .height("100%")
        .hitTestBehavior(HitTestMode.None)
        .backgroundColor(Color.Transparent)
      ContentSlot(this.rootSlot)
      Row() {
        Column() {
          NodeContainer(this.nodeController)
            .height("100%")
            .width("100%")
            .hitTestBehavior(HitTestMode.None)
        }
        .width("100%")
        .hitTestBehavior(HitTestMode.None)
        .backgroundColor(Color.Transparent)
      }
      .height("100%")
      .hitTestBehavior(HitTestMode.None)
      .backgroundColor(Color.Transparent)
    }
    .backgroundColor(Color.Transparent)
    .onAreaChange((_oldArea: Area, newArea: Area) => {
      const w = typeof newArea.width === "number" ? newArea.width : 0;
      const h = typeof newArea.height === "number" ? newArea.height : 0;
      if (w !== this.surfaceWidth || h !== this.surfaceHeight) {
        this.surfaceWidth = w;
        this.surfaceHeight = h;
        this.syncNativeSurfaceResponseRegions();
      }
    })
    .onTouch((event: TouchEvent) => this.dispatchTouch(event));
  }
}

function computeSubtractedSurfaceRegions(
  width: number,
  height: number,
  exclusions: BridgeSurfaceRegion[],
): BridgeSurfaceRegion[] {
  let regions: BridgeSurfaceRegion[] = [{ x: 0, y: 0, width, height }];
  for (const raw of exclusions) {
    if (
      !Number.isFinite(raw.x) ||
      !Number.isFinite(raw.y) ||
      !Number.isFinite(raw.width) ||
      !Number.isFinite(raw.height) ||
      raw.width <= 0 ||
      raw.height <= 0
    ) {
      continue;
    }
    const next: BridgeSurfaceRegion[] = [];
    for (const r of regions) {
      const ix = Math.max(r.x, raw.x);
      const iy = Math.max(r.y, raw.y);
      const ix2 = Math.min(r.x + r.width, raw.x + raw.width);
      const iy2 = Math.min(r.y + r.height, raw.y + raw.height);
      const iw = ix2 - ix;
      const ih = iy2 - iy;
      if (iw <= 0 || ih <= 0) {
        next.push(r);
        continue;
      }
      // Top strip
      if (iy > r.y) {
        next.push({ x: r.x, y: r.y, width: r.width, height: iy - r.y });
      }
      // Bottom strip
      if (iy2 < r.y + r.height) {
        next.push({ x: r.x, y: iy2, width: r.width, height: r.y + r.height - iy2 });
      }
      // Left strip
      if (ix > r.x) {
        next.push({ x: r.x, y: iy, width: ix - r.x, height: ih });
      }
      // Right strip
      if (ix2 < r.x + r.width) {
        next.push({ x: ix2, y: iy, width: r.x + r.width - ix2, height: ih });
      }
    }
    regions = next;
    if (regions.length === 0) {
      break;
    }
    if (regions.length > 256) {
      break;
    }
  }
  return regions;
}

/**
 * Owns this native module's single component root FrameNode. Plugins never touch this controller directly; they
 * receive the root through `BridgePluginContext.getRootFrameNode()`.
 */
class BridgeRootNodeController extends NodeController {
  private root: FrameNode | null = null;

  makeNode(uiContext: UIContext): FrameNode {
    if (this.root === null) {
      this.root = new FrameNode(uiContext);
      // An empty custom FrameNode otherwise measures to zero even when its
      // NodeContainer fills the surface. Keep the plugin root in that same box.
      this.root.commonAttribute.width("100%").height("100%");
    }
    return this.root;
  }

  disposeRoot(): void {
    const root = this.root;
    this.root = null;
    try {
      root?.dispose();
    } catch {}
  }
}
