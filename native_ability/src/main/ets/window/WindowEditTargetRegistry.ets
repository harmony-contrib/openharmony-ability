import { window } from "@kit.ArkUI";

/**
 * UI-agnostic editing & keyboard-policy target bound to a `window.Window`.
 *
 * Plugins that host editable surfaces (such as WebView or rich-text editors) register an
 * implementation per window so menu / tray predefined actions (`copy`, `cut`, `paste`,
 * `selectAll`, `undo`, `redo`) and clipboard/zoom keyboard policy can operate without coupling
 * `native_ability` or `plugins/menu` to any specific renderer or web engine kit.
 */
export interface WindowEditTarget {
  copy(): Promise<void> | void;
  cut(): Promise<void> | void;
  paste(): Promise<void> | void;
  selectAll(): Promise<void> | void;
  undo(): Promise<void> | void;
  redo(): Promise<void> | void;
  isClipboardAllowed?(): boolean;
  isZoomAllowed?(): boolean;
  /**
   * Whether the window explicitly opted into keyboard zoom hotkeys
   * (`zoom_hotkeys: true`). When unset, `isZoomAllowed()` resolves to true
   * for compatibility but the menu keeps the base accelerator precedence for
   * zoom chords.
   */
  isZoomHotkeysExplicit?(): boolean;
}

const editTargets: WeakMap<window.Window, WindowEditTarget> = new WeakMap();

/**
 * Registers the active edit target for `win`.
 * Returns an idempotent disposer that only removes the registration if it is still current.
 */
export function registerWindowEditTarget(win: window.Window, target: WindowEditTarget): () => void {
  editTargets.set(win, target);
  let disposed = false;
  return (): void => {
    if (disposed) {
      return;
    }
    disposed = true;
    if (editTargets.get(win) === target) {
      editTargets.delete(win);
    }
  };
}

/**
 * Returns the active edit target registered for `win`, if any.
 */
export function getWindowEditTarget(
  win: window.Window | null | undefined,
): WindowEditTarget | undefined {
  if (!win) {
    return undefined;
  }
  return editTargets.get(win);
}
