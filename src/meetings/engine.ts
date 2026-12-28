import { createHash } from "node:crypto";
import { createReadStream, mkdirSync, renameSync, rmSync, statSync } from "node:fs";
import { join } from "node:path";
import type { Exec } from "../exec.ts";
import { isExecutableFile, searchDirs } from "../model-cli.ts";

/** whisper.cpp from Homebrew and the two models it needs, which are downloaded once. */

export interface ModelFile {
  readonly name: string;
  readonly url: string;
  readonly bytes: number;
  readonly sha256: string;
}

const HUB = "https://huggingface.co";

export const SPEECH_MODEL: ModelFile = {
  name: "ggml-large-v3-turbo-q5_0.bin",
  url: `${HUB}/ggerganov/whisper.cpp/resolve/5359861c739e955e79d9a303bcbc70fb988958b1/ggml-large-v3-turbo-q5_0.bin`,
  bytes: 574_041_195,
  sha256: "394221709cd5ad1f40c46e6031ca61bce88931e6e088c188294c6d5a55ffa7e2",
};

/** Cuts silence out before the speech model hears it, which would otherwise make words up. */
export const VAD_MODEL: ModelFile = {
  name: "ggml-silero-v6.2.0.bin",
  url: `${HUB}/ggml-org/whisper-vad/resolve/9ffd54a1e1ee413ddf265af9913beaf518d1639b/ggml-silero-v6.2.0.bin`,
  bytes: 885_098,
  sha256: "2aa269b785eeb53a82983a20501ddf7c1d9c48e33ab63a41391ac6c9f7fb6987",
};

const MODELS = [SPEECH_MODEL, VAD_MODEL];
const DOWNLOAD_TIMEOUT_MS = 60 * 60_000;

export interface EngineStatus {
  /** Absolute path of `whisper-cli`; null when it is not installed. */
  readonly cliPath: string | null;
  readonly modelReady: boolean;
  readonly downloadedBytes: number;
  readonly totalBytes: number;
}

function sizeOf(path: string): number {
  try {
    return statSync(path).size;
  } catch {
    return 0;
  }
}

/** Compares sizes only, so that asking is cheap: the checksum was checked before the rename. */
export function engineStatus(
  dir: string,
  dirs: readonly string[] = searchDirs(),
  files: readonly ModelFile[] = MODELS,
): EngineStatus {
  const installed = (file: ModelFile): boolean => sizeOf(join(dir, file.name)) === file.bytes;
  const sum = (count: (file: ModelFile) => number): number =>
    files.reduce((total, file) => total + count(file), 0);
  return {
    cliPath: dirs.map((folder) => join(folder, "whisper-cli")).find(isExecutableFile) ?? null,
    modelReady: files.every(installed),
    downloadedBytes: sum((file) =>
      installed(file) ? file.bytes : sizeOf(join(dir, `${file.name}.part`)),
    ),
    totalBytes: sum((file) => file.bytes),
  };
}

async function sha256(path: string): Promise<string> {
  const hash = createHash("sha256");
  for await (const chunk of createReadStream(path) as AsyncIterable<Buffer>) hash.update(chunk);
  return hash.digest("hex");
}

/** Downloads what is missing; a stopped download continues where it was. */
export async function downloadModels(
  dir: string,
  exec: Exec,
  files: readonly ModelFile[] = MODELS,
): Promise<void> {
  mkdirSync(dir, { recursive: true, mode: 0o700 });
  for (const file of files) {
    const target = join(dir, file.name);
    const part = `${target}.part`;
    if (sizeOf(target) === file.bytes) continue;
    // Two downloads at once can write too much, which no continuing repairs.
    if (sizeOf(part) > file.bytes) rmSync(part);
    // curl answers a request to continue a complete file with an error.
    if (sizeOf(part) !== file.bytes) {
      const only = ["--proto", "=https", "--proto-redir", "=https"];
      const args = ["--fail", "--silent", "--location", ...only, "--continue-at", "-"];
      try {
        await exec("/usr/bin/curl", [...args, "--output", part, file.url], {
          timeoutMs: DOWNLOAD_TIMEOUT_MS,
        });
      } catch {
        throw new Error("the download stopped, try again to continue it");
      }
    }
    if ((await sha256(part)) !== file.sha256) {
      rmSync(part, { force: true });
      throw new Error("the download was damaged, try again");
    }
    renameSync(part, target);
  }
}
