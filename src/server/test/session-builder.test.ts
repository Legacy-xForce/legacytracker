import assert from "node:assert/strict";
import { test } from "node:test";

import {
  buildSessions,
  buildStops,
  type HistoryPoint,
} from "../src/services/session-builder";
import { basePoint, TEST_ORIGIN_MS } from "./support/points";

const T0 = TEST_ORIGIN_MS;

function point(
  minutes: number,
  northMeters: number,
  speed: number,
  source: string | null = "move",
): HistoryPoint {
  return {
    ...basePoint(T0 + minutes * 60_000, northMeters, speed, source),
    heading: 0,
  };
}

test("trip markers delimit sessions even without a time gap", () => {
  const sessions = buildSessions([
    point(0, 0, 0, "trip_start"),
    point(1, 500, 12),
    point(2, 1000, 0, "trip_end"),
    point(4, 1000, 0, "trip_start"),
    point(5, 1600, 14),
    point(6, 2200, 0, "trip_end"),
  ]);
  assert.equal(sessions.length, 2);
  assert.equal(sessions[0].pointCount, 3);
  assert.equal(sessions[1].pointCount, 3);
});

test("a silent stop that ends where it started splits the session", () => {
  // Engine records nothing while parked: 12 minutes of silence, 20 m apart.
  const sessions = buildSessions([
    point(0, 0, 10),
    point(1, 600, 12),
    point(13, 620, 3),
    point(14, 1200, 13),
  ]);
  assert.equal(sessions.length, 2);
});

test("heartbeat and ping points never become part of a trip", () => {
  const sessions = buildSessions([
    point(0, 0, 0, "heartbeat"),
    point(1, 0, 0, "trip_start"),
    point(2, 700, 15),
    point(3, 1400, 0, "trip_end"),
    point(4, 1405, 0, "ping"),
  ]);
  assert.equal(sessions.length, 1);
  assert.equal(sessions[0].pointCount, 3);
});

test("average speed is distance over time, not a per-sample mean", () => {
  // Dense slow samples followed by one fast stretch: a sample mean would
  // badly understate the trip's speed.
  const sessions = buildSessions([
    point(0, 0, 2, "trip_start"),
    point(0.25, 30, 2),
    point(0.5, 60, 2),
    point(0.75, 90, 2),
    point(10, 6090, 0, "trip_end"),
  ]);
  assert.equal(sessions.length, 1);
  const s = sessions[0];
  assert.ok(Math.abs(s.avgSpeed - s.distanceMeters / s.durationSeconds) < 1e-9);
  assert.ok(s.avgSpeed > 9.5 && s.avgSpeed < 10.5);
});

test("parked GPS drift is not reported as a trip", () => {
  const sessions = buildSessions([
    point(0, 0, 0.3),
    point(1, 30, 0.5),
    point(2, 5, 0.4),
    point(3, 40, 0.2),
  ]);
  assert.equal(sessions.length, 0);
});

test("a zigzag of GPS jitter that never leaves the spot is not a trip", () => {
  // Plenty of path length and reported speed, but never more than ~100 m from the start.
  const sessions = buildSessions([
    point(0, 0, 0, "trip_start"),
    point(0.5, 100, 3),
    point(1, -60, 3),
    point(1.5, 90, 3),
    point(2, -50, 3),
    point(3, 20, 0, "trip_end"),
  ]);
  assert.equal(sessions.length, 0);
});

test("wander recorded while waiting for the stop is trimmed off the end", () => {
  // Modelled on issue #265: a real walk, then six minutes of indoor bouncing
  // at walking pace before the engine decided the trip was over.
  const bounce = [0, 40, -30, 25, -35, 45, -20, 30, -40, 10, 35, -25];
  const sessions = buildSessions([
    point(0, 0, 0, "trip_start"),
    point(2, 200, 3),
    point(4, 450, 4),
    point(6, 700, 1.3),
    ...bounce.map((offset, i) => point(6.5 + i * 0.5, 700 + offset, 1.2)),
  ]);

  assert.equal(sessions.length, 1);
  const end = sessions[0].points[sessions[0].points.length - 1];
  assert.equal(end.recordedAt, point(6, 700, 1.3).recordedAt);
  assert.equal(sessions[0].pointCount, 4);
});

test("a slow walk that keeps getting somewhere keeps its ending", () => {
  const sessions = buildSessions([
    point(0, 0, 0, "trip_start"),
    ...Array.from({ length: 10 }, (_, i) =>
      point(i + 1, (i + 1) * 60, i === 0 ? 2.2 : 1),
    ),
  ]);

  assert.equal(sessions[0].pointCount, 11);
});

