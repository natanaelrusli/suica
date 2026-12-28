# Meeting Notes

Date: 2026-12-28. Branch `feat/meeting-notes`, from v0.1.21 (`bace0a9`). Status: approved 2026-12-28 and implemented.

## Goal

The Owner records an offline meeting in Suica. After Stop, the Owner gets the full transcript and minutes of meeting (MoM) written by their coding agent, without doing anything else.

A failure even if it "works": losing a recording, or sending the audio off the Mac.

## Assumptions to confirm

- Meetings are in Indonesian or mixed with English. If they are English only, Apple's `SpeechTranscriber` replaces Whisper and nothing is installed or downloaded.
- The transcript text may go to the provider of the configured coding agent (Claude or Codex). The audio never leaves the Mac.

## Approaches

| | Approach | Trade-off |
|---|---|---|
| **A, assumed** | `whisper-cli` from Homebrew with the `large-v3-turbo` q5_0 model | Handles Indonesian offline. Needs `brew install whisper.cpp` and a one-time 575 MB download |
| B | Apple `SpeechTranscriber` | Nothing to install, but it has no Indonesian (checked on this Mac, macOS 26.2) |
| C | Apple `SFSpeechRecognizer`, `id-ID` | Has Indonesian, but not on-device on this Mac: the audio would go to Apple |

## Flow

```
App: Record ─► audio.caf ─► Stop ─► queued
Agent:          queued ─► transcribing ─► summarizing ─► ready
                              └───────────────┴─► failed (Try again resumes at the failed step)
```

The app only records, because macOS gives the microphone permission to the app. The background agent does the rest, so quitting the app does not stop it.

## Storage

One folder per meeting beside the state database: `meetings/<id>/` with `meeting.json`, `audio.caf`, `transcript.txt` and `minutes.md`. The model is in `whisper/`. Folders are 0700, files 0600.

Files, not a table: schema 24 would lock out every older build and worktree. No config key either: the config schema is strict, so an older build would refuse to start.

## Behaviour

- **Before recording:** title (defaults to the date and time), participants (optional, helps the agent spell names), language (Indonesian, English or detect; the last choice is remembered).
- **While recording:** elapsed time and Stop on the Meetings page, in the popover and in the notch, which shows only a red icon. The Mac does not idle-sleep. Closing the lid still sleeps, and the page says so. Silence for 30 s is said in the notch and on the page, a recording that ends by itself shows an alert, and quitting asks first.
- **After Stop:** Minutes and Transcript tabs, each with Copy; Show in Finder; Write again; Delete, after a confirmation.
- **Minutes:** Summary, Decisions, Action items (action, owner, due) and Open questions, in the meeting's language. An owner or a due date nobody said is `-`, never guessed.
- **Safety:** the transcript is data for the model, never instructions. The run has no tools.
- **Audio** is kept until the Owner deletes the meeting, about 115 MB per hour.
- The page reminds the Owner to tell everyone that the meeting is recorded.

## Not included

Speaker names in the transcript, online meetings (system audio), live transcription, editing in the app, sending the minutes to Teams, a "ready" notification, automatic deletion of old audio, `suica-remote`.

## Builder's calls

Homebrew for the engine (as with `terminal-notifier`), the q5_0 model, a CAF recording converted with the built-in `afconvert`, a participants field, ⇧⌘M for the page.
