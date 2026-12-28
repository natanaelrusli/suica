import { DEFAULT_ALERTS } from "./alerts.ts";
import type { AlertTemplates } from "./alerts.ts";
import type { MergeRequest, Snapshot } from "./domain.ts";
import { execFailure } from "./exec.ts";
import { clean, renderAlert } from "./format.ts";
import type { Logger } from "./log.ts";
import type { Notifier } from "./notifier.ts";
import type { Store } from "./store.ts";

const ALERT_MR_TITLE_MAX = 80;
/** GitLab has not worked the answer out yet: the MR keeps the state it had. */
const UNDECIDED: ReadonlySet<string> = new Set([
  "UNCHECKED",
  "CHECKING",
  "PREPARING",
  "APPROVALS_SYNCING",
]);
/** What only the Owner can clear, in the notification's words. */
const BLOCKED: Readonly<Record<string, string>> = {
  CONFLICT: "ada konflik dengan branch tujuan",
  NEED_REBASE: "perlu di-rebase",
};

export interface MergeWatchDeps {
  readonly store: Pick<Store, "mergeMarks" | "saveMergeMarks">;
  readonly notifier: Notifier;
  readonly log: Logger;
  /** The Owner's notification texts; the built-in ones when absent. */
  readonly alerts?: AlertTemplates;
}

async function notify(deps: MergeWatchDeps, mr: MergeRequest, status: string): Promise<void> {
  const reason = BLOCKED[status];
  const values = {
    "mr.title": clean(mr.title, ALERT_MR_TITLE_MAX),
    "mr.iid": String(mr.iid),
    "mr.project": mr.projectPath,
    "mr.url": mr.url,
  };
  const alerts = deps.alerts ?? DEFAULT_ALERTS;
  try {
    await deps.notifier.notify({
      ...(reason === undefined
        ? renderAlert(alerts, "alert.merge-ready", values)
        : renderAlert(alerts, "alert.merge-blocked", { ...values, "merge.reason": reason })),
      url: mr.url,
    });
  } catch (error) {
    // Never log the error message: process errors embed the notification text.
    deps.log.warn("merge notification failed", {
      code: String(execFailure(error).code ?? "unknown"),
    });
  }
}

/**
 * After a poll: tells the Owner about each of their MRs that became ready to merge, or that a
 * conflict or a needed rebase now blocks. An MR seen for the first time is only recorded, so the
 * first poll after an upgrade and a new MR stay quiet. Never throws.
 */
export async function watchMerges(deps: MergeWatchDeps, snapshot: Snapshot): Promise<void> {
  const changed: { mr: MergeRequest; status: string }[] = [];
  try {
    const before = deps.store.mergeMarks();
    const marks = new Map<string, string>();
    for (const mr of snapshot.authored) {
      const was = before.get(mr.key);
      const now = mr.mergeStatus === null || UNDECIDED.has(mr.mergeStatus) ? was : mr.mergeStatus;
      if (now === undefined) continue;
      marks.set(mr.key, now);
      if (was !== undefined && was !== now && (now === "MERGEABLE" || now in BLOCKED)) {
        changed.push({ mr, status: now });
      }
    }
    deps.store.saveMergeMarks(marks);
  } catch (error) {
    deps.log.warn("merge watch failed", {
      reason: error instanceof Error ? error.name : "unknown",
    });
    return;
  }
  for (const { mr, status } of changed) {
    deps.log.info("merge status changed", { mr_key: mr.key, status });
    await notify(deps, mr, status);
  }
}
