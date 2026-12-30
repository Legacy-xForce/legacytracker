import type {
  LatLng,
  MatrixResult,
  RouteResult,
  RoutingProvider,
} from "./types";

export interface CacheOptions {
  ttlMs?: number;
  maxEntries?: number;
  now?: () => number;
}

interface Entry<T> {
  expires: number;
  value: Promise<T>;
}

/** Points closer than this (about 11 m at 4 decimals) share a cache key. */
const KEY_DECIMALS = 4;

function pointKey(point: LatLng): string {
  return `${point.latitude.toFixed(KEY_DECIMALS)},${point.longitude.toFixed(KEY_DECIMALS)}`;
}

/**
 * Remembers what the road network said, so toggling drivers, seats or the mode
 * in the planner reuses the same matrix instead of asking again.
 *
 * - The matrix key ignores the order of the points: the same group in another
 *   order maps onto the same entry.
 * - Identical requests in flight share one call.
 * - Only answers that came from the road network are kept; an estimate (OSRM
 *   was down) is returned but not stored, so OSRM coming back takes effect at
 *   once.
 */
export class CachedRoutingProvider implements RoutingProvider {
  private readonly matrices = new Map<string, Entry<MatrixResult>>();
  private readonly routes = new Map<string, Entry<RouteResult>>();
  private readonly ttlMs: number;
  private readonly maxEntries: number;
  private readonly now: () => number;

  constructor(
    private readonly inner: RoutingProvider,
    options: CacheOptions = {},
  ) {
    this.ttlMs = options.ttlMs ?? 5 * 60_000;
    this.maxEntries = options.maxEntries ?? 64;
    this.now = options.now ?? Date.now;
  }

  async matrix(points: LatLng[], avoidHighways = false): Promise<MatrixResult> {
    // Sort by key so that point order does not matter; `order[k]` is the
    // request index of the k-th point in canonical order.
    const keys = points.map(pointKey);
    const order = points.map((_, index) => index);
    order.sort((a, b) =>
      keys[a] < keys[b] ? -1 : keys[a] > keys[b] ? 1 : a - b,
    );
    const canonicalKey = order.map((index) => keys[index]).join(";");
    const canonical = order.map((index) => points[index]);

    const value = await this.lookup(
      this.matrices,
      `${avoidHighways}:${canonicalKey}`,
      () => this.inner.matrix(canonical, avoidHighways),
      (result) => result.source === "osrm",
    );

    // Map the canonical matrix back onto the caller's order.
    const position = new Array<number>(points.length);
    order.forEach((requestIndex, canonicalIndex) => {
      position[requestIndex] = canonicalIndex;
    });
    const durations = points.map((_, i) =>
      points.map((_, j) => value.durations[position[i]][position[j]]),
    );
    const distances = points.map((_, i) =>
      points.map((_, j) => value.distances[position[i]][position[j]]),
    );
    return {
      durations,
      distances,
      source: value.source,
      estimated: value.estimated
        .map((canonicalIndex) => order[canonicalIndex])
        .sort((a, b) => a - b),
    };
  }

  route(waypoints: LatLng[], avoidHighways = false): Promise<RouteResult> {
    return this.lookup(
      this.routes,
      `${avoidHighways}:${waypoints.map(pointKey).join(";")}`,
      () => this.inner.route(waypoints, avoidHighways),
      (result) => result.source === "osrm",
    );
  }

  private async lookup<T>(
    store: Map<string, Entry<T>>,
    key: string,
    load: () => Promise<T>,
    keep: (value: T) => boolean,
  ): Promise<T> {
    const now = this.now();
    const hit = store.get(key);
    if (hit && hit.expires > now) {
      // Refresh recency: a Map iterates in insertion order.
      store.delete(key);
      store.set(key, hit);
      return hit.value;
    }
    const value = load();
    const entry: Entry<T> = { expires: now + this.ttlMs, value };
    store.set(key, entry);
    while (store.size > this.maxEntries) {
      const oldest = store.keys().next().value;
      if (oldest === undefined) break;
      store.delete(oldest);
    }
    try {
      const result = await value;
      if (!keep(result) && store.get(key) === entry) store.delete(key);
      return result;
    } catch (error) {
      if (store.get(key) === entry) store.delete(key);
      throw error;
    }
  }
}
