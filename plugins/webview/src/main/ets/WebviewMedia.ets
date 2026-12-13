import webview from "@ohos.web.webview";
import { image } from "@kit.ImageKit";
import { fileIo, fileUri } from "@kit.CoreFileKit";
import { hilog } from "@kit.PerformanceAnalysisKit";
import { BusinessError, print } from "@kit.BasicServicesKit";
import { BridgeCallContext, BridgePluginContext } from "@ohos-rs/ability";
import {
  WebviewCaptureResponse,
  WebviewPdfConfig,
  WebviewPickColorResponse,
} from "./WebviewContracts";
import { notifyPrintState } from "./WebviewEngine";

const PRINT_LOG_DOMAIN = 0x9801;
const PRINT_LOG_TAG = "WebviewPrint";
let nextPdfTempSeq = 0;

function releasePixelMap(pixelMap: image.PixelMap): void {
  try {
    pixelMap.release();
  } catch {}
}

function combineCancel(
  onCallCancel: (listener: () => void) => () => void,
  onEntryRemove?: (listener: () => void) => () => void,
): (listener: () => void) => () => void {
  if (!onEntryRemove) {
    return onCallCancel;
  }
  return (listener: () => void): (() => void) => {
    let unsubCall: () => void = (): void => {};
    let unsubRemove: () => void = (): void => {};
    let fired = false;
    const unsubscribe = (): void => {
      unsubCall();
      unsubRemove();
      unsubCall = (): void => {};
      unsubRemove = (): void => {};
    };
    const notify = (): void => {
      if (fired) {
        return;
      }
      fired = true;
      unsubscribe();
      listener();
    };
    unsubCall = onCallCancel(notify);
    if (fired) {
      unsubscribe();
      return (): void => {};
    }
    unsubRemove = onEntryRemove(notify);
    if (fired) {
      unsubscribe();
      return (): void => {};
    }
    return unsubscribe;
  };
}

/**
 * Wraps the callback-based `webPageSnapshot` API in a cancellable Promise with retries + timeout.
 * Attempt 0 runs immediately (no unconditional initial sleep); retries wait 500ms and cancel
 * cleanly on `onCancel`. The caller owns the returned `PixelMap` and must `release()` it.
 */
export function snapshotPixelMap(
  controller: webview.WebviewController,
  onCancel: (listener: () => void) => () => void,
): Promise<image.PixelMap> {
  return new Promise<image.PixelMap>((resolve, reject) => {
    let settled = false;
    let retryTimerId: number | undefined = undefined;
    let unsubscribeCancel: () => void = (): void => {};

    const done = (fn: () => void): void => {
      if (settled) {
        return;
      }
      settled = true;
      clearTimeout(timeoutId);
      if (retryTimerId !== undefined) {
        clearTimeout(retryTimerId);
        retryTimerId = undefined;
      }
      unsubscribeCancel();
      fn();
    };

    const timeoutId = setTimeout((): void => {
      done(() => reject(new Error("webPageSnapshot timed out after 10s")));
    }, 10000);

    unsubscribeCancel = onCancel((): void => {
      done(() => reject(new Error("webPageSnapshot was cancelled")));
    });

    const scheduleRetry = (retriesLeft: number): void => {
      if (settled) return;
      retryTimerId = setTimeout((): void => {
        retryTimerId = undefined;
        attempt(retriesLeft - 1);
      }, 500);
    };

    const attempt = (retriesLeft: number): void => {
      if (settled) return;
      try {
        controller.webPageSnapshot(
          { id: "snapshot" },
          (error: BusinessError, result: webview.SnapshotResult) => {
            if (error) {
              if (retriesLeft > 0 && !settled) {
                console.warn(
                  `[WebviewPlugin] webPageSnapshot retry (${retriesLeft} left): ${error.message}`,
                );
                scheduleRetry(retriesLeft);
              } else {
                console.error(
                  `[WebviewPlugin] webPageSnapshot failed: ${error.code} - ${error.message}`,
                );
                done(() =>
                  reject(new Error(`webPageSnapshot failed: ${error.code} - ${error.message}`)),
                );
              }
              return;
            }
            if (!result || result.status !== true || !result.imagePixelMap) {
              if (result?.imagePixelMap) {
                releasePixelMap(result.imagePixelMap);
              }
              console.error("[WebviewPlugin] webPageSnapshot returned empty or failed result");
              done(() => reject(new Error("webPageSnapshot returned empty or failed result")));
              return;
            }
            if (settled) {
              releasePixelMap(result.imagePixelMap);
              return;
            }
            const pixelMap = result.imagePixelMap;
            done(() => resolve(pixelMap));
          },
        );
      } catch (e) {
        if (retriesLeft > 0 && !settled) {
          console.warn(
            `[WebviewPlugin] webPageSnapshot exception (${retriesLeft} left): ${String(e)}`,
          );
          scheduleRetry(retriesLeft);
        } else {
          console.error(`[WebviewPlugin] webPageSnapshot exception: ${String(e)}`);
          done(() => reject(new Error(`webPageSnapshot exception: ${String(e)}`)));
        }
      }
    };

    // Attempt 0 runs immediately; only retries sleep.
    attempt(3);
  });
}

