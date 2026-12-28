import { window, UIContext } from "@kit.ArkUI";
import { common } from "@kit.AbilityKit";
import { BusinessError, deviceInfo } from "@kit.BasicServicesKit";
import display from "@ohos.display";
import { hilog } from "@kit.PerformanceAnalysisKit";
import * as FloatPage from "../components/FloatPage";
import { getMenuBarPort } from "../components/MenuBarRegistry";
import { DOMAIN } from "../helper/constants";
import { SubWindowOptions } from "../ability/type";
import {
  WindowAvoidAreaEventWrap,
  WindowRectEventWrap,
  WindowRectSnapshot,
} from "./WindowEventTypes";
import {
  buildRectEventWrapFromSnapshot,
  cloneWindowRectSnapshot,
  hasWindowRectSnapshotChanged,
  readActiveWindowAvoidAreas,
  readWindowRectSample,
  readWindowRectSnapshot,
  resolveWindowPosition,
  undefinedRectChangeReason,
} from "./WindowRectSampler";
import { applySystemWindowDecorations, inactiveContainerColor } from "./WindowModeResolver";

// API 26 adds this option. A local extension keeps the HAR compilable with older SDK declarations
// while the runtime SDK-version guard below still controls whether it is sent.
export interface SubWindowOptionsWithLoosenedZLevel extends window.SubWindowOptions {
  zLevelAboveParentLoosened?: boolean;
}

export const INDEPENDENT_WINDOW_ID_PARAMETER = "openharmony.ability.windowId";

export interface WindowEntry {
  window: window.Window;
  storage?: LocalStorage;
  ownerStage?: window.WindowStage;
  ownerContext?: common.UIAbilityContext;
  focusOnShow?: boolean;
  rectChangeHandler?: (options: window.RectChangeOptions) => void;
  avoidAreaChangeHandler?: (options: window.AvoidAreaOptions) => void;
  focusChangeHandler?: (eventType: window.WindowEventType) => void;
  lastRectSnapshot?: WindowRectSnapshot;
  rectLayoutRevision?: number;
  destroying: boolean;
  destroyPromise?: Promise<void>;
}

export interface WindowOwner {
  ownerStage?: window.WindowStage;
  ownerContext?: common.UIAbilityContext;
  hasModuleOwner?: boolean;
  independentWindowAbility?: string;
}

interface DeferredAbilityWindow extends WindowOwner {
  options: SubWindowOptions;
  start: () => void;
  cancel: () => void;
}

interface PendingAbilityWindow {
  options: SubWindowOptions;
  resolve: () => void;
  reject: (error: Error) => void;
  claimed: boolean;
  canceled: boolean;
}

interface WindowIntakeResult {
  creation?: Promise<number>;
}

/**
 * Narrow host interface connecting `ManagedWindowCreator` to `WindowManager` without
 * creating a circular class dependency.
 */
export interface ManagedWindowCreatorHost {
  readonly supportsSubWindowOptions: boolean;
  getFallbackContext: () => common.UIAbilityContext;
  getStage: (windowId: number) => window.WindowStage | undefined;
  getStageContext: (windowId: number) => common.UIAbilityContext | undefined;
  findStageContext?: (stage: window.WindowStage) => common.UIAbilityContext | undefined;
  isStageActive?: (stage: window.WindowStage) => boolean;
  isStageRetired?: (stage: window.WindowStage) => boolean;
  hasStage: (windowId: number) => boolean;
  hasWindow: (windowId: number) => boolean;
  getWindow: (windowId: number) => window.Window | undefined;
  getWindowEntry: (windowId: number) => WindowEntry | undefined;
  isWindowDestroying: (windowId: number) => boolean;
  registerWindowEntry: (windowId: number, entry: WindowEntry) => void;
  isUIAbilityMainWindow: (windowId: number) => boolean;
  isUIAbilityWindow: (win: window.Window, hintWindowId?: number) => boolean;
  getFocusedWindow: () => window.Window | null;
  getLastFocusedWindowId: () => number;
  registerUIAbilityStage: (
    windowId: number,
    stage: window.WindowStage,
    context: common.UIAbilityContext,
    transparent: boolean,
    trackWindow: boolean,
  ) => void;
  clearWindowState: (windowId: number) => void;
  terminateAbilityWindow: (windowId: number, cleanupAfter: boolean) => Promise<void>;
  destroyFloatingWindow: (windowId: number) => Promise<void>;
  registerUIContext: (windowId: number, ctx: UIContext) => void;
  registerEntryFocusTracking: (win: window.Window, windowId: number, entry: WindowEntry) => void;
  registerEntryCloseListener: (win: window.Window, windowId: number, entry: WindowEntry) => void;
  onSystemWindowRecover: (win: window.Window) => boolean;
  hasRectChangeListeners: () => boolean;
  emitRectChange: (event: WindowRectEventWrap) => void;
  emitAvoidAreaChange: (event: WindowAvoidAreaEventWrap) => void;
  isWindowIntakePending: (windowId: number) => boolean;
  markWindowIntakeComplete: (windowId: number) => void;
  isWindowSessionActive?: (sessionId: string | undefined, windowId: number) => boolean;
  supportsIndependentAbilityWindow?: () => boolean;
}

function isInt32(value: number): boolean {
  return Number.isInteger(value) && value >= -2147483648 && value <= 2147483647;
}

// The N-API boundary keeps the four existing field names. Each pair represents
// one optional operation, including for callers that construct options in ArkTS.
function validateInitialBounds(opts: SubWindowOptions): void {
  if (opts.width !== undefined || opts.height !== undefined) {
    if (
      opts.width === undefined ||
      opts.height === undefined ||
      !isInt32(opts.width) ||
      !isInt32(opts.height) ||
      opts.width <= 0 ||
      opts.height <= 0
    ) {
      throw new Error("Window width and height must be supplied together as positive integers");
    }
  }
  if (opts.x !== undefined || opts.y !== undefined) {
    if (opts.x === undefined || opts.y === undefined || !isInt32(opts.x) || !isInt32(opts.y)) {
      throw new Error("Window x and y must be supplied together as integers");
    }
  }
}

