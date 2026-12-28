import { z } from "zod";
import type { RereviewWaitingJson } from "./agent-rereview.ts";
import { APPROVED, UNREVIEWED } from "./domain.ts";
import type { MergeRequest, Person, Pipeline, Reviewer, Snapshot } from "./domain.ts";
import { isGeneratedFile } from "./generated-files.ts";
import { fetchCurrentUsername, FetchFailure } from "./gitlab.ts";
import type { GraphqlRunner, PostRunner, RestRunner } from "./gitlab.ts";
import { approves } from "./approval-judge.ts";
import { extractFindings, uniqueFindingNumbers } from "./inline-review.ts";
import type { ApproveWhen } from "./inline-review.ts";
import { reviewSourceKey } from "./lesson-store.ts";
import type { LessonRepeat, LessonStore } from "./lesson-store.ts";
import type { Logger } from "./log.ts";
import type { FixRow, FixStatus } from "./fix-store.ts";
import type { ActivityLine, AgentReviewRow, AgentReviewStatus } from "./store.ts";

/** The newest Agent Review of an MR. */
export interface AgentReviewJson {
  readonly id: number;
  readonly status: AgentReviewStatus;
  /** claude or codex; null until the run starts. */
  readonly cli: string | null;
  /** As the CLI reported it, else `review.model`; null until known. */
  readonly model: string | null;
  /** The skill it follows; null for the default while queued, and on rows from before schema 18. */
  readonly skill: string | null;
  /** Epoch milliseconds; null while queued. */
  readonly startedAt: number | null;
  readonly headSha: string | null;
  /** The commit the previous Agent Review covered; set only for an Agent Re-review. */
  readonly previousSha: string | null;
  /** Markdown as the model wrote it; GitLab gets a sanitised copy with an agent label. */
  readonly body: string | null;
  readonly detail: string;
  /** Epoch milliseconds: when a queued review tries again after a failure (`detail` says which); else null. */
  readonly retryAt: number | null;
  /** What the run did, oldest first: at most the last 50 steps, written while it runs. */
  readonly activity: readonly ActivityLine[];
  /** Epoch milliseconds. */
  readonly createdAt: number;
  readonly updatedAt: number;
  /** Its findings that repeat a Lesson, in the review's order; empty while lessons are off. */
  readonly repeats: readonly RepeatJson[];
}

/** A finding of an Agent Review that repeats a Lesson seen before. */
export interface RepeatJson extends LessonRepeat {
  /** The finding's number in the review; a number used twice gets `#<position>` (1-based). */
  readonly finding: string;
}

/** The Lessons some occurrences repeat, by source key; one store read for the whole document. */
export type RepeatLookup = (sourceKeys: readonly string[]) => ReadonlyMap<string, LessonRepeat>;

/** The store's lookup, or undefined while lessons are off so no lesson table is read. */
export function repeatLookup(
  enabled: boolean,
  lessons: Pick<LessonStore, "repeatsBySource">,
): RepeatLookup | undefined {
  return enabled ? (keys) => lessons.repeatsBySource(keys) : undefined;
}

/** One running review in `ReviewActivityJson`. */
export interface RunningReviewJson {
  readonly id: number;
  readonly mrKey: string;
  /** Null until the run has read the MR. */
  readonly mrTitle: string | null;
  readonly cli: string | null;
  /** `review.model` until the CLI reports the model it used; null for the CLI's default. */
  readonly model: string | null;
  /** Epoch milliseconds. */
  readonly startedAt: number | null;
  /** The run's newest step; null before its first. */
  readonly latestActivity: string | null;
}

/** What the agent is reviewing now and what waits; in `suica status --json` and `suica state`. */
export interface ReviewActivityJson {
  /** The oldest running review, for readers from before `review.concurrency`. */
  readonly running: RunningReviewJson | null;
  /** Every running review, oldest first. */
  readonly runningReviews: readonly RunningReviewJson[];
  /** In the order they run. */
  readonly queued: readonly {
    readonly id: number;
    readonly mrKey: string;
    readonly mrTitle: string | null;
    /** Epoch milliseconds: when it tries again after a failure; null when it waits for its turn. */
    readonly retryAt: number | null;
  }[];
}

export function buildReviewActivity(
  activity: { running: readonly AgentReviewRow[]; queued: readonly AgentReviewRow[] },
  configuredModel: string | undefined,
): ReviewActivityJson {
  const running = activity.running.map((row): RunningReviewJson => ({
    id: row.id,
    mrKey: row.mrKey,
    mrTitle: row.mrTitle,
    cli: row.cli,
    model: row.model ?? configuredModel ?? null,
    startedAt: row.startedAt,
    latestActivity: row.activity.at(-1)?.text ?? null,
  }));
  return {
    running: running[0] ?? null,
    runningReviews: running,
    queued: activity.queued.map(({ id, mrKey, mrTitle, retryAt }) => ({
      id,
      mrKey,
      mrTitle,
      retryAt,
    })),
  };
}

/** How an MR changed since the agent's posted review, for the list's badge and Re-review button. */
export interface ChangedSinceReviewJson {
  readonly code: boolean;
  readonly description: boolean;
}

