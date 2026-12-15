import avSession from "@ohos.multimedia.avsession";
import { image } from "@kit.ImageKit";
import { common } from "@kit.AbilityKit";
import { hilog } from "@kit.PerformanceAnalysisKit";
import { BridgePluginContext, DOMAIN } from "@ohos-rs/ability";

const MEDIA_COMMAND_EVENT_TYPE = "ohos.system-state.MediaCommandEvent";

export const MEDIA_CMD_PLAY = 1 << 0;
export const MEDIA_CMD_PAUSE = 1 << 1;
export const MEDIA_CMD_STOP = 1 << 2;
export const MEDIA_CMD_NEXT = 1 << 3;
export const MEDIA_CMD_PREVIOUS = 1 << 4;
export const MEDIA_CMD_SEEK = 1 << 5;

export interface SetNowPlayingRequest {
  active: boolean;
  title: string;
  artist: string;
  album: string;
  artwork?: Uint8Array | null;
  state: string;
  durationMs: number;
  positionMs: number;
  rate: number;
  commands: number;
}

class MediaCommandEvent {
  readonly command: string;
  readonly positionMs: number;

  constructor(command: string, positionMs: number) {
    this.command = command;
    this.positionMs = positionMs;
  }
}

function copyBytesToArrayBuffer(bytes: Uint8Array): ArrayBuffer {
  const copy = new Uint8Array(bytes.byteLength);
  copy.set(bytes);
  return copy.buffer as ArrayBuffer;
}

export class NowPlayingController {
  private session: avSession.AVSession | null = null;
  private artworkPixelMap: image.PixelMap | null = null;
  private queue: Promise<void> = Promise.resolve();
  private disposed = false;
  private registeredCommands = 0;
  private pluginContext: BridgePluginContext | null = null;

  private readonly onPlay = (): void => this.emit("play");
  private readonly onPause = (): void => this.emit("pause");
  private readonly onStop = (): void => this.emit("stop");
  private readonly onNext = (): void => this.emit("next");
  private readonly onPrevious = (): void => this.emit("previous");
  private readonly onSeek = (time: number): void =>
    this.emit("seek", Math.max(0, Math.round(time)));

  reset(): void {
    this.disposed = false;
  }

  private serialize<T>(work: () => Promise<T>): Promise<T> {
    const next = this.queue.then(work, work);
    this.queue = next.then(
      () => {},
      () => {},
    );
    return next;
  }

  private emit(command: string, positionMs: number = 0): void {
    const ctx = this.pluginContext;
    if (this.disposed || ctx === null || !ctx.isActive()) {
      return;
    }
    try {
      ctx.invokeNativeSync(
        "media-command",
        MEDIA_COMMAND_EVENT_TYPE,
        "std.bool",
        new MediaCommandEvent(command, positionMs),
      );
    } catch (error) {
      hilog.warn(DOMAIN, "SystemState", "media command dispatch failed: %{public}s", String(error));
    }
  }

  private syncCommandListeners(session: avSession.AVSession, nextMask: number): void {
    const toggle = (bit: number, on: () => void, off: () => void): void => {
      const had = (this.registeredCommands & bit) !== 0;
      const want = (nextMask & bit) !== 0;
      if (!had && want) {
        on();
        this.registeredCommands |= bit;
      } else if (had && !want) {
        off();
        this.registeredCommands &= ~bit;
      }
    };
    toggle(
      MEDIA_CMD_PLAY,
      (): void => session.on("play", this.onPlay),
      (): void => session.off("play", this.onPlay),
    );
    toggle(
      MEDIA_CMD_PAUSE,
      (): void => session.on("pause", this.onPause),
      (): void => session.off("pause", this.onPause),
    );
    toggle(
      MEDIA_CMD_STOP,
      (): void => session.on("stop", this.onStop),
      (): void => session.off("stop", this.onStop),
    );
    toggle(
      MEDIA_CMD_NEXT,
      (): void => session.on("playNext", this.onNext),
      (): void => session.off("playNext", this.onNext),
    );
    toggle(
      MEDIA_CMD_PREVIOUS,
      (): void => session.on("playPrevious", this.onPrevious),
      (): void => session.off("playPrevious", this.onPrevious),
    );
    toggle(
      MEDIA_CMD_SEEK,
      (): void => session.on("seek", this.onSeek),
      (): void => session.off("seek", this.onSeek),
    );
  }

  private isPluginInactive(ctx: BridgePluginContext): boolean {
    return this.disposed || !ctx.isActive();
  }

  private isCallInactive(ctx: BridgePluginContext, isCallActive: () => boolean): boolean {
    return this.isPluginInactive(ctx) || !isCallActive();
  }

  private async releasePixelMapHandle(pm?: image.PixelMap): Promise<void> {
    if (pm === undefined) {
      return;
    }
    try {
      await pm.release();
    } catch {}
  }

