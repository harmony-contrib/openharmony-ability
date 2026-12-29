import common from "@ohos.app.ability.common";
import display from "@ohos.display";
import { Want } from "@kit.AbilityKit";
import { image } from "@kit.ImageKit";
import { emitter, BusinessError } from "@kit.BasicServicesKit";
import { hilog } from "@kit.PerformanceAnalysisKit";
import { BridgePluginContext, DOMAIN } from "@ohos-rs/ability";
import type {
  StatusbarClickEvent,
  StatusBarGroupMenu,
  StatusBarMenuAction,
  StatusBarMenuItem,
  StatusBarMenuItemOptions,
  StatusbarPlatformProvider,
  StatusBarSubMenuItem,
} from "./StatusBarTypes";

let activeOwner: object | null = null;
let activePluginContext: BridgePluginContext | null = null;
let activeProvider: StatusbarPlatformProvider | null = null;
let activeOwnerRetireHook: (() => void) | null = null;
let activeGeneration: number = 0;
let activeIconListener: ((event: emitter.EventData) => void) | null = null;
let activeMenuListener: ((event: emitter.EventData) => void) | null = null;

export function claimStatusBarOwner(
  owner: object,
  pluginContext: BridgePluginContext,
  ctx: common.UIAbilityContext,
  provider: StatusbarPlatformProvider,
  onRetire?: () => void,
): void {
  const previousOwner = activeOwner;
  const previousRetireHook = activeOwnerRetireHook;
  if (activeProvider !== null) {
    unregisterStatusBarClickHandlers(activeProvider);
  }
  if (previousOwner !== null && previousOwner !== owner && previousRetireHook !== null) {
    activeOwnerRetireHook = null;
    try {
      previousRetireHook();
    } catch {}
  }
  activeOwner = owner;
  activePluginContext = pluginContext;
  abilityContext = ctx;
  activeProvider = provider;
  activeOwnerRetireHook = onRetire ?? null;
  doRegisterStatusBarClickHandlers("claim-owner");
}

export async function retireConflictingStatusBarProvider(
  nextOwner: object,
  nextProvider: StatusbarPlatformProvider,
): Promise<void> {
  if (activeOwner === null || activeOwner === nextOwner) {
    return;
  }
  if (activeProvider === null || activeProvider === nextProvider) {
    return;
  }
  const previousProvider = activeProvider;
  const previousContext = abilityContext;
  const previousRetireHook = activeOwnerRetireHook;
  unregisterStatusBarClickHandlers(previousProvider);
  activeOwner = null;
  activePluginContext = null;
  abilityContext = null;
  activeProvider = null;
  activeOwnerRetireHook = null;
  activeGeneration += 1;
  if (previousContext !== null) {
    try {
      await previousProvider.removeFromStatusBar(previousContext);
    } catch {}
  }
  if (previousRetireHook !== null) {
    try {
      previousRetireHook();
    } catch {}
  }
}

export function releaseStatusBarOwner(owner: object): common.UIAbilityContext | null {
  if (activeOwner !== owner) {
    return null;
  }
  const previousContext = abilityContext;
  const previousProvider = activeProvider;
  activeOwner = null;
  activePluginContext = null;
  abilityContext = null;
  activeProvider = null;
  activeOwnerRetireHook = null;
  activeGeneration += 1;
  unregisterStatusBarClickHandlers(previousProvider);
  return previousContext;
}

export function isStatusBarOwner(owner: object): boolean {
  return activeOwner === owner;
}

export function hasActiveStatusBarOwner(): boolean {
  return activeOwner !== null;
}

export function hasActiveStatusBarOwnerForProvider(provider: StatusbarPlatformProvider): boolean {
  return activeOwner !== null && activeProvider === provider;
}

let statusBarMutationTail: Promise<void> = Promise.resolve();

export function runStatusBarMutation<T>(operation: () => Promise<T>): Promise<T> {
  const run = statusBarMutationTail.then(operation, operation);
  statusBarMutationTail = run.then(
    (): void => {},
    (): void => {},
  );
  return run;
}

/** RGBA icon payloads for the statusbar bridge (moved from the core type.ets;
 *  statusbar-domain contract, consumed by StatusbarPlugin's add/update requests). */
