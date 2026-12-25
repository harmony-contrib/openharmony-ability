import common from "@ohos.app.ability.common";
import display from "@ohos.display";
import { Want } from "@kit.AbilityKit";
import { image } from "@kit.ImageKit";
import { statusBarManager } from "@kit.DeskTopExtensionKit";
import { emitter, BusinessError } from "@kit.BasicServicesKit";
import { hilog } from "@kit.PerformanceAnalysisKit";
import { BridgePluginContext, DOMAIN, WindowManager } from "@ohos-rs/ability";

let activeOwner: object | null = null;
let activePluginContext: BridgePluginContext | null = null;

export function claimStatusBarOwner(
  owner: object,
  pluginContext: BridgePluginContext,
  ctx: common.UIAbilityContext,
): void {
  activeOwner = owner;
  activePluginContext = pluginContext;
  abilityContext = ctx;
  doRegisterStatusBarClickHandlers("claim-owner");
}

export function releaseStatusBarOwner(owner: object): common.UIAbilityContext | null {
  if (activeOwner !== owner) {
    return null;
  }
  const previousContext = abilityContext;
  activeOwner = null;
  activePluginContext = null;
  abilityContext = null;
  unregisterStatusBarClickHandlers();
  return previousContext;
}

export function isStatusBarOwner(owner: object): boolean {
  return activeOwner === owner;
}