  apply(
    request: SetNowPlayingRequest,
    abilityContext: common.UIAbilityContext,
    pluginContext: BridgePluginContext,
    isCallActive: () => boolean = (): boolean => true,
  ): Promise<boolean> {
    return this.serialize(async (): Promise<boolean> => {
      if (this.isCallInactive(pluginContext, isCallActive)) {
        return false;
      }
      this.pluginContext = pluginContext;
      if (!request.active) {
        await this.releaseSession();
        return !this.isCallInactive(pluginContext, isCallActive);
      }

      let decodedArtwork: image.PixelMap | undefined;
      let artworkOwned = false;
      let session: avSession.AVSession;
      try {
        if (request.artwork instanceof Uint8Array && request.artwork.byteLength > 0) {
          decodedArtwork = await this.decodeArtwork(request.artwork);
          if (this.isCallInactive(pluginContext, isCallActive)) {
            if (this.isPluginInactive(pluginContext)) {
              await this.releaseSession();
            }
            return false;
          }
        }

        const hadSession = this.session !== null;
        session = await this.ensureSession(abilityContext);
        if (this.isCallInactive(pluginContext, isCallActive)) {
          if (!hadSession || this.isPluginInactive(pluginContext)) {
            await this.releaseSession();
          }
          return false;
        }

        const commandMask = Number.isInteger(request.commands) ? request.commands >>> 0 : 0;
        this.syncCommandListeners(session, commandMask);

        await this.releaseArtwork();
        if (this.isCallInactive(pluginContext, isCallActive)) {
          if (this.isPluginInactive(pluginContext)) {
            await this.releaseSession();
          }
          return false;
        }
        this.artworkPixelMap = decodedArtwork ?? null;
        artworkOwned = true;
      } finally {
        if (!artworkOwned) {
          await this.releasePixelMapHandle(decodedArtwork);
        }
      }

      const metadata: avSession.AVMetadata = {
        assetId: "now-playing",
        title: request.title,
        artist: request.artist,
        album: request.album,
      };
      if (request.durationMs > 0) {
        metadata.duration = request.durationMs;
      }
      if (decodedArtwork !== undefined) {
        metadata.mediaImage = decodedArtwork;
      }
      await session.setAVMetadata(metadata);
      if (this.isCallInactive(pluginContext, isCallActive)) {
        if (this.isPluginInactive(pluginContext)) {
          await this.releaseSession();
        }
        return false;
      }

      let playbackState = avSession.PlaybackState.PLAYBACK_STATE_PLAY;
      if (request.state === "paused") {
        playbackState = avSession.PlaybackState.PLAYBACK_STATE_PAUSE;
      } else if (request.state === "stopped") {
        playbackState = avSession.PlaybackState.PLAYBACK_STATE_STOP;
      }
      await session.setAVPlaybackState({
        state: playbackState,
        speed: request.rate > 0 ? request.rate : 1.0,
        position: {
          elapsedTime: Math.max(0, request.positionMs),
          updateTime: Date.now(),
        },
      });
      if (this.isCallInactive(pluginContext, isCallActive)) {
        if (this.isPluginInactive(pluginContext)) {
          await this.releaseSession();
        }
        return false;
      }
      await session.activate();
      if (this.isCallInactive(pluginContext, isCallActive)) {
        if (this.isPluginInactive(pluginContext)) {
          await this.releaseSession();
        }
        return false;
      }
      return true;
    });
  }

  dispose(): Promise<void> {
    this.disposed = true;
    this.pluginContext = null;
    return this.serialize((): Promise<void> => this.releaseSession());
  }

  private async ensureSession(
    abilityContext: common.UIAbilityContext,
  ): Promise<avSession.AVSession> {
    if (this.session !== null) {
      return this.session;
    }
    const created = await avSession.createAVSession(abilityContext, "ability-now-playing", "audio");
    this.registeredCommands = 0;
    this.session = created;
    return created;
  }

  private async decodeArtwork(bytes: Uint8Array): Promise<image.PixelMap | undefined> {
    const source = image.createImageSource(copyBytesToArrayBuffer(bytes));
    try {
      const pixelMap = await source.createPixelMap();
      if (this.disposed) {
        await this.releasePixelMapHandle(pixelMap);
        return undefined;
      }
      return pixelMap;
    } catch (error) {
      hilog.warn(DOMAIN, "SystemState", "artwork decode failed: %{public}s", String(error));
      return undefined;
    } finally {
      try {
        await source.release();
      } catch {}
    }
  }

  private async releaseArtwork(): Promise<void> {
    const pm = this.artworkPixelMap;
    this.artworkPixelMap = null;
    if (pm !== null) {
      try {
        await pm.release();
      } catch {}
    }
  }

  private async releaseSession(): Promise<void> {
    const session = this.session;
    this.session = null;
    this.registeredCommands = 0;
    if (session !== null) {
      try {
        await session.deactivate();
      } catch {}
      try {
        await session.destroy();
      } catch {}
    }
    await this.releaseArtwork();
  }
}
