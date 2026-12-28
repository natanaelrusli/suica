import { spawnSync } from "node:child_process";
import {
  existsSync,
  mkdirSync,
  mkdtempSync,
  readFileSync,
  rmSync,
  statSync,
  writeFileSync,
} from "node:fs";
import { tmpdir } from "node:os";
import { dirname, join } from "node:path";
import { afterEach, beforeEach, describe, expect, it } from "vitest";
import { createMeetingStore } from "../src/meetings/store.ts";
import type { MeetingStore } from "../src/meetings/store.ts";

const CLI_TIMEOUT_MS = 40_000;
const INPUT = { title: "Sprint planning", participants: "Budi, Siti", language: "id" } as const;

let directory: string;
let statePath: string;
let store: MeetingStore;

beforeEach(() => {
  directory = mkdtempSync(join(tmpdir(), "suica-meetings-"));
  statePath = join(directory, "state.db");
  store = createMeetingStore(statePath);
});
afterEach(() => rmSync(directory, { recursive: true, force: true }));

function cli(args: string[], input?: unknown): Record<string, unknown> {
  const configPath = join(directory, "config.yaml");
  writeFileSync(
    configPath,
    `gitlab:\n  hostname: gitlab.example\nstatePath: ${JSON.stringify(statePath)}\n`,
  );
  const result = spawnSync(process.execPath, ["src/cli.ts", "meetings", ...args, "--json"], {
    encoding: "utf8",
    input: input === undefined ? "" : JSON.stringify(input),
    env: { ...process.env, SUICA_CONFIG: configPath },
  });
  if (result.stdout === "") throw new Error(result.stderr);
  return JSON.parse(result.stdout) as Record<string, unknown>;
}

describe("meeting store", () => {
  it("keeps a meeting's folder and file private", () => {
    const meeting = store.create(INPUT, 1_000);
    expect(meeting).toMatchObject({ ...INPUT, status: "recording", durationSeconds: null });
    const folder = dirname(store.path(meeting.id, "audio.caf"));
    expect(statSync(folder).mode & 0o777).toBe(0o700);
    expect(statSync(join(folder, "meeting.json")).mode & 0o777).toBe(0o600);
    store.write(meeting.id, "minutes.md", "# x");
    expect(statSync(store.path(meeting.id, "minutes.md")).mode & 0o777).toBe(0o600);
    expect(store.read(meeting.id, "minutes.md")).toBe("# x");
    expect(store.read(meeting.id, "transcript.txt")).toBeNull();
  });

  it("never leaves the meetings folder", () => {
    writeFileSync(join(directory, "meeting.json"), JSON.stringify(store.create(INPUT, 1)));
    for (const id of ["../state", "..", ".", "a/b", ""]) {
      expect(store.show(id)).toBeUndefined();
      expect(store.remove(id)).toBe(false);
      expect(() => store.path(id, "audio.caf")).toThrow();
    }
  });

  it("does not bring a deleted meeting back", () => {
    const { id } = store.create(INPUT, 1);
    const folder = dirname(store.path(id, "audio.caf"));
    expect(store.remove(id)).toBe(true);
    expect(store.update(id, { status: "ready" }, 2)).toBeUndefined();
    expect(existsSync(folder)).toBe(false);
  });

  it("lists newest first and skips a broken meeting", () => {
    const old = store.create(INPUT, Date.UTC(2026, 0, 1));
    const recent = store.create(INPUT, Date.UTC(2026, 0, 2));
    const broken = join(directory, "meetings", "20260103-000000-abcd");
    mkdirSync(broken);
    writeFileSync(join(broken, "meeting.json"), "{");
    expect(store.list().map((meeting) => meeting.id)).toEqual([recent.id, old.id]);
  });
});

describe("suica meetings", () => {
  it(
    "takes a recording from create to queued, shows it and deletes it",
    () => {
      const created = cli(["create"], INPUT) as {
        status: string;
        audioPath: string;
        meeting: { id: string };
      };
      expect(created.status).toBe("ok");
      const { id } = created.meeting;
      expect(cli(["finish", id])).toMatchObject({ status: "no-audio" });
      // The recorder makes the file readable for everyone.
      writeFileSync(created.audioPath, "audio", { mode: 0o644 });
      expect(cli(["finish", id])).toMatchObject({ status: "ok", meeting: { status: "queued" } });
      expect(statSync(created.audioPath).mode & 0o777).toBe(0o600);
      expect(cli(["retry", id])).toMatchObject({ status: "bad-request" });
      store.write(id, "transcript.txt", "[00:00:00] Halo");
      expect(cli(["show", id])).toMatchObject({
        status: "ok",
        transcript: "[00:00:00] Halo",
        minutes: null,
        folder: dirname(created.audioPath),
      });
      store.update(id, { status: "transcribing" }, 2);
      expect(cli(["delete", id])).toMatchObject({ status: "bad-request" });
      store.update(id, { status: "failed", detail: "x" }, 3);
      expect(cli(["retry", id])).toMatchObject({ meeting: { status: "queued", detail: "" } });
      expect(cli(["delete", id])).toEqual({ status: "ok" });
      expect(cli(["show", id])).toMatchObject({ status: "not-found" });
      expect(cli(["list"])).toEqual({ status: "ok", meetings: [] });
    },
    CLI_TIMEOUT_MS,
  );

  it(
    "refuses a bad title or language",
    () => {
      for (const bad of [
        { ...INPUT, title: " " },
        { ...INPUT, title: "x".repeat(201) },
        { ...INPUT, participants: "x".repeat(1001) },
        { ...INPUT, language: "--help" },
      ]) {
        expect(cli(["create"], bad)).toMatchObject({ status: "bad-request" });
      }
      expect(store.list()).toEqual([]);
    },
    CLI_TIMEOUT_MS,
  );

  it("names every status and command in its contract", () => {
    const contract = readFileSync("contracts/meetings.v1.json", "utf8");
    for (const word of ["recording", "queued", "transcribing", "summarizing", "ready", "failed"]) {
      expect(contract).toContain(word);
    }
    for (const command of ["create", "list", "show", "finish", "retry", "delete"]) {
      expect(contract).toContain(`suica meetings ${command}`);
    }
  });
});
