import { DefaultXComponent } from "@ohos-rs/ability";
import { WebViewDemoState } from "../model/DemoState";
@Component
export struct NativeSurfacePanel {
  @ObjectLink state: WebViewDemoState;
  @Prop expanded: boolean = false;

  @Builder
  Underlay() {
    Column({ space: 5 }) {
      if (!this.state.mounted) {
        Text($r("app.string.demo_surface_underlay_title"))
          .fontSize(10)
          .fontWeight(FontWeight.Bold)
          .fontColor($r("app.color.text_hint"))
          .letterSpacing(1);
        Text($r("app.string.demo_surface_underlay_hint"))
          .fontSize(12)
          .fontColor($r("app.color.text_secondary"))
          .textAlign(TextAlign.Center);
      }
    }
    .width("100%")
    .height("100%")
    .justifyContent(FlexAlign.Center)
    .backgroundColor(this.state.mounted ? Color.White : $r("app.color.surface_bg"))
    .visibility(this.expanded ? Visibility.Visible : Visibility.Hidden);
  }

  @Builder
  Overlay() {
    Text($r("app.string.demo_surface_overlay"))
      .fontSize(10)
      .fontWeight(FontWeight.Medium)
      .fontColor(Color.White)
      .padding({ left: 9, right: 9, top: 5, bottom: 5 })
      .backgroundColor("#B31A2740")
      .borderRadius(8)
      .margin({ left: 10, bottom: 10 })
      .visibility(this.expanded && this.state.mounted ? Visibility.Visible : Visibility.None);
  }

  build() {
    Column({ space: 8 }) {
      Row() {
        Text($r("app.string.demo_surface_title"))
          .fontSize(10)
          .fontWeight(FontWeight.Bold)
          .fontColor($r("app.color.accent"))
          .letterSpacing(1.1)
        Blank()
        Text(
          this.state.mounted
            ? $r("app.string.demo_surface_mounted")
            : $r("app.string.demo_surface_awaiting"),
        )
          .fontSize(11)
          .fontColor($r("app.color.text_hint"))
      }
      .width("100%")
      .alignItems(VerticalAlign.Center)
      .visibility(this.expanded ? Visibility.Visible : Visibility.None)
      Stack({ alignContent: Alignment.BottomStart }) {
        this.Underlay()
        DefaultXComponent({ moduleName: "demo_native" })
          .width("100%")
          .height("100%")
        this.Overlay()
      }
      .width("100%")
      .height(this.expanded ? 205 : 1)
      .borderRadius(this.expanded ? 14 : 0)
      .clip(true)
      .backgroundColor($r("app.color.surface_bg"))
      .border({
        width: this.expanded ? 1 : 0,
        color: $r("app.color.surface_border"),
      })
      .opacity(this.expanded ? 1 : 0)
    }
    .width("100%")
    .padding(this.expanded ? 12 : 0)
    .backgroundColor(this.expanded ? $r("app.color.card_bg") : Color.Transparent)
    .borderRadius(this.expanded ? 18 : 0)
    .border({
      width: this.expanded ? 1 : 0,
      color: $r("app.color.card_border"),
    })
    .hitTestBehavior(this.expanded ? HitTestMode.Default : HitTestMode.None);
  }
}
