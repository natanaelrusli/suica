import { randomBytes } from "node:crypto";
import {
  existsSync,
  mkdirSync,
  readFileSync,
  readdirSync,
  renameSync,
  rmSync,
  writeFileSync,
} from "node:fs";
import { dirname, join } from "node:path";
import { z } from "zod";

/** Meetings are folders beside the state database, so they need no schema change. */

export const MEETING_STATUSES = [
  "recording",
  "queued",
  "transcribing",
  "summarizing",
  "ready",
  "failed",
] as const;
export type MeetingStatus = (typeof MEETING_STATUSES)[number];

export const MEETING_LANGUAGES = ["id", "en", "auto"] as const;
export type MeetingLanguage = (typeof MEETING_LANGUAGES)[number];

export const meetingInputSchema = z.object({
  title: z.string().trim().min(1).max(200),
  participants: z.string().trim().max(1000),
  language: z.enum(MEETING_LANGUAGES),
});
export type MeetingInput = z.infer<typeof meetingInputSchema>;

const meetingSchema = meetingInputSchema.extend({
  version: z.literal(1),
  id: z.string(),
  createdAt: z.number(),
  updatedAt: z.number(),
  /** Null until the recording is transcribed. */
  durationSeconds: z.number().nullable(),
  status: z.enum(MEETING_STATUSES),
  /** Why it failed, for the Owner; empty otherwise. */
  detail: z.string(),
});
export type Meeting = Readonly<z.infer<typeof meetingSchema>>;

export type MeetingText = "transcript.txt" | "minutes.md";
export type MeetingFile = MeetingText | "audio.caf" | "audio.wav";

export interface MeetingStore {
  create(input: MeetingInput, now: number): Meeting;
  /** Newest first; a folder that cannot be read is left out. */
  list(): Meeting[];
  show(id: string): Meeting | undefined;
  /** Undefined once the meeting is deleted: it is never brought back. */
  update(
    id: string,
    change: Partial<Pick<Meeting, "status" | "detail" | "durationSeconds">>,
    now: number,
  ): Meeting | undefined;
  remove(id: string): boolean;
  path(id: string, file: MeetingFile): string;
  read(id: string, file: MeetingText): string | null;
  write(id: string, file: MeetingText, text: string): void;
}

const ID = /^\d{8}-\d{6}-[0-9a-f]{4}$/;
const META = "meeting.json";

export function createMeetingStore(statePath: string): MeetingStore {
  const root = join(dirname(statePath), "meetings");

  /** The id becomes a path, so anything but an id Suica made is refused. */
  const folder = (id: string): string => {
    if (!ID.test(id)) throw new Error("not a meeting id");
    return join(root, id);
  };
  const writeFile = (id: string, name: string, text: string): void => {
    const target = join(folder(id), name);
    const temporary = `${target}.${String(process.pid)}.tmp`;
    writeFileSync(temporary, text, { mode: 0o600 });
    renameSync(temporary, target);
  };
  const show = (id: string): Meeting | undefined => {
    if (!ID.test(id)) return undefined;
    try {
      const raw: unknown = JSON.parse(readFileSync(join(folder(id), META), "utf8"));
      const parsed = meetingSchema.safeParse(raw);
      return parsed.success && parsed.data.id === id ? parsed.data : undefined;
    } catch {
      return undefined;
    }
  };

  return {
    show,
    create(input, now) {
      const stamp = new Date(now).toISOString().replace(/[-:]/g, "").replace("T", "-").slice(0, 15);
      const id = `${stamp}-${randomBytes(2).toString("hex")}`;
      const meeting: Meeting = {
        version: 1,
        id,
        ...input,
        createdAt: now,
        updatedAt: now,
        durationSeconds: null,
        status: "recording",
        detail: "",
      };
      mkdirSync(root, { recursive: true, mode: 0o700 });
      mkdirSync(folder(id), { mode: 0o700 });
      writeFile(id, META, JSON.stringify(meeting));
      return meeting;
    },
    list() {
      if (!existsSync(root)) return [];
      return readdirSync(root)
        .map(show)
        .filter((meeting) => meeting !== undefined)
        .sort((a, b) => b.createdAt - a.createdAt);
    },
    update(id, change, now) {
      const meeting = show(id);
      if (meeting === undefined) return undefined;
      const updated = { ...meeting, ...change, updatedAt: now };
      writeFile(id, META, JSON.stringify(updated));
      return updated;
    },
    remove(id) {
      if (show(id) === undefined) return false;
      rmSync(folder(id), { recursive: true, force: true });
      return true;
    },
    path: (id, file) => join(folder(id), file),
    read(id, file) {
      try {
        return readFileSync(join(folder(id), file), "utf8");
      } catch {
        return null;
      }
    },
    write: writeFile,
  };
}
