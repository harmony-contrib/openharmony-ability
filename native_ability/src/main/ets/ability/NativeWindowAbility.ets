import { UIAbility, Want } from "@kit.AbilityKit";
import window from "@ohos.window";
import { hilog } from "@kit.PerformanceAnalysisKit";
import { ProcessInitializer } from "./ProcessInitializer";
import { NativeModuleLoader } from "../runtime/NativeModuleLoader";
import { WindowManager, INDEPENDENT_WINDOW_ID_PARAMETER } from "../window/WindowManager";
import { DOMAIN } from "../helper/constants";

export class NativeWindowAbility extends UIAbility {
  private windowId?: number;
  private moduleName?: string;
  // Set only after attachAbilityWindow completed for this instance. A failed
  // attach terminates this instance; its teardown must then leave the window
  // entries alone — they belong to whichever instance won the pending claim
  // (D4b: an intruder must never notify app close or remove the owner's window).
  private windowStageAttached = false;

  onCreate(want: Want): void {
    const windowId = want.parameters?.[INDEPENDENT_WINDOW_ID_PARAMETER];
    if (
      ProcessInitializer.isInitialized() &&
      typeof windowId === "number" &&
      Number.isInteger(windowId) &&
      windowId > 0 &&
      WindowManager.getInstance().hasPendingAbilityWindow(windowId)
    ) {
      this.windowId = windowId;
      this.moduleName = WindowManager.getInstance().pendingWindowModuleName(windowId);
      return;
    }
    // Only the entry Ability initializes process-wide modules after process death.
    // Hosts may override recovery to select their own document or workspace.
    this.restoreApplication(want).catch((error: Error) => {
      hilog.error(
        DOMAIN,
        "NativeWindowAbility",
        "Application restore failed: %{public}s",
        String(error),
      );
    });
  }

  protected async restoreApplication(want: Want): Promise<void> {
    try {
      await this.context.startAbility({
        bundleName: this.context.abilityInfo.bundleName,
        moduleName: this.context.abilityInfo.moduleName,
        abilityName: this.context.currentHapModuleInfo.mainElementName,
        uri: want.uri,
        type: want.type,
        flags: want.flags,
        action: want.action,
        parameters: want.parameters,
        entities: want.entities,
      });
    } finally {
      await this.context.terminateSelf();
    }
  }

  onWindowStageCreate(stage: window.WindowStage): void {
    if (this.windowId === undefined) {
      return;
    }
    WindowManager.getInstance()
      .attachAbilityWindow(this.windowId, stage, this.context)
      .then(() => {
        this.windowStageAttached = true;
      })
      .catch(async (error: Error): Promise<void> => {
        hilog.error(
          DOMAIN,
          "NativeWindowAbility",
          "Window creation failed: %{public}s",
          String(error),
        );
        await this.context.terminateSelf();
      })
      .catch((error: Error): void => {
        hilog.error(
          DOMAIN,
          "NativeWindowAbility",
          "Window cleanup failed: %{public}s",
          String(error),
        );
      });
  }

  onPrepareToTerminate(): boolean {
    return (
      this.windowId !== undefined && WindowManager.getInstance().requestWindowClose(this.windowId)
    );
  }

  onWindowStageDestroy(): void {
    const windowId = this.windowId;
    if (windowId === undefined) {
      return;
    }
    const attached = this.windowStageAttached;
    this.windowId = undefined;
    this.windowStageAttached = false;
    const manager = WindowManager.getInstance();
    if (!attached) {
      // D4b: attach never completed (lost the pending claim, or creation rolled
      // back and this instance was terminated). The id now belongs to the winning
      // instance — notifying close or removing the window here would destroy a
      // live window this instance never owned. The stage unregister below stays
      // owner-checked and is a no-op for a foreign id.
      hilog.warn(
        DOMAIN,
        "NativeWindowAbility",
        "onWindowStageDestroy: attach did not complete for window %{public}d; leaving owner entries untouched (D4b)",
        windowId,
      );
      manager.unregisterUIAbilityStage(windowId, this.context);
      this.moduleName = undefined;
      return;
    }
    if (manager.isUIAbilityMainWindow(windowId)) {
      const nativeModule = this.moduleName
        ? NativeModuleLoader.getLoadedModule(this.moduleName)
        : undefined;
      nativeModule?.notifyNativeWindowClose?.(windowId);
      nativeModule?.notifyWindowClose?.(windowId);
      manager.removeWindow(windowId);
    }
    manager.unregisterUIAbilityStage(windowId, this.context);
    this.moduleName = undefined;
  }

  onDestroy(): void {
    this.onWindowStageDestroy();
  }
}
