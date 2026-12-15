// Talks to a real osrm-routed serving the Geofabrik "centro" extract. Skipped
// unless OSRM_TEST_URL is set (docs/ride-planner.md, "Trying it locally"):
//
//   OSRM_TEST_URL=http://127.0.0.1:5000 npm test
import assert from "node:assert/strict";
import { describe, it } from "node:test";

import { planRide, type OptimizeResponse } from "../src/services/ride-planner";
import { parseRideRequest } from "../src/services/ride-request";
import { CachedRoutingProvider } from "../src/services/routing/cache";
import { FallbackProvider } from "../src/services/routing/fallback";
import { OsrmClient } from "../src/services/routing/osrm";
import { decodePolyline } from "../src/services/routing/polyline";
import type { LatLng } from "../src/services/routing/types";

const url = process.env.OSRM_TEST_URL;

const FLORENCE: LatLng = { latitude: 43.7696, longitude: 11.2558 };
const PISA: LatLng = { latitude: 43.7228, longitude: 10.4017 };
const SIENA: LatLng = { latitude: 43.3188, longitude: 11.3308 };
const AREZZO: LatLng = { latitude: 43.4631, longitude: 11.8803 };
const MILAN: LatLng = { latitude: 45.4642, longitude: 9.19 }; // outside the extract
const SEA: LatLng = { latitude: 43.0, longitude: 9.0 }; // Tyrrhenian Sea

describe("against a real OSRM", { skip: !url }, () => {
  const client = new OsrmClient({ baseUrl: url ?? "", timeoutMs: 5000 });

  it("times roads, not straight lines", async () => {
    const table = await client.table([FLORENCE, PISA, SIENA]);
    assert.deepEqual(table.unroutable, []);
    // Florence-Pisa is 69 km as the crow flies and about 93 km on the A11/FI-PI-LI.
    const [d, m] = [table.durations[0][1]!, table.distances[0][1]!];
    assert.ok(d > 3600 && d < 6000, `Florence-Pisa took ${d} s`);
    assert.ok(m > 85_000 && m < 105_000, `Florence-Pisa was ${m} m`);
    assert.equal(table.durations[0][0], 0);
    // Siena is closer to Florence than Pisa is, by road.
    assert.ok(table.durations[0][2]! < table.durations[0][1]!);
  });

  it("does not trust a point in the sea or outside the extract", async () => {
    const table = await client.table([FLORENCE, SEA, MILAN, SIENA]);
    assert.deepEqual(table.unroutable, [1, 2]);
  });

  it("draws the whole route and times every leg", async () => {
    const route = await client.route([FLORENCE, SIENA, PISA]);
    assert.equal(route.legs.length, 2);
    const line = decodePolyline(route.polyline6);
    assert.ok(line.length > 100, `only ${line.length} points`);
    for (const point of line) {
      assert.ok(point.latitude > 43 && point.latitude < 44.1);
      assert.ok(point.longitude > 10.3 && point.longitude < 11.6);
    }
    assert.ok(
      route.legs[0].distanceM > 60_000 && route.legs[0].distanceM < 100_000,
    );
  });

  it("marks only the unusable person as estimated", async () => {
    const provider = new FallbackProvider(client);
    const result = await provider.matrix([FLORENCE, MILAN, SIENA]);
    assert.equal(result.source, "osrm");
    assert.deepEqual(result.estimated, [1]);
    assert.ok(Number.isFinite(result.durations[0][1]));
    assert.ok(result.durations[0][2] < 6000); // Florence-Siena stays a road time
  });

  describe("a whole plan", () => {
    const NOW = new Date();
    const CABIN = "00000000-0000-4000-8000-00000000cab1";
    const fix = (point: LatLng) => ({
      ...point,
      recordedAt: new Date(NOW.getTime() - 60_000).toISOString(),
      lastSeenAt: null,
    });
    const people: Record<
      string,
      { name: string; fix: ReturnType<typeof fix>; home: LatLng }
    > = {
      ann: { name: "Ann", fix: fix(FLORENCE), home: FLORENCE },
      bob: { name: "Bob", fix: fix(PISA), home: PISA },
      cy: { name: "Cy", fix: fix(AREZZO), home: AREZZO },
    };
    const routing = new CachedRoutingProvider(new FallbackProvider(client));
    const deps = {
      callerId: "ann",
      now: NOW,
      routing,
      loadUsers: async (ids: readonly string[]) =>
        new Map(
          ids
            .filter((id) => people[id])
            .map((id) => [
              id,
              { id, name: people[id].name, fix: people[id].fix },
            ]),
        ),
      loadHomes: async (ids: readonly string[]) =>
        new Map(
          ids
            .filter((id) => people[id])
            .map((id) => [
              id,
              {
                checkpointId: `home-${id}`,
                name: `${people[id].name}'s home`,
                ...people[id].home,
              },
            ]),
        ),
      loadCheckpoints: async (ids: readonly string[]) =>
        new Map(
          ids.includes(CABIN)
            ? [[CABIN, { id: CABIN, name: "Cabin near Siena", ...SIENA }]]
            : [],
        ),
      isHidden: () => false,
    };

    async function plan(direction: "to_place" | "from_place") {
      const parsed = parseRideRequest(
        {
          trip: { direction, place: { checkpoint_id: CABIN } },
          mode: "balanced_detours",
          participants: [
            { user_id: "ann", role: "driver", passenger_seats: 3 },
            { user_id: "bob", role: "passenger" },
            { user_id: "cy", role: "passenger" },
          ],
        },
        NOW,
      );
      assert.ok(parsed.ok);
      const outcome = await planRide(deps, parsed.value);
      assert.equal(outcome.status, 200, JSON.stringify(outcome.body));
      return outcome.body as unknown as OptimizeResponse;
    }

    it("picks everyone up on the way to the place", async () => {
      const result = await plan("to_place");
      assert.equal(result.routing, "osrm");
      assert.deepEqual(result.warnings, []);
      assert.equal(result.routes.length, 1);
      const [route] = result.routes;
      assert.equal(route.stops[0].type, "start");
      assert.equal(
        route.stops[route.stops.length - 1].label,
        "Cabin near Siena",
      );
      assert.deepEqual(
        route.stops[route.stops.length - 1].passenger_ids?.slice().sort(),
        ["bob", "cy"],
      );
      const etas = route.stops.map((s) => Date.parse(s.eta));
      assert.deepEqual(
        [...etas].sort((a, b) => a - b),
        etas,
      );
      assert.ok(
        route.total_duration_s > 2 * 3600 && route.total_duration_s < 5 * 3600,
      );
      assert.ok(decodePolyline(route.polyline).length > 200);
      assert.ok(
        route.google_maps_url.startsWith(
          "https://www.google.com/maps/dir/?api=1",
        ),
      );
    });

    it("takes everyone home on the way back", async () => {
      const result = await plan("from_place");
      const [route] = result.routes;
      assert.equal(route.stops[0].label, "Cabin near Siena");
      const homes = route.stops
        .filter((s) => s.type === "dropoff")
        .map((s) => s.label);
      assert.equal(homes.length, 2);
      assert.ok(homes.every((label) => label.endsWith("'s home")));
      assert.equal(route.stops[route.stops.length - 1].label, "Ann's home");
    });
  });
});
