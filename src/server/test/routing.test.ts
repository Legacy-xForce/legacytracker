import assert from "node:assert/strict";
import http from "node:http";
import type { AddressInfo } from "node:net";
import { after, afterEach, before, describe, it } from "node:test";

import { CachedRoutingProvider } from "../src/services/routing/cache";
import { CircuitBreaker } from "../src/services/routing/circuit-breaker";
import { EstimateProvider } from "../src/services/routing/estimate";
import { FallbackProvider } from "../src/services/routing/fallback";
import { createRoutingProvider } from "../src/services/routing";
import { OsrmClient } from "../src/services/routing/osrm";
import {
  decodePolyline,
  encodePolyline,
} from "../src/services/routing/polyline";
import {
  RoutingError,
  type LatLng,
  type MatrixResult,
  type RouteResult,
  type RoutingProvider,
} from "../src/services/routing/types";

const A: LatLng = { latitude: 43.7696, longitude: 11.2558 }; // Florence
const B: LatLng = { latitude: 43.7228, longitude: 10.4017 }; // Pisa
const C: LatLng = { latitude: 43.3188, longitude: 11.3308 }; // Siena

describe("polyline", () => {
  it("round-trips at precision 6", () => {
    const line = [A, B, C, { latitude: -33.8688, longitude: 151.2093 }];
    const decoded = decodePolyline(encodePolyline(line));
    assert.equal(decoded.length, line.length);
    decoded.forEach((point, i) => {
      assert.ok(Math.abs(point.latitude - line[i].latitude) < 1e-6);
      assert.ok(Math.abs(point.longitude - line[i].longitude) < 1e-6);
    });
  });

  it("matches Google's documented example at precision 5", () => {
    const line = [
      { latitude: 38.5, longitude: -120.2 },
      { latitude: 40.7, longitude: -120.95 },
      { latitude: 43.252, longitude: -126.453 },
    ];
    assert.equal(encodePolyline(line, 5), "_p~iF~ps|U_ulLnnqC_mqNvxq`@");
  });

  it("handles the extremes of the globe", () => {
    const line = [
      { latitude: 90, longitude: 180 },
      { latitude: -90, longitude: -180 },
    ];
    const decoded = decodePolyline(encodePolyline(line));
    assert.deepEqual(decoded, line);
  });

  it("rejects a truncated string", () => {
    assert.throws(() => decodePolyline("_p~iF~ps|"), /Truncated/);
    assert.deepEqual(decodePolyline(""), []);
  });
});

describe("EstimateProvider", () => {
  it("scales straight lines by the road factor at the given speed", async () => {
    const provider = new EstimateProvider({ roadFactor: 1.5, speedKmh: 36 });
    const result = await provider.matrix([A, B, C]);
    assert.equal(result.source, "estimate");
    assert.deepEqual(result.estimated, [0, 1, 2]);
    assert.equal(result.durations[0][0], 0);
    assert.equal(result.durations[0][1], result.durations[1][0]);
    // 10 m/s: duration is distance / 10.
    assert.ok(
      Math.abs(result.durations[0][1] - result.distances[0][1] / 10) < 1e-6,
    );
    // Florence-Pisa is about 69 km in a straight line: about 103 km at 1.5x.
    assert.ok(
      result.distances[0][1] > 98_000 && result.distances[0][1] < 108_000,
    );
  });

  it("answers a route with one leg per hop and a drawable line", async () => {
    const route = await new EstimateProvider().route([A, B, C]);
    assert.equal(route.source, "estimate");
    assert.equal(route.legs.length, 2);
    assert.equal(decodePolyline(route.polyline6).length, 3);
  });
});