function buildSubWindowOptions(
  opts: SubWindowOptions,
  allowLoosenedZLevel: boolean,
): window.SubWindowOptions {
  const windowOptions: SubWindowOptionsWithLoosenedZLevel = {
    title: "",
    decorEnabled: false,
    isModal: opts.modal ?? false,
  };
  if (deviceInfo.sdkApiVersion >= 19) {
    windowOptions.maximizeSupported = true;
  }
  if (allowLoosenedZLevel && deviceInfo.sdkApiVersion >= 26 && opts.independent === true) {
    windowOptions.zLevelAboveParentLoosened = true;
  }
  return windowOptions;
}

/**
 * Cohesive owner for managed sub-window (`FloatPage`) and independent `NativeWindowAbility`
 * creation, deferred creation configuration, and rollback/settlement tracking.
 */
export class ManagedWindowCreator {
  private readonly host: ManagedWindowCreatorHost;
  private readonly creatingWindows: Map<number, Promise<number>> = new Map();
  private readonly pendingAbilityWindows: Map<number, PendingAbilityWindow> = new Map();
  private readonly deferredAbilityWindows: Map<number, DeferredAbilityWindow> = new Map();
  private readonly intakeWaiters: Map<number, Array<(creation?: Promise<number>) => void>> =
    new Map();

  constructor(host: ManagedWindowCreatorHost) {
    this.host = host;
  }

  private async waitForWindowIntakeInternal(windowId: number): Promise<WindowIntakeResult> {
    if (!Number.isSafeInteger(windowId) || windowId <= 0) {
      return {};
    }
    const existingCreation = this.creatingWindows.get(windowId);
    if (existingCreation !== undefined) {
      existingCreation.catch((): void => {});
      return { creation: existingCreation };
    }
    if (
      this.deferredAbilityWindows.has(windowId) ||
      this.pendingAbilityWindows.has(windowId) ||
      this.host.hasWindow(windowId) ||
      this.host.hasStage(windowId) ||
      !this.host.isWindowIntakePending(windowId)
    ) {
      return {};
    }
    return await new Promise<WindowIntakeResult>((resolve) => {
      const waiter = (creation?: Promise<number>): void => {
        resolve({ creation });
      };
      const waiters = this.intakeWaiters.get(windowId);
      if (waiters !== undefined) {
        waiters.push(waiter);
      } else {
        this.intakeWaiters.set(windowId, [waiter]);
      }
    });
  }

  async waitForWindowIntake(windowId: number): Promise<void> {
    await this.waitForWindowIntakeInternal(windowId);
  }

  notifyWindowIntake(windowId: number, creation?: Promise<number>): void {
    this.host.markWindowIntakeComplete(windowId);
    const waiters = this.intakeWaiters.get(windowId);
    if (waiters === undefined) {
      return;
    }
    this.intakeWaiters.delete(windowId);
    if (creation !== undefined) {
      creation.catch((): void => {});
    }
    for (const resolve of waiters) {
      resolve(creation);
    }
  }

  releaseWindowIntakeRange(minWindowId: number, maxWindowId: number): void {
    for (const windowId of Array.from(this.intakeWaiters.keys())) {
      if (windowId >= minWindowId && windowId <= maxWindowId) {
        const waiters = this.intakeWaiters.get(windowId);
        this.intakeWaiters.delete(windowId);
        if (waiters !== undefined) {
          for (const resolve of waiters) {
            resolve(undefined);
          }
        }
      }
    }
    for (const windowId of Array.from(this.deferredAbilityWindows.keys())) {
      if (windowId >= minWindowId && windowId <= maxWindowId) {
        this.cancelDeferredWindowCreation(windowId);
      }
    }
    for (const windowId of Array.from(this.pendingAbilityWindows.keys())) {
      if (windowId >= minWindowId && windowId <= maxWindowId) {
        this.cancelPendingWindow(windowId);
      }
    }
  }

  async waitForWindowCreation(windowId: number): Promise<void> {
    const intake = await this.waitForWindowIntakeInternal(windowId);
    if (this.isWindowCreationDeferred(windowId)) {
      throw new Error(`Window ${windowId} is not ready: show the deferred window first`);
    }
    const creation = this.creatingWindows.get(windowId) ?? intake.creation;
    if (creation !== undefined) {
      await creation;
      if (!this.host.hasWindow(windowId) && !this.host.hasStage(windowId)) {
        throw new Error(`Window ${windowId} creation was canceled`);
      }
    }
  }

  async waitForWindowCreationAfterIntake(
    windowId: number,
    afterIntake: () => boolean,
  ): Promise<boolean> {
    const intake = await this.waitForWindowIntakeInternal(windowId);
    if (afterIntake()) {
      return true;
    }
    if (this.isWindowCreationDeferred(windowId)) {
      throw new Error(`Window ${windowId} is not ready: show the deferred window first`);
    }
    const creation = this.creatingWindows.get(windowId) ?? intake.creation;
    if (creation !== undefined) {
      await creation;
      if (!this.host.hasWindow(windowId) && !this.host.hasStage(windowId)) {
        throw new Error(`Window ${windowId} creation was canceled`);
      }
    }
    return false;
  }

