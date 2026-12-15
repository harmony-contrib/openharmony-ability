import { ComponentContent, PromptAction, UIContext } from "@kit.ArkUI";
import { hilog } from "@kit.PerformanceAnalysisKit";
import { DOMAIN } from "@ohos-rs/ability";
import { WebviewPendingHandlers } from "./WebviewPendingHandlers";

const TAG = "WebviewJsDialogs";
const SCHEME_PATTERN = /^[A-Za-z][A-Za-z0-9+.-]*$/;
const HOST_PATTERN = /^[A-Za-z0-9._-]+$/;
const HEX_GROUP_PATTERN = /^[0-9A-Fa-f]{1,4}$/;
const DIGITS_PATTERN = /^[0-9]+$/;

function isValidIpv4Tail(part: string): boolean {
  const octets = part.split(".");
  if (octets.length !== 4) {
    return false;
  }
  for (const octet of octets) {
    if (octet.length === 0 || octet.length > 3 || !DIGITS_PATTERN.test(octet)) {
      return false;
    }
    if (octet.length > 1 && octet.startsWith("0")) {
      return false;
    }
    const n = Number(octet);
    if (n < 0 || n > 255) {
      return false;
    }
  }
  return true;
}

function isValidIpv6(addr: string): boolean {
  if (addr.length < 2 || addr.includes(":::")) {
    return false;
  }
  const doubleColonIdx = addr.indexOf("::");
  if (doubleColonIdx >= 0 && addr.indexOf("::", doubleColonIdx + 2) >= 0) {
    return false;
  }
  if (
    (addr.startsWith(":") && !addr.startsWith("::")) ||
    (addr.endsWith(":") && !addr.endsWith("::"))
  ) {
    return false;
  }
  const halves = doubleColonIdx >= 0 ? addr.split("::") : [addr];
  const left = halves[0].length > 0 ? halves[0].split(":") : [];
  const right = halves.length > 1 && halves[1].length > 0 ? halves[1].split(":") : [];
  const all = left.concat(right);
  let groupCount = 0;
  for (let i = 0; i < all.length; i++) {
    const seg = all[i];
    const isLast = i === all.length - 1 && (halves.length === 1 || right.length > 0);
    if (isLast && seg.includes(".")) {
      if (!isValidIpv4Tail(seg)) {
        return false;
      }
      groupCount += 2;
    } else {
      if (!HEX_GROUP_PATTERN.test(seg)) {
        return false;
      }
      groupCount += 1;
    }
  }
  return doubleColonIdx >= 0 ? groupCount < 8 : groupCount === 8;
}
const DISPOSE_FALLBACK_DELAY_MS = 500;
const OPAQUE_SCHEMES: Set<string> = new Set([
  "data",
  "about",
  "javascript",
  "mailto",
  "tel",
  "urn",
  "view-source",
  "blob",
]);

function isValidPort(portStr: string): boolean {
  if (!DIGITS_PATTERN.test(portStr)) {
    return false;
  }
  const port = Number(portStr);
  return Number.isInteger(port) && port >= 1 && port <= 65535;
}

function isValidHostPort(hostPort: string): boolean {
  if (hostPort.length === 0) {
    return false;
  }
  if (hostPort.startsWith("[")) {
    const closeIdx = hostPort.indexOf("]");
    if (closeIdx <= 1) {
      return false;
    }
    const ipv6 = hostPort.slice(1, closeIdx);
    if (!isValidIpv6(ipv6)) {
      return false;
    }
    const rest = hostPort.slice(closeIdx + 1);
    if (rest.length === 0) {
      return true;
    }
    return rest.startsWith(":") && isValidPort(rest.slice(1));
  }

  const colonIdx = hostPort.indexOf(":");
  let host = hostPort;
  if (colonIdx >= 0) {
    if (hostPort.indexOf(":", colonIdx + 1) >= 0) {
      return false;
    }
    host = hostPort.slice(0, colonIdx);
    if (!isValidPort(hostPort.slice(colonIdx + 1))) {
      return false;
    }
  }
  if (host.length === 0 || !HOST_PATTERN.test(host)) {
    return false;
  }
  if (host.startsWith(".") || host.endsWith(".") || host.includes("..")) {
    return false;
  }
  return true;
}

