import { ComponentContent, UIContext, window } from "@kit.ArkUI";
import type { BridgeCallContext } from "@ohos-rs/ability";

export interface WindowPromptRequest {
  windowId: number;
  message: string;
  detail?: string;
  buttons: string[];
  cancelIndex?: number;
  cancelOnTouchOutside: boolean;
  x?: number;
  y?: number;
}

interface ContextMenuItem {
  label: string;
  index: number;
}

class ContextMenuModel {
  readonly items: ContextMenuItem[];
  readonly select: (index: number) => void;

  constructor(items: ContextMenuItem[], select: (index: number) => void) {
    this.items = items;
    this.select = select;
  }
}

const EMPTY_CONTEXT_MENU_MODEL: ContextMenuModel = new ContextMenuModel([], (): void => {});

@Component
struct ContextMenuDialogView {
  model: ContextMenuModel = EMPTY_CONTEXT_MENU_MODEL;

  build() {
    Column() {
      Scroll() {
        Column({ space: 2 }) {
          ForEach(
            this.model.items,
            (item: ContextMenuItem) => {
              Button({
                type: ButtonType.Normal,
                buttonStyle: ButtonStyleMode.TEXTUAL,
              }) {
                Text(item.label)
                  .width("100%")
                  .fontSize($r("sys.float.Body_M"))
                  .fontColor($r("sys.color.font_primary"))
                  .textAlign(TextAlign.Start)
                  .maxLines(1)
                  .textOverflow({ overflow: TextOverflow.Ellipsis })
              }
              .width("100%")
              .constraintSize({ minHeight: 36 })
              .padding({ left: 12, right: 12, top: 8, bottom: 8 })
              .borderRadius($r("sys.float.corner_radius_level4"))
              .onClick((): void => this.model.select(item.index));
            },
            (item: ContextMenuItem): string => `${item.index}:${item.label}`,
          )
        }
        .width("100%")
        .alignItems(HorizontalAlign.Start)
      }
      .width("100%")
      .constraintSize({ maxHeight: 360 })
      .scrollBar(BarState.Auto)
    }
    .width(220)
    .padding(6)
    .backgroundColor($r("sys.color.comp_background_primary"))
    .borderRadius($r("sys.float.corner_radius_level8"))
    .border({ width: "1px", color: $r("sys.color.comp_divider") })
    .shadow(ShadowStyle.OUTER_FLOATING_MD);
  }
}

@Builder
function contextMenuDialog(model: ContextMenuModel) {
  ContextMenuDialogView({ model });
}

/** ArkUI owns the content and its lifetime; this session owns only the pending reply. */
class PromptSession {
  private readonly request: WindowPromptRequest;
  private context?: BridgeCallContext;
  private selected?: number;
  private completed: boolean = false;
  private resolve?: (index: number) => void;
  private reject?: (error: Error) => void;
  private unsubscribe?: () => void;
  private unsubscribeTargetClose?: () => void;
  private readonly subscribeTargetClose?: (cancel: () => void) => () => void;

  constructor(
    request: WindowPromptRequest,
    context: BridgeCallContext,
    subscribeTargetClose?: (cancel: () => void) => () => void,
  ) {
    this.request = request;
    this.context = context;
    this.subscribeTargetClose = subscribeTargetClose;
  }

  async run(uiContext: UIContext): Promise<number> {
    const result = new Promise<number>((resolve, reject) => {
      this.resolve = resolve;
      this.reject = reject;
    });
    try {
      // onCancel may run synchronously for an already retired bridge call.
      this.unsubscribe = this.context?.onCancel((): void => this.cancel());
      this.unsubscribeTargetClose = this.subscribeTargetClose?.((): void => this.cancel());
      if (!this.active()) {
        this.cancel();
      } else if (this.request.buttons.length <= 3) {
        uiContext.showAlertDialog({
          title: this.request.message,
          message: this.request.detail ?? "",
          autoCancel: this.request.cancelOnTouchOutside,
          buttons: this.request.buttons.map(
            (value: string, index: number): AlertDialogButtonOptions => ({
              value,
              action: (): void => this.choose(index),
            }),
          ),
          onWillDismiss: (action: DismissDialogAction): void => this.dismiss(action),
          onDidDisappear: (): void => this.disappeared(),
        });
      } else {
        const sheets: SheetInfo[] = [];
        this.request.buttons.forEach((title: string, index: number): void => {
          if (index !== this.request.cancelIndex) {
            sheets.push({ title, action: (): void => this.choose(index) });
          }
        });
        const cancelIndex = this.request.cancelIndex;
        uiContext.showActionSheet({
          title: this.request.message,
          message: this.request.detail ?? "",
          autoCancel: this.request.cancelOnTouchOutside,
          sheets,
          confirm:
            cancelIndex !== undefined && cancelIndex !== null
              ? {
                  value: this.request.buttons[cancelIndex],
                  action: (): void => this.choose(cancelIndex),
                }
              : undefined,
          onWillDismiss: (action: DismissDialogAction): void => this.dismiss(action),
          onDidDisappear: (): void => this.disappeared(),
        });
      }
    } catch (error) {
      this.fail(new Error(`Opening system prompt failed: ${String(error)}`));
    }
    try {
      return await result;
    } finally {
      this.unsubscribe?.();
      this.unsubscribe = undefined;
      this.unsubscribeTargetClose?.();
      this.unsubscribeTargetClose = undefined;
      this.context = undefined;
      this.resolve = undefined;
      this.reject = undefined;
    }
  }

