import assert from "node:assert/strict";
import { describe, it } from "node:test";

import { decodePolyline } from "../src/services/routing/polyline";
import { EstimateProvider } from "../src/services/routing/estimate";
import type {
  LatLng,
  MatrixResult,
  RouteResult,
  RoutingProvider,
} from "../src/services/routing/types";
import {
  planRide,
  type PlannerDeps,
  type OptimizeResponse,
} from "../src/services/ride-planner";
import type { Fix, HomeSpot, UserRow } from "../src/services/ride-locations";
import { parseRideRequest } from "../src/services/ride-request";

const NOW = new Date("2026-10-20T18:00:00.000Z");
const minutesAgo = (m: number) =>
  new Date(NOW.getTime() - m * 60_000).toISOString();

/** Estimated numbers, labelled as if the road network had answered. */
class FakeRoads implements RoutingProvider {
  readonly estimate = new EstimateProvider({ roadFactor: 1, speedKmh: 36 }); // 10 m/s
  matrixCalls = 0;
  routeCalls = 0;
  async matrix(points: LatLng[]): Promise<MatrixResult> {
    this.matrixCalls++;
    return {
      ...(await this.estimate.matrix(points)),
      source: "osrm",
      estimated: [],
    };
  }
  async route(waypoints: LatLng[]): Promise<RouteResult> {
    this.routeCalls++;
    return { ...(await this.estimate.route(waypoints)), source: "osrm" };
  }
}

// A road running east from the lake; one degree of longitude is ~80 km here.
const at = (km: number, northKm = 0): LatLng => ({
  latitude: 43.5 + northKm / 111,
  longitude: 11 + km / 80,
});
const fix = (point: LatLng, ageMin = 1): Fix => ({
  ...point,
  recordedAt: minutesAgo(ageMin),
  lastSeenAt: null,
});
const home = (name: string, point: LatLng): HomeSpot => ({
  checkpointId: `cp-${name}`,
  name: `${name}'s home`,
  ...point,
});

interface World {
  users: Record<string, { name: string; fix?: Fix; home?: HomeSpot }>;
  hidden?: [owner: string, viewer: string][];
  refreshed?: string[];
  roads?: RoutingProvider;
}

function deps(world: World, overrides: Partial<PlannerDeps> = {}): PlannerDeps {
  const rows = () =>
    new Map<string, UserRow>(
      Object.entries(world.users).map(([id, u]) => [
        id,
        { id, name: u.name, fix: u.fix ?? null },
      ]),
    );
  return {
    callerId: "ann",
    now: NOW,
    routing: world.roads ?? new FakeRoads(),
    loadUsers: async (ids) =>
      new Map([...rows()].filter(([id]) => ids.includes(id))),
    loadHomes: async (ids) =>
      new Map(
        Object.entries(world.users).flatMap(([id, u]) =>
          u.home && ids.includes(id) ? [[id, u.home] as const] : [],
        ),
      ),
    loadCheckpoints: async (ids) =>
      new Map(
        ids.includes("cp-cabin")
          ? [
              [
                "cp-cabin",
                { id: "cp-cabin", name: "Lakeside Cabin", ...at(30) },
              ],
            ]
          : [],
      ),
    isHidden: (owner, viewer) =>
      (world.hidden ?? []).some(([o, v]) => o === owner && v === viewer),
    dwellS: 60,
    budgetMs: 1000,
    ...overrides,
  };
}

function request(body: Record<string, unknown>) {
  const { trip, ...rest } = body;
  const parsed = parseRideRequest(
    {
      trip: {
        direction: "to_place",
        place: { checkpoint_id: CABIN_ID },
        ...(trip as object),
      },
      mode: "fastest_total",
      participants: [],
      ...rest,
    },
    NOW,
  );
  assert.ok(parsed.ok, parsed.ok ? "" : parsed.error);
  return parsed.value;
}

// The fake checkpoint lookup answers to "cp-cabin"; the validator wants uuids.
const CABIN_ID = "00000000-0000-4000-8000-00000000cab1";
const realDeps = (world: World, overrides: Partial<PlannerDeps> = {}) => {
  const base = deps(world, overrides);
  return {
    ...base,
    loadCheckpoints: async (ids: readonly string[]) =>
      new Map(
        ids.includes(CABIN_ID)
          ? [[CABIN_ID, { id: CABIN_ID, name: "Lakeside Cabin", ...at(30) }]]
          : [],
      ),
  };
};

async function plan(
  world: World,
  body: Record<string, unknown>,
  overrides: Partial<PlannerDeps> = {},
) {
  return planRide(realDeps(world, overrides), request(body));
}

