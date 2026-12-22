import window from "@ohos.window";
import { demoWindowStage, SUB_WINDOW_NATIVE_MODULE } from "../entryability/EntryAbility";
import { SUB_WINDOW_NAME } from "../pages/SubWindowPage";
import {
  demoNativeWebview,
  demoRemoveNativeWebview,
  demoReleaseNativeWebview,
  createBottomDemoWebview,
  createComposedDemoWebview,
  createDemoWebview,
  evaluateDemoWebviewScript,
  demoWebviewSyncCookies,
  demoWebviewSyncUrl,
  setBackgroundColor,
  setVisible,
} from "libdemo_native.so";
import { DemoButton, DemoCard } from "../components/DemoCard";
import { SectionIntro } from "../components/SectionIntro";
import { DemoSearchBar } from "../components/DemoSearchBar";
import { orderCardIds, WebViewDemoState } from "../model/DemoState";

const DEMO_WEBVIEW_TAG = "demo_webview";
const COMPOSED_WEBVIEW_TAG = "demo_composed_webview";
const BOTTOM_WEBVIEW_TAG = "demo_bottom_webview";
const WEBVIEW_CARD_IDS: string[] = ["WEBVIEW-01", "WEBVIEW-02", "WEBVIEW-03", "WEBVIEW-04"];
@Component
export struct WebviewTab {
  @ObjectLink state: WebViewDemoState;
  @StorageLink("demoSortDescending") sortDescending: boolean = false;

  private async mountWebview(
    tag: string,
    createAction: () => Promise<void>,
    successMessage: string,
  ) {
    if (this.state.busyKey !== "") {
      return;
    }
    const replacingActive = this.state.mounted && this.state.activeTag === tag;
    this.state.busyKey = "webview-mount";
    this.state.lifecycleResult = "";
    if (replacingActive) {
      this.state.runtimeResult = "";
    }
    try {
      await createAction();
      if (this.state.activeTag !== tag) {
        this.state.runtimeResult = "";
      }
      this.state.activeTag = tag;
      this.state.visible = true;
      this.state.mounted = true;
      this.state.lifecycleResult = successMessage;
    } catch (error) {
      if (replacingActive) {
        // WebviewPlugin removes any prior entry with the same ID before creating the replacement.
        this.state.mounted = false;
        this.state.visible = true;
      }
      this.state.lifecycleResult = `✗ ${String(error)}`;
    } finally {
      this.state.busyKey = "";
    }
  }

  async handleCreateWebview() {
    await this.mountWebview(
      DEMO_WEBVIEW_TAG,
      () => createDemoWebview(),
      "✓ standard WebView mounted in demo_native's component root",
    );
  }

  async handleCreateComposedWebview() {
    await this.mountWebview(
      COMPOSED_WEBVIEW_TAG,
      () => createComposedDemoWebview(),
      "✓ WebView mounted under an ohos.node container tree",
    );
  }

  async handleCreateBottomWebview() {
    await this.mountWebview(
      BOTTOM_WEBVIEW_TAG,
      () => createBottomDemoWebview(),
      "✓ WebView pinned to the bottom 30% of the native surface",
    );
  }

  async handleOpenSubWindow() {
    if (this.state.busyKey !== "") {
      return;
    }
    this.state.busyKey = "sub-window";
    this.state.subWindowResult = "";
    let subWindow: window.Window | undefined = undefined;
    try {
      const stage = demoWindowStage;
      if (stage === null) {
        throw new Error("WindowStage is not ready");
      }
      subWindow = await stage.createSubWindow(SUB_WINDOW_NAME);
      const mainWindow = stage.getMainWindowSync();
      const mainRect = mainWindow.getWindowProperties().windowRect;
      const width = Math.min(760, Math.floor(mainRect.width * 0.7));
      const height = Math.min(Math.floor(mainRect.height * 0.88), Math.floor(width * 2.65));
      await subWindow.resize(width, height);
      await subWindow.moveWindowTo(
        mainRect.width - width - 16,
        Math.max(24, Math.floor((mainRect.height - height) / 2)),
      );
      await subWindow.setUIContent("pages/SubWindowPage");
      await subWindow.showWindow();
      this.state.subWindowResult = `✓ second window opened with its own '${SUB_WINDOW_NATIVE_MODULE}' root`;
    } catch (error) {
      if (subWindow !== undefined) {
        try {
          await subWindow.destroyWindow();
        } catch {
          // Best-effort cleanup if a partially configured sub-window failed before showWindow.
        }
      }
      this.state.subWindowResult = `✗ ${String(error)}`;
    } finally {
      this.state.busyKey = "";
    }
  }

