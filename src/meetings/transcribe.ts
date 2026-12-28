import { readFileSync, rmSync, statSync } from "node:fs";
import { join } from "node:path";
import { z } from "zod";
import type { Exec } from "../exec.ts";
import { SPEECH_MODEL, VAD_MODEL } from "./engine.ts";
import type { MeetingLanguage } from "./store.ts";

/** A failure whose message is shown to the Owner. */
export class MeetingFailure extends Error {}

export interface Transcript {
  readonly text: string;
  readonly durationSeconds: number;
}

const MINUTE_MS = 60_000;
/** It takes a fifth of the recording's length on an M5; a busy or older Mac needs longer. */
const TIMEOUT_PER_SECOND_MS = 3_000;
const SHORTEST_TIMEOUT_MS = 10 * MINUTE_MS;
/** 16 kHz, mono, 16 bits. */
const WAV_BYTES_PER_SECOND = 32_000;
const WAV_HEADER_BYTES = 44;

const outputSchema = z.object({
  transcription: z.array(z.object({ offsets: z.object({ from: z.number() }), text: z.string() })),
});

function clock(ms: number): string {
  const seconds = Math.floor(ms / 1000);
  return [Math.floor(seconds / 3600), Math.floor(seconds / 60) % 60, seconds % 60]
    .map((part) => String(part).padStart(2, "0"))
    .join(":");
}

/** One `[00:01:12] text` line for each segment of whisper-cli's JSON; empty without speech. */
export function formatTranscript(json: string): string {
  return outputSchema
    .parse(JSON.parse(json))
    .transcription.map(({ offsets, text }) => ({
      from: offsets.from,
      text: text.replace(/\s+/g, " ").trim(),
    }))
    .filter(({ text }) => text !== "")
    .map(({ from, text }) => `[${clock(from)}] ${text}`)
    .join("\n");
}

export async function transcribe(input: {
  audio: string;
  wav: string;
  language: MeetingLanguage;
  cliPath: string;
  modelDir: string;
  exec: Exec;
  signal?: AbortSignal;
}): Promise<Transcript> {
  const { audio, wav, exec } = input;
  const output = wav.replace(/\.wav$/, "");
  const stop = input.signal === undefined ? {} : { signal: input.signal };
  try {
    try {
      await exec("/usr/bin/afconvert", ["-f", "WAVE", "-d", "LEI16@16000", "-c", "1", audio, wav], {
        timeoutMs: SHORTEST_TIMEOUT_MS,
        ...stop,
      });
    } catch {
      throw new MeetingFailure("The recording could not be read.");
    }
    const seconds = (statSync(wav).size - WAV_HEADER_BYTES) / WAV_BYTES_PER_SECOND;
    let text: string;
    try {
      const model = ["-m", join(input.modelDir, SPEECH_MODEL.name), "-l", input.language];
      const silence = ["-sns", "--vad", "-vm", join(input.modelDir, VAD_MODEL.name)];
      await exec(input.cliPath, [...model, ...silence, "-np", "-oj", "-of", output, "-f", wav], {
        timeoutMs: Math.max(seconds * TIMEOUT_PER_SECOND_MS, SHORTEST_TIMEOUT_MS),
        ...stop,
      });
      text = formatTranscript(readFileSync(`${output}.json`, "utf8"));
    } catch {
      throw new MeetingFailure("The recording could not be transcribed.");
    }
    if (text === "") throw new MeetingFailure("No speech was heard in this recording.");
    return { text, durationSeconds: Math.round(seconds) };
  } finally {
    rmSync(wav, { force: true });
    rmSync(`${output}.json`, { force: true });
  }
}
