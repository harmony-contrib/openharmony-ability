import { DemoButton, DemoCard } from "./DemoCard";
import { demoCardOrder, DemoCheckState } from "../model/DemoState";
import { common } from "@kit.AbilityKit";
import { demoMatchesSearch, demoResourceText } from "../model/DemoSearch";

/** A card and its optional preview share one grid position and search result. */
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
  @BuilderParam preview?: () => void;
  @StorageProp("demoSearchQuery") searchQuery: string = "";
  @StorageProp("demoSortDescending") sortDescending: boolean = false;

  private matchesSearch(): boolean {
    if (this.searchQuery === "") {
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

  build() {
    if (this.matchesSearch()) {
      GridCol({ order: demoCardOrder(this.checkId, this.sortDescending) }) {
        Column({ space: 14 }) {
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
            searchable: false,
          })
          if (this.preview) {
            this.preview();
          }
        }.width("100%")
      };
    }
  }
}
