import { spawn } from "node:child_process";

/**
 * Keeps the Mac from idle sleep until the returned function is called, or this process ends. The
 * display may still turn off, and closing the lid still sleeps.
 */
export function keepAwake(): () => void {
  const child = spawn("/usr/bin/caffeinate", ["-i", "-w", String(process.pid)], {
    stdio: "ignore",
  });
  // Best effort: without it the run only risks a sleep, which it survives.
  child.on("error", () => undefined);
  child.unref();
  return () => void child.kill();
}
