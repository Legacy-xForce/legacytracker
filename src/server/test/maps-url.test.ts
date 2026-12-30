import assert from "node:assert/strict";
import { describe, it } from "node:test";

import {
  googleMapsUrl,
  MAPS_URL_MAX_WAYPOINTS,
} from "../src/services/maps-url";

const p = (i: number) => ({ latitude: 43 + i / 100, longitude: 11 + i / 100 });

describe("googleMapsUrl", () => {
  it("links origin, waypoints and destination by car", () => {
    const { url, dropped } = googleMapsUrl(p(0), [p(1), p(2)], p(3));
    const parsed = new URL(url);
    assert.equal(parsed.searchParams.get("api"), "1");
    assert.equal(parsed.searchParams.get("origin"), "43.000000,11.000000");
    assert.equal(parsed.searchParams.get("destination"), "43.030000,11.030000");
    assert.equal(
      parsed.searchParams.get("waypoints"),
      "43.010000,11.010000|43.020000,11.020000",
    );
    assert.equal(parsed.searchParams.get("travelmode"), "driving");
    assert.equal(dropped, 0);
  });

  it("passes the highway preference to navigation", () => {
    const { url } = googleMapsUrl(p(0), [], p(1), undefined, true);
    assert.equal(new URL(url).searchParams.get("avoid"), "highways");
  });

  it("leaves waypoints out when there are none", () => {
    const { url } = googleMapsUrl(p(0), [], p(1));
    assert.equal(new URL(url).searchParams.has("waypoints"), false);
  });

  it("keeps the first and last waypoint and spreads the rest when there are too many", () => {
    const many = Array.from({ length: 15 }, (_, i) => p(i + 1));
    const { url, dropped } = googleMapsUrl(p(0), many, p(20));
    const kept = new URL(url).searchParams.get("waypoints")!.split("|");
    assert.equal(kept.length, MAPS_URL_MAX_WAYPOINTS);
    assert.equal(dropped, 6);
    assert.equal(kept[0], "43.010000,11.010000");
    assert.equal(kept[kept.length - 1], "43.150000,11.150000");
    // Still in route order.
    assert.deepEqual([...kept].sort(), kept);
  });

  it("works with a limit of one or none", () => {
    assert.equal(googleMapsUrl(p(0), [p(1), p(2)], p(3), 1).dropped, 1);
    assert.equal(googleMapsUrl(p(0), [p(1), p(2)], p(3), 0).dropped, 2);
  });
});
