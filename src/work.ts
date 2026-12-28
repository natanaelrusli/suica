import { basename, resolve } from "node:path";
import type { Exec } from "./exec.ts";
import { clean } from "./format.ts";

/** A checkout with work that is only on this Mac. */
export interface UnfinishedJson {
  readonly path: string;
  /** Null while no branch is checked out. */
  readonly branch: string | null;
  /** Files with changes that are not committed, new ones included. */
  readonly changed: number;
  /** Commits that are on no remote branch; null for a repository without a remote. */
  readonly unpushed: number | null;
  /** `gone`: the branch was pushed and its remote branch is deleted, so it is probably merged. */
  readonly upstream: "tracked" | "none" | "gone";
  /** Epoch milliseconds of the last commit; null before the first. */
  readonly lastCommitAt: number | null;
}

/** The document `suica work list <repo>... --json` prints; see contracts/work.v1.json. */
export interface WorkJson {
  readonly version: 1;
  /** Newest commit first; checkouts whose remote branch is gone and that have no changes come last. */
  readonly checkouts: readonly UnfinishedJson[];
  /** How many checkouts were looked at. */
  readonly scanned: number;
  /** The folders Git could not read. */
  readonly failed: readonly string[];
}

/** The document `suica work standup <repo>... --json` prints; see contracts/standup.v1.json. */
export interface StandupJson {
  readonly version: 1;
  /** Epoch milliseconds: the start of the last working day. */
  readonly since: number;
  /** A draft in Markdown, for the Owner to edit. */
  readonly text: string;
}

const GIT_TIMEOUT_MS = 20_000;
const PARALLEL = 8;
const MAX_LINES = 8;

/** Runs `work` on each item, at most `PARALLEL` at once, and keeps the order. */
async function eachOf<T, R>(items: readonly T[], work: (item: T) => Promise<R>): Promise<R[]> {
  const out: R[] = [];
  let next = 0;
  const worker = async (): Promise<void> => {
    while (next < items.length) {
      const index = next++;
      out[index] = await work(items[index] as T);
    }
  };
  await Promise.all(Array.from({ length: PARALLEL }, worker));
  return out;
}

async function git(exec: Exec, cwd: string, ...args: string[]): Promise<string> {
  // Without locks, a scan never gets in the way of the Owner's own git commands.
  const { stdout } = await exec("git", ["--no-optional-locks", ...args], {
    cwd,
    timeoutMs: GIT_TIMEOUT_MS,
  });
  return stdout;
}

/** Each checkout of the repositories once, linked worktrees included, and the folders that could not be read. */
async function checkoutsOf(
  exec: Exec,
  repos: readonly string[],
): Promise<{ paths: string[]; failed: string[] }> {
  const failed: string[] = [];
  const paths = new Set<string>();
  const lists = await eachOf(repos, async (repo) => {
    try {
      return await git(exec, resolve(repo), "worktree", "list", "--porcelain", "-z");
    } catch {
      failed.push(repo);
      return "";
    }
  });
  for (const list of lists) {
    // One block per worktree, with an empty field between them.
    for (const block of list.split("\0\0")) {
      const fields = block.split("\0");
      const path = fields.find((field) => field.startsWith("worktree "))?.slice(9);
      const folderless = fields.some((field) => field === "bare" || /^prunable\b/.test(field));
      if (path !== undefined && !folderless) paths.add(path);
    }
  }
  return { paths: [...paths], failed };
}

async function inspect(exec: Exec, path: string): Promise<UnfinishedJson> {
  const [status, remotes] = await Promise.all([
    git(exec, path, "status", "--porcelain=v2", "--branch"),
    git(exec, path, "remote"),
  ]);
  const lines = status.split("\n").filter((line) => line !== "");
  const header = (name: string): string | undefined =>
    lines.find((line) => line.startsWith(`# branch.${name} `))?.slice(`# branch.${name} `.length);
  const born = header("oid") !== "(initial)";
  const head = header("head");
  const [unpushed, committed] = born
    ? await Promise.all([
        remotes.trim() === ""
          ? null
          : git(exec, path, "rev-list", "--count", "HEAD", "--not", "--remotes").then(Number),
        git(exec, path, "log", "-1", "--format=%ct").then((text) => Number(text) * 1000),
      ])
    : [0, null];
  return {
    path,
    branch: head === undefined || head === "(detached)" ? null : head,
    changed: lines.filter((line) => !line.startsWith("# ")).length,
    unpushed,
    // Git counts ahead and behind only while the remote branch is there.
    upstream:
      header("upstream") === undefined ? "none" : header("ab") === undefined ? "gone" : "tracked",
    lastCommitAt: committed,
  };
}

