import { existsSync, mkdtempSync, readFileSync, readdirSync, rmSync, writeFileSync } from "node:fs";
import { tmpdir } from "node:os";
import { join } from "node:path";
import { afterEach, beforeEach, describe, expect, it } from "vitest";
import type { Exec, ExecOptions } from "../src/exec.ts";
import { SPEECH_MODEL, VAD_MODEL } from "../src/meetings/engine.ts";
import { formatTranscript, transcribe } from "../src/meetings/transcribe.ts";

const FIXTURE = readFileSync("test/fixtures/whisper-output.json", "utf8");
const SILENT = '{"transcription":[]}';
const SECONDS = 1800;

let dir: string;
beforeEach(() => {
  dir = mkdtempSync(join(tmpdir(), "suica-transcribe-"));
  writeFileSync(join(dir, "audio.caf"), "recording");
});
afterEach(() => rmSync(dir, { recursive: true, force: true }));

interface Call {
  readonly file: string;
  readonly args: readonly string[];
  readonly options: ExecOptions;
}

function run(json: string, failing?: "afconvert" | "whisper-cli") {
  const calls: Call[] = [];
  const exec: Exec = (file, args, options) => {
    calls.push({ file, args, options });
    if (failing !== undefined && file.endsWith(failing)) return Promise.reject(new Error("exit 1"));
    if (file.endsWith("afconvert"))
      writeFileSync(args.at(-1) ?? "", Buffer.alloc(44 + SECONDS * 32_000));
    else writeFileSync(`${args[args.indexOf("-of") + 1] ?? ""}.json`, json);
    return Promise.resolve({ stdout: "", stderr: "" });
  };
  const result = transcribe({
    audio: join(dir, "audio.caf"),
    wav: join(dir, "audio.wav"),
    language: "id",
    cliPath: "/opt/homebrew/bin/whisper-cli",
    modelDir: "/models",
    exec,
  });
  return { result, calls };
}

describe("formatTranscript", () => {
  it("puts one timed sentence on each line and drops empty ones", () => {
    expect(formatTranscript(FIXTURE)).toBe(
      [
        "[00:00:00] Selamat pagi, kita mulai meeting-nya.",
        "[00:01:12] API sudah selesai, tinggal code review.",
        "[01:02:05] Terima kasih.",
      ].join("\n"),
    );
  });

  it("is empty without speech", () => {
    expect(formatTranscript('{"transcription":[{"offsets":{"from":0,"to":9},"text":"  "}]}')).toBe(
      "",
    );
  });
});

describe("transcribe", () => {
  it("transcribes on this Mac in the chosen language and leaves only the recording", async () => {
    const { result, calls } = run(FIXTURE);
    await expect(result).resolves.toMatchObject({ durationSeconds: SECONDS });
    expect(calls.map((call) => call.file)).toEqual([
      "/usr/bin/afconvert",
      "/opt/homebrew/bin/whisper-cli",
    ]);
    const args = calls[1]?.args.join(" ") ?? "";
    expect(args).toContain(`-m /models/${SPEECH_MODEL.name} -l id`);
    expect(args).toContain(`--vad -vm /models/${VAD_MODEL.name}`);
    expect(calls[1]?.options.timeoutMs).toBe(3 * SECONDS * 1000);
    expect(readdirSync(dir)).toEqual(["audio.caf"]);
  });

  it.each([
    ["silence", () => run(SILENT), "No speech was heard in this recording."],
    ["a broken recording", () => run("", "afconvert"), "The recording could not be read."],
    ["a crash", () => run("", "whisper-cli"), "The recording could not be transcribed."],
    ["a damaged answer", () => run("{"), "The recording could not be transcribed."],
  ])("says what went wrong with %s and keeps the recording", async (_name, start, message) => {
    await expect(start().result).rejects.toThrow(message);
    expect(existsSync(join(dir, "audio.caf"))).toBe(true);
    expect(readdirSync(dir)).toEqual(["audio.caf"]);
  });
});
