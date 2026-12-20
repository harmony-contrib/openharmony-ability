@Component
export struct AppHeader {
  @Prop apiVersion: number = 0;

  build() {
    Column({ space: 7 }) {
      Row() {
        Text("OPENHARMONY / RUST")
          .fontSize(10)
          .fontWeight(FontWeight.Bold)
          .fontColor($r("app.color.hero_muted"))
          .letterSpacing(1.2)
        Blank()
        Text(`API ${this.apiVersion}`)
          .fontSize(11)
          .fontWeight(FontWeight.Medium)
          .fontColor($r("app.color.hero_text"))
          .padding({ left: 9, right: 9, top: 4, bottom: 4 })
          .backgroundColor($r("app.color.hero_chip"))
          .borderRadius(12)
      }
      .width("100%")
      .alignItems(VerticalAlign.Center)
      Text("Native Bridge Lab")
        .fontSize(28)
        .fontWeight(FontWeight.Bold)
        .fontColor($r("app.color.hero_text"))
        .lineHeight(34)
      Text($r("app.string.demo_header_subtitle"))
        .fontSize(13)
        .fontColor($r("app.color.hero_muted"))
        .lineHeight(19)
      Row({ space: 8 }) {
        Text($r("app.string.demo_header_module_chip"))
          .fontSize(11)
          .fontColor($r("app.color.hero_text"))
          .padding({ left: 9, right: 9, top: 4, bottom: 4 })
          .backgroundColor($r("app.color.hero_chip"))
          .borderRadius(12)
        Text($r("app.string.demo_header_typed_chip"))
          .fontSize(11)
          .fontColor($r("app.color.hero_text"))
          .padding({ left: 9, right: 9, top: 4, bottom: 4 })
          .backgroundColor($r("app.color.hero_chip"))
          .borderRadius(12)
      }
    }
    .width("100%")
    .alignItems(HorizontalAlign.Start)
    .padding({ left: 18, right: 18, top: 14, bottom: 14 })
    .backgroundColor($r("app.color.hero_bg"))
    .borderRadius(22);
  }
}
