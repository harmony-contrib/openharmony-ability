import common from "@ohos.app.ability.common";
import { UIContext, window } from "@kit.ArkUI";
import { describe, expect, it } from "@ohos/hypium";
import {
  buildFileSuffixFilters,
  buildFileSuffixFiltersFromGroups,
  handleWebviewFileSelector,
} from "../main/ets/WebviewFileSelector";
import {
  handleWebviewAlert,
  handleWebviewBeforeUnload,
  handleWebviewConfirm,
  handleWebviewPrompt,
  webDialogTitle,
} from "../main/ets/WebviewJsDialogs";
import { WebviewPendingHandlers } from "../main/ets/WebviewPendingHandlers";

class FakeJsResult {
  confirmCount: number = 0;
  cancelCount: number = 0;
  promptConfirmValue: string | null = null;

  handleConfirm(): void {
    this.confirmCount += 1;
  }

  handleCancel(): void {
    this.cancelCount += 1;
  }

  handlePromptConfirm(result: string): void {
    this.promptConfirmValue = result;
  }
}

class FakeFileSelectorResult {
  calls: Array<Array<string>> = [];

  handleFileList(fileList: Array<string>): void {
    this.calls.push(fileList);
  }
}

interface FakeDialogEvent {
  url: string;
  message: string;
  value?: string;
  result: FakeJsResult;
}

class FakeFileSelectorParam {
  private readonly capture: boolean;

  constructor(capture: boolean = false) {
    this.capture = capture;
  }

  isCapture(): boolean {
    return this.capture;
  }

  getMode(): FileSelectorMode {
    return FileSelectorMode.FileOpenMode;
  }
}

class FakeEmptyUiContext {
  getHostContext(): object | undefined {
    return undefined;
  }
}

class FakeHostWindow {
  private readonly ctx: FakeEmptyUiContext = new FakeEmptyUiContext();

  getUIContext(): UIContext {
    return this.ctx as object as UIContext;
  }
}

interface FakeFileSelectorEvent {
  fileSelector: FakeFileSelectorParam;
  result: FakeFileSelectorResult;
}

