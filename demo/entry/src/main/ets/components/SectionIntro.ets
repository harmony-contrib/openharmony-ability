@Component
export struct SectionIntro {
  @Prop kicker: ResourceStr = "";
  @Prop title: ResourceStr = "";
  @Prop description: ResourceStr = "";

  build() {
    Column({ space: 4 }) {
      Text(this.kicker)
        .fontSize(10)
        .fontWeight(FontWeight.Bold)
        .fontColor($r("app.color.accent"))
        .letterSpacing(1.2)
      Text(this.title)
        .fontSize(21)
        .fontWeight(FontWeight.Bold)
        .fontColor($r("app.color.text_primary"))
        .lineHeight(27)
      Text(this.description)
        .fontSize(13)
        .fontColor($r("app.color.text_secondary"))
        .lineHeight(19)
    }
    .width("100%")
    .alignItems(HorizontalAlign.Start)
    .padding({ top: 2, bottom: 2 });
  }
}
