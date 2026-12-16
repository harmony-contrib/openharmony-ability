import { deviceInfo } from "@kit.BasicServicesKit";
import { hilog } from "@kit.PerformanceAnalysisKit";
import { DOMAIN } from "@ohos-rs/ability";
import {
  menuGroupHasPaste,
  MenuIconCache,
  nativeIconSymbol,
  splitMenuByDivider,
} from "./MenuIconCache";
import { MenuItemData } from "./menu_types";
import { getMenuClickHandler } from "./MenuWindowRegistry";
import { stripMnemonics } from "./mnemonic";

export interface MenuItemsRenderParams {
  items: MenuItemData[];
  revision: number;
  menubarId?: string;
  parentPath: string[];
  windowId: number;
  registryKey: string;
  icons: MenuIconCache;
  pasteBgColor: ResourceColor;
  onPasteDismiss: () => void;
  onPasteDenied: () => void;
  onKeyPreIme: (menubarId?: string) => boolean;
  buildSubmenu: (pathIds: string[], menubarId?: string) => void;
}

interface SingleMenuItemParams {
  item: MenuItemData;
  data: MenuItemsRenderParams;
}

function hasCustomMenuIcon(item: MenuItemData, icons: MenuIconCache): boolean {
  return item.icon instanceof Uint8Array && item.icon.byteLength > 0 && icons.has(item.id);
}

function submenuStartIconUri(item: MenuItemData, icons: MenuIconCache): string | undefined {
  return hasCustomMenuIcon(item, icons) ? icons.getUri(item.id) : undefined;
}

