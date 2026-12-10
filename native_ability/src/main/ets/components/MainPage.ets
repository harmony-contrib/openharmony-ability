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
import { synthesizeDomKeyEvent, isWebFocused } from "../helper/key_synthesis";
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
  // Subsequent UIAbility instances receive their windowId via LocalStorage
  @LocalStorageProp("windowId") windowId: number = MAIN_WINDOW_ID;
  // Bridge session id (design.md D6/D12): the primary instance's own session,
  // or the shared session id for a joined spawned instance. Delivered through
  // the per-instance LocalStorage built in NativeAbility.loadWindowStageContent
  // — NOT AppStorage, which is a process-global single value a spawned
  // instance would overwrite mid-attachment. Passed down to
  // DefaultXComponent as a plain @Prop.
  @LocalStorageProp("bridgeSessionId") localBridgeSessionId: string = "";

  @StorageProp("loadMode") loadMode: "async" | "sync" = "async";

  // Bridge session published by NativeAbility once the native modules and both
  // Rust sinks are attached; key forwarding below is a no-op until then.
  @StorageProp("bridgeSessionId") bridgeSessionId: string = "";

  @State private nativeModule: Module | null = null;
  @State private resolvedModuleName: string = "";

  async aboutToAppear(): Promise<void> {
    hilog.info(DOMAIN, "MainPage", "=== MainPage aboutToAppear START ===");
    hilog.info(DOMAIN, "MainPage", "Initializing MAIN WINDOW");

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
            DefaultXComponent({
              moduleName: this.resolvedModuleName,
              windowId: this.windowId,
              bridgeSessionId: this.localBridgeSessionId,
            })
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
        // Menu key handling — clipboard / zoom shortcut blocking per window
        // flags, accelerator dispatch, ESC fullscreen recover — lives in the
        // menu plugin's MenuBarPort implementation (MenuBarSlot.ets seam).
        // Consumed events never reach the synthesizer below.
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
        // main window's webview (keySynthesisScripts, wid===0). Sub-UIAbility
        // instances (id>0) load this same MainPage but get no shim, so feeding
        // them the synthetic stream too would double key events (clean
        // synthetic + unsuppressed degenerate native). They keep the
        // pre-feature degradation, matching the ohos-platform-limitations spec.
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
    // The feed goes through the shared helper (single source of truth for the
    // screen-global coordinate extraction and guards). The module reference
    // passed here is this page's OWN `this.nativeModule` -- deliberately NOT
    // an AppStorage read: AppStorage is a process-global single value a spawned
    // instance would overwrite mid-attachment.
    .onMouse((event: MouseEvent) => {
      if (event.action === MouseAction.Move || event.action === MouseAction.Press) {
        feedCursorFromMouse(this.nativeModule, event);
      }
    });
  }
}
