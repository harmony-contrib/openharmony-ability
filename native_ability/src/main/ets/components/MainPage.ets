import { DefaultXComponent } from "./DefaultXComponent";
import { window } from "@kit.ArkUI";
import { Module } from "../ability/type";
import { getMenuBarPort, MenuBarSlotHost } from "./MenuBarSlot";
import {
  getNavigationPort,
  NavigationBottomSlotHost,
  NavigationTopSlotHost,
} from "./NavigationSlot";
import { hilog } from "@kit.PerformanceAnalysisKit";
import { DOMAIN, MAIN_WINDOW_ID } from "../helper/constants";
import {
  synthesizeDomKeyEvent,
  isWebFocused,
  resetKeySynthesisState,
} from "../helper/key_synthesis";
import { WebviewKeyPolicy } from "../helper/webview_key_policy";
import { feedCursorFromMouse } from "../helper/cursor_feed";
import { WindowManager } from "../window/WindowManager";
import { NativeModuleLoader } from "../runtime/NativeModuleLoader";
import { invokeNativeBackPressInterceptor } from "../runtime/BackPress";
import { BridgeHostRegistry } from "../bridge/BridgeHost";

export const RouteName = "NativeAbility";

@Entry({ routeName: RouteName, storage: LocalStorage.getShared() })
@Component
struct MainPage {
  @StorageProp("moduleName") moduleNames: string | string[] = "";
  // windowId is written by WindowManager.initializeSubWindow for secondary
  // windows (FloatPage). MainPage only hosts the primary window (shared
  // storage, default MAIN_WINDOW_ID).
  @LocalStorageProp("windowId") windowId: number = MAIN_WINDOW_ID;

  @StorageProp("loadMode") loadMode: "async" | "sync" = "async";

  // Bridge session published by NativeAbility once the native modules and both
  // Rust sinks are attached; key forwarding below is a no-op until then.
  @StorageProp("bridgeSessionId") bridgeSessionId: string = "";

  @State private nativeModule: Module | null = null;
  @State private resolvedModuleName: string = "";
  // Per-window WebView keyboard policy (with_clipboard / with_zoom_hotkeys).
  private webviewKeyPolicy: WebviewKeyPolicy = new WebviewKeyPolicy();
  private windowClass: window.Window | null = null;

  /**
   * Key-up events for keys held when this window loses focus are delivered to
   * the newly focused window, so the Ctrl bit in webviewKeyPolicy and the
   * modifier/held-key state in the DOM synthesizer would otherwise stay
   * stuck: plain zoom/clipboard keys get swallowed, and later synthetic
   * events carry a stale ctrlKey that makes the page zoom polyfill act on a
   * plain `=`. Reset both on WINDOW_INACTIVE.
   *
   * WINDOW_ACTIVE re-applies the same reset as a harmless fallback: leaving
   * the app and returning delivers the presses outside the app (no key-up
   * reaches us), and an outage in the WINDOW_INACTIVE delivery — for example
   * the window not being registered yet during startup — would otherwise
   * leave the state stuck for good. Keys pressed after the reset send fresh
   * key-down events and are tracked normally; a modifier still physically
   * held across the focus change stays untracked until it is pressed again —
   * the accepted tradeoff for eliminating the stuck-Ctrl bug (no key-up is
   * delivered, and key_synthesis deliberately does not poll
   * getModifierKeyState).
   *
   * The synthesis state is module-global and fed only by the main window
   * (onKeyPreIme gates both the Rust forward and synthesizeDomKeyEvent on
   * MAIN_WINDOW_ID), so the reset is gated the same way. The gate relies on
   * the runtime layout: secondary UIAbility windows are routed by
   * NativeWindowAbility → WindowManager.attachAbilityWindow/
   * initializeSubWindow to FloatPage (the generated WindowAbility.ets is only
   * a registration shell), so no second MainPage exists that could feed or
   * clear the shared state. A host that instantiates another NativeAbility
   * directly (loadContentByName → MainPage) would get the default windowId 0
   * and share this gate; revisit with the multi-UIAbility design.
   */
  private onWindowEvent = (event: window.WindowEventType): void => {
    if (
      event === window.WindowEventType.WINDOW_INACTIVE ||
      event === window.WindowEventType.WINDOW_ACTIVE
    ) {
      this.webviewKeyPolicy.resetModifiers();
      if (this.windowId === MAIN_WINDOW_ID) {
        resetKeySynthesisState();
      }
    }
  };

