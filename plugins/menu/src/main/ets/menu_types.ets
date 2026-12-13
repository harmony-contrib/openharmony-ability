/**
 * Menu module type definitions
 */

export interface MenuItemData {
  id: string;
  type: "item" | "separator" | "submenu" | "predefined" | "check" | "icon";
  text?: string;
  enabled?: boolean;
  accelerator?: string;
  // Preserve the visible label while the native renderer handles key context,
  // performability, and protocol fallback. Missing/false keeps native matching.
  acceleratorDisplayOnly?: boolean;
  predefinedType?: PredefinedType;
  checked?: boolean;
  icon?: Uint8Array;
  nativeIcon?: string;
  submenuItems?: MenuItemData[];
  aboutMetadata?: AboutMetadataData;
}

export interface AboutMetadataData {
  name?: string;
  version?: string;
  shortVersion?: string;
  authors?: string[];
  comments?: string;
  copyright?: string;
  license?: string;
  website?: string;
}

/**
 * Predefined menu item types, which will be translated to system default menu items with
 * corresponding actions.
 */
export type PredefinedType =
  | "separator"
  | "copy"
  | "cut"
  | "paste"
  | "selectAll"
  | "undo"
  | "redo"
  | "minimize"
  | "maximize"
  | "fullscreen"
  | "recover"
  | "restore"
  | "destroyWindow"
  | "close"
  | "quit"
  | "about"
  | "hide"
  | "hideOthers"
  | "showAll"
  | "services"
  | "bringAllToFront"
  | "none";