/**
 * Extracts a concise `scheme://host[:port]` dialog title for a WebView page URL.
 * Unwraps a single leading `blob:`, rejects opaque schemes (`data:`, `about:`,
 * `javascript:`, `mailto:`, `tel:`, `urn:`, `view-source:`), strips `userinfo@`
 * credentials, and validates host/port so raw payloads or spoofed authorities
 * never appear in dialog titles.
 */
export function webDialogTitle(url: string): string {
  let raw = (url ?? "").trim();
  if (raw.toLowerCase().startsWith("blob:")) {
    raw = raw.slice("blob:".length).trim();
  }
  const sep = raw.indexOf("://");
  if (sep <= 0) {
    return "WebView";
  }
  const scheme = raw.slice(0, sep);
  const lowerScheme = scheme.toLowerCase();
  if (!SCHEME_PATTERN.test(scheme) || OPAQUE_SCHEMES.has(lowerScheme)) {
    return "WebView";
  }
  const rest = raw.slice(sep + 3);
  let authorityEnd = rest.length;
  for (let i = 0; i < rest.length; i++) {
    const ch = rest[i];
    if (ch === "/" || ch === "\\" || ch === "?" || ch === "#") {
      authorityEnd = i;
      break;
    }
  }
  const authority = rest.slice(0, authorityEnd);
  if (authority.length === 0) {
    return "WebView";
  }
  const atIdx = authority.lastIndexOf("@");
  const hostPort = atIdx >= 0 ? authority.slice(atIdx + 1) : authority;
  if (!isValidHostPort(hostPort)) {
    return "WebView";
  }
  return `${lowerScheme}://${hostPort}`;
}

class WebviewJsDialogModel {
  readonly title: string;
  readonly message: string;
  readonly defaultValue: string;
  readonly hasInput: boolean;
  readonly hasCancel: boolean;
  readonly onConfirm: (value: string) => void;
  readonly onCancel: () => void;

  constructor(
    title: string,
    message: string,
    defaultValue: string,
    hasInput: boolean,
    hasCancel: boolean,
    onConfirm: (value: string) => void,
    onCancel: () => void,
  ) {
    this.title = title;
    this.message = message;
    this.defaultValue = defaultValue;
    this.hasInput = hasInput;
    this.hasCancel = hasCancel;
    this.onConfirm = onConfirm;
    this.onCancel = onCancel;
  }
}

const EMPTY_DIALOG_MODEL: WebviewJsDialogModel = new WebviewJsDialogModel(
  "",
  "",
  "",
  false,
  false,
  (): void => {},
  (): void => {},
);

@Component
struct WebviewJsDialogView {
  model: WebviewJsDialogModel = EMPTY_DIALOG_MODEL;
  private currentValue: string = "";

  aboutToAppear(): void {
    this.currentValue = this.model.defaultValue;
  }

