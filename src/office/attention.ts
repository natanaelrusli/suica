import { existsSync, readFileSync } from "node:fs";
import { basename, join } from "node:path";
import { DatabaseSync } from "node:sqlite";
import { clean } from "../format.ts";
import { mapStatus, readSessionFiles } from "./claude.ts";
import { asRecord, claudeTitle } from "./transcript.ts";
import type { Probe } from "./types.ts";

/** A Session that stands still until the Owner answers. */
export interface WaitingJson {
  readonly id: string;
  /** t3 for a thread of T3 Code, claude for Claude Code on its own. */
  readonly source: "t3" | "claude";
  readonly title: string;
  readonly kind: "approval" | "question";
  /** What it asks: the command to approve or the question, on one line; empty when unknown. */
  readonly detail: string;
  /** Epoch milliseconds. */
  readonly since: number;
}

/** A T3 Code thread whose last turn just ended. */
export interface FinishedJson {
  readonly id: string;
  readonly title: string;
  readonly failed: boolean;
  /** Epoch milliseconds. */
  readonly at: number;
}

/** One of Claude's usage windows. */
export interface LimitJson {
  readonly window: "five_hour" | "seven_day";
  /** 0 to 100. */
  readonly percent: number;
  /** Epoch milliseconds. */
  readonly resetsAt: number;
}

/** The document `suica office attention --json` prints; see contracts/attention.v1.json. */
export interface AttentionJson {
  readonly version: 1;
  /** Epoch milliseconds. */
  readonly generatedAt: number;
  /** False when T3 Code is there but its database could not be read, so waiting threads may be missing. */
  readonly t3Readable: boolean;
  /** Longest wait first. */
  readonly waiting: readonly WaitingJson[];
  /** Newest first, at most 5, from the last 15 minutes. */
  readonly finished: readonly FinishedJson[];
  readonly limits: readonly LimitJson[];
  /** When Claude Code last read the limits; null when it never did. */
  readonly limitsAt: number | null;
}

const FINISHED_WINDOW_MS = 15 * 60_000;
const MAX_FINISHED = 5;
const TITLE_MAX = 80;
const DETAIL_MAX = 160;
const T3_TIMEOUT_MS = 500;

// T3 Code's own tables: undocumented, so a change there makes `t3Readable` false instead of failing.
const WAITING_SQL = `
SELECT r.thread_id, r.kind, r.created_at, t.title,
  (SELECT coalesce(json_extract(i.payload_json, '$.questions[0].question'),
                   json_extract(i.payload_json, '$.prompt'))
     FROM orchestration_v2_projection_turn_items i
    WHERE i.node_id = r.node_id AND i.type IN ('approval_request', 'user_input_request')
    LIMIT 1) AS detail
FROM orchestration_v2_projection_runtime_requests r
JOIN orchestration_v2_projection_threads t ON t.thread_id = r.thread_id
WHERE r.status = 'pending' AND t.archived_at IS NULL AND t.deleted_at IS NULL
ORDER BY r.created_at`;
/** The last turn of each thread the Owner started; a subagent's end is not news. */
const FINISHED_SQL = `
SELECT r.thread_id, t.title, r.status, r.completed_at
FROM orchestration_v2_projection_runs r
JOIN orchestration_v2_projection_threads t ON t.thread_id = r.thread_id
WHERE r.completed_at > ? AND r.status IN ('completed', 'failed')
  AND t.archived_at IS NULL AND t.deleted_at IS NULL
  AND json_extract(t.payload_json, '$.lineage.relationshipToParent') IS NOT 'subagent'
  AND r.ordinal = (SELECT max(o.ordinal) FROM orchestration_v2_projection_runs o WHERE o.thread_id = r.thread_id)
ORDER BY r.completed_at DESC LIMIT ${MAX_FINISHED}`;
const KNOWN_SESSION_SQL = `
SELECT 1 FROM orchestration_v2_projection_provider_threads
WHERE json_extract(payload_json, '$.nativeThreadRef.nativeId') = ? LIMIT 1`;

const line = (value: unknown, max: number): string =>
  typeof value === "string" ? clean(value, max) : "";

