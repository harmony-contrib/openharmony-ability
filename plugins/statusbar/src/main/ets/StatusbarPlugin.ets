import { common } from "@kit.AbilityKit";
import { image } from "@kit.ImageKit";
import { window } from "@kit.ArkUI";
import { BusinessError } from "@kit.BasicServicesKit";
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
  type StatusBarGroupMenu,
  type StatusBarIcon,
  type StatusBarItem,
  type StatusbarPlatformProvider,
  type StatusbarPluginOptions,
  type StatusBarQuickOperation,
  UnsupportedStatusbarPlatformProvider,
} from "./StatusBarTypes";
import {
  claimStatusBarOwner,
  createPixelMapFromRgba,
  hasActiveStatusBarOwner,
  hasActiveStatusBarOwnerForProvider,
  isStatusBarOwner,
  prepareStatusBarMenuGroups,
  releaseStatusBarOwner,
  retireConflictingStatusBarProvider,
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
  menuGroups?: StatusBarGroupMenu[];
  /** Hover tooltip text (max 128 chars). */
  hoverTips?: string;
}

interface UpdateIconRequest {
  whiteIcon?: Uint8Array;
  blackIcon?: Uint8Array;
  iconSize: number;
}

interface UpdateMenuItemsRequest {
  menuGroups: StatusBarGroupMenu[];
}

interface UpdateTipsRequest {
  tips: string;
}

interface PredefinedRequest {
  action: string;
  /** About-panel metadata; only read by the `about` action. */
  aboutMetadata?: AboutMetadataData;
}

function isStatusbarPlatformProvider(
  value: StatusbarPlatformProvider | StatusbarPluginOptions,
): boolean {
  const candidate = value as StatusbarPlatformProvider;
  return (
    typeof candidate.addToStatusBar === "function" &&
    typeof candidate.removeFromStatusBar === "function" &&
    typeof candidate.updateStatusBarIcon === "function" &&
    typeof candidate.updateStatusBarMenu === "function" &&
    typeof candidate.updateStatusBarHoverTips === "function" &&
    typeof candidate.onIconClick === "function" &&
    typeof candidate.offIconClick === "function" &&
    typeof candidate.onRightMenuClick === "function" &&
    typeof candidate.offRightMenuClick === "function"
  );
}

function assertOptionalUint8Array(value: ESObject, field: string): void {
  if (value !== undefined && value !== null && !(value instanceof Uint8Array)) {
    throw new Error(`${field} must be a Uint8Array`);
  }
}

