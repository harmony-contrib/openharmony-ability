import { DemoButton, DemoCard as FullDemoCard } from "../components/DemoCard";
import { DemoGridItem as DemoCard } from "../components/DemoGridItem";
import { SectionIntro } from "../components/SectionIntro";
import { DemoSearchBar } from "../components/DemoSearchBar";
import { BridgeDemoState, DemoCheckState, orderCardIds } from "../model/DemoState";
import {
  demoPluginLogin,
  demoPluginBytes,
  demoPluginProfile,
  demoPluginSyncContext,
  demoPluginSyncFromWorker,
  demoFaultInjectionCheck,
  demoPluginString,
  toggleBackPressIntercept,
} from "libdemo_native.so";

const BRIDGE_CARD_IDS: string[] = [
  "BRIDGE-01",
  "BRIDGE-02",
  "BRIDGE-03",
  "BRIDGE-04",
  "BRIDGE-05",
  "BRIDGE-06",
  "BRIDGE-07",
];
@Component
export struct BridgeTab {
  @ObjectLink state: BridgeDemoState;
  @StorageLink("demoSortDescending") sortDescending: boolean = false;

  private isCardDisabled(key: string): boolean {
    if (this.state.suiteRunning) {
      return this.state.busyKey !== key;
    }
    return this.state.busyKey !== "" && this.state.busyKey !== key;
  }

  private async runPluginLogin() {
    this.state.busyKey = "login";
    this.state.loginResult = "";
    try {
      this.state.loginResult = `✓ ${await demoPluginLogin()}`;
    } catch (error) {
      this.state.loginResult = `✗ ${String(error)}`;
    } finally {
      this.state.busyKey = "";
    }
  }

  async handlePluginLogin() {
    if (this.state.suiteRunning || this.state.busyKey !== "") {
      return;
    }
    await this.runPluginLogin();
  }

  private runSyncPluginContext() {
    this.state.busyKey = "sync-main";
    this.state.mainThreadResult = "";
    try {
      this.state.mainThreadResult = `✓ ${demoPluginSyncContext()}`;
    } catch (error) {
      this.state.mainThreadResult = `✗ ${String(error)}`;
    } finally {
      this.state.busyKey = "";
    }
  }

  handleSyncPluginContext() {
    if (this.state.suiteRunning || this.state.busyKey !== "") {
      return;
    }
    this.runSyncPluginContext();
  }

  private async runSyncPluginFromWorker() {
    this.state.busyKey = "sync-worker";
    this.state.syncFromWorkerResult = "";
    try {
      this.state.syncFromWorkerResult = `✓ ${await demoPluginSyncFromWorker()}`;
    } catch (error) {
      this.state.syncFromWorkerResult = `✗ ${String(error)}`;
    } finally {
      this.state.busyKey = "";
    }
  }

  async handleSyncPluginFromWorker() {
    if (this.state.suiteRunning || this.state.busyKey !== "") {
      return;
    }
    await this.runSyncPluginFromWorker();
  }

  private async runFaultInjectionCheck() {
    this.state.busyKey = "fault";
    this.state.faultInjectionResult = "";
    try {
      const report = await demoFaultInjectionCheck();
      this.state.faultInjectionResult = `✓ ${report}`;
    } catch (error) {
      this.state.faultInjectionResult = `✗ ${String(error)}`;
    } finally {
      this.state.busyKey = "";
    }
  }

  async handleFaultInjectionCheck() {
    if (this.state.suiteRunning || this.state.busyKey !== "") {
      return;
    }
    await this.runFaultInjectionCheck();
  }

  private async runRawPayloadDemo() {
    this.state.busyKey = "raw";
    this.state.rawPayloadResult = "";
    try {
      const text = await demoPluginString();
      const bytes = await demoPluginBytes();
      this.state.rawPayloadResult = `✓ ${text}; bytes=${bytes.join(",")}`;
    } catch (error) {
      this.state.rawPayloadResult = `✗ ${String(error)}`;
    } finally {
      this.state.busyKey = "";
    }
  }

  async handleRawPayloadDemo() {
    if (this.state.suiteRunning || this.state.busyKey !== "") {
      return;
    }
    await this.runRawPayloadDemo();
  }

  private async runProfileDemo() {
    this.state.busyKey = "profile";
    this.state.profileResult = "";
    try {
      const profile = await demoPluginProfile();
      this.state.profileResult = `✓ ${profile.userId}: visits=${profile.visitCount}`;
    } catch (error) {
      this.state.profileResult = `✗ ${String(error)}`;
    } finally {
      this.state.busyKey = "";
    }
  }

  async handleProfileDemo() {
    if (this.state.suiteRunning || this.state.busyKey !== "") {
      return;
    }
    await this.runProfileDemo();
  }

