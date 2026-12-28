import { execFileSync } from "node:child_process";
import { mkdtempSync, readFileSync, realpathSync, rmSync, writeFileSync } from "node:fs";
import { tmpdir } from "node:os";
import { join } from "node:path";
import { afterEach, describe, expect, it } from "vitest";
import { defaultExec } from "../src/exec.ts";
import { lastWorkingDay, standupDraft, unfinishedWork } from "../src/work.ts";
import type { StandupJson, UnfinishedJson, WorkJson } from "../src/work.ts";

const roots: string[] = [];
afterEach(() => {
  for (const root of roots.splice(0)) rmSync(root, { recursive: true, force: true });
});

const git = (cwd: string, ...args: string[]): string =>
  execFileSync("git", args, { cwd, encoding: "utf8", stdio: ["ignore", "pipe", "ignore"] });

/** A clone named `api` with one pushed commit on main. */
function clone(): { root: string; repo: string } {
  const root = realpathSync(mkdtempSync(join(tmpdir(), "suica-work-")));
  roots.push(root);
  git(root, "init", "--bare", "-b", "main", "remote.git");
  git(root, "clone", "remote.git", "api");
  const repo = join(root, "api");
  git(repo, "config", "user.email", "me@example.com");
  git(repo, "config", "user.name", "Me");
  git(repo, "config", "commit.gpgsign", "false");
  git(repo, "checkout", "-b", "main");
  commit(repo, "First");
  git(repo, "push", "-u", "origin", "main");
  return { root, repo };
}

const commit = (repo: string, subject: string, ...args: string[]): string =>
  git(repo, "commit", "--allow-empty", "-m", subject, ...args);

const golden = <T>(name: string): T =>
  JSON.parse(readFileSync(new URL(`../contracts/${name}`, import.meta.url), "utf8")) as T;

describe("unfinishedWork", () => {
  it("leaves out a checkout with nothing to commit or push", async () => {
    const { repo } = clone();
    expect(await unfinishedWork(defaultExec, [repo])).toEqual({
      version: 1,
      checkouts: [],
      scanned: 1,
      failed: [],
    });
  });

  it("finds changed files and unpushed commits in every worktree, once each", async () => {
    const { root, repo } = clone();
    const other = join(root, "api-export");
    git(repo, "worktree", "add", "-b", "feat/export", other);
    commit(other, "Add export");
    writeFileSync(join(repo, "new.txt"), "x");
    const work = await unfinishedWork(defaultExec, [repo, other]);
    expect(work.scanned).toBe(2);
    const rows = new Map(work.checkouts.map((row) => [row.path, row]));
    expect(rows.get(repo)).toMatchObject({
      branch: "main",
      changed: 1,
      unpushed: 0,
      upstream: "tracked",
    });
    expect(rows.get(other)).toMatchObject({
      branch: "feat/export",
      changed: 0,
      unpushed: 1,
      upstream: "none",
    });
  });

  it("puts a branch whose remote branch was deleted last", async () => {
    const { root, repo } = clone();
    const merged = join(root, "merged");
    git(repo, "worktree", "add", "-b", "feat/merged", merged);
    commit(merged, "Squashed on the server", "--date=2030-01-01T00:00:00Z");
    git(merged, "push", "-u", "origin", "feat/merged");
    git(merged, "push", "origin", "--delete", "feat/merged");
    writeFileSync(join(repo, "new.txt"), "x");
    const { checkouts } = await unfinishedWork(defaultExec, [repo]);
    expect(checkouts.map((row) => [row.path, row.upstream])).toEqual([
      [repo, "tracked"],
      [merged, "gone"],
    ]);
  });

  it("does not call commits unpushed without a remote, and names folders it cannot read", async () => {
    const root = realpathSync(mkdtempSync(join(tmpdir(), "suica-work-")));
    roots.push(root);
    git(root, "init", "-b", "main");
    writeFileSync(join(root, "new.txt"), "x");
    const gone = join(root, "gone");
    const work = await unfinishedWork(defaultExec, [root, gone]);
    expect(work.failed).toEqual([gone]);
    expect(work.checkouts).toEqual([
      { path: root, branch: "main", changed: 1, unpushed: 0, upstream: "none", lastCommitAt: null },
    ]);
  });
});

describe("standup", () => {
  it("goes back to the last working day", () => {
    const monday = new Date(2026, 11, 21, 9).getTime();
    expect(lastWorkingDay(monday)).toBe(new Date(2026, 11, 18).getTime());
    const thursday = new Date(2026, 11, 24, 9).getTime();
    expect(lastWorkingDay(thursday)).toBe(new Date(2026, 11, 23).getTime());
  });

  it("drafts from your own commits, the reviews and what is left", async () => {
    const { repo } = clone();
    git(repo, "checkout", "-b", "feat/export");
    commit(repo, "Add export", `--date=@${Math.floor(Date.now() / 1000) + 60} +0000`);
    commit(repo, "Someone else's", "--author=Other <other@example.com>");
    commit(repo, "Long ago", "--date=2020-01-01T00:00:00Z");
    const since = Date.now() - 60_000;
    const work = await unfinishedWork(defaultExec, [repo]);
    const facts = { reviewed: ["One", "Two", "Three", "Four"], approved: [], toReview: 2 };
    const draft = await standupDraft(defaultExec, [repo, repo], facts, work, since);
    expect(draft.text).toBe(
      [
        "**Done**",
        "- api: Add export; First",
        "- Reviewed 4 MRs: One; Two; Three; and 1 more",
        "",
        "**Next**",
        "- Finish feat/export in api",
        "- Review 2 open MRs",
      ].join("\n"),
    );
  });

  it("matches the contracts", () => {
    const work = golden<WorkJson>("work.v1.json");
    const row: UnfinishedJson = {
      path: "",
      branch: null,
      changed: 0,
      unpushed: null,
      upstream: "none",
      lastCommitAt: null,
    };
    for (const each of work.checkouts) expect(Object.keys(each)).toEqual(Object.keys(row));
    const standup = golden<StandupJson>("standup.v1.json");
    expect(Object.keys(standup)).toEqual(["version", "since", "text"]);
  });
});
