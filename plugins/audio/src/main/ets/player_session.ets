import audio from "@ohos.multimedia.audio";
import fs from "@ohos.file.fs";
import media from "@ohos.multimedia.media";

/** One owned native pipeline. State callbacks never revive a replaced source. */
export class PlayerSession {
  private player?: media.AVPlayer;
  private closed: boolean = false;
  private sourceClosed: boolean = false;
  private desiredVolume: number = 1;
  private appliedVolume?: number = undefined;
  private desiredPlaying: boolean = false;
  private playRequested: number = 0;
  private playApplied: number = 0;
  private pausePending: boolean = false;
  private preparing: boolean = false;
  private flushing: boolean = false;
  private startTask?: Promise<void>;
  private closeTask?: Promise<void>;
  private stateChangeHandler?: (state: string) => void;
  private errorHandler?: (failure: Error) => void;
  private source: fs.File;
  private report: (message: string) => void;
  private onFailed?: (session: PlayerSession, closeTask: Promise<void>) => void;

  constructor(
    source: fs.File,
    report: (message: string) => void,
    onFailed?: (session: PlayerSession, closeTask: Promise<void>) => void,
  ) {
    this.source = source;
    this.report = report;
    this.onFailed = onFailed;
  }

  update(volume: number, play: boolean): void {
    if (this.closed) {
      return;
    }
    const wasPlaying = this.desiredPlaying;
    this.desiredVolume = volume;
    this.desiredPlaying = play;
    if (play) {
      this.pausePending = false;
      if (!wasPlaying || this.player?.state === "completed") {
        this.playRequested++;
      }
    } else {
      this.pausePending = true;
    }
    this.flush();
  }

  begin(previous: Promise<void>): void {
    this.startTask = this.start(previous);
  }

  private async start(previous: Promise<void>): Promise<void> {
    try {
      await previous;
      if (this.closed) {
        return;
      }
      const player = await media.createAVPlayer();
      this.player = player;
      if (this.closed) {
        return;
      }
      const onStateChange = (state: string): void => {
        try {
          if (this.closed) {
            return;
          }
          if (state === "initialized") {
            player.audioRendererInfo = {
              usage: audio.StreamUsage.STREAM_USAGE_NOTIFICATION,
              rendererFlags: 0,
            };
            if (!this.preparing) {
              this.preparing = true;
              player.prepare().catch((error: Error): void => {
                this.fail(String(error));
              });
            }
          } else if (state === "prepared" || state === "playing" || state === "paused") {
            this.flush();
          }
        } catch (failure) {
          this.fail(String(failure));
        }
      };
      const onError = (failure: Error): void => {
        this.fail(String(failure));
      };
      this.stateChangeHandler = onStateChange;
      this.errorHandler = onError;
      player.on("stateChange", onStateChange);
      player.on("error", onError);
      player.fdSrc = { fd: this.source.fd };
    } catch (error) {
      this.fail(String(error));
    }
  }

  private fail(message: string): void {
    if (!this.closed) {
      this.report(message);
      const task = this.close();
      this.onFailed?.(this, task);
      task.catch((error: Error): void => {
        this.report(`close: ${String(error)}`);
      });
    }
  }

  private flush(): void {
    const player = this.player;
    if (this.closed || player === undefined || this.flushing) {
      return;
    }
    const state = player.state;
    if (
      state !== "prepared" &&
      state !== "playing" &&
      state !== "paused" &&
      state !== "completed"
    ) {
      return;
    }
    const volumeDirty = this.appliedVolume !== this.desiredVolume;
    const needsPlay = this.desiredPlaying && this.playApplied !== this.playRequested;
    const needsPause = !this.desiredPlaying && this.pausePending && state === "playing";
    if (!volumeDirty && !needsPlay && !needsPause) {
      if (!this.desiredPlaying) {
        this.pausePending = false;
      }
      return;
    }

    this.flushing = true;
    try {
      if (volumeDirty) {
        this.appliedVolume = this.desiredVolume;
        player.setVolume(this.desiredVolume);
      }
      let transition: Promise<void> = Promise.resolve();
      if (needsPlay) {
        this.playApplied = this.playRequested;
        if (state !== "playing") {
          player.seek(0);
          transition = player.play();
        }
      } else if (needsPause) {
        this.pausePending = false;
        transition = player.pause();
      }
      transition
        .catch((error: Error): void => {
          this.fail(String(error));
        })
        .finally((): void => {
          this.flushing = false;
          this.flush();
        });
    } catch (error) {
      this.flushing = false;
      this.fail(String(error));
    }
  }

  close(): Promise<void> {
    if (this.closeTask !== undefined) {
      return this.closeTask;
    }
    this.closed = true;
    this.closeTask = this.dispose();
    return this.closeTask;
  }

  private async dispose(): Promise<void> {
    try {
      // Waiting for a pending create also releases its late result and keeps
      // the descriptor valid until all native users end.
      await this.startTask;
      if (this.player !== undefined) {
        if (this.stateChangeHandler !== undefined) {
          try {
            this.player.off("stateChange", this.stateChangeHandler);
          } catch {}
          this.stateChangeHandler = undefined;
        }
        if (this.errorHandler !== undefined) {
          try {
            this.player.off("error", this.errorHandler);
          } catch {}
          this.errorHandler = undefined;
        }
        await this.player.release();
      }
    } catch (error) {
      this.report(`release: ${String(error)}`);
    } finally {
      if (!this.sourceClosed) {
        this.sourceClosed = true;
        try {
          fs.closeSync(this.source);
        } catch (error) {
          this.report(`closeSync: ${String(error)}`);
        }
      }
      this.player = undefined;
    }
  }
}