  handleMountNativeWebview() {
    if (this.state.busyKey !== "") {
      return;
    }
    this.state.busyKey = "content-slot";
    this.state.nativeResult = "";
    try {
      this.state.nativeWebviewContent = demoNativeWebview();
      this.state.nativeResult = "✓ ContentSlot WebView mounted (API 20)";
    } catch (error) {
      this.state.nativeResult = `✗ ${String(error)}`;
    } finally {
      this.state.busyKey = "";
    }
  }

  async handleRemoveNativeWebview() {
    if (this.state.busyKey !== "") {
      return;
    }
    this.state.busyKey = "content-slot";
    this.state.nativeResult = "";
    try {
      await demoRemoveNativeWebview();
      this.state.nativeWebviewContent = undefined;
      demoReleaseNativeWebview();
      this.state.nativeResult = "✓ ContentSlot WebView removed and released";
    } catch (error) {
      this.state.nativeResult = `✗ ${String(error)}`;
    } finally {
      this.state.busyKey = "";
    }
  }

  async handleToggleWebviewVisible() {
    if (this.state.busyKey !== "") {
      return;
    }
    this.state.busyKey = "webview-runtime";
    this.state.runtimeResult = "";
    try {
      const nextVisible = !this.state.visible;
      await setVisible(nextVisible, this.state.activeTag);
      this.state.visible = nextVisible;
      this.state.runtimeResult = `✓ WebView visibility=${nextVisible} (${this.state.activeTag})`;
    } catch (error) {
      this.state.runtimeResult = `✗ ${String(error)}`;
    } finally {
      this.state.busyKey = "";
    }
  }

  async handleWebviewBackground() {
    if (this.state.busyKey !== "") {
      return;
    }
    this.state.busyKey = "webview-runtime";
    this.state.runtimeResult = "";
    try {
      await setBackgroundColor("#ffdddd", this.state.activeTag);
      this.state.runtimeResult = `✓ background set to #ffdddd (${this.state.activeTag})`;
    } catch (error) {
      this.state.runtimeResult = `✗ ${String(error)}`;
    } finally {
      this.state.busyKey = "";
    }
  }

  async handleWebviewScript() {
    if (this.state.busyKey !== "") {
      return;
    }
    this.state.busyKey = "webview-runtime";
    this.state.runtimeResult = "";
    try {
      const title = await evaluateDemoWebviewScript(this.state.activeTag);
      this.state.runtimeResult = `✓ document.title = ${title}`;
    } catch (error) {
      this.state.runtimeResult = `✗ ${String(error)}`;
    } finally {
      this.state.busyKey = "";
    }
  }

  handleSyncCookies() {
    if (this.state.busyKey !== "") {
      return;
    }
    this.state.busyKey = "webview-runtime";
    this.state.runtimeResult = "";
    try {
      const cookies = demoWebviewSyncCookies("https://example.com", false);
      this.state.runtimeResult = `✓ cached cookies: ${cookies}`;
    } catch (error) {
      this.state.runtimeResult = `✗ ${String(error)}`;
    } finally {
      this.state.busyKey = "";
    }
  }

  handleSyncUrl() {
    if (this.state.busyKey !== "") {
      return;
    }
    this.state.busyKey = "webview-runtime";
    this.state.runtimeResult = "";
    try {
      const url = demoWebviewSyncUrl(this.state.activeTag);
      this.state.runtimeResult = `✓ getUrl(): ${url}`;
    } catch (error) {
      this.state.runtimeResult = `✗ ${String(error)}`;
    } finally {
      this.state.busyKey = "";
    }
  }

  private orderedWebviewCardIds(): string[] {
    return orderCardIds(WEBVIEW_CARD_IDS, this.sortDescending);
  }

