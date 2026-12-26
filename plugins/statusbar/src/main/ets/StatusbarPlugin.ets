import { statusBarManager } from "@kit.DeskTopExtensionKit";
import { common } from "@kit.AbilityKit";
import { image } from "@kit.ImageKit";
import { window } from "@kit.ArkUI";
import { BusinessError, deviceInfo } from "@kit.BasicServicesKit";
import { hilog } from "@kit.PerformanceAnalysisKit";
import {
  type AboutMetadataData,
  getPredefinedActionExecutor,
  PredefinedActionExecutor,
  type PredefinedType,
} from "@ohos-rs/ability-plugin-menu";
import {
  AsyncPluginBase,
  BridgeAcknowledgement,
  BridgeCallContext,
  BridgeLifecycleEvent,
  BridgeTypedValue,
  BridgeContextRequirement,
  BridgePluginContext,
  BridgePluginHookContext,
  DOMAIN,
  expectBridgeRequestType,
  MAIN_WINDOW_ID,
  WindowManager,
} from "@ohos-rs/ability";
import {
  claimStatusBarOwner,
  createPixelMapFromRgba,
  hasActiveStatusBarOwner,
  isStatusBarOwner,
  prepareStatusBarMenuGroups,
  releaseStatusBarOwner,
  resolveStatusBarIcons,
  runStatusBarMutation,
} from "./StatusBarUtils";

const ADD_ITEMS_REQUEST_TYPE = "ohos.statusbar.AddMenuItemsRequest";
const REMOVE_REQUEST_TYPE = "ohos.statusbar.RemoveRequest";
const UPDATE_ICON_REQUEST_TYPE = "ohos.statusbar.UpdateIconBytesRequest";
const UPDATE_MENU_ITEMS_REQUEST_TYPE = "ohos.statusbar.UpdateMenuGroupsRequest";
const UPDATE_TIPS_REQUEST_TYPE = "ohos.statusbar.UpdateTipsRequest";
const PREDEFINED_REQUEST_TYPE = "ohos.statusbar.PredefinedRequest";
const ACKNOWLEDGEMENT_TYPE = "ohos.statusbar.Acknowledgement";

interface AddItemsRequest {
  /** RGBA pixel data for the white variant of the icon. */
  whiteIcon?: Uint8Array;
  /** RGBA pixel data for the black variant of the icon. */
  blackIcon?: Uint8Array;
  /** Square icon edge length in pixels. */
  iconSize: number;
  /** Quick operation: ability launched on click. Flattened by Rust from StatusBarQuickOperation. */
  abilityName: string;
  title: string;
  height: number;
  moduleName?: string;
  loadingStatus?: boolean;
  /** Structured menu groups; PixelMaps are created by this plugin. */
  menuGroups?: statusBarManager.StatusBarGroupMenu[];
  /** Hover tooltip text (max 128 chars). */
  hoverTips?: string;
}

interface UpdateIconRequest {
  whiteIcon?: Uint8Array;
  blackIcon?: Uint8Array;
  iconSize: number;
}

interface UpdateMenuItemsRequest {
  menuGroups: statusBarManager.StatusBarGroupMenu[];
}

interface UpdateTipsRequest {
  tips: string;
}

interface PredefinedRequest {
  action: string;
  /** About-panel metadata; only read by the `about` action. */
  aboutMetadata?: AboutMetadataData;
}

function assertOptionalUint8Array(value: ESObject, field: string): void {
  if (value !== undefined && value !== null && !(value instanceof Uint8Array)) {
    throw new Error(`${field} must be a Uint8Array`);
  }
}

