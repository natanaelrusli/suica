# Re-reviews that survive a push at a bad moment

Date: 2026-12-28. Branch `feat/rereview-reliability`. It extends `2026-10-19-agent-rereview-design.md` and `2026-12-24-review-resilience-design.md`.

## Why

An MR can change at any moment between the start of a review and its last comment. On 2026-12-28 the state database held 13 finished reviews with "The MR changed since this review", and 10 of them were the last review their MR got. Eight of those were first reviews: Suica re-reviewed only MRs with a _posted_ review, so nothing followed them. (Some of the MRs may have been merged or closed soon after; the database does not say.)

## What happens now

| The push arrives | Before | Now |
|---|---|---|
| While the review runs | Back in the queue, at most 3 runs; after that never reviewed again if nothing was posted before | The same, and any later push is re-reviewed |
| Between the last check and the first comment | Counted as a failed post: a notification, and no new review | Counted as a change: back in the queue, nothing posted |
| While a review that lost waits to run again | It ran on time, often into the next push | It waits until `review.rereviewAfterMinutes` after the last push |
| Just before a poll, while the finished review is refused | Two reviews of one MR in the queue, which could both be posted | One: the newer stays, the older ends as skipped |
| While the comments are being sent | The review is completed for its commit, then the push is re-reviewed | The same, but never queued before the posting is done, so the re-review knows its findings |
| While the MR is off the list (removed as Reviewer, then added again) | The new head counted as seen | Re-reviewed after the usual wait |
| Then the MR is a draft when the run starts | The head was used up | Due once the MR is ready again |

## How it is built

- `movedPastReview` (`agent-rereview.ts`) decides whether the head is past the MR's last review: the posted one, or a newer one that is `ready` or was held in `posting` for 15 minutes. The list's waiting reason uses the same rule.
- `postAgentReview` answers `nothing`, not `failed`, when the preflight right before the first write finds a change.
- `requeueAgentReview` refuses while another review of the MR is queued or running, in the same SQL statement, so no other process can come between.
- `holdAgentReviewRetry` moves a waiting retry when a poll sees a push. **Try now** clears the wait and stays cleared.
- No schema change.

## A push after the agent approved

Since the Owner's decision of 2026-12-28 an MR the agent approved as the Owner is re-reviewed after a push like any other. An approval given by hand still stops re-reviews.

- GitLab does not say who pressed the button, so an MR counts as approved by the agent once any of its reviews has `approved = 1` (`agentApprovedKeys`), not only the newest: a re-review that finds problems is posted unapproved while the approval stands, and the push after it needs a review too. An approval given by hand after someone else took the agent's back therefore counts as the agent's.
- GitLab refuses a second approval while the first stands. All six approvals it had refused until 2026-12-28 were of this kind. The agent then reads `/approvals`, and records the review as approved when its own approval stands (told apart as under Withdrawing the approval); the Owner's never becomes the agent's this way.
- The Review Notice with a re-review's findings is dropped only for an approval the Author has not heard of yet. One announced earlier was given to older commits.

### Withdrawing the approval

With `review.approve`, a posted review that finds a serious problem takes back the approval the agent gave earlier (Owner's decision of 2026-12-28), so the MR cannot be merged on it.

- Serious: the review's own text leaves something above Minor (whatever `review.approveWhen` is) and the review is not ready to approve. A judge that failed is not enough, nor is the review's own "Ready to approve: no", which it also writes for a Minor.
- The agent's own: GitLab shows both approvals as the Owner's, so its `approved_at` must fall between 60 seconds before and 10 seconds after the agent recorded an approval (0.4 to 17 seconds before in 120 approvals). Otherwise, or without `approved_at`, the approval stays.
- Done only when GitLab shows the approval gone. Transient failures are retried within the run. If it still fails, the review's detail says to check GitLab and `alert.unapprove-failed` tells the Owner; it is not tried again later. Killing the agent between the last comment and the withdrawal loses it; a normal stop waits for it as long as launchd allows (about 20 seconds).
- The MR's reviews then lose their `approved` mark, so an approval after that counts as given by hand.

## Kept as it was

- An MR the Owner approved by hand is not re-reviewed (Owner's decision of 2026-10-20). GitLab refuses the approval when the head moved (409).
- A discarded review is not followed up, and a run that failed for good is not retried on its own.
- A change of the description alone queues a new run only while the review has not been posted.
- Once the first comment is sent, the rest follow: half a review is worse than one that names the commit it read.