function validateMenuGroups(groups: StatusBarGroupMenu[]): void {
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
 * Routes status bar icon management from Rust consumers to an injected
 * `StatusbarPlatformProvider` (defaulting to `UnsupportedStatusbarPlatformProvider`
 * on pure OpenHarmony; pass `HmsStatusbarProvider` from
 * `@ohos-rs/ability-plugin-statusbar-hms` on HarmonyOS).
 *
 * Plugin ID: `ohos.statusbar`
 * Required contexts: ability (needs UIAbilityContext for tray calls)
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

  private readonly provider: StatusbarPlatformProvider;
  private readonly providerConfigured: boolean;
  private iconPixelMaps: image.PixelMap[] = [];
  private menuPixelMaps: image.PixelMap[] = [];
  private fallbackExecutor: PredefinedActionExecutor | null = null;
  private disposed: boolean = false;

  constructor(optionsOrProvider?: StatusbarPlatformProvider | StatusbarPluginOptions) {
    super();
    let resolvedProvider: StatusbarPlatformProvider | undefined = undefined;
    if (optionsOrProvider !== undefined) {
      if (isStatusbarPlatformProvider(optionsOrProvider)) {
        resolvedProvider = optionsOrProvider as StatusbarPlatformProvider;
      } else {
        resolvedProvider = (optionsOrProvider as StatusbarPluginOptions).provider;
      }
    }
    this.providerConfigured = resolvedProvider !== undefined;
    this.provider = resolvedProvider ?? new UnsupportedStatusbarPlatformProvider();
  }

  override onInstall(_context: BridgePluginHookContext): void {
    // Ownership of the process-wide tray click handlers is claimed only when add-items succeeds.
  }

  private async removePlatformStatusBarSafe(ctx: common.UIAbilityContext): Promise<void> {
    try {
      await this.provider.removeFromStatusBar(ctx);
    } catch {}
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
      if (resolvedContext === undefined) {
        throw new Error("quit: unable to resolve Ability context for target window");
      }
      await resolvedContext.terminateSelf();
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

  private releaseOwnedPixelMaps(): void {
    releasePixelMaps(this.iconPixelMaps);
    this.iconPixelMaps = [];
    releasePixelMaps(this.menuPixelMaps);
    this.menuPixelMaps = [];
  }

  private assertTrayProviderConfigured(): void {
    if (!this.providerConfigured) {
      throw new Error(
        "Unsupported: status bar tray requires an HMS or custom StatusbarPlatformProvider",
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
      this.assertTrayProviderConfigured();
      const rawMenuGroups = request.menuGroups ?? [];
      validateMenuGroups(rawMenuGroups);
      const abilityContext = context.abilityContext;

      return await runStatusBarMutation(async (): Promise<BridgeTypedValue> => {
        if (this.disposed || !context.isActive()) {
          throw new Error("Statusbar bridge session ended during add-items");
        }

        // Query provider support inside the mutation queue so concurrent or
        // back-to-back remove/update calls cannot overtake add-items while
        // isSupported awaits platform IPC.
        if (typeof this.provider.isSupported === "function") {
          let supported: boolean;
          try {
            supported = await this.provider.isSupported(abilityContext);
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
          hilog.info(
            DOMAIN,
            "StatusbarPlugin",
            "add: white PixelMap %{public}s",
            pm ? "OK" : "NULL",
          );
        }
        if (request.blackIcon && request.blackIcon.length > 0) {
          const pm = createPixelMapFromRgba(request.blackIcon, request.iconSize);
          if (pm) {
            blackPm = pm;
            newIconPixelMaps.push(pm);
          }
          hilog.info(
            DOMAIN,
            "StatusbarPlugin",
            "add: black PixelMap %{public}s",
            pm ? "OK" : "NULL",
          );
        }
        const fallbackIcon = whitePm ?? blackPm;
        if (!fallbackIcon) {
          releasePixelMaps(newIconPixelMaps);
          throw new Error("add: no valid icon data provided");
        }
        const icons: StatusBarIcon = {
          white: whitePm ?? fallbackIcon,
          black: blackPm ?? fallbackIcon,
        };

        // Both add contracts flatten the quick operation into top-level fields.
        // Rebuild the nested shape expected by the platform tray provider.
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
        const quickOperation: StatusBarQuickOperation = {
          abilityName,
          title: request.title,
          height: request.height,
          moduleName,
          loadingStatus: request.loadingStatus,
        };
        let statusBarGroupMenu: StatusBarGroupMenu[] = [];
        try {
          statusBarGroupMenu =
            rawMenuGroups.length > 0
              ? prepareStatusBarMenuGroups(
                  rawMenuGroups,
                  abilityContext.abilityInfo.name,
                  abilityContext.abilityInfo.moduleName,
                  newMenuPixelMaps,
                )
              : [];
        } catch (preparationError) {
          releasePixelMaps(newIconPixelMaps);
          releasePixelMaps(newMenuPixelMaps);
          throw preparationError instanceof Error
            ? preparationError
            : new Error(String(preparationError));
        }

        const hoverTips =
          request.hoverTips && request.hoverTips.length > 0 && request.hoverTips.length <= 128
            ? request.hoverTips
            : undefined;
        const opts: StatusBarItem =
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

        try {
          await retireConflictingStatusBarProvider(this, this.provider);
          if (this.disposed || !context.isActive()) {
            releasePixelMaps(newIconPixelMaps);
            releasePixelMaps(newMenuPixelMaps);
            throw new Error("Statusbar bridge session ended during add-items");
          }
          const hadSameProviderOwner = hasActiveStatusBarOwnerForProvider(this.provider);
          await this.provider.addToStatusBar(abilityContext, opts);
          if (this.disposed || !context.isActive()) {
            if (!hadSameProviderOwner) {
              await this.removePlatformStatusBarSafe(abilityContext);
            }
            releasePixelMaps(newIconPixelMaps);
            releasePixelMaps(newMenuPixelMaps);
            throw new Error("Statusbar bridge session ended during add-items");
          }
          claimStatusBarOwner(this, this.getContext(), abilityContext, this.provider, (): void => {
            this.releaseOwnedPixelMaps();
          });
          releasePixelMaps(this.iconPixelMaps);
          releasePixelMaps(this.menuPixelMaps);
          this.iconPixelMaps = newIconPixelMaps;
          this.menuPixelMaps = newMenuPixelMaps;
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
      expectBridgeRequestType(payload, this.id, action, REMOVE_REQUEST_TYPE);
      this.assertTrayProviderConfigured();
      const abilityContext = context.abilityContext;
      return await runStatusBarMutation(async (): Promise<BridgeTypedValue> => {
        if (this.disposed || !context.isActive()) {
          throw new Error("Statusbar bridge session ended during remove");
        }
        if (hasActiveStatusBarOwner() && !isStatusBarOwner(this)) {
          throw new Error("Cannot remove statusbar registration owned by another plugin instance");
        }
        try {
          await this.provider.removeFromStatusBar(abilityContext);
        } catch (e) {
          const err = e as BusinessError;
          if (err && typeof err.code === "number") {
            hilog.error(
              DOMAIN,
              "StatusbarPlugin",
              "remove failed: %{public}d %{public}s",
              err.code,
              err.message,
            );
            throw new Error(`removeFromStatusBar failed: code=${err.code} msg=${err.message}`);
          }
          throw e instanceof Error ? e : new Error(String(e));
        }
        releaseStatusBarOwner(this);
        releasePixelMaps(this.iconPixelMaps);
        this.iconPixelMaps = [];
        releasePixelMaps(this.menuPixelMaps);
        this.menuPixelMaps = [];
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
      this.assertTrayProviderConfigured();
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
      const fallbackIcon = whitePm ?? blackPm;
      if (!fallbackIcon) {
        throw new Error("update-icon: no valid icon data provided");
      }
      const icons: StatusBarIcon = {
        white: whitePm ?? fallbackIcon,
        black: blackPm ?? fallbackIcon,
      };
      return await runStatusBarMutation(async (): Promise<BridgeTypedValue> => {
        let installed = false;
        try {
          if (this.disposed || !context.isActive()) {
            throw new Error("Statusbar bridge session ended during update-icon");
          }
          if (!isStatusBarOwner(this)) {
            throw new Error(`Statusbar action '${action}' requires active statusbar ownership`);
          }
          await this.provider.updateStatusBarIcon(abilityContext, icons);
          installed = true;
          releasePixelMaps(this.iconPixelMaps);
          this.iconPixelMaps = newIconPixelMaps;
          if (this.disposed || !context.isActive()) {
            throw new Error("Statusbar bridge session ended during update-icon");
          }
          return { typeName: ACKNOWLEDGEMENT_TYPE, value: new BridgeAcknowledgement(true) };
        } catch (e) {
          if (!installed) {
            releasePixelMaps(newIconPixelMaps);
          }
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
      this.assertTrayProviderConfigured();
      const abilityContext = context.abilityContext;
      validateMenuGroups(request.menuGroups);
      const newMenuPixelMaps: image.PixelMap[] = [];
      let statusBarGroupMenu: StatusBarGroupMenu[] = [];
      try {
        statusBarGroupMenu = prepareStatusBarMenuGroups(
          request.menuGroups,
          abilityContext.abilityInfo.name,
          abilityContext.abilityInfo.moduleName,
          newMenuPixelMaps,
        );
      } catch (preparationError) {
        releasePixelMaps(newMenuPixelMaps);
        throw preparationError instanceof Error
          ? preparationError
          : new Error(String(preparationError));
      }
      return await runStatusBarMutation(async (): Promise<BridgeTypedValue> => {
        let installed = false;
        try {
          if (this.disposed || !context.isActive()) {
            throw new Error("Statusbar bridge session ended during update-menu-items");
          }
          if (!isStatusBarOwner(this)) {
            throw new Error(`Statusbar action '${action}' requires active statusbar ownership`);
          }
          await this.provider.updateStatusBarMenu(abilityContext, statusBarGroupMenu);
          installed = true;
          releasePixelMaps(this.menuPixelMaps);
          this.menuPixelMaps = newMenuPixelMaps;
          if (this.disposed || !context.isActive()) {
            throw new Error("Statusbar bridge session ended during update-menu-items");
          }
          return { typeName: ACKNOWLEDGEMENT_TYPE, value: new BridgeAcknowledgement(true) };
        } catch (e) {
          if (!installed) {
            releasePixelMaps(newMenuPixelMaps);
          }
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
      this.assertTrayProviderConfigured();
      const abilityContext = context.abilityContext;
      return await runStatusBarMutation(async (): Promise<BridgeTypedValue> => {
        if (this.disposed || !context.isActive()) {
          throw new Error("Statusbar bridge session ended during update-tips");
        }
        if (!isStatusBarOwner(this)) {
          throw new Error(`Statusbar action '${action}' requires active statusbar ownership`);
        }
        try {
          await this.provider.updateStatusBarHoverTips(abilityContext, request.tips);
          if (this.disposed || !context.isActive()) {
            throw new Error("Statusbar bridge session ended during update-tips");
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