  private active(): boolean {
    return !this.completed && this.context?.isActive() === true;
  }

  private choose(index: number): void {
    if (this.active() && this.selected === undefined) {
      this.selected = index;
    }
  }

  private dismiss(action: DismissDialogAction): void {
    // There is no programmatic close API for system alerts. After bridge teardown,
    // their callbacks are inert and the remaining window-owned dialog is dismissible.
    if (!this.active()) {
      this.cancel();
      action.dismiss();
      return;
    }
    if (this.selected !== undefined) {
      action.dismiss();
      return;
    }
    if (action.reason === DismissReason.TOUCH_OUTSIDE && !this.request.cancelOnTouchOutside) {
      return;
    }
    const cancelIndex = this.request.cancelIndex;
    if (cancelIndex !== undefined && cancelIndex !== null) {
      this.choose(cancelIndex);
      action.dismiss();
    }
  }

  private disappeared(): void {
    if (!this.active() || this.selected === undefined) {
      this.cancel();
      return;
    }
    this.completed = true;
    // Resolving only after exit keeps the next prompt out of the old focus scope.
    this.resolve?.(this.selected);
  }

  private fail(error: Error): void {
    if (!this.completed) {
      this.completed = true;
      this.reject?.(error);
    }
  }

  cancel(): void {
    this.fail(new Error("System prompt was cancelled by window/session teardown"));
  }
}

export class PromptDialogs {
  private readonly sessions: Set<() => void> = new Set();

  async show(
    targetWindow: window.Window,
    request: WindowPromptRequest,
    context: BridgeCallContext,
    subscribeTargetClose?: (cancel: () => void) => () => void,
  ): Promise<number> {
    const missingX = request.x === undefined || request.x === null;
    const missingY = request.y === undefined || request.y === null;
    if (
      typeof request.message !== "string" ||
      (request.detail !== undefined &&
        request.detail !== null &&
        typeof request.detail !== "string") ||
      typeof request.cancelOnTouchOutside !== "boolean" ||
      (request.cancelOnTouchOutside &&
        (request.cancelIndex === undefined || request.cancelIndex === null)) ||
      !Array.isArray(request.buttons) ||
      request.buttons.length === 0 ||
      request.buttons.length > 128 ||
      request.buttons.some(
        (label: string) => typeof label !== "string" || label.trim().length === 0,
      ) ||
      (request.cancelIndex !== undefined &&
        request.cancelIndex !== null &&
        (!Number.isInteger(request.cancelIndex) ||
          request.cancelIndex < 0 ||
          request.cancelIndex >= request.buttons.length)) ||
      missingX !== missingY ||
      (!missingX &&
        (typeof request.x !== "number" ||
          !Number.isFinite(request.x) ||
          typeof request.y !== "number" ||
          !Number.isFinite(request.y)))
    ) {
      throw new Error("Invalid native prompt request");
    }
    if (!missingX && !missingY) {
      return await this.showContextMenu(
        targetWindow,
        request,
        request.x!,
        request.y!,
        context,
        subscribeTargetClose,
      );
    }
    const session = new PromptSession(request, context, subscribeTargetClose);
    const cancel = (): void => session.cancel();
    this.sessions.add(cancel);
    try {
      return await session.run(targetWindow.getUIContext());
    } catch (error) {
      throw error instanceof Error ? error : new Error(String(error));
    } finally {
      this.sessions.delete(cancel);
    }
  }

