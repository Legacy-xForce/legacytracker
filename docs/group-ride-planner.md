# Group Ride Planner: backend and integration plan

Status: in progress. The client mock, a local-only home picker and the server half of the home checkpoint are done; routing and the solver are not started. The Flutter screen (`src/client/lib/src/features/travel/ride_planner_screen.dart`) is a mock with hard-coded sample data. This document plans the backend that replaces it and the client work needed to connect it.

## Goal

Given a squad (drivers with seats, passengers), a trip and an optimisation mode, return one route per car: who is picked up and dropped where, in which order, with ETAs, detours, a polyline and a Google Maps link.

Two trip directions must work:

- **To a place:** everyone starts where they are (live GPS, home or a custom pin) and goes to one destination.
- **Back from a place:** everyone starts at the same place and each person is dropped at their own home (or another chosen point).

## Decisions already made

- **Routing engine:** OSRM, self-hosted, using the Geofabrik Italy "centro" extract (the group is in Tuscany).
- **Home:** a new feature. Each user picks one of the existing shared checkpoints as their home from the profile view. Checkpoints are already visible to everyone with the tracker scope, so no extra consent flag is needed.
- **Home visibility:** a person's home is **not** hidden from users they hide their live location from. `location_share_blocks` applies to live GPS only.
- **Both directions** are in scope (see Goal).

## What the repo has today

| Area | Finding |
|---|---|
| Server | Fastify 4, TypeScript, raw SQL via `pg`, PostGIS, `node:test`. Every route is a literal `app.<verb>("/api/v1/…")` in `src/server/src/app.ts`. Logic lives in `src/server/src/services/*.ts`. |
| Users and groups | `users` table only. No friends or groups: every account with the tracker scope sees everyone. The only restriction is `location_share_blocks` (owner hides from viewer), held in memory by `SharingRegistry` (`services/sharing.ts`). |
| Live position | In-memory `lastKnownLocation` (includes unstored `live` points) plus `location_history` (`geography`, `recorded_at`, `source`). `buildSnapshot()` (`app.ts`) merges them but is heavy (dwell seeding). |
| Saved places | `checkpoints`: shared named circles (10–250 m radius, name unique across all users). Not owned by a user, and there is no per-user home. |
| Auth | `authenticate(request, reply)` accepts OP JWTs and `X-API-Token`. Read-only API tokens may only `GET` (plus the stream ticket), see `isAllowedForScope` in `services/api-tokens.ts`. |
| Staleness | No server-side threshold exists. Clients judge age from `recorded_at`. Stationary phones send `heartbeat` points, so an old fix does not mean the person moved. |
| Conventions | JSON is snake_case, errors are `{ "error": "…" }`, paths are `/api/v1/…`. A new endpoint needs entries in `src/web/src/lib/openapi.ts` and `src/server/README.md`, otherwise `test/route-docs.test.ts` fails. |
| Deployment | Server image built by CI, pushed to ghcr `:latest`, deployed by Coolify. The compose project (`~/legacy`, with `tracker-db`) lives on the VPS, not in this repo. The DB has no published port. |
| Rate limiting | None. |

## Client mock: what is missing

The mock compiles, analyzes clean and has 9 passing tests. It is not ready for the backend:

1. **One hard-coded destination** (`_destinationName`); drop-offs are strings from a fixed list. No place model, no direction, no per-driver end point, so the return trip cannot be expressed.
2. **No per-person origin** (live / home / custom). The "Live GPS" and "Saved place" chips are static.
3. **Fake people** (`you`, `maya`, `guest-N`). It needs the real roster (`user_id`).
4. **Manual car assignment:** every passenger always has a `carId`. The solver should assign cars; a manual pick must become an optional pin with an "Auto" default.
5. **Seats include the driver** in the UI ("2 of 4 seats"). The API will use `passenger_seats`, so the client subtracts 1.
6. **Routes are strings and a `CustomPainter`.** It needs coordinates, detour seconds and the real polyline, drawn on the existing `MapScene` map (see `features/tracking/widgets/mapbox_map.dart`).
7. "Open in Maps" and "Share" are snackbars. Fixed departure time (21:48). No loading, error or warnings states, no debounce.
8. **Home picker stores the choice only in `SharedPreferences`** (`CheckpointsProvider.setHomeCheckpoint`, `home_checkpoint_card.dart`). The server cannot see other people's homes, so it must move to the backend.

## Design

### 1. Home checkpoint

