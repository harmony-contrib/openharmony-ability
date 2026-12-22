import fs from "@ohos.file.fs";
import { hilog } from "@kit.PerformanceAnalysisKit";
import {
  AsyncPluginBase,
  BridgeAcknowledgement,
  BridgeCallContext,
  BridgeContextRequirement,
  BridgeTypedValue,
  DOMAIN,
  expectBridgeRequestType,
} from "@ohos-rs/ability";
import { PlayerSession } from "./player_session";

const PLUGIN_ID = "ohos.audio";
const UPDATE_REQUEST_TYPE = "ohos.audio.UpdateRequest";
const UPDATE_RESPONSE_TYPE = "ohos.audio.UpdateResponse";

interface UpdateRequest {
  player: string;
  sourceFd?: number;
  replace: boolean;
  release: boolean;
  play: boolean;
  volume: number;
  reportErrors: boolean;
  label: string;
}

export class AudioPlugin extends AsyncPluginBase {
  readonly id: string = PLUGIN_ID;
  readonly requires: BridgeContextRequirement[] = ["ability"];
  private sessions: Map<string, PlayerSession> = new Map();
  private retiring: Set<Promise<void>> = new Set();

  private trackRetiring(task: Promise<void>): void {
    this.retiring.add(task);
    task.then(
      (): void => {
        this.retiring.delete(task);
      },
      (): void => {
        this.retiring.delete(task);
      },
    );
  }

  async invokeAsync(
    action: string,
    payload: BridgeTypedValue,
    context: BridgeCallContext,
  ): Promise<BridgeTypedValue> {
    if (!context.isActive()) {
      throw new Error("Audio session is no longer active");
    }
    if (action !== "update") {
      throw new Error(`Unsupported audio action: ${action}`);
    }
    const request = expectBridgeRequestType(
      payload,
      this.id,
      action,
      UPDATE_REQUEST_TYPE,
    ) as UpdateRequest;
    if (
      typeof request.player !== "string" ||
      request.player.length === 0 ||
      !Number.isFinite(request.volume) ||
      request.volume < 0 ||
      request.volume > 1 ||
      (request.sourceFd !== undefined &&
        (!Number.isInteger(request.sourceFd) || request.sourceFd < 0 || !request.replace)) ||
      (request.release && (request.sourceFd !== undefined || request.play))
    ) {
      throw new Error("Invalid media-player update");
    }
    const playerKey = request.player;
    let session = this.sessions.get(playerKey);
    if (request.replace || request.release) {
      // Duplicate before any await or acknowledgement. Rust retains its source
      // descriptor until this call returns; the pipeline keeps this own handle.
      let source: fs.File | undefined;
      if (request.sourceFd !== undefined) {
        try {
          source = fs.dup(request.sourceFd);
        } catch (error) {
          throw new Error(`Failed to duplicate audio source descriptor: ${String(error)}`);
        }
      }
      const closingSession = session;
      const closing = closingSession?.close() ?? Promise.resolve();
      session = undefined;
      if (source !== undefined) {
        const created = new PlayerSession(
          source,
          (message: string): void => {
            if (request.reportErrors) {
              hilog.warn(
                DOMAIN,
                "Audio",
                "player=%{public}s source=%{public}s error=%{public}s",
                playerKey,
                request.label,
                message,
              );
            }
          },
          (failedSession: PlayerSession, closeTask: Promise<void>): void => {
            const cleanup = closeTask.finally((): void => {
              if (this.sessions.get(playerKey) === failedSession) {
                this.sessions.delete(playerKey);
              }
            });
            this.trackRetiring(cleanup);
          },
        );
        session = created;
        this.sessions.set(playerKey, created);
        this.trackRetiring(closing);
        created.begin(closing);
      } else if (closingSession !== undefined) {
        // Keep the closing session addressable by player key until its idempotent close
        // settles so concurrent release or replace calls observe the active close barrier.
        const cleanup = closing.finally((): void => {
          if (this.sessions.get(playerKey) === closingSession) {
            this.sessions.delete(playerKey);
          }
        });
        this.trackRetiring(cleanup);
        await cleanup;
      }
    }
    session?.update(request.volume, request.play);
    if (!context.isActive()) {
      throw new Error("Audio session is no longer active");
    }
    return { typeName: UPDATE_RESPONSE_TYPE, value: new BridgeAcknowledgement(true) };
  }

  override async onDispose(): Promise<void> {
    const closing: Promise<void>[] = [];
    this.sessions.forEach((session: PlayerSession): void => {
      closing.push(session.close());
    });
    this.sessions.clear();
    this.retiring.forEach((task: Promise<void>): void => {
      closing.push(task);
    });
    await Promise.all(closing);
  }
}
