/** Waits before each retry, so a run makes at most `RETRY_DELAYS_MS.length + 1` attempts. */
export const RETRY_DELAYS_MS: readonly number[] = [1_000, 3_000];

/**
 * Runs `run` again after a short wait when it fails with an error `isTransient` accepts, up to one
 * retry per delay. A stopped run (`signal`) and any other error are thrown at once.
 */
export async function retryTransient<T>(
  run: () => Promise<T>,
  isTransient: (error: unknown) => boolean,
  options: {
    readonly delaysMs?: readonly number[] | undefined;
    readonly signal?: AbortSignal | undefined;
    readonly onRetry?: (error: unknown, attempt: number) => void;
  } = {},
): Promise<T> {
  const delays = options.delaysMs ?? RETRY_DELAYS_MS;
  for (let attempt = 0; ; attempt++) {
    try {
      return await run();
    } catch (error) {
      const delay = delays[attempt];
      if (delay === undefined || options.signal?.aborted === true || !isTransient(error)) {
        throw error;
      }
      options.onRetry?.(error, attempt + 1);
      await new Promise<void>((resolve) => setTimeout(resolve, delay));
    }
  }
}