```sql
ALTER TABLE users ADD COLUMN IF NOT EXISTS home_checkpoint_id uuid
  REFERENCES checkpoints(id) ON DELETE SET NULL;
```

Added to `src/server/src/db/schema.sql` and mirrored in `ensureBackendSchema()` (`app.ts`).

- `PUT /api/v1/profile/home` with `{ "checkpoint_id": uuid | null }`. 400 on a malformed id, 404 on an unknown checkpoint. It only changes the caller's row. A write API token may use it.
- `GET /api/v1/profile` returns `home_checkpoint_id`.
- Roster entries from `buildSnapshot()` carry `home_checkpoint_id`, including redacted entries (homes are not hidden). The client can then disable "Home" for people without one.
- Deleting a checkpoint clears the link. The planner then warns `no_home_set`.
- The planner uses the checkpoint's centre point and ignores its radius.
- Client: `CheckpointsProvider` calls the endpoint and keeps the local value as a cache. It pushes an existing local pick once so nobody loses it.

### 2. Routing: OSRM

Infrastructure (on the VPS, outside this repo; document the compose snippet in `docs/ride-planner.md`):

- `osrm-prep` one-shot service: download the extract, then `osrm-extract -p /opt/car.lua`, `osrm-partition`, `osrm-customize` (MLD) into a named volume.
- `osrm-routed --algorithm mld --max-table-size 100`, on the Docker network only (`http://osrm:5000`), **no `ports:`** (same rule as the DB).
- The server reads `OSRM_URL`.
- Extract: `https://download.geofabrik.de/europe/italy/centro-latest.osm.pbf`. Check its current size and that every region the group drives to is inside it. Check free RAM on the VPS first. Refresh by re-running the prep job (monthly is enough).

Code in `src/server/src/services/routing/`:

```ts
interface RoutingProvider {
  matrix(points: LatLng[]): Promise<{ durations: number[][]; distances: number[][];
                                      source: "osrm" | "estimate"; unroutable: number[] }>;
  route(waypoints: LatLng[]): Promise<{ polyline6: string; source: "osrm" | "estimate";
                                        legs: { durationS: number; distanceM: number }[] }>;
}
```

- `OsrmProvider`: Node 22 `fetch`, no new dependencies. One `/table/v1/driving` call over all unique points with `annotations=duration,distance`. After solving, one `/route/v1/driving?overview=full&geometries=polyline6&steps=false` call per active car, in parallel. Leg durations from `/route` override matrix durations for ETAs.
- `EstimateProvider`: haversine (`services/geo.ts`) times a road factor of about 1.3 at a configurable average speed; straight-line geometry.
- `FallbackProvider(osrm, estimate)`: 2 s timeout and a circuit breaker (open 30 s after 3 failures). A `null` pair falls back for that pair only and warns `unroutable_location`; an unroutable driver start is a 422. A point outside the extract is treated as unroutable.
- Matrix cache keyed by coordinates rounded to 4 decimals (about 11 m), 5 min TTL, in-flight request dedupe. Toggling drivers, seats or mode reuses the same points.
- OSRM has no traffic: durations are free-flow. Say so in the docs; an optional `traffic_factor` can come later.
- Mapbox is already integrated, so a `MapboxProvider` could be added behind the same interface. Its Matrix API caps driving at about 25 coordinates, which a 15-person group can exceed.

### 3. Solver (`services/ride-solver.ts`, pure functions)

Model:

