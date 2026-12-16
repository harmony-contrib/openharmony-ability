import { MenuItemData } from "./menu_types";
import { stripMnemonics } from "./mnemonic";
import {
  AcceleratorMatcher,
  getAcceleratorMatcher,
  unregisterAcceleratorMatcher,
} from "./accelerator_matcher";
import { image } from "@kit.ImageKit";
import { buffer } from "@kit.ArkTS";
import { FrameNode, SymbolGlyphModifier, window } from "@kit.ArkUI";
import { menuKeyForWindow } from "@ohos-rs/ability";
import { hilog } from "@kit.PerformanceAnalysisKit";
import { deviceInfo, systemDateTime } from "@kit.BasicServicesKit";

import {
  MenuDataCallback,
  getMenuClickHandler,
  notifyMenuWillOpen,
  registerMenuDataCallback,
  unregisterMenuDataCallback,
  menubarVisibilityTracker,
} from "./MenuWindowRegistry";
export {
  MenuDataCallback,
  getMenuClickHandler,
  setMenuClickHandler,
  unregisterMenuClickHandler,
  setMenuWillOpenHandler,
  getMenuBarRecoverFn,
  setMenuBarRecoverFn,
  unregisterMenuBarRecoverFn,
  registerMenuDataCallback,
  getMenuDataCallback,
  waitForMenuDataCallback,
  cancelMenuDataWaiters,
  unregisterMenuDataCallback,
  windowKeyForId,
  isMenubarVisible,
} from "./MenuWindowRegistry";

interface MenuRenderData {
  items: MenuItemData[];
  revision: number;
  menubarId?: string;
}

// --- Status icon tint (macOS green/clear/yellow/red semantics) ---
// circle_fill = StatusAvailable (green), circle_lefthalf_inset_filled =
// StatusPartiallyAvailable (yellow), xmark_circle = StatusUnavailable (red);
// the hollow circle (clear semantic) stays untinted.
// Note: the `circle_fill` entry is currently a dead key — StatusAvailable's case
// is dropped from nativeIconResource (issue tauri#120, symbol absent from min
// SDK 5.0.0(12)); re-add the case AND this tint once compatibleSdkVersion
// reaches API 20.
const NATIVE_ICON_FONT_COLOR: Map<string, string> = new Map([
  ["sys.symbol.circle_fill", "#34C759"],
  ["sys.symbol.circle_lefthalf_inset_filled", "#FFCC00"],
  ["sys.symbol.xmark_circle", "#FF3B30"],
]);
@Component
export struct MenuBarComponent {
  @Prop windowId: number = 0;
  @Prop menuKey: string = "";
  private menuCallback?: MenuDataCallback;
  private hostMenuKey: string = "";

  private registryKey(): string {
    return this.menuKey || this.hostMenuKey;
  }
  @Prop showMenuBar: boolean = true;
  /** Shared AcceleratorMatcher instance — the parent (this package's slot
   *  builder, see MenuPlugin.ets) passes the per-window registry instance from
   *  getAcceleratorMatcher(windowId), and this component rebuilds it in-place
   *  when menubar data changes. The key port (CoreMenuBarPort) reads matched
   *  items from the same instance.
   *  Regular property (not @Prop) to share the same reference with parent. */
  acceleratorMatcher: AcceleratorMatcher = new AcceleratorMatcher();

  // --- Callback-driven state (replaces @StorageProp, MW-5) ---
  @State @Watch("onMenuJsonChange") menuJson: string = "[]";
  @State menuShown: boolean = false;
  @State menuX: number = 0;
  @State menuY: number = 0;
  @State @Watch("onMenubarJsonChange") menubarJson: string = "[]";
  @State menubarVisible: boolean = true;

  // --- Local state ---
  @State private menuItems: MenuItemData[] = [];
  @State private menubarItems: MenuItemData[] = [];
  @State private activeDropdownId: string = "";
  @State private activeDropdownShown: boolean = false;
  @State private hoveredItemId: string = "";
  @State private popupRevision: number = 0;
  @State private menubarRevision: number = 0;
  @State private applicationMenu: boolean = false;
  @State private commandMenu: boolean = false;
  @State private applicationMenuName: string | undefined = undefined;

  private dismissedDropdownId: string = "";
  private dismissedDropdownAt: number = 0;
  private headingPressId: string = "";
  private headingPressAt: number = 0;
  private restoreFocusId: string | undefined = undefined;

  private iconPixelMaps: Map<string, image.PixelMap> = new Map();
  private popupIconIds: Set<string> = new Set();
  private menubarIconIds: Set<string> = new Set();
  private menubarItemAreas: Map<string, Area> = new Map();
  private dropdownMouseNodes: Map<string, FrameNode> = new Map();

  // --- Watch handlers ---

  private setPopupItems(items: MenuItemData[]): void {
    this.popupIconIds.clear();
    this.collectIconIds(items, this.popupIconIds);
    this.prepareIcons(items);
    this.cleanupStaleIcons();
    this.menuItems = items;
    this.popupRevision++;
  }

  onMenuJsonChange(): void {
    try {
      const items = JSON.parse(this.menuJson) as MenuItemData[];
      this.setPopupItems(items);
    } catch (e) {
      this.popupIconIds.clear();
      this.cleanupStaleIcons();
      this.menuItems = [];
      this.popupRevision++;
    }
  }

