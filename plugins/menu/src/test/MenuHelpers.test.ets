import { describe, expect, it } from "@ohos/hypium";
import { KeyCode } from "@kit.InputKit";
import common from "@ohos.app.ability.common";
import window from "@ohos.window";
import {
  BridgeHostRegistry,
  registerWindowEditTarget,
  WindowEditTarget,
  WindowManager,
} from "@ohos-rs/ability";
import {
  AcceleratorMatcher,
  getAcceleratorMatcher,
  unregisterAcceleratorMatcher,
} from "../main/ets/accelerator_matcher";
import {
  getPredefinedActionExecutor,
  PredefinedActionExecutor,
  registerWindowMenuExecutor,
} from "../main/ets/menu";
import { setMenuClickHandler, unregisterMenuClickHandler } from "../main/ets/MenuBarComponent";
import { estimateMenuWidth, nativeIconColor, nativeIconResource } from "../main/ets/MenuIconCache";
import { CoreMenuBarPort } from "../main/ets/MenuPlugin";
import { MenuItemData } from "../main/ets/menu_types";
import { findMenubarItemByName, stripMnemonics } from "../main/ets/mnemonic";

const CTRL_LEFT_KEYCODE = 2072;
const ALT_LEFT_KEYCODE = 2045;
const SUPER_LEFT_KEYCODE = 2076;

class StubAbilityContext {
  terminateCalls: number = 0;
  hideCalls: number = 0;

  async terminateSelf(): Promise<void> {
    this.terminateCalls += 1;
  }

  async hideAbility(): Promise<void> {
    this.hideCalls += 1;
  }
}

interface StubAlertDialogOptions {
  title: string;
  message: string;
}

class StubWindowUIContext {
  private readonly hostContext: common.UIAbilityContext;
  readonly alertDialogs: StubAlertDialogOptions[] = [];

  constructor(hostContext: common.UIAbilityContext) {
    this.hostContext = hostContext;
  }

  getHostContext(): common.UIAbilityContext {
    return this.hostContext;
  }

  showAlertDialog(options: StubAlertDialogOptions): void {
    this.alertDialogs.push(options);
  }
}

class StubMenuWindow {
  private readonly id: number;
  readonly stubUiContext?: StubWindowUIContext;
  throwOnUiContext: boolean = false;

  constructor(id: number, hostContext?: common.UIAbilityContext) {
    this.id = id;
    this.stubUiContext =
      hostContext !== undefined ? new StubWindowUIContext(hostContext) : undefined;
  }

  getWindowProperties(): window.WindowProperties {
    return {
      id: this.id,
      windowRect: { left: 0, top: 0, width: 800, height: 600 },
    } as window.WindowProperties;
  }

  getUIContext(): StubWindowUIContext | undefined {
    if (this.throwOnUiContext) {
      throw new Error("UIContext unavailable");
    }
    return this.stubUiContext;
  }
}

class StubManagedFloatWindow extends StubMenuWindow {
  windowEventSubscribes: number = 0;
  private readonly nestedChildFactory?: () => window.Window;

  constructor(
    id: number,
    hostContext?: common.UIAbilityContext,
    nestedChildFactory?: () => window.Window,
  ) {
    super(id, hostContext);
    this.nestedChildFactory = nestedChildFactory;
  }

  on(type: string, _callback: ESObject): void {
    if (type === "windowEvent") {
      this.windowEventSubscribes += 1;
    }
  }

  off(_type: string, _callback?: ESObject): void {}

  async loadContentByName(_route: string, _storage?: LocalStorage): Promise<void> {}

  getWindowStatus(): window.WindowStatusType {
    return window.WindowStatusType.UNDEFINED;
  }

  async resize(_width: number, _height: number): Promise<void> {}

  async moveWindowTo(_x: number, _y: number): Promise<void> {}

  async showWindow(_options?: ESObject): Promise<void> {}

  async destroyWindow(): Promise<void> {}

  async createSubWindowWithOptions(
    _name: string,
    _options: window.SubWindowOptions,
  ): Promise<window.Window> {
    if (this.nestedChildFactory !== undefined) {
      return this.nestedChildFactory();
    }
    throw new Error("nested sub-window factory not configured");
  }
}

