import { window, UIContext } from "@kit.ArkUI";
import { navKeyForWindow, subscribeWindowNavigation } from "@ohos-rs/ability";
import {
  BottomBarSnapshot,
  DecodedBarItem,
  DecodedTabItem,
  getNavigationStoreForWindow,
  NavigationWindowStore,
  TopBarSnapshot,
} from "./NavigationState";

function readTopInsetVp(win: window.Window, uiContext: UIContext): number {
  try {
    const area = win.getWindowAvoidArea(window.AvoidAreaType.TYPE_SYSTEM);
    return uiContext.px2vp(area.topRect.height);
  } catch {
    return 0;
  }
}

function readBottomInsetVp(win: window.Window, uiContext: UIContext): number {
  try {
    const area = win.getWindowAvoidArea(window.AvoidAreaType.TYPE_NAVIGATION_INDICATOR);
    return uiContext.px2vp(area.bottomRect.height);
  } catch {
    return 0;
  }
}
@Component
export struct NavigationTopBarComponent {
  @Prop windowId: number = 0;
  @Prop @Watch("onStoreRegistryChanged") navKey: string = "";

  @State private visible: boolean = false;
  @State private title: string = "";
  @State private canGoBack: boolean = false;
  @State private activeWindowId: number = 0;
  @State private barItems: DecodedBarItem[] = [];
  @State private topInsetVp: number = 0;

  private hostNavKey: string = "";
  private store?: NavigationWindowStore;
  private unsubscribeStore?: () => void;
  private unsubscribeRegistry?: () => void;
  private hostWindow?: window.Window;
  private avoidAreaListener?: (options: window.AvoidAreaOptions) => void;
  private rectChangeListener?: (options: window.RectChangeOptions) => void;
  private rawTopInsetVp: number = 0;
  private barTopGlobalYVp?: number;

  private onStoreRegistryChanged(): void {
    this.rebindStore();
  }

  private rebindStore(): void {
    const nextStore = getNavigationStoreForWindow(this.hostWindow);
    if (nextStore === this.store) {
      return;
    }
    this.unsubscribeStore?.();
    this.unsubscribeStore = undefined;
    this.store = nextStore;
    if (this.store !== undefined) {
      this.unsubscribeStore = this.store.subscribe((): void => {
        this.syncFromStore();
      });
    }
    this.syncFromStore();
  }

  private recomputeTopInset(): void {
    if (this.barTopGlobalYVp === undefined) {
      return;
    }
    const needed = Math.max(0, Math.round((this.rawTopInsetVp - this.barTopGlobalYVp) * 10) / 10);
    if (Math.abs(needed - this.topInsetVp) >= 0.5) {
      this.topInsetVp = needed;
    }
  }

  aboutToAppear(): void {
    try {
      const uiCtx = this.getUIContext();
      const win = window.findWindow(uiCtx.getWindowName());
      this.hostWindow = win;
      this.hostNavKey = navKeyForWindow(win);
      this.rawTopInsetVp = readTopInsetVp(win, uiCtx);
      const listener = (options: window.AvoidAreaOptions): void => {
        if (options.type === window.AvoidAreaType.TYPE_SYSTEM) {
          this.rawTopInsetVp = uiCtx.px2vp(options.area.topRect.height);
          this.recomputeTopInset();
        }
      };
      this.avoidAreaListener = listener;
      win.on("avoidAreaChange", listener);
      const rectListener = (_options: window.RectChangeOptions): void => {
        this.rawTopInsetVp = readTopInsetVp(win, uiCtx);
        this.recomputeTopInset();
      };
      this.rectChangeListener = rectListener;
      try {
        win.on("windowRectChange", rectListener);
      } catch {}
    } catch {}
    this.unsubscribeRegistry?.();
    this.unsubscribeRegistry = subscribeWindowNavigation((): void => this.rebindStore());
    this.rebindStore();
  }

