import { haversineMeters } from "./geo";
const SESSION_GAP_MINUTES = 15;
const STOP_RADIUS_METERS = 75;
const STOP_MIN_MINUTES = 10;
const MIN_SESSION_POINTS = 2;
const MIN_SESSION_DISTANCE_METERS = 50;
// GPS speed readings below walking pace are dominated by positional drift
// while parked, not real movement, even when accumulated "distance" clears
// MIN_SESSION_DISTANCE_METERS.
const MIN_SESSION_TOP_SPEED = 2.0;
// Summed point-to-point distance counts every GPS wobble, so a phone sitting
// indoors can "travel" hundreds of metres in a zigzag. A real trip also gets
// somewhere: it must reach at least this far from where it started (the same
// radius the engine's geofence uses to begin a trip).
const MIN_SESSION_EXTENT_METERS = 150;
// The engine only ends a trip after minutes without displacement, and what it
// records meanwhile (indoors, GPS bounces around the building) has already been
// uploaded. A trip's slow ending that stays inside one small box for this long
// is that wait, not travel.
const ARRIVAL_BOX_METERS = 125;
const ARRIVAL_MIN_MINUTES = 4;
const ARRIVAL_MAX_SPEED = 2.5;

// Liveness/on-demand fixes taken while stationary — never part of a trip.
const NON_TRIP_SOURCES = new Set(["heartbeat", "ping"]);

export interface HistoryPoint {
  recordedAt: string;
  latitude: number;
  longitude: number;
  speed: number;
  heading: number | null;
  accuracy?: number | null;
  source?: string | null;
}

export interface LocationSession {
  startAt: string;
  endAt: string;
  durationSeconds: number;
  distanceMeters: number;
  avgSpeed: number;
  topSpeed: number;
  pointCount: number;
  points: HistoryPoint[];
}

function minutesBetween(a: HistoryPoint, b: HistoryPoint): number {
  return (
    (new Date(b.recordedAt).getTime() - new Date(a.recordedAt).getTime()) /
    60000
  );
}

/** Diagonal of the bounding box around `points`. */
function boxDiagonalMeters(
  minLat: number,
  maxLat: number,
  minLon: number,
  maxLon: number,
): number {
  return haversineMeters(
    { latitude: minLat, longitude: minLon },
    { latitude: maxLat, longitude: maxLon },
  );
}

/** Ends a trip where it arrived, dropping the wander recorded afterwards. */
function trimArrival(points: HistoryPoint[]): HistoryPoint[] {
  const last = points[points.length - 1];
  if (!last) return points;

  let arrival = points.length - 1;
  let minLat = last.latitude;
  let maxLat = last.latitude;
  let minLon = last.longitude;
  let maxLon = last.longitude;
  for (let i = points.length - 1; i >= 0; i -= 1) {
    const p = points[i];
    minLat = Math.min(minLat, p.latitude);
    maxLat = Math.max(maxLat, p.latitude);
    minLon = Math.min(minLon, p.longitude);
    maxLon = Math.max(maxLon, p.longitude);
    if (
      p.speed >= ARRIVAL_MAX_SPEED ||
      boxDiagonalMeters(minLat, maxLat, minLon, maxLon) > ARRIVAL_BOX_METERS
    ) {
      break;
    }
    arrival = i;
  }

  if (minutesBetween(points[arrival], last) < ARRIVAL_MIN_MINUTES) {
    return points;
  }
  const trimmed = points.slice(0, arrival + 1);
  // Trimming tidies a trip's end; it must never be why a trip disappears.
  return extentMeters(trimmed) < MIN_SESSION_EXTENT_METERS ? points : trimmed;
}

/** How far the trip ever got from where it started. */
function extentMeters(points: HistoryPoint[]): number {
  return points.reduce(
    (farthest, p) => Math.max(farthest, haversineMeters(points[0], p)),
    0,
  );
}