class StubWindowStage {
  private readonly mainWin: window.Window;
  private readonly subWindowFactory?: (name: string) => window.Window;

  constructor(mainWin: window.Window, subWindowFactory?: (name: string) => window.Window) {
    this.mainWin = mainWin;
    this.subWindowFactory = subWindowFactory;
  }

  getMainWindowSync(): window.Window {
    return this.mainWin;
  }

  async createSubWindow(name: string): Promise<window.Window> {
    if (this.subWindowFactory === undefined) {
      throw new Error("sub-window factory not configured");
    }
    return this.subWindowFactory(name);
  }

  async createSubWindowWithOptions(
    name: string,
    _options: window.SubWindowOptions,
  ): Promise<window.Window> {
    if (this.subWindowFactory === undefined) {
      throw new Error("sub-window factory not configured");
    }
    return this.subWindowFactory(name);
  }
}

class StubEditTarget implements WindowEditTarget {
  copyCalls: number = 0;

  copy(): void {
    this.copyCalls += 1;
  }

  cut(): void {}

  paste(): void {}

  selectAll(): void {}

  undo(): void {}

  redo(): void {}
}

class StubZoomPolicyEditTarget extends StubEditTarget {
  private readonly zoomAllowed: boolean;

  constructor(zoomAllowed: boolean) {
    super();
    this.zoomAllowed = zoomAllowed;
  }

