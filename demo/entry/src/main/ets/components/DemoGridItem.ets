import { DemoButton, DemoCard } from "./DemoCard";
import { DemoCheckState } from "../model/DemoState";

/** One card in a responsive GridRow: one column on phones, two on medium/large windows. */
@Component
export struct DemoGridItem {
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
  @Prop buttons: Array<DemoButton> = [];

  build() {
    GridCol({ span: { sm: 1, md: 1, lg: 1 } }) {
      DemoCard({
        checkId: this.checkId,
        eyebrow: this.eyebrow,
        title: this.title,
        description: this.description,
        verify: this.verify,
        reference: this.reference,
        statusText: this.statusText,
        state: this.state,
        disabled: this.disabled,
        disabledHint: this.disabledHint,
        buttons: this.buttons,
      })
    };
  }
}
