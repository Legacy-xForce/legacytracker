import type { LatLng } from "../geo";

export type { LatLng };

/** Where a result came from: the road network, or a straight-line guess. */
export type RoutingSource = "osrm" | "estimate";

export interface MatrixResult {
  /** `durations[i][j]`: seconds to drive from point i to point j. */
  durations: number[][];
  /** `distances[i][j]`: metres along that drive. */
  distances: number[][];
  /**
   * "osrm" when the road network answered for at least some pairs, "estimate"
   * when every number is a guess.
   */
  source: RoutingSource;
  /**
   * Indices of points the road network could not use (too far from any road,
   * or cut off from the rest of the extract). Every pair that involves one
   * is an estimate.
   */
  estimated: number[];
}

export interface RouteLeg {
  durationS: number;
  distanceM: number;
}

export interface RouteResult {
  /** Encoded polyline, precision 6 (OSRM `geometries=polyline6`). */
  polyline6: string;
  /** One leg per consecutive pair of waypoints. */
  legs: RouteLeg[];
  source: RoutingSource;
}

/**
 * What the ride planner needs from a routing engine. Implementations never
 * reject for an unreachable engine: they fall back to an estimate and say so
 * in `source`, so the planner can still answer.
 */
export interface RoutingProvider {
  /** Travel times and distances between every pair of `points`. */
  matrix(points: LatLng[], avoidHighways?: boolean): Promise<MatrixResult>;
  /** The driven route through `waypoints` in order. */
  route(waypoints: LatLng[], avoidHighways?: boolean): Promise<RouteResult>;
}

/** A routing engine that could not answer (network, timeout, bad reply). */
export class RoutingError extends Error {
  constructor(
    message: string,
    readonly status?: number,
  ) {
    super(message);
    this.name = "RoutingError";
  }
}