function validateMenuGroups(groups: statusBarManager.StatusBarGroupMenu[]): void {
  if (!Array.isArray(groups)) {
    throw new Error("menuGroups must be an array");
  }
  for (const group of groups) {
    if (!Array.isArray(group)) {
      throw new Error("Each menu group must be an array");
    }
    for (const item of group) {
      if (!item || typeof item.title !== "string") {
        throw new Error("Menu item title must be a string");
      }
      if (item.options !== undefined && item.options !== null) {
        assertOptionalUint8Array((item.options as ESObject).iconRgba, "menu item options.iconRgba");
      }
      if (item.subMenu !== undefined && item.subMenu !== null) {
        if (!Array.isArray(item.subMenu)) {
          throw new Error("Menu item subMenu must be an array");
        }
        for (const sub of item.subMenu) {
          if (!sub || typeof sub.subTitle !== "string" || !sub.menuAction) {
            throw new Error("Submenu item requires subTitle and menuAction");
          }
          if (sub.options !== undefined && sub.options !== null) {
            assertOptionalUint8Array(
              (sub.options as ESObject).iconRgba,
              "submenu item options.iconRgba",
            );
          }
        }
      }
    }
  }
}

/**
 * Status bar (system tray) bridge plugin for ArkTS.
 *
 * Routes status bar icon management from Rust consumers to the OHOS
 * `statusBarManager` API. Extracts the 5 statusbar methods from the legacy
 * `ArkHelper` object into a dedicated bridge plugin.
 *
 * Plugin ID: `ohos.statusbar`
 * Required contexts: ability (needs UIAbilityContext for statusBarManager calls)
 */
function releasePixelMaps(pixelMaps: image.PixelMap[]): void {
  for (const pm of pixelMaps) {
    try {
      pm.release();
    } catch {}
  }
}

function showStatusBarAboutDialog(win: window.Window, metadata: AboutMetadataData): void {
  const lines: string[] = [];
  if (metadata.version) lines.push(`Version: ${metadata.version}`);
  if (metadata.copyright) lines.push(metadata.copyright);
  if (metadata.authors && metadata.authors.length > 0) {
    lines.push(`Authors: ${metadata.authors.join(", ")}`);
  }
  if (metadata.comments) lines.push(metadata.comments);
  if (metadata.website) lines.push(metadata.website);
  const title = metadata.name || "About";
  const message = lines.length > 0 ? lines.join("\n") : title;
  try {
    win.getUIContext().showAlertDialog({
      title,
      message,
      autoCancel: true,
      confirm: {
        value: "OK",
        action: (): void => {},
      },
    });
  } catch (error) {
    hilog.error(DOMAIN, "StatusbarPlugin", "Show about dialog failed: %{public}s", String(error));
  }
}

export class StatusbarPlugin extends AsyncPluginBase {
  readonly id = "ohos.statusbar";
  readonly requires: BridgeContextRequirement[] = ["ability"];

  private iconPixelMaps: image.PixelMap[] = [];
  private menuPixelMaps: image.PixelMap[] = [];
  private fallbackExecutor: PredefinedActionExecutor | null = null;
  private disposed: boolean = false;
  private lastAddedOpts: statusBarManager.StatusBarItem | null = null;
  private platformContext: common.UIAbilityContext | null = null;

  override onInstall(_context: BridgePluginHookContext): void {
    // Ownership of the process-wide tray click handlers is claimed only when add-items succeeds.
  }

  override onLifecycle(event: BridgeLifecycleEvent, context: BridgePluginHookContext): void {
    if (event.kind !== "ui-context-ready") {
      return;
    }
    // Primary handoff (multi-UIAbility session keepalive): re-register the status bar item on the
    // new primary Ability context and rebind the module-level click handler context. Duplicate
    // registration is a platform no-op when the item survived, so this is safe in both cases.
    const newContext = context.abilityContext;
    if (this.disposed || !isStatusBarOwner(this) || this.lastAddedOpts === null) {
      return;
    }
    if (this.platformContext === newContext) {
      return;
    }
    try {
      this.ensureApi14("rebind");
    } catch (e) {
      hilog.warn(DOMAIN, "StatusbarPlugin", "rebind skipped: %{public}s", String(e));
      return;
    }
    void runStatusBarMutation(async (): Promise<void> => {
      // Re-read the cached options inside the serialized mutation so a concurrent update-icon /
      // update-menu-items / update-tips that ran first is reflected in the rebind payload.
      const currentOpts = this.lastAddedOpts;
      if (this.disposed || !isStatusBarOwner(this) || this.platformContext === newContext) {
        return;
      }
      if (currentOpts === null) {
        return;
      }
      try {
        await new Promise<void>((resolve, reject) => {
          statusBarManager.addToStatusBar(newContext, currentOpts, (err: BusinessError) => {
            if (err) {
              reject(err);
              return;
            }
            resolve();
          });
        });
        if (this.disposed || !isStatusBarOwner(this)) {
          return;
        }
        this.platformContext = newContext;
        claimStatusBarOwner(this, this.getContext(), newContext);
        hilog.info(
          DOMAIN,
          "StatusbarPlugin",
          "rebound status bar registration to new primary Ability context",
        );
      } catch (e) {
        const err = e as BusinessError;
        hilog.warn(
          DOMAIN,
          "StatusbarPlugin",
          "rebind addToStatusBar failed: %{public}s",
          err && typeof err.code === "number" ? `code=${err.code} msg=${err.message}` : String(e),
        );
      }
    });
  }

