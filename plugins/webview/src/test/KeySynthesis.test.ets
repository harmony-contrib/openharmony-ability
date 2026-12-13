// Key-synthesis guard tests: the KeySynthesisSession try/catch must contain the
// SYNCHRONOUS BusinessError 17100001 that an unbound WebviewController raises
// from runJavaScript, notify the unbound callback for that code only, and
// leave the healthy dispatch path untouched.
import { describe, it, expect } from "@ohos/hypium";
import web_webview from "@ohos.web.webview";
import {
  escapeJsString,
  KeySynthesisSession,
  unescapeJsString,
} from "../main/ets/WebviewKeySynthesis";

const ENTER_KEYCODE = 2054;

class FakeBusinessError extends Error {
  code: number | string;
  constructor(code: number | string, message: string) {
    super(message);
    this.code = code;
    this.name = "BusinessError";
  }
}

class UnboundControllerFake {
  runCallCount: number = 0;
  runJavaScript(_script: string): Promise<string> {
    this.runCallCount += 1;
    throw new FakeBusinessError(
      17100001,
      "Init error. The WebviewController must be associated with a Web component",
    );
  }
}

class StringCodeUnboundControllerFake {
  runCallCount: number = 0;
  runJavaScript(_script: string): Promise<string> {
    this.runCallCount += 1;
    throw new FakeBusinessError(
      "17100001",
      "Init error. The WebviewController must be associated with a Web component",
    );
  }
}

class ScriptErrorControllerFake {
  runCallCount: number = 0;
  runJavaScript(_script: string): Promise<string> {
    this.runCallCount += 1;
    throw new FakeBusinessError(1000, "script evaluation failed");
  }
}

class HealthyControllerFake {
  runCallCount: number = 0;
  runJavaScript(_script: string): Promise<string> {
    this.runCallCount += 1;
    return Promise.resolve("ok");
  }
}

interface FakeKeyEvent {
  keyCode: number;
  type: KeyType;
  repeat: boolean;
}

function fakeKey(type: KeyType, keyCode: number): KeyEvent {
  const event: FakeKeyEvent = { keyCode: keyCode, type: type, repeat: false };
  return event as object as KeyEvent;
}

export default function keySynthesisTest() {
  describe("keySynthesis", () => {
    it("unboundControllerSyncThrowIsContainedAndNotifiesUnboundCallback", 0, () => {
      const session = new KeySynthesisSession();
      const probe = new UnboundControllerFake();
      const probeCtrl = probe as object as web_webview.WebviewController;
      let unboundCount = 0;

      session.synthesize(fakeKey(KeyType.Down, ENTER_KEYCODE), probeCtrl, (ctrl) => {
        if (ctrl === probeCtrl) {
          unboundCount += 1;
        }
      });

      expect(probe.runCallCount).assertEqual(1);
      expect(unboundCount).assertEqual(1);

      // Failed keydown was not recorded as dispatched, so a later keyup must not fire on a new controller.
      const healthy = new HealthyControllerFake();
      session.synthesize(
        fakeKey(KeyType.Up, ENTER_KEYCODE),
        healthy as object as web_webview.WebviewController,
      );
      expect(healthy.runCallCount).assertEqual(0);
    });
    it("transientSyncErrorDropsEventWithoutMarkingUnbound", 0, () => {
      const session = new KeySynthesisSession();
      const probe = new ScriptErrorControllerFake();
      const probeCtrl = probe as object as web_webview.WebviewController;
      let unboundCount = 0;

      session.synthesize(fakeKey(KeyType.Down, ENTER_KEYCODE), probeCtrl, () => {
        unboundCount += 1;
      });
      expect(probe.runCallCount).assertEqual(1);
      expect(unboundCount).assertEqual(0);

      session.synthesize(fakeKey(KeyType.Down, ENTER_KEYCODE), probeCtrl, () => {
        unboundCount += 1;
      });
      expect(probe.runCallCount).assertEqual(2);
      expect(unboundCount).assertEqual(0);

      session.synthesize(fakeKey(KeyType.Up, ENTER_KEYCODE), probeCtrl);
      expect(probe.runCallCount).assertEqual(2);
    });
    it("stringCodeSyncThrowMarksUnboundToo", 0, () => {
      const session = new KeySynthesisSession();
      const probe = new StringCodeUnboundControllerFake();
      const probeCtrl = probe as object as web_webview.WebviewController;
      let unboundCount = 0;

      session.synthesize(fakeKey(KeyType.Down, ENTER_KEYCODE), probeCtrl, () => {
        unboundCount += 1;
      });

      expect(probe.runCallCount).assertEqual(1);
      expect(unboundCount).assertEqual(1);
    });
    it("healthyControllerStillDispatchesAcrossGuardWrap", 0, () => {
      const session = new KeySynthesisSession();
      const probe = new HealthyControllerFake();
      const probeCtrl = probe as object as web_webview.WebviewController;
      session.synthesize(fakeKey(KeyType.Down, ENTER_KEYCODE), probeCtrl);
      expect(probe.runCallCount).assertEqual(1);
      session.synthesize(fakeKey(KeyType.Up, ENTER_KEYCODE), probeCtrl);
      expect(probe.runCallCount).assertEqual(2);
    });
    it("escapeAndUnescapeJsStringRoundTripWithoutJson", 0, () => {
      const sample = 'hello "world" \\ line1\nline2\t\u2028中文';
      const escaped = escapeJsString(sample);
      expect(unescapeJsString(escaped)).assertEqual(sample);
      expect(unescapeJsString("plain")).assertEqual("plain");
    });
  });
}
