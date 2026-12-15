import web_webview from "@ohos.web.webview";
import { hilog } from "@kit.PerformanceAnalysisKit";
import { ComponentContent, PromptAction } from "@kit.ArkUI";
import { BusinessError } from "@kit.BasicServicesKit";
import { DOMAIN } from "@ohos-rs/ability";

interface NewWindowDialogParams {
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
  private disposed = false;

  private disposeDialogNode(node: ComponentContent<NewWindowDialogParams>): void {
    if (this.currentNode === node) {
      this.currentNode = null;
      this.currentPrompt = null;
    }
    try {
      node.dispose();
    } catch {}
  }

  close(): void {
    const prompt = this.currentPrompt;
    const node = this.currentNode;
    this.currentPrompt = null;
    this.currentNode = null;
    if (prompt && node) {
      prompt
        .closeCustomDialog(node)
        .then(() => {
          try {
            node.dispose();
          } catch {}
        })
        .catch((e: BusinessError) => {
          hilog.warn(DOMAIN, "NewWindowDialog", "closeCustomDialog failed: %{public}s", String(e));
          try {
            node.dispose();
          } catch {}
        });
    } else if (node) {
      try {
        node.dispose();
      } catch {}
    }
  }

  open(uiContext: UIContext, controller: web_webview.WebviewController, url: string): void {
    if (this.disposed) {
      return;
    }
    this.close();
    const params: NewWindowDialogParams = {
      controller,
      url,
      onClose: (): void => this.close(),
    };
    const contentNode = new ComponentContent(
      uiContext,
      wrapBuilder(newWindowDialogBuilder),
      params,
    );
    try {
      const prompt = uiContext.getPromptAction();
      this.currentPrompt = prompt;
      this.currentNode = contentNode;

      prompt
        .openCustomDialog(contentNode, {
          isModal: true,
          maskColor: $r("sys.color.mask_secondary"),
          autoCancel: true,
          alignment: DialogAlignment.Center,
          onDidDisappear: () => {
            this.disposeDialogNode(contentNode);
          },
        })
        .then(() => {
          hilog.info(DOMAIN, "NewWindowDialog", "Dialog opened successfully");
        })
        .catch((err: BusinessError) => {
          this.disposeDialogNode(contentNode);
          hilog.error(DOMAIN, "NewWindowDialog", "Failed to open dialog: %{public}s", String(err));
        });
    } catch (e) {
      this.disposeDialogNode(contentNode);
      hilog.error(DOMAIN, "NewWindowDialog", "Exception opening dialog: %{public}s", String(e));
    }
  }

  dispose(): void {
    this.disposed = true;
    this.close();
  }
}
