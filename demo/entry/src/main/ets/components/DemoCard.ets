/**
 * One self-describing demo check: what path runs, what the result proves, and how to run it.
 *
 * The parent owns the result state and action closures so
 * every action keeps its owning page's `this` binding.
 */
import { LengthMetrics } from "@ohos.arkui.node";
import { common } from "@kit.AbilityKit";
import { DemoCheckState } from "../model/DemoState";
import { demoMatchesSearch, demoResourceText } from "../model/DemoSearch";

/** One demo action. `danger` gives destructive actions a distinct visual treatment. */
export class DemoButton {
  label: ResourceStr;
  onAction: () => void;
  danger: boolean;
  key: string;

  constructor(label: ResourceStr, onAction: () => void, danger: boolean = false, key: string = "") {
    this.label = label;
    this.onAction = onAction;
    this.danger = danger;
    this.key = key;
  }
}
@Component
export struct DemoCard {
  @Prop checkId: string = "";
  @Prop eyebrow: ResourceStr = "";
  @Prop title: ResourceStr = "";
  @Prop description: ResourceStr = "";
  @Prop verify: ResourceStr = "";
  @Prop reference: string = "";
  @Prop statusText: string = "";
  @Prop state: DemoCheckState = DemoCheckState.Idle;
  @Prop disabled: boolean = false;
  @Prop disabledHint: ResourceStr = "";
  @Prop searchable: boolean = true;
  @Prop buttons: Array<DemoButton> = [];
  @StorageLink("demoShowDetails") showDetails: boolean = true;
  @StorageLink("demoSearchQuery") searchQuery: string = "";

  private matchesSearch(): boolean {
    if (!this.searchable) {
      return true;
    }
    const host = this.getUIContext().getHostContext() as common.UIAbilityContext | undefined;
    return demoMatchesSearch(
      this.searchQuery,
      this.checkId,
      demoResourceText(host, this.eyebrow),
      this.reference,
      [
        demoResourceText(host, this.title),
        demoResourceText(host, this.description),
        demoResourceText(host, this.verify),
      ],
    );
  }

  private statusColor(): ResourceColor {
    if (this.state === DemoCheckState.Running) {
      return $r("app.color.status_running");
    }
    if (this.state === DemoCheckState.Passed || this.state === DemoCheckState.Granted) {
      return $r("app.color.status_success");
    }
    if (this.state === DemoCheckState.Failed) {
      return $r("app.color.status_error");
    }
    return $r("app.color.status_idle");
  }

  private statusSurface(): ResourceColor {
    if (this.state === DemoCheckState.Running) {
      return $r("app.color.status_running_bg");
    }
    if (this.state === DemoCheckState.Passed || this.state === DemoCheckState.Granted) {
      return $r("app.color.status_success_bg");
    }
    if (this.state === DemoCheckState.Failed) {
      return $r("app.color.status_error_bg");
    }
    return $r("app.color.status_idle_bg");
  }

  private statusLabel(): ResourceStr {
    if (this.state === DemoCheckState.Granted) {
      return $r("app.string.demo_status_granted");
    }
    if (this.state === DemoCheckState.NotGranted) {
      return $r("app.string.demo_status_not_granted");
    }
    if (this.state === DemoCheckState.Running) {
      return $r("app.string.demo_status_running");
    }
    if (this.state === DemoCheckState.Passed) {
      return $r("app.string.demo_status_passed");
    }
    if (this.state === DemoCheckState.Failed) {
      return $r("app.string.demo_status_failed");
    }
    return $r("app.string.demo_status_idle");
  }

  private statusDetail(): string {
    if (this.statusText.startsWith("✓ ") || this.statusText.startsWith("✗ ")) {
      return this.statusText.slice(2);
    }
    return this.statusText;
  }