export interface StatusBarIconRgba {
  white?: Uint8Array;
  black?: Uint8Array;
}

interface MenuIconPayload extends StatusBarMenuItemOptions {
  iconRgba?: Uint8Array;
  iconWidth?: number;
  iconHeight?: number;
}

// Global state
let abilityContext: common.UIAbilityContext | null = null;
export function setAbilityContext(ctx: common.UIAbilityContext | null): void {
  abilityContext = ctx;
}

function handleStatusBarIconClick(
  expectedGeneration: number,
  boundAbilityCtx: common.UIAbilityContext | null,
  boundPluginCtx: BridgePluginContext | null,
  event: emitter.EventData,
): void {
  if (expectedGeneration !== activeGeneration) {
    hilog.warn(DOMAIN, "StatusBar", "iconClickHandler dropped: stale owner generation");
    return;
  }
  hilog.info(DOMAIN, "StatusBar", "iconClickHandler fired");

  const targetAbilityCtx = boundAbilityCtx ?? abilityContext;
  if (targetAbilityCtx) {
    try {
      const bundleName = targetAbilityCtx.abilityInfo.bundleName;
      const abilityName = targetAbilityCtx.abilityInfo.name;
      const moduleName = targetAbilityCtx.abilityInfo.moduleName;
      const want: Want = { bundleName, abilityName, moduleName };
      targetAbilityCtx
        .startAbility(want)
        .then(() => {
          hilog.info(DOMAIN, "StatusBar", "startAbility succeeded");
        })
        .catch((e: Error) => {
          hilog.warn(DOMAIN, "StatusBar", "startAbility failed: %{public}s", String(e));
        });
    } catch (e) {
      hilog.warn(DOMAIN, "StatusBar", "startAbility error: %{public}s", String(e));
    }
  }

  try {
    const data = event.data as StatusbarClickEvent | undefined;
    let clickType = data?.iconClickType ?? "";
    if (clickType === undefined || clickType === null || clickType === "") {
      clickType = "leftClick";
    }
    if (!boundPluginCtx || !boundPluginCtx.isActive()) {
      hilog.warn(DOMAIN, "StatusBar", "iconClickHandler dropped: no active plugin context");
      return;
    }
    hilog.info(DOMAIN, "StatusBar", "iconClickHandler forwarding clickType=%{public}s", clickType);
    boundPluginCtx.invokeNativeSync("icon-click", "ohos.statusbar.IconClickEvent", "std.bool", {
      clickType,
    });
    hilog.info(
      DOMAIN,
      "StatusBar",
      "iconClickHandler forwarded clickType=%{public}s ok",
      clickType,
    );
  } catch (e) {
    hilog.warn(DOMAIN, "StatusBar", "iconClickHandler forward failed: %{public}s", String(e));
  }
}

function handleStatusBarMenuClick(
  expectedGeneration: number,
  boundPluginCtx: BridgePluginContext | null,
  event: emitter.EventData,
): void {
  if (expectedGeneration !== activeGeneration) {
    hilog.warn(DOMAIN, "StatusBar", "menuClickHandler dropped: stale owner generation");
    return;
  }
  hilog.info(DOMAIN, "StatusBar", "menuClickHandler ENTER");
  try {
    const data = event.data as StatusbarClickEvent | undefined;
    hilog.info(DOMAIN, "StatusBar", "menuClickHandler raw data: %{public}s", String(data));
    const menuCode = data?.menuCode ?? "";
    if (menuCode === undefined || menuCode === null || menuCode === "") {
      hilog.warn(DOMAIN, "StatusBar", "menuClickHandler: no menuCode in event");
      return;
    }
    if (!boundPluginCtx || !boundPluginCtx.isActive()) {
      hilog.warn(DOMAIN, "StatusBar", "menuClickHandler dropped: no active plugin context");
      return;
    }
    hilog.info(DOMAIN, "StatusBar", "menuClickHandler forwarding menuCode=%{public}s", menuCode);
    boundPluginCtx.invokeNativeSync("menu-click", "ohos.statusbar.MenuClickEvent", "std.bool", {
      menuCode,
    });
    hilog.info(DOMAIN, "StatusBar", "menuClickHandler forwarded menuCode=%{public}s ok", menuCode);
  } catch (e) {
    hilog.warn(DOMAIN, "StatusBar", "menuClickHandler forward failed: %{public}s", String(e));
  }
}