  async cancelDeferredOrWaitForCreation(
    windowId: number,
    beforeCancel?: () => void,
  ): Promise<boolean> {
    const intake = await this.waitForWindowIntakeInternal(windowId);
    beforeCancel?.();
    if (this.cancelDeferredWindowCreation(windowId)) {
      const creation = this.creatingWindows.get(windowId) ?? intake.creation;
      if (creation) {
        await creation;
      }
      return true;
    }
    if (this.isWindowCreationDeferred(windowId)) {
      throw new Error(`Window ${windowId} is not ready: show the deferred window first`);
    }
    const creation = this.creatingWindows.get(windowId) ?? intake.creation;
    if (creation) {
      await creation;
    }
    return false;
  }

  async createSubWindow(opts: SubWindowOptions, owner?: WindowOwner): Promise<number> {
    const existingCreation = this.creatingWindows.get(opts.windowId);
    if (existingCreation !== undefined) {
      this.notifyWindowIntake(opts.windowId, existingCreation);
      throw new Error(`Window ${opts.windowId} is already being created`);
    }
    let creation: Promise<number> | undefined = undefined;
    try {
      creation = this.createSubWindowImpl(opts, owner);
      this.creatingWindows.set(opts.windowId, creation);
    } finally {
      this.notifyWindowIntake(opts.windowId, creation);
    }
    try {
      return await creation;
    } finally {
      if (this.creatingWindows.get(opts.windowId) === creation) {
        this.creatingWindows.delete(opts.windowId);
      }
    }
  }

  hasPendingAbilityWindow(windowId: number): boolean {
    const pending = this.pendingAbilityWindows.get(windowId);
    return pending !== undefined && !pending.claimed && !pending.canceled;
  }

  isWindowCreationDeferred(windowId: number): boolean {
    return this.deferredAbilityWindows.has(windowId);
  }

  /** Mutate creation parameters without foregrounding a hidden Ability. */
  configureDeferredWindow(
    windowId: number,
    configure: (options: SubWindowOptions) => void,
  ): boolean {
    const deferred = this.deferredAbilityWindows.get(windowId);
    if (!deferred) {
      return false;
    }
    configure(deferred.options);
    return true;
  }

  startDeferredWindowCreation(windowId: number): void {
    const deferred = this.deferredAbilityWindows.get(windowId);
    if (deferred) {
      this.deferredAbilityWindows.delete(windowId);
      deferred.start();
    }
  }

  cancelDeferredWindowCreation(windowId: number): boolean {
    const deferred = this.deferredAbilityWindows.get(windowId);
    if (deferred) {
      this.deferredAbilityWindows.delete(windowId);
      deferred.cancel();
      this.host.clearWindowState(windowId);
      return true;
    }
    return false;
  }

  cancelDeferredForStage(stage: window.WindowStage): void {
    for (const pair of Array.from(this.deferredAbilityWindows.entries())) {
      if (pair[1].ownerStage === stage) {
        this.cancelDeferredWindowCreation(pair[0]);
      }
    }
  }

  cancelUnownedDeferred(): void {
    for (const pair of Array.from(this.deferredAbilityWindows.entries())) {
      if (pair[1].ownerStage === undefined) {
        this.cancelDeferredWindowCreation(pair[0]);
      }
    }
  }

  cancelPendingWindow(windowId: number): void {
    const pending = this.pendingAbilityWindows.get(windowId);
    if (pending && !pending.canceled) {
      // A native setter or content load can outlive its destroyed WindowStage.
      pending.canceled = true;
      pending.reject(new Error(`Ability window ${windowId} creation was canceled`));
    }
  }

  async attachAbilityWindow(
    windowId: number,
    stage: window.WindowStage,
    context: common.UIAbilityContext,
  ): Promise<void> {
    const pending = this.pendingAbilityWindows.get(windowId);
    if (!pending || pending.claimed || pending.canceled) {
      throw new Error(`No pending creation for Ability window ${windowId}`);
    }
    pending.claimed = true;
    try {
      this.host.registerUIAbilityStage(
        windowId,
        stage,
        context,
        pending.options.transparent ?? false,
        false,
      );
      await this.initializeFloatWindow(
        stage.getMainWindowSync(),
        pending.options,
        undefined,
        context,
        stage,
        this.host.isStageActive?.(stage) === true,
      );
      if (pending.canceled) {
        throw new Error(`Ability window ${windowId} creation was canceled`);
      }
      pending.resolve();
    } catch (error) {
      pending.reject(error as Error);
    }
  }

