import { UIAbility, Want } from "@kit.AbilityKit";
import window from "@ohos.window";
import { hilog } from "@kit.PerformanceAnalysisKit";
import { ProcessInitializer } from "./ProcessInitializer";
import { ApplicationLifecycle } from "./type";
import { WindowManager } from "../window/WindowManager";
import { INDEPENDENT_WINDOW_ID_PARAMETER } from "../window/ManagedWindowCreator";
import { DOMAIN } from "../helper/constants";

export class NativeWindowAbility extends UIAbility {
  private windowId?: number;
  private attachedStage?: window.WindowStage;

  onCreate(want: Want): void {
    const windowId = want.parameters?.[INDEPENDENT_WINDOW_ID_PARAMETER];
    if (
      ProcessInitializer.isInitialized() &&
      typeof windowId === "number" &&
      Number.isInteger(windowId) &&
      windowId > 0
    ) {
      if (WindowManager.getInstance().hasPendingAbilityWindow(windowId)) {
        this.windowId = windowId;
        return;
      }
      hilog.warn(
        DOMAIN,
        "NativeWindowAbility",
        "Ignoring stale independent window Ability launch for windowId=%{public}d",
        windowId,
      );
      this.context.terminateSelf().catch((error: Error): void => {
        hilog.error(
          DOMAIN,
          "NativeWindowAbility",
          "Stale window Ability cleanup failed: %{public}s",
          String(error),
        );
      });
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
    let startError: Error | undefined = undefined;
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
    } catch (error) {
      hilog.warn(
        DOMAIN,
        "NativeWindowAbility",
        "restoreApplication startAbility failed: %{public}s",
        String(error),
      );
      startError = error as Error;
    }
    try {
      await this.context.terminateSelf();
    } catch (terminateError) {
      hilog.warn(
        DOMAIN,
        "NativeWindowAbility",
        "restoreApplication terminateSelf failed: %{public}s",
        String(terminateError),
      );
      if (startError === undefined) {
        throw terminateError as Error;
      }
    }
    if (startError !== undefined) {
      throw startError;
    }
  }

  onWindowStageCreate(stage: window.WindowStage): void {
    if (this.windowId === undefined) {
      return;
    }
    this.attachedStage = stage;
    WindowManager.getInstance()
      .attachAbilityWindow(this.windowId, stage, this.context)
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

  async onPrepareToTerminateAsync(): Promise<boolean> {
    if (this.windowId === undefined) {
      return false;
    }
    const manager = WindowManager.getInstance();
    if (
      this.attachedStage !== undefined &&
      !manager.isStageCurrent(this.windowId, this.attachedStage)
    ) {
      return false;
    }
    // Run the module lifecycle probes first: they dispatch the cancellable
    // PrepareToTerminate event to Rust. Only when no probe vetoes the exit do
    // we hand the request to the close interceptors (requestWindowClose), which
    // convert it into the deferred WindowCloseRequested flow.
    let prevent = false;
    ProcessInitializer.getLifecycles().forEach((lifecycle: ApplicationLifecycle) => {
      const probe = lifecycle.windowStageEventCallback.onPrepareToTerminate;
      if (typeof probe === "function") {
        try {
          if (probe()) {
            prevent = true;
          }
        } catch (e) {
          hilog.error(
            DOMAIN,
            "NativeWindowAbility",
            "onPrepareToTerminate (module probe) failed: %{public}s",
            String(e),
          );
        }
      }
    });
    if (prevent) {
      return true;
    }
    return this.onPrepareToTerminate();
  }

  onPrepareToTerminate(): boolean {
    if (this.windowId === undefined) {
      return false;
    }
    const manager = WindowManager.getInstance();
    if (
      this.attachedStage !== undefined &&
      !manager.isStageCurrent(this.windowId, this.attachedStage)
    ) {
      return false;
    }
    return manager.requestWindowClose(this.windowId);
  }

  private tryGetStageMainWindow(stage?: window.WindowStage): window.Window | undefined {
    if (stage === undefined) {
      return undefined;
    }
    try {
      return stage.getMainWindowSync();
    } catch {
      return undefined;
    }
  }

  onWindowStageDestroy(): void {
    const windowId = this.windowId;
    const stage = this.attachedStage;
    if (windowId === undefined) {
      return;
    }
    this.windowId = undefined;
    this.attachedStage = undefined;
    const manager = WindowManager.getInstance();
    if (
      manager.isUIAbilityMainWindow(windowId) &&
      (stage === undefined || manager.isStageCurrent(windowId, stage))
    ) {
      if (!manager.isWindowDestroying(windowId)) {
        manager.notifyWindowCloseRequested(windowId);
      }
      manager.removeWindow(windowId, this.tryGetStageMainWindow(stage), stage);
    }
    manager.unregisterUIAbilityStage(windowId, stage);
  }

  onDestroy(): void {
    this.onWindowStageDestroy();
  }
}
