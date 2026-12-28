# System page: process details and safe quit

Date: 2026-12-10. Branch `feat/system-process-actions`.

## Goal

The System page's top-processes list says more about each process, and the user can quit one from the page, with guards that make a wrong click hard to do harm with.

## What the page shows

- Under each name: owner (**You** or **Other user**) and start time.
- Above the list: the count of all processes and of the user's own.
- Name is the bare executable name from `ps -c`; the full path is no longer in the tooltip because `ps -c` does not give it.

## Quit flow

1. **Quit process** (per row) opens a confirmation with the name and PID. It sends SIGTERM.
2. One second later the table is read again. If the process is still there, a second confirmation offers **Force quit** (SIGKILL).
3. Result shown in a line under the header: stopped, still running, already gone, not allowed, or not confirmed.

Rows that cannot be stopped keep their button, disabled, with the reason as tooltip.

## Guards (in `ProcessStopper`)

| Refusal | Rule |
|---|---|
| system | PID 0 or 1. Signals to PID 0 or -1 reach a whole group, so the call site also requires PID > 1. |
| other user | UID differs from the running user. |
| session | Name is launchd, loginwindow, WindowServer or kernel_task. |
| suica | Suica itself, a descendant of Suica by parent links, a name containing "suica", or a command line matching Suica's app bundle or `suica/src/{main,cli}.ts` (the agent runs under launchd, so the parent chain alone misses it; the Ports page uses the same rule). |
| unknown | The command line cannot be read just before the signal. |

Before any signal the stopper re-reads the table and requires the same PID, UID, start time and executable name (`isSameProcess`), so a reused PID is never signalled.

## Not done

- The row buttons do not read command lines, so the agent's row shows an enabled button; the refusal appears when it is pressed. Reading command lines for every row each sample would cost more than the page is worth.
- Zombie processes (exited, not yet reaped) can still appear in `ps` and be reported as still running; Force quit then reports them gone.
- Fan RPM and the memory breakdown were left out.

## Tests

`ProcessStopperTests`: each refusal, signal choice (SIGTERM, SIGKILL), identity change, gone, denied, failed errno, unconfirmed, unknown command line, and a real `/bin/sleep` child (refused as Suica's, then stopped).