  private async createAbilityWindow(
    opts: SubWindowOptions,
    abilityName: string,
    owner?: WindowOwner,
  ): Promise<number> {
    if (opts.show === false) {
      const requested = await new Promise<boolean>((resolve) => {
        this.deferredAbilityWindows.set(opts.windowId, {
          options: opts,
          ownerStage: owner?.ownerStage ?? this.host.getStage(0),
          ownerContext: owner?.ownerContext,
          start: (): void => resolve(true),
          cancel: (): void => resolve(false),
        });
      });
      if (!requested) {
        return opts.windowId;
      }
      // The owner may have changed the bounds while the window was deferred.
      validateInitialBounds(opts);
    }
    if (
      opts.bridgeSessionId !== undefined &&
      opts.bridgeSessionId.length > 0 &&
      this.host.isWindowSessionActive !== undefined &&
      !this.host.isWindowSessionActive(opts.bridgeSessionId, opts.windowId)
    ) {
      this.host.clearWindowState(opts.windowId);
      throw new Error(`Ability window ${opts.windowId} creation was canceled`);
    }
    let contentReady = false;
    let launchComplete = false;
    const ready = new Promise<void>((resolve, reject) => {
      this.pendingAbilityWindows.set(opts.windowId, {
        options: opts,
        resolve: (): void => {
          contentReady = true;
          if (launchComplete) {
            resolve();
          }
        },
        reject,
        claimed: false,
        canceled: false,
      });
    });
    const pending = this.pendingAbilityWindows.get(opts.windowId);
    if (!pending) {
      throw new Error(`Missing creation request for Ability window ${opts.windowId}`);
    }
    const timeout = setTimeout(() => {
      pending.canceled = true;
      pending.reject(new Error(`Timed out creating Ability window ${opts.windowId}`));
    }, 30000);
    try {
      const lastFocusedId = this.host.getLastFocusedWindowId();
      const prevFocusedWin = this.host.getFocusedWindow();
      const previousFocusedWindowId =
        lastFocusedId >= 0 && lastFocusedId !== opts.windowId ? lastFocusedId : 0;
      let previousWindow: window.Window | undefined = prevFocusedWin ?? undefined;
      if (previousWindow === undefined) {
        if (previousFocusedWindowId === 0 && owner?.ownerStage !== undefined) {
          try {
            previousWindow = owner.ownerStage.getMainWindowSync();
          } catch {}
        }
        if (previousWindow === undefined) {
          previousWindow = this.host.getWindow(previousFocusedWindowId);
        }
      }
      const parameters: Record<string, Object> = {};
      parameters[INDEPENDENT_WINDOW_ID_PARAMETER] = opts.windowId;
      const launchContext =
        owner?.ownerContext ?? this.host.getStageContext(0) ?? this.host.getFallbackContext();
      await Promise.all([
        ready,
        launchContext
          .startAbility(
            {
              bundleName: launchContext.abilityInfo.bundleName,
              moduleName: launchContext.abilityInfo.moduleName,
              abilityName,
              parameters,
            },
            {
              withAnimation: false,
              hideStartWindow: deviceInfo.sdkApiVersion >= 20 ? true : undefined,
              windowLeft: opts.x,
              windowTop: opts.y,
              windowWidth: opts.width,
              windowHeight: opts.height,
              displayId: opts.displayId,
            },
          )
          .then((): void => {
            launchComplete = true;
            if (contentReady) {
              pending.resolve();
            }
          }),
      ]);
      const isCreationCanceled = (): boolean =>
        pending.canceled ||
        (opts.bridgeSessionId !== undefined &&
          opts.bridgeSessionId.length > 0 &&
          this.host.isWindowSessionActive !== undefined &&
          !this.host.isWindowSessionActive(opts.bridgeSessionId, opts.windowId));
      if (isCreationCanceled()) {
        throw new Error(`Ability window ${opts.windowId} creation was canceled`);
      }
      const launchedWindow = this.host.getWindow(opts.windowId);
      const currentFocusedWin = this.host.getFocusedWindow();
      const currentFocusedId = this.host.getLastFocusedWindowId();
      if (
        opts.focus === false &&
        previousWindow !== undefined &&
        previousWindow !== launchedWindow &&
        (currentFocusedWin === null
          ? currentFocusedId < 0 ||
            currentFocusedId === opts.windowId ||
            currentFocusedId === previousFocusedWindowId
          : currentFocusedWin === launchedWindow || currentFocusedWin === previousWindow)
      ) {
        await this.restorePreviousFocusAfterAbilityLaunch(
          opts.windowId,
          previousWindow,
          previousFocusedWindowId,
        );
        if (isCreationCanceled()) {
          throw new Error(`Ability window ${opts.windowId} creation was canceled`);
        }
      }
      return opts.windowId;
    } catch (error) {
      pending.canceled = true;
      if (
        this.host.hasStage(opts.windowId) ||
        this.host.getWindowEntry(opts.windowId) !== undefined
      ) {
        try {
          await this.host.terminateAbilityWindow(opts.windowId, true);
        } catch (cleanupError) {
          hilog.warn(
            DOMAIN,
            "WindowManager",
            "Ability window rollback failed: %{public}s",
            String(cleanupError),
          );
        }
      } else {
        this.host.clearWindowState(opts.windowId);
      }
      throw error as Error;
    } finally {
      clearTimeout(timeout);
      this.pendingAbilityWindows.delete(opts.windowId);
    }
  }

  private async restorePreviousFocusAfterAbilityLaunch(
    launchedWindowId: number,
    previousWindow: window.Window | undefined,
    previousWindowId: number,
  ): Promise<void> {
    if (!previousWindow) {
      return;
    }
    try {
      if (previousWindow.getWindowStatus() === window.WindowStatusType.MINIMIZE) {
        return;
      }
    } catch {}
    const launchedWindow = this.host.getWindow(launchedWindowId);
    if (launchedWindow === previousWindow) {
      return;
    }
    if (launchedWindow) {
      try {
        const sourceId = launchedWindow.getWindowProperties().id;
        const targetId = previousWindow.getWindowProperties().id;
        if (sourceId > 0 && targetId > 0 && sourceId !== targetId) {
          await window.shiftAppWindowFocus(sourceId, targetId);
        }
      } catch (error) {
        hilog.debug(
          DOMAIN,
          "WindowManager",
          "shiftAppWindowFocus after non-activating launch failed: %{public}s",
          String(error),
        );
      }
    }
    try {
      if (
        deviceInfo.sdkApiVersion >= 20 &&
        !this.host.isUIAbilityWindow(previousWindow, previousWindowId)
      ) {
        await previousWindow.showWindow({ focusOnShow: true });
      } else {
        await previousWindow.showWindow();
      }
    } catch (error) {
      hilog.warn(
        DOMAIN,
        "WindowManager",
        "Restoring focus to window %{public}d after non-activating launch failed: %{public}s",
        previousWindowId,
        String(error),
      );
    }
  }

