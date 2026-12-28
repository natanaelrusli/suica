import type { Exec } from "./exec.ts";

/** The macOS app listens for this name (`PollSignal.swift`): keep both the same. */
const NAME = "com.madhani.suica.polling";
const TIMEOUT_MS = 2000;

/**
 * Tells the macOS app that a poll runs (1) or not (0), as the state of a Darwin notification. Best
 * effort: without the app, or off macOS, nobody listens and the poll goes on.
 */
export async function signalPolling(exec: Exec, polling: boolean): Promise<void> {
  const args = ["-s", NAME, polling ? "1" : "0", "-p", NAME];
  await exec("/usr/bin/notifyutil", args, { timeoutMs: TIMEOUT_MS }).catch(() => undefined);
}