function ok(outcome: Awaited<ReturnType<typeof plan>>): OptimizeResponse {
  assert.equal(outcome.status, 200, JSON.stringify(outcome.body));
  return outcome.body as unknown as OptimizeResponse;
}

const squad: World = {
  users: {
    ann: { name: "Ann", fix: fix(at(0)), home: home("Ann", at(1)) },
    bob: { name: "Bob", fix: fix(at(8)), home: home("Bob", at(9)) },
    cy: { name: "Cy", fix: fix(at(16)), home: home("Cy", at(17)) },
  },
};

const crew = [
  { user_id: "ann", role: "driver", passenger_seats: 3 },
  { user_id: "bob", role: "passenger" },
  { user_id: "cy", role: "passenger" },
];

describe("going to a place", () => {
  it("uses the highway preference for the matrix, routes and navigation", async () => {
    const roads = new FakeRoads();
    const preferences: (boolean | undefined)[] = [];
    const routing: RoutingProvider = {
      matrix: (points, avoid) => {
        preferences.push(avoid);
        return roads.matrix(points);
      },
      route: (points, avoid) => {
        preferences.push(avoid);
        return roads.route(points);
      },
    };
    const result = ok(
      await plan(
        { ...squad, roads: routing },
        { participants: crew, avoid_highways: true },
      ),
    );
    assert.ok(preferences.length >= 2 && preferences.every(Boolean));
    assert.equal(
      new URL(result.routes[0].google_maps_url).searchParams.get("avoid"),
      "highways",
    );
  });

  it("collects riders on the way and arrives with all of them", async () => {
    const result = ok(await plan(squad, { participants: crew }));
    assert.equal(result.routes.length, 1);
    const [route] = result.routes;
    assert.equal(route.driver_id, "ann");
    assert.equal(route.seats_used, 2);
    assert.equal(route.seats_total, 3);
    assert.deepEqual(
      route.stops.map((s) => `${s.type}:${s.user_id}`),
      ["start:ann", "pickup:bob", "pickup:cy", "destination:ann"],
    );
    const last = route.stops[route.stops.length - 1];
    assert.deepEqual(last.passenger_ids?.slice().sort(), ["bob", "cy"]);
    assert.equal(last.label, "Lakeside Cabin");
    assert.equal(result.place.label, "Lakeside Cabin");
    assert.equal(result.routing, "osrm");
  });

  it("times the stops, with a minute at each pickup but none at the end", async () => {
    const [route] = ok(await plan(squad, { participants: crew })).routes;
    const etas = route.stops.map((s) => Date.parse(s.eta));
    assert.equal(etas[0], NOW.getTime());
    // 8 km at 10 m/s = 800 s to Bob, then 60 s at his door, 800 s to Cy, 60 s, 14 km.
    // (a degree of longitude is not exactly 80 km, hence the tolerance)
    const near = (actual: number, expected: number) =>
      assert.ok(
        Math.abs(actual - expected) <= expected * 0.02,
        `${actual} vs ${expected}`,
      );
    near(route.stops[1].leg_duration_s, 800);
    near((etas[2] - etas[1]) / 1000, 60 + 800);
    near(route.total_duration_s, 800 + 60 + 800 + 60 + 1400);
    near(route.direct_duration_s, 3000);
    assert.ok(
      route.total_distance_m > 29_000 && route.total_distance_m < 31_000,
    );
  });

  it("starts at the requested time when it is in the future", async () => {
    const later = new Date(NOW.getTime() + 3_600_000).toISOString();
    const result = ok(
      await plan(squad, { trip: { depart_at: later }, participants: crew }),
    );
    assert.equal(result.depart_at, later);
    assert.equal(result.routes[0].stops[0].eta, later);
  });

  it("reports how far off the road each rider is", async () => {
    const world: World = {
      users: {
        ...squad.users,
        bob: { name: "Bob", fix: fix(at(8, 6)), home: home("Bob", at(9)) },
      },
    };
    const [route] = ok(await plan(world, { participants: crew })).routes;
    const bob = route.stops.find(
      (s) => s.user_id === "bob" && s.type === "pickup",
    );
    const cy = route.stops.find(
      (s) => s.user_id === "cy" && s.type === "pickup",
    );
    assert.ok(bob && bob.detour_delta_s > 0);
    assert.ok(cy && cy.detour_delta_s < bob.detour_delta_s);
  });

  it("draws the route through every stop", async () => {
    const [route] = ok(await plan(squad, { participants: crew })).routes;
    const line = decodePolyline(route.polyline);
    assert.equal(line.length, 4);
    assert.ok(Math.abs(line[0].longitude - 11) < 1e-5);
    assert.equal(route.polyline_precision, 6);
  });

  it("builds a Google Maps link through the pickups", async () => {
    const [route] = ok(await plan(squad, { participants: crew })).routes;
    const url = new URL(route.google_maps_url);
    assert.equal(url.origin + url.pathname, "https://www.google.com/maps/dir/");
    assert.equal(url.searchParams.get("api"), "1");
    assert.equal(url.searchParams.get("waypoints")?.split("|").length, 2);
    assert.equal(url.searchParams.get("travelmode"), "driving");
  });

  it("lets one rider be dropped somewhere else", async () => {
    const [route] = ok(
      await plan(squad, {
        participants: [
          crew[0],
          {
            ...crew[1],
            destination: {
              source: "custom",
              latitude: at(20).latitude,
              longitude: at(20).longitude,
              label: "Train Station",
            },
          },
          crew[2],
        ],
      }),
    ).routes;
    const drop = route.stops.find((s) => s.type === "dropoff");
    assert.ok(drop);
    assert.equal(drop.user_id, "bob");
    assert.equal(drop.label, "Train Station");
    assert.equal(drop.location_source, "custom");
    assert.deepEqual(route.stops[route.stops.length - 1].passenger_ids, ["cy"]);
  });

  it("leaves a driver out when one car will do", async () => {
    const world: World = {
      users: {
        ann: { name: "Ann", fix: fix(at(0)) },
        bob: { name: "Bob", fix: fix(at(0.5)) },
      },
    };
    const result = ok(
      await plan(world, {
        participants: [
          { user_id: "ann", role: "driver", passenger_seats: 3 },
          { user_id: "bob", role: "driver", passenger_seats: 3 },
        ],
      }),
    );
    assert.equal(result.routes.length, 1);
    const kept = ok(
      await plan(world, {
        participants: [
          { user_id: "ann", role: "driver", passenger_seats: 3 },
          {
            user_id: "bob",
            role: "driver",
            passenger_seats: 3,
            driver_required: true,
          },
        ],
      }),
    );
    assert.deepEqual(
      kept.routes.map((r) => r.driver_id),
      ["bob"],
    );
  });
});

