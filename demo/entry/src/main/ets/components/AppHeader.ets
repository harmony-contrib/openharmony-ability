@Component
export struct AppHeader {
  @Prop apiVersion: number = 0;
  @StorageLink("demoShowDetails") showDetails: boolean = true;

  build() {
    Row({ space: 10 }) {
      Column({ space: 4 }) {
        Text("Native Bridge Lab")
          .fontSize(22)
          .fontWeight(FontWeight.Bold)
          .fontColor($r("app.color.text_primary"))
          .lineHeight(28)
          .maxLines(1)
          .textOverflow({ overflow: TextOverflow.Ellipsis })
        Text($r("app.string.demo_header_subtitle"))
          .fontSize(11)
          .fontColor($r("app.color.text_secondary"))
          .lineHeight(16)
          .maxLines(2)
      }
      .layoutWeight(1)
      .alignItems(HorizontalAlign.Start)
      Column({ space: 4 }) {
        Text(`API ${this.apiVersion}`)
          .fontSize(10)
          .fontWeight(FontWeight.Medium)
          .fontColor($r("app.color.accent"))
          .padding({ left: 8, right: 8, top: 3, bottom: 3 })
          .backgroundColor($r("app.color.verify_bg"))
          .borderRadius(12)
        Button(
          this.showDetails
            ? $r("app.string.demo_details_hide")
            : $r("app.string.demo_details_show"),
        )
          .type(ButtonType.Normal)
          .id("toggle-card-details")
          .height(44)
          .padding({ left: 12, right: 12 })
          .fontSize(11)
          .fontWeight(FontWeight.Medium)
          .fontColor($r("app.color.accent"))
          .backgroundColor($r("app.color.action_bg"))
          .borderRadius(12)
          .onClick(() => {
            this.showDetails = !this.showDetails;
          })
      }.alignItems(HorizontalAlign.End)
    }
    .width("100%")
    .alignItems(VerticalAlign.Top)
    .padding({ top: 2, bottom: 2 });
  }
}