/** One open MR where the Owner is a Reviewer. See contracts/reviews.v1.json. */
export interface ReviewSummaryJson {
  readonly key: string;
  readonly title: string;
  readonly url: string;
  readonly draft: boolean;
  /** ISO 8601, when the MR was opened; null when GitLab did not say. */
  readonly createdAt: string | null;
  readonly author: Person;
  readonly reviewers: readonly Reviewer[];
  /** Null when the agent never reviewed it. */
  readonly agentReview: AgentReviewJson | null;
  /**
   * Set when the newest posted-or-discarded Agent Review was posted, the MR's head or description
   * differs from what it read, and no review is open (queued, running, ready or posting). A base
   * without a description hash (reviewed before the hash was kept) compares the head only. Null
   * once you approved the MR by hand.
   */
  readonly changedSinceReview: ChangedSinceReviewJson | null;
  /**
   * True when the newest posted-or-discarded Agent Review was posted, so the MR was reviewed by the
   * agent even when a later run failed or was skipped (`agentReview` shows only the newest run).
   */
  readonly agentReviewPosted: boolean;
  /**
   * True when the newest posted Agent Review is ready to approve, by the approval judge's verdict
   * or else by `review.approveWhen` (by default only Minor or Nit problems left), the MR has not
   * changed since, no newer review is open, and neither the Owner nor the agent approved it yet.
   */
  readonly readyToApprove: boolean;
  /**
   * Why no automatic Agent Re-review ran yet although the head moved past the last Agent
   * Review: `waiting` until `dueAt` (epoch milliseconds, `review.rereviewAfterMinutes` after the
   * last push), `daily-cap` (`review.maxPerDay` reached), `approved` (by hand, never re-reviewed) or
   * `draft`. Null otherwise, and when `review.auto` is off.
   */
  readonly rereviewWaiting: RereviewWaitingJson | null;
}

/** `suica reviews --json`. */
export interface ReviewListJson {
  readonly version: 1;
  /** The Owner, so the app can find the Owner among each MR's reviewers. */
  readonly me: Person;
  readonly mergeRequests: readonly ReviewSummaryJson[];
  /** The Owner's own open MRs, in GitLab's order. */
  readonly yourMergeRequests: readonly YourMrJson[];
}

/** The newest Agent Fix of one of the Owner's MRs, in short. */
export interface FixSummaryJson {
  readonly id: number;
  readonly status: FixStatus;
  readonly threads: number;
  /** Threads the fix changed code for. */
  readonly changed: number;
  readonly detail: string;
}

/** One of the Owner's own open MRs. See contracts/reviews.v1.json. */
export interface YourMrJson {
  readonly key: string;
  readonly title: string;
  readonly url: string;
  readonly draft: boolean;
  readonly createdAt: string | null;
  readonly reviewers: readonly Reviewer[];
  /** Every Reviewer approved: the watcher no longer queues fixes for it. */
  readonly approvedByAll: boolean;
  /** Null when the agent never fixed anything on it. */
  readonly fix: FixSummaryJson | null;
  /** The head pipeline; null when the MR has none. */
  readonly pipeline: Pipeline | null;
  /** Its own watch choice, else `fix.watch`: automatic fixes only reach a watched MR. */
  readonly watched: boolean;
}

/** The occurrence key of each finding of the review, with the finding's number. */
function findingKeys(row: AgentReviewRow): { finding: string; sourceKey: string }[] {
  if (row.body === null) return [];
  return uniqueFindingNumbers(extractFindings(row.body)).map((finding) => ({
    finding,
    sourceKey: reviewSourceKey(row.id, finding),
  }));
}

function toAgentReviewJson(
  row: AgentReviewRow,
  repeats: readonly RepeatJson[] = [],
): AgentReviewJson {
  return {
    id: row.id,
    status: row.status,
    cli: row.cli,
    model: row.model,
    skill: row.skill,
    startedAt: row.startedAt,
    headSha: row.headSha,
    previousSha: row.previousSha,
    body: row.body,
    detail: row.detail,
    retryAt: row.retryAt,
    activity: row.activity,
    createdAt: row.createdAt,
    updatedAt: row.updatedAt,
    repeats,
  };
}

/** Each review's repeats, by review id, from one lookup of all their findings. */
function repeatsOf(
  rows: readonly AgentReviewRow[],
  lookup: RepeatLookup | undefined,
): Map<number, RepeatJson[]> {
  const out = new Map<number, RepeatJson[]>();
  if (lookup === undefined) return out;
  const keyed = rows.map((row) => ({ id: row.id, keys: findingKeys(row) }));
  const all = keyed.flatMap((each) => each.keys.map((key) => key.sourceKey));
  if (all.length === 0) return out;
  const found = lookup(all);
  for (const { id, keys } of keyed) {
    const repeats = keys.flatMap(({ finding, sourceKey }) => {
      const lesson = found.get(sourceKey);
      return lesson === undefined ? [] : [{ finding, ...lesson }];
    });
    out.set(id, repeats);
  }
  return out;
}

export const OPEN_STATUSES: readonly AgentReviewStatus[] = [
  "queued",
  "running",
  "ready",
  "posting",
];

/** Pure: see `ReviewSummaryJson.changedSinceReview`. */
export function changedSinceReview(
  mr: Pick<MergeRequest, "headSha" | "descriptionSha">,
  latest: AgentReviewRow | undefined,
  base: AgentReviewRow | undefined,
): ChangedSinceReviewJson | null {
  if (base?.status !== "posted" || base.headSha === null || mr.headSha === null) return null;
  if (latest !== undefined && OPEN_STATUSES.includes(latest.status)) return null;
  const code = base.headSha !== mr.headSha;
  const description =
    base.descriptionSha !== null &&
    mr.descriptionSha !== null &&
    base.descriptionSha !== mr.descriptionSha;
  return code || description ? { code, description } : null;
}

