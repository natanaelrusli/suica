import { mkdirSync, mkdtempSync, readFileSync, rmSync } from "node:fs";
import { tmpdir } from "node:os";
import { join } from "node:path";
import { DatabaseSync } from "node:sqlite";
import { afterEach, beforeEach, describe, expect, it } from "vitest";
import { collectAttention } from "../src/office/attention.ts";
import type { AttentionJson } from "../src/office/attention.ts";
import { NOW, fakeProbe, put } from "./office-builders.ts";

let home: string;
beforeEach(() => {
  home = mkdtempSync(join(tmpdir(), "suica-attention-"));
});
afterEach(() => {
  rmSync(home, { recursive: true, force: true });
});

const iso = (ago: number): string => new Date(NOW - ago).toISOString();

/** The columns of T3 Code's tables that Suica reads. */
function t3(): DatabaseSync {
  mkdirSync(join(home, ".t3", "userdata"), { recursive: true });
  const db = new DatabaseSync(join(home, ".t3", "userdata", "statev2.sqlite"));
  db.exec(`
    CREATE TABLE orchestration_v2_projection_threads (thread_id TEXT, title TEXT, archived_at TEXT, deleted_at TEXT, payload_json TEXT);
    CREATE TABLE orchestration_v2_projection_runs (thread_id TEXT, ordinal INTEGER, status TEXT, completed_at TEXT);
    CREATE TABLE orchestration_v2_projection_runtime_requests (thread_id TEXT, node_id TEXT, kind TEXT, status TEXT, created_at TEXT);
    CREATE TABLE orchestration_v2_projection_turn_items (node_id TEXT, type TEXT, payload_json TEXT);
    CREATE TABLE orchestration_v2_projection_provider_threads (payload_json TEXT);`);
  return db;
}

function thread(db: DatabaseSync, id: string, title: string, parent: string | null = null): void {
  db.prepare("INSERT INTO orchestration_v2_projection_threads VALUES (?, ?, NULL, NULL, ?)").run(
    id,
    title,
    JSON.stringify({ lineage: { relationshipToParent: parent } }),
  );
}
function run(db: DatabaseSync, id: string, ordinal: number, status: string, ago?: number): void {
  db.prepare("INSERT INTO orchestration_v2_projection_runs VALUES (?, ?, ?, ?)").run(
    id,
    ordinal,
    status,
    ago === undefined ? null : iso(ago),
  );
}
function request(
  db: DatabaseSync,
  id: string,
  kind: string,
  status: string,
  ago: number,
  payload: unknown,
): void {
  db.prepare("INSERT INTO orchestration_v2_projection_runtime_requests VALUES (?, ?, ?, ?, ?)").run(
    id,
    `n-${id}-${status}`,
    kind,
    status,
    iso(ago),
  );
  db.prepare("INSERT INTO orchestration_v2_projection_turn_items VALUES (?, ?, ?)").run(
    `n-${id}-${status}`,
    kind === "command" ? "approval_request" : "user_input_request",
    JSON.stringify(payload),
  );
}
const session = (pid: number, sessionId: string, status: string, cwd = "/work/kinsen"): void => {
  put(
    join(home, ".claude", "sessions", `${pid}.json`),
    JSON.stringify({ pid, sessionId, cwd, status, updatedAt: NOW - 10_000 }),
  );
};
const claudeJson = (utilization: unknown): void => {
  put(
    join(home, ".claude.json"),
    JSON.stringify({ cachedUsageUtilization: { fetchedAtMs: NOW - 100_000, utilization } }),
  );
};

describe("collectAttention", () => {
  it("matches the golden contract file", () => {
    const db = t3();
    thread(db, "t-ask", "Seed the test site");
    thread(db, "t-run", "Notch panel", "subagent");
    thread(db, "t-bad", "Broken one");
    thread(db, "t-done", "Fix the pipeline");
    thread(db, "t-sub", "A subagent", "subagent");
    thread(db, "t-old", "Finished long ago");
    thread(db, "t-again", "Went on working");
    request(db, "t-ask", "user_input", "pending", 600_000, {
      questions: [{ question: "May I add\n120 employees?" }],
    });
    request(db, "t-run", "command", "pending", 60_000, { prompt: "git reset --hard main" });
    request(db, "t-done", "command", "resolved", 60_000, { prompt: "ls" });
    run(db, "t-bad", 1, "failed", 50_000);
    run(db, "t-done", 1, "completed", 900_000);
    run(db, "t-done", 2, "completed", 300_000);
    run(db, "t-sub", 1, "completed", 1_000);
    run(db, "t-old", 1, "completed", 3_600_000);
    run(db, "t-again", 1, "completed", 1_000);
    run(db, "t-again", 2, "running");
    // T3 Code runs this Claude session and reports its request itself.
    db.prepare("INSERT INTO orchestration_v2_projection_provider_threads VALUES (?)").run(
      JSON.stringify({ nativeThreadRef: { nativeId: "c-hosted" } }),
    );
    db.close();
    session(1, "c-hosted", "waiting");
    session(2, "c-own", "waiting");
    session(3, "c-busy", "busy");
    session(4, "c-dead", "waiting");
    claudeJson({
      five_hour: { utilization: 29, resets_at: iso(-10_000_000) },
      seven_day: { utilization: 84.6, resets_at: iso(-350_000_000) },
    });
    const golden = JSON.parse(readFileSync("contracts/attention.v1.json", "utf8")) as AttentionJson;
    expect(collectAttention(fakeProbe({ home, alive: [1, 2, 3] }))).toEqual(golden);
  });

  it("is empty on a Mac without T3 Code or Claude Code", () => {
    expect(collectAttention(fakeProbe({ home }))).toEqual({
      version: 1,
      generatedAt: NOW,
      t3Readable: true,
      waiting: [],
      finished: [],
      limits: [],
      limitsAt: null,
    });
  });

  it("says so when T3 Code's database has changed, and still lists Claude's own sessions", () => {
    mkdirSync(join(home, ".t3", "userdata"), { recursive: true });
    new DatabaseSync(join(home, ".t3", "userdata", "statev2.sqlite")).close();
    session(2, "c-own", "waiting");
    const found = collectAttention(fakeProbe({ home, alive: [2] }));
    expect(found.t3Readable).toBe(false);
    expect(found.waiting.map((each) => each.id)).toEqual(["c-own"]);
  });

  it("leaves out a limit whose window has reset since it was read", () => {
    claudeJson({
      five_hour: { utilization: 90, resets_at: iso(1_000) },
      seven_day: { utilization: 6, resets_at: iso(-1_000) },
    });
    const { limits } = collectAttention(fakeProbe({ home }));
    expect(limits.map((limit) => limit.window)).toEqual(["seven_day"]);
  });
});
