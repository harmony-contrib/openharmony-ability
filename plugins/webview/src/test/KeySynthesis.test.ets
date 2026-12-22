// Key-synthesis guard tests: the KeySynthesisSession try/catch must contain the
// SYNCHRONOUS BusinessError 17100001 that an unbound WebviewController raises
// from runJavaScript, notify the unbound callback for that code only, and
// leave the healthy dispatch path untouched.
import { describe, it, expect } from "@ohos/hypium";
import { window } from "@kit.ArkUI";
import { KeyCode } from "@kit.InputKit";
import web_webview from "@ohos.web.webview";
import { BridgePluginContext, dispatchWindowKeyPreIme } from "@ohos-rs/ability";
import {
  escapeJsString,
  KeySynthesisSession,
  unescapeJsString,
} from "../main/ets/WebviewKeySynthesis";
import { WebviewWindowBinding } from "../main/ets/WebviewWindowBinding";

const ENTER_KEYCODE = 2054;
const CTRL_LEFT_KEYCODE = 2072;
const CTRL_RIGHT_KEYCODE = 2073;
const ALT_LEFT_KEYCODE = 2045;
const SUPER_LEFT_KEYCODE = 2076;
const KEY_A_KEYCODE = 2017;
const KEY_B_KEYCODE = 2018;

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
  scripts: string[] = [];
  runJavaScript(script: string): Promise<string> {
    this.runCallCount += 1;
    this.scripts.push(script);
    return Promise.resolve("ok");
  }
}

class StubEventWindow {
  private readonly listeners: Set<(eventType: window.WindowEventType) => void> = new Set();

  on(type: string, cb: (eventType: window.WindowEventType) => void): void {
    if (type === "windowEvent") {
      this.listeners.add(cb);
    }
  }

  off(type: string, cb?: (eventType: window.WindowEventType) => void): void {
    if (type === "windowEvent") {
      if (cb !== undefined) {
        this.listeners.delete(cb);
      } else {
        this.listeners.clear();
      }
    }
  }

  emitWindowEvent(eventType: window.WindowEventType): void {
    for (const cb of Array.from(this.listeners)) {
      cb(eventType);
    }
  }

  listenerCount(): number {
    return this.listeners.size;
  }
}

class StubPluginContext {
  forwardKeyEvent(_event: KeyEvent): void {}
}

interface FakeKeyEvent {
  keyCode: number;
  type: KeyType;
  repeat: boolean;
  keyText?: string;
  getModifierKeyState?: (keys: string[]) => boolean;
}

