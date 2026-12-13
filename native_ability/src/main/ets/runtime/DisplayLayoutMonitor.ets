import display from "@ohos.display";
import { hilog } from "@kit.PerformanceAnalysisKit";
import { DisplayPosition } from "../ability/type";
import { ProcessInitializer } from "../ability/ProcessInitializer";
import { DOMAIN } from "../helper/constants";

/**
 * Process-wide ref-counted monitor for `display` topology changes (`add`/`remove`/`change`).
 * Pushes updated `DisplayPosition[]` snapshots to every active native module lifecycle.
 */
export class DisplayLayoutMonitor {
  private static addListener?: (displayId: number) => void;
  private static removeListener?: (displayId: number) => void;
  private static changeListener?: (displayId: number) => void;
  private static instanceCount: number = 0;

  private registered: boolean = false;

  register(): void {
    DisplayLayoutMonitor.pushDisplayLayout();
    if (DisplayLayoutMonitor.instanceCount > 0 && DisplayLayoutMonitor.addListener) {
      if (!this.registered) {
        DisplayLayoutMonitor.instanceCount += 1;
        this.registered = true;
      }
      return;
    }
    try {
      DisplayLayoutMonitor.addListener = (displayId: number): void =>
        DisplayLayoutMonitor.onDisplayLayoutEvent("add", displayId);
      DisplayLayoutMonitor.removeListener = (displayId: number): void =>
        DisplayLayoutMonitor.onDisplayLayoutEvent("remove", displayId);
      DisplayLayoutMonitor.changeListener = (displayId: number): void =>
        DisplayLayoutMonitor.onDisplayLayoutEvent("change", displayId);
      display.on("add", DisplayLayoutMonitor.addListener);
      display.on("remove", DisplayLayoutMonitor.removeListener);
      display.on("change", DisplayLayoutMonitor.changeListener);
      if (!this.registered) {
        DisplayLayoutMonitor.instanceCount += 1;
        this.registered = true;
      }
    } catch (e) {
      hilog.warn(
        DOMAIN,
        "DisplayLayoutMonitor",
        "display.on(add/remove/change) registration failed: %{public}s",
        String(e),
      );
      DisplayLayoutMonitor.detachAllListeners();
    }
  }

  unregister(): void {
    if (this.registered) {
      this.registered = false;
      DisplayLayoutMonitor.instanceCount -= 1;
    }
    if (DisplayLayoutMonitor.instanceCount > 0) {
      return;
    }
    DisplayLayoutMonitor.instanceCount = 0;
    DisplayLayoutMonitor.detachAllListeners();
  }

  private static detachAllListeners(): void {
    if (DisplayLayoutMonitor.addListener) {
      try {
        display.off("add", DisplayLayoutMonitor.addListener);
      } catch {}
      DisplayLayoutMonitor.addListener = undefined;
    }
    if (DisplayLayoutMonitor.removeListener) {
      try {
        display.off("remove", DisplayLayoutMonitor.removeListener);
      } catch {}
      DisplayLayoutMonitor.removeListener = undefined;
    }
    if (DisplayLayoutMonitor.changeListener) {
      try {
        display.off("change", DisplayLayoutMonitor.changeListener);
      } catch {}
      DisplayLayoutMonitor.changeListener = undefined;
    }
  }

  private static onDisplayLayoutEvent(type: string, displayId: number): void {
    hilog.info(
      DOMAIN,
      "DisplayLayoutMonitor",
      "display on(%s) id=%{public}d — refresh layout",
      type,
      displayId,
    );
    DisplayLayoutMonitor.pushDisplayLayout();
  }

  static pushDisplayLayout(): void {
    try {
      display
        .getAllDisplays()
        .then((displays: Array<display.Display>) => {
          const layout: Array<DisplayPosition> = [];
          for (const d of displays) {
            layout.push({ id: d.id, x: d.x ?? 0, y: d.y ?? 0 });
          }
          for (const lifecycle of ProcessInitializer.getLifecycles().values()) {
            const callback = lifecycle.environmentCallback.onDisplayLayoutChange;
            if (typeof callback === "function") {
              try {
                callback(layout);
              } catch (e) {
                const error = e as Error;
                hilog.error(
                  DOMAIN,
                  "DisplayLayoutMonitor",
                  "onDisplayLayoutChange callback error: %{public}s",
                  `${String(e)}\n${error.stack ?? ""}`,
                );
              }
            }
          }
        })
        .catch((err: ESObject) => {
          hilog.warn(
            DOMAIN,
            "DisplayLayoutMonitor",
            "getAllDisplays rejected: %{public}s",
            String(err),
          );
        });
    } catch (e) {
      hilog.warn(DOMAIN, "DisplayLayoutMonitor", "pushDisplayLayout failed: %{public}s", String(e));
    }
  }
}