/**
 * True when the Owner's approval of the MR is their own: the agent, which approves as the Owner,
 * never approved it (`Store.agentApprovedKeys`).
 */
// shortcut: an MR the agent approved once always counts as the agent's, also when the Owner took
// that back and approved by hand; keep who approved per approval if the extra re-reviews matter
export function approvedByHand(
  mr: Pick<MergeRequest, "key" | "reviewers">,
  me: Person,
  agentApproved: ReadonlySet<string>,
): boolean {
  return (
    !agentApproved.has(mr.key) &&
    mr.reviewers.some((each) => each.username === me.username && each.state === APPROVED)
  );
}

/** Pure: see `ReviewSummaryJson.readyToApprove`. */
export function readyToApprove(
  mr: Pick<MergeRequest, "headSha" | "descriptionSha" | "reviewers">,
  me: Person,
  latest: AgentReviewRow | undefined,
  base: AgentReviewRow | undefined,
  approveWhen: ApproveWhen = "minor",
): boolean {
  if (base?.status !== "posted" || base.body === null || base.approved) return false;
  if (latest !== undefined && OPEN_STATUSES.includes(latest.status)) return false;
  if (base.headSha !== mr.headSha || changedSinceReview(mr, latest, base) !== null) return false;
  const mine = mr.reviewers.find((each) => each.username === me.username);
  return mine?.state !== "APPROVED" && approves(base.body, base.approval, approveWhen);
}

export function buildReviewList(
  snapshot: Snapshot,
  agentReviews: ReadonlyMap<string, AgentReviewRow> = new Map(),
  bases: ReadonlyMap<string, AgentReviewRow> = new Map(),
  rereviewWaiting: ReadonlyMap<string, RereviewWaitingJson> = new Map(),
  fixes: ReadonlyMap<string, FixRow> = new Map(),
  approveWhen: ApproveWhen = "minor",
  watched: (key: string) => boolean = () => true,
  repeats?: RepeatLookup,
  agentApproved: ReadonlySet<string> = new Set(),
): ReviewListJson {
  const shown = snapshot.reviewRequested.flatMap((mr) => {
    const latest = agentReviews.get(mr.key);
    return latest === undefined ? [] : [latest];
  });
  const repeatsById = repeatsOf(shown, repeats);
  return {
    version: 1,
    me: snapshot.me,
    yourMergeRequests: snapshot.authored.map((mr) => {
      const fix = fixes.get(mr.key);
      return {
        key: mr.key,
        title: mr.title,
        url: mr.url,
        draft: mr.draft,
        createdAt: mr.createdAt,
        reviewers: mr.reviewers,
        approvedByAll:
          mr.reviewers.length > 0 && mr.reviewers.every((each) => each.state === "APPROVED"),
        fix:
          fix === undefined
            ? null
            : {
                id: fix.id,
                status: fix.status,
                threads: fix.threads.length,
                changed: fix.threads.filter((each) => each.action === "changed").length,
                detail: fix.detail,
              },
        pipeline: mr.pipeline,
        watched: watched(mr.key),
      };
    }),
    mergeRequests: snapshot.reviewRequested.map((mr) => {
      const latest = agentReviews.get(mr.key);
      return {
        key: mr.key,
        title: mr.title,
        url: mr.url,
        draft: mr.draft,
        createdAt: mr.createdAt,
        author: mr.author,
        reviewers: mr.reviewers,
        agentReview:
          latest === undefined ? null : toAgentReviewJson(latest, repeatsById.get(latest.id)),
        // Once you approved by hand, a change is yours to look at; no re-review is offered.
        changedSinceReview: approvedByHand(mr, snapshot.me, agentApproved)
          ? null
          : changedSinceReview(mr, latest, bases.get(mr.key)),
        agentReviewPosted: bases.get(mr.key)?.status === "posted",
        readyToApprove: readyToApprove(mr, snapshot.me, latest, bases.get(mr.key), approveWhen),
        rereviewWaiting: rereviewWaiting.get(mr.key) ?? null,
      };
    }),
  };
}

export interface NoteJson {
  readonly id: string;
  readonly body: string;
  readonly system: boolean;
  /** ISO 8601, as GitLab sends it. */
  readonly createdAt: string;
  readonly author: Person;
  /** Set for a comment on a line of the diff. */
  readonly filePath: string | null;
  readonly line: number | null;
}

export interface DiscussionJson {
  readonly id: string;
  readonly resolvable: boolean;
  readonly resolved: boolean;
  readonly notes: readonly NoteJson[];
}

export interface DiffFileJson {
  readonly oldPath: string;
  readonly newPath: string;
  readonly newFile: boolean;
  readonly renamedFile: boolean;
  readonly deletedFile: boolean;
  /** True for generated files (protobuf output, lockfiles, build output …): the Agent Review ignores them. */
  readonly generated: boolean;
  /** Unified diff hunks; null when GitLab or this command left it out because it is too large. */
  readonly diff: string | null;
}

/** One job of the head pipeline; a retried job's earlier runs are left out. */
export interface PipelineJobJson {
  readonly name: string;
  /** GitLab's job status (SUCCESS, FAILED, RUNNING, PENDING, CREATED, MANUAL, SKIPPED, …). */
  readonly status: string;
  readonly allowFailure: boolean;
  readonly url: string | null;
  readonly startedAt: string | null;
  readonly finishedAt: string | null;
}

