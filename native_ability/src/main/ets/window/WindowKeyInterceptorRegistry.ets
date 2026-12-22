import { window } from "@kit.ArkUI";

/**
 * Callback signature for per-window pre-IME key interception.
 * Return `true` to consume the event and stop lower-priority handlers (and ArkUI default delivery);
 * return `false` to pass the event to the next handler.
 */
export type WindowKeyPreImeHandler = (event: KeyEvent, windowId: number) => boolean;

interface KeyInterceptorEntry {
  priority: number;
  order: number;
  handler: WindowKeyPreImeHandler;
}

const windowInterceptors: WeakMap<window.Window, KeyInterceptorEntry[]> = new WeakMap();
let nextRegistrationOrder = 0;

/**
 * Registers a priority-ordered `onKeyPreIme` interceptor for a specific `window.Window`.
 * Higher `priority` values run first; equal priorities run in registration order.
 * Returns an idempotent disposer that unregisters only this registration.
 */
export function registerWindowKeyPreImeInterceptor(
  win: window.Window,
  priority: number,
  handler: WindowKeyPreImeHandler,
): () => void {
  const entry: KeyInterceptorEntry = {
    priority,
    order: ++nextRegistrationOrder,
    handler,
  };
  let list = windowInterceptors.get(win);
  if (!list) {
    list = [];
    windowInterceptors.set(win, list);
  }
  list.push(entry);
  list.sort((a: KeyInterceptorEntry, b: KeyInterceptorEntry): number => {
    if (b.priority !== a.priority) {
      return b.priority - a.priority;
    }
    return a.order - b.order;
  });

  let disposed = false;
  return (): void => {
    if (disposed) {
      return;
    }
    disposed = true;
    const current = windowInterceptors.get(win);
    if (!current) {
      return;
    }
    const index = current.indexOf(entry);
    if (index >= 0) {
      current.splice(index, 1);
    }
    if (current.length === 0) {
      windowInterceptors.delete(win);
    }
  };
}

/**
 * Dispatches a pre-IME `KeyEvent` through all registered interceptors for `win` in descending
 * priority order. Stops and returns `true` as soon as any handler consumes the event.
 */
export function dispatchWindowKeyPreIme(
  win: window.Window | null | undefined,
  event: KeyEvent,
  windowId: number,
): boolean {
  if (!win) {
    return false;
  }
  const list = windowInterceptors.get(win);
  if (!list || list.length === 0) {
    return false;
  }
  const snapshot = list.slice();
  for (const entry of snapshot) {
    if (entry.handler(event, windowId)) {
      return true;
    }
  }
  return false;
}