describe("the trip back", () => {
  const back = {
    trip: { direction: "from_place" },
    participants: [
      { user_id: "ann", role: "driver", passenger_seats: 3 },
      { user_id: "bob", role: "passenger" },
      { user_id: "cy", role: "passenger" },
    ],
  };

  it("starts at the place and drops each person at their home", async () => {
    const [route] = ok(await plan(squad, back)).routes;
    const drops = route.stops
      .filter((s) => s.type === "dropoff")
      .map((s) => s.user_id);
    // The cabin is at km 30 and the homes lie west of it: Cy's (17) comes
    // before Bob's (9), and Ann's own (1) is the end of the road.
    assert.deepEqual(drops, ["cy", "bob"]);
    assert.equal(route.stops[0].label, "Lakeside Cabin");
    assert.equal(route.stops[0].location_source, "place");
    const end = route.stops[route.stops.length - 1];
    assert.equal(end.type, "destination");
    assert.equal(end.label, "Ann's home");
    assert.equal(end.location_source, "home");
  });

  it("boards everyone at the start without driving", async () => {
    const [route] = ok(await plan(squad, back)).routes;
    const pickups = route.stops.filter((s) => s.type === "pickup");
    assert.equal(pickups.length, 2);
    for (const pickup of pickups) {
      assert.equal(pickup.leg_duration_s, 0);
      assert.equal(pickup.eta, NOW.toISOString());
    }
  });

  it("keeps every driver on the road: their cars are at the place", async () => {
    const result = ok(
      await plan(squad, {
        trip: { direction: "from_place" },
        participants: [
          { user_id: "ann", role: "driver", passenger_seats: 3 },
          { user_id: "bob", role: "driver", passenger_seats: 3 },
          { user_id: "cy", role: "passenger" },
        ],
      }),
    );
    assert.equal(result.routes.length, 2);
  });

  it("cannot take someone home when they have no home", async () => {
    const world: World = {
      users: { ...squad.users, cy: { name: "Cy", fix: fix(at(16)) } },
    };
    const outcome = await plan(world, back);
    assert.equal(outcome.status, 422);
    assert.deepEqual(outcome.body, {
      error: "unresolvable_location",
      problems: [
        { user_id: "cy", field: "destination", reason: "no_home_set" },
      ],
    });
  });

  it("takes a rider somewhere other than home when asked", async () => {
    const [route] = ok(
      await plan(squad, {
        ...back,
        participants: [
          back.participants[0],
          {
            user_id: "bob",
            role: "passenger",
            destination: { source: "checkpoint", checkpoint_id: CABIN_ID },
          },
          back.participants[2],
        ],
      }),
    ).routes;
    const bobs = route.stops.filter((s) => s.user_id === "bob");
    assert.ok(
      bobs.every((s) => s.type === "pickup" || s.label === "Lakeside Cabin"),
    );
  });
});