/** A stage of the head pipeline with its jobs, in the pipeline's order. */
export interface PipelineStageJson {
  readonly name: string;
  /** GitLab's stage status, upper-cased like the job statuses. */
  readonly status: string;
  readonly jobs: readonly PipelineJobJson[];
}

/** The MR's head pipeline, stage by stage, so the app can show how far it got. */
export interface PipelineDetailJson {
  readonly iid: string;
  readonly status: string;
  readonly url: string;
  readonly startedAt: string | null;
  readonly finishedAt: string | null;
  readonly stages: readonly PipelineStageJson[];
}

/** `suica mr <key> --json`. See contracts/mr-detail.v1.json. */
export interface MrDetailJson {
  readonly version: 1;
  readonly key: string;
  readonly title: string;
  readonly description: string;
  readonly url: string;
  readonly draft: boolean;
  readonly sourceBranch: string;
  readonly targetBranch: string;
  readonly createdAt: string;
  readonly updatedAt: string;
  readonly author: Person;
  readonly labels: readonly string[];
  /** GitLab's pipeline status (SUCCESS, FAILED, RUNNING, …); null without a pipeline. */
  readonly pipelineStatus: string | null;
  /** The head pipeline's stages and jobs; null without a pipeline. */
  readonly pipeline: PipelineDetailJson | null;
  readonly additions: number | null;
  readonly deletions: number | null;
  readonly reviewers: readonly Reviewer[];
  readonly approvedBy: readonly Person[];
  /** True when merging squashes the commits, with the project's squash setting applied. */
  readonly squashOnMerge: boolean;
  /** True when the project decides squashing (always or never), so the Owner cannot choose. */
  readonly squashReadOnly: boolean;
  /** True when merging deletes the source branch, as the MR is set now. */
  readonly removeSourceBranch: boolean;
  /** GitLab's merge readiness (MERGEABLE, NOT_APPROVED, CI_STILL_RUNNING, …); null when not reported. */
  readonly detailedMergeStatus: string | null;
  readonly defaultMergeCommitMessage: string | null;
  readonly defaultSquashCommitMessage: string | null;
  /** The commit the diff was taken at; an approval is tied to it. Null when GitLab has none. */
  readonly headSha: string | null;
  /** True when GitLab lets the Owner approve this MR now. */
  readonly canApprove: boolean;
  readonly discussions: readonly DiscussionJson[];
  /** True when the MR has more discussions than were fetched. */
  readonly discussionsTruncated: boolean;
  readonly files: readonly DiffFileJson[];
  /** True when the MR has more changed files than were fetched. */
  readonly filesTruncated: boolean;
}

/** Segments start with a letter, digit or underscore, so none is `..` or looks like a flag. */
const KEY_PATTERN = /^(\w[\w.-]*(?:\/\w[\w.-]*)+)!(\d+)$/;

/** Splits `<project path>!<iid>`; undefined for anything else, so input never shapes a request. */
export function parseMrKey(key: string): { projectPath: string; iid: string } | undefined {
  const match = KEY_PATTERN.exec(key);
  if (match?.[1] === undefined || match[2] === undefined) return undefined;
  return { projectPath: match[1], iid: match[2] };
}

const DISCUSSIONS_PAGE = 100;
const FILES_PAGE = 100;
/** The app reads at most 4 MiB of output; diff text past these budgets is left out. */
const MAX_FILE_DIFF_CHARS = 200_000;
const MAX_TOTAL_DIFF_CHARS = 1_500_000;

export const MR_DETAIL_QUERY = `
query SuicaMergeRequest($path: ID!, $iid: String!) {
  project(fullPath: $path) {
    squashReadOnly
    mergeRequest(iid: $iid) {
      title
      description
      webUrl
      draft
      sourceBranch
      targetBranch
      createdAt
      updatedAt
      author { username name }
      labels { nodes { title } }
      headPipeline {
        iid
        status
        path
        startedAt
        finishedAt
        stages {
          nodes {
            name
            status
            jobs { nodes { name status allowFailure webPath startedAt finishedAt retried } }
          }
        }
      }
      diffStatsSummary { additions deletions }
      reviewers { nodes { username name mergeRequestInteraction { reviewState } } }
      approvedBy { nodes { username name } }
      squashOnMerge
      detailedMergeStatus
      forceRemoveSourceBranch
      defaultMergeCommitMessage
      defaultSquashCommitMessage
      diffHeadSha
      userPermissions { canApprove }
      discussions(first: ${DISCUSSIONS_PAGE}) {
        pageInfo { hasNextPage }
        nodes {
          id
          resolvable
          resolved
          notes {
            nodes {
              id
              body
              system
              createdAt
              author { username name }
              position { filePath newLine oldLine }
            }
          }
        }
      }
    }
  }
}
`;

const GHOST: Person = { username: "ghost", name: "(unknown user)" };

