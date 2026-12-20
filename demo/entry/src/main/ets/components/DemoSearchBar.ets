@Component
export struct DemoSearchBar {
  @StorageLink("demoSearchQuery") query: string = "";

  build() {
    Row({ space: 8 }) {
      TextInput({ text: this.query, placeholder: $r("app.string.demo_search_placeholder") })
        .id("demo-search-input")
        .layoutWeight(1)
        .height(44)
        .fontSize(13)
        .fontColor($r("app.color.text_primary"))
        .placeholderColor($r("app.color.text_hint"))
        .backgroundColor($r("app.color.card_bg"))
        .border({ width: 1, color: $r("app.color.card_border") })
        .borderRadius(12)
        .onChange((value: string): void => {
          this.query = value;
        })
      if (this.query !== "") {
        Button($r("app.string.demo_search_clear"))
          .type(ButtonType.Normal)
          .id("demo-search-clear")
          .height(44)
          .padding({ left: 12, right: 12 })
          .fontSize(12)
          .fontColor($r("app.color.accent"))
          .backgroundColor($r("app.color.action_bg"))
          .borderRadius(12)
          .onClick((): void => {
            this.query = "";
          });
      }
    }.width("100%");
  }
}