  private setMenubarItems(items: MenuItemData[]): void {
    this.menubarIconIds.clear();
    this.collectIconIds(items, this.menubarIconIds);
    this.prepareIcons(items);
    this.cleanupStaleIcons();
    this.menubarItems = items.filter((i) => i.type === "submenu" && i.text);
    this.acceleratorMatcher.buildFromItems(items);
    this.menubarRevision++;
    const activeItem = this.getMenubarItem(this.activeDropdownId);
    if (!activeItem || activeItem.enabled === false) {
      this.activeDropdownShown = false;
      this.activeDropdownId = "";
    }
    // Revision keys rebuild popup contents while keeping its anchor mounted.
  }

  onMenubarJsonChange(): void {
    try {
      const items = JSON.parse(this.menubarJson) as MenuItemData[];
      this.setMenubarItems(items);
      const submenuDetails = this.menubarItems.map(
        (i) => `${i.text}: [${(i.submenuItems ?? []).map((s) => s.text ?? s.id).join(",")}]`,
      );
      console.info(
        `[Menubar] onMenubarJsonChange: items=${items.length}, ` +
          `submenuItems=${this.menubarItems.length}, details=${submenuDetails.join("; ")}`,
      );
    } catch (e) {
      this.menubarIconIds.clear();
      this.cleanupStaleIcons();
      this.menubarItems = [];
      this.acceleratorMatcher.buildFromItems([]);
      this.activeDropdownShown = false;
      this.activeDropdownId = "";
      console.error(`[Menubar] onMenubarJsonChange failed: ${e}`);
    }
  }

  // --- Icon management ---

  private prepareIcons(items: MenuItemData[]): void {
    const queue: MenuItemData[] = [...items];
    while (queue.length > 0) {
      const item = queue.shift()!;
      if (item.icon) {
        try {
          const decoded = buffer.from(item.icon, "base64");
          const bytes = new Uint8Array(decoded.length);
          for (let index = 0; index < decoded.length; index++) {
            bytes[index] = decoded[index];
          }
          const arrayBuf = bytes.buffer as ArrayBuffer;
          const imageSource = image.createImageSource(arrayBuf);
          const pixelMap = imageSource.createPixelMapSync();
          imageSource.release();
          this.iconPixelMaps.get(item.id)?.release();
          this.iconPixelMaps.set(item.id, pixelMap);
        } catch (e) {
          console.error(`[Menu] prepareIcons failed for ${item.id}: ${e}`);
        }
      }
      if (item.submenuItems) {
        queue.push(...item.submenuItems);
      }
    }
  }

  private cleanupStaleIcons(): void {
    const liveIds = new Set<string>();
    for (const id of this.popupIconIds) {
      liveIds.add(id);
    }
    for (const id of this.menubarIconIds) {
      liveIds.add(id);
    }
    for (const id of this.iconPixelMaps.keys()) {
      if (!liveIds.has(id)) {
        this.iconPixelMaps.get(id)?.release();
        this.iconPixelMaps.delete(id);
      }
    }
  }

  private collectIconIds(items: MenuItemData[], ids: Set<string>): void {
    const queue: MenuItemData[] = [...items];
    while (queue.length > 0) {
      const item = queue.shift()!;
      if (item.icon) {
        ids.add(item.id);
      }
      if (item.submenuItems) {
        queue.push(...item.submenuItems);
      }
    }
  }

  // --- Native icon resolution ---

