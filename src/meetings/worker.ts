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
  /** Queues the meetings again that a restart cut off; returns how many. */
  recover(): number;
  tick(): void;
  idle(): Promise<void>;
}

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
      // A shutdown leaves the status as it is: `recover` queues the meeting at the next start.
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

  const tick = (): void => {
    if (running !== undefined || deps.signal?.aborted === true) return;
    const next = store
      .list()
      .filter((meeting) => meeting.status === "queued")
      .at(-1);
    if (next === undefined) return;
    running = run(next).then(
      () => {
        running = undefined;
        tick();
      },
      (error: unknown) => {
        // Only the disk can fail here. The next tick tries again: going on at once could spin.
        running = undefined;
        log.error("meeting crashed", {
          id: next.id,
          reason: error instanceof Error ? error.name : "unknown",
        });
      },
    );
  };

  return {
    tick,
    recover() {
      const cut = store
        .list()
        .filter(({ status }) => status === "transcribing" || status === "summarizing");
      for (const { id } of cut) store.update(id, { status: "queued" }, deps.now());
      return cut.length;
    },
    async idle() {
      while (running !== undefined) await running;
    },
  };
}