function summarize(recorded: HistoryPoint[]): LocationSession | null {
  const points = trimArrival(recorded);
  if (points.length < MIN_SESSION_POINTS) {
    return null;
  }

  let distanceMeters = 0;
  let topSpeed = 0;
  let speedSum = 0;
  for (let i = 0; i < points.length; i += 1) {
    speedSum += points[i].speed;
    topSpeed = Math.max(topSpeed, points[i].speed);
    if (i > 0) {
      distanceMeters += haversineMeters(points[i - 1], points[i]);
    }
  }

  if (
    distanceMeters < MIN_SESSION_DISTANCE_METERS ||
    extentMeters(points) < MIN_SESSION_EXTENT_METERS ||
    // Judged on everything recorded, so that trimming can't fail this.
    !recorded.some((p) => p.speed >= MIN_SESSION_TOP_SPEED)
  ) {
    return null;
  }

  const startAt = points[0].recordedAt;
  const endAt = points[points.length - 1].recordedAt;
  const durationSeconds = Math.max(
    0,
    (new Date(endAt).getTime() - new Date(startAt).getTime()) / 1000,
  );

  return {
    startAt,
    endAt,
    durationSeconds,
    distanceMeters,
    // Points are recorded adaptively (dense in turns, sparse on straights),
    // so a per-sample mean would be biased towards slow, twisty stretches.
    avgSpeed:
      durationSeconds > 0
        ? distanceMeters / durationSeconds
        : speedSum / points.length,
    topSpeed,
    pointCount: points.length,
    points,
  };
}

/**
 * Groups time-ordered points into movement sessions.
 *
 * Points from the native tracking engine carry explicit `trip_start` /
 * `trip_end` markers, which are authoritative. For older data (and as a
 * safety net) sessions also split on long gaps, on a stop with no points in
 * between (the engine records nothing while parked), or on a sustained stop
 * cluster (staying within STOP_RADIUS_METERS of an anchor for at least
 * STOP_MIN_MINUTES).
 */
export function buildSessions(allPoints: HistoryPoint[]): LocationSession[] {
  const points = allPoints.filter((p) => !NON_TRIP_SOURCES.has(p.source ?? ""));
  const sessions: LocationSession[] = [];
  let current: HistoryPoint[] = [];
  let stopAnchor: HistoryPoint | null = null;
  let stopStartIndex = -1;

  const flush = (): void => {
    const session = summarize(current);
    if (session) {
      sessions.push(session);
    }
    current = [];
    stopAnchor = null;
    stopStartIndex = -1;
  };

  for (const point of points) {
    if (point.source === "trip_start" && current.length > 0) {
      flush();
    }

    if (current.length === 0) {
      current.push(point);
      if (point.source === "trip_end") {
        flush();
      }
      continue;
    }

    const previous = current[current.length - 1];
    const gapMinutes = minutesBetween(previous, point);

    if (gapMinutes > SESSION_GAP_MINUTES) {
      flush();
      current.push(point);
      continue;
    }

    // Parked with nothing recorded in between: a long silence that ends
    // where it started is a stop, not a slow stretch of the same trip.
    if (
      gapMinutes >= STOP_MIN_MINUTES &&
      haversineMeters(previous, point) <= STOP_RADIUS_METERS
    ) {
      flush();
      current.push(point);
      continue;
    }

    if (stopAnchor === null) {
      stopAnchor = previous;
      stopStartIndex = current.length - 1;
    }

    if (haversineMeters(stopAnchor, point) > STOP_RADIUS_METERS) {
      // Left the stop cluster: if it lasted long enough, end the session here.
      const stopDurationMinutes = minutesBetween(stopAnchor, previous);
      if (stopDurationMinutes >= STOP_MIN_MINUTES) {
        const sessionPoints = current.slice(0, stopStartIndex + 1);
        const session = summarize(sessionPoints);
        if (session) {
          sessions.push(session);
        }
        // Discard the intermediate stationary points; resume the next
        // session from the departure point (the stop anchor) onward.
        current = [stopAnchor];
      }
      stopAnchor = null;
      stopStartIndex = -1;
    }

    current.push(point);

    if (point.source === "trip_end") {
      flush();
    }
  }

  flush();

  return sessions;
}
