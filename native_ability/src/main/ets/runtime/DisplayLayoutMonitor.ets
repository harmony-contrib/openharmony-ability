import display from "@ohos.display";
import { hilog } from "@kit.PerformanceAnalysisKit";
import { DisplayPosition } from "../ability/type";
import { ProcessInitializer } from "../ability/ProcessInitializer";
import { DOMAIN } from "../helper/constants";

function sameNumber(a: number, b: number): boolean {
  return a === b || (Number.isNaN(a) && Number.isNaN(b));
}

function sameNumberArray(a: Array<number> | undefined, b: Array<number> | undefined): boolean {
  const left = a ?? [];
  const right = b ?? [];
  if (left.length !== right.length) {
    return false;
  }
  for (let i = 0; i < left.length; i += 1) {
    if (!sameNumber(left[i], right[i])) {
      return false;
    }
  }
  return true;
}

function extractSupportedRefreshRates(d: display.Display): Array<number> {
  const rates: Set<number> = new Set();
  const raw = d.supportedRefreshRates;
  if (Array.isArray(raw)) {
    for (const rate of raw) {
      if (typeof rate === "number" && Number.isFinite(rate) && Number.isInteger(rate) && rate > 0) {
        rates.add(rate);
      }
    }
  }
  const current = d.refreshRate;
  if (
    typeof current === "number" &&
    Number.isFinite(current) &&
    Number.isInteger(current) &&
    current > 0
  ) {
    rates.add(current);
  }
  return Array.from(rates).sort((a: number, b: number): number => a - b);
}

function displayToPosition(d: display.Display): DisplayPosition {
  return {
    id: d.id,
    x: d.x ?? 0,
    y: d.y ?? 0,
    supportedRefreshRates: extractSupportedRefreshRates(d),
  };
}

function cloneDisplayLayout(layout: Array<DisplayPosition>): Array<DisplayPosition> {
  return layout.map(
    (item: DisplayPosition): DisplayPosition => ({
      id: item.id,
      x: item.x,
      y: item.y,
      supportedRefreshRates:
        item.supportedRefreshRates !== undefined ? [...item.supportedRefreshRates] : undefined,
    }),
  );
}

function areDisplayLayoutsEqual(
  a: Array<DisplayPosition> | undefined,
  b: Array<DisplayPosition>,
): boolean {
  if (a === undefined || a.length !== b.length) {
    return false;
  }
  for (let i = 0; i < a.length; i += 1) {
    const left = a[i];
    const right = b[i];
    if (
      !sameNumber(left.id, right.id) ||
      !sameNumber(left.x, right.x) ||
      !sameNumber(left.y, right.y) ||
      !sameNumberArray(left.supportedRefreshRates, right.supportedRefreshRates)
    ) {
      return false;
    }
  }
  return true;
}

/**
 * Process-wide ref-counted monitor for `display` topology changes (`add`/`remove`/`change`).
 * Pushes updated `DisplayPosition[]` snapshots to every active native module lifecycle.
 */
export class DisplayLayoutMonitor {
  private static addListener?: (displayId: number) => void;
  private static removeListener?: (displayId: number) => void;
  private static changeListener?: (displayId: number) => void;
  private static instanceCount: number = 0;
  private static refreshSeq: number = 0;
  private static latestHandledSeq: number = 0;
  private static lastLayout?: Array<DisplayPosition>;
  private static forceNextPush: boolean = false;

  private registered: boolean = false;