  build() {
    Column({ space: 16 }) {
      Text(this.model.title)
        .width("100%")
        .fontSize($r("sys.float.Title_S"))
        .fontWeight(FontWeight.Bold)
        .fontColor($r("sys.color.font_primary"))
        .textAlign(TextAlign.Start)
        .maxLines(2)
        .textOverflow({ overflow: TextOverflow.Ellipsis })

      if (this.model.message.length > 0) {
        Scroll() {
          Text(this.model.message)
            .width("100%")
            .fontSize($r("sys.float.Body_M"))
            .fontColor($r("sys.color.font_secondary"))
            .textAlign(TextAlign.Start)
        }
        .width("100%")
        .constraintSize({ maxHeight: 180 })
        .scrollBar(BarState.Auto);
      }

      if (this.model.hasInput) {
        TextInput({ text: this.model.defaultValue })
          .width("100%")
          .defaultFocus(true)
          .enterKeyType(EnterKeyType.Done)
          .onChange((value: string): void => {
            this.currentValue = value;
          })
          .onSubmit((_enterKey: EnterKeyType, submitEvent?: SubmitEvent): void => {
            const text =
              typeof submitEvent?.text === "string" ? submitEvent.text : this.currentValue;
            this.currentValue = text;
            this.model.onConfirm(text);
          });
      }
      Row({ space: 12 }) {
        if (this.model.hasCancel) {
          Button($r("sys.string.general_cancel"), {
            type: ButtonType.Capsule,
            buttonStyle: ButtonStyleMode.NORMAL,
          })
            .layoutWeight(1)
            .fontSize($r("sys.float.Body_M"))
            .onClick((): void => {
              this.model.onCancel();
            });
        }
        Button($r("sys.string.general_confirm"), {
          type: ButtonType.Capsule,
          buttonStyle: ButtonStyleMode.EMPHASIZED,
        })
          .layoutWeight(1)
          .defaultFocus(!this.model.hasInput)
          .fontSize($r("sys.float.Body_M"))
          .onClick((): void => {
            this.model.onConfirm(this.currentValue);
          })
      }.width("100%")
    }
    .width("90%")
    .constraintSize({ minWidth: 300, maxWidth: 400 })
    .padding(24)
    .alignItems(HorizontalAlign.Start)
    .backgroundColor($r("sys.color.comp_background_primary"))
    .borderRadius($r("sys.float.corner_radius_level10"))
    .border({ width: "1px", color: $r("sys.color.comp_divider") })
    .shadow(ShadowStyle.OUTER_FLOATING_MD);
  }
}

@Builder
function webviewJsDialogBuilder(model: WebviewJsDialogModel) {
  WebviewJsDialogView({ model });
}

function openWebviewJsDialog(
  uiContext: UIContext,
  pending: WebviewPendingHandlers,
  url: string,
  message: string,
  defaultValue: string,
  hasInput: boolean,
  hasCancel: boolean,
  kind: string,
  onResultConfirm: (value: string) => void,
  onResultCancel: () => void,
): boolean {
  let settled = false;
  let opened = false;
  let closing = false;
  let disappearing = false;
  let disposed = false;
  let disposeTimer: number | null = null;
  let untrack: () => void = (): void => {};
  let promptAction: PromptAction | null = null;
  let contentNode: ComponentContent<WebviewJsDialogModel> | null = null;

  const clearDisposeTimer = (): void => {
    if (disposeTimer !== null) {
      clearTimeout(disposeTimer);
      disposeTimer = null;
    }
  };

  const disposeContent = (): void => {
    clearDisposeTimer();
    if (disposed) {
      return;
    }
    disposed = true;
    const node = contentNode;
    contentNode = null;
    if (node !== null) {
      try {
        node.dispose();
      } catch {}
    }
  };

  const scheduleFallbackDispose = (): void => {
    if (disposed || disposeTimer !== null) {
      return;
    }
    disposeTimer = setTimeout((): void => {
      disposeTimer = null;
      disposeContent();
    }, DISPOSE_FALLBACK_DELAY_MS);
  };

  const closeDialog = (): void => {
    if (
      !opened ||
      closing ||
      disappearing ||
      disposed ||
      promptAction === null ||
      contentNode === null
    ) {
      return;
    }
    closing = true;
    const node = contentNode;
    try {
      promptAction.closeCustomDialog(node).catch((error: Error): void => {
        hilog.warn(
          DOMAIN,
          TAG,
          "closeCustomDialog (%{public}s) failed: %{public}s",
          kind,
          String(error),
        );
        disposeContent();
      });
    } catch (error) {
      hilog.warn(
        DOMAIN,
        TAG,
        "closeCustomDialog (%{public}s) threw: %{public}s",
        kind,
        String(error),
      );
      disposeContent();
    }
  };

  const settleConfirm = (value: string): void => {
    if (settled) {
      return;
    }
    settled = true;
    untrack();
    try {
      onResultConfirm(value);
    } catch {}
    closeDialog();
  };

  const settleCancel = (shouldClose: boolean): void => {
    if (settled) {
      return;
    }
    settled = true;
    untrack();
    try {
      onResultCancel();
    } catch {}
    if (shouldClose) {
      closeDialog();
    }
  };

  untrack = pending.trackJsDialog((): void => settleCancel(true));

  try {
    promptAction = uiContext.getPromptAction();
    const model = new WebviewJsDialogModel(
      webDialogTitle(url),
      message,
      defaultValue,
      hasInput,
      hasCancel,
      (value: string): void => settleConfirm(value),
      (): void => settleCancel(true),
    );
    contentNode = new ComponentContent(uiContext, wrapBuilder(webviewJsDialogBuilder), model);
    promptAction
      .openCustomDialog(contentNode, {
        isModal: true,
        maskColor: $r("sys.color.mask_secondary"),
        autoCancel: false,
        alignment: DialogAlignment.Center,
        onWillDismiss: (action: DismissDialogAction): void => {
          if (settled) {
            action.dismiss();
            return;
          }
          if (action.reason === DismissReason.TOUCH_OUTSIDE) {
            return;
          }
          settleCancel(false);
          action.dismiss();
        },
        onWillDisappear: (): void => {
          disappearing = true;
          settleCancel(false);
          scheduleFallbackDispose();
        },
        onDidDisappear: (): void => {
          disappearing = true;
          settleCancel(false);
          disposeContent();
        },
      })
      .then((): void => {
        opened = true;
        if (settled) {
          closeDialog();
        }
      })
      .catch((error: Error): void => {
        hilog.warn(
          DOMAIN,
          TAG,
          "openCustomDialog (%{public}s) failed: %{public}s",
          kind,
          String(error),
        );
        settleCancel(false);
        disposeContent();
      });
  } catch (error) {
    hilog.warn(DOMAIN, TAG, "openCustomDialog (%{public}s) threw: %{public}s", kind, String(error));
    settleCancel(false);
    disposeContent();
  }
  return true;
}