@Builder
function renderStandardMenuItem(params: SingleMenuItemParams) {
  if (params.item.type === "submenu") {
    if (hasCustomMenuIcon(params.item, params.data.icons) && deviceInfo.sdkApiVersion >= 26) {
      MenuItem() {
        Row() {
          Image(params.data.icons.get(params.item.id))
            .width(20)
            .height(20)
            .objectFit(ImageFit.Contain)
            .margin({ right: 8 })
          Text(stripMnemonics(params.item.text ?? ""))
            .fontSize($r("sys.float.Body_L"))
            .fontWeight(FontWeight.Regular)
            .fontColor($r("sys.color.font_primary"))
            .maxLines(1)
            .textOverflow({ overflow: TextOverflow.Ellipsis })
            .layoutWeight(1)
          SymbolGlyph($r("sys.symbol.chevron_right"))
            .fontSize(16)
            .fontColor([$r("sys.color.icon_secondary")])
            .margin({ left: 8 })
        }
        .width("100%")
        .constraintSize({ minHeight: $r("sys.float.option_min_height") })
        .padding({
          left: $r("sys.float.padding_level6"),
          right: $r("sys.float.padding_level6"),
        })
        .opacity((params.item.enabled ?? true) ? 1.0 : $r("sys.float.interactive_disable"))
        .alignItems(VerticalAlign.Center)
      }
      .subMenuBuilder((): void => {
        params.data.buildSubmenu(
          [...params.data.parentPath, params.item.id],
          params.data.menubarId,
        );
      })
      .enabled(params.item.enabled ?? true);
    } else {
      MenuItem({
        content: stripMnemonics(params.item.text ?? ""),
        startIcon: submenuStartIconUri(params.item, params.data.icons),
        builder: (): void => {
          params.data.buildSubmenu(
            [...params.data.parentPath, params.item.id],
            params.data.menubarId,
          );
        },
        symbolStartIcon:
          submenuStartIconUri(params.item, params.data.icons) === undefined &&
          params.item.nativeIcon
            ? nativeIconSymbol(params.item.nativeIcon)
            : undefined,
      }).enabled(params.item.enabled ?? true);
    }
  } else if (
    params.item.type === "check" &&
    params.item.icon instanceof Uint8Array &&
    params.item.icon.byteLength > 0 &&
    params.data.icons.has(params.item.id)
  ) {
    MenuItem() {
      Row() {
        Image(params.data.icons.get(params.item.id))
          .width(20)
          .height(20)
          .objectFit(ImageFit.Contain)
          .margin({ right: 8 })
        Text(stripMnemonics(params.item.text ?? ""))
          .fontSize($r("sys.float.Body_L"))
          .fontWeight(FontWeight.Regular)
          .fontColor($r("sys.color.font_primary"))
          .maxLines(1)
          .textOverflow({ overflow: TextOverflow.Ellipsis })
          .layoutWeight(1)
        if (params.item.accelerator) {
          Text(params.item.accelerator)
            .fontSize($r("sys.float.Body_L"))
            .fontWeight(FontWeight.Regular)
            .fontColor($r("sys.color.font_secondary"))
            .margin({ left: 16 });
        }
        if (params.item.checked) {
          SymbolGlyph($r("sys.symbol.checkmark"))
            .fontSize(16)
            .fontColor([$r("sys.color.icon_primary")])
            .margin({ left: 8 });
        }
      }
      .width("100%")
      .constraintSize({ minHeight: $r("sys.float.option_min_height") })
      .padding({
        left: $r("sys.float.padding_level6"),
        right: $r("sys.float.padding_level6"),
      })
      .opacity((params.item.enabled ?? true) ? 1.0 : $r("sys.float.interactive_disable"))
      .alignItems(VerticalAlign.Center)
    }
    .enabled(params.item.enabled ?? true)
    .onClick((): void => {
      params.item.checked = !(params.item.checked ?? false);
      const handler = getMenuClickHandler(params.data.registryKey);
      if (handler) {
        handler(params.item);
      }
    });
  } else if (params.item.type === "check") {
    MenuItem({
      content: stripMnemonics(params.item.text ?? ""),
      labelInfo: params.item.accelerator,
      symbolStartIcon: params.item.nativeIcon
        ? nativeIconSymbol(params.item.nativeIcon)
        : undefined,
    })
      .enabled(params.item.enabled ?? true)
      .selected(params.item.checked ?? false)
      .selectIcon(true)
      .onChange((checked: boolean): void => {
        params.item.checked = checked;
        const handler = getMenuClickHandler(params.data.registryKey);
        if (handler) {
          handler(params.item);
        }
      });
  } else if (
    (params.item.type === "icon" || params.item.type === "item") &&
    params.item.icon instanceof Uint8Array &&
    params.item.icon.byteLength > 0 &&
    params.data.icons.has(params.item.id)
  ) {
    MenuItem() {
      Row() {
        Image(params.data.icons.get(params.item.id))
          .width(20)
          .height(20)
          .objectFit(ImageFit.Contain)
          .margin({ right: 8 })
        Text(stripMnemonics(params.item.text ?? ""))
          .fontSize($r("sys.float.Body_L"))
          .fontWeight(FontWeight.Regular)
          .fontColor($r("sys.color.font_primary"))
          .maxLines(1)
          .textOverflow({ overflow: TextOverflow.Ellipsis })
          .layoutWeight(1)
        if (params.item.accelerator) {
          Text(params.item.accelerator)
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
      .opacity((params.item.enabled ?? true) ? 1.0 : $r("sys.float.interactive_disable"))
      .alignItems(VerticalAlign.Center)
    }
    .enabled(params.item.enabled ?? true)
    .onClick((): void => {
      const handler = getMenuClickHandler(params.data.registryKey);
      if (handler) {
        handler(params.item);
      }
    });
  } else {
    MenuItem({
      content: stripMnemonics(params.item.text ?? params.item.predefinedType ?? ""),
      labelInfo: params.item.accelerator,
      symbolStartIcon: params.item.nativeIcon
        ? nativeIconSymbol(params.item.nativeIcon)
        : undefined,
    })
      .enabled(params.item.enabled ?? true)
      .onClick((): void => {
        const handler = getMenuClickHandler(params.data.registryKey);
        hilog.info(
          DOMAIN,
          "MenuBar",
          "menuItem onClick id=%{public}s windowId=%{public}d handler=%{public}s",
          params.item.id,
          params.data.windowId,
          handler ? "found" : "NULL",
        );
        if (handler) {
          handler(params.item);
        }
      });
  }
}

@Builder
function renderPasteMenuItem(params: SingleMenuItemParams) {
  // MenuItem is a focus leaf; a nested button cannot receive keyboard authorization,
  // and MenuItemGroup only allows MenuItem children, so the PasteButton is rendered
  // directly inside Menu. SecurityComponent rejects every click (even real user taps)
  // while any other component covers it, so the accelerator hint must sit beside the
  // button in a Row; overlaying it in a Stack fails the coverage check.
  Row() {
    Column() {
      PasteButton({ text: PasteDescription.PASTE, buttonType: ButtonType.Normal })
        .id(`native-paste-${params.data.windowId}-${params.item.id}`)
        .width("100%")
        .height($r("sys.float.option_min_height"))
        .align(Alignment.Start)
        .fontSize($r("sys.float.Body_L"))
        .fontWeight(FontWeight.Regular)
        .fontColor($r("sys.color.font_primary"))
        // Lower alpha values are forced opaque by the security component.
        .backgroundColor(params.data.pasteBgColor)
        .borderRadius($r("sys.float.inner_border_radius_token"))
        .padding({
          left: $r("sys.float.padding_level6"),
          right: $r("sys.float.padding_level6"),
          top: $r("sys.float.padding_level2"),
          bottom: $r("sys.float.padding_level2"),
        })
        .enabled(params.item.enabled ?? true)
        .onClick((_event: ClickEvent, result: PasteButtonOnClickResult): void => {
          if (result !== PasteButtonOnClickResult.SUCCESS) {
            hilog.warn(DOMAIN, "MenuBar", "Native paste authorization failed: %{public}d", result);
            params.data.onPasteDenied();
            return;
          }
          hilog.info(
            DOMAIN,
            "MenuBar",
            "native paste authorized id=%{public}s windowId=%{public}d",
            params.item.id,
            params.data.windowId,
          );
          params.data.onPasteDismiss();
          const handler = getMenuClickHandler(params.data.registryKey);
          if (handler) {
            handler(params.item);
          }
        })
    }
    .layoutWeight(1)
    .height($r("sys.float.option_min_height"))
    if (params.item.accelerator) {
      Text(params.item.accelerator)
        .fontSize($r("sys.float.Body_L"))
        .fontWeight(FontWeight.Regular)
        .fontColor($r("sys.color.font_secondary"))
        .textAlign(TextAlign.End)
        .margin({ left: 16, right: $r("sys.float.padding_level6") })
        .opacity((params.item.enabled ?? true) ? 1.0 : $r("sys.float.interactive_disable"))
        .hitTestBehavior(HitTestMode.None);
    }
  }
  .width("100%")
  .height($r("sys.float.option_min_height"))
  .alignItems(VerticalAlign.Center);
}
@Builder
export function renderMenuItems(data: MenuItemsRenderParams) {
  ForEach(
    splitMenuByDivider(data.items),
    (group: MenuItemData[], index: number) => {
      if (!menuGroupHasPaste(group)) {
        MenuItemGroup() {
          ForEach(
            group,
            (item: MenuItemData) => {
              renderStandardMenuItem({ item, data });
            },
            (item: MenuItemData): string => item.id,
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
              renderPasteMenuItem({ item, data });
            } else {
              renderStandardMenuItem({ item, data });
            }
          },
          (item: MenuItemData): string => item.id,
        );
      }
    },
    (_group: MenuItemData[], index: number): string => `${data.revision}:group_${index}`,
  );
}