// Re-register PROXY handlers on the active provider's receiver.
// Must be called AFTER addToStatusBar() returns, because platform implementations
// such as HMS statusBarManager recreate their message receiver during addToStatusBar
// and clear previously registered handlers.
export function reRegisterStatusBarClickHandlers(): void {
  doRegisterStatusBarClickHandlers("rebind-to-current-receiver");
}

export function unregisterStatusBarClickHandlers(
  provider: StatusbarPlatformProvider | null = activeProvider,
): void {
  const prevIcon = activeIconListener;
  const prevMenu = activeMenuListener;
  activeIconListener = null;
  activeMenuListener = null;
  if (provider === null) {
    return;
  }
  if (prevIcon !== null) {
    try {
      provider.offIconClick(prevIcon);
    } catch {}
  }
  if (prevMenu !== null) {
    try {
      provider.offRightMenuClick(prevMenu);
    } catch {}
  }
}

function doRegisterStatusBarClickHandlers(reason: string): void {
  const provider = activeProvider;
  if (provider === null) {
    return;
  }
  try {
    unregisterStatusBarClickHandlers(provider);
    activeGeneration += 1;
    const generation = activeGeneration;
    const boundAbilityCtx = abilityContext;
    const boundPluginCtx = activePluginContext;
    const iconListener = (event: emitter.EventData): void => {
      handleStatusBarIconClick(generation, boundAbilityCtx, boundPluginCtx, event);
    };
    const menuListener = (event: emitter.EventData): void => {
      handleStatusBarMenuClick(generation, boundPluginCtx, event);
    };
    activeIconListener = iconListener;
    activeMenuListener = menuListener;
    provider.onIconClick(iconListener);
    provider.onRightMenuClick(menuListener);
    // [DIAG-A] hilog (not console.info) — console is stripped in release builds.
    hilog.info(DOMAIN, "StatusBar", "PROXY handlers registered (%{public}s)", reason);
  } catch (e) {
    const err = e as BusinessError;
    hilog.error(
      DOMAIN,
      "StatusBar",
      "on() registration failed: %{public}d %{public}s",
      err.code,
      err.message,
    );
  }
}

export function getAbilityContext(): common.UIAbilityContext | null {
  return abilityContext;
}

export function createPixelMapFromRgba(rgbaData: Uint8Array, size: number): image.PixelMap | null {
  let pm: image.PixelMap | null = null;
  try {
    const expectedLen = size * size * 4;
    if (rgbaData.length !== expectedLen) {
      console.error(
        `[StatusBar] data length mismatch: got ${rgbaData.length}, expected ${expectedLen}`,
      );
      return null;
    }
    // Copy napi-provided Uint8Array into a standard JS-managed buffer.
    // napi external buffers (from Rust `Uint8Array` across the bridge) have an
    // unusable `.buffer` (undefined / detached), so `rgbaData.buffer.slice`
    // throws "Cannot read property slice of undefined". The clipboard plugin
    // hits the same wall and copies first — mirror that. See ClipboardPlugin.
    const jsArr = new Uint8Array(rgbaData.length);
    jsArr.set(rgbaData);
    const opts: image.InitializationOptions = {
      editable: true,
      pixelFormat: image.PixelMapFormat.RGBA_8888,
      size: { width: size, height: size },
    };
    pm = image.createPixelMapSync(opts);
    pm.writeBufferToPixelsSync(jsArr.buffer);

    // Density-correct the PixelMap to the status-bar icon slot (24vp × display
    // density, in physical px). Platform status bars reject oversized fixed-px
    // PixelMaps (401 "check param error"). Mirroring 24vp decoding by scaling
    // here uses the display density API (unavailable directly to Rust).
    let target = size;
    let density = 1;
    let scaled = false;
    try {
      density = display.getDefaultDisplaySync().densityPixels;
      target = Math.round(24 * density);
    } catch (e) {
      hilog.warn(
        DOMAIN,
        "StatusBarUtils",
        "createPixelMapFromRgba: density query failed, using src size: %{public}s",
        String(e),
      );
    }
    // Use template-string interpolation — hilog's %{public}f/%d positional
    // placeholders misbehave when a float arg precedes an int (observed
    // "density=}f target=1.900000"), making the actual scaleSync ratio
    // unverifiable. A plain string is unambiguous.
    hilog.info(
      DOMAIN,
      "StatusBarUtils",
      `createPixelMapFromRgba: src=${size} density=${density} target=${target}`,
    );
    if (target > 0 && target !== size) {
      const ratio = target / size;
      pm.scaleSync(ratio, ratio);
      scaled = true;
    }
    hilog.info(
      DOMAIN,
      "StatusBarUtils",
      `createPixelMapFromRgba: scaled=${scaled} (ratio=${scaled ? target / size : 1})`,
    );
    return pm;
  } catch (e) {
    if (pm !== null) {
      try {
        pm.release();
      } catch {}
    }
    const err = e as BusinessError;
    console.error(`[StatusBar] createPixelMapFromRgba failed: ${err.code} ${err.message}`);
    return null;
  }
}

