export type HistoryRangeResult =
  { ok: true; from: Date; to: Date } | { ok: false; error: string };

/**
 * The history query fetches rows newest-first with one extra row, so a capped
 * answer is distinguishable without a second COUNT. Keeps the newest `limit`
 * rows and returns them in the chronological order the session builder needs.
 */
export function capHistoryRows<T>(
  newestFirst: readonly T[],
  limit: number,
): { rows: T[]; truncated: boolean } {
  const truncated = newestFirst.length > limit;
  const rows = truncated ? newestFirst.slice(0, limit) : [...newestFirst];
  return { rows: rows.reverse(), truncated };
}

export interface HistoryRangeOptions {
  /**
   * When `from` is omitted, start this long before `to` (which defaults to
   * now). Without it both ends are required, as a deletion needs.
   */
  defaultWindowMs?: number;
  /** Clamp an over-long window to `maxWindowMs` instead of refusing it. */
  clamp?: boolean;
}

/**
 * Validates the `from`/`to` of a history read or deletion. A deletion requires
 * both ends; a read may default them. The window is always capped, so a
 * malformed request can never reach more than the configured maximum.
 */
export function parseHistoryRange(
  query: Record<string, string | undefined>,
  maxWindowMs: number,
  options: HistoryRangeOptions = {},
): HistoryRangeResult {
  const defaultWindowMs = options.defaultWindowMs;
  if (defaultWindowMs === undefined && (!query.from || !query.to)) {
    return { ok: false, error: "`from` and `to` are required" };
  }
  const to = query.to ? new Date(query.to) : new Date();
  const from = query.from
    ? new Date(query.from)
    : new Date(to.getTime() - (defaultWindowMs ?? 0));
  if (Number.isNaN(from.getTime()) || Number.isNaN(to.getTime())) {
    return { ok: false, error: "Invalid from/to timestamp" };
  }
  if (to.getTime() < from.getTime()) {
    return { ok: false, error: "`to` must be after `from`" };
  }
  if (to.getTime() - from.getTime() > maxWindowMs) {
    if (!options.clamp) {
      return { ok: false, error: "The time range is too long" };
    }
    return {
      ok: true,
      from: new Date(to.getTime() - maxWindowMs),
      to,
    };
  }
  return { ok: true, from, to };
}