  handleToggleBackIntercept() {
    if (this.state.suiteRunning || this.state.busyKey !== "") {
      return;
    }
    this.state.interceptEnabled = toggleBackPressIntercept();
    this.state.interceptResult = this.state.interceptEnabled
      ? "✓ intercept is ON"
      : "✓ intercept is OFF";
  }

  async handleRunSuite() {
    if (this.state.suiteRunning || this.state.busyKey !== "") {
      return;
    }
    this.state.suiteRunning = true;
    this.state.suiteResult = "";
    try {
      await this.runPluginLogin();
      this.runSyncPluginContext();
      await this.runSyncPluginFromWorker();
      await this.runRawPayloadDemo();
      await this.runProfileDemo();
      await this.runFaultInjectionCheck();
      const results = [
        this.state.loginResult,
        this.state.mainThreadResult,
        this.state.syncFromWorkerResult,
        this.state.rawPayloadResult,
        this.state.profileResult,
        this.state.faultInjectionResult,
      ];
      const passed = results.filter((result: string): boolean => result.startsWith("✓")).length;
      this.state.suiteResult =
        passed === results.length
          ? `✓ ${passed}/${results.length} safe checks passed`
          : `✗ ${passed}/${results.length} safe checks passed`;
    } catch (error) {
      this.state.suiteResult = `✗ suite aborted: ${String(error)}`;
    } finally {
      this.state.suiteRunning = false;
    }
  }

  handleClearResults() {
    if (this.state.suiteRunning || this.state.busyKey !== "") {
      return;
    }
    this.state.clearResults();
  }

  private orderedBridgeCardIds(): string[] {
    return orderCardIds(BRIDGE_CARD_IDS, this.sortDescending);
  }

