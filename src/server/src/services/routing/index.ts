import { CachedRoutingProvider } from "./cache";
import { EstimateProvider } from "./estimate";
import { FallbackProvider, type FallbackLogger } from "./fallback";
import { OsrmClient } from "./osrm";
import type { RoutingProvider } from "./types";

export * from "./types";
export { EstimateProvider } from "./estimate";
export { OsrmClient } from "./osrm";
export { FallbackProvider } from "./fallback";
export { CachedRoutingProvider } from "./cache";
export { CircuitBreaker } from "./circuit-breaker";
export { encodePolyline, decodePolyline } from "./polyline";

export interface RoutingEnv {
  OSRM_URL?: string;
  OSRM_TIMEOUT_MS?: string;
  ROUTING_ROAD_FACTOR?: string;
  ROUTING_SPEED_KMH?: string;
}

function positive(value: string | undefined): number | undefined {
  const n = Number(value);
  return value !== undefined && value !== "" && Number.isFinite(n) && n > 0
    ? n
    : undefined;
}

/**
 * Builds the provider from the environment: OSRM when `OSRM_URL` is set, the
 * estimate alone otherwise, cached either way.
 */
export function createRoutingProvider(
  env: RoutingEnv,
  log?: FallbackLogger,
): { provider: RoutingProvider; osrmConfigured: boolean } {
  const estimate = new EstimateProvider({
    roadFactor: positive(env.ROUTING_ROAD_FACTOR),
    speedKmh: positive(env.ROUTING_SPEED_KMH),
  });
  const url = env.OSRM_URL?.trim();
  if (!url) {
    return { provider: estimate, osrmConfigured: false };
  }
  const client = new OsrmClient({
    baseUrl: url,
    timeoutMs: positive(env.OSRM_TIMEOUT_MS),
  });
  return {
    provider: new CachedRoutingProvider(
      new FallbackProvider(client, estimate, undefined, log),
    ),
    osrmConfigured: true,
  };
}
