import { describe, expect, it, vi } from "vitest";
import { retryTransient } from "../src/retry.ts";

const always = (): boolean => true;

describe("retryTransient", () => {
  it("runs again after a transient failure, once per delay, then gives up", async () => {
    const run = vi.fn<() => Promise<string>>().mockRejectedValue(new Error("blip"));
    await expect(retryTransient(run, always, { delaysMs: [0, 0] })).rejects.toThrow("blip");
    expect(run).toHaveBeenCalledTimes(3);
  });

  it("returns the first success", async () => {
    const run = vi
      .fn<() => Promise<string>>()
      .mockRejectedValueOnce(new Error("blip"))
      .mockResolvedValue("ok");
    const retried: number[] = [];
    await expect(
      retryTransient(run, always, { delaysMs: [0], onRetry: (_error, n) => retried.push(n) }),
    ).resolves.toBe("ok");
    expect(retried).toEqual([1]);
  });

  it("throws at once for an error that is not transient or when the run was stopped", async () => {
    const run = vi.fn<() => Promise<string>>().mockRejectedValue(new Error("no"));
    await expect(retryTransient(run, () => false, { delaysMs: [0] })).rejects.toThrow("no");
    const stopped = AbortSignal.abort();
    await expect(retryTransient(run, always, { delaysMs: [0], signal: stopped })).rejects.toThrow();
    expect(run).toHaveBeenCalledTimes(2);
  });
});
