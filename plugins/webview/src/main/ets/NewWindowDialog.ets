import common from "@ohos.app.ability.common";
import web_webview from "@ohos.web.webview";
import { hilog } from "@kit.PerformanceAnalysisKit";
import { ComponentContent, PromptAction, UIContext, window } from "@kit.ArkUI";
import { BusinessError } from "@kit.BasicServicesKit";
import { DOMAIN } from "@ohos-rs/ability";
import { handleWebviewFileSelector } from "./WebviewFileSelector";
import {
  handleWebviewAlert,
  handleWebviewBeforeUnload,
  handleWebviewConfirm,
  handleWebviewPrompt,
} from "./WebviewJsDialogs";
import { WebviewPendingHandlers } from "./WebviewPendingHandlers";

const DISPOSE_FALLBACK_DELAY_MS = 500;

interface NewWindowDialogParams {
  uiContext: UIContext;
  fallbackAbilityContext: common.UIAbilityContext;
  getHostWindow: () => window.Window;
  windowId: number;
  pending: WebviewPendingHandlers;
  controller: web_webview.WebviewController;
  url: string;
  onClose: () => void;
}

@Component
struct NewWindowCloseButton {
  onActivate: () => void = () => {};
  @State private hovered: boolean = false;
  @State private pressed: boolean = false;

  private buttonBackgroundColor(): ResourceColor {
    if (this.pressed) {
      return $r("sys.color.alert");
    }
    if (this.hovered) {
      return $r("sys.color.warning");
    }
    return Color.Transparent;
  }

  private iconColor(): Resource {
    if (this.hovered || this.pressed) {
      return $r("sys.color.icon_on_primary");
    }
    return $r("sys.color.icon_primary");
  }

  build() {
    Button({ type: ButtonType.Normal, stateEffect: false }) {
      SymbolGlyph($r("sys.symbol.xmark"))
        .fontSize(16)
        .fontColor([this.iconColor()])
    }
    .width(28)
    .height(28)
    .margin({ left: 8 })
    .padding(0)
    .borderRadius($r("sys.float.corner_radius_level2"))
    .backgroundColor(this.buttonBackgroundColor())
    .hoverEffect(HoverEffect.None)
    .accessibilityText("Close")
    .onHover((hovered: boolean) => {
      this.hovered = hovered;
      if (!hovered) {
        this.pressed = false;
      }
    })
    .onTouch((event: TouchEvent) => {
      if (event.type === TouchType.Down) {
        this.pressed = true;
      } else if (event.type === TouchType.Up || event.type === TouchType.Cancel) {
        this.pressed = false;
      }
    })
    .onClick(() => this.onActivate());
  }
}

/**
 * Builder function for the new window dialog content.
 * Embeds an independent Web component with multiWindowAccess disabled to prevent infinite nesting.
 */
@Builder
export function newWindowDialogBuilder(params: NewWindowDialogParams) {
  Column() {
    Row() {
      Text(params.url)
        .fontSize($r("sys.float.Body_S"))
        .fontColor($r("sys.color.font_secondary"))
        .maxLines(1)
        .textOverflow({ overflow: TextOverflow.Ellipsis })
        .layoutWeight(1)
      NewWindowCloseButton({
        onActivate: () => {
          hilog.info(DOMAIN, "NewWindowDialog", "Close button clicked");
          params.onClose();
        },
      })
    }
    .width("100%")
    .constraintSize({ minHeight: 40 })
    .padding({ left: 16, right: 8, top: 6, bottom: 6 })
    .alignItems(VerticalAlign.Center)
    .backgroundColor($r("sys.color.comp_background_secondary"))
    .border({ width: { bottom: "1px" }, color: $r("sys.color.comp_divider") })
    Web({ src: params.url, controller: params.controller })
      .width("100%")
      .layoutWeight(1)
      .javaScriptAccess(true)
      .domStorageAccess(true)
      .multiWindowAccess(false)
      .onPageBegin(() => {
        params.pending.clearNavigationPending();
      })
      .onAlert((event: OnAlertEvent): boolean =>
        handleWebviewAlert(params.uiContext, params.pending, event),
      )
      .onConfirm((event: OnConfirmEvent): boolean =>
        handleWebviewConfirm(params.uiContext, params.pending, event),
      )
      .onBeforeUnload((event: OnBeforeUnloadEvent): boolean =>
        handleWebviewBeforeUnload(params.uiContext, params.pending, event),
      )
      .onPrompt((event: OnPromptEvent): boolean =>
        handleWebviewPrompt(params.uiContext, params.pending, event),
      )
      .onShowFileSelector((event: OnShowFileSelectorEvent): boolean =>
        handleWebviewFileSelector(
          params.uiContext,
          params.fallbackAbilityContext,
          params.getHostWindow,
          params.windowId,
          params.pending,
          event,
        ),
      )
      .onWindowExit(() => {
        hilog.info(DOMAIN, "NewWindowDialog", "onWindowExit fired, closing dialog");
        params.onClose();
      })
  }
  .width("90%")
  .height("80%")
  .constraintSize({ minWidth: 360, maxWidth: 960, minHeight: 280, maxHeight: 720 })
  .backgroundColor($r("sys.color.comp_background_primary"))
  .borderRadius($r("sys.float.corner_radius_level8"))
  .border({ width: "1px", color: $r("sys.color.comp_divider") })
  .shadow(ShadowStyle.OUTER_FLOATING_MD)
  .clip(true);
}

/**
 * Per-`WebviewSurface` host for in-page popup dialogs opened from `onWindowNew`.
 *
 * Scoped to one `WebviewSurface` instance so separate modules/Abilities do not collide,
 * and auto-closed when `dispose()` runs on surface teardown.
 */