  aboutToDisappear(): void {
    this.unsubscribeRegistry?.();
    this.unsubscribeRegistry = undefined;
    this.unsubscribeStore?.();
    this.unsubscribeStore = undefined;
    if (this.hostWindow !== undefined && this.avoidAreaListener !== undefined) {
      try {
        this.hostWindow.off("avoidAreaChange", this.avoidAreaListener);
      } catch {}
    }
    if (this.hostWindow !== undefined && this.rectChangeListener !== undefined) {
      try {
        this.hostWindow.off("windowRectChange", this.rectChangeListener);
      } catch {}
    }
    this.avoidAreaListener = undefined;
    this.rectChangeListener = undefined;
    this.hostWindow = undefined;
    this.hostNavKey = "";
    this.store = undefined;
  }

  private syncFromStore(): void {
    const snap: TopBarSnapshot | undefined = this.store?.topBarSnapshot();
    if (snap === undefined) {
      this.visible = false;
      this.title = "";
      this.canGoBack = false;
      this.activeWindowId = this.windowId;
      this.barItems = [];
      return;
    }
    this.visible = snap.visible;
    this.title = snap.title;
    this.canGoBack = snap.canGoBack;
    this.activeWindowId = snap.activeWindowId;
    this.barItems = snap.barItems;
  }

  build() {
    if (this.visible) {
      Column() {
        Row() {
          if (this.canGoBack) {
            Button({ type: ButtonType.Normal }) {
              Text("‹")
                .fontSize(26)
                .fontWeight(FontWeight.Medium)
                .fontColor($r("sys.color.font_primary"))
            }
            .width(44)
            .height(44)
            .backgroundColor(Color.Transparent)
            .onClick((): void => {
              this.store?.handleBackAction();
            });
          }
          Text(this.title)
            .fontSize(18)
            .fontWeight(FontWeight.Medium)
            .fontColor($r("sys.color.font_primary"))
            .maxLines(1)
            .textOverflow({ overflow: TextOverflow.Ellipsis })
            .layoutWeight(1)
            .margin({ left: this.canGoBack ? 4 : 16, right: 8 })

          if (this.barItems.length > 0) {
            Row({ space: 4 }) {
              ForEach(
                this.barItems,
                (item: DecodedBarItem) => {
                  Button({ type: ButtonType.Normal }) {
                    if (item.iconPixelMap !== undefined) {
                      Image(item.iconPixelMap)
                        .width(22)
                        .height(22)
                        .objectFit(ImageFit.Contain)
                        .renderMode(ImageRenderMode.Template)
                        .fillColor($r("sys.color.brand"));
                    } else {
                      Text(item.title.length > 0 ? item.title : item.symbol)
                        .fontSize(15)
                        .fontWeight(FontWeight.Medium)
                        .fontColor($r("sys.color.brand"))
                        .maxLines(1);
                    }
                  }
                  .height(40)
                  .constraintSize({ minWidth: 40 })
                  .padding({ left: 8, right: 8 })
                  .backgroundColor(Color.Transparent)
                  .onClick((): void => {
                    this.store?.triggerBarItemClick(this.activeWindowId, item.id);
                  });
                },
                (item: DecodedBarItem): string => `${item.id}:${item.title}:${item.symbol}`,
              )
            }
            .margin({ right: 8 });
          }
        }
        .width("100%")
        .height(52)
        .alignItems(VerticalAlign.Center)
        Divider()
          .strokeWidth(0.5)
          .color($r("sys.color.comp_divider"))
      }
      .width("100%")
      .padding({ top: this.topInsetVp })
      .backgroundColor($r("sys.color.comp_background_primary"))
      .onAreaChange((_oldArea: Area, newArea: Area): void => {
        const y = Number(newArea.globalPosition.y);
        if (Number.isFinite(y)) {
          this.barTopGlobalYVp = y;
          this.recomputeTopInset();
        }
      });
    }
  }
}
@Component
export struct NavigationBottomTabBarComponent {
  @Prop windowId: number = 0;
  @Prop @Watch("onStoreRegistryChanged") navKey: string = "";

