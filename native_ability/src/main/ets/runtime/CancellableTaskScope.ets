export interface TaskCancellationSignal {
  isCancelled: () => boolean;
  onCancel: (listener: () => void) => () => void;
}

/**
 * One-shot cancellable task scope used for both plugin hooks and async bridge invocations.
 * When `timeoutMs` is `0`, no timer is armed (used for interactive calls whose lifetime is
 * bounded only by session/context cancellation).
 */
export class CancellableTaskScope {
  private cancelled: boolean = false;
  private completed: boolean = false;
  private running: boolean = false;
  private timedOut: boolean = false;
  private cancellationReason?: Error;
  private rejectCancellation?: (reason: Error) => void;
  private readonly cancelListeners: Array<() => void> = [];
  private readonly label: string;
  private readonly timeoutMs: number;

  constructor(label: string, timeoutMs: number) {
    this.label = label;
    this.timeoutMs = timeoutMs === 0 ? 0 : Math.max(1, Math.floor(timeoutMs));
  }

  async run<T>(operation: (signal: TaskCancellationSignal) => Promise<T>): Promise<T> {
    if (this.running) {
      throw new Error(`Cancellable task '${this.label}' can only run once`);
    }
    this.running = true;
    const cancellation = new Promise<T>((_resolve, reject) => {
      this.rejectCancellation = reject;
      if (this.cancelled) {
        reject(
          this.cancellationReason ?? new Error(`Cancellable task '${this.label}' was cancelled`),
        );
      }
    });
    const timer =
      this.timeoutMs > 0
        ? setTimeout(() => {
            this.timedOut = true;
            this.cancel(
              new Error(`Cancellable task '${this.label}' timed out after ${this.timeoutMs}ms`),
            );
          }, this.timeoutMs)
        : 0;
    try {
      const task = Promise.resolve().then(
        async (): Promise<T> =>
          await operation({
            isCancelled: (): boolean => this.cancelled,
            onCancel: (listener: () => void): (() => void) => this.subscribe(listener),
          }),
      );
      return await Promise.race([task, cancellation]);
    } finally {
      if (timer !== 0) {
        clearTimeout(timer);
      }
      this.rejectCancellation = undefined;
      this.completed = true;
    }
  }

  cancel(reason: Error): void {
    if (this.cancelled || this.completed) {
      return;
    }
    this.cancelled = true;
    this.cancellationReason = reason;
    const rejectCancellation = this.rejectCancellation;
    this.rejectCancellation = undefined;
    rejectCancellation?.(reason);
    const listeners = this.cancelListeners.splice(0, this.cancelListeners.length);
    for (const listener of listeners) {
      try {
        listener();
      } catch {
        // Cancellation is best-effort; every listener still gets a chance to release its wait.
      }
    }
  }

  isCancelled(): boolean {
    return this.cancelled;
  }

  didTimeOut(): boolean {
    return this.timedOut;
  }

  private subscribe(listener: () => void): () => void {
    if (this.cancelled || this.completed) {
      listener();
      return (): void => {};
    }
    this.cancelListeners.push(listener);
    return (): void => {
      const index = this.cancelListeners.indexOf(listener);
      if (index >= 0) {
        this.cancelListeners.splice(index, 1);
      }
    };
  }
}
