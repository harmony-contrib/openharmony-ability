import { SymbolGlyphModifier } from "@kit.ArkUI";
import { deviceInfo } from "@kit.BasicServicesKit";
import { fileIo, fileUri } from "@kit.CoreFileKit";
import { image } from "@kit.ImageKit";
import { hilog } from "@kit.PerformanceAnalysisKit";
import { DOMAIN } from "@ohos-rs/ability";
import { MenuItemData } from "./menu_types";
import { stripMnemonics } from "./mnemonic";

interface CachedIconFile {
  path: string;
  uri: string;
}

let nextIconFileSeq = 0;

/**
 * Single-menu scoped cache of decoded `PixelMap` icons (plus temporary `file://`
 * URIs for submenu `startIcon` on API < 26 where `MenuItem.subMenuBuilder` is unavailable).
 * Releases superseded and disposed `PixelMap`s and temp files deterministically.
 */
export class MenuIconCache {
  private readonly iconPixelMaps: Map<string, image.PixelMap> = new Map();
  private readonly iconFiles: Map<string, CachedIconFile> = new Map();

  updateIcons(items: MenuItemData[], tempDir?: string): void {
    const liveIds = new Set<string>();
    this.collectIconIds(items, liveIds);
    this.prepareIcons(items, tempDir);
    this.cleanupStaleIcons(liveIds);
  }

  clear(): void {
    this.releaseAll();
  }

  has(id: string): boolean {
    return this.iconPixelMaps.has(id);
  }

  get(id: string): image.PixelMap | undefined {
    return this.iconPixelMaps.get(id);
  }

  getUri(id: string): string | undefined {
    return this.iconFiles.get(id)?.uri;
  }

  releaseAll(): void {
    for (const pm of this.iconPixelMaps.values()) {
      try {
        pm.release();
      } catch {}
    }
    this.iconPixelMaps.clear();
    for (const entry of this.iconFiles.values()) {
      try {
        fileIo.unlinkSync(entry.path);
      } catch {}
    }
    this.iconFiles.clear();
  }

  private releaseIcon(id: string): void {
    try {
      this.iconPixelMaps.get(id)?.release();
    } catch {}
    this.iconPixelMaps.delete(id);
    this.releaseIconFile(id);
  }

  private releaseIconFile(id: string): void {
    const entry = this.iconFiles.get(id);
    if (entry) {
      this.iconFiles.delete(id);
      try {
        fileIo.unlinkSync(entry.path);
      } catch {}
    }
  }

  private writeSubmenuIconFile(id: string, bytes: Uint8Array, tempDir: string): void {
    const filePath = `${tempDir}/menu_icon_${Date.now()}_${nextIconFileSeq++}.png`;
    let file: fileIo.File | undefined = undefined;
    let cached = false;
    try {
      file = fileIo.openSync(
        filePath,
        fileIo.OpenMode.READ_WRITE | fileIo.OpenMode.CREATE | fileIo.OpenMode.TRUNC,
      );
      const count = fileIo.writeSync(file.fd, bytes.buffer as ArrayBuffer);
      if (count !== bytes.byteLength) {
        throw new Error(`Incomplete menu icon write: ${count} of ${bytes.byteLength} bytes`);
      }
      const openedFile = file;
      file = undefined;
      fileIo.closeSync(openedFile);
      const uri = fileUri.getUriFromPath(filePath);
      if (uri) {
        this.iconFiles.set(id, { path: filePath, uri });
        cached = true;
      }
    } catch (error) {
      hilog.warn(
        DOMAIN,
        "MenuBar",
        "writeSubmenuIconFile failed for %{public}s: %{public}s",
        id,
        String(error),
      );
    } finally {
      if (file !== undefined) {
        try {
          fileIo.closeSync(file);
        } catch {}
      }
      if (!cached) {
        try {
          fileIo.unlinkSync(filePath);
        } catch {}
      }
    }
  }

  private prepareIcons(items: MenuItemData[], tempDir?: string): void {
    const queue: MenuItemData[] = [...items];
    while (queue.length > 0) {
      const item = queue.shift()!;
      if (item.icon instanceof Uint8Array && item.icon.byteLength > 0) {
        let imageSource: image.ImageSource | undefined;
        try {
          const bytes = new Uint8Array(item.icon.byteLength);
          bytes.set(item.icon);
          imageSource = image.createImageSource(bytes.buffer as ArrayBuffer);
          const pixelMap = imageSource.createPixelMapSync();
          this.releaseIcon(item.id);
          this.iconPixelMaps.set(item.id, pixelMap);
          if (deviceInfo.sdkApiVersion < 26 && item.type === "submenu" && tempDir) {
            this.writeSubmenuIconFile(item.id, bytes, tempDir);
          }
        } catch (error) {
          this.releaseIcon(item.id);
          hilog.warn(
            DOMAIN,
            "MenuBar",
            "prepareIcons failed for %{public}s: %{public}s",
            item.id,
            String(error),
          );
        } finally {
          try {
            imageSource?.release();
          } catch {}
        }
      }
      if (item.submenuItems) {
        queue.push(...item.submenuItems);
      }
    }
  }

  private cleanupStaleIcons(liveIds: Set<string>): void {
    for (const id of Array.from(this.iconPixelMaps.keys())) {
      if (!liveIds.has(id)) {
        this.releaseIcon(id);
      }
    }
    for (const id of Array.from(this.iconFiles.keys())) {
      if (!liveIds.has(id)) {
        this.releaseIconFile(id);
      }
    }
  }

  private collectIconIds(items: MenuItemData[], ids: Set<string>): void {
    const queue: MenuItemData[] = [...items];
    while (queue.length > 0) {
      const item = queue.shift()!;
      if (item.icon instanceof Uint8Array && item.icon.byteLength > 0) {
        ids.add(item.id);
      }
      if (item.submenuItems) {
        queue.push(...item.submenuItems);
      }
    }
  }
}

/**
 * Maps a `nativeIcon` string (e.g. `"sys.symbol.ohos_star"`) to a raw symbol `Resource`.
 * `$r()` requires compile-time string literals, so known API 12+ symbols are dispatched via switch.
 */
export function nativeIconResource(nativeIcon: string): Resource | null {
  switch (nativeIcon) {
    case "sys.symbol.ohos_star":
      return $r("sys.symbol.ohos_star");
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
 * Returns the foreground tint color for a `nativeIcon` symbol.
 */
export function nativeIconColor(nativeIcon: string): ResourceColor {
  switch (nativeIcon) {
    case "sys.symbol.circle_lefthalf_inset_filled":
      return "#FFCC00";
    case "sys.symbol.xmark_circle":
      return "#FF3B30";
    default:
      return $r("sys.color.icon_primary");
  }
}

/**
 * Maps a `nativeIcon` string to a `SymbolGlyphModifier` for `MenuItem.symbolStartIcon`.
 */
export function nativeIconSymbol(nativeIcon: string): SymbolGlyphModifier | null {
  const resource = nativeIconResource(nativeIcon);
  return resource
    ? new SymbolGlyphModifier(resource).fontSize(16).fontColor([nativeIconColor(nativeIcon)])
    : null;
}

export function estimateMenuWidth(items: MenuItemData[]): number {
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

export function splitMenuByDivider(items: MenuItemData[]): MenuItemData[][] {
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

export function menuGroupHasPaste(group: MenuItemData[]): boolean {
  for (let i = 0; i < group.length; i++) {
    if (group[i].predefinedType === "paste") {
      return true;
    }
  }
  return false;
}