interface T3Reading {
  readonly waiting: readonly WaitingJson[];
  readonly finished: readonly FinishedJson[];
  /** Of the given Claude sessions, those T3 Code runs: it reports their requests itself. */
  readonly hosted: ReadonlySet<string>;
}

function readT3(path: string, now: number, sessions: readonly string[]): T3Reading {
  // Read-only: the database belongs to another app.
  const db = new DatabaseSync(path, { readOnly: true, timeout: T3_TIMEOUT_MS });
  try {
    const waiting = db
      .prepare(WAITING_SQL)
      .all()
      .map((row): WaitingJson => ({
        id: String(row["thread_id"]),
        source: "t3",
        title: line(row["title"], TITLE_MAX),
        kind: row["kind"] === "user_input" ? "question" : "approval",
        detail: line(row["detail"], DETAIL_MAX),
        since: Date.parse(String(row["created_at"])) || now,
      }));
    const finished = db
      .prepare(FINISHED_SQL)
      .all(new Date(now - FINISHED_WINDOW_MS).toISOString())
      .map((row): FinishedJson => ({
        id: String(row["thread_id"]),
        title: line(row["title"], TITLE_MAX),
        failed: row["status"] === "failed",
        at: Date.parse(String(row["completed_at"])) || now,
      }));
    const known = db.prepare(KNOWN_SESSION_SQL);
    return { waiting, finished, hosted: new Set(sessions.filter((id) => known.get(id))) };
  } finally {
    db.close();
  }
}

/** Claude Code sessions that wait for a permission or an answer, by their own session files. */
function waitingClaude(probe: Probe): WaitingJson[] {
  const found: WaitingJson[] = [];
  for (const [pid, file] of readSessionFiles(probe.home)) {
    const { sessionId, cwd } = file;
    if (typeof sessionId !== "string" || typeof cwd !== "string") continue;
    if (mapStatus(file["status"]) !== "waiting" || !probe.pidAlive(pid)) continue;
    found.push({
      id: sessionId,
      source: "claude",
      title: claudeTitle(undefined, file["name"]) ?? basename(cwd),
      kind: "approval",
      detail: "",
      since: Math.floor(Number(file["updatedAt"]) || probe.now),
    });
  }
  return found;
}

/** Claude Code keeps the limits it last read in `~/.claude.json`; a window that has reset since says nothing. */
function readLimits(home: string, now: number): Pick<AttentionJson, "limits" | "limitsAt"> {
  let cached: Record<string, unknown> | undefined;
  try {
    const file = asRecord(JSON.parse(readFileSync(join(home, ".claude.json"), "utf8")));
    cached = asRecord(file?.["cachedUsageUtilization"]);
  } catch {
    // No Claude Code, or a file it is writing right now.
  }
  const windows = asRecord(cached?.["utilization"]);
  const limits = (["five_hour", "seven_day"] as const).flatMap((window): LimitJson[] => {
    const entry = asRecord(windows?.[window]);
    const percent = entry?.["utilization"];
    const resetsAt = Date.parse(String(entry?.["resets_at"]));
    if (typeof percent !== "number" || !(resetsAt > now)) return [];
    return [{ window, percent: Math.min(100, Math.max(0, Math.round(percent))), resetsAt }];
  });
  const at = cached?.["fetchedAtMs"];
  return { limits, limitsAt: typeof at === "number" ? Math.floor(at) : null };
}

/** What the Coding Agents of this Mac want the Owner to know now: who waits, who finished, what is left to use. */
export function collectAttention(probe: Probe): AttentionJson {
  const claude = waitingClaude(probe);
  const path = join(probe.home, ".t3", "userdata", "statev2.sqlite");
  let t3: T3Reading = { waiting: [], finished: [], hosted: new Set() };
  let t3Readable = true;
  if (existsSync(path)) {
    try {
      t3 = readT3(
        path,
        probe.now,
        claude.map((session) => session.id),
      );
    } catch {
      t3Readable = false;
    }
  }
  const own = claude.filter((session) => !t3.hosted.has(session.id));
  return {
    version: 1,
    generatedAt: probe.now,
    t3Readable,
    waiting: [...t3.waiting, ...own].sort((a, b) => a.since - b.since),
    finished: t3.finished,
    ...readLimits(probe.home, probe.now),
  };
}
