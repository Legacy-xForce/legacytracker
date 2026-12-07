export type RefreshOutcome = "updated" | "timeout";

export interface LocationRefreshOptions {
  /** How long to wait for the device to report in before giving up. */
  timeoutMs: number;
  /** Pushes the "refresh now" command to the user's devices. */
  send: (userId: string) => Promise<void>;
  onError?: (error: unknown) => void;
}

/**
 * Turns "ask a phone for a fresh position" into a request that finishes when
 * the phone has answered with a *new* fix.
 *
 * The phone replies through its normal upload, not to the request, so callers
 * register here first and `noteUpload` resolves them when a batch carrying a
 * position newer than the one we already held lands. Requests for the same
 * user share one push and one wait, so mashing the button can't storm a phone
 * that is already on its way.
 */
export class LocationRefreshCoordinator {
  private readonly pending = new Map<string, Promise<RefreshOutcome>>();
  private readonly resolvers = new Map<string, () => void>();
  private readonly baselines = new Map<string, string | null>();

  constructor(private readonly options: LocationRefreshOptions) {}

  /**
   * Waits for `userId`'s phone to take a fresh fix.
   *
   * `since` is the newest fix the server already held when the request was
   * made (ISO 8601), or null when it holds none. An upload that carries
   * nothing newer — a parked heartbeat re-sending the anchor, or an offline
   * backlog landing after the phone wakes — must not count as an answer, or
   * the caller reports a fresh position it never received.
   */
  request(
    userId: string,
    since: string | null = null,
  ): Promise<RefreshOutcome> {
    const existing = this.pending.get(userId);
    if (existing) {
      return existing;
    }

    const outcome = new Promise<RefreshOutcome>((resolve) => {
      const timer = setTimeout(() => finish("timeout"), this.options.timeoutMs);
      const finish = (result: RefreshOutcome) => {
        clearTimeout(timer);
        this.pending.delete(userId);
        this.resolvers.delete(userId);
        this.baselines.delete(userId);
        resolve(result);
      };
      this.resolvers.set(userId, () => finish("updated"));
    });
    this.pending.set(userId, outcome);
    this.baselines.set(userId, since);

    // Registered before sending, so an instant reply can't slip past.
    this.options.send(userId).catch((error) => this.options.onError?.(error));
    return outcome;
  }

  /**
   * Call after every ingested batch with the newest fix it carried. Only a fix
   * newer than the one held at request time completes the wait. Both times come
   * from the device's clock, so the comparison is unaffected by clock skew.
   */
  noteUpload(userId: string, recordedAt: string): void {
    const resolve = this.resolvers.get(userId);
    if (!resolve) return;
    const since = this.baselines.get(userId) ?? null;
    if (since !== null && recordedAt <= since) return;
    resolve();
  }
}
