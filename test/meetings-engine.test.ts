import { createHash } from "node:crypto";
import {
  chmodSync,
  existsSync,
  mkdirSync,
  mkdtempSync,
  readFileSync,
  rmSync,
  writeFileSync,
} from "node:fs";
import { tmpdir } from "node:os";
import { join } from "node:path";
import { afterEach, beforeEach, describe, expect, it } from "vitest";
import type { Exec } from "../src/exec.ts";
import { SPEECH_MODEL, VAD_MODEL, downloadModels, engineStatus } from "../src/meetings/engine.ts";

let dir: string;
beforeEach(() => {
  dir = join(mkdtempSync(join(tmpdir(), "suica-engine-")), "whisper");
});
afterEach(() => rmSync(join(dir, ".."), { recursive: true, force: true }));

const BODY = "model bytes";
const FILE = {
  name: "small.bin",
  url: "https://models.example/small.bin",
  bytes: BODY.length,
  sha256: createHash("sha256").update(BODY).digest("hex"),
};

/** A curl that writes `body` where it was told to. */
function curl(body: string): { exec: Exec; calls: (readonly string[])[] } {
  const calls: (readonly string[])[] = [];
  const exec: Exec = (file, args) => {
    expect(file).toBe("/usr/bin/curl");
    calls.push(args);
    writeFileSync(args[args.indexOf("--output") + 1] ?? "", body);
    return Promise.resolve({ stdout: "", stderr: "" });
  };
  return { exec, calls };
}

describe("speech model download", () => {
  it("installs a model whose checksum matches", async () => {
    const { exec, calls } = curl(BODY);
    await downloadModels(dir, exec, [FILE]);
    expect(readFileSync(join(dir, FILE.name), "utf8")).toBe(BODY);
    expect(calls[0]).toEqual(expect.arrayContaining(["--fail", "--continue-at", "=https"]));
    await downloadModels(dir, exec, [FILE]);
    expect(calls).toHaveLength(1);
  });

  it("deletes a damaged download and says so", async () => {
    const { exec } = curl("model bytez");
    await expect(downloadModels(dir, exec, [FILE])).rejects.toThrow(
      "the download was damaged, try again",
    );
    expect(existsSync(join(dir, FILE.name))).toBe(false);
    expect(existsSync(join(dir, `${FILE.name}.part`))).toBe(false);
  });

  it("does not call curl for a complete part file", async () => {
    mkdirSync(dir);
    writeFileSync(join(dir, `${FILE.name}.part`), BODY);
    const { exec, calls } = curl("");
    await downloadModels(dir, exec, [FILE]);
    expect(calls).toHaveLength(0);
    expect(existsSync(join(dir, FILE.name))).toBe(true);
  });

  it("starts over when a part file is longer than the model", async () => {
    mkdirSync(dir);
    const part = join(dir, `${FILE.name}.part`);
    writeFileSync(part, `${BODY}${BODY}`);
    let existed: boolean | undefined;
    const { exec } = curl(BODY);
    await downloadModels(
      dir,
      (...call) => {
        existed = existsSync(part);
        return exec(...call);
      },
      [FILE],
    );
    expect(existed).toBe(false);
    expect(existsSync(join(dir, FILE.name))).toBe(true);
  });

  it("keeps a part file when the connection breaks", async () => {
    mkdirSync(dir);
    writeFileSync(join(dir, `${FILE.name}.part`), "mod");
    await expect(
      downloadModels(dir, () => Promise.reject(new Error("curl 56")), [FILE]),
    ).rejects.toThrow("the download stopped, try again to continue it");
    expect(existsSync(join(dir, `${FILE.name}.part`))).toBe(true);
  });
});

describe("engine status", () => {
  it("reports the bytes of a part file as progress", () => {
    mkdirSync(dir);
    writeFileSync(join(dir, `${FILE.name}.part`), "mod");
    expect(engineStatus(dir, [], [FILE])).toEqual({
      cliPath: null,
      modelReady: false,
      downloadedBytes: 3,
      totalBytes: BODY.length,
    });
  });

  it("finds whisper-cli and a complete model", () => {
    mkdirSync(dir);
    writeFileSync(join(dir, FILE.name), BODY);
    const cli = join(dir, "whisper-cli");
    writeFileSync(cli, "");
    chmodSync(cli, 0o755);
    expect(engineStatus(dir, [dir], [FILE])).toMatchObject({ cliPath: cli, modelReady: true });
  });

  it("pins both models to a revision", () => {
    for (const file of [SPEECH_MODEL, VAD_MODEL]) {
      expect(file.url).toMatch(/^https:\/\/huggingface\.co\/.+\/resolve\/[0-9a-f]{40}\//);
      expect(file.sha256).toMatch(/^[0-9a-f]{64}$/);
    }
  });
});
