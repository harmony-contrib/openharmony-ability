// RectThrottle channel-isolation tests. Every NativeAbility main-window fan-out and every
// BridgeHost component binding addresses its window as logical windowId 0; before throttle
// channels existed they shared one slot, so a Float-hosted module's trailing rect could be
// delivered through the main window's dispatch function (and vice versa).
//
// NOTE: this module's LocalUnit target currently cannot run at all (pre-existing compile
// errors: UI-syntax files in src/main/ets are not supported by the local-test compiler).
// These cases are the durable encoding of assertions verified at authoring time by
// executing the production RectThrottle in a throwaway Node harness, including a mutation
// run against the pre-channel implementation (the isolation / per-payload dispatch /
// clearChannel / stale-timer cases all went red).
import { describe, it, expect } from "@ohos/hypium";
import { RectThrottle } from "../main/ets/window/RectThrottle";

interface Sample {
  v: number;
}

function sleep(ms: number): Promise<void> {
  return new Promise<void>((resolve: () => void): void => {
    setTimeout(resolve, ms);
  });
}

function collect(target: number[]): (w: object) => void {
  return (w: object): void => {
    target.push((w as Sample).v);
  };
}

export default function rectThrottleTest() {
  describe("rectThrottle", () => {
    it("trailingPayloadUsesItsOwnDispatchFunction", 0, async () => {
      const throttle = new RectThrottle((_wid: number): boolean => false);
      const first: number[] = [];
      const latest: number[] = [];
      throttle.dispatch(0, { v: 1 } as Sample, collect(first), "rect", "ability#1");
      throttle.dispatch(0, { v: 2 } as Sample, collect(first), "rect", "ability#1");
      throttle.dispatch(0, { v: 3 } as Sample, collect(latest), "rect", "ability#1");
      await sleep(40);
      expect(first.join(",")).assertEqual("1");
      expect(latest.join(",")).assertEqual("3");
    });

    it("sameLogicalWindowOnDifferentChannelsNeverCoalesces", 0, async () => {
      const throttle = new RectThrottle((_wid: number): boolean => false);
      const main: number[] = [];
      const host: number[] = [];
      throttle.dispatch(0, { v: 1 } as Sample, collect(main), "rect", "ability#1");
      throttle.dispatch(0, { v: 11 } as Sample, collect(host), "rect", "host#1");
      throttle.dispatch(0, { v: 2 } as Sample, collect(main), "rect", "ability#1");
      throttle.dispatch(0, { v: 12 } as Sample, collect(host), "rect", "host#1");
      await sleep(40);
      expect(main.join(",")).assertEqual("1,2");
      expect(host.join(",")).assertEqual("11,12");
    });

    it("clearChannelDropsOnlyThatChannel", 0, async () => {
      const throttle = new RectThrottle((_wid: number): boolean => false);
      const cleared: number[] = [];
      const kept: number[] = [];
      throttle.dispatch(0, { v: 1 } as Sample, collect(cleared), "rect", "host#1");
      throttle.dispatch(0, { v: 2 } as Sample, collect(cleared), "rect", "host#1");
      throttle.dispatch(0, { v: 1 } as Sample, collect(kept), "rect", "host#2");
      throttle.dispatch(0, { v: 2 } as Sample, collect(kept), "rect", "host#2");
      throttle.clearChannel("host#1");
      await sleep(40);
      expect(cleared.join(",")).assertEqual("1");
      expect(kept.join(",")).assertEqual("1,2");
    });

    it("staleTimerNeverFlushesNewerSlot", 0, async () => {
      const throttle = new RectThrottle((_wid: number): boolean => false);
      const out: number[] = [];
      throttle.dispatch(0, { v: 1 } as Sample, collect(out), "rect", "c");
      throttle.clearChannel("c");
      throttle.dispatch(0, { v: 2 } as Sample, collect(out), "rect", "c");
      throttle.dispatch(0, { v: 3 } as Sample, collect(out), "rect", "c");
      await sleep(40);
      expect(out.join(",")).assertEqual("1,2,3");
    });

    it("clearWindowDropsEveryChannelOfThatWindow", 0, async () => {
      const throttle = new RectThrottle((_wid: number): boolean => false);
      const out: number[] = [];
      throttle.dispatch(7, { v: 1 } as Sample, collect(out), "rect");
      throttle.dispatch(7, { v: 2 } as Sample, collect(out), "rect");
      throttle.dispatch(7, { v: 1 } as Sample, collect(out), "size", "x");
      throttle.dispatch(7, { v: 2 } as Sample, collect(out), "size", "x");
      throttle.clearWindow(7);
      await sleep(40);
      expect(out.join(",")).assertEqual("1,1");
    });
  });
}