test("a short slow approach is not mistaken for waiting", () => {
  const sessions = buildSessions([
    point(0, 0, 0, "trip_start"),
    point(2, 800, 12),
    point(3, 840, 1),
    point(5, 860, 1),
    point(6, 870, 0, "trip_end"),
  ]);

  assert.equal(sessions[0].pointCount, 5);
});

test("trimming the ending never makes a slow walk disappear", () => {
  // The only reading above walking jitter falls in the part that is cut off.
  const sessions = buildSessions([
    point(0, 0, 0, "trip_start"),
    point(1, 100, 1.2),
    point(2, 200, 1.3),
    point(3, 300, 1.2),
    point(4, 400, 1.1),
    point(5, 420, 2.4),
    point(7, 390, 0.5),
    point(10, 410, 0.1),
  ]);

  assert.equal(sessions.length, 1);
  assert.equal(sessions[0].pointCount, 4);
});

test("a parked hour between two trips is a stop with both times", () => {
  const points = [
    point(0, 0, 0, "trip_start"),
    point(1, 500, 12),
    point(2, 1000, 0, "trip_end"),
    point(62, 1010, 0, "trip_start"),
    point(63, 1600, 14),
    point(64, 2200, 0, "trip_end"),
  ];
  const sessions = buildSessions(points);
  const stops = buildStops(points, sessions);
  assert.equal(sessions.length, 2);
  assert.equal(stops.length, 1);
  assert.equal(stops[0].startAt, sessions[0].endAt);
  assert.equal(stops[0].endAt, sessions[1].startAt);
  assert.equal(stops[0].durationSeconds, 3600);
  // The median of the fixes recorded at the spot (1000 m and 1010 m north).
  assert.ok(Math.abs(stops[0].latitude - point(2, 1005, 0).latitude) < 1e-9);
  assert.ok(stops[0].pointCount >= 2);
});

test("a silent stop between trips is reported with its times", () => {
  const points = [
    point(0, 0, 10),
    point(1, 600, 12),
    point(13, 620, 3),
    point(14, 1200, 13),
  ];
  const sessions = buildSessions(points);
  const stops = buildStops(points, sessions);
  assert.equal(sessions.length, 2);
  assert.equal(stops.length, 1);
  assert.equal(stops[0].startAt, sessions[0].endAt);
  assert.equal(stops[0].endAt, sessions[1].startAt);
  assert.equal(stops[0].durationSeconds, 720);
});

test("a sustained stop shared by two sessions is still a stop", () => {
  // Points keep arriving while parked; the split sessions share the anchor
  // point, and the stay ends when the next trip leaves the spot.
  const points = [
    point(0, 0, 10),
    point(1, 1000, 12),
    point(2, 1010, 0.5),
    point(4, 1020, 0.5),
    point(6, 1005, 0.5),
    point(8, 1015, 0.5),
    point(10, 1010, 0.5),
    point(12, 1015, 0.5),
    point(13, 1600, 13),
  ];
  const sessions = buildSessions(points);
  const stops = buildStops(points, sessions);
  assert.equal(sessions.length, 2);
  assert.equal(sessions[0].endAt, sessions[1].startAt);
  assert.equal(stops.length, 1);
  assert.equal(stops[0].startAt, sessions[0].endAt);
  assert.equal(stops[0].endAt, point(13, 1600, 13).recordedAt);
  assert.equal(stops[0].durationSeconds, 720);
});

test("a pause under ten minutes is not a stop", () => {
  const points = [
    point(0, 0, 0, "trip_start"),
    point(1, 500, 12),
    point(2, 1000, 0, "trip_end"),
    point(7, 1000, 0, "trip_start"),
    point(8, 1600, 14),
    point(9, 2200, 0, "trip_end"),
  ];
  assert.equal(buildStops(points, buildSessions(points)).length, 0);
});

test("travelling unrecorded is not a stop at the old place", () => {
  // The next trip starts kilometres away: the gap was a phone that was off,
  // not a stay where the previous trip ended.
  const points = [
    point(0, 0, 0, "trip_start"),
    point(1, 500, 12),
    point(2, 1000, 0, "trip_end"),
    point(62, 5000, 0, "trip_start"),
    point(63, 5600, 14),
    point(64, 6200, 0, "trip_end"),
  ];
  assert.equal(buildStops(points, buildSessions(points)).length, 0);
});

test("a trip is left whole when trimming would shrink it to nothing", () => {
  const sessions = buildSessions([
    point(0, 0, 0, "trip_start"),
    point(1, 90, 2.2),
    point(2, 170, 1.2),
    point(5, 150, 0.5),
    point(8, 180, 0.1),
  ]);

  assert.equal(sessions.length, 1);
  assert.equal(sessions[0].pointCount, 5);
});
