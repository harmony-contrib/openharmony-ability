import { window } from "@kit.ArkUI";

interface WindowSlotEntry<T> {
  win: window.Window;
  value: T;
}

export function windowSlotKey(win: window.Window): string {
  return `native:${win.getWindowProperties().id}`;
}

/**
 * Per-window ArkUI extension slot registry shared by `MenuBarSlot` and `NavigationSlot`.
 *
 * Keys entries by platform window ID while preferring direct `Window` identity (`===`)
 * lookups so hot paths avoid extra `getWindowProperties()` calls on dead/tearing-down windows.
 */
export class WindowSlotRegistry<T> {
  private readonly entries: Map<string, WindowSlotEntry<T>> = new Map();
  private readonly listeners: Set<() => void> = new Set();
  private readonly versionKey: string;

  constructor(versionKey: string) {
    this.versionKey = versionKey;
  }

  get size(): number {
    return this.entries.size;
  }

  subscribe(listener: () => void): () => void {
    this.listeners.add(listener);
    let active = true;
    return (): void => {
      if (!active) {
        return;
      }
      active = false;
      this.listeners.delete(listener);
    };
  }

  notifyChanged(): void {
    try {
      AppStorage.setOrCreate<number>(
        this.versionKey,
        (AppStorage.get<number>(this.versionKey) ?? 0) + 1,
      );
    } catch {}
    for (const listener of Array.from(this.listeners)) {
      try {
        listener();
      } catch {}
    }
  }

  /** Register one window's slot entry. A stale owner cannot remove its replacement. */
  register(win: window.Window, value: T): () => boolean {
    const key = windowSlotKey(win);
    const entry: WindowSlotEntry<T> = { win, value };
    this.entries.set(key, entry);
    this.notifyChanged();
    return (): boolean => {
      if (this.entries.get(key) !== entry) {
        return false;
      }
      this.entries.delete(key);
      this.notifyChanged();
      return true;
    };
  }

  getByKey(key: string): T | undefined {
    return key ? this.entries.get(key)?.value : undefined;
  }

  find(
    win: window.Window,
    knownKey?: string,
    knownNativeId?: number,
    allowPropertyRead: boolean = true,
  ): T | undefined {
    for (const entry of this.entries.values()) {
      if (entry.win === win) {
        return entry.value;
      }
    }
    if (knownKey !== undefined) {
      return knownKey ? this.entries.get(knownKey)?.value : undefined;
    }
    if (knownNativeId !== undefined) {
      return this.entries.get(`native:${knownNativeId}`)?.value;
    }
    if (!allowPropertyRead) {
      return undefined;
    }
    return this.entries.get(windowSlotKey(win))?.value;
  }

  first(): T | undefined {
    for (const entry of this.entries.values()) {
      return entry.value;
    }
    return undefined;
  }

  findValue(predicate: (value: T) => boolean): T | undefined {
    for (const entry of this.entries.values()) {
      if (predicate(entry.value)) {
        return entry.value;
      }
    }
    return undefined;
  }
}
