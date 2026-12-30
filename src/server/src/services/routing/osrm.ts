import { RoutingError, type LatLng } from "./types";

export interface OsrmClientOptions {
  /** Base URL of osrm-routed, e.g. http://osrm:5000 (no trailing slash needed). */
  baseUrl: string;
  /** Per request; the planner must stay interactive. */
  timeoutMs?: number;
  /**
   * A point that snaps to a road farther away than this is treated as not
   * routable (in the sea, or outside the extract) instead of being teleported
   * onto the nearest road.
   */
  maxSnapMeters?: number;
  fetch?: typeof fetch;
}

/** What `/table` returns, with `null` where OSRM found no way. */
export interface OsrmTable {
  durations: (number | null)[][];
  distances: (number | null)[][];
  /** Points that snapped too far from a road. */
  unroutable: number[];
}

export interface OsrmRoute {
  polyline6: string;
  legs: { durationS: number; distanceM: number }[];
}

export const DEFAULT_OSRM_TIMEOUT_MS = 2_000;
export const DEFAULT_MAX_SNAP_METERS = 2_000;

/**
 * A thin HTTP client for osrm-routed (`/table/v1` and `/route/v1`, profile
 * `driving`). It throws [RoutingError] on anything that is not a clean answer;
 * the fallback layer decides what to do about it.
 */
export class OsrmClient {
  private readonly baseUrl: string;
  private readonly timeoutMs: number;
  private readonly maxSnapMeters: number;
  private readonly fetchImpl: typeof fetch;

  constructor(options: OsrmClientOptions) {
    this.baseUrl = options.baseUrl.replace(/\/+$/, "");
    this.timeoutMs = options.timeoutMs ?? DEFAULT_OSRM_TIMEOUT_MS;
    this.maxSnapMeters = options.maxSnapMeters ?? DEFAULT_MAX_SNAP_METERS;
    this.fetchImpl = options.fetch ?? fetch;
  }

  async table(points: LatLng[], avoidHighways = false): Promise<OsrmTable> {
    if (points.length === 0) {
      return { durations: [], distances: [], unroutable: [] };
    }
    const body = await this.get(
      `/table/v1/driving/${coordinates(points)}?annotations=duration,distance${avoidHighways ? "&exclude=motorway" : ""}`,
    );
    const durations = body.durations;
    const distances = body.distances;
    const sources = body.sources;
    if (
      !isMatrix(durations, points.length) ||
      !isMatrix(distances, points.length) ||
      !Array.isArray(sources) ||
      sources.length !== points.length
    ) {
      throw new RoutingError("OSRM /table returned an unexpected shape");
    }
    const unroutable: number[] = [];
    sources.forEach((source: { distance?: unknown }, index: number) => {
      if (
        typeof source?.distance === "number" &&
        source.distance > this.maxSnapMeters
      ) {
        unroutable.push(index);
      }
    });
    return { durations, distances, unroutable };
  }

  async route(waypoints: LatLng[], avoidHighways = false): Promise<OsrmRoute> {
    if (waypoints.length < 2) {
      throw new RoutingError("A route needs at least two waypoints");
    }
    const body = await this.get(
      `/route/v1/driving/${coordinates(waypoints)}` +
        `?overview=full&geometries=polyline6&steps=false${avoidHighways ? "&exclude=motorway" : ""}`,
    );
    const route = Array.isArray(body.routes) ? body.routes[0] : undefined;
    if (
      !route ||
      typeof route.geometry !== "string" ||
      !Array.isArray(route.legs) ||
      route.legs.length !== waypoints.length - 1
    ) {
      throw new RoutingError("OSRM /route returned an unexpected shape");
    }
    return {
      polyline6: route.geometry,
      legs: route.legs.map((leg: { duration: number; distance: number }) => ({
        durationS: Number(leg.duration),
        distanceM: Number(leg.distance),
      })),
    };
  }

  private async get(path: string): Promise<any> {
    let response: Response;
    try {
      response = await this.fetchImpl(this.baseUrl + path, {
        signal: AbortSignal.timeout(this.timeoutMs),
      });
    } catch (error) {
      const timedOut = (error as Error)?.name === "TimeoutError";
      throw new RoutingError(
        timedOut ? "OSRM timed out" : `OSRM is unreachable: ${String(error)}`,
      );
    }
    let body: unknown;
    try {
      body = await response.json();
    } catch {
      throw new RoutingError(
        `OSRM answered ${response.status} with a non-JSON body`,
        response.status,
      );
    }
    const code = (body as { code?: unknown })?.code;
    if (!response.ok || code !== "Ok") {
      throw new RoutingError(
        `OSRM answered ${response.status} ${String(code)}`,
        response.status,
      );
    }
    return body;
  }
}

/** `lon,lat;lon,lat…` at the precision OSRM keeps. */
function coordinates(points: LatLng[]): string {
  return points
    .map((p) => `${p.longitude.toFixed(6)},${p.latitude.toFixed(6)}`)
    .join(";");
}

function isMatrix(value: unknown, n: number): value is (number | null)[][] {
  return (
    Array.isArray(value) &&
    value.length === n &&
    value.every((row) => Array.isArray(row) && row.length === n)
  );
}
