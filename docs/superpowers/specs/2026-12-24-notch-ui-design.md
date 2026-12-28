# Notch panel

Date: 2026-12-24. Branch `feat/notch-ui`.

## Goal

On a MacBook with a notch, Suica shows what the agent is doing around the notch, so the Owner sees it without opening the popover or the window.

## What it shows

The most pressing thing wins; `NotchStatus` in `SuicaCore` decides.

| State, first match wins | Left of the notch, icon | Words left / right |
|---|---|---|
| An agent waits for the Owner | An orange raised hand | `Needs approval` or `Has a question` / the thread |
| Suica's agent does not answer | A yellow warning sign | |
| Agent Review running | A pulsing review sign | |
| Agent Fix running | A pulsing wrench | `Fixing` / the MR |
| A T3 Code thread just ended (8 s) | A green check or a red cross | `Finished` or `Failed` / the thread |
| Paused | An orange pause sign | |
| A poll is running | Rippling green radio waves | |
| Messages wait for the Owner | An orange tray | |
| Nothing of the above | Nothing: only the bare notch | |

- The right side shows, in this order: a speech bubble with how many messages and agents need the Owner, a spinner during a review or fix, a Claude limit from 80% used, or turning arrows while polling.
- With words, the sides widen; they never open downwards. A long title is cut off with an ellipsis, and the card has it whole. The bare icons for reviewing, polling, paused and waiting messages stay narrow.
- The card has three tabs (2026-12-28). Under the tab bar, on every tab, stay a running recording, an error and a T3 Code database that cannot be read; at the bottom the buttons **Messages**, **To review** (opens Merge requests), **Pause**/**Resume** and **Open**. Beside the tabs stand **Polling** or **Paused** and Quit.

  | Tab | Shows |
  |---|---|
  | **MR** | Up to two running reviews with their latest step, up to two running fixes, the last two MRs the agent reviewed (`recentReviews` in `suica state`: ready or posted, one row per MR; a click opens it) |
  | **Agents**, with how many wait | Up to three waiting agents with what they ask, then others that wait and are not among them, such as Gemini CLI (orange), and working ones (green), up to four rows together (`suica office --json`, every 5 s while the tab is open; _my call_), up to two finished threads, Claude's limits |
  | **System Resources** | CPU, memory, disk, battery, download and upload, every 2 s while the tab is open; a click opens the System page |

- The card opens on the tab the notch talks about: Agents for a waiting or finished agent, MR for a review or fix; otherwise on the last tab used, MR at first (_my call_).
- A click opens the card. Resting the pointer on the notch opens it too, except while the notch is bare or Suica only polls or reviews. The click stays (_my call_), since the menu bar icon is hidden and the panel must still lead somewhere.
- The icons slide out of the notch when a poll starts and back in when it ends. A poll shows for at least 2 s, so it does not flash by, and for at most 2 minutes, in case the agent was killed in the middle of one (_my call_).
- **Paused** and waiting messages stay on the notch between polls (_my call_): the menu bar icon that would show them is hidden. That icon stays hidden while the notch is bare, or the menu bar would jump at every poll (_my call_).
- The menu bar icon hides while the panel shows, and comes back when it does not (setting off, lid closed, no notch).
- The card opens after the pointer has rested on the panel for 120 ms, so crossing it on the way to a menu does not open it (_my call_). It closes 220 ms after the pointer leaves.
- The card grows quietly out of the notch, its top edge fixed there and without a bounce, while its content fades in; closing is the same in reverse, and the content fades back towards the notch as it goes. Width, height and corners share one 0.6 s curve both ways, so they move as one and turn around smoothly half way. Appearance → Animation and Reduce Motion apply: fades only, or nothing.
- **Appearance → Menu bar → Show Suica around the notch** switches it off. On by default (_my call_).

## How it is built

- `NotchGeometry` (`SuicaCore`) turns the screen's frame and its `auxiliaryTopLeftArea`/`auxiliaryTopRightArea` into the notch rectangle and the panel's frames. A screen without both areas has no notch, and no panel. Sizes are never assumed: they come from the screen.
- `NotchController` (`NotchPanel.swift`) owns a borderless, non-activating `NSPanel` above the menu bar that joins every Space and full-screen apps. The window grows before the view opens and is cut down to what the view draws 1 s after a change, so the room around the card takes no clicks. The view itself always has the size of the open panel, so resizing the window cannot move it off the notch.
- The looping icons are Core Animation layers (`LoopingSymbol`), which the window server moves. SwiftUI's repeating symbol effects redrew the panel for every frame: 13 to 15% of a CPU core for as long as a review ran, against 0.0% now.
- The end of a poll also refreshes the app's state, so what the poll found shows at once instead of up to 30 s later.
- The panel reads the popover's `MenuModel`, so it shows what the popover shows.
- The agent says when a poll starts and ends (`src/poll-signal.ts`): it sets the state of the Darwin notification `com.madhani.suica.polling` to 1 or 0 and posts it with `notifyutil`. The app listens (`PollSignal`), so it needs no polling of its own. The agent and the app must both be new enough; with an older agent the icons never show for a poll.
- The scenes' `openWindow` action is kept by the menu bar label at launch (`LinkDelegate.openWindow`). The panel's buttons and `suica://` links use it, since the label that used to open the window for a link is gone while the icon hides. The icon hides only once that action is kept, so there is always a way in.
- macOS quits an app whose menu bar icon goes away, so `applicationShouldTerminate` refuses a quit nobody asked for while the panel stands in for the icon. The app's own quits go through `LinkDelegate.quit()`; the Dock, a logout and scripts send an Apple event.

## Agents that need the Owner

`suica office attention --json` (contract `attention.v1.json`) answers in one document; the app asks every 20 seconds and when the card opens.

| Part | Source | Notes |
|---|---|---|
| Waiting | Pending requests in T3 Code's `statev2.sqlite`; Claude Code's own session files for sessions outside T3 Code | A session T3 Code hosts is listed once |
| Finished | The last turn of each T3 Code thread, from the last 15 minutes | Not subagents; one that ended before Suica looked is not announced |
| Limits | `cachedUsageUtilization` in `~/.claude.json` | Only as fresh as Claude Code's last reading; the card says when it is over an hour old, and a window that has reset is left out |

- T3 Code's database is opened read-only. Its format is undocumented: when a query fails, `t3Readable` is false and the card says that waiting agents may be missing, rather than showing that none wait.
- An older CLI has no such command; the app then shows none of this.

## Ready to merge

The background agent reads `detailedMergeStatus` of the Owner's MRs in the poll it already makes, keeps the last status per MR in the state database's `meta` table (no schema change), and notifies on a change to `MERGEABLE`, `CONFLICT` or `NEED_REBASE`. States GitLab has not settled (`CHECKING`, `UNCHECKED`, …) keep the previous one, so a recheck is not news.

## Not included
- Answering an approval or a question from Suica: T3 Code offers no way in for another app. A click brings T3 Code forward; it has no link to one thread either.
- A reply box and changed files on a finished thread, for the same reason.
- Codex's limits: only Claude's are read.
- Gemini CLI and other agents outside T3 Code and Claude Code in the closed notch and the count beside **Agents**: they show only on the open tab, as `suica office attention` does not read them.
- A macOS notification for a waiting agent: the notch, the menu bar badge and the popover show it.

- Screens without a notch get no floating pill (_my call_: there the menu bar icon does the job).
- No actions on a running review (Cancel stays in the popover and the window).
- The popover's lists (Needs you, Recent) are not in the panel; **Messages** opens the Messages page. While the icon hides, the popover and its Capture idea button are out of reach; the window has both.