export function createPixelMapFromRgbaWH(
  rgbaData: Uint8Array,
  width: number,
  height: number,
): image.PixelMap | null {
  let pm: image.PixelMap | null = null;
  try {
    const expectedLen = width * height * 4;
    if (rgbaData.length !== expectedLen) {
      console.error(
        `[StatusBar] createPixelMapFromRgbaWH: data length mismatch: got ${rgbaData.length}, expected ${expectedLen} (${width}x${height})`,
      );
      return null;
    }
    // Copy napi-provided Uint8Array into a standard JS-managed buffer (see above).
    const jsArr = new Uint8Array(rgbaData.length);
    jsArr.set(rgbaData);
    const opts: image.InitializationOptions = {
      editable: true,
      pixelFormat: image.PixelMapFormat.RGBA_8888,
      size: { width: width, height: height },
    };
    pm = image.createPixelMapSync(opts);
    pm.writeBufferToPixelsSync(jsArr.buffer);
    return pm;
  } catch (e) {
    if (pm !== null) {
      try {
        pm.release();
      } catch {}
    }
    const err = e as BusinessError;
    console.error(`[StatusBar] createPixelMapFromRgbaWH failed: ${err.code} ${err.message}`);
    return null;
  }
}

export function fillMenuItemAbilityName(groups: StatusBarGroupMenu[], abilityName: string): void {
  for (const group of groups) {
    for (const item of group) {
      if (item.menuAction && (!item.menuAction.abilityName || item.menuAction.abilityName === "")) {
        // Always fill abilityName with the current ability name.
        // Empty abilityName causes system to show "暂无可用打开方式" toast.
        // When notifyOnly: true and menuCode is set, system fires rightMenuClick event
        // instead of launching the ability, so having abilityName set is safe.
        item.menuAction.abilityName = abilityName;
      }
      if (item.subMenu) {
        for (const sub of item.subMenu) {
          if (
            sub.menuAction &&
            (!sub.menuAction.abilityName || sub.menuAction.abilityName === "")
          ) {
            sub.menuAction.abilityName = abilityName;
          }
        }
      }
    }
  }
}

function processMenuIconOptions(
  options: StatusBarMenuItemOptions,
  createdPixelMaps?: image.PixelMap[],
): StatusBarMenuItemOptions {
  const payload = options as MenuIconPayload;
  const processed: StatusBarMenuItemOptions = {};
  if (payload.iconRgba !== undefined && payload.iconRgba !== null && payload.iconRgba.length > 0) {
    const width = payload.iconWidth || 24;
    const height = payload.iconHeight || 24;
    const pixelMap = createPixelMapFromRgbaWH(payload.iconRgba, width, height);
    if (pixelMap) {
      createdPixelMaps?.push(pixelMap);
      processed.icon = { white: pixelMap, black: pixelMap };
    } else if (options.icon !== undefined && options.icon !== null) {
      processed.icon = options.icon;
    }
  } else if (options.icon !== undefined && options.icon !== null) {
    processed.icon = options.icon;
  }
  if (options.selected !== undefined && options.selected !== null) {
    processed.selected = options.selected;
  }
  if (options.selectedIcon !== undefined && options.selectedIcon !== null) {
    processed.selectedIcon = options.selectedIcon;
  }
  return processed;
}

