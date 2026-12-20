@Component
export struct TabBar {
  @Link selected: number;

  @Builder
  TabItem(label: ResourceStr, index: number) {
    Button(label)
      .type(ButtonType.Normal)
      .id(
        index === 0
          ? "tab-bridge"
          : index === 1
            ? "tab-webview"
            : index === 2
              ? "tab-platform"
              : "tab-resource",
      )
      .layoutWeight(1)
      .height(44)
      .fontSize(13)
      .padding({ left: 0, right: 0 })
      .fontWeight(this.selected === index ? FontWeight.Medium : FontWeight.Regular)
      .fontColor(
        this.selected === index
          ? $r("app.color.tab_selected_text")
          : $r("app.color.text_secondary"),
      )
      .backgroundColor(
        this.selected === index ? $r("app.color.tab_selected_bg") : $r("app.color.tab_bg"),
      )
      .borderRadius(12)
      .onClick(() => {
        this.selected = index;
      });
  }

  build() {
    Row({ space: 6 }) {
      this.TabItem($r("app.string.demo_tab_bridge"), 0)
      this.TabItem($r("app.string.demo_tab_webview"), 1)
      this.TabItem($r("app.string.demo_tab_platform"), 2)
      this.TabItem($r("app.string.demo_tab_resource"), 3)
    }.width("100%");
  }
}