/** A fake osrm-routed: each test sets `respond`. */
describe("OsrmClient", () => {
  let server: http.Server;
  let baseUrl = "";
  const seen: string[] = [];
  let respond: (url: string, res: http.ServerResponse) => void = () =>
    undefined;

  before(async () => {
    server = http.createServer((req, res) => {
      seen.push(req.url ?? "");
      respond(req.url ?? "", res);
    });
    await new Promise<void>((resolve) =>
      server.listen(0, "127.0.0.1", resolve),
    );
    baseUrl = `http://127.0.0.1:${(server.address() as AddressInfo).port}/`;
  });
  after(async () => {
    server.closeAllConnections();
    await new Promise((resolve) => server.close(resolve));
  });
  afterEach(() => {
    seen.length = 0;
    respond = () => undefined;
  });

  const json = (res: http.ServerResponse, body: unknown, status = 200) => {
    res.writeHead(status, { "content-type": "application/json" });
    res.end(JSON.stringify(body));
  };

  it("asks /table for durations and distances in lon,lat order", async () => {
    respond = (_url, res) =>
      json(res, {
        code: "Ok",
        durations: [
          [0, 3600],
          [3500, 0],
        ],
        distances: [
          [0, 90_000],
          [89_000, 0],
        ],
        sources: [{ distance: 5 }, { distance: 12 }],
      });
    const table = await new OsrmClient({ baseUrl }).table([A, B]);
    assert.deepEqual(table.durations, [
      [0, 3600],
      [3500, 0],
    ]);
    assert.deepEqual(table.unroutable, []);
    assert.equal(
      seen[0],
      "/table/v1/driving/11.255800,43.769600;10.401700,43.722800?annotations=duration,distance",
    );
  });

  it("marks points that snap too far from a road as unroutable", async () => {
    respond = (_url, res) =>
      json(res, {
        code: "Ok",
        durations: [
          [0, 1],
          [1, 0],
        ],
        distances: [
          [0, 1],
          [1, 0],
        ],
        sources: [{ distance: 5 }, { distance: 25_000 }],
      });
    const table = await new OsrmClient({ baseUrl }).table([A, B]);
    assert.deepEqual(table.unroutable, [1]);
  });

  it("keeps nulls where OSRM found no path", async () => {
    respond = (_url, res) =>
      json(res, {
        code: "Ok",
        durations: [
          [0, null],
          [null, 0],
        ],
        distances: [
          [0, null],
          [null, 0],
        ],
        sources: [{ distance: 1 }, { distance: 1 }],
      });
    const table = await new OsrmClient({ baseUrl }).table([A, B]);
    assert.equal(table.durations[0][1], null);
  });

  it("asks /route for the full geometry at precision 6", async () => {
    respond = (_url, res) =>
      json(res, {
        code: "Ok",
        routes: [
          {
            geometry: encodePolyline([A, C, B]),
            legs: [
              { duration: 3000, distance: 70_000 },
              { duration: 5000, distance: 120_000 },
            ],
          },
        ],
      });
    const route = await new OsrmClient({ baseUrl }).route([A, C, B]);
    assert.equal(route.legs.length, 2);
    assert.deepEqual(route.legs[1], { durationS: 5000, distanceM: 120_000 });
    assert.equal(decodePolyline(route.polyline6).length, 3);
    assert.match(seen[0], /overview=full&geometries=polyline6&steps=false$/);
  });

  it("passes motorway exclusion to both OSRM services", async () => {
    respond = (url, res) =>
      url.startsWith("/table")
        ? json(res, {
            code: "Ok",
            durations: [
              [0, 1],
              [1, 0],
            ],
            distances: [
              [0, 1],
              [1, 0],
            ],
            sources: [{ distance: 0 }, { distance: 0 }],
          })
        : json(res, {
            code: "Ok",
            routes: [{ geometry: "x", legs: [{ duration: 1, distance: 1 }] }],
          });
    const client = new OsrmClient({ baseUrl });
    await client.table([A, B], true);
    await client.route([A, B], true);
    assert.ok(
      seen.every(
        (url) =>
          new URL(url, baseUrl).searchParams.get("exclude") === "motorway",
      ),
    );
  });

  it("does not call out for nothing to do", async () => {
    const client = new OsrmClient({ baseUrl });
    assert.deepEqual(await client.table([]), {
      durations: [],
      distances: [],
      unroutable: [],
    });
    await assert.rejects(client.route([A]), RoutingError);
    assert.deepEqual(seen, []);
  });

  it("fails on an error code, an HTTP error, junk and a wrong shape", async () => {
    const client = new OsrmClient({ baseUrl });
    respond = (_url, res) => json(res, { code: "NoTable" }, 400);
    await assert.rejects(
      client.table([A, B]),
      (e: RoutingError) => e.status === 400,
    );
    respond = (_url, res) => json(res, { code: "Ok" }, 200);
    await assert.rejects(client.table([A, B]), /unexpected shape/);
    respond = (_url, res) => {
      res.writeHead(502);
      res.end("<html>bad gateway</html>");
    };
    await assert.rejects(client.table([A, B]), /non-JSON/);
    respond = (_url, res) => json(res, { code: "Ok", routes: [] });
    await assert.rejects(client.route([A, B]), /unexpected shape/);
  });

  it("gives up on a slow answer", async () => {
    respond = () => undefined; // never answers
    const client = new OsrmClient({ baseUrl, timeoutMs: 50 });
    await assert.rejects(client.table([A, B]), /timed out/);
  });

  it("reports a server that is not there", async () => {
    const client = new OsrmClient({
      baseUrl: "http://127.0.0.1:1",
      timeoutMs: 500,
    });
    await assert.rejects(client.table([A, B]), /unreachable/);
  });
});

