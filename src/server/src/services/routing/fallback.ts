import { CircuitBreaker } from "./circuit-breaker";
import { EstimateProvider } from "./estimate";
import type { OsrmClient } from "./osrm";
import type {
  LatLng,
  MatrixResult,
  RouteResult,
  RoutingProvider,
} from "./types";

export interface FallbackLogger {
  warn(message: string, detail?: unknown): void;
}

/**
 * OSRM first, the estimate when OSRM is down, slow, or cannot place a point.
 *
 * - A request that fails (network, timeout, bad reply) is answered with an
 *   estimate and counts towards the circuit breaker.
 * - A point OSRM cannot use (`unroutable`) or a pair it has no path for
 *   (`null`) is filled from the estimate for that pair only.
 *
 * It never rejects, so the planner always has numbers to work with; `source`
 * and `estimated` tell it how much to trust them.
 */
export class FallbackProvider implements RoutingProvider {
  constructor(
    private readonly osrm: OsrmClient,
    private readonly estimate: EstimateProvider = new EstimateProvider(),
    private readonly breaker: CircuitBreaker = new CircuitBreaker(),
    private readonly log: FallbackLogger = { warn() {} },
  ) {}

  async matrix(points: LatLng[], avoidHighways = false): Promise<MatrixResult> {
    if (points.length <= 1) {
      return {
        durations: points.map(() => [0]),
        distances: points.map(() => [0]),
        source: "osrm",
        estimated: [],
      };
    }
    if (!this.breaker.allow()) {
      return this.estimate.matrix(points);
    }
    let table;
    try {
      table = await this.osrm.table(points, avoidHighways);
    } catch (error) {
      if (!avoidHighways) this.breaker.failure();
      this.log.warn("[routing] OSRM /table failed; estimating", error);
      return this.estimate.matrix(points);
    }
    this.breaker.success();

    const guess = await this.estimate.matrix(points);
    const unroutable = new Set(table.unroutable);
    const n = points.length;
    const durations: number[][] = [];
    const distances: number[][] = [];
    const estimatedNodes = new Set<number>(unroutable);
    for (let i = 0; i < n; i++) {
      const durationRow: number[] = [];
      const distanceRow: number[] = [];
      for (let j = 0; j < n; j++) {
        const duration = table.durations[i][j];
        const distance = table.distances[i][j];
        const usable =
          i === j ||
          (!unroutable.has(i) &&
            !unroutable.has(j) &&
            typeof duration === "number" &&
            typeof distance === "number");
        if (!usable) {
          // No road between two points that both snapped: the pair is
          // disconnected in the extract; blame the pair's endpoints.
          if (!unroutable.has(i) && !unroutable.has(j)) {
            estimatedNodes.add(i);
            estimatedNodes.add(j);
          }
        }
        durationRow.push(usable ? (duration as number) : guess.durations[i][j]);
        distanceRow.push(usable ? (distance as number) : guess.distances[i][j]);
      }
      durations.push(durationRow);
      distances.push(distanceRow);
    }
    const estimated = [...estimatedNodes].sort((a, b) => a - b);
    return {
      durations,
      distances,
      source: estimated.length === n ? "estimate" : "osrm",
      estimated,
    };
  }

  async route(
    waypoints: LatLng[],
    avoidHighways = false,
  ): Promise<RouteResult> {
    if (waypoints.length < 2) {
      return this.estimate.route(waypoints);
    }
    if (!this.breaker.allow()) {
      return this.estimate.route(waypoints);
    }
    try {
      const route = await this.osrm.route(waypoints, avoidHighways);
      this.breaker.success();
      return { ...route, source: "osrm" };
    } catch (error) {
      if (!avoidHighways) this.breaker.failure();
      this.log.warn("[routing] OSRM /route failed; estimating", error);
      return this.estimate.route(waypoints);
    }
  }
}
