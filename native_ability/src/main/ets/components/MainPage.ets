import { DefaultXComponent } from "./DefaultXComponent";
import { window } from "@kit.ArkUI";
import { Module } from "../ability/type";
import { MenuBarSlotHost } from "./MenuBarSlot";
import { getNavigationPort, NavigationSlotHost } from "./NavigationSlot";
import { hilog } from "@kit.PerformanceAnalysisKit";
import { DOMAIN, MAIN_WINDOW_ID } from "../helper/constants";
import { feedCursorFromMouse } from "../helper/cursor_feed";
import { WindowManager } from "../window/WindowManager";
import { dispatchWindowKeyPreIme } from "../window/WindowKeyInterceptorRegistry";
import { NativeModuleLoader } from "../runtime/NativeModuleLoader";

export const RouteName = "NativeAbility";

@Entry({ routeName: RouteName, storage: LocalStorage.getShared() })
@Component
struct MainPage {
  @LocalStorageProp("moduleName") moduleNames: string | string[] = "";
  // Subsequent UIAbility instances receive their windowId via LocalStorage
  @LocalStorageProp("windowId") windowId: number = MAIN_WINDOW_ID;

  @LocalStorageProp("loadMode") loadMode: "async" | "sync" = "async";

  // Bridge session published by NativeAbility once the native modules and both
  // Rust sinks are attached; cursor forwarding below is a no-op until then.
  @LocalStorageProp("bridgeSessionId") bridgeSessionId: string = "";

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
    return NativeModuleLoader.invokeBackPressInterceptor(this.resolvedModuleName);
  }

  build() {
    Stack() {
      Column() {
        MenuBarSlotHost({ windowId: this.windowId })
        NavigationSlotHost({ windowId: this.windowId, slotPosition: "top" })
        Stack({ alignContent: Alignment.Center }) {
          if (this.resolvedModuleName !== "") {
            DefaultXComponent({
              moduleName: this.resolvedModuleName,
              windowId: this.windowId,
              sessionIdProp: this.bridgeSessionId,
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
        NavigationSlotHost({ windowId: this.windowId, slotPosition: "bottom" })
      }
      .width("100%")
      .height("100%")
      .backgroundColor(Color.Transparent)
      .onKeyPreIme((event: KeyEvent): boolean => {
        if (this.nativeModule === null) {
          return false;
        }
        try {
          const win = window.findWindow(this.getUIContext().getWindowName());
          return dispatchWindowKeyPreIme(win, event, this.windowId);
        } catch {
          return false;
        }
      })
    }
    .width("100%")
    .height("100%")
    .expandSafeArea([SafeAreaType.SYSTEM], [SafeAreaEdge.TOP, SafeAreaEdge.BOTTOM])
    .backgroundColor(Color.Transparent)
    .onTouch((event: TouchEvent) => {
      if (event.type === TouchType.Down) {
        try {
          let win: window.Window | undefined;
          try {
            win = window.findWindow(this.getUIContext().getWindowName());
          } catch {}
          WindowManager.getInstance().setUserInteractedWindow(this.windowId, win);
        } catch (e) {
          hilog.warn(DOMAIN, "MainPage", "onTouch: WindowManager not ready: %{public}s", String(e));
        }
      }
    })
    .onMouse((event: MouseEvent) => {
      if (event.action === MouseAction.Move || event.action === MouseAction.Press) {
        feedCursorFromMouse(this.bridgeSessionId, this.windowId, event);
      }
    });
  }
}
