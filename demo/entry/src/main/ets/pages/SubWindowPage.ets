import { DefaultXComponent } from "@ohos-rs/ability";
import window from "@ohos.window";
import { createSubWindowWebview, subWindowKeyboardInset } from "libdemo_sub_native.so";
import { SUB_WINDOW_NATIVE_MODULE } from "../entryability/EntryAbility";
import { DemoButton, DemoCard } from "../components/DemoCard";
import { DemoCheckState, demoCheckStateOf } from "../model/DemoState";

export const SUB_WINDOW_NAME = "demo_sub_window";

@Entry
@Component
struct SubWindowPage {
  @State status: string = "";
  @State busy: boolean = false;

  statusState(): DemoCheckState {
    return demoCheckStateOf(this.busy ? "sub-window" : "", "sub-window", this.status);
  }

  async handleCreateWebview() {
    this.busy = true;
    this.status = "";
    try {
      await createSubWindowWebview();
      this.status = "✓ WebView mounted into this window's native root";
    } catch (error) {
      this.status = `✗ ${String(error)}`;
    } finally {
      this.busy = false;
    }
  }

  async handleQueryAvoidArea() {
    this.busy = true;
    this.status = "";
    try {
      this.status = `✓ sub-window keyboard bottom inset=${await subWindowKeyboardInset()}`;
    } catch (error) {
      this.status = `✗ avoid-area query failed: ${String(error)}`;
    } finally {
      this.busy = false;
    }
  }

  async handleClose() {
    this.busy = true;
    this.status = "";
    try {
      const subWindow = await window.findWindow(SUB_WINDOW_NAME);
      await subWindow.destroyWindow();
    } catch (error) {
      this.status = `✗ close failed: ${String(error)}`;
      this.busy = false;
    }
  }

  build() {
    Column({ space: 12 }) {
      Column({ space: 4 }) {
        Text("SECOND NATIVE SESSION")
          .fontSize(10)
          .fontWeight(FontWeight.Bold)
          .fontColor($r("app.color.accent"))
          .letterSpacing(1.2)
        Text($r("app.string.demo_sub_title"))
          .fontSize(22)
          .fontWeight(FontWeight.Bold)
          .fontColor($r("app.color.text_primary"))
          .lineHeight(28)
        Text($r("app.string.demo_sub_desc"))
          .fontSize(13)
          .fontColor($r("app.color.text_secondary"))
          .lineHeight(19)
      }
      .width("100%")
      .alignItems(HorizontalAlign.Start)
      DemoCard({
        checkId: "SUBWINDOW-01",
        reference: "Module: demo_sub_native · Window: SubWindowPage · APIs: WebView, inset, close",
        searchable: false,
        eyebrow: "SECOND MODULE",
        title: $r("app.string.demo_sub_card_title"),
        description: $r("app.string.demo_sub_card_desc"),
        statusText: this.status,
        state: this.statusState(),
        buttons: [
          new DemoButton($r("app.string.demo_sub_action_mount"), (): void => {
            this.handleCreateWebview();
          }),
          new DemoButton($r("app.string.demo_sub_action_inset"), (): void => {
            this.handleQueryAvoidArea();
          }),
          new DemoButton(
            $r("app.string.demo_sub_action_close"),
            (): void => {
              this.handleClose();
            },
            true,
          ),
        ],
      })
      Column({ space: 8 }) {
        Text($r("app.string.demo_sub_surface"))
          .fontSize(10)
          .fontWeight(FontWeight.Bold)
          .fontColor($r("app.color.accent"))
          .letterSpacing(1.1)
          .width("100%")
        DefaultXComponent({ moduleName: SUB_WINDOW_NATIVE_MODULE })
          .width("100%")
          .layoutWeight(1)
          .borderRadius(14)
          .clip(true)
          .backgroundColor($r("app.color.surface_bg"))
          .border({ width: 1, color: $r("app.color.surface_border") })
      }
      .width("100%")
      .layoutWeight(1)
      .padding(12)
      .backgroundColor($r("app.color.card_bg"))
      .borderRadius(18)
      .border({ width: 1, color: $r("app.color.card_border") })
    }
    .width("100%")
    .height("100%")
    .padding(16)
    .backgroundColor($r("app.color.page_bg"));
  }
}