/** An OsrmClient stand-in that answers from scripts. */
function stubClient(handlers: {
  table?: (points: LatLng[]) => Promise<unknown>;
  route?: (points: LatLng[]) => Promise<unknown>;
}) {
  const calls = { table: 0, route: 0 };
  const client = {
    table: async (points: LatLng[]) => {
      calls.table++;
      return handlers.table!(points);
    },
    route: async (points: LatLng[]) => {
      calls.route++;
      return handlers.route!(points);
    },
  };
  return { client: client as never, calls };
}

const ok2 = {
  durations: [
    [0, 100],
    [110, 0],
  ],
  distances: [
    [0, 1000],
    [1100, 0],
  ],
  unroutable: [] as number[],
};

describe("FallbackProvider", () => {
  it("uses OSRM's numbers when it answers", async () => {
    const { client } = stubClient({ table: async () => ok2 });
    const result = await new FallbackProvider(client).matrix([A, B]);
    assert.equal(result.source, "osrm");
    assert.deepEqual(result.estimated, []);
    assert.deepEqual(result.durations, ok2.durations);
  });

  it("estimates when OSRM fails, and logs it", async () => {
    const { client } = stubClient({
      table: async () => {
        throw new RoutingError("down");
      },
    });
    const warnings: string[] = [];
    const result = await new FallbackProvider(
      client,
      new EstimateProvider(),
      new CircuitBreaker(),
      { warn: (m) => warnings.push(m) },
    ).matrix([A, B]);
    assert.equal(result.source, "estimate");
    assert.ok(result.durations[0][1] > 0);
    assert.equal(warnings.length, 1);
  });

  it("fills one unroutable point from the estimate and says which", async () => {
    const { client } = stubClient({
      table: async () => ({
        durations: [
          [0, 100, 5],
          [110, 0, 5],
          [5, 5, 0],
        ],
        distances: [
          [0, 1000, 5],
          [1100, 0, 5],
          [5, 5, 0],
        ],
        unroutable: [2],
      }),
    });
    const result = await new FallbackProvider(client).matrix([A, B, C]);
    assert.equal(result.source, "osrm");
    assert.deepEqual(result.estimated, [2]);
    assert.equal(result.durations[0][1], 100); // untouched
    assert.ok(result.durations[0][2] > 1000); // estimated, not OSRM's 5 s
    assert.equal(result.durations[2][2], 0);
  });

  it("fills a pair with no path and blames both ends", async () => {
    const { client } = stubClient({
      table: async () => ({
        durations: [
          [0, null, 100],
          [null, 0, 100],
          [100, 100, 0],
        ],
        distances: [
          [0, null, 1],
          [null, 0, 1],
          [1, 1, 0],
        ],
        unroutable: [],
      }),
    });
    const result = await new FallbackProvider(client).matrix([A, B, C]);
    assert.deepEqual(result.estimated, [0, 1]);
    assert.ok(Number.isFinite(result.durations[0][1]));
  });

  it("is an estimate overall when every point is unusable", async () => {
    const { client } = stubClient({
      table: async () => ({ ...ok2, unroutable: [0, 1] }),
    });
    const result = await new FallbackProvider(client).matrix([A, B]);
    assert.equal(result.source, "estimate");
  });

  it("answers trivial matrices without OSRM", async () => {
    const { client, calls } = stubClient({});
    const provider = new FallbackProvider(client);
    assert.deepEqual((await provider.matrix([A])).durations, [[0]]);
    assert.deepEqual((await provider.matrix([])).durations, []);
    assert.equal(calls.table, 0);
  });

  it("routes through OSRM, or estimates when it fails", async () => {
    let fail = false;
    const { client } = stubClient({
      route: async () => {
        if (fail) throw new RoutingError("down");
        return { polyline6: "abc", legs: [{ durationS: 1, distanceM: 2 }] };
      },
    });
    const provider = new FallbackProvider(client);
    assert.equal((await provider.route([A, B])).source, "osrm");
    fail = true;
    const estimated = await provider.route([A, B]);
    assert.equal(estimated.source, "estimate");
    assert.equal(estimated.legs.length, 1);
  });

  it("stops calling a dead OSRM after three failures, then probes again", async () => {
    let clock = 0;
    let fail = true;
    const { client, calls } = stubClient({
      table: async () => {
        if (fail) throw new RoutingError("down");
        return ok2;
      },
    });
    const provider = new FallbackProvider(
      client,
      new EstimateProvider(),
      new CircuitBreaker({
        failureThreshold: 3,
        openMs: 30_000,
        now: () => clock,
      }),
    );
    for (let i = 0; i < 5; i++) await provider.matrix([A, B]);
    assert.equal(calls.table, 3, "the breaker opened after the third failure");

    clock = 29_999;
    await provider.matrix([A, B]);
    assert.equal(calls.table, 3);

    clock = 30_000;
    fail = false;
    assert.equal((await provider.matrix([A, B])).source, "osrm");
    assert.equal(calls.table, 4);
    await provider.matrix([A, B]);
    assert.equal(calls.table, 5, "closed again after a good answer");
  });

  it("reopens at once when the probe fails", async () => {
    let clock = 0;
    const { client, calls } = stubClient({
      table: async () => {
        throw new RoutingError("down");
      },
    });
    const provider = new FallbackProvider(
      client,
      new EstimateProvider(),
      new CircuitBreaker({
        failureThreshold: 2,
        openMs: 1000,
        now: () => clock,
      }),
    );
    await provider.matrix([A, B]);
    await provider.matrix([A, B]);
    clock = 1000;
    await provider.matrix([A, B]); // the probe
    await provider.matrix([A, B]); // refused
    assert.equal(calls.table, 3);
  });
});