- Each active driver's route: start, then pickups and dropoffs interleaved (pickup before its dropoff), then the driver's **own end point** (the shared destination going out; the driver's own home on a return trip).
- Active drivers are a subset of the offered drivers. Everyone else, including a driver who is left out, is a passenger and uses a seat in another car. A left-out driver's car stays behind, so `driver_required` defaults to true for return trips.
- A dropoff at the same coordinates as the car's end point merges into the arrival. Identical coordinates are deduped in the matrix, so same-place pickups cost zero.
- A car's duration includes a per-stop dwell (default 60 s, tunable).
- The detour for a stop is `cost(d, S) − cost(d, S∖{p})`.

Algorithm (exact for 2–15 people, 1–4 cars):

1. **Per-car cost `cost(d, S)`:** DP over each passenger's status (waiting, onboard, delivered), so 3^k states times the last node. Memoised per `(driver, passenger bitmask)` and computed lazily. For k ≤ 6 it is about 10^5 operations.
2. **Outer branch-and-bound:** assign passengers one at a time to cars. Order pinned passengers first, then the hardest (farthest) ones. Prune on capacity (`|S_d| ≤ passenger_seats_d`) and on pins. Enumerate active-driver subsets (at most 16) and check that seats cover the people. Seed the incumbent with greedy cheapest insertion.
3. **Objectives:** `fastest_total` minimises Σ duration. `balanced_detours` minimises α·Σ + (1−α)·max, with α = 0.6 by default (request-tunable). Both are monotone in per-car duration, so a partial assignment is a valid lower bound.
4. Run a Floyd–Warshall closure on the matrix first (at most about 50 nodes), so the triangle inequality holds on noisy road data and the bound stays sound.
5. A deadline of about 15 ms returns the best incumbent with `optimal: false` and warning `solver_timeout`.

Performance: the worst case (4 cars, 11 passengers) is about 4×10^6 raw assignments. The incumbent, the bound and the memoised costs should cut that to thousands of nodes. This is **not measured yet**: the sub-20 ms target is checked by a benchmark test in Milestone 3.

### 4. API: `POST /api/v1/rides/optimize`

Stateless. Uses `authenticate()` with default options. Add it to the read-token allow-list in `isAllowedForScope`; otherwise read-only tokens get a 403 on every POST.

```ts
type LocationSpec =
  | { source: "live" }                 // resolved on the server, client coordinates are never trusted
  | { source: "home" }
  | { source: "custom"; latitude: number; longitude: number; label?: string };

interface OptimizeRequest {
  trip: {
    direction: "to_place" | "from_place";
    place: { checkpoint_id?: string; latitude?: number; longitude?: number; label: string };
    depart_at?: string;                // ISO, default now
  };
  mode: "fastest_total" | "balanced_detours";
  alpha?: number;                      // default 0.6
  refresh_stale?: boolean;             // wake stale phones first (reuses LocationRefreshCoordinator)
  participants: {                      // at most 15
    user_id: string;
    role: "driver" | "passenger";
    passenger_seats?: number;          // drivers only, 0–7 (seats excluding the driver)
    driver_required?: boolean;
    preferred_driver_id?: string | null; // pin; null or omitted = solver chooses
    origin?: LocationSpec;             // default: live for to_place, the place for from_place
    destination?: LocationSpec;        // default: the place for to_place, home for from_place
  }[];
}
```

Defaults by direction:

| | origin | destination |
|---|---|---|
| `to_place` | `live` | the place |
| `from_place` | the place | `home` |

Per-person `origin` / `destination` override either default. For a passenger, `destination` is the dropoff; for a driver, it is where their route ends.

```ts
interface Stop {
  type: "start" | "pickup" | "dropoff" | "destination";
  user_id: string | null; label: string; latitude: number; longitude: number;
  eta: string; leg_duration_s: number; detour_delta_s: number;
  location_source: "live" | "home" | "custom" | "place"; fix_age_s: number | null;
}
interface CarRoute {
  driver_id: string; seats_used: number; seats_total: number;
  total_duration_s: number; total_distance_m: number; direct_duration_s: number;
  polyline: string; polyline_precision: 6; google_maps_url: string; stops: Stop[];
}
interface OptimizeResponse {
  mode: string; objective_value: number; optimal: boolean; routing: "osrm" | "estimate";
  routes: CarRoute[]; unassigned: string[];
  warnings: { code: WarningCode; user_id?: string; message: string }[];
}
type WarningCode = "insufficient_seats" | "stale_gps_location" | "not_sharing" | "no_home_set"
  | "routing_estimated" | "unroutable_location" | "pin_infeasible" | "solver_timeout"
  | "maps_url_truncated";
```

Status codes: 400 validation (more than 15 people, bad seats, unknown pin), 404 unknown user, 422 no feasible assignment (warnings explain why), 403 `not_sharing`, 200 with warnings for degraded results.

Google Maps link: `https://www.google.com/maps/dir/?api=1&origin=…&destination=…&waypoints=a%7Cb&travelmode=driving`. Google documents a cap on waypoints per URL (about 9; verify when implementing). Excess waypoints are dropped with `maps_url_truncated`.

Live positions: a new `latestPositions(userIds)` helper is extracted from `buildSnapshot()` (latest stored row vs in-memory point, whichever is newer) without the dwell seeding.

Staleness and sharing:

- A live fix is stale when `max(recorded_at, last_seen_at)` is older than 15 minutes (`LIVE_FIX_MAX_AGE_MS`, env-tunable). It is used with warning `stale_gps_location`. Past a hard cutoff the planner falls back to home when set.
- A participant (other than the caller) with `sharing.isHidden(p, caller)` cannot be used with `source: "live"`: warning or 403 `not_sharing`. They can still be planned with `home` or a custom pin.

Abuse limits: at most 15 participants, one in-flight solve per user (`KeyedQueue` in `services/concurrency.ts`), and the matrix cache limits OSRM load.

Optional phase 2: `POST /api/v1/rides/plans` and `GET /api/v1/rides/plans/:id` (a `ride_plans` table with the request and result as `jsonb`, visible to participants, with an expiry). Notifying participants needs a new opt-in FCM message type (`fcm-service.ts` only sends `lt_cmd` commands today). Decide separately.

## Milestones

Pushing to `main` ships the server as `:latest`. Merge M4 only after OSRM runs in production; until then the endpoint would silently use the estimate fallback.

- [ ] **M1. Infrastructure** (needs VPS access)
  - [ ] OSRM prep job and service in the `~/legacy` compose project, no published port
  - [ ] `OSRM_URL` in the tracker server's environment
  - [ ] `docs/ride-planner.md` with the compose snippet and refresh procedure
- [ ] **M2. Home and location resolution**
  - [x] `users.home_checkpoint_id` in `schema.sql` and `ensureBackendSchema()`
  - [x] `PUT /api/v1/profile/home`, `home_checkpoint_id` in `GET /api/v1/profile` and roster entries
  - [x] OpenAPI and README entries, server tests (deleted checkpoint, other user's checkpoint)
  - [x] Flutter: "Home" row on the profile tab with a checkpoint picker (`home_checkpoint_card.dart`), stored on this device only
  - [ ] Flutter: `CheckpointsProvider` syncs the pick to the endpoint, one-time push of the local pick
  - [ ] `latestPositions()`, staleness rule, sharing rule (`services/ride-locations.ts`)
- [ ] **M3. Solver and routing client**
  - [ ] `services/routing/*` (OSRM, estimate, fallback, cache)
  - [ ] `services/ride-solver.ts`, with the benchmark
- [ ] **M4. API**
  - [ ] `POST /api/v1/rides/optimize` in `app.ts`, read-token allow-list
  - [ ] OpenAPI, README, Google Maps URL builder
  - [ ] (optional) plans endpoints
- [ ] **M5. Client**
  - [x] Planner mock screen (`ride_planner_screen.dart`): seat stepper, car and drop-off pickers, add passenger or driver, opened from the Travel tab ("Plan Group Ride"), sample data, 9 widget tests
  - [ ] Place model, "To place / Back home" toggle, editable place picker over checkpoints
  - [ ] Real roster, per-person origin and destination, "Auto" car with optional pin, `passenger_seats` mapping
  - [ ] Call the endpoint (debounced, last request wins), loading, error and warning states
  - [ ] Draw the polyline on `MapScene`, open the Maps link, real departure time
  - [ ] Update `test/ride_planner_test.dart`

## Testing

Solver unit tests (`test/ride-solver.test.ts`, synthetic matrices, no network):

- Capacity overflow gives `insufficient_seats`; the driver's own seat is not double counted.
- A left-out driver becomes a passenger and takes a seat.
- A pinned driver is honoured; an infeasible pin warns.
- Pickup always precedes dropoff; a per-person destination adds a stop; a dropoff equal to the car's end point merges.
- Return trip: same-place pickups cost zero and each driver ends at their own home.
- One car beats two in `fastest_total`, while `balanced_detours` splits to cut the longest ride.
- A brute-force oracle on random instances of up to 6 people proves exactness.
- Worst-case benchmark (4 cars, 11 passengers) asserting the time budget and recording the real number.

Other tests:

- Location resolution: stale versus heartbeat fixes, sharing blocks, missing home, deleted home checkpoint.
- A fake OSRM on `node:http`: `/table`, `/route`, a `null` pair, timeouts, the breaker and the cache.
- Route-level tests with PGlite for auth, scope and 403 paths.
- Optional CI job against a real OSRM on a tiny extract, outside the default `npm test`.
- End to end with the emulator: use a throwaway PostGIS and `FIREBASE_SERVICE_ACCOUNT_JSON=''`, per CLAUDE.md, so no live pushes are sent.

## Open points

- Confirm the centro extract covers every region the group drives to, and that the VPS has the RAM.
- Left-out driver on a return trip: the default `driver_required: true` is a proposal.
- Plans, sharing and notifications (phase 2) are undecided.
- Guests (people without an account) are not supported; the roster is real users only. A guest would need a custom pin and a name.