export default function webviewUiHelpersTest() {
  describe("webviewUiHelpers", () => {
    it("webDialogTitleExtractsOriginAndRejectsNonAuthoritySchemes", 0, () => {
      expect(webDialogTitle("https://example.com/path?a=1#frag")).assertEqual(
        "https://example.com",
      );
      expect(webDialogTitle("http://localhost:8080/index.html")).assertEqual(
        "http://localhost:8080",
      );
      expect(webDialogTitle("demoweb://index/sub")).assertEqual("demoweb://index");
      expect(webDialogTitle("demoweb://index")).assertEqual("demoweb://index");
      expect(webDialogTitle("app://local_host/page")).assertEqual("app://local_host");
      expect(webDialogTitle("blob:https://app.example.com/550e8400-e29b-41d4")).assertEqual(
        "https://app.example.com",
      );
      expect(webDialogTitle("blob:https://user@example.com/id")).assertEqual("https://example.com");
      expect(webDialogTitle("blob:null/550e8400-e29b-41d4")).assertEqual("WebView");
      expect(webDialogTitle("blob:blob://fake/id")).assertEqual("WebView");
      expect(webDialogTitle("data:text/html,<script>alert(1)</script>")).assertEqual("WebView");
      expect(webDialogTitle("data:text/html,https://spoof.example.com")).assertEqual("WebView");
      expect(webDialogTitle("data://fake,payload")).assertEqual("WebView");
      expect(webDialogTitle("DATA://fake,payload")).assertEqual("WebView");
      expect(webDialogTitle("about:blank")).assertEqual("WebView");
      expect(webDialogTitle("about://blank")).assertEqual("WebView");
      expect(webDialogTitle("javascript:alert(1)")).assertEqual("WebView");
      expect(webDialogTitle("javascript://alert(1)")).assertEqual("WebView");
      expect(webDialogTitle("mailto://user@example.com")).assertEqual("WebView");
      expect(webDialogTitle("tel://12345")).assertEqual("WebView");
      expect(webDialogTitle("urn://isbn:0451450523")).assertEqual("WebView");
      expect(webDialogTitle("view-source://https://example.com")).assertEqual("WebView");
      expect(webDialogTitle("file:///data/storage/el2/base/files/index.html")).assertEqual(
        "WebView",
      );
      expect(webDialogTitle("")).assertEqual("WebView");
      expect(webDialogTitle("   ")).assertEqual("WebView");
    });

    it("webDialogTitleStripsCredentialsAndValidatesHostPort", 0, () => {
      expect(webDialogTitle("https://user:secret@example.org/")).assertEqual("https://example.org");
      expect(webDialogTitle("https://trusted.example@evil.example/")).assertEqual(
        "https://evil.example",
      );
      expect(webDialogTitle("https://a@b@evil.example:8443/path")).assertEqual(
        "https://evil.example:8443",
      );
      expect(webDialogTitle("http://[::1]:8080/path")).assertEqual("http://[::1]:8080");
      expect(webDialogTitle("http://[::1]/")).assertEqual("http://[::1]");
      expect(webDialogTitle("http://[2001:db8::1]:8443/")).assertEqual("http://[2001:db8::1]:8443");
      expect(webDialogTitle("http://[::ffff:192.0.2.1]/")).assertEqual("http://[::ffff:192.0.2.1]");
      expect(webDialogTitle("https://user:pwd@[1:2]:443/path")).assertEqual("WebView");
      expect(webDialogTitle("http://[:::1]/")).assertEqual("WebView");
      expect(webDialogTitle("http://[2001:db8::1::2]/")).assertEqual("WebView");
      expect(webDialogTitle("https://bad host:999999/")).assertEqual("WebView");
      expect(webDialogTitle("https://example.com:0/")).assertEqual("WebView");
      expect(webDialogTitle("https://example.com:65536/")).assertEqual("WebView");
      expect(webDialogTitle("https://example.com:abc/")).assertEqual("WebView");
      expect(webDialogTitle("https://example.com:/")).assertEqual("WebView");
      expect(webDialogTitle("https://:8080/")).assertEqual("WebView");
      expect(webDialogTitle("https://user@/")).assertEqual("WebView");
      expect(webDialogTitle("https://.example.com/")).assertEqual("WebView");
      expect(webDialogTitle("https://example.com./")).assertEqual("WebView");
      expect(webDialogTitle("https://a..b/")).assertEqual("WebView");
      expect(webDialogTitle("http://[::1]:0/")).assertEqual("WebView");
      expect(webDialogTitle("http://[::1]:70000/")).assertEqual("WebView");
      expect(webDialogTitle("http://[]/")).assertEqual("WebView");
    });

    it("buildFileSuffixFiltersNormalizesExtensionsAndHandlesWildcards", 0, () => {
      expect(buildFileSuffixFilters(undefined, false)).assertUndefined();
      expect(buildFileSuffixFilters([], false)).assertUndefined();
      expect(buildFileSuffixFilters(["*"], false)).assertUndefined();
      expect(buildFileSuffixFilters(["*/*"], false)).assertUndefined();
      expect(buildFileSuffixFilters([".png", ".*"], false)).assertUndefined();
      expect(buildFileSuffixFilters(["application/x-custom-only"], false)).assertUndefined();

      const excluded = buildFileSuffixFilters(
        [".PNG", " .jpg ", ".png", ".jpeg", ".", ".a,b", ".a|b"],
        true,
      );
      expect(excluded !== undefined).assertTrue();
      expect(excluded!.length).assertEqual(1);
      expect(excluded![0]).assertEqual(".png,.jpg,.jpeg");

      // Unexpanded MIME token mixed with extensions when excludeAcceptAll=true yields undefined so
      // handleWebviewFileSelector defers instead of locking out files matching the unexpanded MIME.
      expect(buildFileSuffixFilters(["application/pdf", ".txt"], true)).assertUndefined();
    });

    it("buildFileSuffixFiltersSupportsApi23AcceptableFileTypeGroups", 0, () => {
      const groups: Array<Array<AcceptableFileType>> = [
        [
          { mimeType: "image/png", acceptableType: [".PNG", " .png "] },
          { mimeType: "image/jpeg", acceptableType: [".jpg", ".jpeg", "image/jpeg"] },
        ],
        [{ mimeType: "application/pdf", acceptableType: [".pdf"] }],
        [{ mimeType: "text/plain", acceptableType: [".txt"] }],
      ];
      const descriptions: Array<string> = ["Images|Photos", " || ", "Plain Text"];

      const excluded = buildFileSuffixFilters(undefined, true, groups, descriptions);
      expect(excluded !== undefined).assertTrue();
      expect(excluded!.length).assertEqual(3);
      expect(excluded![0]).assertEqual("ImagesPhotos|.png,.jpg,.jpeg");
      expect(excluded![1]).assertEqual(".pdf");
      expect(excluded![2]).assertEqual("Plain Text|.txt");

      const included = buildFileSuffixFilters(undefined, false, groups, descriptions);
      expect(included !== undefined).assertTrue();
      expect(included!.length).assertEqual(4);
      expect(included![0]).assertEqual("ImagesPhotos|.png,.jpg,.jpeg");
      expect(included![1]).assertEqual(".pdf");
      expect(included![2]).assertEqual("Plain Text|.txt");
      expect(included![3]).assertEqual(".*");

      // Falls back to flat acceptTypes when any group contains a wildcard or unmapped MIME-only entry.
      const fallbackWildcard = buildFileSuffixFilters(
        [".md"],
        true,
        [[{ mimeType: "application/octet-stream", acceptableType: ["*/*"] }]],
        ["All"],
      );
      expect(fallbackWildcard !== undefined).assertTrue();
      expect(fallbackWildcard!.length).assertEqual(1);
      expect(fallbackWildcard![0]).assertEqual(".md");

      const fallbackMimeOnlyGroup = buildFileSuffixFilters(
        [".png", ".txt"],
        true,
        [
          [{ mimeType: "image/png", acceptableType: [] }],
          [{ mimeType: "text/plain", acceptableType: [".txt"] }],
        ],
        ["PNG", "Text"],
      );
      expect(fallbackMimeOnlyGroup !== undefined).assertTrue();
      expect(fallbackMimeOnlyGroup!.length).assertEqual(1);
      expect(fallbackMimeOnlyGroup![0]).assertEqual(".png,.txt");

      // Preserves all 100 slots when excludeAcceptAll=true and merges overflow without losing extensions.
      const manyGroups: Array<Array<AcceptableFileType>> = [];
      for (let i = 0; i < 105; i++) {
        manyGroups.push([{ mimeType: "text/plain", acceptableType: [`.ext${i}`] }]);
      }
      const cappedExcluded = buildFileSuffixFiltersFromGroups(manyGroups, undefined, true);
      expect(cappedExcluded !== undefined).assertTrue();
      expect(cappedExcluded!.length).assertEqual(100);
      expect(cappedExcluded![99]).assertEqual(".ext99,.ext100,.ext101,.ext102,.ext103,.ext104");

      const cappedIncluded = buildFileSuffixFiltersFromGroups(manyGroups, undefined, false);
      expect(cappedIncluded !== undefined).assertTrue();
      expect(cappedIncluded!.length).assertEqual(100);
      expect(cappedIncluded![98]).assertEqual(
        ".ext98,.ext99,.ext100,.ext101,.ext102,.ext103,.ext104",
      );
      expect(cappedIncluded![99]).assertEqual(".*");
    });

    it("pendingHandlersTracksAndCancelsJsDialogsAndFileSelectorsOnNavigationOrDispose", 0, () => {
      const pending = new WebviewPendingHandlers();
      expect(pending.isClosed()).assertFalse();

      let dialogCancelled = 0;
      let untrackedDialogCancelled = 0;
      let selectorCancelled = 0;
      let untrackedSelectorCancelled = 0;
      let reentrantSelectorCancelled = 0;

      pending.trackJsDialog((): void => {
        dialogCancelled += 1;
        // Re-entrant registration during navigation clear must survive for the new page.
        pending.trackFileSelector((): void => {
          reentrantSelectorCancelled += 1;
        });
      });
      const untrackDialog = pending.trackJsDialog((): void => {
        untrackedDialogCancelled += 1;
      });
      untrackDialog();

      pending.trackFileSelector((): void => {
        selectorCancelled += 1;
      });
      const untrackSelector = pending.trackFileSelector((): void => {
        untrackedSelectorCancelled += 1;
      });
      untrackSelector();

      pending.clearNavigationPending();
      expect(pending.isClosed()).assertFalse();
      expect(dialogCancelled).assertEqual(1);
      expect(untrackedDialogCancelled).assertEqual(0);
      expect(selectorCancelled).assertEqual(1);
      expect(untrackedSelectorCancelled).assertEqual(0);
      expect(reentrantSelectorCancelled).assertEqual(0);

      // Re-clearing on teardown transitions to terminal closed state and cancels the surviving re-entrant selector.
      pending.clearAll();
      expect(pending.isClosed()).assertTrue();
      expect(dialogCancelled).assertEqual(1);
      expect(selectorCancelled).assertEqual(1);
      expect(reentrantSelectorCancelled).assertEqual(1);

      let disposeDialogCancelled = 0;
      let disposeSelectorCancelled = 0;
      pending.trackJsDialog((): void => {
        disposeDialogCancelled += 1;
      });
      pending.trackFileSelector((): void => {
        disposeSelectorCancelled += 1;
      });
      pending.clearAll();
      expect(pending.isClosed()).assertTrue();
      expect(disposeDialogCancelled).assertEqual(1);
      expect(disposeSelectorCancelled).assertEqual(1);
    });

    it("closedPendingHandlersImmediatelySettlesDialogsAndFileSelector", 0, () => {
      const pending = new WebviewPendingHandlers();
      pending.clearAll();
      expect(pending.isClosed()).assertTrue();

      const unusedUiContext = new FakeFileSelectorParam() as object as UIContext;
      const unusedAbilityContext = new FakeFileSelectorParam() as object as common.UIAbilityContext;
      const unusedGetHostWindow = (): window.Window => {
        throw new Error("should not be called when closed");
      };

      const alertResult = new FakeJsResult();
      const alertEvent: FakeDialogEvent = {
        url: "https://example.com",
        message: "hi",
        result: alertResult,
      };
      expect(
        handleWebviewAlert(unusedUiContext, pending, alertEvent as object as OnAlertEvent),
      ).assertTrue();
      expect(alertResult.confirmCount).assertEqual(1);
      expect(alertResult.cancelCount).assertEqual(0);

      const confirmResult = new FakeJsResult();
      const confirmEvent: FakeDialogEvent = {
        url: "https://example.com",
        message: "ok?",
        result: confirmResult,
      };
      expect(
        handleWebviewConfirm(unusedUiContext, pending, confirmEvent as object as OnConfirmEvent),
      ).assertTrue();
      expect(confirmResult.confirmCount).assertEqual(0);
      expect(confirmResult.cancelCount).assertEqual(1);

      const unloadResult = new FakeJsResult();
      const unloadEvent: FakeDialogEvent = {
        url: "https://example.com",
        message: "leave?",
        result: unloadResult,
      };
      expect(
        handleWebviewBeforeUnload(
          unusedUiContext,
          pending,
          unloadEvent as object as OnBeforeUnloadEvent,
        ),
      ).assertTrue();
      expect(unloadResult.confirmCount).assertEqual(0);
      expect(unloadResult.cancelCount).assertEqual(1);

      const promptResult = new FakeJsResult();
      const promptEvent: FakeDialogEvent = {
        url: "https://example.com",
        message: "name?",
        value: "default",
        result: promptResult,
      };
      expect(
        handleWebviewPrompt(unusedUiContext, pending, promptEvent as object as OnPromptEvent),
      ).assertTrue();
      expect(promptResult.cancelCount).assertEqual(1);
      expect(promptResult.promptConfirmValue === null).assertTrue();

      const fileResult = new FakeFileSelectorResult();
      const fileEvent: FakeFileSelectorEvent = {
        fileSelector: new FakeFileSelectorParam(),
        result: fileResult,
      };
      expect(
        handleWebviewFileSelector(
          unusedUiContext,
          unusedAbilityContext,
          unusedGetHostWindow,
          0,
          pending,
          fileEvent as object as OnShowFileSelectorEvent,
        ),
      ).assertTrue();
      expect(fileResult.calls.length).assertEqual(1);
      expect(fileResult.calls[0].length).assertEqual(0);
    });

    it("secondaryWindowFileSelectorCancelsWhenHostWindowOrContextIsRetiring", 0, () => {
      const pending = new WebviewPendingHandlers();
      const emptyUiCtx = new FakeEmptyUiContext() as object as UIContext;
      const fallbackAbilityContext =
        new FakeFileSelectorParam() as object as common.UIAbilityContext;

      // Case 1: windowId > 0 and getHostWindow() throws (secondary window already gone).
      const missingWinResult = new FakeFileSelectorResult();
      const missingWinEvent: FakeFileSelectorEvent = {
        fileSelector: new FakeFileSelectorParam(),
        result: missingWinResult,
      };
      expect(
        handleWebviewFileSelector(
          emptyUiCtx,
          fallbackAbilityContext,
          (): window.Window => {
            throw new Error("window destroyed");
          },
          2,
          pending,
          missingWinEvent as object as OnShowFileSelectorEvent,
        ),
      ).assertTrue();
      expect(missingWinResult.calls.length).assertEqual(1);
      expect(missingWinResult.calls[0].length).assertEqual(0);

      // Case 2: windowId > 0 and hostWindow exists but hostContext is undefined.
      const missingCtxResult = new FakeFileSelectorResult();
      const missingCtxEvent: FakeFileSelectorEvent = {
        fileSelector: new FakeFileSelectorParam(),
        result: missingCtxResult,
      };
      const hostWin = new FakeHostWindow() as object as window.Window;
      expect(
        handleWebviewFileSelector(
          emptyUiCtx,
          fallbackAbilityContext,
          (): window.Window => hostWin,
          2,
          pending,
          missingCtxEvent as object as OnShowFileSelectorEvent,
        ),
      ).assertTrue();
      expect(missingCtxResult.calls.length).assertEqual(1);
      expect(missingCtxResult.calls[0].length).assertEqual(0);

      // Case 3: detached main window (windowId = 0) with capture=true still cancels instead of
      // delegating to ArkWeb on a detached window.
      const detachedCaptureResult = new FakeFileSelectorResult();
      const detachedCaptureEvent: FakeFileSelectorEvent = {
        fileSelector: new FakeFileSelectorParam(true),
        result: detachedCaptureResult,
      };
      expect(
        handleWebviewFileSelector(
          emptyUiCtx,
          fallbackAbilityContext,
          (): window.Window => {
            throw new Error("component detached");
          },
          0,
          pending,
          detachedCaptureEvent as object as OnShowFileSelectorEvent,
        ),
      ).assertTrue();
      expect(detachedCaptureResult.calls.length).assertEqual(1);
      expect(detachedCaptureResult.calls[0].length).assertEqual(0);
    });
  });
}