  /**
   * Maps a nativeIcon string to the raw symbol Resource.
   * $r() requires compile-time string literals, so we use a switch/case for
   * known-valid variants (names validated against the SDK's sysResource.js
   * symbol table). 54 of 56 NativeIcon variants are mapped (issue
   * Eulogizethesun/tauri#112) — keep this switch in sync with
   * native_icon_to_ohos in muda/src/platform_impl/ohos/mod.rs.
   * person_3 (Everyone) and circle_fill (StatusAvailable) are omitted because
   * their symbols do not exist below API 20; they fall through to `default`
   * → null (no icon) instead of failing the ArkTS build for 5.x-era SDKs.
   * Returns null for unknown strings, which renders as no icon.
   */
  private nativeIconResource(nativeIcon: string): Resource | null {
    switch (nativeIcon) {
      case "sys.symbol.plus":
        return $r("sys.symbol.plus");
      case "sys.symbol.slider_horizontal_2_1":
        return $r("sys.symbol.slider_horizontal_2_1");
      case "sys.symbol.bluetooth":
        return $r("sys.symbol.bluetooth");
      case "sys.symbol.bookmark":
        return $r("sys.symbol.bookmark");
      case "sys.symbol.exclamationmark_triangle":
        return $r("sys.symbol.exclamationmark_triangle");
      case "sys.symbol.paintbrush_pointed":
        return $r("sys.symbol.paintbrush_pointed");
      case "sys.symbol.rectangle_split_3x1":
        return $r("sys.symbol.rectangle_split_3x1");
      case "sys.symbol.monitor_fill":
        return $r("sys.symbol.monitor_fill");
      case "sys.symbol.fullscreen":
        return $r("sys.symbol.fullscreen");
      case "sys.symbol.arrow_down_right_and_arrow_up_left":
        return $r("sys.symbol.arrow_down_right_and_arrow_up_left");
      case "sys.symbol.square_stack_3d":
        return $r("sys.symbol.square_stack_3d");
      case "sys.symbol.folder":
        return $r("sys.symbol.folder");
      case "sys.symbol.flame":
        return $r("sys.symbol.flame");
      case "sys.symbol.folder_badge_eye":
        return $r("sys.symbol.folder_badge_eye");
      case "sys.symbol.link":
        return $r("sys.symbol.link");
      case "sys.symbol.textformat":
        return $r("sys.symbol.textformat");
      case "sys.symbol.chevron_left":
        return $r("sys.symbol.chevron_left");
      case "sys.symbol.chevron_right":
        return $r("sys.symbol.chevron_right");
      case "sys.symbol.house":
        return $r("sys.symbol.house");
      case "sys.symbol.video_fill":
        return $r("sys.symbol.video_fill");
      case "sys.symbol.square_grid_2x2":
        return $r("sys.symbol.square_grid_2x2");
      case "sys.symbol.info_circle":
        return $r("sys.symbol.info_circle");
      case "sys.symbol.nosign":
        return $r("sys.symbol.nosign");
      case "sys.symbol.triangleshape_left":
        return $r("sys.symbol.triangleshape_left");
      case "sys.symbol.list_bullet":
        return $r("sys.symbol.list_bullet");
      case "sys.symbol.ohos_lock":
        return $r("sys.symbol.ohos_lock");
      case "sys.symbol.lock_open":
        return $r("sys.symbol.lock_open");
      case "sys.symbol.minus":
        return $r("sys.symbol.minus");
      case "sys.symbol.checkmark":
        return $r("sys.symbol.checkmark");
      case "sys.symbol.cloud":
        return $r("sys.symbol.cloud");
      case "sys.symbol.rectangle_stack":
        return $r("sys.symbol.rectangle_stack");
      case "sys.symbol.ohos_wifi":
        return $r("sys.symbol.ohos_wifi");
      case "sys.symbol.route":
        return $r("sys.symbol.route");
      case "sys.symbol.gearshape":
        return $r("sys.symbol.gearshape");
      case "sys.symbol.eye":
        return $r("sys.symbol.eye");
      case "sys.symbol.arrow_clockwise":
        return $r("sys.symbol.arrow_clockwise");
      case "sys.symbol.minus_circle":
        return $r("sys.symbol.minus_circle");
      case "sys.symbol.magnifyingglass":
        return $r("sys.symbol.magnifyingglass");
      case "sys.symbol.triangleshape_fill":
        return $r("sys.symbol.triangleshape_fill");
      case "sys.symbol.share":
        return $r("sys.symbol.share");
      case "sys.symbol.play_video":
        return $r("sys.symbol.play_video");
      case "sys.symbol.wand_and_stars":
        return $r("sys.symbol.wand_and_stars");
      case "sys.symbol.circle":
        return $r("sys.symbol.circle");
      case "sys.symbol.circle_lefthalf_inset_filled":
        return $r("sys.symbol.circle_lefthalf_inset_filled");
      case "sys.symbol.xmark_circle":
        return $r("sys.symbol.xmark_circle");
      case "sys.symbol.onehand":
        return $r("sys.symbol.onehand");
      case "sys.symbol.ohos_trash":
        return $r("sys.symbol.ohos_trash");
      case "sys.symbol.trash_fill":
        return $r("sys.symbol.trash_fill");
      case "sys.symbol.person":
        return $r("sys.symbol.person");
      case "sys.symbol.person_badge_checkmark":
        return $r("sys.symbol.person_badge_checkmark");
      case "sys.symbol.person_2":
        return $r("sys.symbol.person_2");
      case "sys.symbol.person_badge_nosign":
        return $r("sys.symbol.person_badge_nosign");
      default:
        return null;
    }
  }

  /**
   * Maps a nativeIcon string to a SymbolGlyphModifier (for MenuItem symbolStartIcon).
   * Status symbols get their macOS-semantic tint (see NATIVE_ICON_FONT_COLOR).
   */
  private nativeIconSymbol(nativeIcon: string): SymbolGlyphModifier | null {
    const resource = this.nativeIconResource(nativeIcon);
    if (!resource) {
      return null;
    }
    const modifier = new SymbolGlyphModifier(resource).fontSize(16);
    const tint = NATIVE_ICON_FONT_COLOR.get(nativeIcon);
    return tint !== undefined
      ? modifier.fontColor([tint])
      : modifier.fontColor([$r("sys.color.icon_primary")]);
  }

  /**
   * Resolves a surface-matched 0x1a-alpha background color for PasteButton so it
   * blends into the active light/dark Menu card surface while satisfying
   * SecurityComponent's minimum alpha (>= 0x1a) and text contrast checks.
   */
  private pasteButtonBackgroundColor(): ResourceColor {
    try {
      const hostContext = this.getUIContext().getHostContext();
      if (hostContext) {
        const cardBg = hostContext.resourceManager.getColorSync(
          $r("sys.color.comp_background_primary").id,
        );
        return ((cardBg & 0x00ffffff) | 0x1a000000) >>> 0;
      }
    } catch (error) {
      hilog.warn(0x1999, "MenuBar", "Cannot resolve menu surface color: %{public}s", String(error));
    }
    return $r("sys.color.comp_background_tertiary");
  }

  // --- Menu builders ---