  private async createSubWindowImpl(opts: SubWindowOptions, owner?: WindowOwner): Promise<number> {
    const name = opts.name;
    const windowId = opts.windowId;

    if (windowId <= 0) {
      hilog.error(
        DOMAIN,
        "WindowManager",
        "Invalid windowId: %{public}d. Sub-window creation requires windowId > 0.",
        windowId,
      );
      throw new Error(`Invalid windowId: ${windowId}. Must be greater than 0.`);
    }
    if (this.host.hasWindow(windowId) || this.host.hasStage(windowId)) {
      throw new Error(`Window ${windowId} already exists`);
    }

    try {
      if (
        opts.bridgeSessionId !== undefined &&
        opts.bridgeSessionId.length > 0 &&
        this.host.isWindowSessionActive !== undefined &&
        !this.host.isWindowSessionActive(opts.bridgeSessionId, windowId)
      ) {
        throw new Error(`Window ${windowId} creation was canceled`);
      }
      validateInitialBounds(opts);
      if (opts.parentWindowId !== undefined) {
        if (
          !Number.isSafeInteger(opts.parentWindowId) ||
          opts.parentWindowId < 0 ||
          opts.parentWindowId >= windowId
        ) {
          throw new Error("Invalid parentWindowId");
        }
        if (opts.independent === true) {
          throw new Error("Independent Ability windows cannot specify a parentWindowId");
        }
        if (
          opts.parentWindowId > 0 &&
          opts.bridgeSessionId !== undefined &&
          opts.bridgeSessionId.length > 0 &&
          this.host.isWindowSessionActive !== undefined &&
          !this.host.isWindowSessionActive(opts.bridgeSessionId, opts.parentWindowId)
        ) {
          throw new Error(`Parent window ${opts.parentWindowId} does not belong to this session`);
        }
      }
      if (opts.displayId !== undefined && deviceInfo.sdkApiVersion < 15) {
        throw new Error("Moving a sub-window to a display requires API 15");
      }
      if (opts.displayId !== undefined) {
        if (!Number.isSafeInteger(opts.displayId) || opts.displayId < 0) {
          throw new Error("Invalid sub-window display ID");
        }
        display.getDisplayByIdSync(opts.displayId);
      }
    } catch (err) {
      this.host.clearWindowState(windowId);
      throw err as Error;
    }

    let win: window.Window;
    let resolvedOwnerStage: window.WindowStage | undefined = undefined;
    let resolvedOwnerContext: common.UIAbilityContext | undefined = undefined;
    let ownerStageWasActive: boolean = false;
    const captureOwnerStage = (stage: window.WindowStage | undefined): void => {
      resolvedOwnerStage = stage;
      if (stage !== undefined) {
        if (this.host.isStageRetired?.(stage) === true) {
          throw new Error(`Window ${windowId} creation was canceled`);
        }
        ownerStageWasActive = this.host.isStageActive?.(stage) === true;
      } else {
        ownerStageWasActive = false;
      }
    };
    if (opts.parentWindowId !== undefined && opts.parentWindowId > 0) {
      const parentWindowId = opts.parentWindowId;
      try {
        await this.waitForWindowCreation(parentWindowId);
        if (
          opts.bridgeSessionId !== undefined &&
          opts.bridgeSessionId.length > 0 &&
          this.host.isWindowSessionActive !== undefined
        ) {
          if (!this.host.isWindowSessionActive(opts.bridgeSessionId, windowId)) {
            throw new Error(`Window ${windowId} creation was canceled`);
          }
          if (!this.host.isWindowSessionActive(opts.bridgeSessionId, parentWindowId)) {
            throw new Error(`Parent window ${parentWindowId} does not belong to this session`);
          }
        }
        if (this.host.isWindowDestroying(parentWindowId)) {
          throw new Error(`Parent window ${parentWindowId} is closing`);
        }
        const parentStage = this.host.getStage(parentWindowId);
        if (parentStage !== undefined) {
          captureOwnerStage(parentStage);
          resolvedOwnerContext =
            this.host.getStageContext(parentWindowId) ?? this.host.findStageContext?.(parentStage);
          hilog.info(
            DOMAIN,
            "WindowManager",
            "Creating sub-window via parent stage %{public}d: %{public}s, id: %{public}d",
            parentWindowId,
            name,
            windowId,
          );
          if (this.host.supportsSubWindowOptions) {
            win = await parentStage.createSubWindowWithOptions(
              name,
              buildSubWindowOptions(opts, false),
            );
          } else {
            win = await parentStage.createSubWindow(name);
          }
        } else {
          const parentEntry = this.host.getWindowEntry(parentWindowId);
          if (parentEntry !== undefined && !parentEntry.destroying) {
            hilog.info(
              DOMAIN,
              "WindowManager",
              "Creating nested sub-window via parent window %{public}d: %{public}s, id: %{public}d",
              parentWindowId,
              name,
              windowId,
            );
            captureOwnerStage(parentEntry.ownerStage);
            let nestedWin: window.Window | undefined = undefined;
            if (this.host.supportsSubWindowOptions) {
              try {
                nestedWin = await parentEntry.window.createSubWindowWithOptions(
                  name,
                  buildSubWindowOptions(opts, false),
                );
              } catch (nestedErr) {
                const code = (nestedErr as BusinessError | undefined)?.code;
                if (code !== 801) {
                  throw nestedErr as Error;
                }
              }
            }
            if (nestedWin !== undefined && nestedWin !== null) {
              win = nestedWin;
              resolvedOwnerContext =
                parentEntry.ownerContext ?? this.host.getStageContext(parentWindowId);
            } else {
              if (
                opts.bridgeSessionId !== undefined &&
                opts.bridgeSessionId.length > 0 &&
                this.host.isWindowSessionActive !== undefined
              ) {
                if (!this.host.isWindowSessionActive(opts.bridgeSessionId, windowId)) {
                  throw new Error(`Window ${windowId} creation was canceled`);
                }
                if (!this.host.isWindowSessionActive(opts.bridgeSessionId, parentWindowId)) {
                  throw new Error(
                    `Parent window ${parentWindowId} does not belong to this session`,
                  );
                }
              }
              if (
                this.host.isWindowDestroying(parentWindowId) ||
                !this.host.hasWindow(parentWindowId)
              ) {
                throw new Error(`Parent window ${parentWindowId} is closing`);
              }
              if (
                parentEntry.ownerStage === undefined &&
                owner?.hasModuleOwner === true &&
                owner.ownerStage === undefined
              ) {
                throw new Error("WindowStage not ready for module");
              }
              const fallbackStage =
                parentEntry.ownerStage ?? owner?.ownerStage ?? this.host.getStage(0);
              if (!fallbackStage) {
                throw new Error("WindowStage not set");
              }
              captureOwnerStage(fallbackStage);
              resolvedOwnerContext =
                this.host.findStageContext?.(fallbackStage) ??
                (parentEntry.ownerStage === fallbackStage ? parentEntry.ownerContext : undefined) ??
                (owner?.ownerStage === fallbackStage ? owner.ownerContext : undefined) ??
                (fallbackStage === this.host.getStage(0)
                  ? this.host.getStageContext(0)
                  : undefined) ??
                owner?.ownerContext ??
                parentEntry.ownerContext;
              hilog.info(
                DOMAIN,
                "WindowManager",
                "Nested sub-window unsupported on device; falling back to WindowStage for window %{public}d (parent %{public}d)",
                windowId,
                parentWindowId,
              );
              if (this.host.supportsSubWindowOptions) {
                win = await fallbackStage.createSubWindowWithOptions(
                  name,
                  buildSubWindowOptions(opts, false),
                );
              } else {
                win = await fallbackStage.createSubWindow(name);
              }
            }
          } else {
            throw new Error(`Parent window ${parentWindowId} does not exist`);
          }
        }
        hilog.info(
          DOMAIN,
          "WindowManager",
          "Parented sub-window created successfully: %{public}d (parent %{public}d)",
          windowId,
          parentWindowId,
        );
      } catch (err) {
        hilog.error(
          DOMAIN,
          "WindowManager",
          "Failed to create parented sub-window %{public}d: %{public}s",
          windowId,
          String(err),
        );
        this.host.clearWindowState(windowId);
        throw err as Error;
      }
    } else {
      let mainStage: window.WindowStage;
      try {
        if (owner?.hasModuleOwner === true && owner.ownerStage === undefined) {
          hilog.error(DOMAIN, "WindowManager", "WindowStage not ready for module");
          throw new Error("WindowStage not ready for module");
        }
        const resolvedStage = owner?.ownerStage ?? this.host.getStage(0);
        if (!resolvedStage) {
          hilog.error(DOMAIN, "WindowManager", "WindowStage not set. Call setWindowStage() first.");
          throw new Error("WindowStage not set");
        }
        mainStage = resolvedStage;
      } catch (err) {
        this.host.clearWindowState(windowId);
        throw err as Error;
      }

      const supportsIndependent =
        this.host.supportsIndependentAbilityWindow !== undefined
          ? this.host.supportsIndependentAbilityWindow()
          : deviceInfo.deviceType === "2in1" || deviceInfo.deviceType === "tablet";
      const independentAbility = owner?.independentWindowAbility?.trim();
      if (
        opts.independent &&
        opts.modal !== true &&
        opts.nativeModuleName &&
        independentAbility &&
        supportsIndependent
      ) {
        return this.createAbilityWindow(opts, independentAbility, owner);
      }

      try {
        captureOwnerStage(mainStage);
      } catch (err) {
        this.host.clearWindowState(windowId);
        throw err as Error;
      }
      resolvedOwnerContext = owner?.ownerContext ?? this.host.findStageContext?.(mainStage);

      hilog.info(
        DOMAIN,
        "WindowManager",
        "Creating sub-window via windowStage: %{public}s, id: %{public}d",
        name,
        windowId,
      );

      try {
        if (this.host.supportsSubWindowOptions) {
          win = await mainStage.createSubWindowWithOptions(name, buildSubWindowOptions(opts, true));
        } else {
          win = await mainStage.createSubWindow(name);
        }
        hilog.info(
          DOMAIN,
          "WindowManager",
          "Sub-window created successfully: %{public}d",
          windowId,
        );
      } catch (err) {
        hilog.error(
          DOMAIN,
          "WindowManager",
          "Failed to create sub-window: %{public}s",
          String(err),
        );
        this.host.clearWindowState(windowId);
        throw err as Error;
      }
    }

    if (!win) {
      this.host.clearWindowState(windowId);
      throw new Error(`OS returned an empty Window handle for sub-window ${windowId}`);
    }

    const ownerContext =
      resolvedOwnerContext ??
      owner?.ownerContext ??
      this.host.getStageContext(0) ??
      this.host.getFallbackContext();

    let registeredEntryForWin: WindowEntry | undefined = undefined;
    try {
      return await this.initializeFloatWindow(
        win,
        opts,
        (entry: WindowEntry): void => {
          registeredEntryForWin = entry;
        },
        ownerContext,
        resolvedOwnerStage,
        ownerStageWasActive,
      );
    } catch (error) {
      if (registeredEntryForWin !== undefined) {
        if (this.host.getWindowEntry(windowId) === registeredEntryForWin) {
          try {
            await this.host.destroyFloatingWindow(windowId);
          } catch (cleanupError) {
            hilog.warn(
              DOMAIN,
              "WindowManager",
              "Sub-window %{public}d rollback failed: %{public}s",
              windowId,
              String(cleanupError),
            );
          }
        }
      } else {
        try {
          await win.destroyWindow();
        } catch (cleanupError) {
          hilog.warn(
            DOMAIN,
            "WindowManager",
            "Sub-window %{public}d rollback failed: %{public}s",
            windowId,
            String(cleanupError),
          );
        } finally {
          this.host.clearWindowState(windowId);
        }
      }
      throw error as Error;
    }
  }