  @State private visible: boolean = false;
  @State private tabs: DecodedTabItem[] = [];
  @State private selected: number = 0;
  @State private bottomInsetVp: number = 0;

  private hostNavKey: string = "";
  private store?: NavigationWindowStore;
  private unsubscribeStore?: () => void;
  private unsubscribeRegistry?: () => void;
  private hostWindow?: window.Window;
  private avoidAreaListener?: (options: window.AvoidAreaOptions) => void;
  private rectChangeListener?: (options: window.RectChangeOptions) => void;
  private rawBottomInsetVp: number = 0;
  private barBottomGlobalYVp?: number;
  private hostWindowHeightPx: number = 0;

  private onStoreRegistryChanged(): void {
    this.rebindStore();
  }

  private rebindStore(): void {
    const nextStore = getNavigationStoreForWindow(this.hostWindow);
    if (nextStore === this.store) {
      return;
    }
    this.unsubscribeStore?.();
    this.unsubscribeStore = undefined;
    this.store = nextStore;
    if (this.store !== undefined) {
      this.unsubscribeStore = this.store.subscribe((): void => {
        this.syncFromStore();
      });
    }
    this.syncFromStore();
  }

  private recomputeBottomInset(): void {
    if (this.barBottomGlobalYVp === undefined || this.hostWindowHeightPx <= 0) {
      return;
    }
    try {
      const winHeightVp = this.getUIContext().px2vp(this.hostWindowHeightPx);
      const distanceFromBottom = Math.max(0, winHeightVp - this.barBottomGlobalYVp);
      const needed = Math.max(
        0,
        Math.round((this.rawBottomInsetVp - distanceFromBottom) * 10) / 10,
      );
      if (Math.abs(needed - this.bottomInsetVp) >= 0.5) {
        this.bottomInsetVp = needed;
      }
    } catch {}
  }

  aboutToAppear(): void {
    try {
      const uiCtx = this.getUIContext();
      const win = window.findWindow(uiCtx.getWindowName());
      this.hostWindow = win;
      const props = win.getWindowProperties();
      this.hostNavKey = navKeyForWindow(win);
      const winHeightPx = props.windowRect?.height ?? 0;
      if (Number.isFinite(winHeightPx) && winHeightPx > 0) {
        this.hostWindowHeightPx = winHeightPx;
      }
      this.rawBottomInsetVp = readBottomInsetVp(win, uiCtx);
      const listener = (options: window.AvoidAreaOptions): void => {
        if (options.type === window.AvoidAreaType.TYPE_NAVIGATION_INDICATOR) {
          this.rawBottomInsetVp = uiCtx.px2vp(options.area.bottomRect.height);
          this.recomputeBottomInset();
        }
      };
      this.avoidAreaListener = listener;
      win.on("avoidAreaChange", listener);
      const rectListener = (options: window.RectChangeOptions): void => {
        if (options.rect && Number.isFinite(options.rect.height) && options.rect.height > 0) {
          this.hostWindowHeightPx = options.rect.height;
        }
        this.rawBottomInsetVp = readBottomInsetVp(win, uiCtx);
        this.recomputeBottomInset();
      };
      this.rectChangeListener = rectListener;
      try {
        win.on("windowRectChange", rectListener);
      } catch {}
    } catch {}
    this.unsubscribeRegistry?.();
    this.unsubscribeRegistry = subscribeWindowNavigation((): void => this.rebindStore());
    this.rebindStore();
  }

