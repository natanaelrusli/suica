import type { Logger } from "../log.ts";
import { RetryableFailure } from "../review-runner.ts";
import type { EngineStatus } from "./engine.ts";
import { TRANSCRIPT_MAX_BYTES, buildMinutesPrompt, minutesDocument } from "./minutes.ts";
import type { Meeting, MeetingStatus, MeetingStore } from "./store.ts";
import { MeetingFailure } from "./transcribe.ts";
import type { Transcript } from "./transcribe.ts";

export interface MeetingWorkerDeps {
  readonly store: MeetingStore;
  readonly engine: () => EngineStatus;
  readonly transcribe: (meeting: Meeting, cliPath: string) => Promise<Transcript>;
  /** Has the coding agent answer the prompt. */
  readonly write: (prompt: string) => Promise<string>;
  /** Holds off the Mac's idle sleep; returns how to end that. */
  readonly keepAwake: () => () => void;
  readonly now: () => number;
  readonly log: Logger;
  readonly signal?: AbortSignal;
}

export interface MeetingWorker {
  tick(): void;
  idle(): Promise<void>;
}

const AFTER_CRASH_MS = 60_000;

/** The meeting was deleted while it ran. */
class Gone extends Error {}

function failureText(error: unknown, status: MeetingStatus): string {
  if (error instanceof MeetingFailure) return error.message;
  if (status !== "summarizing") return "The recording could not be transcribed.";
  return error instanceof RetryableFailure
    ? "The transcript is saved. The agent is over its usage limit or busy: try again later."
    : "The transcript is saved, but the agent could not write the minutes.";
}

export function createMeetingWorker(deps: MeetingWorkerDeps): MeetingWorker {
  const { store, log } = deps;
  let running: Promise<void> | undefined;
  let notBefore = 0;

  /** Only the disk can fail here: wait before the next try, which may repeat an hour of work. */
  const crashed = (error: unknown): void => {
    notBefore = deps.now() + AFTER_CRASH_MS;
    log.error("meetings crashed", { reason: error instanceof Error ? error.name : "unknown" });
  };

  const run = async (queued: Meeting): Promise<void> => {
    const { id } = queued;
    let meeting = queued;
    const set = (change: Parameters<MeetingStore["update"]>[1]): void => {
      const updated = store.update(id, change, deps.now());
      if (updated === undefined) throw new Gone();
      meeting = updated;
    };
    const letSleep = deps.keepAwake();
    try {
      let transcript = store.read(id, "transcript.txt");
      if (transcript === null) {
        const { cliPath, modelReady } = deps.engine();
        if (cliPath === null || !modelReady) {
          throw new MeetingFailure("Speech recognition is not set up.");
        }
        set({ status: "transcribing" });
        const { text, durationSeconds } = await deps.transcribe(meeting, cliPath);
        set({ durationSeconds });
        store.write(id, "transcript.txt", text);
        transcript = text;
      }
      if (Buffer.byteLength(transcript) > TRANSCRIPT_MAX_BYTES) {
        throw new MeetingFailure(
          "The transcript is saved, but it is too long for the agent to summarize.",
        );
      }
      set({ status: "summarizing" });
      const body = await deps.write(buildMinutesPrompt(meeting, transcript));
      set({});
      store.write(id, "minutes.md", minutesDocument(meeting, body));
      set({ status: "ready" });
      log.info("meeting minutes ready", { id });
    } catch (error) {
      // A shutdown leaves the status as it is, and the next start goes on from there.
      if (error instanceof Gone || deps.signal?.aborted === true) return;
      store.update(
        id,
        { status: "failed", detail: failureText(error, meeting.status) },
        deps.now(),
      );
      log.warn("meeting failed", {
        id,
        step: meeting.status,
        reason: error instanceof Error ? error.constructor.name : "unknown",
      });
    } finally {
      letSleep();
    }
  };

  const next = (): Meeting | undefined => {
    try {
      // Nothing runs now and only this process runs meetings, so one that is still marked as running was cut off.
      return store
        .list()
        .filter(({ status }) => ["queued", "transcribing", "summarizing"].includes(status))
        .at(-1);
    } catch (error) {
      crashed(error);
      return undefined;
    }
  };

  const tick = (): void => {
    if (running !== undefined || deps.signal?.aborted === true || deps.now() < notBefore) return;
    const meeting = next();
    if (meeting === undefined) return;
    running = run(meeting)
      .catch(crashed)
      .finally(() => {
        running = undefined;
        tick();
      });
  };

  return {
    tick,
    async idle() {
      while (running !== undefined) await running;
    },
  };
}