  isZoomAllowed(): boolean {
    return this.zoomAllowed;
  }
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
    keyCode,
    type,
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

export default function menuHelpersTest() {
  describe("menuHelpers", () => {
    it("stripMnemonicsHandlesEscapedAmpersandsSingleMarkersAndNul", 0, () => {
      expect(stripMnemonics("File")).assertEqual("File");
      expect(stripMnemonics("&File")).assertEqual("File");
      expect(stripMnemonics("Save && Exit")).assertEqual("Save & Exit");
      expect(stripMnemonics("A &&& B")).assertEqual("A & B");
      expect(stripMnemonics("A &&&& B")).assertEqual("A && B");
      expect(stripMnemonics("Trailing&")).assertEqual("Trailing");
      expect(stripMnemonics("a\u0000b&c")).assertEqual("a\u0000bc");

      const withMnemonic: MenuItemData[] = [{ id: "1", type: "item", text: "&File" }];
      const plain: MenuItemData[] = [{ id: "1", type: "item", text: "File" }];
      expect(estimateMenuWidth(withMnemonic)).assertEqual(estimateMenuWidth(plain));
    });

    it("findMenubarItemByNamePrefersExactThenDisplayLabelThenStripped", 0, () => {
      const items: MenuItemData[] = [
        { id: "mnemonic-file", type: "submenu", text: "&File" },
        { id: "literal-file", type: "submenu", text: "File" },
        { id: "rd", type: "submenu", text: "R&&D" },
      ];
      // Exact raw text match wins over stripped match.
      expect(findMenubarItemByName(items, "File")?.id).assertEqual("literal-file");
      expect(findMenubarItemByName(items, "&File")?.id).assertEqual("mnemonic-file");
      // Displayed label "R&D" matches raw "R&&D" without stripping the query's '&'.
      expect(findMenubarItemByName(items, "R&D")?.id).assertEqual("rd");
      // When only "&File" exists, plain "File" still matches via pass 2.
      expect(findMenubarItemByName([items[0]], "File")?.id).assertEqual("mnemonic-file");
      // Mnemonic-marked query "&R&&D" still matches via pass 3.
      expect(findMenubarItemByName([items[2]], "&R&&D")?.id).assertEqual("rd");
    });

    it("getPredefinedActionExecutorIsolatesSecondaryAbilityFromMainExecutor", 0, async () => {
      const ability0 = new StubAbilityContext();
      const ability1 = new StubAbilityContext();
      const ability0Ctx = ability0 as object as common.UIAbilityContext;
      const ability1Ctx = ability1 as object as common.UIAbilityContext;
      const mainWinStub = new StubManagedFloatWindow(101, ability0Ctx);
      const mainWin = mainWinStub as object as window.Window;
      const floatChildStub = new StubManagedFloatWindow(102, ability0Ctx);
      const floatChildWin = floatChildStub as object as window.Window;
      const secondaryAbilityWin = new StubMenuWindow(201, ability1Ctx) as object as window.Window;
      const mainStage = new StubWindowStage(mainWin) as object as window.WindowStage;

      WindowManager.init(ability0Ctx);
      const wm = WindowManager.getInstance();
      wm.registerUIAbilityStage(0, mainStage, ability0Ctx, false, false);

      let mainExitCalls = 0;
      let mainAboutCalls = 0;
      const mainExec = new PredefinedActionExecutor((): void => {
        mainExitCalls += 1;
      });
      mainExec.setContext(ability0Ctx);
      mainExec.setWindow(mainWin);
      mainExec.setShowAboutFn((): void => {
        mainAboutCalls += 1;
      });
      let unregisterMain = registerWindowMenuExecutor(mainWin, mainExec);
      const floatEditTarget = new StubEditTarget();
      const secondaryEditTarget = new StubEditTarget();
      const unregisterFloatEdit = registerWindowEditTarget(floatChildWin, floatEditTarget);
      const unregisterSecondaryEdit = registerWindowEditTarget(
        secondaryAbilityWin,
        secondaryEditTarget,
      );

      try {
        // 1. Unbound child Float sub-window (same UIAbilityContext):
        //    - implicit getPredefinedActionExecutor() returns unpinned mainExec;
        //    - explicit getPredefinedActionExecutor(floatChildWin) ALWAYS returns a pinned executor
        //      even when floatChildWin === defaultTarget, so later focus/interaction shifts before
        //      await execute(...) never hijack the target window.
        wm.setUserInteractedWindow(102, floatChildWin);
        expect(getPredefinedActionExecutor()).assertEqual(mainExec);
        const sameDefaultPinned = getPredefinedActionExecutor(floatChildWin);
        expect(sameDefaultPinned !== null).assertTrue();
        expect(sameDefaultPinned !== mainExec).assertTrue();

        // Switch interaction to a different window before invoking execute("copy"):
        // the explicitly acquired executor MUST remain pinned to floatChildWin.
        wm.setUserInteractedWindow(201, secondaryAbilityWin);
        await sameDefaultPinned!.execute("copy");
        expect(floatEditTarget.copyCalls).assertEqual(1);
        expect(secondaryEditTarget.copyCalls).assertEqual(0);

        // execute("about") on a same-Ability unbound Float child targets the Float child's
        // UIContext first, and falls back to mainExec's showAboutFn if getUIContext() throws.
        await sameDefaultPinned!.execute("about", { name: "DemoApp" });
        expect(floatChildStub.stubUiContext?.alertDialogs.length).assertEqual(1);
        expect(floatChildStub.stubUiContext?.alertDialogs[0].title).assertEqual("DemoApp");
        expect(mainAboutCalls).assertEqual(0);

        floatChildStub.throwOnUiContext = true;
        await sameDefaultPinned!.execute("about", { name: "FallbackApp" });
        expect(mainAboutCalls).assertEqual(1);
        floatChildStub.throwOnUiContext = false;

        // execute("hide") on a same-Ability unbound Float child passes floatChildWin to
        // WindowManager.hideAbility (not mainWin) and hides Ability 0.
        wm.setUserInteractedWindow(102, floatChildWin);
        const floatSubscribesBefore = floatChildStub.windowEventSubscribes;
        const mainSubscribesBefore = mainWinStub.windowEventSubscribes;
        await sameDefaultPinned!.execute("hide");
        expect(ability0.hideCalls).assertEqual(1);
        expect(ability1.hideCalls).assertEqual(0);
        expect(floatChildStub.windowEventSubscribes > floatSubscribesBefore).assertTrue();
        expect(mainWinStub.windowEventSubscribes).assertEqual(mainSubscribesBefore);
        expect(wm.getLastInteractedWindow()).assertEqual(null);

        // 2. Unbound secondary Ability window (distinct UIAbilityContext) gets a target-scoped
        //    executor bound to Ability 1; hide must target Ability 1, NOT Ability 0.
        //    Option B (design D9): quit is an explicit app exit and terminates every live
        //    UIAbility stage (here only stage 0 is registered), regardless of the target window.
        wm.setUserInteractedWindow(201, secondaryAbilityWin);
        const secondaryExec = getPredefinedActionExecutor();
        expect(secondaryExec !== null).assertTrue();
        expect(secondaryExec !== mainExec).assertTrue();

        await secondaryExec!.execute("quit");
        expect(ability0.terminateCalls).assertEqual(1);
        expect(ability1.terminateCalls).assertEqual(0);
        expect(mainExitCalls).assertEqual(0);
        // terminateAllAbilityWindows cleaned up stage 0; restore it for the remaining steps.
        wm.registerUIAbilityStage(0, mainStage, ability0Ctx, false, false);

        await secondaryExec!.execute("hide");
        expect(ability1.hideCalls).assertEqual(1);
        expect(ability0.hideCalls).assertEqual(1);

        // 2b. Passing explicit floatChildWin while lastInteractedWindow points to a DIFFERENT
        //     window returns a target-pinned executor delegating quit to mainExec's exitFn
        //     while targeting floatChildWin for window-level actions.
        const pinnedFloatExec = getPredefinedActionExecutor(floatChildWin);
        expect(pinnedFloatExec !== null).assertTrue();
        expect(pinnedFloatExec !== mainExec).assertTrue();
        await pinnedFloatExec!.execute("quit");
        expect(mainExitCalls).assertEqual(1);
        expect(ability0.terminateCalls).assertEqual(1);
        expect(ability1.terminateCalls).assertEqual(0);
        await pinnedFloatExec!.execute("copy");
        expect(floatEditTarget.copyCalls).assertEqual(2);
        expect(secondaryEditTarget.copyCalls).assertEqual(0);

        // 2c. Passing explicit secondaryAbilityWin while lastInteractedWindow points elsewhere
        //     still isolates quit/hide and window-level actions to Ability 1 / secondaryAbilityWin.
        wm.setUserInteractedWindow(102, floatChildWin);
        const explicitSecondaryExec = getPredefinedActionExecutor(secondaryAbilityWin);
        expect(explicitSecondaryExec !== null).assertTrue();
        expect(explicitSecondaryExec !== mainExec).assertTrue();
        await explicitSecondaryExec!.execute("quit");
        expect(ability0.terminateCalls).assertEqual(2);
        expect(ability1.terminateCalls).assertEqual(0);
        expect(mainExitCalls).assertEqual(1);
        wm.registerUIAbilityStage(0, mainStage, ability0Ctx, false, false);
        await explicitSecondaryExec!.execute("hide");
        expect(ability1.hideCalls).assertEqual(2);
        expect(ability0.hideCalls).assertEqual(1);
        await explicitSecondaryExec!.execute("copy");
        expect(secondaryEditTarget.copyCalls).assertEqual(1);
        expect(floatEditTarget.copyCalls).assertEqual(2);

        // 3. Secondary UIAbility window whose getUIContext() throws falls back to
        //    WindowManager.getAbilityContext(wid) so actions still target Ability 1.
        const throwingSecondaryStub = new StubMenuWindow(202, ability1Ctx);
        throwingSecondaryStub.throwOnUiContext = true;
        const throwingSecondaryWin = throwingSecondaryStub as object as window.Window;
        const nestedFloatStub = new StubManagedFloatWindow(205);
        nestedFloatStub.throwOnUiContext = true;
        const nestedFloatWin = nestedFloatStub as object as window.Window;
        const secondaryFloatStub = new StubManagedFloatWindow(
          204,
          undefined,
          (): window.Window => nestedFloatWin,
        );
        secondaryFloatStub.throwOnUiContext = true;
        const secondaryFloatWin = secondaryFloatStub as object as window.Window;
        const secondaryStage = new StubWindowStage(
          throwingSecondaryWin,
          (name: string): window.Window =>
            name === "secondary_nested_float_child" ? nestedFloatWin : secondaryFloatWin,
        ) as object as window.WindowStage;
        wm.registerUIAbilityStage(202, secondaryStage, ability1Ctx, false, false);
        try {
          wm.setUserInteractedWindow(202, throwingSecondaryWin);
          const stageFallbackExec = getPredefinedActionExecutor();
          expect(stageFallbackExec !== null).assertTrue();
          expect(stageFallbackExec !== mainExec).assertTrue();
          await stageFallbackExec!.execute("quit");
          // Explicit exit terminates every live stage (non-primary first, primary last).
          expect(ability1.terminateCalls).assertEqual(1);
          expect(ability0.terminateCalls).assertEqual(3);
          wm.registerUIAbilityStage(202, secondaryStage, ability1Ctx, false, false);

          // 3b. Float sub-window created under secondary Ability stage 202 (and a nested Float
          //     child under it) whose getUIContext() throws MUST still resolve Ability 1's
          //     ownerContext via WindowEntry.ownerContext and never terminate Ability 0!
          await wm.createSubWindow({
            name: "secondary_float_child",
            windowId: 204,
            parentWindowId: 202,
          });
          expect(wm.getAbilityContext(204)).assertEqual(ability1Ctx);
          wm.setUserInteractedWindow(204, secondaryFloatWin);
          const secondaryFloatExec = getPredefinedActionExecutor();
          expect(secondaryFloatExec !== null).assertTrue();
          expect(secondaryFloatExec !== mainExec).assertTrue();
          await secondaryFloatExec!.execute("quit");
          expect(ability1.terminateCalls).assertEqual(2);
          expect(ability0.terminateCalls).assertEqual(3);
          expect(mainExitCalls).assertEqual(1);
          wm.registerUIAbilityStage(202, secondaryStage, ability1Ctx, false, false);

          await wm.createSubWindow({
            name: "secondary_nested_float_child",
            windowId: 205,
            parentWindowId: 204,
          });
          expect(wm.getAbilityContext(205)).assertEqual(ability1Ctx);
          wm.setUserInteractedWindow(205, nestedFloatWin);
          const nestedFloatExec = getPredefinedActionExecutor(nestedFloatWin);
          expect(nestedFloatExec !== null).assertTrue();
          expect(nestedFloatExec !== mainExec).assertTrue();
          await nestedFloatExec!.execute("quit");
          expect(ability1.terminateCalls).assertEqual(3);
          expect(ability0.terminateCalls).assertEqual(3);
          expect(mainExitCalls).assertEqual(1);
          wm.registerUIAbilityStage(202, secondaryStage, ability1Ctx, false, false);

          // 3c. Tray-only mode (no mainExec registered): Float child of Ability B still
          //     resolves an Ability-B-scoped executor (terminating B, never A), and a
          //     same-Ability Float child of Ability A falls back to an Ability-A-scoped executor.
          unregisterMain();
          try {
            const trayOnlySecondaryFloatExec = getPredefinedActionExecutor(secondaryFloatWin);
            expect(trayOnlySecondaryFloatExec !== null).assertTrue();
            await trayOnlySecondaryFloatExec!.execute("quit");
            expect(ability1.terminateCalls).assertEqual(4);
            expect(ability0.terminateCalls).assertEqual(3);
            expect(mainExitCalls).assertEqual(1);

            const trayOnlyMainFloatExec = getPredefinedActionExecutor(floatChildWin);
            expect(trayOnlyMainFloatExec !== null).assertTrue();
            // hide still resolves the target window's own Ability (A), not the secondary one.
            await trayOnlyMainFloatExec!.execute("hide");
            expect(ability0.hideCalls).assertEqual(2);
            expect(ability1.hideCalls).assertEqual(2);
            expect(mainExitCalls).assertEqual(1);
          } finally {
            unregisterMain = registerWindowMenuExecutor(mainWin, mainExec);
          }
        } finally {
          wm.removeWindow(205, nestedFloatWin);
          wm.removeWindow(204, secondaryFloatWin);
          wm.unregisterUIAbilityStage(202, secondaryStage);
        }

        // 4. Secondary UIAbility window or unknown Float window with no resolvable context
        //    returns null rather than borrowing Ability 0's mainExec.
        const unknownFloatWin = new StubMenuWindow(299) as object as window.Window;
        wm.setUserInteractedWindow(299, unknownFloatWin);
        expect(getPredefinedActionExecutor()).assertEqual(null);
        expect(getPredefinedActionExecutor(unknownFloatWin)).assertEqual(null);

        const missingCtxWin = new StubMenuWindow(203) as object as window.Window;
        const missingCtxStage = new StubWindowStage(missingCtxWin) as object as window.WindowStage;
        const missingContexts: common.UIAbilityContext[] = [];
        wm.registerUIAbilityStage(203, missingCtxStage, missingContexts[0], false, false);
        try {
          wm.setUserInteractedWindow(203, missingCtxWin);
          expect(getPredefinedActionExecutor()).assertEqual(null);
        } finally {
          wm.unregisterUIAbilityStage(203, missingCtxStage);
        }
      } finally {
        unregisterFloatEdit();
        unregisterSecondaryEdit();
        unregisterMain();
        wm.resetUserInteractionTracking();
        wm.unregisterUIAbilityStage(0, mainStage);
        // execute("quit") drives terminateAllAbilityWindows, which latches the one-way
        // process-exit flag; reset it so later cases in this process are unaffected.
        BridgeHostRegistry.resetProcessExitingForTest();
      }
    });

    it("getPredefinedActionExecutorResolvesShadowedWid0StageContext", 0, async () => {
      const abilityB = new StubAbilityContext();
      const abilityA = new StubAbilityContext();
      const ctxB = abilityB as object as common.UIAbilityContext;
      const ctxA = abilityA as object as common.UIAbilityContext;
      const winBStub = new StubManagedFloatWindow(301, ctxB);
      winBStub.throwOnUiContext = true;
      const winB = winBStub as object as window.Window;
      const winA = new StubManagedFloatWindow(302, ctxA) as object as window.Window;
      const stageB = new StubWindowStage(winB) as object as window.WindowStage;
      const stageA = new StubWindowStage(winA) as object as window.WindowStage;

      WindowManager.init(ctxB);
      const wm = WindowManager.getInstance();
      wm.registerUIAbilityStage(0, stageB, ctxB, false, false);
      wm.registerUIAbilityStage(0, stageA, ctxA, false, false);
      try {
        wm.setUserInteractedWindow(0, winB);
        const execB = getPredefinedActionExecutor(winB);
        expect(execB !== null).assertTrue();
        await execB!.execute("hide");
        expect(abilityB.hideCalls).assertEqual(1);
        expect(abilityA.hideCalls).assertEqual(0);
      } finally {
        wm.resetUserInteractionTracking();
        wm.unregisterUIAbilityStage(0, stageA);
        wm.unregisterUIAbilityStage(0, stageB);
      }
    });

    it("acceleratorMatcherHandlesNumpadZoomAndExcludesAltSuper", 0, () => {
      const matcher = new AcceleratorMatcher();
      const ctrl = new Set<string>(["Ctrl"]);
      const ctrlAlt = new Set<string>(["Ctrl", "Alt"]);

      expect(
        matcher.matchesZoomShortcut(fakeKey(KeyType.Down, KeyCode.KEYCODE_NUMPAD_ADD, "", ctrl)),
      ).assertTrue();
      expect(
        matcher.matchesZoomShortcut(
          fakeKey(KeyType.Down, KeyCode.KEYCODE_NUMPAD_SUBTRACT, "", ctrl),
        ),
      ).assertTrue();
      expect(
        matcher.matchesZoomShortcut(fakeKey(KeyType.Down, KeyCode.KEYCODE_NUMPAD_EQUALS, "", ctrl)),
      ).assertTrue();
      expect(
        matcher.matchesZoomShortcut(fakeKey(KeyType.Down, KeyCode.KEYCODE_NUMPAD_0, "", ctrl)),
      ).assertTrue();

      // Alt and Super disqualify zoom chords.
      expect(
        matcher.matchesZoomShortcut(fakeKey(KeyType.Down, KeyCode.KEYCODE_EQUALS, "", ctrlAlt)),
      ).assertFalse();

      matcher.trackModifiers(fakeKey(KeyType.Down, CTRL_LEFT_KEYCODE));
      matcher.trackModifiers(fakeKey(KeyType.Down, SUPER_LEFT_KEYCODE));
      expect(
        matcher.matchesZoomShortcut(fakeKey(KeyType.Down, KeyCode.KEYCODE_EQUALS, "")),
      ).assertFalse();
      matcher.trackModifiers(fakeKey(KeyType.Up, SUPER_LEFT_KEYCODE));

      matcher.trackModifiers(fakeKey(KeyType.Down, ALT_LEFT_KEYCODE));
      expect(
        matcher.matchesZoomShortcut(fakeKey(KeyType.Down, KeyCode.KEYCODE_MINUS, "")),
      ).assertFalse();
      matcher.resetModifiers();
    });

    it("nativeIconResourceAndColorResolveKnownSymbols", 0, () => {
      expect(nativeIconResource("sys.symbol.ohos_star") !== null).assertTrue();
      expect(nativeIconResource("sys.symbol.plus") !== null).assertTrue();
      expect(nativeIconResource("sys.symbol.person_badge_nosign") !== null).assertTrue();
      expect(nativeIconResource("sys.symbol.unknown_nonexistent")).assertEqual(null);

      expect(nativeIconColor("sys.symbol.circle_lefthalf_inset_filled")).assertEqual("#FFCC00");
      expect(nativeIconColor("sys.symbol.xmark_circle")).assertEqual("#FF3B30");
    });

    it("coreMenuBarPortGuardsZoomBypassOnEditTargetIsZoomAllowed", 0, () => {
      const win = new StubMenuWindow(350) as object as window.Window;
      const menuKey = "zoom-policy-guard-test";
      const port = new CoreMenuBarPort(true, menuKey, win);
      const matcher = getAcceleratorMatcher(menuKey);
      const matchedIds: string[] = [];
      const ctrl = new Set<string>(["Ctrl"]);
      const ctrlEquals = fakeKey(KeyType.Down, KeyCode.KEYCODE_EQUALS, "=", ctrl);

      matcher.buildFromItems([
        {
          id: "zoom-in-item",
          type: "item",
          text: "Zoom In",
          accelerator: "Ctrl+=",
          enabled: true,
        },
      ]);
      setMenuClickHandler(menuKey, (item: MenuItemData): void => {
        matchedIds.push(item.id);
      });

      let unregisterEdit: () => void = (): void => {};
      try {
        // 1. Edit target explicitly allows zoom (isZoomAllowed() === true):
        //    Ctrl+= bypasses menu accelerator (returns false) so the editable surface zooms.
        unregisterEdit = registerWindowEditTarget(win, new StubZoomPolicyEditTarget(true));
        expect(port.onKeyPreIme(ctrlEquals, 0)).assertFalse();
        expect(matchedIds.length).assertEqual(0);
        unregisterEdit();

        // 2. Edit target explicitly blocks zoom (isZoomAllowed() === false):
        //    Ctrl+= is consumed (returns true) without firing the menu accelerator.
        unregisterEdit = registerWindowEditTarget(win, new StubZoomPolicyEditTarget(false));
        expect(port.onKeyPreIme(ctrlEquals, 0)).assertTrue();
        expect(matchedIds.length).assertEqual(0);
        unregisterEdit();

        // 3. Edit target omits isZoomAllowed (undefined):
        //    Zoom bypass does NOT trigger, so the menu item with accelerator Ctrl+= matches!
        unregisterEdit = registerWindowEditTarget(win, new StubEditTarget());
        expect(port.onKeyPreIme(ctrlEquals, 0)).assertTrue();
        expect(matchedIds.join(",")).assertEqual("zoom-in-item");
        unregisterEdit();
        unregisterEdit = (): void => {};
      } finally {
        unregisterEdit();
        unregisterMenuClickHandler(menuKey);
        unregisterAcceleratorMatcher(menuKey);
      }
    });
  });
}
