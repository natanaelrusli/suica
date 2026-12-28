import { afterEach, describe, expect, it, vi } from "vitest";
import { awakeTimeout, defaultExec } from "../src/exec.ts";

describe("defaultExec", () => {
  it("passes each stdout line on as it arrives, the last one too, and still returns stdout whole", async () => {
    const lines: string[] = [];
    const result = await defaultExec("printf", ["one\\ntwo\\nthree"], {
      timeoutMs: 5000,
      onStdoutLine: (line) => lines.push(line),
    });
    expect(lines).toEqual(["one", "two", "three"]);
    expect(result.stdout).toBe("one\ntwo\nthree");
  });

  it("stops a child that runs out of time and reports it as killed, not as a cancel", async () => {
    await expect(defaultExec("sleep", ["5"], { timeoutMs: 50 })).rejects.toMatchObject({
      killed: true,
      code: undefined,
    });
    const cancel = new AbortController();
    const run = defaultExec("sleep", ["5"], { timeoutMs: 5000, signal: cancel.signal });
    cancel.abort();
    await expect(run).rejects.toMatchObject({ code: "ABORT_ERR" });
  });
});

describe("awakeTimeout", () => {
  afterEach(() => {
    vi.useRealTimers();
  });

  it("does not count a sleep of the Mac", () => {
    vi.useFakeTimers();
    const onTimeout = vi.fn();
    awakeTimeout(60_000, onTimeout);
    vi.advanceTimersByTime(20_000);
    // A sleep: the clock jumps, and on waking only the timer that was running fires.
    vi.setSystemTime(Date.now() + 75 * 60_000);
    vi.advanceTimersByTime(39_000);
    expect(onTimeout).not.toHaveBeenCalled();
    vi.advanceTimersByTime(1_000);
    expect(onTimeout).toHaveBeenCalledOnce();
  });
});
