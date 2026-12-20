import { demoResourceManagerReady, demoResourceRawDirCount } from "libdemo_native.so";
import { DemoButton, DemoCard } from "../components/DemoCard";
import { SectionIntro } from "../components/SectionIntro";
import { DemoSearchBar } from "../components/DemoSearchBar";
import { ResourceDemoState } from "../model/DemoState";
@Component
export struct ResourceTab {
  @ObjectLink state: ResourceDemoState;

  handleResourceManagerReady() {
    this.state.busyKey = "resource";
    this.state.resourceResult = "";
    try {
      this.state.resourceResult = demoResourceManagerReady()
        ? "✓ installed: wrapper pushed resourceManager on ability-create"
        : "✗ NOT installed yet (plugin missing or push failed)";
    } catch (error) {
      this.state.resourceResult = `✗ ${String(error)}`;
    } finally {
      this.state.busyKey = "";
    }
  }

  handleResourceRawDir() {
    this.state.busyKey = "resource";
    this.state.resourceResult = "";
    try {
      const count = demoResourceRawDirCount();
      this.state.resourceResult =
        count >= 0 ? `✓ raw dir entries: ${count}` : "✗ not installed yet (returned -1)";
    } catch (error) {
      this.state.resourceResult = `✗ ${String(error)}`;
    } finally {
      this.state.busyKey = "";
    }
  }

  build() {
    Scroll() {
      Column({ space: 14 }) {
        DemoSearchBar()
        SectionIntro({
          kicker: "RESOURCES",
          title: $r("app.string.demo_resource_title"),
          description: $r("app.string.demo_resource_desc"),
        })
        DemoCard({
          checkId: "RESOURCE-01",
          reference:
            "Plugin: ResourceBridgePlugin · Method: resourceManager injection · API: ohos.resource",
          eyebrow: "OHOS.RESOURCE",
          title: $r("app.string.demo_r1_title"),
          description: $r("app.string.demo_r1_desc"),
          verify: $r("app.string.demo_r1_verify"),
          statusText: this.state.resourceResult,
          state: this.state.stateOf("resource", this.state.resourceResult),
          buttons: [
            new DemoButton($r("app.string.demo_r1_action_check"), (): void =>
              this.handleResourceManagerReady(),
            ),
            new DemoButton($r("app.string.demo_r1_action_count"), (): void =>
              this.handleResourceRawDir(),
            ),
          ],
        })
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