export function handleWebviewAlert(
  uiContext: UIContext,
  pending: WebviewPendingHandlers,
  event: OnAlertEvent,
): boolean {
  if (!event || !event.result) {
    return false;
  }
  if (pending.isClosed()) {
    try {
      event.result.handleConfirm();
    } catch {}
    return true;
  }
  return openWebviewJsDialog(
    uiContext,
    pending,
    event.url,
    event.message ?? "",
    "",
    false,
    false,
    "alert",
    (): void => {
      event.result.handleConfirm();
    },
    (): void => {
      event.result.handleConfirm();
    },
  );
}

export function handleWebviewConfirm(
  uiContext: UIContext,
  pending: WebviewPendingHandlers,
  event: OnConfirmEvent,
): boolean {
  if (!event || !event.result) {
    return false;
  }
  if (pending.isClosed()) {
    try {
      event.result.handleCancel();
    } catch {}
    return true;
  }
  return openWebviewJsDialog(
    uiContext,
    pending,
    event.url,
    event.message ?? "",
    "",
    false,
    true,
    "confirm",
    (): void => {
      event.result.handleConfirm();
    },
    (): void => {
      event.result.handleCancel();
    },
  );
}

export function handleWebviewBeforeUnload(
  uiContext: UIContext,
  pending: WebviewPendingHandlers,
  event: OnBeforeUnloadEvent,
): boolean {
  if (!event || !event.result) {
    return false;
  }
  if (pending.isClosed()) {
    try {
      event.result.handleCancel();
    } catch {}
    return true;
  }
  return openWebviewJsDialog(
    uiContext,
    pending,
    event.url,
    event.message ?? "",
    "",
    false,
    true,
    "beforeunload",
    (): void => {
      event.result.handleConfirm();
    },
    (): void => {
      event.result.handleCancel();
    },
  );
}

export function handleWebviewPrompt(
  uiContext: UIContext,
  pending: WebviewPendingHandlers,
  event: OnPromptEvent,
): boolean {
  if (!event || !event.result) {
    return false;
  }
  if (pending.isClosed()) {
    try {
      event.result.handleCancel();
    } catch {}
    return true;
  }
  return openWebviewJsDialog(
    uiContext,
    pending,
    event.url,
    event.message ?? "",
    event.value ?? "",
    true,
    true,
    "prompt",
    (value: string): void => {
      event.result.handlePromptConfirm(value);
    },
    (): void => {
      event.result.handleCancel();
    },
  );
}