  private async initializeFloatWindow(
    win: window.Window,
    opts: SubWindowOptions,
    onRegistered?: (entry: WindowEntry) => void,
    ownerContext?: common.UIAbilityContext,
    ownerStage?: window.WindowStage,
    ownerStageWasActive: boolean = false,
  ): Promise<number> {
    const windowId = opts.windowId;
    const pending = this.pendingAbilityWindows.get(windowId);
    let isEntryLive: (() => boolean) | undefined;
    const ensureCreationActive = (): void => {
      if (pending && (pending.canceled || !this.host.hasStage(windowId))) {
        throw new Error(`Ability window ${windowId} creation was canceled`);
      }
      if (
        ownerStage !== undefined &&
        ((ownerStageWasActive &&
          this.host.isStageActive !== undefined &&
          !this.host.isStageActive(ownerStage)) ||
          this.host.isStageRetired?.(ownerStage) === true)
      ) {
        throw new Error(`Window ${windowId} creation was canceled`);
      }
      if (
        opts.bridgeSessionId !== undefined &&
        opts.bridgeSessionId.length > 0 &&
        this.host.isWindowSessionActive !== undefined &&
        !this.host.isWindowSessionActive(opts.bridgeSessionId, windowId)
      ) {
        throw new Error(`Window ${windowId} creation was canceled`);
      }
      if (opts.parentWindowId !== undefined && opts.parentWindowId > 0) {
        const parentId = opts.parentWindowId;
        if (
          opts.bridgeSessionId !== undefined &&
          opts.bridgeSessionId.length > 0 &&
          this.host.isWindowSessionActive !== undefined &&
          !this.host.isWindowSessionActive(opts.bridgeSessionId, parentId)
        ) {
          throw new Error(`Parent window ${parentId} does not belong to this session`);
        }
        if (this.host.isWindowDestroying(parentId)) {
          throw new Error(`Parent window ${parentId} is closing`);
        }
        if (!this.host.hasStage(parentId) && !this.host.hasWindow(parentId)) {
          throw new Error(`Parent window ${parentId} does not exist`);
        }
      }
      if (isEntryLive !== undefined && !isEntryLive()) {
        throw new Error(`Window ${windowId} closed during initialization`);
      }
    };
    ensureCreationActive();
    const displayId = opts.displayId;
    const decorations = opts.decorations ?? true;
    const transparent = opts.transparent ?? false;
    const backgroundColor = opts.backgroundColor;

    const storage = new LocalStorage();
    storage.setOrCreate("windowId", windowId);
    storage.setOrCreate("nativeModuleName", opts.nativeModuleName ?? "");
    storage.setOrCreate("bridgeSessionId", opts.bridgeSessionId ?? "");
    storage.setOrCreate(
      "decorations",
      this.host.isUIAbilityMainWindow(windowId) ? false : decorations,
    );
    storage.setOrCreate("fullscreen", false);
    storage.setOrCreate("closable", true);
    storage.setOrCreate("maximizable", true);
    storage.setOrCreate("minimizable", true);
    storage.setOrCreate("resizable", true);
    storage.setOrCreate("title", "");

    const registeredEntry: WindowEntry = {
      window: win,
      storage,
      ownerStage,
      ownerContext,
      focusOnShow: opts.modal === true ? undefined : (opts.focus ?? true),
      destroying: false,
    };
    this.host.registerWindowEntry(windowId, registeredEntry);
    onRegistered?.(registeredEntry);

    isEntryLive = (): boolean => {
      const current = this.host.getWindowEntry(windowId);
      return current === registeredEntry && current.window === win && !current.destroying;
    };
    const checkEntryLive = isEntryLive;

    let rectChangeHandler: ((options: window.RectChangeOptions) => void) | undefined = (
      options: window.RectChangeOptions,
    ): void => {
      if (!checkEntryLive()) {
        return;
      }
      try {
        const hasListeners = this.host.hasRectChangeListeners();
        const recovered =
          options.reason === window.RectChangeReason.RECOVER &&
          this.host.onSystemWindowRecover(win);
        const sample = hasListeners ? readWindowRectSample(win) : undefined;
        if (recovered) {
          try {
            getMenuBarPort(win, sample?.id, false)?.onMenubarVisibility(windowId, true);
          } catch {}
        }
        if (!hasListeners) {
          return;
        }
        const wrapped = buildRectEventWrapFromSnapshot(
          windowId,
          options.reason,
          options.rect,
          sample?.snapshot,
        );
        if (!checkEntryLive()) {
          return;
        }
        registeredEntry.lastRectSnapshot = cloneWindowRectSnapshot(
          wrapped.rect,
          wrapped.drawable,
          sample?.id,
        );
        this.host.emitRectChange(wrapped);
      } catch (e) {
        hilog.warn(
          DOMAIN,
          "WindowManager",
          "Sub-window rectChange handler failed for %{public}d: %{public}s",
          windowId,
          String(e),
        );
      }
    };
    try {
      win.on("windowRectChange", rectChangeHandler);
    } catch (e) {
      hilog.warn(
        DOMAIN,
        "WindowManager",
        "Failed to register windowRectChange for sub-window %{public}d: %{public}s",
        windowId,
        String(e),
      );
      rectChangeHandler = undefined;
    }
    if (rectChangeHandler) {
      registeredEntry.rectChangeHandler = rectChangeHandler;
    }

    const avoidAreaChangeHandler = (options: window.AvoidAreaOptions): void => {
      if (!checkEntryLive()) {
        return;
      }
      this.host.emitAvoidAreaChange({
        windowId,
        type: options.type,
        area: options.area,
      });
    };
    try {
      win.on("avoidAreaChange", avoidAreaChangeHandler);
      registeredEntry.avoidAreaChangeHandler = avoidAreaChangeHandler;
    } catch (error) {
      hilog.warn(
        DOMAIN,
        "WindowManager",
        "Failed to register avoidAreaChange for sub-window %{public}d: %{public}s",
        windowId,
        String(error),
      );
    }

    this.host.registerEntryFocusTracking(win, windowId, registeredEntry);
    this.host.registerEntryCloseListener(win, windowId, registeredEntry);

    try {
      hilog.info(
        DOMAIN,
        "WindowManager",
        "Loading content: FloatPage for window %{public}d",
        windowId,
      );
      await win.loadContentByName(FloatPage.RouteName, storage);
      ensureCreationActive();
      if (this.host.isUIAbilityMainWindow(windowId) && opts.decorations !== undefined) {
        applySystemWindowDecorations(win, opts.decorations, true);
      }
      hilog.info(
        DOMAIN,
        "WindowManager",
        "UI content loaded successfully for window: %{public}d",
        windowId,
      );

      try {
        if (checkEntryLive() && this.host.hasRectChangeListeners()) {
          const snapshot = readWindowRectSnapshot(win);
          if (
            snapshot &&
            checkEntryLive() &&
            hasWindowRectSnapshotChanged(registeredEntry.lastRectSnapshot, snapshot)
          ) {
            registeredEntry.lastRectSnapshot = cloneWindowRectSnapshot(
              snapshot.rect,
              snapshot.drawable,
              snapshot.id,
            );
            this.host.emitRectChange({
              windowId,
              reason: undefinedRectChangeReason(),
              rect: snapshot.rect,
              drawable: snapshot.drawable,
            });
          }
        }
      } catch (e) {
        hilog.warn(
          DOMAIN,
          "WindowManager",
          "Rect cache seed failed for window %{public}d: %{public}s",
          windowId,
          String(e),
        );
      }

      try {
        if (checkEntryLive()) {
          for (const snap of readActiveWindowAvoidAreas(win)) {
            if (!checkEntryLive()) {
              break;
            }
            this.host.emitAvoidAreaChange({
              windowId,
              type: snap.type,
              area: snap.area,
            });
          }
        }
      } catch (e) {
        hilog.warn(
          DOMAIN,
          "WindowManager",
          "Avoid area cache seed failed for window %{public}d: %{public}s",
          windowId,
          String(e),
        );
      }

      try {
        const uiCtx = win.getUIContext();
        if (uiCtx) {
          this.host.registerUIContext(windowId, uiCtx);
          hilog.info(
            DOMAIN,
            "WindowManager",
            "Sub-window UIContext registered for window: %{public}d",
            windowId,
          );
        }
      } catch (e) {
        hilog.warn(
          DOMAIN,
          "WindowManager",
          "Failed to get UIContext for window %{public}d: %{public}s",
          windowId,
          String(e),
        );
      }
    } catch (err) {
      hilog.error(
        DOMAIN,
        "WindowManager",
        "Failed to load content for window %{public}d: %{public}s",
        windowId,
        String(err),
      );
      throw err as Error;
    }

    try {
      if (transparent) {
        hilog.info(
          DOMAIN,
          "WindowManager",
          "Setting Float window %{public}d to transparent",
          windowId,
        );
        await win.setWindowBackgroundColor("#00000000");
        ensureCreationActive();
        if (deviceInfo.sdkApiVersion >= 20) {
          try {
            win.setWindowContainerColor("#00000000", inactiveContainerColor(win, 0));
            hilog.info(
              DOMAIN,
              "WindowManager",
              "Float window %{public}d container color set to transparent (API %{public}d)",
              windowId,
              deviceInfo.sdkApiVersion,
            );
          } catch (containerErr) {
            const error = containerErr as BusinessError;
            if (error.code === 801) {
              hilog.debug(
                DOMAIN,
                "WindowManager",
                "setWindowContainerColor not supported (error 801)",
              );
            } else if (error.code === 201) {
              hilog.error(
                DOMAIN,
                "WindowManager",
                "setWindowContainerColor permission denied (error 201): missing ohos.permission.SET_WINDOW_TRANSPARENT",
              );
            } else {
              hilog.warn(
                DOMAIN,
                "WindowManager",
                "Float window container color failed: code=%{public}d",
                error.code,
              );
            }
          }
        }
      } else if (backgroundColor !== undefined) {
        const colorStr = "#" + backgroundColor.toString(16).padStart(8, "0");
        hilog.info(
          DOMAIN,
          "WindowManager",
          "Setting window %{public}d background color to %{public}s",
          windowId,
          colorStr,
        );
        await win.setWindowBackgroundColor(colorStr);
        ensureCreationActive();
      }

      const canPlace =
        !this.host.isUIAbilityMainWindow(windowId) ||
        win.getWindowStatus() === window.WindowStatusType.FLOATING;
      if (canPlace && opts.width !== undefined && opts.height !== undefined) {
        await win.resize(opts.width, opts.height);
        ensureCreationActive();
      }
      const position = canPlace
        ? await resolveWindowPosition(win, opts.x, opts.y, displayId)
        : undefined;
      ensureCreationActive();
      const applyPosition = async (): Promise<void> => {
        if (!position) {
          return;
        }
        if (displayId === undefined) {
          await win.moveWindowTo(position.x, position.y);
        } else {
          await win.moveWindowToGlobal(position.x, position.y, { displayId });
        }
        ensureCreationActive();
      };
      await applyPosition();
      if (opts.show !== false) {
        if (deviceInfo.sdkApiVersion >= 20 && opts.modal !== true) {
          await win.showWindow({ focusOnShow: opts.focus ?? true });
          ensureCreationActive();
        } else {
          await win.showWindow();
          ensureCreationActive();
        }
      }
      await applyPosition();
      ensureCreationActive();
      hilog.info(DOMAIN, "WindowManager", "Window initialized: %{public}d", windowId);
    } catch (err) {
      hilog.error(
        DOMAIN,
        "WindowManager",
        "Failed to resize/move/show window: %{public}s",
        String(err),
      );
      throw err as Error;
    }

    return windowId;
  }
}