const personSchema = z.object({ username: z.string(), name: z.string() });
const noteSchema = z.object({
  id: z.string(),
  body: z.string(),
  system: z.boolean(),
  createdAt: z.string(),
  author: personSchema.nullable(),
  position: z
    .object({
      filePath: z.string(),
      newLine: z.number().int().nullable(),
      oldLine: z.number().int().nullable(),
    })
    .nullable()
    .optional(),
});
const pipelineJobSchema = z.object({
  name: z.string(),
  status: z.string(),
  allowFailure: z.boolean(),
  webPath: z.string().nullable(),
  startedAt: z.string().nullable(),
  finishedAt: z.string().nullable(),
  retried: z.boolean().nullable().optional(),
});
const headPipelineSchema = z.object({
  iid: z.string(),
  status: z.string(),
  path: z.string().nullable(),
  startedAt: z.string().nullable(),
  finishedAt: z.string().nullable(),
  stages: z
    .object({
      nodes: z.array(
        z.object({
          name: z.string().nullable(),
          status: z.string().nullable(),
          jobs: z.object({ nodes: z.array(pipelineJobSchema) }).nullable(),
        }),
      ),
    })
    .nullable(),
});

/** A path GitLab gives, as a link on the MR's own host; null for anything else. */
function hostLink(webUrl: string, path: string | null): string | null {
  return path?.startsWith("/") === true ? `${new URL(webUrl).origin}${path}` : null;
}

function toPipelineJson(
  webUrl: string,
  pipeline: z.infer<typeof headPipelineSchema>,
): PipelineDetailJson {
  return {
    iid: pipeline.iid,
    status: pipeline.status,
    url: hostLink(webUrl, pipeline.path) ?? webUrl,
    startedAt: pipeline.startedAt,
    finishedAt: pipeline.finishedAt,
    stages: (pipeline.stages?.nodes ?? []).map((stage) => ({
      name: stage.name ?? "",
      status: (stage.status ?? "").toUpperCase(),
      jobs: (stage.jobs?.nodes ?? [])
        .filter((job) => job.retried !== true)
        .map((job) => ({
          name: job.name,
          status: job.status,
          allowFailure: job.allowFailure,
          url: hostLink(webUrl, job.webPath),
          startedAt: job.startedAt,
          finishedAt: job.finishedAt,
        })),
    })),
  };
}