  build() {
    Scroll() {
      Column({ space: 14 }) {
        DemoSearchBar()
        SectionIntro({
          kicker: "CORE RUNTIME",
          title: $r("app.string.demo_bridge_title"),
          description: $r("app.string.demo_bridge_desc"),
        })
        FullDemoCard({
          checkId: "BRIDGE-08",
          reference: "Method: safe suite · Sequence: BRIDGE-01..06 · Reset: local UI only",
          eyebrow: "SAFE SMOKE SUITE",
          title: $r("app.string.demo_suite_title"),
          description: $r("app.string.demo_suite_desc"),
          verify: $r("app.string.demo_suite_verify"),
          statusText: this.state.suiteResult,
          state: this.state.suiteRunning
            ? DemoCheckState.Running
            : this.state.stateOf("bridge-suite", this.state.suiteResult),
          disabled: !this.state.suiteRunning && this.state.busyKey !== "",
          disabledHint: $r("app.string.demo_suite_busy_hint"),
          buttons: [
            new DemoButton($r("app.string.demo_suite_action_run"), (): void => {
              this.handleRunSuite();
            }),
            new DemoButton($r("app.string.demo_suite_action_clear"), (): void =>
              this.handleClearResults(),
            ),
          ],
        })
        GridRow({ columns: { sm: 1, md: 2, lg: 2 }, gutter: { x: 14, y: 14 } }) {
          ForEach(
            this.orderedBridgeCardIds(),
            (checkId: string): void => {
              if (checkId === "BRIDGE-01") {
                DemoCard({
                  checkId: "BRIDGE-01",
                  reference:
                    "Plugin: DemoLoginPlugin · Method: demo.login authorize · Transport: worker → TSFN → Promise",
                  eyebrow: "ASYNC PLUGIN",
                  title: $r("app.string.demo_b1_title"),
                  description: $r("app.string.demo_b1_desc"),
                  verify: $r("app.string.demo_b1_verify"),
                  statusText: this.state.loginResult,
                  state: this.state.stateOf("login", this.state.loginResult),
                  disabled: this.isCardDisabled("login"),
                  buttons: [
                    new DemoButton($r("app.string.demo_b1_action"), (): void => {
                      this.handlePluginLogin();
                    }),
                  ],
                });
              } else if (checkId === "BRIDGE-02") {
                DemoCard({
                  checkId: "BRIDGE-02",
                  reference:
                    "Plugin: DemoMainThreadPlugin · Method: inspect · API: with_main_thread_bridge(...).call_sync",
                  eyebrow: "MAIN-THREAD SYNC",
                  title: $r("app.string.demo_b2_title"),
                  description: $r("app.string.demo_b2_desc"),
                  verify: $r("app.string.demo_b2_verify"),
                  statusText: this.state.mainThreadResult,
                  state: this.state.stateOf("sync-main", this.state.mainThreadResult),
                  disabled: this.isCardDisabled("sync-main"),
                  buttons: [
                    new DemoButton($r("app.string.demo_b2_action"), (): void =>
                      this.handleSyncPluginContext(),
                    ),
                  ],
                });
              } else if (checkId === "BRIDGE-03") {
                DemoCard({
                  checkId: "BRIDGE-03",
                  reference:
                    "Plugin: DemoMainThreadPlugin · Path: worker → TSFN → main thread → worker",
                  eyebrow: "WORKER → TSFN → MAIN THREAD",
                  title: $r("app.string.demo_b3_title"),
                  description: $r("app.string.demo_b3_desc"),
                  verify: $r("app.string.demo_b3_verify"),
                  statusText: this.state.syncFromWorkerResult,
                  state: this.state.stateOf("sync-worker", this.state.syncFromWorkerResult),
                  disabled: this.isCardDisabled("sync-worker"),
                  buttons: [
                    new DemoButton($r("app.string.demo_b3_action"), (): void => {
                      this.handleSyncPluginFromWorker();
                    }),
                  ],
                });
              } else if (checkId === "BRIDGE-04") {
                DemoCard({
                  checkId: "BRIDGE-04",
                  reference:
                    "Plugin: DemoTypedPlugin · Method: echo/reverse · Types: std.string + std.bytes",
                  eyebrow: "TYPED N-API · SCALARS + BYTES",
                  title: $r("app.string.demo_b4_title"),
                  description: $r("app.string.demo_b4_desc"),
                  verify: $r("app.string.demo_b4_verify"),
                  statusText: this.state.rawPayloadResult,
                  state: this.state.stateOf("raw", this.state.rawPayloadResult),
                  disabled: this.isCardDisabled("raw"),
                  buttons: [
                    new DemoButton($r("app.string.demo_b4_action"), (): void => {
                      this.handleRawPayloadDemo();
                    }),
                  ],
                });
              } else if (checkId === "BRIDGE-05") {
                DemoCard({
                  checkId: "BRIDGE-05",
                  reference:
                    "Plugin: DemoTypedPlugin · Method: profile · Type: demo.Profile (#[napi(object)])",
                  eyebrow: "TYPED N-API · NAMED OBJECT",
                  title: $r("app.string.demo_b5_title"),
                  description: $r("app.string.demo_b5_desc"),
                  verify: $r("app.string.demo_b5_verify"),
                  statusText: this.state.profileResult,
                  state: this.state.stateOf("profile", this.state.profileResult),
                  disabled: this.isCardDisabled("profile"),
                  buttons: [
                    new DemoButton($r("app.string.demo_b5_action"), (): void => {
                      this.handleProfileDemo();
                    }),
                  ],
                });
              } else if (checkId === "BRIDGE-06") {
                DemoCard({
                  checkId: "BRIDGE-06",
                  reference:
                    "Plugin: FaultInjectionPlugin · Method: registerDispatchHook · Scope: async + sync dispatch",
                  eyebrow: "FAULT INJECTION",
                  title: $r("app.string.demo_b6_title"),
                  description: $r("app.string.demo_b6_desc"),
                  verify: $r("app.string.demo_b6_verify"),
                  statusText: this.state.faultInjectionResult,
                  state: this.state.stateOf("fault", this.state.faultInjectionResult),
                  disabled: this.isCardDisabled("fault"),
                  buttons: [
                    new DemoButton($r("app.string.demo_b6_action"), (): void => {
                      this.handleFaultInjectionCheck();
                    }),
                  ],
                });
              } else if (checkId === "BRIDGE-07") {
                DemoCard({
                  checkId: "BRIDGE-07",
                  reference: "Method: toggleBackPressIntercept · Capability: ArkUI onBackPress()",
                  eyebrow: "BACK PRESS",
                  title: $r("app.string.demo_b7_title"),
                  description: $r("app.string.demo_b7_desc"),
                  verify: $r("app.string.demo_b7_verify"),
                  statusText: this.state.interceptResult,
                  state: this.state.stateOf("back-press", this.state.interceptResult),
                  disabled: this.isCardDisabled("back-press"),
                  buttons: [
                    new DemoButton(
                      this.state.interceptEnabled
                        ? $r("app.string.demo_b7_action_on")
                        : $r("app.string.demo_b7_action_off"),
                      (): void => this.handleToggleBackIntercept(),
                      false,
                      this.state.interceptEnabled ? "intercept-on" : "intercept-off",
                    ),
                  ],
                });
              }
            },
            (checkId: string): string => checkId,
          )
        }.width("100%")
      }
      .width("100%")
      .constraintSize({ minHeight: "100%" })
      .padding({ bottom: 20 })
    }
    .scrollable(ScrollDirection.Vertical)
    .scrollBar(BarState.Off)
    .width("100%")
    .height("100%");
  }
}