/** Counts what reaches it and answers with distinguishable numbers. */
class CountingProvider implements RoutingProvider {
  matrices = 0;
  routes = 0;
  source: "osrm" | "estimate" = "osrm";
  gate: Promise<void> | null = null;
  async matrix(points: LatLng[]): Promise<MatrixResult> {
    this.matrices++;
    if (this.gate) await this.gate;
    // duration(i, j) encodes the latitudes so a mix-up is visible.
    const durations = points.map((a) =>
      points.map((b) =>
        a === b ? 0 : Math.round(a.latitude * 1000 + b.latitude),
      ),
    );
    return {
      durations,
      distances: durations,
      source: this.source,
      estimated: this.source === "estimate" ? points.map((_, i) => i) : [],
    };
  }
  async route(points: LatLng[]): Promise<RouteResult> {
    this.routes++;
    return { polyline6: "x", legs: [], source: this.source };
  }
}

describe("CachedRoutingProvider", () => {
  it("separates cached routes and matrices by highway preference", async () => {
    const inner = new CountingProvider();
    const cache = new CachedRoutingProvider(inner);
    await cache.matrix([A, B]);
    await cache.matrix([A, B], true);
    await cache.matrix([A, B], true);
    await cache.route([A, B]);
    await cache.route([A, B], true);
    await cache.route([A, B], true);
    assert.equal(inner.matrices, 2);
    assert.equal(inner.routes, 2);
  });

  it("answers the same group from memory", async () => {
    const inner = new CountingProvider();
    const cache = new CachedRoutingProvider(inner);
    await cache.matrix([A, B, C]);
    await cache.matrix([A, B, C]);
    assert.equal(inner.matrices, 1);
  });

  it("ignores the order of the points but returns rows in the caller's order", async () => {
    const inner = new CountingProvider();
    const cache = new CachedRoutingProvider(inner);
    const first = await cache.matrix([A, B, C]);
    const second = await cache.matrix([C, A, B]);
    assert.equal(inner.matrices, 1);
    // second[i][j] must describe points [C, A, B][i] -> [C, A, B][j].
    assert.equal(second.durations[1][2], first.durations[0][1]); // A -> B
    assert.equal(second.durations[0][1], first.durations[2][0]); // C -> A
    assert.equal(second.durations[2][0], first.durations[1][2]); // B -> C
  });

  it("shares one call between identical requests in flight", async () => {
    const inner = new CountingProvider();
    let release!: () => void;
    inner.gate = new Promise<void>((resolve) => (release = resolve));
    const cache = new CachedRoutingProvider(inner);
    const both = Promise.all([cache.matrix([A, B]), cache.matrix([A, B])]);
    release();
    await both;
    assert.equal(inner.matrices, 1);
  });

  it("does not remember estimates, so OSRM coming back is used at once", async () => {
    const inner = new CountingProvider();
    inner.source = "estimate";
    const cache = new CachedRoutingProvider(inner);
    await cache.matrix([A, B]);
    await cache.matrix([A, B]);
    assert.equal(inner.matrices, 2);
    inner.source = "osrm";
    await cache.matrix([A, B]);
    await cache.matrix([A, B]);
    assert.equal(inner.matrices, 3);
  });

  it("forgets after the time to live", async () => {
    let clock = 0;
    const inner = new CountingProvider();
    const cache = new CachedRoutingProvider(inner, {
      ttlMs: 1000,
      now: () => clock,
    });
    await cache.matrix([A, B]);
    clock = 999;
    await cache.matrix([A, B]);
    assert.equal(inner.matrices, 1);
    clock = 1001;
    await cache.matrix([A, B]);
    assert.equal(inner.matrices, 2);
  });

  it("keeps a bounded number of entries, dropping the least recently used", async () => {
    const inner = new CountingProvider();
    const cache = new CachedRoutingProvider(inner, { maxEntries: 2 });
    const pair = (n: number): [LatLng, LatLng] => [
      { latitude: 40 + n, longitude: 10 },
      { latitude: 41 + n, longitude: 10 },
    ];
    await cache.matrix(pair(0));
    await cache.matrix(pair(10));
    await cache.matrix(pair(0)); // touch: pair(10) is now the oldest
    await cache.matrix(pair(20)); // evicts pair(10)
    assert.equal(inner.matrices, 3);
    await cache.matrix(pair(0));
    assert.equal(inner.matrices, 3);
    await cache.matrix(pair(10));
    assert.equal(inner.matrices, 4);
  });

  it("does not cache a failure", async () => {
    let fail = true;
    const inner: RoutingProvider = {
      async matrix(points) {
        if (fail) throw new RoutingError("down");
        return new CountingProvider().matrix(points);
      },
      route: async () => ({ polyline6: "", legs: [], source: "osrm" }),
    };
    const cache = new CachedRoutingProvider(inner);
    await assert.rejects(cache.matrix([A, B]), RoutingError);
    fail = false;
    assert.equal((await cache.matrix([A, B])).source, "osrm");
  });

  it("caches routes by their waypoints, in order", async () => {
    const inner = new CountingProvider();
    const cache = new CachedRoutingProvider(inner);
    await cache.route([A, B, C]);
    await cache.route([A, B, C]);
    await cache.route([C, B, A]);
    assert.equal(inner.routes, 2);
  });
});