const detailSchema = z.object({
  data: z
    .object({
      project: z
        .object({
          squashReadOnly: z.boolean().optional(),
          mergeRequest: z
            .object({
              title: z.string(),
              description: z.string().nullable(),
              webUrl: z.string().refine((url) => /^https?:\/\//.test(url)),
              draft: z.boolean(),
              sourceBranch: z.string(),
              targetBranch: z.string(),
              createdAt: z.string(),
              updatedAt: z.string(),
              author: personSchema.nullable(),
              labels: z.object({ nodes: z.array(z.object({ title: z.string() })) }),
              headPipeline: headPipelineSchema.nullable(),
              diffStatsSummary: z
                .object({ additions: z.number().int(), deletions: z.number().int() })
                .nullable(),
              reviewers: z.object({
                nodes: z.array(
                  personSchema.extend({
                    mergeRequestInteraction: z
                      .object({ reviewState: z.string().nullable() })
                      .nullable(),
                  }),
                ),
              }),
              approvedBy: z.object({ nodes: z.array(personSchema) }),
              squashOnMerge: z.boolean(),
              detailedMergeStatus: z.string().nullable().optional(),
              forceRemoveSourceBranch: z.boolean().nullable().optional(),
              defaultMergeCommitMessage: z.string().nullable().optional(),
              defaultSquashCommitMessage: z.string().nullable().optional(),
              diffHeadSha: z.string().nullable(),
              userPermissions: z.object({ canApprove: z.boolean() }),
              discussions: z.object({
                pageInfo: z.object({ hasNextPage: z.boolean() }),
                nodes: z.array(
                  z.object({
                    id: z.string(),
                    resolvable: z.boolean(),
                    resolved: z.boolean(),
                    notes: z.object({ nodes: z.array(noteSchema) }),
                  }),
                ),
              }),
            })
            .nullable(),
        })
        .nullable(),
    })
    .nullable()
    .optional(),
  errors: z.array(z.object({ message: z.string() })).optional(),
});

const diffSchema = z.array(
  z.object({
    old_path: z.string(),
    new_path: z.string(),
    new_file: z.boolean(),
    renamed_file: z.boolean(),
    deleted_file: z.boolean(),
    diff: z.string(),
    too_large: z.boolean().nullable().optional(),
    collapsed: z.boolean().nullable().optional(),
  }),
);

/** Keeps files in order and leaves out diff text past the per-file and total budgets. */
export function parseDiffs(raw: unknown): { files: DiffFileJson[]; truncated: boolean } {
  const parsed = diffSchema.safeParse(raw);
  if (!parsed.success) throw new FetchFailure("gitlab-error", "unexpected diffs response shape");
  let budget = MAX_TOTAL_DIFF_CHARS;
  const files = parsed.data.map((file) => {
    const fits =
      file.too_large !== true &&
      file.diff.length <= MAX_FILE_DIFF_CHARS &&
      file.diff.length <= budget;
    if (fits) budget -= file.diff.length;
    return {
      oldPath: file.old_path,
      newPath: file.new_path,
      newFile: file.new_file,
      renamedFile: file.renamed_file,
      deletedFile: file.deleted_file,
      generated: isGeneratedFile(file.new_path, file.diff),
      diff: fits && file.diff !== "" ? file.diff : null,
    };
  });
  return { files, truncated: parsed.data.length >= FILES_PAGE };
}

const discussionNodeSchema = z.object({
  id: z.string(),
  resolvable: z.boolean(),
  resolved: z.boolean(),
  notes: z.object({ nodes: z.array(noteSchema) }),
});

function toDiscussionJson(discussion: z.infer<typeof discussionNodeSchema>): DiscussionJson {
  return {
    id: discussion.id,
    resolvable: discussion.resolvable,
    resolved: discussion.resolved,
    notes: discussion.notes.nodes.map((note) => ({
      id: note.id,
      body: note.body,
      system: note.system,
      createdAt: note.createdAt,
      author: note.author ?? GHOST,
      filePath: note.position?.filePath ?? null,
      line: note.position?.newLine ?? note.position?.oldLine ?? null,
    })),
  };
}

const ALL_DISCUSSIONS_QUERY = `
query SuicaAllDiscussions($path: ID!, $iid: String!, $after: String) {
  project(fullPath: $path) {
    mergeRequest(iid: $iid) {
      discussions(first: ${DISCUSSIONS_PAGE}, after: $after) {
        pageInfo { hasNextPage endCursor }
        nodes {
          id
          resolvable
          resolved
          notes {
            nodes {
              id
              body
              system
              createdAt
              author { username name }
              position { filePath newLine oldLine }
            }
          }
        }
      }
    }
  }
}`;
const discussionPageSchema = z.object({
  data: z.object({
    project: z.object({
      mergeRequest: z.object({
        discussions: z.object({
          pageInfo: z.object({ hasNextPage: z.boolean(), endCursor: z.string().nullable() }),
          nodes: z.array(discussionNodeSchema),
        }),
      }),
    }),
  }),
});
/** 2,000 discussions: far beyond any MR on this team, and a bound on the calls. */
const MAX_DISCUSSION_PAGES = 20;

/**
 * Every discussion of the MR with its notes in full, a page at a time. The detail reads only the
 * first 100, oldest first, so on a long MR the newest threads would be cut off.
 */
export async function fetchAllDiscussions(
  graphql: GraphqlRunner,
  key: string,
): Promise<DiscussionJson[]> {
  const parts = parseMrKey(key);
  if (parts === undefined) throw new FetchFailure("gitlab-error", "malformed merge request key");
  const all: DiscussionJson[] = [];
  let after: string | null = null;
  for (let page = 0; page < MAX_DISCUSSION_PAGES; page++) {
    const variables: Record<string, string> = { path: parts.projectPath, iid: parts.iid };
    if (after !== null) variables["after"] = after;
    const parsed = discussionPageSchema.safeParse(await graphql(ALL_DISCUSSIONS_QUERY, variables));
    if (!parsed.success)
      throw new FetchFailure("gitlab-error", "unexpected GraphQL response shape");
    const { pageInfo, nodes } = parsed.data.data.project.mergeRequest.discussions;
    all.push(...nodes.map(toDiscussionJson));
    if (!pageInfo.hasNextPage || pageInfo.endCursor === null) return all;
    after = pageInfo.endCursor;
  }
  throw new FetchFailure("gitlab-error", "too many discussions");
}

/** The MR's detail with every discussion, for Agent Fix: it must see the newest threads. */
export async function fetchFixDetail(
  graphql: GraphqlRunner,
  rest: RestRunner,
  key: string,
): Promise<MrDetailJson> {
  const detail = await fetchMrDetail(graphql, rest, key);
  if (!detail.discussionsTruncated) return detail;
  return {
    ...detail,
    discussions: await fetchAllDiscussions(graphql, key),
    discussionsTruncated: false,
  };
}

export function parseMrDetail(
  key: string,
  raw: unknown,
  diffs: { files: DiffFileJson[]; truncated: boolean },
): MrDetailJson {
  const parsed = detailSchema.safeParse(raw);
  if (!parsed.success) throw new FetchFailure("gitlab-error", "unexpected GraphQL response shape");
  const { data, errors } = parsed.data;
  if (errors !== undefined && errors.length > 0) {
    throw new FetchFailure("gitlab-error", "GraphQL response contained errors");
  }
  const mr = data?.project?.mergeRequest;
  if (mr === null || mr === undefined) {
    throw new FetchFailure("gitlab-error", "merge request not found");
  }
  return {
    version: 1,
    key,
    title: mr.title,
    description: mr.description ?? "",
    url: mr.webUrl,
    draft: mr.draft,
    sourceBranch: mr.sourceBranch,
    targetBranch: mr.targetBranch,
    createdAt: mr.createdAt,
    updatedAt: mr.updatedAt,
    author: mr.author ?? GHOST,
    labels: mr.labels.nodes.map((label) => label.title),
    pipelineStatus: mr.headPipeline?.status ?? null,
    pipeline: mr.headPipeline === null ? null : toPipelineJson(mr.webUrl, mr.headPipeline),
    additions: mr.diffStatsSummary?.additions ?? null,
    deletions: mr.diffStatsSummary?.deletions ?? null,
    reviewers: mr.reviewers.nodes.map((reviewer) => ({
      username: reviewer.username,
      name: reviewer.name,
      state: reviewer.mergeRequestInteraction?.reviewState ?? UNREVIEWED,
    })),
    approvedBy: mr.approvedBy.nodes,
    squashOnMerge: mr.squashOnMerge,
    squashReadOnly: data?.project?.squashReadOnly ?? false,
    removeSourceBranch: mr.forceRemoveSourceBranch ?? false,
    detailedMergeStatus: mr.detailedMergeStatus ?? null,
    defaultMergeCommitMessage: mr.defaultMergeCommitMessage ?? null,
    defaultSquashCommitMessage: mr.defaultSquashCommitMessage ?? null,
    headSha: mr.diffHeadSha,
    canApprove: mr.userPermissions.canApprove,
    discussions: mr.discussions.nodes.map(toDiscussionJson),
    discussionsTruncated: mr.discussions.pageInfo.hasNextPage,
    files: diffs.files,
    filesTruncated: diffs.truncated,
  };
}

export async function fetchMrDetail(
  graphql: GraphqlRunner,
  rest: RestRunner,
  key: string,
): Promise<MrDetailJson> {
  const parts = parseMrKey(key);
  if (parts === undefined) throw new FetchFailure("gitlab-error", "malformed merge request key");
  const project = encodeURIComponent(parts.projectPath);
  const [raw, diffs] = await Promise.all([
    graphql(MR_DETAIL_QUERY, { path: parts.projectPath, iid: parts.iid }),
    rest(`projects/${project}/merge_requests/${parts.iid}/diffs?per_page=${FILES_PAGE}`),
  ]);
  return parseMrDetail(key, raw, parseDiffs(diffs));
}

export type ApproveOutcome = "approved" | "head-changed" | "bad-request" | "failed";

const SHA_PATTERN = /^[0-9a-f]{40}$/;
const HTTP_CONFLICT = 409;

/**
 * Approves the MR as the Owner, only at `sha`: GitLab answers 409 when the source branch moved
 * since the Owner loaded it, so a push the Owner has not seen is never approved. A call that timed
 * out may still have worked: it did when GitLab shows an approval given since.
 */
export async function approveMergeRequest(
  deps: {
    readonly post: PostRunner;
    readonly rest: RestRunner;
    readonly log: Logger;
    readonly now: () => number;
  },
  key: string,
  sha: string,
): Promise<ApproveOutcome> {
  const parts = parseMrKey(key);
  if (parts === undefined || !SHA_PATTERN.test(sha)) return "bad-request";
  const asked = deps.now();
  try {
    await deps.post(
      `projects/${encodeURIComponent(parts.projectPath)}/merge_requests/${parts.iid}/approve`,
      { sha },
    );
  } catch (error) {
    if (!(error instanceof FetchFailure)) throw error;
    if (error.httpStatus === HTTP_CONFLICT) return "head-changed";
    deps.log.warn("approve failed", { kind: error.kind, httpStatus: error.httpStatus ?? null });
    if (error.kind !== "gitlab-unreachable") return "failed";
    const approvedAt = await ownApprovalTime(deps, key).catch(() => null);
    return approvedAt !== null && approvedAt >= asked ? "approved" : "failed";
  }
  return "approved";
}

const approvalsSchema = z.object({
  user_has_approved: z.boolean(),
  approved_by: z.array(
    z.object({
      approved_at: z.string().nullish(),
      user: z.object({ username: z.string() }),
    }),
  ),
});

/**
 * The agent records its approval as soon as GitLab has answered. Older versions resolved the threads
 * first: 0.4 to 17 seconds after GitLab's `approved_at` in 120 approvals. The other side allows for
 * clocks that differ.
 */
const RECORDED_WITHIN_MS = 60_000;
const CLOCK_SKEW_MS = 10_000;

/** When the MR was approved as the Owner, NaN when GitLab does not say; null without an approval. */
async function ownApprovalTime(
  deps: { readonly rest: RestRunner },
  key: string,
): Promise<number | null> {
  const parts = parseMrKey(key);
  if (parts === undefined) throw new Error("bad MR key");
  const approvals = approvalsSchema.parse(
    await deps.rest(
      `projects/${encodeURIComponent(parts.projectPath)}/merge_requests/${parts.iid}/approvals`,
    ),
  );
  if (!approvals.user_has_approved) return null;
  const me = await fetchCurrentUsername(deps.rest);
  const mine = approvals.approved_by.find((each) => each.user.username === me);
  return Date.parse(mine?.approved_at ?? "");
}

/**
 * Whose approval the MR has now, of the two that approve as the Owner. GitLab shows both alike, so
 * only one given just before a time in `recordedAt` (`Store.agentApprovalTimes`) is the agent's.
 */
async function standingApproval(
  deps: { readonly rest: RestRunner; readonly log: Logger },
  key: string,
  recordedAt: readonly number[],
): Promise<"none" | "agent" | "owner"> {
  const approvedAt = await ownApprovalTime(deps, key);
  if (approvedAt === null) return "none";
  if (
    recordedAt.some(
      (at) => approvedAt >= at - RECORDED_WITHIN_MS && approvedAt <= at + CLOCK_SKEW_MS,
    )
  ) {
    return "agent";
  }
  deps.log.info("approval counts as the owner's", {
    mr_key: key,
    approved_at: Number.isNaN(approvedAt) ? null : approvedAt,
  });
  return "owner";
}

/**
 * True when the approval the agent gave the MR earlier is there now: GitLab refuses to approve twice
 * with the same answer as any other refusal. False when it cannot be read. Never throws.
 */
export async function agentApprovalStands(
  deps: { readonly rest: RestRunner; readonly log: Logger },
  key: string,
  recordedAt: readonly number[],
): Promise<boolean> {
  if (recordedAt.length === 0) return false;
  try {
    return (await standingApproval(deps, key, recordedAt)) === "agent";
  } catch (error) {
    deps.log.warn("approval not read", {
      mr_key: key,
      reason: error instanceof Error ? error.name : "unknown",
    });
    return false;
  }
}

/** `kept`: there is no approval, or it is not known to be the agent's. */
export type WithdrawOutcome = "withdrawn" | "kept" | "failed";

/**
 * Takes back the approval the agent gave as the Owner; the Owner's own stays. `withdrawn` only when
 * GitLab shows the approval gone. Never throws.
 */
export async function withdrawApproval(
  deps: { readonly rest: RestRunner; readonly post: PostRunner; readonly log: Logger },
  key: string,
  recordedAt: readonly number[],
): Promise<WithdrawOutcome> {
  const parts = parseMrKey(key);
  if (parts === undefined || recordedAt.length === 0) return "kept";
  const failed = (step: string, error: unknown): void => {
    deps.log.warn("approval not withdrawn", {
      mr_key: key,
      step,
      reason: error instanceof Error ? error.name : "unknown",
    });
  };
  try {
    if ((await standingApproval(deps, key, recordedAt)) !== "agent") return "kept";
  } catch (error) {
    failed("read", error);
    return "failed";
  }
  try {
    await deps.post(
      `projects/${encodeURIComponent(parts.projectPath)}/merge_requests/${parts.iid}/unapprove`,
      {},
    );
  } catch (error) {
    // A timeout or an unexpected answer may still have worked: the read below decides.
    failed("unapprove", error);
  }
  try {
    return (await standingApproval(deps, key, recordedAt)) === "agent" ? "failed" : "withdrawn";
  } catch (error) {
    failed("verify", error);
    return "failed";
  }
}

/** Discussions the Owner started on one MR, a page at a time. */
const OWN_THREADS_QUERY = `
query SuicaOwnThreads($path: ID!, $iid: String!, $after: String) {
  currentUser { username }
  project(fullPath: $path) {
    mergeRequest(iid: $iid) {
      discussions(first: ${DISCUSSIONS_PAGE}, after: $after) {
        pageInfo { hasNextPage endCursor }
        nodes { id resolvable resolved notes(first: 1) { nodes { author { username } } } }
      }
    }
  }
}`;
const RESOLVE_THREAD_MUTATION = `
mutation SuicaResolveThread($id: DiscussionID!) {
  discussionToggleResolve(input: { id: $id, resolve: true }) { errors }
}`;
/** 2,000 discussions: far beyond any MR on this team, and a bound on the calls. */
const MAX_THREAD_PAGES = 20;

const ownThreadsSchema = z.object({
  data: z.object({
    currentUser: z.object({ username: z.string() }),
    project: z.object({
      mergeRequest: z.object({
        discussions: z.object({
          pageInfo: z.object({ hasNextPage: z.boolean(), endCursor: z.string().nullable() }),
          nodes: z.array(
            z.object({
              id: z.string(),
              resolvable: z.boolean(),
              resolved: z.boolean(),
              notes: z.object({
                nodes: z.array(z.object({ author: z.object({ username: z.string() }).nullable() })),
              }),
            }),
          ),
        }),
      }),
    }),
  }),
});
const resolveSchema = z.object({
  data: z.object({ discussionToggleResolve: z.object({ errors: z.array(z.string()) }) }),
});

export interface ResolveOutcome {
  /** Threads resolved now. */
  readonly resolved: number;
  /** False when a thread could not be resolved or the threads could not all be read. */
  readonly complete: boolean;
}

/**
 * Resolves every open thread the Owner started on the MR (the Owner's own comments and the Agent
 * Review's inline threads), after the Owner approved it. Threads others started stay open, even
 * where the Owner replied. Never throws.
 */
export async function resolveOwnThreads(
  deps: { readonly graphql: GraphqlRunner; readonly log: Logger },
  key: string,
): Promise<ResolveOutcome> {
  const parts = parseMrKey(key);
  if (parts === undefined) return { resolved: 0, complete: false };
  const open: string[] = [];
  try {
    let after: string | null = null;
    for (let page = 0; page < MAX_THREAD_PAGES; page++) {
      const variables: Record<string, string> = { path: parts.projectPath, iid: parts.iid };
      if (after !== null) variables["after"] = after;
      const { data } = ownThreadsSchema.parse(await deps.graphql(OWN_THREADS_QUERY, variables));
      const { pageInfo, nodes } = data.project.mergeRequest.discussions;
      const me = data.currentUser.username;
      for (const thread of nodes) {
        if (
          thread.resolvable &&
          !thread.resolved &&
          thread.notes.nodes[0]?.author?.username === me
        ) {
          open.push(thread.id);
        }
      }
      if (!pageInfo.hasNextPage || pageInfo.endCursor === null) {
        after = null;
        break;
      }
      after = pageInfo.endCursor;
    }
    if (after !== null) throw new Error("too many discussions");
  } catch (error) {
    deps.log.warn("own threads lookup failed", { reason: errorName(error) });
    return { resolved: 0, complete: false };
  }
  let resolved = 0;
  for (const id of open) {
    try {
      const { data } = resolveSchema.parse(await deps.graphql(RESOLVE_THREAD_MUTATION, { id }));
      if (data.discussionToggleResolve.errors.length === 0) resolved++;
    } catch (error) {
      deps.log.warn("resolve thread failed", { reason: errorName(error) });
    }
  }
  deps.log.info("own threads resolved", { mr_key: key, resolved, open: open.length });
  return { resolved, complete: resolved === open.length };
}

function errorName(error: unknown): string {
  return error instanceof Error ? error.name : "unknown";
}