export async function captureWebviewSnapshot(
  controller: webview.WebviewController,
  callContext: BridgeCallContext,
  isEntryAlive: () => boolean = (): boolean => true,
  onEntryRemove?: (listener: () => void) => () => void,
): Promise<WebviewCaptureResponse> {
  const pixelMap = await snapshotPixelMap(
    controller,
    combineCancel(callContext.onCancel, onEntryRemove),
  );
  try {
    if (!callContext.isActive() || !isEntryAlive()) {
      throw new Error("capture-webview was cancelled");
    }
    const info = pixelMap.getImageInfoSync();
    const packer = image.createImagePacker();
    let arrayBuffer: ArrayBuffer;
    try {
      const packOptions: image.PackingOption = { format: "image/png", quality: 100 };
      arrayBuffer = await packer.packing(pixelMap, packOptions);
    } catch (e) {
      console.error(`[WebviewPlugin] PNG packing failed: ${String(e)}`);
      throw e as Error;
    } finally {
      try {
        packer.release();
      } catch {}
    }
    if (!callContext.isActive() || !isEntryAlive()) {
      throw new Error("capture-webview was cancelled");
    }
    if (!arrayBuffer || arrayBuffer.byteLength === 0) {
      throw new Error("ImagePacker produced empty PNG buffer");
    }
    return new WebviewCaptureResponse(
      new Uint8Array(arrayBuffer),
      info.size.width,
      info.size.height,
    );
  } catch (e) {
    throw new Error(`capture-webview failed: ${String(e)}`);
  } finally {
    releasePixelMap(pixelMap);
  }
}

export async function pickColorFromWebview(
  controller: webview.WebviewController,
  x: number,
  y: number,
  callContext: BridgeCallContext,
  isEntryAlive: () => boolean = (): boolean => true,
  onEntryRemove?: (listener: () => void) => () => void,
): Promise<WebviewPickColorResponse> {
  const pixelMap = await snapshotPixelMap(
    controller,
    combineCancel(callContext.onCancel, onEntryRemove),
  );
  try {
    if (!callContext.isActive() || !isEntryAlive()) {
      throw new Error("pick-color was cancelled");
    }
    const info = pixelMap.getImageInfoSync();
    if (x < 0 || y < 0 || x >= info.size.width || y >= info.size.height) {
      throw new Error(
        `pick-color coordinates (${x}, ${y}) out of captured bounds ` +
          `${info.size.width}x${info.size.height}`,
      );
    }
    const area: image.PositionArea = {
      pixels: new ArrayBuffer(4),
      offset: 0,
      stride: 4,
      region: { x, y, size: { width: 1, height: 1 } },
    };
    await pixelMap.readPixels(area);
    if (!callContext.isActive() || !isEntryAlive()) {
      throw new Error("pick-color was cancelled");
    }
    const bgra = new Uint8Array(area.pixels);
    return new WebviewPickColorResponse(bgra[2], bgra[1], bgra[0], bgra[3]);
  } catch (e) {
    throw new Error(`pick-color failed: ${String(e)}`);
  } finally {
    releasePixelMap(pixelMap);
  }
}