  @Builder
  RenderStandardMenuItem(item: MenuItemData, data: MenuRenderData) {
    if (item.type === "submenu") {
      MenuItem({
        content: stripMnemonics(item.text ?? ""),
        // ArkUI MenuItemOptions.startIcon only accepts ResourceStr (not PixelMap).
        startIcon: item.icon ? "data:image/png;base64," + item.icon : undefined,
        builder: (): void =>
          this.SubmenuContent({
            items: item.submenuItems ?? [],
            revision: data.revision,
            menubarId: data.menubarId,
          }),
        symbolStartIcon: item.nativeIcon ? this.nativeIconSymbol(item.nativeIcon) : undefined,
      }).enabled(item.enabled ?? true);
    } else if (item.type === "check") {
      MenuItem({
        content: stripMnemonics(item.text ?? ""),
        startIcon: item.icon ? "data:image/png;base64," + item.icon : undefined,
        labelInfo: item.accelerator,
        symbolStartIcon: item.nativeIcon ? this.nativeIconSymbol(item.nativeIcon) : undefined,
      })
        .enabled(item.enabled ?? true)
        .selected(item.checked ?? false)
        .selectIcon(true)
        .onChange((checked: boolean) => {
          item.checked = checked;
          const handler = getMenuClickHandler(this.registryKey());
          if (handler) {
            handler(item);
          }
        });
    } else if (item.type === "icon" && this.iconPixelMaps.has(item.id)) {
      MenuItem() {
        Row() {
          Image(this.iconPixelMaps.get(item.id))
            .width(20)
            .height(20)
            .objectFit(ImageFit.Contain)
            .margin({ right: 8 })
          Text(stripMnemonics(item.text ?? ""))
            .fontSize($r("sys.float.Body_L"))
            .fontWeight(FontWeight.Regular)
            .fontColor($r("sys.color.font_primary"))
            .maxLines(1)
            .textOverflow({ overflow: TextOverflow.Ellipsis })
            .layoutWeight(1)
          if (item.accelerator) {
            Text(item.accelerator)
              .fontSize($r("sys.float.Body_L"))
              .fontWeight(FontWeight.Regular)
              .fontColor($r("sys.color.font_secondary"))
              .margin({ left: 16 });
          }
        }
        .width("100%")
        .constraintSize({ minHeight: $r("sys.float.option_min_height") })
        .padding({
          left: $r("sys.float.padding_level6"),
          right: $r("sys.float.padding_level6"),
        })
        .opacity((item.enabled ?? true) ? 1.0 : $r("sys.float.interactive_disable"))
        .alignItems(VerticalAlign.Center)
      }
      .enabled(item.enabled ?? true)
      .onClick(() => {
        const handler = getMenuClickHandler(this.registryKey());
        if (handler) {
          handler(item);
        }
      });
    } else {
      MenuItem({
        content: stripMnemonics(item.text ?? item.predefinedType ?? ""),
        labelInfo: item.accelerator,
        symbolStartIcon: item.nativeIcon ? this.nativeIconSymbol(item.nativeIcon) : undefined,
      })
        .enabled(item.enabled ?? true)
        .onClick(() => {
          const handler = getMenuClickHandler(this.registryKey());
          hilog.info(
            0x1999,
            "MenuBar",
            "menuItem onClick id=%{public}s windowId=%{public}d handler=%{public}s",
            item.id,
            this.windowId,
            handler ? "found" : "NULL",
          );
          if (handler) {
            handler(item);
          }
        });
    }
  }

  @Builder
  RenderPasteMenuItem(item: MenuItemData) {
    // MenuItem is a focus leaf; a nested button cannot receive keyboard authorization,
    // and MenuItemGroup only allows MenuItem children, so the PasteButton is rendered
    // directly inside Menu. SecurityComponent rejects every click (even real user taps)
    // while any other component covers it, so the accelerator hint must sit beside the
    // button in a Row; overlaying it in a Stack fails the coverage check.
    Row() {
      Column() {
        PasteButton({ text: PasteDescription.PASTE, buttonType: ButtonType.Normal })
          .id(`native-paste-${this.windowId}-${item.id}`)
          .width("100%")
          .height($r("sys.float.option_min_height"))
          .align(Alignment.Start)
          .fontSize($r("sys.float.Body_L"))
          .fontWeight(FontWeight.Regular)
          .fontColor($r("sys.color.font_primary"))
          // Lower alpha values are forced opaque by the security component.
          .backgroundColor(this.pasteButtonBackgroundColor())
          .borderRadius($r("sys.float.inner_border_radius_token"))
          .padding({
            left: $r("sys.float.padding_level6"),
            right: $r("sys.float.padding_level6"),
            top: $r("sys.float.padding_level2"),
            bottom: $r("sys.float.padding_level2"),
          })
          .enabled(item.enabled ?? true)
          .onClick((_event: ClickEvent, result: PasteButtonOnClickResult) => {
            if (result !== PasteButtonOnClickResult.SUCCESS) {
              hilog.warn(
                0x1999,
                "MenuBar",
                "Native paste authorization failed: %{public}d",
                result,
              );
              try {
                this.getUIContext()
                  .getPromptAction()
                  .showToast({ message: "Clipboard access was denied" });
              } catch (error) {
                hilog.warn(0x1999, "MenuBar", "Cannot show paste error: %{public}s", String(error));
              }
              return;
            }
            hilog.info(
              0x1999,
              "MenuBar",
              "native paste authorized id=%{public}s windowId=%{public}d",
              item.id,
              this.windowId,
            );
            this.menuShown = false;
            this.activeDropdownShown = false;
            const handler = getMenuClickHandler(this.registryKey());
            if (handler) {
              handler(item);
            }
          })
      }
      .layoutWeight(1)
      .height($r("sys.float.option_min_height"))
      if (item.accelerator) {
        Text(item.accelerator)
          .fontSize($r("sys.float.Body_L"))
          .fontWeight(FontWeight.Regular)
          .fontColor($r("sys.color.font_secondary"))
          .textAlign(TextAlign.End)
          .margin({ left: 16, right: $r("sys.float.padding_level6") })
          .opacity((item.enabled ?? true) ? 1.0 : $r("sys.float.interactive_disable"))
          .hitTestBehavior(HitTestMode.None);
      }
    }
    .width("100%")
    .height($r("sys.float.option_min_height"))
    .alignItems(VerticalAlign.Center);
  }