function fakeKey(
  type: KeyType,
  keyCode: number,
  keyText?: string,
  modifiers?: Set<string>,
): KeyEvent {
  const event: FakeKeyEvent = {
    keyCode: keyCode,
    type: type,
    repeat: false,
    keyText,
    getModifierKeyState: (keys: string[]): boolean => {
      if (modifiers === undefined) {
        return false;
      }
      return keys.every((k: string): boolean => modifiers.has(k));
    },
  };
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
    it(
      "resetModifiersAndPressedKeysClearsStuckModifiersAndRepeatWhilePreservingDispatchedKeys",
      0,
      () => {
        const session = new KeySynthesisSession();
        const probe = new HealthyControllerFake();
        const probeCtrl = probe as object as web_webview.WebviewController;

        // Press Ctrl + A.
        session.synthesize(fakeKey(KeyType.Down, CTRL_LEFT_KEYCODE), probeCtrl);
        session.synthesize(fakeKey(KeyType.Down, KEY_A_KEYCODE), probeCtrl);
        expect(probe.scripts.length).assertEqual(2);
        expect(probe.scripts[1]).assertContain("ctrlKey:true");
        expect(probe.scripts[1]).assertContain("repeat:false");

        // Simulate window focus loss: modifiers and pressedKeys clear, dispatchedKeys stays.
        session.resetModifiersAndPressedKeys();

        // Next keydown (B) has ctrlKey:false (no stuck modifier).
        session.synthesize(fakeKey(KeyType.Down, KEY_B_KEYCODE), probeCtrl);
        expect(probe.scripts.length).assertEqual(3);
        expect(probe.scripts[2]).assertContain("ctrlKey:false");

        // Pressing A again starts fresh (repeat:false because pressedKeys was cleared).
        session.synthesize(fakeKey(KeyType.Down, KEY_A_KEYCODE), probeCtrl);
        expect(probe.scripts.length).assertEqual(4);
        expect(probe.scripts[3]).assertContain("repeat:false");

        // Releasing A after focus loss still emits its paired keyup once.
        session.resetModifiersAndPressedKeys();
        session.synthesize(fakeKey(KeyType.Up, KEY_A_KEYCODE), probeCtrl);
        expect(probe.scripts.length).assertEqual(5);
        expect(probe.scripts[4]).assertContain('"keyup"');

        // A second keyup for A is ignored.
        session.synthesize(fakeKey(KeyType.Up, KEY_A_KEYCODE), probeCtrl);
        expect(probe.scripts.length).assertEqual(5);
      },
    );
    it("webviewWindowBindingBlocksPoliciesTracksPhysicalModifiersAndResetsOnFocusChange", 0, () => {
      const stubWin = new StubEventWindow();
      const winHandle = stubWin as object as window.Window;
      const pluginContext = new StubPluginContext() as object as BridgePluginContext;
      const ctrl = new HealthyControllerFake() as object as web_webview.WebviewController;

      const binding = new WebviewWindowBinding(1, winHandle, pluginContext, false, false);
      binding.attachController(ctrl, false, false);
      try {
        expect(stubWin.listenerCount()).assertEqual(1);

        // Press physical Ctrl (modifier snapshot omitted/false on subsequent key).
        expect(
          dispatchWindowKeyPreIme(winHandle, fakeKey(KeyType.Down, CTRL_LEFT_KEYCODE), 1),
        ).assertFalse();

        // Printable keyText wins over physical keyCode (non-US layout: physical B typing 'c').
        expect(
          dispatchWindowKeyPreIme(winHandle, fakeKey(KeyType.Down, KEY_B_KEYCODE, "c"), 1),
        ).assertTrue();
        expect(
          dispatchWindowKeyPreIme(winHandle, fakeKey(KeyType.Down, KeyCode.KEYCODE_C, "j"), 1),
        ).assertFalse();

        // Zoom shortcuts blocked for regular & numpad keys when Alt/Super are not held.
        expect(
          dispatchWindowKeyPreIme(
            winHandle,
            fakeKey(KeyType.Down, KeyCode.KEYCODE_NUMPAD_EQUALS),
            1,
          ),
        ).assertTrue();
        expect(
          dispatchWindowKeyPreIme(winHandle, fakeKey(KeyType.Down, KeyCode.KEYCODE_NUMPAD_ADD), 1),
        ).assertTrue();
        expect(
          dispatchWindowKeyPreIme(
            winHandle,
            fakeKey(KeyType.Down, KeyCode.KEYCODE_EQUALS, "equals"),
            1,
          ),
        ).assertTrue();

        // Ctrl+Alt+= and Ctrl+Super+= must NOT be swallowed as zoom shortcuts.
        dispatchWindowKeyPreIme(winHandle, fakeKey(KeyType.Down, ALT_LEFT_KEYCODE), 1);
        expect(
          dispatchWindowKeyPreIme(winHandle, fakeKey(KeyType.Down, KeyCode.KEYCODE_EQUALS), 1),
        ).assertFalse();
        dispatchWindowKeyPreIme(winHandle, fakeKey(KeyType.Up, ALT_LEFT_KEYCODE), 1);

        dispatchWindowKeyPreIme(winHandle, fakeKey(KeyType.Down, SUPER_LEFT_KEYCODE), 1);
        expect(
          dispatchWindowKeyPreIme(winHandle, fakeKey(KeyType.Down, KeyCode.KEYCODE_EQUALS), 1),
        ).assertFalse();
        dispatchWindowKeyPreIme(winHandle, fakeKey(KeyType.Up, SUPER_LEFT_KEYCODE), 1);

        // Window focus loss clears stuck physical Ctrl.
        stubWin.emitWindowEvent(window.WindowEventType.WINDOW_INACTIVE);
        expect(
          dispatchWindowKeyPreIme(winHandle, fakeKey(KeyType.Down, KeyCode.KEYCODE_C), 1),
        ).assertFalse();
        expect(
          dispatchWindowKeyPreIme(winHandle, fakeKey(KeyType.Down, KeyCode.KEYCODE_EQUALS), 1),
        ).assertFalse();
      } finally {
        binding.dispose();
        expect(stubWin.listenerCount()).assertEqual(0);
      }
    });
    it("focusedWebviewBindingSynthesizesLogicalKeyMatchingPolicyFilter", 0, () => {
      const stubWin = new StubEventWindow();
      const winHandle = stubWin as object as window.Window;
      const pluginContext = new StubPluginContext() as object as BridgePluginContext;
      const probe = new HealthyControllerFake();
      const ctrl = probe as object as web_webview.WebviewController;
      const ctrlMod = new Set<string>(["Ctrl"]);

      const binding = new WebviewWindowBinding(1, winHandle, pluginContext, false, false);
      binding.onEntryFocus(ctrl, true, false, false);
      try {
        // 1. Physical '=' (2058) typing 'j' with zoomHotkeys=false: filter allows it through,
        //    synthesis must emit logical key "j" (NOT "=") with physical code "Equal".
        expect(
          dispatchWindowKeyPreIme(
            winHandle,
            fakeKey(KeyType.Down, KeyCode.KEYCODE_EQUALS, "j", ctrlMod),
            1,
          ),
        ).assertFalse();
        expect(probe.scripts.length).assertEqual(1);
        expect(probe.scripts[0]).assertContain('key:"j"');
        expect(probe.scripts[0]).assertContain('code:"Equal"');

        // 2. Physical 'C' (2019) typing 'j' with clipboard=false: filter allows it through,
        //    synthesis must emit logical key "j" (NOT "c") with physical code "KeyC".
        expect(
          dispatchWindowKeyPreIme(
            winHandle,
            fakeKey(KeyType.Down, KeyCode.KEYCODE_C, "j", ctrlMod),
            1,
          ),
        ).assertFalse();
        expect(probe.scripts.length).assertEqual(2);
        expect(probe.scripts[1]).assertContain('key:"j"');
        expect(probe.scripts[1]).assertContain('code:"KeyC"');

        // Switch policy to zoomHotkeys=true.
        binding.onEntryFocus(ctrl, true, true, true);
        probe.scripts = [];

        // 3. Physical 'B' (2018) typing '=' with zoomHotkeys=true: filter allows it through,
        //    synthesis emits logical key "=" with physical code "KeyB".
        expect(
          dispatchWindowKeyPreIme(winHandle, fakeKey(KeyType.Down, KEY_B_KEYCODE, "=", ctrlMod), 1),
        ).assertFalse();
        expect(probe.scripts.length).assertEqual(1);
        expect(probe.scripts[0]).assertContain('key:"="');
        expect(probe.scripts[0]).assertContain('code:"KeyB"');

        // 4. Physical KEYCODE_PLUS (2066) typing '+' with zoomHotkeys=true: filter allows it
        //    through, synthesis emits logical key "+", code "Equal", keyCode 187.
        expect(
          dispatchWindowKeyPreIme(
            winHandle,
            fakeKey(KeyType.Down, KeyCode.KEYCODE_PLUS, "+", ctrlMod),
            1,
          ),
        ).assertFalse();
        expect(probe.scripts.length).assertEqual(2);
        expect(probe.scripts[1]).assertContain('key:"+"');
        expect(probe.scripts[1]).assertContain('code:"Equal"');
        expect(probe.scripts[1]).assertContain("keyCode:187");
      } finally {
        binding.dispose();
      }
    });
    it("keySynthesisTracksModifierSnapshotLeftRightAndPairsKeyupLogicalKey", 0, () => {
      const session = new KeySynthesisSession();
      const probe = new HealthyControllerFake();
      const probeCtrl = probe as object as web_webview.WebviewController;
      const ctrlSnapshot = new Set<string>(["Ctrl"]);

      // 1. Snapshot Ctrl without prior physical Ctrl Down still emits ctrlKey:true.
      session.synthesize(fakeKey(KeyType.Down, KEY_A_KEYCODE, "a", ctrlSnapshot), probeCtrl);
      expect(probe.scripts.length).assertEqual(1);
      expect(probe.scripts[0]).assertContain("ctrlKey:true");

      // 2. Pressing both Left+Right Ctrl and releasing Left Ctrl keeps Right Ctrl active.
      session.synthesize(fakeKey(KeyType.Down, CTRL_LEFT_KEYCODE), probeCtrl);
      session.synthesize(fakeKey(KeyType.Down, CTRL_RIGHT_KEYCODE), probeCtrl);
      session.synthesize(fakeKey(KeyType.Up, CTRL_LEFT_KEYCODE), probeCtrl);
      session.synthesize(fakeKey(KeyType.Down, KEY_B_KEYCODE, "b"), probeCtrl);
      expect(probe.scripts[probe.scripts.length - 1]).assertContain("ctrlKey:true");
      session.synthesize(fakeKey(KeyType.Up, CTRL_RIGHT_KEYCODE), probeCtrl);
      session.synthesize(fakeKey(KeyType.Down, KEY_B_KEYCODE, "b"), probeCtrl);
      expect(probe.scripts[probe.scripts.length - 1]).assertContain("ctrlKey:false");

      // 3. Exact keydown/keyup logical key pairing when KeyType.Up carries empty keyText:
      //    (a) mapped keyCode (physical B typing "=")
      probe.scripts = [];
      session.synthesize(fakeKey(KeyType.Down, KEY_B_KEYCODE, "="), probeCtrl);
      session.synthesize(fakeKey(KeyType.Up, KEY_B_KEYCODE, ""), probeCtrl);
      expect(probe.scripts.length).assertEqual(2);
      expect(probe.scripts[0]).assertContain('"keydown"');
      expect(probe.scripts[0]).assertContain('key:"="');
      expect(probe.scripts[0]).assertContain('code:"KeyB"');
      expect(probe.scripts[1]).assertContain('"keyup"');
      expect(probe.scripts[1]).assertContain('key:"="');
      expect(probe.scripts[1]).assertContain('code:"KeyB"');

      //    (b) unmapped keyCode (KEYCODE_AT = 2065 typing "@")
      probe.scripts = [];
      session.synthesize(fakeKey(KeyType.Down, KeyCode.KEYCODE_AT, "@"), probeCtrl);
      session.synthesize(fakeKey(KeyType.Up, KeyCode.KEYCODE_AT, ""), probeCtrl);
      expect(probe.scripts.length).assertEqual(2);
      expect(probe.scripts[0]).assertContain('"keydown"');
      expect(probe.scripts[0]).assertContain('key:"@"');
      expect(probe.scripts[0]).assertContain('code:""');
      expect(probe.scripts[1]).assertContain('"keyup"');
      expect(probe.scripts[1]).assertContain('key:"@"');
      expect(probe.scripts[1]).assertContain('code:""');
    });
    it("webviewWindowBindingPreservesDispatchedKeysAcrossBlurAndFocusOnSameController", 0, () => {
      const stubWin = new StubEventWindow();
      const winHandle = stubWin as object as window.Window;
      const pluginContext = new StubPluginContext() as object as BridgePluginContext;
      const probe1 = new HealthyControllerFake();
      const ctrl1 = probe1 as object as web_webview.WebviewController;
      const probe2 = new HealthyControllerFake();
      const ctrl2 = probe2 as object as web_webview.WebviewController;

      const binding = new WebviewWindowBinding(1, winHandle, pluginContext, true, true);
      binding.onEntryFocus(ctrl1, true, true, true);
      try {
        // 1. Ctrl Down -> A Down on ctrl1.
        dispatchWindowKeyPreIme(winHandle, fakeKey(KeyType.Down, CTRL_LEFT_KEYCODE), 1);
        dispatchWindowKeyPreIme(winHandle, fakeKey(KeyType.Down, KEY_A_KEYCODE, "a"), 1);
        expect(probe1.scripts.length).assertEqual(2);
        expect(probe1.scripts[0]).assertContain('"keydown"');
        expect(probe1.scripts[0]).assertContain('key:"Control"');
        expect(probe1.scripts[1]).assertContain('"keydown"');
        expect(probe1.scripts[1]).assertContain('key:"a"');
        expect(probe1.scripts[1]).assertContain("ctrlKey:true");

        // 2. Window focus loss emits WINDOW_INACTIVE + Web.onBlur -> return emits WINDOW_ACTIVE + Web.onFocus.
        stubWin.emitWindowEvent(window.WindowEventType.WINDOW_INACTIVE);
        binding.onEntryBlur(ctrl1);
        stubWin.emitWindowEvent(window.WindowEventType.WINDOW_ACTIVE);
        binding.onEntryFocus(ctrl1, true, true, true);

        // 3. Releasing A then Ctrl on the same controller still synthesizes both paired keyups.
        dispatchWindowKeyPreIme(winHandle, fakeKey(KeyType.Up, KEY_A_KEYCODE, "a"), 1);
        dispatchWindowKeyPreIme(winHandle, fakeKey(KeyType.Up, CTRL_LEFT_KEYCODE), 1);
        expect(probe1.scripts.length).assertEqual(4);
        expect(probe1.scripts[2]).assertContain('"keyup"');
        expect(probe1.scripts[2]).assertContain('key:"a"');
        expect(probe1.scripts[3]).assertContain('"keyup"');
        expect(probe1.scripts[3]).assertContain('key:"Control"');

        // 4. Switching focus to a second controller ctrl2 clears ctrl1's pending dispatchedKeys.
        probe1.scripts = [];
        probe2.scripts = [];
        dispatchWindowKeyPreIme(winHandle, fakeKey(KeyType.Down, CTRL_LEFT_KEYCODE), 1);
        dispatchWindowKeyPreIme(winHandle, fakeKey(KeyType.Down, KEY_A_KEYCODE, "a"), 1);
        expect(probe1.scripts.length).assertEqual(2);

        binding.onEntryBlur(ctrl1);
        binding.onEntryFocus(ctrl2, true, true, true);

        // Key-ups arriving on ctrl2 must NOT synthesize ctrl1's pending keys.
        dispatchWindowKeyPreIme(winHandle, fakeKey(KeyType.Up, KEY_A_KEYCODE, "a"), 1);
        dispatchWindowKeyPreIme(winHandle, fakeKey(KeyType.Up, CTRL_LEFT_KEYCODE), 1);
        expect(probe2.scripts.length).assertEqual(0);

        // Returning focus to ctrl1 does not resurrect the cleared dispatchedKeys either.
        binding.onEntryBlur(ctrl2);
        binding.onEntryFocus(ctrl1, true, true, true);
        dispatchWindowKeyPreIme(winHandle, fakeKey(KeyType.Up, KEY_A_KEYCODE, "a"), 1);
        dispatchWindowKeyPreIme(winHandle, fakeKey(KeyType.Up, CTRL_LEFT_KEYCODE), 1);
        expect(probe1.scripts.length).assertEqual(2);

        // 5. Removing a previously blurred controller also clears its pending dispatchedKeys.
        probe1.scripts = [];
        dispatchWindowKeyPreIme(winHandle, fakeKey(KeyType.Down, KEY_A_KEYCODE, "a"), 1);
        expect(probe1.scripts.length).assertEqual(1);
        binding.onEntryBlur(ctrl1);
        binding.onEntryRemoved(ctrl1);
        binding.onEntryFocus(ctrl1, true, true, true);
        dispatchWindowKeyPreIme(winHandle, fakeKey(KeyType.Up, KEY_A_KEYCODE, "a"), 1);
        expect(probe1.scripts.length).assertEqual(1);

        // 6. Calling onEntryFocus on an already-focused controller (e.g. left mouse press while
        //    holding Ctrl) must NOT reset held modifiers.
        probe1.scripts = [];
        dispatchWindowKeyPreIme(winHandle, fakeKey(KeyType.Down, CTRL_LEFT_KEYCODE), 1);
        binding.onEntryFocus(ctrl1, true, true, true);
        dispatchWindowKeyPreIme(winHandle, fakeKey(KeyType.Down, KEY_A_KEYCODE, "a"), 1);
        expect(probe1.scripts.length).assertEqual(2);
        expect(probe1.scripts[1]).assertContain('key:"a"');
        expect(probe1.scripts[1]).assertContain("ctrlKey:true");
      } finally {
        binding.dispose();
      }
    });
  });
}