  build() {
    if (this.matchesSearch()) {
      Column({ space: 12 }) {
        Row() {
          Text(this.checkId)
            .fontSize(10)
            .fontWeight(FontWeight.Bold)
            .fontColor($r("app.color.accent"))
            .letterSpacing(0.8)
          Text(this.eyebrow)
            .fontSize(10)
            .fontWeight(FontWeight.Bold)
            .fontColor($r("app.color.accent"))
            .letterSpacing(1.1)
            .maxLines(1)
            .textOverflow({ overflow: TextOverflow.Ellipsis })
            .layoutWeight(1)
            .margin({ left: 6 })
          Row({ space: 5 }) {
            if (this.state === DemoCheckState.Running) {
              LoadingProgress().width(13).height(13).color(this.statusColor());
            } else {
              Circle().width(6).height(6).fill(this.statusColor());
            }
            Text(this.statusLabel())
              .fontSize(11)
              .fontWeight(FontWeight.Medium)
              .fontColor(this.statusColor())
          }
          .margin({ left: 8 })
          .padding({ left: 8, right: 8, top: 4, bottom: 4 })
          .backgroundColor(this.statusSurface())
          .borderRadius(12)
          .alignItems(VerticalAlign.Center)
        }
        .width("100%")
        .alignItems(VerticalAlign.Center)
        Column({ space: 5 }) {
          Text(this.title)
            .fontSize(18)
            .fontWeight(FontWeight.Bold)
            .fontColor($r("app.color.text_primary"))
            .lineHeight(24)
            .maxLines(2)
            .textOverflow({ overflow: TextOverflow.Ellipsis })
          Text(this.description)
            .fontSize(13)
            .fontColor($r("app.color.text_secondary"))
            .lineHeight(19)
        }
        .width("100%")
        .alignItems(HorizontalAlign.Start)

        if (this.showDetails && this.verify !== "") {
          Column({ space: 4 }) {
            Text($r("app.string.demo_what_verifies"))
              .fontSize(9)
              .fontWeight(FontWeight.Bold)
              .fontColor($r("app.color.accent"))
              .letterSpacing(1)
            Text(this.verify)
              .fontSize(12)
              .fontColor($r("app.color.text_secondary"))
              .lineHeight(18)
          }
          .width("100%")
          .alignItems(HorizontalAlign.Start)
          .padding(11)
          .backgroundColor($r("app.color.verify_bg"))
          .borderRadius(12);
        }

        if (this.showDetails && this.reference !== "") {
          Column({ space: 3 }) {
            Text($r("app.string.demo_reference_label"))
              .fontSize(9)
              .fontWeight(FontWeight.Bold)
              .fontColor($r("app.color.accent"))
              .letterSpacing(1)
            Text(this.reference)
              .fontSize(11)
              .fontColor($r("app.color.text_hint"))
              .lineHeight(16)
          }
          .width("100%")
          .alignItems(HorizontalAlign.Start);
        }

        if (this.buttons.length > 0) {
          Flex({
            wrap: FlexWrap.Wrap,
            space: { main: LengthMetrics.vp(8), cross: LengthMetrics.vp(8) },
          }) {
            ForEach(
              this.buttons,
              (button: DemoButton, index: number) => {
                Button(button.label)
                  .type(ButtonType.Normal)
                  .id(`${this.checkId}-action-${index}`)
                  .height(44)
                  .padding({ left: 16, right: 16 })
                  .fontSize(13)
                  .fontWeight(FontWeight.Medium)
                  .fontColor(button.danger ? $r("app.color.status_error") : $r("app.color.accent"))
                  .backgroundColor(
                    button.danger ? $r("app.color.status_error_bg") : $r("app.color.action_bg"),
                  )
                  .borderRadius(10)
                  .enabled(this.state !== DemoCheckState.Running && !this.disabled)
                  .opacity(this.disabled ? 0.45 : 1)
                  .onClick(() => button.onAction());
              },
              (button: DemoButton, index: number): string =>
                button.key !== "" ? button.key : index.toString(),
            )
          }.width("100%");
        }

        if (this.disabled && this.disabledHint !== "") {
          Text(this.disabledHint).fontSize(12).fontColor($r("app.color.text_hint")).lineHeight(18);
        }

        if (this.state !== DemoCheckState.Running && this.statusText !== "") {
          Text(this.statusDetail())
            .fontSize(12)
            .fontColor(this.statusColor())
            .lineHeight(18)
            .maxLines(4)
            .textOverflow({ overflow: TextOverflow.Ellipsis })
            .width("100%")
            .padding({ left: 10, right: 10, top: 8, bottom: 8 })
            .backgroundColor(this.statusSurface())
            .borderRadius(10);
        }
      }
      .width("100%")
      .padding(16)
      .backgroundColor($r("app.color.card_bg"))
      .borderRadius(18)
      .border({ width: 1, color: $r("app.color.card_border") });
    }
  }
}