  private async showContextMenu(
    targetWindow: window.Window,
    request: WindowPromptRequest,
    x: number,
    y: number,
    context: BridgeCallContext,
    subscribeTargetClose?: (cancel: () => void) => () => void,
  ): Promise<number> {
    let ui: UIContext;
    try {
      ui = targetWindow.getUIContext();
    } catch (error) {
      throw new Error(`Context menu UIContext unavailable: ${String(error)}`);
    }
    const prompt = ui.getPromptAction();
    const items: ContextMenuItem[] = [];
    request.buttons.forEach((label: string, index: number): void => {
      if (index !== request.cancelIndex) {
        items.push({ label, index });
      }
    });
    if (items.length === 0) {
      request.buttons.forEach((label: string, index: number): void => {
        items.push({ label, index });
      });
    }
    const estMenuHeight = Math.min(372, items.length * 38 + 16);
    let dx = Math.max(0, x);
    let dy = Math.max(0, y);
    try {
      const rect = targetWindow.getWindowProperties().windowRect;
      const winW = ui.px2vp(rect.width);
      const winH = ui.px2vp(rect.height);
      if (winW > 0) {
        dx = Math.min(dx, Math.max(0, winW - 228));
      }
      if (winH > 0) {
        dy = Math.min(dy, Math.max(0, winH - estMenuHeight - 8));
      }
    } catch {
      // Fall back to unclamped non-negative coordinates if window properties are unavailable.
    }
    let openStarted = false;
    let opened = false;
    let disappeared = false;
    let completed = false;
    let cancelled = false;
    let closeSettled = false;
    let disposed = false;
    let selected: number | undefined;
    let closeTask: Promise<void> | undefined;
    let resolveResult: ((index: number) => void) | undefined;
    let rejectResult: ((error: Error) => void) | undefined;
    const result = new Promise<number>((resolve, reject) => {
      resolveResult = resolve;
      rejectResult = reject;
    });
    // Observe immediately so early cancel() before `await result` never causes an
    // unhandled Promise rejection.
    result.catch((): void => {});
    const disposeContent = (): void => {
      if (disposed) {
        return;
      }
      disposed = true;
      try {
        content.dispose();
      } catch {
        // Content may already be torn down with its UIContext.
      }
    };
    const finish = (): void => {
      if (completed) {
        return;
      }
      completed = true;
      if (cancelled || !context.isActive() || selected === undefined) {
        rejectResult?.(new Error("Context menu prompt cancelled"));
      } else {
        resolveResult?.(selected);
      }
    };
    const onDidDisappear = (): void => {
      disappeared = true;
      finish();
      disposeContent();
    };
    const close = (): void => {
      if (!opened || disappeared || closeTask !== undefined) {
        return;
      }
      closeTask = prompt
        .closeCustomDialog(content)
        .then((): void => {
          closeSettled = true;
          if (cancelled) {
            disposeContent();
          }
        })
        .catch((): void => {
          closeSettled = true;
          cancelled = true;
          finish();
          disposeContent();
        });
    };
    const model = new ContextMenuModel(items, (index: number): void => {
      if (completed || cancelled || !context.isActive() || selected !== undefined) {
        return;
      }
      selected = index;
      close();
    });
    const content = new ComponentContent(ui, wrapBuilder(contextMenuDialog), model);
    const cancel = (): void => {
      cancelled = true;
      finish();
      if (closeSettled) {
        disposeContent();
      } else if (opened) {
        close();
      }
    };
    this.sessions.add(cancel);
    const unsubscribe = context.onCancel(cancel);
    const unsubscribeTargetClose = subscribeTargetClose?.(cancel);
    try {
      if (!context.isActive() || cancelled) {
        cancelled = true;
        throw new Error("Context menu prompt cancelled before opening");
      }
      const openTask = prompt.openCustomDialog(content, {
        alignment: DialogAlignment.TopStart,
        offset: { dx, dy },
        maskColor: Color.Transparent,
        autoCancel: request.cancelOnTouchOutside,
        onWillDismiss: (action: DismissDialogAction): void => {
          if (cancelled || selected !== undefined || !context.isActive()) {
            action.dismiss();
            return;
          }
          if (action.reason === DismissReason.TOUCH_OUTSIDE && !request.cancelOnTouchOutside) {
            return;
          }
          if (request.cancelIndex !== undefined && request.cancelIndex !== null) {
            selected = request.cancelIndex;
            action.dismiss();
          }
        },
        onDidDisappear,
      });
      openStarted = true;
      openTask.then(
        (): void => {
          opened = true;
          if (cancelled || selected !== undefined || !context.isActive()) {
            if (!context.isActive()) {
              cancelled = true;
              finish();
            }
            close();
          }
        },
        (): void => {
          if (!opened) {
            disposeContent();
          }
        },
      );
      await Promise.race([
        openTask,
        result.then(
          (): void => {},
          (): void => {},
        ),
      ]);
      return await result;
    } catch (error) {
      throw error instanceof Error ? error : new Error(String(error));
    } finally {
      if (opened && !disappeared && closeTask === undefined && !completed) {
        close();
      }
      completed = true;
      unsubscribe();
      unsubscribeTargetClose?.();
      this.sessions.delete(cancel);
      if (!openStarted) {
        disposeContent();
      }
    }
  }

  async dispose(): Promise<void> {
    const sessions = Array.from(this.sessions);
    this.sessions.clear();
    for (const cancel of sessions) {
      cancel();
    }
  }
}