  private estimateMenuWidth(items: MenuItemData[]): number {
    let maxWidth = 224;
    for (let i = 0; i < items.length; i++) {
      const item = items[i];
      if (
        item.type === "separator" ||
        (item.type === "predefined" && item.predefinedType === "separator")
      ) {
        continue;
      }
      const label = stripMnemonics(item.text ?? item.predefinedType ?? "");
      let rowWidth = 48;
      if (item.icon || item.nativeIcon || item.type === "check") {
        rowWidth += 28;
      }
      for (let j = 0; j < label.length; j++) {
        rowWidth += label.charCodeAt(j) > 0x7f ? 16 : 9;
      }
      if (item.accelerator) {
        rowWidth += 24 + item.accelerator.length * 8.5;
      }
      if (item.type === "submenu") {
        rowWidth += 24;
      }
      if (rowWidth > maxWidth) {
        maxWidth = rowWidth;
      }
    }
    return Math.min(360, Math.ceil(maxWidth));
  }

  private activeMenuContentItems(): MenuItemData[] {
    if (!this.applicationMenu) {
      return this.menuItems;
    }
    if (this.applicationMenuName === undefined) {
      return this.menubarItems;
    }
    return (
      this.menubarItems.find((item: MenuItemData) => item.text === this.applicationMenuName)
        ?.submenuItems ?? []
    );
  }

  private groupHasPaste(group: MenuItemData[]): boolean {
    for (let i = 0; i < group.length; i++) {
      if (group[i].predefinedType === "paste") {
        return true;
      }
    }
    return false;
  }

  @Builder
  RenderMenuItems(data: MenuRenderData) {
    ForEach(
      this.splitByDivider(data.items),
      (group: MenuItemData[], index: number) => {
        if (!this.groupHasPaste(group)) {
          MenuItemGroup() {
            ForEach(
              group,
              (item: MenuItemData) => {
                this.RenderStandardMenuItem(item, data);
              },
              (item: MenuItemData) => item.id,
            )
          };
        } else {
          if (index > 0) {
            Divider()
              .strokeWidth("1px")
              .color($r("sys.color.comp_divider"))
              .margin({
                left: $r("sys.float.padding_level6"),
                right: $r("sys.float.padding_level6"),
                top: 4,
                bottom: 4,
              });
          }
          ForEach(
            group,
            (item: MenuItemData) => {
              if (item.predefinedType === "paste") {
                this.RenderPasteMenuItem(item);
              } else {
                this.RenderStandardMenuItem(item, data);
              }
            },
            (item: MenuItemData) => item.id,
          );
        }
      },
      (_group: MenuItemData[], index: number) => `${data.revision}:group_${index}`,
    );
  }

  private splitByDivider(items: MenuItemData[]): MenuItemData[][] {
    const groups: MenuItemData[][] = [];
    let current: MenuItemData[] = [];
    for (const item of items) {
      if (
        item.type === "separator" ||
        (item.type === "predefined" && item.predefinedType === "separator")
      ) {
        if (current.length > 0) {
          groups.push(current);
          current = [];
        }
      } else {
        current.push(item);
      }
    }
    if (current.length > 0) {
      groups.push(current);
    }
    return groups;
  }

  @Builder
  SubmenuContent(data: MenuRenderData) {
    Menu() {
      this.RenderMenuItems(data)
    }
    .width(this.estimateMenuWidth(data.items))
    .onKeyPreIme(() => this.isMenuClosing(data.menubarId));
  }

  @Builder
  MenuContent() {
    Menu() {
      this.RenderMenuItems({
        items: this.activeMenuContentItems(),
        revision: this.applicationMenu ? this.menubarRevision : this.popupRevision,
      })
    }
    .width(this.estimateMenuWidth(this.activeMenuContentItems()))
    .id(`native-application-menu-${this.windowId}`)
    .focusable(true)
    .onKeyPreIme(() => this.isMenuClosing());
  }