export async function createPdfFromWebview(
  controller: webview.WebviewController,
  path: string,
  pdfConfig: WebviewPdfConfig | null,
  callContext: BridgeCallContext,
  isEntryAlive: () => boolean,
): Promise<boolean> {
  if (typeof controller.createPdf !== "function") {
    return false;
  }
  if (!callContext.isActive() || !isEntryAlive()) {
    return false;
  }
  try {
    const defaultCfg: webview.PdfConfiguration = {
      width: 8.27,
      height: 11.69,
      marginTop: 0,
      marginBottom: 0,
      marginLeft: 0,
      marginRight: 0,
      shouldPrintBackground: true,
    };
    const cfg: webview.PdfConfiguration = pdfConfig
      ? {
          width: pdfConfig.width ?? defaultCfg.width,
          height: pdfConfig.height ?? defaultCfg.height,
          marginTop: pdfConfig.marginTop ?? defaultCfg.marginTop,
          marginBottom: pdfConfig.marginBottom ?? defaultCfg.marginBottom,
          marginLeft: pdfConfig.marginLeft ?? defaultCfg.marginLeft,
          marginRight: pdfConfig.marginRight ?? defaultCfg.marginRight,
          shouldPrintBackground:
            pdfConfig.shouldPrintBackground ?? defaultCfg.shouldPrintBackground,
        }
      : defaultCfg;
    if (pdfConfig?.scale !== undefined && pdfConfig.scale !== null) {
      cfg.scale = pdfConfig.scale;
    }
    const pdfData = await controller.createPdf(cfg);
    if (!callContext.isActive() || !isEntryAlive()) {
      return false;
    }
    const pdfArray = pdfData.pdfArrayBuffer();
    if (!pdfArray || pdfArray.byteLength === 0) {
      return false;
    }
    const slice = pdfArray.buffer.slice(
      pdfArray.byteOffset,
      pdfArray.byteOffset + pdfArray.byteLength,
    );
    if (slice.byteLength === 0) {
      return false;
    }
    const tempPath = `${path}.tmp.${Date.now()}.${nextPdfTempSeq++}`;
    let file: fileIo.File | undefined = undefined;
    let committed = false;
    try {
      file = fileIo.openSync(
        tempPath,
        fileIo.OpenMode.READ_WRITE | fileIo.OpenMode.CREATE | fileIo.OpenMode.TRUNC,
      );
      const written = await fileIo.write(file.fd, slice);
      if (written !== slice.byteLength) {
        throw new Error(`Incomplete PDF write: wrote ${written} of ${slice.byteLength} bytes`);
      }
      const openFile = file;
      file = undefined;
      fileIo.closeSync(openFile);
      if (!callContext.isActive() || !isEntryAlive()) {
        throw new Error("PDF export cancelled before commit");
      }
      fileIo.renameSync(tempPath, path);
      committed = true;
    } finally {
      if (file !== undefined) {
        try {
          fileIo.closeSync(file);
        } catch {}
      }
      if (!committed) {
        try {
          fileIo.unlinkSync(tempPath);
        } catch {}
      }
    }
    return true;
  } catch (error) {
    console.error(`WebView create-pdf failed: ${String(error)}`);
    return false;
  }
}

interface ActivePrintTask {
  task: print.PrintTask;
  timerId?: number;
  listenerCleanup: () => void;
}

interface PendingPrintReservation {
  seq: number;
  timerId?: number;
}

/**
 * Per-`WebviewSurface` print-job coordinator.
 *
 * - Never deletes caller-supplied PDF paths (the caller owns the file lifecycle).
 * - Does not invoke `requestPermissionsFromUser` for install-time `system_grant` `PRINT`.
 * - Tracks every print task listener and timeout timer and cleans them deterministically
 *   on terminal state, entry cancellation, or `dispose()`.
 */
export class WebviewPrintCoordinator {
  private readonly pluginContext: BridgePluginContext;
  private readonly activePrintTasks: Map<string, ActivePrintTask> = new Map();
  private readonly pendingPrintIds: Map<string, PendingPrintReservation> = new Map();
  private readonly printTimers: Set<number> = new Set();
  private printReservationSeq = 0;
  private disposed = false;

  constructor(pluginContext: BridgePluginContext) {
    this.pluginContext = pluginContext;
  }

  private scheduleTimer(delayMs: number, fn: () => void): number {
    const timerId = setTimeout((): void => {
      this.printTimers.delete(timerId);
      fn();
    }, delayMs);
    this.printTimers.add(timerId);
    return timerId;
  }