  aboutToDisappear(): void {
    this.unsubscribeRegistry?.();
    this.unsubscribeRegistry = undefined;
    this.unsubscribeStore?.();
    this.unsubscribeStore = undefined;
    if (this.hostWindow !== undefined && this.avoidAreaListener !== undefined) {
      try {
        this.hostWindow.off("avoidAreaChange", this.avoidAreaListener);
      } catch {}
    }
    if (this.hostWindow !== undefined && this.rectChangeListener !== undefined) {
      try {
        this.hostWindow.off("windowRectChange", this.rectChangeListener);
      } catch {}
    }
    this.avoidAreaListener = undefined;
    this.rectChangeListener = undefined;
    this.hostWindow = undefined;
    this.hostWindowHeightPx = 0;
    this.hostNavKey = "";
    this.store = undefined;
  }

  private syncFromStore(): void {
    const snap: BottomBarSnapshot | undefined = this.store?.bottomBarSnapshot();
    if (snap === undefined) {
      this.visible = false;
      this.tabs = [];
      this.selected = 0;
      return;
    }
    this.visible = snap.visible;
    this.tabs = snap.tabs;
    this.selected = snap.selected;
  }

  build() {
    if (this.visible) {
      Column() {
        Divider()
          .strokeWidth(0.5)
          .color($r("sys.color.comp_divider"))
        Row() {
          ForEach(
            this.tabs,
            (tab: DecodedTabItem, index: number) => {
              Column({ space: 2 }) {
                Stack({ alignContent: Alignment.TopEnd }) {
                  Column() {
                    if (tab.iconPixelMap !== undefined) {
                      Image(tab.iconPixelMap)
                        .width(24)
                        .height(24)
                        .objectFit(ImageFit.Contain)
                        .opacity(this.selected === index ? 1.0 : 0.5);
                    } else {
                      Text(tab.title.length > 0 ? tab.title.slice(0, 1) : "•")
                        .fontSize(16)
                        .fontWeight(FontWeight.Medium)
                        .fontColor(
                          this.selected === index
                            ? $r("sys.color.brand")
                            : $r("sys.color.font_secondary"),
                        );
                    }
                  }
                  .width(28)
                  .height(24)
                  .justifyContent(FlexAlign.Center)
                  .alignItems(HorizontalAlign.Center)

                  if (tab.badge.length > 0) {
                    Text(tab.badge)
                      .fontSize(10)
                      .fontWeight(FontWeight.Medium)
                      .fontColor(Color.White)
                      .backgroundColor(Color.Red)
                      .borderRadius(8)
                      .padding({ left: 4, right: 4, top: 1, bottom: 1 })
                      .offset({ x: 8, y: -4 });
                  }
                }.height(26)
                Text(tab.title)
                  .fontSize(11)
                  .fontWeight(this.selected === index ? FontWeight.Medium : FontWeight.Regular)
                  .fontColor(
                    this.selected === index
                      ? $r("sys.color.brand")
                      : $r("sys.color.font_secondary"),
                  )
                  .maxLines(1)
                  .textOverflow({ overflow: TextOverflow.Ellipsis })
              }
              .layoutWeight(1)
              .height(54)
              .justifyContent(FlexAlign.Center)
              .alignItems(HorizontalAlign.Center)
              .onClick((): void => {
                this.store?.selectTab(index, true);
              });
            },
            (tab: DecodedTabItem, index: number): string =>
              `${index}:${tab.windowId}:${tab.title}:${tab.badge}`,
          )
        }
        .width("100%")
        .height(54)
        .alignItems(VerticalAlign.Center)
      }
      .width("100%")
      .padding({ bottom: this.bottomInsetVp })
      .backgroundColor($r("sys.color.comp_background_primary"))
      .onAreaChange((_oldArea: Area, newArea: Area): void => {
        const y = Number(newArea.globalPosition.y);
        const h = Number(newArea.height);
        if (Number.isFinite(y) && Number.isFinite(h)) {
          this.barBottomGlobalYVp = y + h;
          this.recomputeBottomInset();
        }
      });
    }
  }
}