function cloneMenuAction(
  action: StatusBarMenuAction,
  defaultAbilityName: string,
  defaultModuleName?: string,
): StatusBarMenuAction {
  const cloned: StatusBarMenuAction = {
    abilityName: action.abilityName || defaultAbilityName,
  };
  if (
    action.moduleName !== undefined &&
    action.moduleName !== null &&
    action.moduleName.length > 0
  ) {
    cloned.moduleName = action.moduleName;
  } else if (defaultModuleName && defaultModuleName.length > 0) {
    cloned.moduleName = defaultModuleName;
  }
  if (action.menuCode !== undefined && action.menuCode !== null) {
    cloned.menuCode = action.menuCode;
  }
  if (action.notifyOnly !== undefined && action.notifyOnly !== null) {
    cloned.notifyOnly = action.notifyOnly;
  }
  return cloned;
}

function cloneSubMenuItem(
  sub: StatusBarSubMenuItem,
  defaultAbilityName: string,
  defaultModuleName?: string,
  createdPixelMaps?: image.PixelMap[],
): StatusBarSubMenuItem {
  const cloned: StatusBarSubMenuItem = {
    subTitle: sub.subTitle,
    menuAction: cloneMenuAction(sub.menuAction, defaultAbilityName, defaultModuleName),
  };
  if (sub.menuCode !== undefined && sub.menuCode !== null) {
    cloned.menuCode = sub.menuCode;
  }
  if (sub.options !== undefined && sub.options !== null) {
    cloned.options = processMenuIconOptions(sub.options, createdPixelMaps);
  }
  return cloned;
}

/**
 * Shallow-clone N-API menu groups into clean status-bar menu objects:
 * fills default `abilityName`/`moduleName`, converts `iconRgba` into `PixelMap` icons,
 * omits absent/null optional fields so platform tray APIs never see `null`, and
 * records newly allocated `PixelMap`s into `createdPixelMaps` for deterministic release.
 */
export function prepareStatusBarMenuGroups(
  groups: StatusBarGroupMenu[],
  abilityName: string,
  moduleName?: string,
  createdPixelMaps?: image.PixelMap[],
): StatusBarGroupMenu[] {
  const result: StatusBarGroupMenu[] = [];
  for (const group of groups) {
    const clonedGroup: StatusBarGroupMenu = [];
    for (const item of group) {
      const clonedItem: StatusBarMenuItem = {
        title: item.title,
      };
      if (item.menuCode !== undefined && item.menuCode !== null) {
        clonedItem.menuCode = item.menuCode;
      }
      if (item.menuAction !== undefined && item.menuAction !== null) {
        clonedItem.menuAction = cloneMenuAction(item.menuAction, abilityName, moduleName);
      }
      if (item.options !== undefined && item.options !== null) {
        clonedItem.options = processMenuIconOptions(item.options, createdPixelMaps);
      }
      if (item.subMenu !== undefined && item.subMenu !== null) {
        clonedItem.subMenu = item.subMenu.map((sub: StatusBarSubMenuItem) =>
          cloneSubMenuItem(sub, abilityName, moduleName, createdPixelMaps),
        );
      }
      clonedGroup.push(clonedItem);
    }
    result.push(clonedGroup);
  }
  return result;
}

export function processMenuItemIcons(groups: StatusBarGroupMenu[]): void {
  for (const group of groups) {
    for (const item of group) {
      if (item.options !== undefined && item.options !== null) {
        item.options = processMenuIconOptions(item.options);
      }
      if (item.subMenu !== undefined && item.subMenu !== null) {
        for (const sub of item.subMenu) {
          if (sub.options !== undefined && sub.options !== null) {
            sub.options = processMenuIconOptions(sub.options);
          }
        }
      }
    }
  }
}