  private async removePlatformStatusBarSafe(ctx: common.UIAbilityContext): Promise<void> {
    if (deviceInfo.sdkApiVersion < 14) {
      return;
    }
    await new Promise<void>((resolve) => {
      try {
        statusBarManager.removeFromStatusBar(ctx, (_err: BusinessError) => {
          resolve();
        });
      } catch {
        resolve();
      }
    });
  }

  override async onDispose(): Promise<void> {
    this.disposed = true;
    await runStatusBarMutation(async (): Promise<void> => {
      const ownedContext = releaseStatusBarOwner(this);
      releasePixelMaps(this.iconPixelMaps);
      this.iconPixelMaps = [];
      releasePixelMaps(this.menuPixelMaps);
      this.menuPixelMaps = [];
      this.fallbackExecutor = null;
      this.lastAddedOpts = null;
      this.platformContext = null;
      if (ownedContext !== null) {
        await this.removePlatformStatusBarSafe(ownedContext);
      }
    });
  }

  private resolvePredefinedExecutor(context: BridgePluginContext): PredefinedActionExecutor {
    const wm = WindowManager.getInstance();
    let targetWindow: window.Window | undefined =
      wm.getLastInteractedWindow() ?? wm.getFocusedWindow() ?? undefined;
    if (targetWindow === undefined) {
      try {
        targetWindow = context.getWindowStage().getMainWindowSync();
      } catch {}
      if (targetWindow === undefined) {
        targetWindow = wm.getWindow(MAIN_WINDOW_ID);
      }
    }
    if (targetWindow !== undefined) {
      const existing = getPredefinedActionExecutor(targetWindow);
      if (existing !== null) {
        return existing;
      }
    }
    let resolvedHostCtx: common.UIAbilityContext | undefined = undefined;
    if (targetWindow !== undefined) {
      try {
        const hostContext = targetWindow.getUIContext().getHostContext() as
          | common.UIAbilityContext
          | undefined;
        if (hostContext !== undefined && hostContext !== null) {
          resolvedHostCtx = hostContext;
        }
      } catch {}
      if (resolvedHostCtx === undefined) {
        resolvedHostCtx = wm.getAbilityContextForWindow(targetWindow);
      }
      if (resolvedHostCtx === undefined) {
        const managedId = wm.findManagedWindowId(targetWindow);
        if (managedId !== undefined) {
          resolvedHostCtx = wm.getAbilityContext(managedId);
        } else if (targetWindow === wm.getWindow(MAIN_WINDOW_ID)) {
          resolvedHostCtx = wm.getAbilityContext(MAIN_WINDOW_ID);
        }
      }
    }
    let targetContext: common.UIAbilityContext | undefined = resolvedHostCtx;
    if (targetContext === undefined) {
      let ownMainWindow: window.Window | undefined = undefined;
      if (targetWindow !== undefined) {
        try {
          ownMainWindow = context.getWindowStage().getMainWindowSync();
        } catch {}
      }
      if (targetWindow === undefined || targetWindow === ownMainWindow) {
        targetContext = context.abilityContext;
      }
    }
    const resolvedContext = targetContext;
    const executor = new PredefinedActionExecutor(async (_code: number): Promise<void> => {
      await WindowManager.getInstance().terminateAllAbilityWindows();
    });
    if (resolvedContext !== undefined) {
      executor.setContext(resolvedContext);
    }
    if (targetWindow !== undefined) {
      const boundWindow = targetWindow;
      executor.setWindow(boundWindow);
      executor.setShowAboutFn((metadata: AboutMetadataData): void => {
        showStatusBarAboutDialog(boundWindow, metadata);
      });
    }
    this.fallbackExecutor = executor;
    return this.fallbackExecutor;
  }