  private cancelTimer(timerId: number | undefined): void {
    if (timerId === undefined) return;
    clearTimeout(timerId);
    this.printTimers.delete(timerId);
  }

  private cleanupActiveTask(id: string, expectedTask?: print.PrintTask): void {
    const record = this.activePrintTasks.get(id);
    if (record === undefined) {
      return;
    }
    if (expectedTask !== undefined && record.task !== expectedTask) {
      return;
    }
    this.activePrintTasks.delete(id);
    this.cancelTimer(record.timerId);
    record.timerId = undefined;
    try {
      record.listenerCleanup();
    } catch {}
  }

  cancelEntry(id: string): void {
    this.cleanupActiveTask(id);
    const pending = this.pendingPrintIds.get(id);
    if (pending !== undefined) {
      this.pendingPrintIds.delete(id);
      this.cancelTimer(pending.timerId);
      pending.timerId = undefined;
    }
  }

  dispose(): void {
    this.disposed = true;
    for (const id of Array.from(this.activePrintTasks.keys())) {
      this.cleanupActiveTask(id);
    }
    for (const pending of this.pendingPrintIds.values()) {
      this.cancelTimer(pending.timerId);
      pending.timerId = undefined;
    }
    this.pendingPrintIds.clear();
    for (const timerId of this.printTimers) {
      clearTimeout(timerId);
    }
    this.printTimers.clear();
  }

