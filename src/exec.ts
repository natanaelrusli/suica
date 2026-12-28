import { execFile } from "node:child_process";
import { promisify } from "node:util";

export interface ExecResult {
  readonly stdout: string;
  readonly stderr: string;
}

export interface ExecOptions {
  /** Time awake: while the Mac sleeps the clock stands still, so a sleep never uses a run's time up. */
  readonly timeoutMs: number;
  /** Working folder of the child; the caller's when absent. */
  readonly cwd?: string;
  /** Kills the child when aborted. */
  readonly signal?: AbortSignal;
  /** Called with each complete line of stdout as it arrives; stdout is still returned whole. */
  readonly onStdoutLine?: (line: string) => void;
}

export type Exec = (
  file: string,
  args: readonly string[],
  options: ExecOptions,
) => Promise<ExecResult>;

const execFileAsync = promisify(execFile);
const MAX_BUFFER_BYTES = 16 * 1024 * 1024;

/** How long a stopped child gets to end by itself before it is killed. */
const KILL_AFTER_MS = 5_000;
/** The longest single wait of the timeout: a sleep counts as one of these at most. */
const TIMEOUT_STEP_MS = 5_000;

/** Calls `onTimeout` after `ms` of time awake; returns how to call it off. */
export function awakeTimeout(ms: number, onTimeout: () => void): () => void {
  let left = ms;
  let timer: NodeJS.Timeout;
  const next = (): void => {
    const step = Math.min(left, TIMEOUT_STEP_MS);
    timer = setTimeout(() => {
      left -= step;
      if (left > 0) next();
      else onTimeout();
    }, step);
  };
  next();
  return () => clearTimeout(timer);
}

export const defaultExec: Exec = async (file, args, options) => {
  const timeout = new AbortController();
  const running = execFileAsync(file, [...args], {
    ...(options.cwd === undefined ? {} : { cwd: options.cwd }),
    signal:
      options.signal === undefined
        ? timeout.signal
        : AbortSignal.any([options.signal, timeout.signal]),
    maxBuffer: MAX_BUFFER_BYTES,
    encoding: "utf8",
  });
  const { child } = running;
  const stopClock = awakeTimeout(options.timeoutMs, () => timeout.abort());
  const onLine = options.onStdoutLine;
  let partial = "";
  if (onLine !== undefined) {
    running.child.stdout?.on("data", (chunk: string) => {
      const lines = (partial + chunk).split("\n");
      partial = lines.pop() ?? "";
      for (const line of lines) onLine(line);
    });
  }
  let result: ExecResult;
  try {
    result = await running;
  } catch (error) {
    // Asked to stop but still there: a child that ignores SIGTERM must not live on.
    if (child.pid !== undefined && child.exitCode === null && child.signalCode === null) {
      const kill = setTimeout(() => child.kill("SIGKILL"), KILL_AFTER_MS);
      child.once("exit", () => clearTimeout(kill));
    }
    throw timeout.signal.aborted && error instanceof Error
      ? Object.assign(error, { killed: true, code: undefined })
      : error;
  } finally {
    stopClock();
  }
  const { stdout, stderr } = result;
  if (onLine !== undefined && partial !== "") onLine(partial);
  return { stdout, stderr };
};

export interface ExecFailure {
  code?: string | number;
  killed?: boolean;
  stderr?: string;
}

/** Narrows the error thrown by `execFile` without trusting its shape. */
export function execFailure(error: unknown): ExecFailure {
  const failure: ExecFailure = {};
  if (typeof error !== "object" || error === null) return failure;
  if ("code" in error && (typeof error.code === "string" || typeof error.code === "number")) {
    failure.code = error.code;
  }
  if ("killed" in error && typeof error.killed === "boolean") failure.killed = error.killed;
  if ("stderr" in error && typeof error.stderr === "string") failure.stderr = error.stderr;
  return failure;
}
