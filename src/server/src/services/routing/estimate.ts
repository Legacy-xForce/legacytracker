import { haversineMeters } from "../geo";
import { encodePolyline } from "./polyline";
import type {
  LatLng,
  MatrixResult,
  RouteResult,
  RoutingProvider,
} from "./types";

export interface EstimateOptions {
  /** Roads are longer than the crow flies; about 1.3 on mixed rural roads. */
  roadFactor?: number;
  /** Average speed over the whole trip, towns and bends included. */
  speedKmh?: number;
}

export const DEFAULT_ROAD_FACTOR = 1.3;
export const DEFAULT_SPEED_KMH = 45;

/**
 * Straight-line travel estimates: haversine times a road factor, at an average
 * speed. Always available, never accurate; used when the road network can't
 * answer.
 */
export class EstimateProvider implements RoutingProvider {
  private readonly roadFactor: number;
  private readonly speedMps: number;

  constructor(options: EstimateOptions = {}) {
    this.roadFactor = options.roadFactor ?? DEFAULT_ROAD_FACTOR;
    this.speedMps = ((options.speedKmh ?? DEFAULT_SPEED_KMH) * 1000) / 3600;
  }

  /** Estimated drive between two points. */
  leg(a: LatLng, b: LatLng): { durationS: number; distanceM: number } {
    const distanceM = haversineMeters(a, b) * this.roadFactor;
    return { durationS: distanceM / this.speedMps, distanceM };
  }

  async matrix(points: LatLng[]): Promise<MatrixResult> {
    const n = points.length;
    const durations: number[][] = [];
    const distances: number[][] = [];
    for (let i = 0; i < n; i++) {
      durations.push(new Array<number>(n).fill(0));
      distances.push(new Array<number>(n).fill(0));
    }
    for (let i = 0; i < n; i++) {
      for (let j = i + 1; j < n; j++) {
        const { durationS, distanceM } = this.leg(points[i], points[j]);
        durations[i][j] = durations[j][i] = durationS;
        distances[i][j] = distances[j][i] = distanceM;
      }
    }
    return {
      durations,
      distances,
      source: "estimate",
      estimated: points.map((_, index) => index),
    };
  }

  async route(waypoints: LatLng[]): Promise<RouteResult> {
    const legs = [];
    for (let i = 1; i < waypoints.length; i++) {
      const { durationS, distanceM } = this.leg(waypoints[i - 1], waypoints[i]);
      legs.push({ durationS, distanceM });
    }
    return {
      polyline6: encodePolyline(waypoints),
      legs,
      source: "estimate",
    };
  }
}