  @Builder
  MenuBarRow() {
    Scroll() {
      Row({ space: 2 }) {
        ForEach(
          this.menubarItems.map((item: MenuItemData) => item.id),
          (itemId: string) => {
            Row() {
              if (this.getMenubarItem(itemId)?.icon && this.iconPixelMaps.has(itemId)) {
                Image(this.iconPixelMaps.get(itemId))
                  .width(16)
                  .height(16)
                  .objectFit(ImageFit.Contain)
                  .margin({ right: 4 });
              } else if (this.nativeIconResource(this.getMenubarItem(itemId)?.nativeIcon ?? "")) {
                // Top-level nativeIcon: render as a system symbol, mirroring the
                // Image branch above (submenu icon and nativeIcon are mutually exclusive)
                SymbolGlyph(
                  this.nativeIconResource(
                    this.getMenubarItem(itemId)?.nativeIcon ?? "",
                  ) as Resource,
                )
                  .fontSize(16)
                  .fontColor([
                    NATIVE_ICON_FONT_COLOR.get(this.getMenubarItem(itemId)?.nativeIcon ?? "") ??
                      $r("sys.color.icon_primary"),
                  ])
                  .margin({ right: 4 });
              }
              Text(stripMnemonics(this.getMenubarItem(itemId)?.text ?? ""))
                .fontSize($r("sys.float.Body_M"))
                .fontColor($r("sys.color.font_primary"))
                .maxLines(1)
            }
            .padding({ left: 10, right: 10, top: 5, bottom: 5 })
            .borderRadius($r("sys.float.corner_radius_level2"))
            .enabled(this.getMenubarItem(itemId)?.enabled ?? true)
            .opacity(
              (this.getMenubarItem(itemId)?.enabled ?? true)
                ? 1.0
                : $r("sys.float.interactive_disable"),
            )
            .backgroundColor(
              this.activeDropdownId === itemId
                ? $r("sys.color.interactive_pressed")
                : this.hoveredItemId === itemId
                  ? $r("sys.color.interactive_hover")
                  : Color.Transparent,
            )
            .onAreaChange((_oldArea: Area, area: Area) => {
              this.menubarItemAreas.set(itemId, area);
            })
            .onTouch((event: TouchEvent) => {
              if (event.type === TouchType.Down) {
                this.headingPressId = itemId;
                this.headingPressAt = event.timestamp;
              } else if (event.type === TouchType.Cancel) {
                this.headingPressId = "";
              }
            })
            .onMouse((event: MouseEvent) => {
              if (event.action === MouseAction.Press) {
                this.headingPressId = itemId;
                this.headingPressAt = event.timestamp;
              }
            })
            .onClick((event: ClickEvent) => {
              // Native dismissal can finish before its triggering press reaches the anchor.
              // Compare that press with dismissal so a later, separate press can still reopen.
              const pressedDuringDismissal =
                this.headingPressId === itemId &&
                this.headingPressAt > 0 &&
                this.headingPressAt <= this.dismissedDropdownAt &&
                (event.source === SourceType.Mouse || event.source === SourceType.TouchScreen);
              const dismissedByPress =
                pressedDuringDismissal && this.dismissedDropdownId === itemId;
              this.headingPressId = "";
              hilog.info(
                0x1999,
                "MenuBar",
                "dropdown onClick id=%{public}s prevShown=%{public}s prevActive=%{public}s",
                itemId,
                this.activeDropdownShown,
                this.activeDropdownId,
              );
              if (
                (this.activeDropdownShown && this.activeDropdownId === itemId) ||
                dismissedByPress
              ) {
                this.activeDropdownShown = false;
                this.activeDropdownId = "";
                return;
              }
              // Validation covers the whole menubar and requires the application's focus.
              // Switching an open menu must retain that snapshot while ArkUI owns focus.
              if (!this.activeDropdownShown && !pressedDuringDismissal) {
                notifyMenuWillOpen(this.windowId, this.registryKey());
              }
              this.activeDropdownId = itemId;
              this.activeDropdownShown = true;
            })
            .onHover((isHover: boolean) => {
              if (isHover) {
                this.hoveredItemId = itemId;
                this.switchMenubarOnHover(itemId);
              } else if (this.hoveredItemId === itemId) {
                this.hoveredItemId = "";
              }
            })
            .bindMenu(
              this.activeDropdownShown && this.activeDropdownId === itemId,
              this.MenubarDropdownContent(itemId),
              {
                // Keep title dropdowns in their owning window to retain native content focus.
                showInSubWindow: false,
                transition: TransitionEffect.IDENTITY.animation({ duration: 0 }),
                aboutToAppear: () => this.observeDropdownMouse(itemId),
                onAppear: () => {
                  this.observeDropdownMouse(itemId);
                  this.focusDropdown(itemId);
                },
                aboutToDisappear: () => {
                  this.releaseDropdownMouse(itemId);
                  hilog.info(
                    0x1999,
                    "MenuBar",
                    "aboutToDisappear activeId=%{public}s",
                    this.activeDropdownId,
                  );
                  if (this.activeDropdownId === itemId) {
                    this.dismissedDropdownId = itemId;
                    this.dismissedDropdownAt = systemDateTime.getUptime(
                      systemDateTime.TimeType.ACTIVE,
                      true,
                    );
                    this.activeDropdownShown = false;
                  }
                },
                onDisappear: () => {
                  if (!this.activeDropdownShown && this.activeDropdownId === itemId) {
                    this.activeDropdownId = "";
                  }
                },
              },
            )
            .focusable(false);
          },
          (itemId: string) => itemId,
        )
      }
      .padding({ left: 8, right: 8, top: 4, bottom: 4 })
      .constraintSize({ minHeight: 36 })
      .alignItems(VerticalAlign.Center)
    }
    .width("100%")
    .scrollable(ScrollDirection.Horizontal)
    .scrollBar(BarState.Off)
    .align(Alignment.Start)
    .backgroundColor($r("sys.color.container_modal_background"))
    .border({ width: { bottom: "1px" }, color: $r("sys.color.comp_divider") })
    .focusable(false);
  }

  private switchMenubarOnHover(itemId: string): void {
    const item = this.getMenubarItem(itemId);
    if (
      this.activeDropdownShown &&
      this.activeDropdownId !== itemId &&
      item &&
      item.enabled !== false
    ) {
      // Opening already validated the full menubar before native menu focus took over.
      this.activeDropdownId = itemId;
    }
  }

