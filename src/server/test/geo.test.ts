import { strict as assert } from "node:assert";
import test from "node:test";
import { haversineMeters, isValidCoordinate } from "../src/services/geo";

test("haversine distance is roughly right", () => {
  // 0.001 degrees of latitude is ~111 m.
  const d = haversineMeters(
    { latitude: 45, longitude: 9 },
    { latitude: 45.001, longitude: 9 },
  );
  assert.ok(d > 110 && d < 112, `got ${d}`);
  const p = { latitude: 45, longitude: 9 };
  assert.equal(haversineMeters(p, p), 0);
});

test("coordinates outside the globe are refused", () => {
  assert.equal(isValidCoordinate(45, 9), true);
  assert.equal(isValidCoordinate(90, 180), true);
  assert.equal(isValidCoordinate(-90, -180), true);
  assert.equal(isValidCoordinate(90.0001, 9), false);
  assert.equal(isValidCoordinate(-90.0001, 9), false);
  assert.equal(isValidCoordinate(45, 180.0001), false);
  assert.equal(isValidCoordinate(45, -180.0001), false);
});
