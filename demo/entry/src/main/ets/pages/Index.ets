import { deviceInfo } from "@kit.BasicServicesKit";
import window from "@ohos.window";
import { invokeNativeBackPressInterceptor } from "@ohos-rs/ability";
import { demoPreferencesRecordLaunch, demoPreferencesRememberTab } from "libdemo_native.so";
import {
  handleNavigationBackPress,
  NavigationBottomTabBarComponent,
} from "@ohos-rs/ability-plugin-navigation";
import { demoWindowStage } from "../entryability/EntryAbility";
import {
  BridgeDemoState,
  PlatformDemoState,
  ResourceDemoState,
  WebViewDemoState,
} from "../model/DemoState";
import { AppHeader } from "../components/AppHeader";
import { NativeSurfacePanel } from "../components/NativeSurfacePanel";
import { TabBar } from "../components/TabBar";
import { BridgeTab } from "../tabs/BridgeTab";
import { PlatformTab } from "../tabs/PlatformTab";
import { ResourceTab } from "../tabs/ResourceTab";
import { WebviewTab } from "../tabs/WebviewTab";

const MODULE_NAME = "demo_native";

@Entry
@Component
struct Index {
  @State @Watch("onCurrentDemoChanged") currentDemo: number = 0;
  @State bridgeState: BridgeDemoState = new BridgeDemoState();
  @State webviewState: WebViewDemoState = new WebViewDemoState();
  @State platformState: PlatformDemoState = new PlatformDemoState();
  @State resourceState: ResourceDemoState = new ResourceDemoState();
  @State safeTop: number = 32;
  @State safeBottom: number = 16;

  private mainWindow: window.Window | undefined = undefined;
  private avoidAreaHandler?: (options: window.AvoidAreaOptions) => void = undefined;

  aboutToAppear(): void {
    AppStorage.setOrCreate("demoShowDetails", true);
    AppStorage.setOrCreate("demoSearchQuery", "");
    AppStorage.setOrCreate("demoSortDescending", false);
    try {
      if (demoWindowStage !== null) {
        this.mainWindow = demoWindowStage.getMainWindowSync();
        this.applySystemAvoidArea(
          this.mainWindow.getWindowAvoidArea(window.AvoidAreaType.TYPE_SYSTEM),
        );
        this.avoidAreaHandler = (options: window.AvoidAreaOptions): void => {
          if (options.type === window.AvoidAreaType.TYPE_SYSTEM) {
            this.applySystemAvoidArea(options.area);
          }
        };
        this.mainWindow.on("avoidAreaChange", this.avoidAreaHandler);
      }
    } catch (error) {
      console.warn(`[demo] unable to read system avoid area: ${String(error)}`);
    }
    this.recordLaunch();
  }

  private async recordLaunch(): Promise<void> {
    try {
      const result = await demoPreferencesRecordLaunch();
      this.platformState.preferencesResult = `✓ ${result}`;
    } catch (error) {
      this.platformState.preferencesResult = `✗ ${error instanceof Error ? error.message : String(error)}`;
    }
  }

  private currentTabName(): string {
    if (this.currentDemo === 1) {
      return "webview";
    }
    if (this.currentDemo === 2) {
      return "platform";
    }
    if (this.currentDemo === 3) {
      return "resource";
    }
    return "bridge";
  }

  private async rememberTab(): Promise<void> {
    try {
      await demoPreferencesRememberTab(this.currentTabName());
    } catch (error) {
      console.warn(`[demo] unable to remember tab: ${String(error)}`);
    }
  }

  onCurrentDemoChanged(): void {
    this.rememberTab();
  }

  aboutToDisappear(): void {
    if (this.mainWindow !== undefined && this.avoidAreaHandler !== undefined) {
      try {
        this.mainWindow.off("avoidAreaChange", this.avoidAreaHandler);
      } catch (error) {
        console.warn(`[demo] unable to remove avoid-area listener: ${String(error)}`);
      }
    }
    this.mainWindow = undefined;
    this.avoidAreaHandler = undefined;
  }

  private applySystemAvoidArea(area: window.AvoidArea): void {
    this.safeTop = Math.max(this.getUIContext().px2vp(area.topRect.height), 24) + 8;
    this.safeBottom = Math.max(this.getUIContext().px2vp(area.bottomRect.height), 12) + 4;
  }

  onBackPress(): boolean {
    if (handleNavigationBackPress(this.getUIContext(), 0)) {
      return true;
    }
    const intercepted = invokeNativeBackPressInterceptor(MODULE_NAME);
    console.log(`native back press intercepted=${intercepted}`);
    return intercepted;
  }

  build() {
    Column() {
      Column({ space: 10 }) {
        AppHeader({ apiVersion: deviceInfo.sdkApiVersion })
        TabBar({ selected: $currentDemo })
        Column() {
          if (this.currentDemo === 0) {
            BridgeTab({ state: this.bridgeState });
          }
          if (this.currentDemo === 1) {
            WebviewTab({ state: this.webviewState });
          }
          if (this.currentDemo === 2) {
            PlatformTab({ state: this.platformState });
          }
          if (this.currentDemo === 3) {
            ResourceTab({ state: this.resourceState });
          }
        }
        .width("100%")
        .layoutWeight(1)
        NativeSurfacePanel({ state: this.webviewState, expanded: this.currentDemo === 1 })
      }
      .width("100%")
      .layoutWeight(1)
      .constraintSize({ maxWidth: 1100 })
      .padding({ left: 16, right: 16, top: this.safeTop, bottom: this.safeBottom })
      NavigationBottomTabBarComponent({ windowId: 0 })
    }
    .width("100%")
    .height("100%")
    .alignItems(HorizontalAlign.Center)
    .backgroundColor($r("app.color.page_bg"));
  }
}