describe("who can be planned", () => {
  it("refuses someone who hides their location from the caller", async () => {
    const outcome = await plan(
      { ...squad, hidden: [["bob", "ann"]] },
      { participants: crew },
    );
    assert.equal(outcome.status, 403);
    assert.deepEqual(outcome.body, { error: "not_sharing", user_ids: ["bob"] });
  });

  it("plans them from their home instead", async () => {
    const result = ok(
      await plan(
        { ...squad, hidden: [["bob", "ann"]] },
        {
          participants: [
            crew[0],
            { user_id: "bob", role: "passenger", origin: { source: "home" } },
            crew[2],
          ],
        },
      ),
    );
    const pickup = result.routes[0].stops.find(
      (s) => s.user_id === "bob" && s.type === "pickup",
    );
    assert.equal(pickup?.location_source, "home");
  });

  it("does not hide a person's home", async () => {
    const result = ok(
      await plan(
        {
          ...squad,
          hidden: [
            ["bob", "ann"],
            ["cy", "ann"],
          ],
        },
        { trip: { direction: "from_place" }, participants: crew },
      ),
    );
    assert.equal(result.routes.length, 1);
  });

  it("reports unknown users", async () => {
    const outcome = await plan(squad, {
      participants: [...crew, { user_id: "ghost", role: "passenger" }],
    });
    assert.equal(outcome.status, 404);
    assert.deepEqual(outcome.body, {
      error: "Unknown user",
      user_ids: ["ghost"],
    });
  });

  it("reports an unknown place", async () => {
    const outcome = await planRide(
      { ...realDeps(squad), loadCheckpoints: async () => new Map() },
      request({ participants: crew }),
    );
    assert.equal(outcome.status, 404);
  });
});

describe("warnings", () => {
  it("flags a stale GPS position, keeping the position", async () => {
    const world: World = {
      users: {
        ...squad.users,
        bob: { name: "Bob", fix: fix(at(8), 40), home: home("Bob", at(9)) },
      },
    };
    const result = ok(await plan(world, { participants: crew }));
    assert.deepEqual(
      result.warnings.map((w) => [w.code, w.user_id]),
      [["stale_gps_location", "bob"]],
    );
    const pickup = result.routes[0].stops.find(
      (s) => s.user_id === "bob" && s.type === "pickup",
    );
    assert.equal(pickup?.location_source, "live");
    assert.equal(pickup?.fix_age_s, 2400);
  });

  it("says when the times are only estimates", async () => {
    const result = ok(
      await plan(
        { ...squad, roads: new EstimateProvider() },
        { participants: crew },
      ),
    );
    assert.equal(result.routing, "estimate");
    assert.ok(result.warnings.some((w) => w.code === "routing_estimated"));
  });

  it("says which person is not on the road network", async () => {
    class OneOffRoad extends FakeRoads {
      async matrix(points: LatLng[]): Promise<MatrixResult> {
        const base = await super.matrix(points);
        return { ...base, estimated: [1] };
      }
    }
    const result = ok(
      await plan({ ...squad, roads: new OneOffRoad() }, { participants: crew }),
    );
    const warning = result.warnings.find(
      (w) => w.code === "unroutable_location",
    );
    assert.ok(warning);
    assert.ok(warning.user_id);
  });

  it("refuses a plan without enough seats", async () => {
    const outcome = await plan(squad, {
      participants: [{ ...crew[0], passenger_seats: 1 }, crew[1], crew[2]],
    });
    assert.equal(outcome.status, 422);
    assert.deepEqual(outcome.body, {
      error: "no_feasible_plan",
      warnings: [
        {
          code: "insufficient_seats",
          message: "There are not enough seats for everyone.",
        },
      ],
    });
  });

  it("refuses riders locked to a car that cannot hold them", async () => {
    const outcome = await plan(squad, {
      participants: [
        { user_id: "ann", role: "driver", passenger_seats: 1 },
        { user_id: "bob", role: "passenger", preferred_driver_id: "ann" },
        { user_id: "cy", role: "passenger", preferred_driver_id: "ann" },
      ],
    });
    assert.equal(outcome.status, 422);
    assert.equal(
      (outcome.body.warnings as { code: string }[])[0].code,
      "pin_infeasible",
    );
  });

  it("trims a Google Maps link that has too many stops", async () => {
    const users: World["users"] = { d: { name: "D", fix: fix(at(0)) } };
    const participants: Record<string, unknown>[] = [
      {
        user_id: "d",
        role: "driver",
        passenger_seats: 8,
        driver_required: true,
      },
    ];
    for (let i = 0; i < 8; i++) {
      users[`p${i}`] = { name: `P${i}`, fix: fix(at(2 + i * 2, (i % 2) * 3)) };
      participants.push({
        user_id: `p${i}`,
        role: "passenger",
        destination: {
          source: "custom",
          latitude: at(1 + i).latitude,
          longitude: at(1 + i).longitude,
          label: `Stop ${i}`,
        },
      });
    }
    const result = ok(
      await plan({ users }, { participants }, { callerId: "d" }),
    );
    const url = new URL(result.routes[0].google_maps_url);
    assert.equal(url.searchParams.get("waypoints")?.split("|").length, 9);
    assert.ok(result.warnings.some((w) => w.code === "maps_url_truncated"));
  });
});