  async aboutToAppear(): Promise<void> {
    hilog.info(DOMAIN, "MainPage", "=== MainPage aboutToAppear START ===");
    hilog.info(DOMAIN, "MainPage", "Initializing MAIN WINDOW");

    // Attach before loading the native module so a focus change during
    // startup still resets any held-modifier state.
    try {
      const winName = this.getUIContext().getWindowName();
      if (!winName) {
        hilog.warn(
          DOMAIN,
          "MainPage",
          "window name is empty; WINDOW_INACTIVE will not be observed, held-key state may stick",
        );
      } else {
        // SDK contract: findWindow returns a Window or throws BusinessError
        // 1300002 (window not created/destroyed); it never returns null.
        // Bind to a local const so registering does not rely on control-flow
        // narrowing of the nullable field (ArkTS strict-null mode rejects the
        // field read).
        const win = window.findWindow(winName);
        this.windowClass = win;
        win.on("windowEvent", this.onWindowEvent);
      }
    } catch (e) {
      hilog.warn(DOMAIN, "MainPage", "windowEvent registration failed: %{public}s", String(e));
    }

    const moduleName = NativeModuleLoader.resolveModuleNames(this.moduleNames)[0] ?? "";
    if (!moduleName) {
      hilog.error(DOMAIN, "MainPage", "moduleName is empty, cannot initialize main window");
      throw new Error("MainPage.moduleName is required for main window");
    }

    hilog.info(DOMAIN, "MainPage", "Resolved moduleName: %{public}s", moduleName);
    this.resolvedModuleName = moduleName;

    hilog.info(DOMAIN, "MainPage", "Loading native module: %{public}s", moduleName);
    this.nativeModule = await NativeModuleLoader.load(moduleName, this.loadMode);
    hilog.info(DOMAIN, "MainPage", "Native module loaded successfully");
  }

  aboutToDisappear(): void {
    try {
      this.windowClass?.off("windowEvent", this.onWindowEvent);
    } catch (e) {
      hilog.warn(DOMAIN, "MainPage", "windowEvent detach failed: %{public}s", String(e));
    }
    this.windowClass = null;
  }

  onBackPress(): boolean {
    try {
      const navPort = getNavigationPort(window.findWindow(this.getUIContext().getWindowName()));
      if (navPort?.onBackPress?.(this.windowId) === true) {
        return true;
      }
    } catch {}
    return invokeNativeBackPressInterceptor(this.resolvedModuleName);
  }