  async printPdf(
    id: string,
    path: string,
    callContext: BridgeCallContext,
    isEntryAlive: () => boolean,
  ): Promise<boolean> {
    if (this.disposed) {
      return false;
    }
    const ctx = callContext.abilityContext;
    if (!ctx) {
      hilog.error(PRINT_LOG_DOMAIN, PRINT_LOG_TAG, "printPdf: abilityContext missing");
      return false;
    }
    if (!callContext.isActive() || !isEntryAlive()) {
      hilog.error(PRINT_LOG_DOMAIN, PRINT_LOG_TAG, "printPdf: webview %{public}s not found", id);
      return false;
    }
    if (this.activePrintTasks.has(id) || this.pendingPrintIds.has(id)) {
      hilog.warn(
        PRINT_LOG_DOMAIN,
        PRINT_LOG_TAG,
        "printPdf: a print task is already pending for webview %{public}s; refusing concurrent print",
        id,
      );
      return false;
    }
    const fileUriStr = fileUri.getUriFromPath(path);
    if (!fileUriStr) {
      hilog.error(
        PRINT_LOG_DOMAIN,
        PRINT_LOG_TAG,
        "printPdf: getUriFromPath returned empty for %{public}s",
        path,
      );
      return false;
    }

    const reservationSeq = ++this.printReservationSeq;
    const pendingRecord: PendingPrintReservation = { seq: reservationSeq };
    this.pendingPrintIds.set(id, pendingRecord);
    const releaseReservation = (): void => {
      if (this.pendingPrintIds.get(id) === pendingRecord) {
        this.pendingPrintIds.delete(id);
      }
      this.cancelTimer(pendingRecord.timerId);
      pendingRecord.timerId = undefined;
    };
    pendingRecord.timerId = this.scheduleTimer(60000, releaseReservation);

    try {
      const task: print.PrintTask = await print.print([fileUriStr], ctx);
      const stillAlive = !this.disposed && callContext.isActive() && isEntryAlive();
      const ownsReservation = this.pendingPrintIds.get(id) === pendingRecord;
      releaseReservation();
      if (!task) {
        hilog.error(PRINT_LOG_DOMAIN, PRINT_LOG_TAG, "printPdf: print() returned no PrintTask");
        return false;
      }
      if (!stillAlive || !ownsReservation) {
        hilog.warn(
          PRINT_LOG_DOMAIN,
          PRINT_LOG_TAG,
          "printPdf: webview %{public}s was removed or superseded while opening print dialog; task rejected",
          id,
        );
        return false;
      }
      if (this.activePrintTasks.has(id)) {
        hilog.warn(
          PRINT_LOG_DOMAIN,
          PRINT_LOG_TAG,
          "printPdf: another print task already occupies webview %{public}s; task rejected",
          id,
        );
        return false;
      }

      const finishTask = (): void => {
        this.cleanupActiveTask(id, task);
      };

      if (typeof task.on === "function") {
        const onSucceed = (): void => {
          if (this.disposed || this.activePrintTasks.get(id)?.task !== task) {
            return;
          }
          hilog.info(PRINT_LOG_DOMAIN, PRINT_LOG_TAG, "PrintTask 'succeed': job submitted");
          finishTask();
          notifyPrintState(this.pluginContext, id, "succeed");
        };
        const onFail = (): void => {
          if (this.disposed || this.activePrintTasks.get(id)?.task !== task) {
            return;
          }
          hilog.error(PRINT_LOG_DOMAIN, PRINT_LOG_TAG, "PrintTask 'fail': print job failed");
          finishTask();
          notifyPrintState(this.pluginContext, id, "fail");
        };
        const onCancel = (): void => {
          if (this.disposed || this.activePrintTasks.get(id)?.task !== task) {
            return;
          }
          hilog.info(PRINT_LOG_DOMAIN, PRINT_LOG_TAG, "PrintTask 'cancel': user cancelled");
          finishTask();
          notifyPrintState(this.pluginContext, id, "cancel");
        };
        const onBlock = (): void => {
          if (this.disposed || this.activePrintTasks.get(id)?.task !== task) {
            return;
          }
          hilog.info(PRINT_LOG_DOMAIN, PRINT_LOG_TAG, "PrintTask 'block': printer blocked");
          notifyPrintState(this.pluginContext, id, "block");
        };

        const offCallbacks: Array<() => void> = [];
        const hasOff = typeof task.off === "function";
        try {
          task.on("succeed", onSucceed);
          if (hasOff) {
            offCallbacks.push((): void => {
              try {
                task.off("succeed", onSucceed);
              } catch {}
            });
          }
        } catch (e) {
          hilog.warn(
            PRINT_LOG_DOMAIN,
            PRINT_LOG_TAG,
            "PrintTask 'succeed' registration failed: %{public}s",
            String(e),
          );
        }
        try {
          task.on("fail", onFail);
          if (hasOff) {
            offCallbacks.push((): void => {
              try {
                task.off("fail", onFail);
              } catch {}
            });
          }
        } catch (e) {
          hilog.warn(
            PRINT_LOG_DOMAIN,
            PRINT_LOG_TAG,
            "PrintTask 'fail' registration failed: %{public}s",
            String(e),
          );
        }
        try {
          task.on("cancel", onCancel);
          if (hasOff) {
            offCallbacks.push((): void => {
              try {
                task.off("cancel", onCancel);
              } catch {}
            });
          }
        } catch (e) {
          hilog.warn(
            PRINT_LOG_DOMAIN,
            PRINT_LOG_TAG,
            "PrintTask 'cancel' registration failed: %{public}s",
            String(e),
          );
        }
        try {
          task.on("block", onBlock);
          if (hasOff) {
            offCallbacks.push((): void => {
              try {
                task.off("block", onBlock);
              } catch {}
            });
          }
        } catch (e) {
          hilog.warn(
            PRINT_LOG_DOMAIN,
            PRINT_LOG_TAG,
            "PrintTask 'block' registration failed: %{public}s",
            String(e),
          );
        }

        let listenersCleaned = false;
        const listenerCleanup = (): void => {
          if (listenersCleaned) {
            return;
          }
          listenersCleaned = true;
          for (const off of offCallbacks) {
            off();
          }
        };

        const activeRecord: ActivePrintTask = {
          task,
          listenerCleanup,
        };
        this.activePrintTasks.set(id, activeRecord);
        activeRecord.timerId = this.scheduleTimer(120000, finishTask);
        hilog.info(
          PRINT_LOG_DOMAIN,
          PRINT_LOG_TAG,
          "PrintTask listeners registered (succeed/fail/cancel/block), task held",
        );
      } else {
        hilog.warn(PRINT_LOG_DOMAIN, PRINT_LOG_TAG, "printPdf: PrintTask has no .on method");
      }

      hilog.info(PRINT_LOG_DOMAIN, PRINT_LOG_TAG, "printPdf: PrintTask created, dialog pending");
      return true;
    } catch (error) {
      releaseReservation();
      hilog.error(PRINT_LOG_DOMAIN, PRINT_LOG_TAG, "printPdf failed: %{public}s", String(error));
      return false;
    }
  }
}