  private observeDropdownMouse(itemId: string): void {
    if (
      !this.activeDropdownShown ||
      this.activeDropdownId !== itemId ||
      this.dropdownMouseNodes.has(itemId)
    ) {
      return;
    }
    // The in-window menu wrapper covers the titles and intercepts their hover
    // events. Listen on this dropdown's own wrapper using the public node API;
    // its normal outside-click and keyboard dismissal remain in control.
    let node = this.getUIContext().getFrameNodeById(this.dropdownNodeId(itemId));
    while (node && node.getNodeType() !== "MenuWrapper") {
      node = node.getParent();
    }
    if (node) {
      node.commonEvent.setOnMouse((event: MouseEvent) => this.handleDropdownMouse(event));
      this.dropdownMouseNodes.set(itemId, node);
    }
  }

  private releaseDropdownMouse(itemId: string): void {
    try {
      this.dropdownMouseNodes.get(itemId)?.commonEvent.setOnMouse(undefined);
    } catch (error) {
      hilog.warn(0x1999, "MenuBar", "release dropdown mouse failed: %{public}s", String(error));
    }
    this.dropdownMouseNodes.delete(itemId);
  }

  private dropdownNodeId(itemId: string): string {
    return `ability-menubar-${this.windowId}-${itemId}`;
  }

  private handleDropdownMouse(event: MouseEvent): void {
    if (event.action !== MouseAction.Move) {
      return;
    }
    for (const item of this.menubarItems) {
      const area = this.menubarItemAreas.get(item.id);
      if (
        area &&
        event.windowX >= Number(area.globalPosition.x) &&
        event.windowX < Number(area.globalPosition.x) + Number(area.width) &&
        event.windowY >= Number(area.globalPosition.y) &&
        event.windowY < Number(area.globalPosition.y) + Number(area.height)
      ) {
        this.switchMenubarOnHover(item.id);
        return;
      }
    }
  }

  @Builder
  MenubarDropdownContent(itemId: string) {
    Menu() {
      // Object-literal reference passing keeps an already-open popup reactive.
      this.RenderMenuItems({
        items: this.getMenubarItem(itemId)?.submenuItems ?? [],
        revision: this.menubarRevision,
        menubarId: itemId,
      })
    }
    .width(this.estimateMenuWidth(this.getMenubarItem(itemId)?.submenuItems ?? []))
    .id(this.dropdownNodeId(itemId))
    .focusable(true)
    .onKeyPreIme(() => this.isMenuClosing(itemId));
  }

  private isMenuClosing(menubarId?: string): boolean {
    // ArkUI can deliver queued keys before removing a dismissed popup's focus.
    // Consume them before MenuItem handles Space/Enter; a click that initiated
    // dismissal must still reach its normal onClick callback.
    return menubarId === undefined
      ? !this.menuShown
      : !this.activeDropdownShown || this.activeDropdownId !== menubarId;
  }

  private restorePopupFocus(clearTarget: boolean): void {
    if (this.menuShown || this.restoreFocusId === undefined) {
      return;
    }
    const restoreFocusId = this.restoreFocusId;
    if (clearTarget) {
      this.restoreFocusId = undefined;
    }
    // Window activation arrives after queued keys. Restore the content's node
    // focus in the dismissal callback instead of waiting for that notification.
    try {
      this.getUIContext().getFocusController().requestFocus(restoreFocusId);
    } catch (error) {
      hilog.warn(0x1999, "MenuBar", "Cannot restore native menu focus: %{public}s", String(error));
    }
  }

  private focusDropdown(itemId: string): void {
    if (!this.activeDropdownShown || this.activeDropdownId !== itemId) {
      return;
    }
    // Wait for the native popup window to become focusable, including when
    // switching headings while the previous popup is still disappearing.
    try {
      this.getUIContext().getFocusController().requestFocus(this.dropdownNodeId(itemId));
    } catch (error) {
      hilog.warn(0x1999, "MenuBar", "Cannot focus native menu: %{public}s", String(error));
    }
  }

  private getMenubarItem(itemId: string): MenuItemData | null {
    for (const item of this.menubarItems) {
      if (item.id === itemId) {
        return item;
      }
    }
    return null;
  }

  // --- Lifecycle ---

  private showMenuPopup(x: number, y: number): void {
    this.restoreFocusId = undefined;
    this.applicationMenu = false;
    this.commandMenu = false;
    this.menuX = x;
    this.menuY = y;
    // Close first, then reopen to re-trigger bindMenu.
    this.menuShown = false;
    setTimeout(() => {
      this.menuShown = true;
    }, 0);
  }