describe("refreshing stale positions", () => {
  it("asks only the stale phones, then plans with what they sent", async () => {
    const world: World = {
      users: {
        ...squad.users,
        bob: { name: "Bob", fix: fix(at(8), 45), home: home("Bob", at(9)) },
      },
    };
    const asked: string[] = [];
    const result = ok(
      await plan(
        world,
        { refresh_stale: true, participants: crew },
        {
          refresh: async (userId) => {
            asked.push(userId);
            world.users.bob.fix = fix(at(8), 0);
          },
        },
      ),
    );
    assert.deepEqual(asked, ["bob"]);
    assert.deepEqual(result.warnings, []);
  });

  it("plans anyway when a phone does not answer", async () => {
    const world: World = {
      users: {
        ...squad.users,
        bob: { name: "Bob", fix: fix(at(8), 45), home: home("Bob", at(9)) },
      },
    };
    const result = ok(
      await plan(
        world,
        { refresh_stale: true, participants: crew },
        {
          refresh: async () => {
            throw new Error("unreachable");
          },
        },
      ),
    );
    assert.equal(result.warnings[0].code, "stale_gps_location");
  });

  it("does not ask people who hide from the caller", async () => {
    const asked: string[] = [];
    const world: World = {
      users: {
        ...squad.users,
        bob: { name: "Bob", fix: fix(at(8), 45), home: home("Bob", at(9)) },
      },
      hidden: [["bob", "ann"]],
    };
    await plan(
      world,
      { refresh_stale: true, participants: crew },
      { refresh: async (id) => void asked.push(id) },
    );
    assert.deepEqual(asked, []);
  });

  it("does nothing unless asked", async () => {
    const asked: string[] = [];
    const world: World = {
      users: {
        ...squad.users,
        bob: { name: "Bob", fix: fix(at(8), 45), home: home("Bob", at(9)) },
      },
    };
    await plan(
      world,
      { participants: crew },
      { refresh: async (id) => void asked.push(id) },
    );
    assert.deepEqual(asked, []);
  });
});

describe("routing calls", () => {
  it("asks for one matrix and one route per car", async () => {
    const roads = new FakeRoads();
    ok(await plan({ ...squad, roads }, { participants: crew }));
    assert.equal(roads.matrixCalls, 1);
    assert.equal(roads.routeCalls, 1);
  });
});

it("plans a manual Calendar driver and rider without querying their profiles", async () => {
  const outcome = await plan(
    { users: { ann: { name: "Ann", home: home("Ann", at(5)) } } },
    {
      trip: { direction: "from_place" },
      participants: [
        {
          user_id: "calendar:-1",
          manual_name: "Guest driver",
          role: "driver",
          passenger_seats: 2,
          destination: { source: "custom", ...at(1) },
        },
        {
          user_id: "calendar:-2",
          manual_name: "Guest rider",
          role: "passenger",
          destination: { source: "custom", ...at(8) },
        },
        { user_id: "ann", role: "passenger" },
      ],
    },
  );
  const car = ok(outcome).routes[0];
  assert.equal(car.driver_id, "calendar:-1");
  assert.equal(car.seats_used, 2);
  assert.ok(
    car.stops.some(
      (stop) => stop.type === "dropoff" && stop.user_id === "calendar:-2",
    ),
  );
});
