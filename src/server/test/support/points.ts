// Shared point fixture for the session, leaderboard and dwell tests.

/** A fixed origin so every test's timestamps are reproducible. */
export const TEST_ORIGIN_MS = Date.parse("2026-10-01T08:00:00.000Z");

/**
 * A point `northMeters` north of the origin, at `atMs`.
 * ~111 m per 0.001° of latitude.
 */
export function basePoint(
  atMs: number,
  northMeters: number,
  speed: number,
  source: string | null = "move",
): {
  recordedAt: string;
  latitude: number;
  longitude: number;
  speed: number;
  source: string | null;
} {
  return {
    recordedAt: new Date(atMs).toISOString(),
    latitude: 45 + northMeters / 111_195,
    longitude: 7,
    speed,
    source,
  };
}