/** Which checkouts hold work that is on no remote. Reads only; it does not fetch. */
export async function unfinishedWork(exec: Exec, repos: readonly string[]): Promise<WorkJson> {
  const { paths, failed } = await checkoutsOf(exec, repos);
  const seen = await eachOf(paths, async (path) => {
    try {
      return await inspect(exec, path);
    } catch {
      failed.push(path);
      return undefined;
    }
  });
  const probablyMerged = (row: UnfinishedJson): boolean =>
    row.upstream === "gone" && row.changed === 0;
  const checkouts = seen
    .filter((row) => row !== undefined)
    .filter((row) => row.changed > 0 || (row.unpushed ?? 0) > 0)
    .sort(
      (a, b) =>
        Number(probablyMerged(a)) - Number(probablyMerged(b)) ||
        (b.lastCommitAt ?? 0) - (a.lastCommitAt ?? 0),
    );
  return { version: 1, checkouts, scanned: paths.length, failed };
}

/** Midnight at the start of the last working day before `now`: on a Monday, that of Friday. */
export function lastWorkingDay(now: number): number {
  const day = new Date(now);
  day.setHours(0, 0, 0, 0);
  do day.setDate(day.getDate() - 1);
  while (day.getDay() === 0 || day.getDay() === 6);
  return day.getTime();
}

/** What Suica itself knows for the draft, next to the commits. */
export interface StandupFacts {
  /** The MRs the Owner reviewed, by title or else by key. */
  readonly reviewed: readonly string[];
  /** The Owner's MRs that got their first approval. */
  readonly approved: readonly string[];
  /** How many open MRs still wait for the Owner's review. */
  readonly toReview: number;
}

const section = (title: string, lines: readonly string[]): string[] =>
  lines.length === 0
    ? []
    : [
        `**${title}**`,
        ...lines.slice(0, MAX_LINES).map((line) => `- ${line}`),
        ...(lines.length > MAX_LINES ? [`- and ${lines.length - MAX_LINES} more`] : []),
        "",
      ];

/** The first three, and how many more. */
const few = (items: readonly string[]): string =>
  [
    ...items.slice(0, 3).map((item) => clean(item, 100)),
    ...(items.length > 3 ? [`and ${items.length - 3} more`] : []),
  ].join("; ");

/** A line such as "Reviewed 4 MRs: …"; none without MRs. */
const mrs = (what: string, titles: readonly string[]): string[] =>
  titles.length === 0
    ? []
    : [`${what} ${titles.length} MR${titles.length === 1 ? "" : "s"}: ${few(titles)}`];

/** The Owner's commits since `since`, one line per repository. */
async function commitLines(exec: Exec, repos: readonly string[], since: number): Promise<string[]> {
  const lines = await eachOf(repos, async (repo) => {
    try {
      const cwd = resolve(repo);
      const email = (await git(exec, cwd, "config", "user.email")).trim();
      if (email === "") return undefined;
      const [log, common] = await Promise.all([
        git(
          exec,
          cwd,
          "log",
          "--branches",
          "--no-merges",
          "--fixed-strings",
          `--author=<${email}>`,
          `--since=${new Date(since).toISOString()}`,
          "--format=%at %s",
        ),
        git(exec, cwd, "rev-parse", "--path-format=absolute", "--git-common-dir"),
      ]);
      // A rebase commits old work again, so the date it was written counts. The same change on two
      // branches is one piece of work.
      const commits = log.split("\n").flatMap((line) => {
        const [, written, subject] = /^(\d+) (.*)$/.exec(line) ?? [];
        const at = Number(written) * 1000;
        return subject !== undefined && at >= since ? [{ at, subject }] : [];
      });
      const newestFirst = commits.sort((a, b) => b.at - a.at);
      const subjects = new Set(newestFirst.map((commit) => commit.subject));
      if (subjects.size === 0) return undefined;
      return `${basename(common.trim().replace(/\/?\.git$/, ""))}: ${few([...subjects])}`;
    } catch {
      return undefined;
    }
  });
  // Two saved folders of one repository give the same line.
  return [...new Set(lines.filter((line) => line !== undefined))];
}

/** A daily standup draft: what was done since the last working day, and what waits. */
export async function standupDraft(
  exec: Exec,
  repos: readonly string[],
  facts: StandupFacts,
  work: WorkJson,
  since: number,
): Promise<StandupJson> {
  const done = [
    ...(await commitLines(exec, repos, since)),
    ...mrs("Reviewed", facts.reviewed),
    ...mrs("Got a first approval on", facts.approved),
  ];
  const open = work.checkouts
    .filter((row) => row.branch !== null && row.upstream !== "gone")
    .filter((row) => (row.lastCommitAt ?? 0) >= since)
    .map((row) => `Finish ${row.branch} in ${basename(row.path)}`);
  const waiting =
    facts.toReview === 0
      ? []
      : [`Review ${facts.toReview} open MR${facts.toReview === 1 ? "" : "s"}`];
  const text = [
    ...section("Done", done.length === 0 ? ["Nothing recorded"] : done),
    ...section("Next", [...open, ...waiting]),
  ]
    .join("\n")
    .trimEnd();
  return { version: 1, since, text };
}