  build() {
    Stack() {
      Column() {
        // Menubar composition slot (menu plugin; MenuBarSlot.ets seam). The
        // host reads the slot live and mounts nothing until the plugin
        // registers it — menu plugins install after page construction
        // (ui-context requirement), so a construction-time snapshot would
        // never see the registration.
        MenuBarSlotHost({ windowId: this.windowId })
        // Mobile top navigation bar slot (navigation plugin; NavigationSlot.ets seam).
        // Renders nothing when the navigation plugin is not installed or no bar is active.
        NavigationTopSlotHost({ windowId: this.windowId })
        Stack({ alignContent: Alignment.Center }) {
          if (this.resolvedModuleName !== "") {
            DefaultXComponent({ moduleName: this.resolvedModuleName, windowId: this.windowId })
              .width("100%")
              .height("100%");
          } else {
            Text("Loading Main Window...")
              .fontSize($r("sys.float.Body_L"))
              .fontColor($r("sys.color.font_secondary"));
          }
        }
        .layoutWeight(1)
        .width("100%")
        // Mobile bottom tab bar slot (navigation plugin; NavigationSlot.ets seam).
        // Renders nothing when the navigation plugin is not installed or no tabs are active.
        NavigationBottomSlotHost({ windowId: this.windowId })
      }
      .width("100%")
      .height("100%")
      .backgroundColor(Color.Transparent)
      .onKeyPreIme((event: KeyEvent) => {
        // acceptingLifecycle-style guard: main's queue skeleton gates its lifecycle
        // fan-out on NativeAbility.acceptingLifecycle, which is private to the Ability
        // and unreachable from this page. The equivalent readiness signal here is the
        // loaded native module — never consume or forward key events before it exists,
        // so startup/teardown input falls through to the system untouched.
        if (this.nativeModule === null) {
          return false;
        }
        // with_clipboard(false) / with_zoom_hotkeys(false) are WebView settings
        // independent of menus: consume the shortcuts here so the main window
        // keeps the documented blocking even when no MenuBarPort is bound.
        // See webview_key_policy.ets.
        this.webviewKeyPolicy.trackModifiers(event);
        if (this.webviewKeyPolicy.shouldBlock(event, this.windowId)) {
          return true;
        }
        // Menu key handling — accelerator dispatch, ESC fullscreen recover,
        // and a second, idempotent pass of the clipboard / zoom flag policy —
        // lives in the menu plugin's MenuBarPort implementation
        // (MenuBarSlot.ets seam). The page policy above runs first; consumed
        // events never reach the port or the synthesizer below.
        const menuPort = getMenuBarPort(window.findWindow(this.getUIContext().getWindowName()));
        if (menuPort !== null && menuPort.onKeyPreIme(event, this.windowId)) {
          return true;
        }
        // ohos-webview-key-synthesis: forward unconsumed pre-IME key events to
        // the DOM synthesizer (synthetic KeyboardEvents with key/code/repeat
        // dispatched into the webview; ArkWeb's degenerate native key events
        // are suppressed by the injected shim). Interceptor branches above
        // return early, so consumed accelerators never reach the page.
        //
        // Main window only: the suppression shim is injected solely into the
        // main window's webview (keySynthesisScripts, wid===0). Secondary
        // UIAbility windows render FloatPage (WindowManager.initializeSubWindow)
        // and have no DOM synthesis path, so the shared synthesizer is fed
        // only here. Same runtime-layout assumption as the onWindowEvent comment
        // above (a second directly-instantiated NativeAbility would get the
        // default windowId 0).
        if (this.windowId === MAIN_WINDOW_ID) {
          // Rust-side key forward (issue Eulogizethesun/tauri#109). The NDK
          // XComponent key callback never sees web keys even though the native
          // render node is focusable (render/xcomponent.rs sets
          // set_focusable/set_default_focus/set_focus_on_touch): the `Web`
          // component mounted above it in the NodeContainer takes focus on
          // load, and ArkUI bubbles its keys up through this parent MainPage
          // instead of delivering them to the sibling ContentSlot(XComponent),
          // so tao's WindowEvent::KeyboardInput stayed dead. onKeyPreIme sees
          // every key the web sees — hand them to Rust over the lifecycle
          // keyboardEventCallback channel (BridgeHostRegistry), which runs the
          // same Event::Input dispatch the NDK path would have used. Gated on
          // Web focus: focused ⇒ NDK structurally silent ⇒ no double dispatch;
          // unfocused (menu bar / GL-style apps) ⇒ gate closed ⇒ NDK path
          // stays exclusive (and webview-less apps are unchanged, per the
          // key-synthesis spec). Same fall-through position as the DOM
          // synthesis — keys consumed by the interceptors above are NOT
          // forwarded (the shell already acted on them).
          // Precise KeyType mapping: the NDK action domain is DOWN=0/UP=1
          // (plus an UNKNOWN=-1 sentinel that is never a KeyType value), so
          // only Down/Up are forwarded; any other KeyType value a future
          // ArkUI adds (e.g. Cancel) has no NDK counterpart and must not be
          // reported as a synthesized Up.
          if (
            isWebFocused(MAIN_WINDOW_ID) &&
            this.bridgeSessionId !== "" &&
            (event.type === KeyType.Down || event.type === KeyType.Up)
          ) {
            try {
              BridgeHostRegistry.dispatchKeyEvent(this.bridgeSessionId, this.resolvedModuleName, {
                keyCode: event.keyCode,
                action: event.type === KeyType.Down ? 0 : 1,
                deviceId: event.deviceId,
              });
            } catch (e) {
              // Forwarding is best-effort; a bridge failure must not skip the
              // DOM synthesis below or interrupt onKeyPreIme.
              hilog.warn(DOMAIN, "MainPage", "key event forward failed: %{public}s", String(e));
            }
          }
          synthesizeDomKeyEvent(event, this.windowId);
        }
        return false;
      })
    }
    .width("100%")
    .height("100%")
    // Extend content into system safe areas (status bar + navigation bar).
    // Without this, setWindowLayoutFullScreen(true) + white window background
    // causes a white bar at the bottom where the navigation bar area is not
    // covered by any component (ArkUI default safeArea avoidance).
    .expandSafeArea([SafeAreaType.SYSTEM], [SafeAreaEdge.TOP, SafeAreaEdge.BOTTOM])
    .backgroundColor(Color.Transparent)
    // Track user touch for tray menu window targeting (D8: migrated from DefaultXComponent).
    // ArkUI onTouch bubbles from child to parent, covering MenuBarComponent + webview + all children.
    // Note: Web component may internally consume some touch events (scroll/zoom).
    // If webview touch tracking is unreliable, add onTouch to DefaultXComponent as fallback.
    .onTouch((event: TouchEvent) => {
      if (event.type === TouchType.Down) {
        try {
          WindowManager.getInstance().setUserInteractedWindow(this.windowId);
        } catch (e) {
          hilog.warn(DOMAIN, "MainPage", "onTouch: WindowManager not ready: %{public}s", String(e));
        }
      }
    })
    // Track mouse cursor position for cursor_position() API.
    // NDK DispatchMouseEvent doesn't fire when cursor is over WebView,
    // so we use ArkTS onMouse which bubbles from all children.
    .onMouse((event: MouseEvent) => {
      if (event.action === MouseAction.Move || event.action === MouseAction.Press) {
        feedCursorFromMouse(this.bridgeSessionId, this.windowId, event);
      }
    });
  }
}