export class NewWindowDialogHost {
  private currentPrompt: PromptAction | null = null;
  private currentNode: ComponentContent<NewWindowDialogParams> | null = null;
  private currentPending: WebviewPendingHandlers | null = null;
  private currentOpened = false;
  private readonly disposedNodes: WeakSet<ComponentContent<NewWindowDialogParams>> = new WeakSet();
  private readonly disposeTimers: WeakMap<ComponentContent<NewWindowDialogParams>, number> =
    new WeakMap();
  private disposed = false;

  private cancelFallbackDispose(node: ComponentContent<NewWindowDialogParams>): void {
    const timer = this.disposeTimers.get(node);
    if (timer !== undefined) {
      this.disposeTimers.delete(node);
      clearTimeout(timer);
    }
  }

  private scheduleFallbackDispose(
    node: ComponentContent<NewWindowDialogParams>,
    pending: WebviewPendingHandlers,
  ): void {
    if (this.disposedNodes.has(node) || this.disposeTimers.has(node)) {
      return;
    }
    const timer = setTimeout((): void => {
      this.disposeTimers.delete(node);
      this.disposeDialogNode(node, pending);
    }, DISPOSE_FALLBACK_DELAY_MS);
    this.disposeTimers.set(node, timer);
  }

  private disposeDialogNode(
    node: ComponentContent<NewWindowDialogParams>,
    pending?: WebviewPendingHandlers,
  ): void {
    this.cancelFallbackDispose(node);
    if (this.currentNode === node) {
      this.currentNode = null;
      this.currentPrompt = null;
      this.currentPending = null;
      this.currentOpened = false;
    }
    pending?.clearAll();
    if (this.disposedNodes.has(node)) {
      return;
    }
    this.disposedNodes.add(node);
    try {
      node.dispose();
    } catch {}
  }

  close(): void {
    const prompt = this.currentPrompt;
    const node = this.currentNode;
    const pending = this.currentPending;
    const wasOpened = this.currentOpened;
    this.currentPrompt = null;
    this.currentNode = null;
    this.currentPending = null;
    this.currentOpened = false;
    pending?.clearAll();
    if (prompt && node) {
      if (wasOpened) {
        try {
          prompt.closeCustomDialog(node).catch((e: BusinessError) => {
            hilog.warn(
              DOMAIN,
              "NewWindowDialog",
              "closeCustomDialog failed: %{public}s",
              String(e),
            );
            this.disposeDialogNode(node, pending ?? undefined);
          });
        } catch (e) {
          hilog.warn(DOMAIN, "NewWindowDialog", "closeCustomDialog threw: %{public}s", String(e));
          this.disposeDialogNode(node, pending ?? undefined);
        }
      }
    } else if (node) {
      this.disposeDialogNode(node, pending ?? undefined);
    }
  }

  open(
    uiContext: UIContext,
    fallbackAbilityContext: common.UIAbilityContext,
    getHostWindow: () => window.Window,
    windowId: number,
    controller: web_webview.WebviewController,
    url: string,
  ): void {
    if (this.disposed) {
      return;
    }
    this.close();
    const pending = new WebviewPendingHandlers();
    const params: NewWindowDialogParams = {
      uiContext,
      fallbackAbilityContext,
      getHostWindow,
      windowId,
      pending,
      controller,
      url,
      onClose: (): void => {
        if (this.currentPending === pending) {
          this.close();
        }
      },
    };
    const contentNode = new ComponentContent(
      uiContext,
      wrapBuilder(newWindowDialogBuilder),
      params,
    );
    let disappearing = false;
    try {
      const prompt = uiContext.getPromptAction();
      this.currentPrompt = prompt;
      this.currentNode = contentNode;
      this.currentPending = pending;
      this.currentOpened = false;

      prompt
        .openCustomDialog(contentNode, {
          isModal: true,
          maskColor: $r("sys.color.mask_secondary"),
          autoCancel: true,
          alignment: DialogAlignment.Center,
          onWillDisappear: () => {
            disappearing = true;
            if (this.currentNode === contentNode) {
              this.currentNode = null;
              this.currentPrompt = null;
              this.currentPending = null;
              this.currentOpened = false;
            }
            pending.clearAll();
            this.scheduleFallbackDispose(contentNode, pending);
          },
          onDidDisappear: () => {
            disappearing = true;
            this.disposeDialogNode(contentNode, pending);
          },
        })
        .then(() => {
          if (disappearing || this.disposedNodes.has(contentNode)) {
            return;
          }
          if (this.currentNode !== contentNode || this.disposed) {
            try {
              prompt.closeCustomDialog(contentNode).catch((e: BusinessError) => {
                hilog.warn(
                  DOMAIN,
                  "NewWindowDialog",
                  "closeCustomDialog failed: %{public}s",
                  String(e),
                );
                this.disposeDialogNode(contentNode, pending);
              });
            } catch (e) {
              hilog.warn(
                DOMAIN,
                "NewWindowDialog",
                "closeCustomDialog threw: %{public}s",
                String(e),
              );
              this.disposeDialogNode(contentNode, pending);
            }
            return;
          }
          this.currentOpened = true;
          hilog.info(DOMAIN, "NewWindowDialog", "Dialog opened successfully");
        })
        .catch((err: BusinessError) => {
          this.disposeDialogNode(contentNode, pending);
          hilog.error(DOMAIN, "NewWindowDialog", "Failed to open dialog: %{public}s", String(err));
        });
    } catch (e) {
      this.disposeDialogNode(contentNode, pending);
      hilog.error(DOMAIN, "NewWindowDialog", "Exception opening dialog: %{public}s", String(e));
    }
  }

  dispose(): void {
    this.disposed = true;
    this.close();
  }
}