describe("createRoutingProvider", () => {
  it("estimates alone without OSRM_URL", async () => {
    const { provider, osrmConfigured } = createRoutingProvider({});
    assert.equal(osrmConfigured, false);
    assert.equal((await provider.matrix([A, B])).source, "estimate");
  });

  it("treats a blank OSRM_URL as unset", () => {
    assert.equal(
      createRoutingProvider({ OSRM_URL: "  " }).osrmConfigured,
      false,
    );
  });

  it("uses OSRM when configured, and the estimate when it is down", async () => {
    const { provider, osrmConfigured } = createRoutingProvider({
      OSRM_URL: "http://127.0.0.1:1",
      OSRM_TIMEOUT_MS: "300",
    });
    assert.equal(osrmConfigured, true);
    const result = await provider.matrix([A, B]);
    assert.equal(result.source, "estimate");
  });

  it("reads the estimate tuning, ignoring junk", async () => {
    const tuned = createRoutingProvider({
      ROUTING_ROAD_FACTOR: "2",
      ROUTING_SPEED_KMH: "90",
    });
    const junk = createRoutingProvider({
      ROUTING_ROAD_FACTOR: "fast",
      ROUTING_SPEED_KMH: "-5",
    });
    const slow = (await junk.provider.matrix([A, B])).durations[0][1];
    const quick = (await tuned.provider.matrix([A, B])).durations[0][1];
    // factor 2 vs 1.3 (x1.54) and 90 vs 45 km/h (x0.5).
    assert.ok(Math.abs(quick / slow - (2 / 1.3) * 0.5) < 0.01);
  });
});