  /**
   * The awaited `AsyncCallback` overload of addToStatusBar/removeFromStatusBar
   * is API 14+. Below that the callback never fires and the awaited Promise
   * never settles, hanging the bridge call forever — fail fast instead.
   */
  private ensureApi14(action: string): void {
    if (deviceInfo.sdkApiVersion < 14) {
      throw new Error(
        `${action} requires API level 14+ on OpenHarmony (current: ${deviceInfo.sdkApiVersion})`,
      );
    }
  }

  async invokeAsync(
    action: string,
    payload: BridgeTypedValue,
    context: BridgeCallContext,
  ): Promise<BridgeTypedValue> {
    if (this.disposed || !context.isActive()) {
      throw new Error("Statusbar bridge session is no longer active");
    }

    if (action === "add-items") {
      this.ensureApi14(action);
      const request = expectBridgeRequestType(
        payload,
        "ohos.statusbar",
        action,
        ADD_ITEMS_REQUEST_TYPE,
      ) as AddItemsRequest;
      if (!Number.isInteger(request.iconSize) || request.iconSize <= 0) {
        throw new Error("add-items.iconSize must be a positive integer");
      }
      assertOptionalUint8Array(request.whiteIcon as ESObject, "add-items.whiteIcon");
      assertOptionalUint8Array(request.blackIcon as ESObject, "add-items.blackIcon");
      const abilityContext = context.abilityContext;

      // API 26 can accept addToStatusBar without displaying anything on an
      // unsupported device. Check before allocating icons or changing handlers.
      // Older systems do not expose this query and retain their existing path.
      if (typeof statusBarManager.isStatusBarCapabilitySupported === "function") {
        let supported: boolean;
        try {
          supported = await statusBarManager.isStatusBarCapabilitySupported(abilityContext);
        } catch (error) {
          hilog.warn(
            DOMAIN,
            "StatusbarPlugin",
            "isStatusBarCapabilitySupported failed: %{public}s",
            String(error),
          );
          throw error as Error;
        }
        if (this.disposed || !context.isActive()) {
          throw new Error("Statusbar bridge session ended during capability query");
        }
        if (!supported) {
          throw new Error("Status bar capability is not supported in the current device state");
        }
      }

      // Build icons object from RGBA data
      const newIconPixelMaps: image.PixelMap[] = [];
      const newMenuPixelMaps: image.PixelMap[] = [];
      let whitePm: image.PixelMap | undefined = undefined;
      let blackPm: image.PixelMap | undefined = undefined;
      if (request.whiteIcon && request.whiteIcon.length > 0) {
        const pm = createPixelMapFromRgba(request.whiteIcon, request.iconSize);
        if (pm) {
          whitePm = pm;
          newIconPixelMaps.push(pm);
        }
        hilog.info(DOMAIN, "StatusbarPlugin", "add: white PixelMap %{public}s", pm ? "OK" : "NULL");
      }
      if (request.blackIcon && request.blackIcon.length > 0) {
        const pm = createPixelMapFromRgba(request.blackIcon, request.iconSize);
        if (pm) {
          blackPm = pm;
          newIconPixelMaps.push(pm);
        }
        hilog.info(DOMAIN, "StatusbarPlugin", "add: black PixelMap %{public}s", pm ? "OK" : "NULL");
      }
      const icons = resolveStatusBarIcons(whitePm, blackPm);
      if (!icons) {
        throw new Error("add: no valid icon data provided");
      }

      // Both add contracts flatten the quick operation into top-level fields.
      // Rebuild the nested shape expected by statusBarManager.addToStatusBar.
      //
      // IMPORTANT: use `??` (not `||`). An empty-string abilityName is the legacy
      // contract (ArkHelper.ets addToStatusBarWithRgba) meaning "no QuickOperation
      // panel — fire statusBarIconClick instead". `||` would treat "" as falsy
      // and substitute the main UIAbility name (e.g. "EntryAbility"), a singleton
      // already running; statusBarManager's getCurrentInstanceKey then throws
      // 16000078 "Multi-instance is not supported" → generic 401 "check param
      // error". `request.abilityName` arrives as a JS string from a Rust String
      // field (never null/undefined), so `??` only fills when it is genuinely
      // absent. See spec §7.5.
      const abilityName = request.abilityName ?? abilityContext.abilityInfo.name;
      const moduleName = request.moduleName ?? abilityContext.abilityInfo.moduleName;
      const quickOperation: statusBarManager.QuickOperation = {
        abilityName,
        title: request.title,
        height: request.height,
        moduleName,
        loadingStatus: request.loadingStatus,
      };
      const rawMenuGroups = request.menuGroups ?? [];
      let statusBarGroupMenu: statusBarManager.StatusBarGroupMenu[] = [];
      try {
        validateMenuGroups(rawMenuGroups);
        statusBarGroupMenu =
          rawMenuGroups.length > 0
            ? prepareStatusBarMenuGroups(
                rawMenuGroups,
                abilityContext.abilityInfo.name,
                abilityContext.abilityInfo.moduleName,
                newMenuPixelMaps,
              )
            : [];
      } catch (validationError) {
        releasePixelMaps(newIconPixelMaps);
        releasePixelMaps(newMenuPixelMaps);
        throw validationError instanceof Error
          ? validationError
          : new Error(String(validationError));
      }

      const hoverTips =
        request.hoverTips && request.hoverTips.length > 0 && request.hoverTips.length <= 128
          ? request.hoverTips
          : undefined;
      const opts: statusBarManager.StatusBarItem =
        hoverTips !== undefined
          ? {
              icons,
              quickOperation,
              statusBarGroupMenu,
              hoverTips,
            }
          : {
              icons,
              quickOperation,
              statusBarGroupMenu,
            };

      hilog.info(
        DOMAIN,
        "StatusbarPlugin",
        `add: quickOperation abilityName="${abilityName}" title="${request.title}" height=${request.height} moduleName=${moduleName} loadingStatus=${request.loadingStatus} menuLen=${statusBarGroupMenu.length}`,
      );

      return await runStatusBarMutation(async (): Promise<BridgeTypedValue> => {
        try {
          if (this.disposed || !context.isActive()) {
            throw new Error("Statusbar bridge session ended during add-items");
          }
          const hadPriorOwner = hasActiveStatusBarOwner();
          await new Promise<void>((resolve, reject) => {
            statusBarManager.addToStatusBar(abilityContext, opts, (err: BusinessError) => {
              if (err) {
                hilog.error(
                  DOMAIN,
                  "StatusbarPlugin",
                  "addToStatusBar callback err: %{public}d %{public}s",
                  err.code,
                  err.message,
                );
                reject(err);
                return;
              }
              resolve();
            });
          });
          if (this.disposed || !context.isActive()) {
            if (!hadPriorOwner) {
              await this.removePlatformStatusBarSafe(abilityContext);
            }
            throw new Error("Statusbar bridge session ended during add-items");
          }
          claimStatusBarOwner(this, this.getContext(), abilityContext);
          releasePixelMaps(this.iconPixelMaps);
          releasePixelMaps(this.menuPixelMaps);
          this.iconPixelMaps = newIconPixelMaps;
          this.menuPixelMaps = newMenuPixelMaps;
          this.lastAddedOpts = opts;
          this.platformContext = abilityContext;
          return { typeName: ACKNOWLEDGEMENT_TYPE, value: new BridgeAcknowledgement(true) };
        } catch (e) {
          releasePixelMaps(newIconPixelMaps);
          releasePixelMaps(newMenuPixelMaps);
          const err = e as BusinessError;
          if (err && typeof err.code === "number") {
            hilog.error(
              DOMAIN,
              "StatusbarPlugin",
              "add failed: %{public}d %{public}s",
              err.code,
              err.message,
            );
            throw new Error(`addToStatusBar failed: code=${err.code} msg=${err.message}`);
          }
          throw e instanceof Error ? e : new Error(String(e));
        }
      });
    }

    if (action === "remove") {
      this.ensureApi14(action);
      expectBridgeRequestType(payload, this.id, action, REMOVE_REQUEST_TYPE);
      const abilityContext = context.abilityContext;
      return await runStatusBarMutation(async (): Promise<BridgeTypedValue> => {
        if (this.disposed || !context.isActive()) {
          throw new Error("Statusbar bridge session ended during remove");
        }
        if (hasActiveStatusBarOwner() && !isStatusBarOwner(this)) {
          throw new Error("Cannot remove statusbar registration owned by another plugin instance");
        }
        try {
          // Await the AsyncCallback overload (API 14+): the tray backend issues
          // remove+add back-to-back and treats this handler's return as
          // "removal finished". The sync overload returns before SCB processes
          // the removal, so a following add lands while the old registration is
          // still live — and addToStatusBar documents duplicate registration as
          // a silent no-op ("同一个应用仅支持添加一个图标，重复添加无效"),
          // leaving the old icon rendered.
          await new Promise<void>((resolve, reject) => {
            statusBarManager.removeFromStatusBar(abilityContext, (err: BusinessError) => {
              if (err) {
                hilog.error(
                  DOMAIN,
                  "StatusbarPlugin",
                  "remove callback err: %{public}d %{public}s",
                  err.code,
                  err.message,
                );
                reject(err);
                return;
              }
              resolve();
            });
          });
        } catch (e) {
          const err = e as BusinessError;
          hilog.error(
            DOMAIN,
            "StatusbarPlugin",
            "remove failed: %{public}d %{public}s",
            err.code,
            err.message,
          );
          throw new Error(`removeFromStatusBar failed: code=${err.code} msg=${err.message}`);
        }
        releaseStatusBarOwner(this);
        releasePixelMaps(this.iconPixelMaps);
        this.iconPixelMaps = [];
        releasePixelMaps(this.menuPixelMaps);
        this.menuPixelMaps = [];
        this.lastAddedOpts = null;
        this.platformContext = null;
        if (this.disposed || !context.isActive()) {
          throw new Error("Statusbar bridge session ended during remove");
        }
        return { typeName: ACKNOWLEDGEMENT_TYPE, value: new BridgeAcknowledgement(true) };
      });
    }

    if (action === "update-icon") {
      const request = expectBridgeRequestType(
        payload,
        "ohos.statusbar",
        action,
        UPDATE_ICON_REQUEST_TYPE,
      ) as UpdateIconRequest;
      if (!Number.isInteger(request.iconSize) || request.iconSize <= 0) {
        throw new Error("update-icon.iconSize must be a positive integer");
      }
      assertOptionalUint8Array(request.whiteIcon as ESObject, "update-icon.whiteIcon");
      assertOptionalUint8Array(request.blackIcon as ESObject, "update-icon.blackIcon");
      const abilityContext = context.abilityContext;
      const newIconPixelMaps: image.PixelMap[] = [];
      let whitePm: image.PixelMap | undefined = undefined;
      let blackPm: image.PixelMap | undefined = undefined;
      if (request.whiteIcon && request.whiteIcon.length > 0) {
        const pm = createPixelMapFromRgba(request.whiteIcon, request.iconSize);
        if (pm) {
          whitePm = pm;
          newIconPixelMaps.push(pm);
        }
      }
      if (request.blackIcon && request.blackIcon.length > 0) {
        const pm = createPixelMapFromRgba(request.blackIcon, request.iconSize);
        if (pm) {
          blackPm = pm;
          newIconPixelMaps.push(pm);
        }
      }
      const icons = resolveStatusBarIcons(whitePm, blackPm);
      if (!icons) {
        throw new Error("update-icon: no valid icon data provided");
      }
      return await runStatusBarMutation(async (): Promise<BridgeTypedValue> => {
        try {
          if (this.disposed || !context.isActive()) {
            throw new Error("Statusbar bridge session ended during update-icon");
          }
          if (!isStatusBarOwner(this)) {
            throw new Error(`Statusbar action '${action}' requires active statusbar ownership`);
          }
          statusBarManager.updateStatusBarIcon(abilityContext, icons);
          releasePixelMaps(this.iconPixelMaps);
          this.iconPixelMaps = newIconPixelMaps;
          // Keep the cached add options in sync so a later ui-context-ready rebind re-registers
          // the current icon instead of released PixelMaps from the original add-items call.
          const previous = this.lastAddedOpts;
          if (previous !== null) {
            this.lastAddedOpts =
              previous.hoverTips !== undefined
                ? {
                    icons,
                    quickOperation: previous.quickOperation,
                    statusBarGroupMenu: previous.statusBarGroupMenu ?? [],
                    hoverTips: previous.hoverTips,
                  }
                : {
                    icons,
                    quickOperation: previous.quickOperation,
                    statusBarGroupMenu: previous.statusBarGroupMenu ?? [],
                  };
          }
          return { typeName: ACKNOWLEDGEMENT_TYPE, value: new BridgeAcknowledgement(true) };
        } catch (e) {
          releasePixelMaps(newIconPixelMaps);
          const err = e as BusinessError;
          if (err && typeof err.code === "number") {
            hilog.error(
              DOMAIN,
              "StatusbarPlugin",
              "update-icon failed: %{public}d %{public}s",
              err.code,
              err.message,
            );
            throw new Error(`updateStatusBarIcon failed: code=${err.code} msg=${err.message}`);
          }
          throw e instanceof Error ? e : new Error(String(e));
        }
      });
    }

    if (action === "update-menu-items") {
      const request = expectBridgeRequestType(
        payload,
        "ohos.statusbar",
        action,
        UPDATE_MENU_ITEMS_REQUEST_TYPE,
      ) as UpdateMenuItemsRequest;
      const abilityContext = context.abilityContext;
      validateMenuGroups(request.menuGroups);
      const newMenuPixelMaps: image.PixelMap[] = [];
      const statusBarGroupMenu = prepareStatusBarMenuGroups(
        request.menuGroups,
        abilityContext.abilityInfo.name,
        abilityContext.abilityInfo.moduleName,
        newMenuPixelMaps,
      );
      return await runStatusBarMutation(async (): Promise<BridgeTypedValue> => {
        try {
          if (this.disposed || !context.isActive()) {
            throw new Error("Statusbar bridge session ended during update-menu-items");
          }
          if (!isStatusBarOwner(this)) {
            throw new Error(`Statusbar action '${action}' requires active statusbar ownership`);
          }
          statusBarManager.updateStatusBarMenu(abilityContext, statusBarGroupMenu);
          releasePixelMaps(this.menuPixelMaps);
          this.menuPixelMaps = newMenuPixelMaps;
          // Keep the cached add options in sync so a later ui-context-ready rebind re-registers
          // the current menu instead of released PixelMaps from the original add-items call.
          const previous = this.lastAddedOpts;
          if (previous !== null) {
            this.lastAddedOpts =
              previous.hoverTips !== undefined
                ? {
                    icons: previous.icons,
                    quickOperation: previous.quickOperation,
                    statusBarGroupMenu,
                    hoverTips: previous.hoverTips,
                  }
                : {
                    icons: previous.icons,
                    quickOperation: previous.quickOperation,
                    statusBarGroupMenu,
                  };
          }
          return { typeName: ACKNOWLEDGEMENT_TYPE, value: new BridgeAcknowledgement(true) };
        } catch (e) {
          releasePixelMaps(newMenuPixelMaps);
          const err = e as BusinessError;
          if (err && typeof err.code === "number") {
            hilog.error(
              DOMAIN,
              "StatusbarPlugin",
              "update-menu-items failed: %{public}d %{public}s",
              err.code,
              err.message,
            );
            throw new Error(`updateStatusBarMenu failed: code=${err.code} msg=${err.message}`);
          }
          throw e instanceof Error ? e : new Error(String(e));
        }
      });
    }

    if (action === "update-tips") {
      const request = expectBridgeRequestType(
        payload,
        "ohos.statusbar",
        action,
        UPDATE_TIPS_REQUEST_TYPE,
      ) as UpdateTipsRequest;
      if (typeof request.tips !== "string") {
        throw new Error("update-tips.tips must be a string");
      }
      const abilityContext = context.abilityContext;
      return await runStatusBarMutation(async (): Promise<BridgeTypedValue> => {
        if (this.disposed || !context.isActive()) {
          throw new Error("Statusbar bridge session ended during update-tips");
        }
        if (!isStatusBarOwner(this)) {
          throw new Error(`Statusbar action '${action}' requires active statusbar ownership`);
        }
        try {
          await statusBarManager.updateStatusBarHoverTips(abilityContext, request.tips);
          if (this.disposed || !context.isActive()) {
            throw new Error("Statusbar bridge session ended during update-tips");
          }
          // Keep the cached add options in sync so a later ui-context-ready rebind restores the
          // latest hover tips rather than the ones captured at add-items time.
          const previous = this.lastAddedOpts;
          if (previous !== null) {
            this.lastAddedOpts =
              request.tips.length > 0
                ? {
                    icons: previous.icons,
                    quickOperation: previous.quickOperation,
                    statusBarGroupMenu: previous.statusBarGroupMenu ?? [],
                    hoverTips: request.tips,
                  }
                : {
                    icons: previous.icons,
                    quickOperation: previous.quickOperation,
                    statusBarGroupMenu: previous.statusBarGroupMenu ?? [],
                  };
          }
          return { typeName: ACKNOWLEDGEMENT_TYPE, value: new BridgeAcknowledgement(true) };
        } catch (e) {
          const err = e as BusinessError;
          if (err && typeof err.code === "number") {
            hilog.error(
              DOMAIN,
              "StatusbarPlugin",
              "update-tips failed: %{public}d %{public}s",
              err.code,
              err.message,
            );
            throw new Error(`updateStatusBarHoverTips failed: code=${err.code} msg=${err.message}`);
          }
          throw e instanceof Error ? e : new Error(String(e));
        }
      });
    }

    // The tray backend's execute_predefined_action (tray-icon/src/platform_impl/ohos/event.rs)
    // calls the ohos.statusbar facade's execute_predefined → this action. Previously this
    // threw "Unsupported ohos.statusbar action 'execute-predefined'" so copy/Minimize/etc.
    // silently dropped (Rust side map_err→warn swallowed it). MenuPlugin.ets has the same
    // handler for ohos.menu; mirror it here so tray predefined items run the same executor.
    if (action === "execute-predefined") {
      const request = expectBridgeRequestType(
        payload,
        "ohos.statusbar",
        action,
        PREDEFINED_REQUEST_TYPE,
      ) as PredefinedRequest;
      if (typeof request.action !== "string" || !request.action) {
        throw new Error("execute-predefined.action must be a non-empty string");
      }
      const executor = this.resolvePredefinedExecutor(context);
      const actionType = request.action as PredefinedType;
      hilog.info(DOMAIN, "StatusbarPlugin", "execute-predefined '%{public}s'", request.action);
      await executor.execute(actionType, request.aboutMetadata);
      if (this.disposed || !context.isActive()) {
        throw new Error("Statusbar bridge session ended during execute-predefined");
      }
      return { typeName: ACKNOWLEDGEMENT_TYPE, value: new BridgeAcknowledgement(true) };
    }

    throw new Error(`Unsupported ohos.statusbar action '${action}'`);
  }
}