  build() {
    Scroll() {
      Column({ space: 14 }) {
        DemoSearchBar()
        SectionIntro({
          kicker: "ARKWEB",
          title: $r("app.string.demo_webview_title"),
          description: $r("app.string.demo_webview_desc"),
        })
        ForEach(
          this.orderedWebviewCardIds(),
          (checkId: string): void => {
            if (checkId === "WEBVIEW-01") {
              DemoCard({
                checkId: "WEBVIEW-01",
                reference: "Plugin: WebviewPlugin · Method: createDemoWebview · API: FrameNode",
                eyebrow: "WEBVIEW LIFECYCLE",
                title: $r("app.string.demo_w1_title"),
                description: $r("app.string.demo_w1_desc"),
                verify: $r("app.string.demo_w1_verify"),
                statusText: this.state.lifecycleResult,
                state: this.state.stateOf("webview-mount", this.state.lifecycleResult),
                buttons: [
                  new DemoButton($r("app.string.demo_w1_action_standard"), (): void => {
                    this.handleCreateWebview();
                  }),
                  new DemoButton($r("app.string.demo_w1_action_composed"), (): void => {
                    this.handleCreateComposedWebview();
                  }),
                  new DemoButton($r("app.string.demo_w1_action_bottom"), (): void => {
                    this.handleCreateBottomWebview();
                  }),
                ],
              });
            } else if (checkId === "WEBVIEW-02") {
              DemoCard({
                checkId: "WEBVIEW-02",
                reference:
                  "Plugins: WebviewPlugin / WebviewSyncPlugin · Methods: style, script, sync queries",
                eyebrow: "WEBVIEW RUNTIME",
                title: $r("app.string.demo_w2_title"),
                description: $r("app.string.demo_w2_desc"),
                verify: $r("app.string.demo_w2_verify"),
                statusText: this.state.runtimeResult,
                state: this.state.stateOf("webview-runtime", this.state.runtimeResult),
                disabled: !this.state.mounted,
                disabledHint: $r("app.string.demo_w2_disabled"),
                buttons: [
                  new DemoButton($r("app.string.demo_w2_action_background"), (): void => {
                    this.handleWebviewBackground();
                  }),
                  new DemoButton($r("app.string.demo_w2_action_js"), (): void => {
                    this.handleWebviewScript();
                  }),
                  new DemoButton($r("app.string.demo_w2_action_cookies"), (): void =>
                    this.handleSyncCookies(),
                  ),
                  new DemoButton($r("app.string.demo_w2_action_url"), (): void =>
                    this.handleSyncUrl(),
                  ),
                  new DemoButton(
                    this.state.visible
                      ? $r("app.string.demo_w2_action_hide")
                      : $r("app.string.demo_w2_action_show"),
                    (): void => {
                      this.handleToggleWebviewVisible();
                    },
                    false,
                    this.state.visible ? "webview-hide" : "webview-show",
                  ),
                ],
              });
            } else if (checkId === "WEBVIEW-03") {
              DemoCard({
                checkId: "WEBVIEW-03",
                reference:
                  "Plugins: WebviewPlugin + NodeSurfacePlugin · Method: ContentSlot mount/release · API 20",
                eyebrow: "NODE CONTENT SLOT · API 20",
                title: $r("app.string.demo_w3_title"),
                description: $r("app.string.demo_w3_desc"),
                verify: $r("app.string.demo_w3_verify"),
                statusText: this.state.nativeResult,
                state: this.state.stateOf("content-slot", this.state.nativeResult),
                buttons: [
                  new DemoButton(
                    this.state.nativeWebviewContent === undefined
                      ? $r("app.string.demo_w3_action_mount")
                      : $r("app.string.demo_w3_action_remove"),
                    (): void => {
                      if (this.state.nativeWebviewContent === undefined) {
                        this.handleMountNativeWebview();
                      } else {
                        this.handleRemoveNativeWebview();
                      }
                    },
                    false,
                    this.state.nativeWebviewContent === undefined
                      ? "content-slot-mount"
                      : "content-slot-remove",
                  ),
                ],
              });
            } else if (checkId === "WEBVIEW-04") {
              DemoCard({
                checkId: "WEBVIEW-04",
                reference:
                  "Module: demo_sub_native · Window: SubWindowPage · API: DefaultXComponent",
                eyebrow: "MULTI-WINDOW",
                title: $r("app.string.demo_w4_title"),
                description: $r("app.string.demo_w4_desc"),
                verify: $r("app.string.demo_w4_verify"),
                statusText: this.state.subWindowResult,
                state: this.state.stateOf("sub-window", this.state.subWindowResult),
                buttons: [
                  new DemoButton($r("app.string.demo_w4_action_open"), (): void => {
                    this.handleOpenSubWindow();
                  }),
                ],
              });
            }
            if (checkId === "WEBVIEW-03" && this.state.nativeWebviewContent !== undefined) {
              Column() {
                ContentSlot(this.state.nativeWebviewContent)
              }
              .width("100%")
              .height(180)
              .backgroundColor($r("app.color.card_bg"))
              .borderRadius(18)
              .clip(true)
              .border({ width: 1, color: $r("app.color.card_border") });
            }
          },
          (checkId: string): string => checkId,
        )
      }
      .width("100%")
      .constraintSize({ minHeight: "100%" })
      .padding({ bottom: 20 })
    }
    .scrollable(ScrollDirection.Vertical)
    .scrollBar(BarState.Off)
    .width("100%")
    .layoutWeight(1);
  }
}
