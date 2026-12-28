# Agent Reviews that survive sleep and a bad network

Date: 2026-12-24. Branch `feat/notch-ui`.

## Why

Of 61 failed Agent Reviews in the state database, 48 to 50 failed for a reason that passes by itself: the Mac slept during the run, the network was away, or a time limit ran out. A lid closed one minute into a review killed it at wake-up, an hour later. Another used up its retries within five seconds of a dark wake, before Wi-Fi was back. Thirteen finished reviews were lost because the MR changed meanwhile.

## What happens now

| What went wrong | What Suica does | Gives up |
|---|---|---|
| GitLab or the network could not be reached, or GitLab has no diff for the new commit yet | Back in the queue; tries again after 1, 2, 5, 10, then every 15 minutes | After a day and at least 8 tries |
| The model run came to nothing: stopped, timed out, over the usage limit, or the agent was killed | The same | After 3 such runs, since each costs tokens (_my call_) |
| The MR changed during the review | Back in the queue for `review.rereviewAfterMinutes` | After 3 such runs |
| Anything else, such as a refused SSH key, a draft or a diff over the limit | Fails or is skipped at once | |

- A review that waits holds nobody up: the next one in the queue runs.
- Time limits count only the time the Mac is awake (`awakeTimeout`). A child that ignores the request to stop is killed after five seconds.
- `caffeinate -i` holds off idle sleep during a review or a fix (`keep-awake.ts`). It does not keep the display on, and closing the lid still sleeps.
- `agent_review` has `retries`, `lost_runs` and `retry_at` (schema 23). An older Suica cannot open the database afterwards.
- `retryAt` is in the review list and in `suica state`. The app shows when it tries again and why, and **Try now** (the normal manual queueing) clears the wait. A waiting review does not make the app refresh faster, since it can wait all night.

## Kept as it was

- A review never posts on a commit it did not read, and the check that every file was covered stays.
- When a post may or may not have arrived, Suica never posts a second time by itself.
- Diffs over the coverage limits still fail: reviewing only a part must never lead to an automatic approval, and that needs its own design.