  register(): void {
    if (DisplayLayoutMonitor.instanceCount > 0 && DisplayLayoutMonitor.addListener) {
      if (!this.registered) {
        DisplayLayoutMonitor.instanceCount += 1;
        this.registered = true;
      }
    } else {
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
    if (DisplayLayoutMonitor.lastLayout === undefined) {
      try {
        const d = display.getDefaultDisplaySync();
        if (d.alive !== false) {
          const initial: Array<DisplayPosition> = [displayToPosition(d)];
          for (const lifecycle of ProcessInitializer.getLifecycles().values()) {
            const callback = lifecycle.environmentCallback.onDisplayLayoutChange;
            if (typeof callback === "function") {
              try {
                callback(cloneDisplayLayout(initial));
              } catch (e) {
                const error = e as Error;
                hilog.error(
                  DOMAIN,
                  "DisplayLayoutMonitor",
                  "onDisplayLayoutChange callback error: %{public}s",
                  `${String(e)}
${error.stack ?? ""}`,
                );
              }
            }
          }
        }
      } catch {}
    }
    DisplayLayoutMonitor.pushDisplayLayout(true);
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
    DisplayLayoutMonitor.latestHandledSeq = ++DisplayLayoutMonitor.refreshSeq;
    DisplayLayoutMonitor.lastLayout = undefined;
    DisplayLayoutMonitor.forceNextPush = false;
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
    DisplayLayoutMonitor.pushDisplayLayout(false, type, displayId);
  }

  static pushDisplayLayout(
    force: boolean = true,
    eventType?: string,
    eventDisplayId?: number,
  ): void {
    if (force) {
      DisplayLayoutMonitor.forceNextPush = true;
    }
    const seq = ++DisplayLayoutMonitor.refreshSeq;
    try {
      display
        .getAllDisplays()
        .then((displays: Array<display.Display>) => {
          if (seq <= DisplayLayoutMonitor.latestHandledSeq) {
            return;
          }
          DisplayLayoutMonitor.latestHandledSeq = seq;
          const shouldForce = force || DisplayLayoutMonitor.forceNextPush;
          const layout: Array<DisplayPosition> = [];
          for (const d of displays) {
            if (d.alive === false) {
              continue;
            }
            layout.push(displayToPosition(d));
          }
          layout.sort((a: DisplayPosition, b: DisplayPosition): number => a.id - b.id);
          const changed = !areDisplayLayoutsEqual(DisplayLayoutMonitor.lastLayout, layout);
          if (!shouldForce && !changed) {
            if (eventType !== undefined && eventDisplayId !== undefined) {
              if (eventType === "change") {
                hilog.debug(
                  DOMAIN,
                  "DisplayLayoutMonitor",
                  "display on(%{public}s) id=%{public}d — layout unchanged, skipping push",
                  eventType,
                  eventDisplayId,
                );
              } else {
                hilog.info(
                  DOMAIN,
                  "DisplayLayoutMonitor",
                  "display on(%{public}s) id=%{public}d — layout unchanged",
                  eventType,
                  eventDisplayId,
                );
              }
            }
            return;
          }
          if (eventType !== undefined && eventDisplayId !== undefined) {
            hilog.info(
              DOMAIN,
              "DisplayLayoutMonitor",
              "display on(%{public}s) id=%{public}d — refresh layout",
              eventType,
              eventDisplayId,
            );
          }
          const lifecycles = ProcessInitializer.getLifecycles();
          const seqBeforeCallbacks = DisplayLayoutMonitor.refreshSeq;
          let allDelivered = lifecycles.size > 0;
          for (const lifecycle of lifecycles.values()) {
            const callback = lifecycle.environmentCallback.onDisplayLayoutChange;
            if (typeof callback === "function") {
              const snapshot: Array<DisplayPosition> = cloneDisplayLayout(layout);
              try {
                callback(snapshot);
              } catch (e) {
                allDelivered = false;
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
          if (DisplayLayoutMonitor.latestHandledSeq === seq) {
            if (allDelivered) {
              DisplayLayoutMonitor.lastLayout = layout;
              if (DisplayLayoutMonitor.refreshSeq === seqBeforeCallbacks) {
                DisplayLayoutMonitor.forceNextPush = false;
              }
            } else {
              DisplayLayoutMonitor.lastLayout = undefined;
            }
          }
        })
        .catch((err: ESObject) => {
          if (seq <= DisplayLayoutMonitor.latestHandledSeq) {
            return;
          }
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