export function hasActiveStatusBarOwner(): boolean {
  return activeOwner !== null;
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

/**
 * Resolves the white/black icon pair for `add-items` and `update-icon`.
 * When only one variant is provided, the other variant is filled with the
 * same PixelMap; when neither is provided, returns undefined so the caller
 * rejects the request.
 */
export function resolveStatusBarIcons(
  whitePm: image.PixelMap | undefined,
  blackPm: image.PixelMap | undefined,
): statusBarManager.StatusBarIcon | undefined {
  const fallbackIcon = whitePm ?? blackPm;
  if (!fallbackIcon) {
    return undefined;
  }
  return {
    white: whitePm ?? fallbackIcon,
    black: blackPm ?? fallbackIcon,
  };
}

interface StatusBarClickData {
  iconClickType?: string;
  menuCode?: string;
}

interface MenuIconPayload extends statusBarManager.StatusBarMenuItemOptions {
  iconRgba?: Uint8Array;
  iconWidth?: number;
  iconHeight?: number;
}

// Global state
let abilityContext: common.UIAbilityContext | null = null;
export function setAbilityContext(ctx: common.UIAbilityContext | null): void {
  abilityContext = ctx;
}

// ─── PROXY handlers ───
// Defined once at module level. Re-registered after each addToStatusBar() to
// bind to the current ScbServerMessageReceiver.
// (Removed) helperRef / setHelperRef dispatch — `set_helper` is never called
// after the #[ability] derive refactor, so helperRef was always null and the
// _onIconClick / _onMenuClick branches were dead (always warned).
// iconClickHandler: startAbility app restore + bridge forward to Rust
// (the tray backend → TrayIconEvent::Click → frontend on_tray_icon_click).
// menuClickHandler forwards menu-click the same way.
const iconClickHandler = (event: emitter.EventData): void => {
  // [DIAG-A] unconditional entry log — confirms whether the ScbServerMessageReceiver
  // dispatches ANY status bar click event to this handler. If icon clicks fire but
  // menuClickHandler never does, the rightMenuClick path specifically is broken.
  hilog.info(DOMAIN, "StatusBar", "iconClickHandler fired");

  // Auto-restore app from background when tray icon is clicked.
  // When the main window has been handed off to a surviving independent UIAbility window,
  // restore that primary window directly; otherwise (or when the restore fails) start the
  // main Ability to bring it forward.
  const startMainAbility = (): void => {
    if (!abilityContext) {
      return;
    }
    try {
      const bundleName = abilityContext.abilityInfo.bundleName;
      const abilityName = abilityContext.abilityInfo.name;
      const moduleName = abilityContext.abilityInfo.moduleName;
      const want: Want = { bundleName, abilityName, moduleName };
      abilityContext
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
  };
  const wm = WindowManager.tryGetInstance();
  const primaryId = wm !== null ? wm.getPrimaryWindowId() : 0;
  if (wm !== null && primaryId > 0) {
    try {
      const primaryWindow = wm.getPrimaryWindow();
      const restore =
        primaryWindow !== undefined
          ? wm.restoreWindow(primaryId, { window: primaryWindow, focus: true })
          : wm.restoreWindow(primaryId, { focus: true });
      restore
        .then(() => {
          hilog.info(DOMAIN, "StatusBar", "restore primary window succeeded");
        })
        .catch((e: Error) => {
          hilog.warn(
            DOMAIN,
            "StatusBar",
            "restore primary window failed: %{public}s; falling back to startAbility",
            String(e),
          );
          startMainAbility();
        });
    } catch (e) {
      hilog.warn(
        DOMAIN,
        "StatusBar",
        "restore primary window error: %{public}s; falling back to startAbility",
        String(e),
      );
      startMainAbility();
    }
  } else {
    startMainAbility();
  }

  try {
    const data = event.data as StatusBarClickData | undefined;
    let clickType = data?.iconClickType ?? "";
    if (clickType === undefined || clickType === null || clickType === "") {
      clickType = "leftClick";
    }
    const ctx = activePluginContext;
    if (!ctx || !ctx.isActive()) {
      hilog.warn(DOMAIN, "StatusBar", "iconClickHandler dropped: no active plugin context");
      return;
    }
    hilog.info(DOMAIN, "StatusBar", "iconClickHandler forwarding clickType=%{public}s", clickType);
    ctx.invokeNativeSync("icon-click", "ohos.statusbar.IconClickEvent", "std.bool", { clickType });
    hilog.info(
      DOMAIN,
      "StatusBar",
      "iconClickHandler forwarded clickType=%{public}s ok",
      clickType,
    );
  } catch (e) {
    hilog.warn(DOMAIN, "StatusBar", "iconClickHandler forward failed: %{public}s", String(e));
  }
};

const menuClickHandler = (event: emitter.EventData): void => {
  hilog.info(DOMAIN, "StatusBar", "menuClickHandler ENTER");
  try {
    const data = event.data as StatusBarClickData | undefined;
    hilog.info(DOMAIN, "StatusBar", "menuClickHandler raw data: %{public}s", String(data));
    const menuCode = data?.menuCode ?? "";
    if (menuCode === undefined || menuCode === null || menuCode === "") {
      hilog.warn(DOMAIN, "StatusBar", "menuClickHandler: no menuCode in event");
      return;
    }
    const ctx = activePluginContext;
    if (!ctx || !ctx.isActive()) {
      hilog.warn(DOMAIN, "StatusBar", "menuClickHandler dropped: no active plugin context");
      return;
    }
    hilog.info(DOMAIN, "StatusBar", "menuClickHandler forwarding menuCode=%{public}s", menuCode);
    ctx.invokeNativeSync("menu-click", "ohos.statusbar.MenuClickEvent", "std.bool", { menuCode });
    hilog.info(DOMAIN, "StatusBar", "menuClickHandler forwarded menuCode=%{public}s ok", menuCode);
  } catch (e) {
    hilog.warn(DOMAIN, "StatusBar", "menuClickHandler forward failed: %{public}s", String(e));
  }
};

// Re-register PROXY handlers on the current ScbServerMessageReceiver.
// Must be called AFTER addToStatusBar() returns, because addToStatusBar internally
// calls initScbServerMessageReceiver which creates a new receiver and wipes any
// previously registered handlers. Calling after addToStatusBar ensures the on()
// binds to the freshly created receiver.
export function reRegisterStatusBarClickHandlers(): void {
  doRegisterStatusBarClickHandlers("rebind-to-current-receiver");
}

export function unregisterStatusBarClickHandlers(): void {
  try {
    statusBarManager.off(
      "statusBarIconClick" as "statusBarIconClick",
      iconClickHandler as Callback<emitter.EventData>,
    );
  } catch {}
  try {
    statusBarManager.off(
      "rightMenuClick" as "rightMenuClick",
      menuClickHandler as Callback<emitter.EventData>,
    );
  } catch {}
}

function doRegisterStatusBarClickHandlers(reason: string): void {
  try {
    // Remove any stale handlers first (safe to call even if none exist).
    try {
      statusBarManager.off(
        "statusBarIconClick" as "statusBarIconClick",
        iconClickHandler as Callback<emitter.EventData>,
      );
    } catch {}
    try {
      statusBarManager.off(
        "rightMenuClick" as "rightMenuClick",
        menuClickHandler as Callback<emitter.EventData>,
      );
    } catch {}
    statusBarManager.on(
      "statusBarIconClick" as "statusBarIconClick",
      iconClickHandler as Callback<emitter.EventData>,
    );
    statusBarManager.on(
      "rightMenuClick" as "rightMenuClick",
      menuClickHandler as Callback<emitter.EventData>,
    );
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
    // density, in physical px). statusBarManager rejects a fixed-px PixelMap
    // ("The size of the pixelmap exceeds the limit." → 401 "check param error").
    // The OHOS reference authors icons at 24vp and decodes via
    // createImageSource().createPixelMap() which yields density-corrected px; we
    // mirror that by scaling here. Density is queried from the display API
    // (Rust has no access to it). See spec §7.4.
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

export function fillMenuItemAbilityName(
  groups: statusBarManager.StatusBarGroupMenu[],
  abilityName: string,
): void {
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
  options: statusBarManager.StatusBarMenuItemOptions,
  createdPixelMaps?: image.PixelMap[],
): statusBarManager.StatusBarMenuItemOptions {
  const payload = options as MenuIconPayload;
  const processed: statusBarManager.StatusBarMenuItemOptions = {};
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
  action: statusBarManager.StatusBarMenuAction,
  defaultAbilityName: string,
  defaultModuleName?: string,
): statusBarManager.StatusBarMenuAction {
  const cloned: statusBarManager.StatusBarMenuAction = {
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
  sub: statusBarManager.StatusBarSubMenuItem,
  defaultAbilityName: string,
  defaultModuleName?: string,
  createdPixelMaps?: image.PixelMap[],
): statusBarManager.StatusBarSubMenuItem {
  const cloned: statusBarManager.StatusBarSubMenuItem = {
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
 * Shallow-clone N-API menu groups into clean `statusBarManager` objects:
 * fills default `abilityName`/`moduleName`, converts `iconRgba` into `PixelMap` icons,
 * omits absent/null optional fields so `statusBarManager` never sees `null`, and
 * records newly allocated `PixelMap`s into `createdPixelMaps` for deterministic release.
 */
export function prepareStatusBarMenuGroups(
  groups: statusBarManager.StatusBarGroupMenu[],
  abilityName: string,
  moduleName?: string,
  createdPixelMaps?: image.PixelMap[],
): statusBarManager.StatusBarGroupMenu[] {
  const result: statusBarManager.StatusBarGroupMenu[] = [];
  for (const group of groups) {
    const clonedGroup: statusBarManager.StatusBarGroupMenu = [];
    for (const item of group) {
      const clonedItem: statusBarManager.StatusBarMenuItem = {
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
        clonedItem.subMenu = item.subMenu.map((sub: statusBarManager.StatusBarSubMenuItem) =>
          cloneSubMenuItem(sub, abilityName, moduleName, createdPixelMaps),
        );
      }
      clonedGroup.push(clonedItem);
    }
    result.push(clonedGroup);
  }
  return result;
}

export function processMenuItemIcons(groups: statusBarManager.StatusBarGroupMenu[]): void {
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

export { statusBarManager, emitter, BusinessError };
