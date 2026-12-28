# My Work

Date: 2026-12-24. Branch `feat/notch-ui`.

## Goal

Work spread over many worktrees gets forgotten. **Ports & Worktrees → My Work** shows every checkout with something that is only on this Mac, and drafts the daily standup from the same repositories.

## Unfinished work

`suica work list <repo>... --json` (contract `work.v1.json`) lists the worktrees of each repository and asks Git three things about each: `status --porcelain=v2 --branch`, how many commits of `HEAD` are on no remote-tracking branch, and when the last commit was made.

- It reads only, takes no Git locks and does not fetch, so it is right as of the last fetch.
- A branch with an upstream whose remote branch is gone was pushed once and then deleted, most likely by a merge. It stays in the list, last and grey, since Git cannot prove a squash merge (_my call_).
- A repository without a remote reports no unpushed commits, only changed files.
- It runs when the tab opens or on **Refresh**, never on a timer. 30 checkouts take under a second.

## Standup draft

`suica work standup <repo>... --json` (contract `standup.v1.json`) returns Markdown with **Done** and **Next**.

| Part | Source |
|---|---|
| Commits | `git log --branches` by each repository's `user.email`, written since midnight of the last working day (Friday's on a Monday); the first three subjects per repository |
| Reviewed, first approvals | Suica's history; an MR the agent never reviewed shows as its key |
| Next | Checkouts from the list above with a commit in that time, and how many MRs wait for the Owner's review |

The app shows it in an editor with **Copy**. Suica sends it nowhere.

## Not included

- Sending the draft to Teams.
- Commits made on another machine, and what was said in Teams or done in the planner.
- Committing, pushing or stashing from the list.