  aboutToAppear(): void {
    if (!this.menuKey) {
      // Direct embeddings and legacy builders still belong to their actual window.
      this.hostMenuKey = menuKeyForWindow(window.findWindow(this.getUIContext().getWindowName()));
      this.acceleratorMatcher = getAcceleratorMatcher(this.hostMenuKey);
    }
    // Register callback for this window's menu data (MW-5)
    const windowKey = this.registryKey();
    menubarVisibilityTracker.set(this.registryKey(), this.menubarVisible);
    this.menuCallback = {
      onMenubarJson: (json: string) => {
        if (this.menubarJson === json) {
          // A structured update may have replaced the last JSON-backed state.
          this.onMenubarJsonChange();
        } else {
          this.menubarJson = json;
        }
      },
      onMenubarItems: (items: MenuItemData[]) => {
        this.setMenubarItems(items);
      },
      onMenubarVisible: (visible: boolean) => {
        this.menubarVisible = visible;
        menubarVisibilityTracker.set(this.registryKey(), visible);
      },
      onMenuPopup: (json: string, x: number, y: number) => {
        hilog.info(
          0x1999,
          "MenuBar",
          "onMenuPopup windowId=%{public}d x=%{public}d y=%{public}d jsonLen=%{public}d",
          this.windowId,
          x,
          y,
          json.length,
        );
        if (this.menuJson === json) {
          this.onMenuJsonChange();
        } else {
          this.menuJson = json;
        }
        this.showMenuPopup(x, y);
      },
      onMenuPopupItems: (items: MenuItemData[], x: number, y: number) => {
        this.setPopupItems(items);
        this.showMenuPopup(x, y);
      },
      onMenuShown: (shown: boolean) => {
        this.menuShown = shown;
      },
      onMenuCommands: (items: MenuItemData[], x: number, y: number, restoreFocusId?: string) => {
        this.restoreFocusId = restoreFocusId;
        this.applicationMenu = false;
        this.commandMenu = true;
        this.popupIconIds.clear();
        this.cleanupStaleIcons();
        this.menuItems = items;
        this.popupRevision++;
        this.menuX = x;
        this.menuY = y;
        this.menuShown = true;
      },
      onApplicationMenu: (
        menuName: string | undefined,
        x: number,
        y: number,
        restoreFocusId?: string,
      ) => {
        if (
          this.menubarItems.length === 0 ||
          (menuName !== undefined &&
            !this.menubarItems.some((item: MenuItemData) => item.text === menuName))
        ) {
          throw new Error(`Application menu '${menuName ?? "all"}' is not available`);
        }
        notifyMenuWillOpen(this.windowId, this.registryKey());
        this.restoreFocusId = restoreFocusId;
        this.applicationMenu = true;
        this.commandMenu = false;
        this.applicationMenuName = menuName;
        this.menuX = x;
        this.menuY = y;
        this.menuShown = true;
      },
    };
    registerMenuDataCallback(windowKey, this.menuCallback);
  }

  aboutToDisappear(): void {
    this.restoreFocusId = undefined;
    for (const itemId of this.dropdownMouseNodes.keys()) {
      this.releaseDropdownMouse(itemId);
    }
    this.menubarItemAreas.clear();
    // Unregister callback and handlers for this window
    const windowKey = this.registryKey();
    if (this.menuCallback && unregisterMenuDataCallback(windowKey, this.menuCallback)) {
      unregisterAcceleratorMatcher(windowKey);
      menubarVisibilityTracker.delete(windowKey);
    }
    this.menuCallback = undefined;

    // Release all icon PixelMaps
    for (const pm of this.iconPixelMaps.values()) {
      pm.release();
    }
    this.iconPixelMaps.clear();
    this.popupIconIds.clear();
    this.menubarIconIds.clear();
  }

  private popupOptions(): ContextMenuOptions {
    return {
      // offset alone is adjusted by native placement and can snap to the origin after maximizing.
      anchorPosition: deviceInfo.sdkApiVersion >= 20 ? { x: this.menuX, y: this.menuY } : undefined,
      offset: deviceInfo.sdkApiVersion >= 20 ? undefined : { x: this.menuX, y: this.menuY },
      // Otherwise the dismissing press reaches the application's trigger and reopens the menu.
      modalMode:
        deviceInfo.sdkApiVersion >= 20
          ? this.applicationMenu || this.commandMenu
            ? ModalMode.TARGET_WINDOW
            : ModalMode.AUTO
          : undefined,
      transition: TransitionEffect.IDENTITY.animation({ duration: 0 }),
      onAppear: () => {
        if (!this.menuShown) {
          return;
        }
        try {
          this.getUIContext()
            .getFocusController()
            .requestFocus(`native-application-menu-${this.windowId}`);
        } catch (error) {
          hilog.warn(
            0x1999,
            "MenuBar",
            "Cannot focus native application menu: %{public}s",
            String(error),
          );
        }
      },
      aboutToDisappear: () => {
        this.menuShown = false;
        this.restorePopupFocus(false);
      },
      onDisappear: () => {
        this.restorePopupFocus(true);
      },
    };
  }

  private applicationPopupOptions(): MenuOptions {
    const options: MenuOptions = this.popupOptions();
    options.showInSubWindow = false;
    return options;
  }

  // --- Build ---

  build() {
    Column() {
      // Menubar row
      if (this.showMenuBar && this.menubarItems.length > 0 && this.menubarVisible) {
        this.MenuBarRow();
      }

      if (this.applicationMenu || this.commandMenu) {
        // These menus belong to the content window. A native context-menu
        // subwindow keeps receiving keys after its closing callback has run.
        Column()
          .width(1)
          .height(1)
          .position({ x: 0, y: 0 })
          .bindMenu(this.menuShown, this.MenuContent, this.applicationPopupOptions())
          .focusable(false);
      } else {
        // Cross-window context menus need bindContextMenu for reliable item clicks.
        Column()
          .width(1)
          .height(1)
          .position({ x: 0, y: 0 })
          .bindContextMenu(this.menuShown, this.MenuContent, this.popupOptions())
          .focusable(false);
      }
    }
    .width("100%")
    .height(this.showMenuBar && this.menubarVisible && this.menubarItems.length > 0 ? undefined : 0)
    .focusable(false);
  }
}
