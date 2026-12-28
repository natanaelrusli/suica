import { chmodSync, statSync } from "node:fs";
import { dirname, join } from "node:path";
import { defaultConfigPath, defaultStatePath, loadConfig } from "../config.ts";
import { defaultExec } from "../exec.ts";
import { errorMessage } from "../util.ts";
import { downloadModels, engineStatus } from "./engine.ts";
import { createMeetingStore, meetingInputSchema } from "./store.ts";
import type { Meeting, MeetingStore } from "./store.ts";

type Reply = { readonly status: string } & Readonly<Record<string, unknown>>;

const bad = (message: string): Reply => ({ status: "bad-request", message });
const NOT_FOUND: Reply = { status: "not-found", message: "meeting not found" };

function hasAudio(path: string): boolean {
  try {
    return statSync(path).size > 0;
  } catch {
    return false;
  }
}

function create(store: MeetingStore, body: string | undefined): Reply {
  let raw: unknown;
  try {
    raw = JSON.parse(body ?? "");
  } catch {
    return bad("expected a JSON object on stdin");
  }
  const input = meetingInputSchema.safeParse(raw);
  if (!input.success) return bad("title, participants or language is not valid");
  const meeting = store.create(input.data, Date.now());
  return { status: "ok", meeting, audioPath: store.path(meeting.id, "audio.caf") };
}

function queue(store: MeetingStore, meeting: Meeting): Reply {
  const queued = store.update(meeting.id, { status: "queued", detail: "" }, Date.now());
  return queued === undefined ? NOT_FOUND : { status: "ok", meeting: queued };
}

function act(store: MeetingStore, action: string, meeting: Meeting): Reply {
  const { id, status } = meeting;
  const audio = store.path(id, "audio.caf");
  switch (action) {
    case "show":
      return {
        status: "ok",
        meeting,
        transcript: store.read(id, "transcript.txt"),
        minutes: store.read(id, "minutes.md"),
        folder: dirname(audio),
      };
    case "finish":
      if (status !== "recording") return bad("this meeting is not being recorded");
      if (!hasAudio(audio)) return { status: "no-audio" };
      chmodSync(audio, 0o600);
      return queue(store, meeting);
    case "retry":
      if (status !== "failed" && status !== "ready") return bad("this meeting is not finished");
      return queue(store, meeting);
    default:
      if (status === "transcribing" || status === "summarizing") {
        return bad("wait until the agent is done with this meeting");
      }
      store.remove(id);
      return { status: "ok" };
  }
}

async function engine(dir: string, download: boolean): Promise<Reply> {
  try {
    if (download) await downloadModels(dir, defaultExec);
    return { status: "ok", engine: engineStatus(dir) };
  } catch (error) {
    return { status: "error", message: errorMessage(error) };
  }
}

/** `suica meetings … --json`; undefined for a command it does not know. */
export async function meetingsCommand(
  argv: readonly string[],
  readStdin: () => Promise<string | undefined>,
): Promise<number | undefined> {
  const [, action, id] = argv;
  if (action === undefined || argv.at(-1) !== "--json") return undefined;
  const statePath = loadConfig(defaultConfigPath()).statePath ?? defaultStatePath();
  const store = createMeetingStore(statePath);
  let reply: Reply;
  if (argv.length === 3 && action === "create") reply = create(store, await readStdin());
  else if (argv.length === 3 && action === "list") {
    reply = { status: "ok", meetings: store.list() };
  } else if (argv.length === 3 && (action === "engine" || action === "download")) {
    reply = await engine(join(dirname(statePath), "whisper"), action === "download");
  } else if (
    argv.length === 4 &&
    id !== undefined &&
    ["show", "finish", "retry", "delete"].includes(action)
  ) {
    const meeting = store.show(id);
    reply = meeting === undefined ? NOT_FOUND : act(store, action, meeting);
  } else return undefined;
  process.stdout.write(`${JSON.stringify(reply)}\n`);
  return reply.status === "ok" ? 0 : 1;
}
