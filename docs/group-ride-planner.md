# Group Ride Planner: backend and integration plan

Status: in progress. The server is feature complete behind `POST /api/v1/rides/optimize` (home checkpoint, location resolution, routing with fallback, exact solver, API, OpenAPI and README), and has been verified end to end against a real OSRM on the centro extract and a real PostGIS. OSRM is now deployed on the VPS and the server reads it through `OSRM_URL` (reported in the PR by whoever ran the deploy; I could not check it from here). The Flutter planner calls the endpoint (models, service, controller and screen under `src/client/lib/src/features/travel/`) and draws the roads on the app's Mapbox map (`ride_route_map.dart`). The web app has the same planner (`src/web`, see "Web" below). The whole Flutter screen (emulator) and the web planner (headless Chromium) have both been run against a local server with a fake sign-in provider, a real PostGIS and a real OSRM. Still open: a check of the web planner against the production server. Same-place stops on return trips were not grouped; that is fixed in #274 (see "Findings").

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

## Client: what the mock lacked, and what replaced it

The first mock only knew one hard-coded destination. These gaps are closed in `src/client`:

1. **Destination and direction:** `RidePlannerController` holds a `RideDirection` (`to_place` / `from_place`) and a place picked from the shared checkpoints. A "To a place / Back home" toggle flips the defaults; per-person overrides are cleared on a flip.
2. **Per-person origin and destination:** each card has From / To pickers (automatic, live, home, the place, any checkpoint) that map to `RideLocation`.
3. **Real people:** the squad is built from the live roster (`TrackingController.peers`), whose entries now carry `home_checkpoint_id`.
4. **Cars:** passengers default to "any car"; a manual pick is `preferred_driver_id`.
5. **Seats:** the UI shows `passenger_seats` (seats besides the driver's own), so there is no off-by-one conversion.
6. **Routes** come from the server: ETAs, detours (said once per rider), the decoded polyline, riders on the destination stop. The map is the app's Mapbox map (`ride_route_map.dart`): a casing and a coloured road per car, a dot per stop, the place as a circle, and the camera fitted once the style has loaded. Without a token source it shows a placeholder.
7. **States:** debounced planning with the newest request winning, loading, refusal and error messages with names, warnings (old position with a refresh button), departure time, Open in Maps and Copy link.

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
- Client: `CheckpointsProvider` loads the pick with the checkpoint list (`GET /api/v1/profile`) and saves it with `PUT /api/v1/profile/home`, rolling back if the server refuses. Nothing is kept on the device: the local-only picker never shipped, so there is no existing pick to migrate.

### 2. Routing: OSRM

Infrastructure (on the VPS, outside this repo; document the compose snippet in `docs/ride-planner.md`):

- `osrm-prep` one-shot service: download the extract, then `osrm-extract -p /opt/car.lua`, `osrm-partition`, `osrm-customize` (MLD) into a named volume.
- `osrm-routed --algorithm mld --max-table-size 100`, from **the same image that ran the prep job** (an older `osrm/osrm-backend` build refuses the files with a format error), on the Docker network only (`http://osrm:5000`), **no `ports:`** (same rule as the DB).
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

Algorithm (up to 25 people and six drivers, exact when the search finishes within its budget):

1. **Per-car cost `cost(d, S)`:** DP over each passenger's status (waiting, onboard, delivered), so 3^k states times the last node. Memoised per `(driver, passenger bitmask)` and computed lazily. For k ≤ 6 it is about 10^5 operations.
2. **Outer branch-and-bound:** assign passengers one at a time to cars. Order pinned passengers first, then the hardest (farthest) ones. Prune on capacity (`|S_d| ≤ passenger_seats_d`) and on pins. Enumerate active-driver subsets (at most 16) and check that seats cover the people. Seed the incumbent with greedy cheapest insertion.
3. **Objectives:** `fastest_total` minimises Σ duration. `balanced_detours` minimises α·Σ + (1−α)·max, with α = 0.6 by default (request-tunable). Both are monotone in per-car duration, so a partial assignment is a valid lower bound.
4. Run a Floyd–Warshall closure on the matrix first (at most about 50 nodes), so the triangle inequality holds on noisy road data and the bound stays sound.
5. A deadline of about 15 ms returns the best incumbent with `optimal: false` and warning `solver_timeout`.

Performance, measured (8 random groups each, default 15 ms budget, a laptop): up to 4 cars of 4 seats with 11 riders solves **optimally in at most about 12 ms**; 3 cars of 5 seats with 12 riders, 6 cars with 9 riders and 4 cars of 6 seats with 10 riders hit the budget on some groups and return the best plan found (`optimal: false`, `solver_timeout`), in at most about 30 ms. The "under 20 ms" target therefore holds for realistic groups (cars of at most 4 seats), not for every conceivable one. A regression test (`speed` in `test/ride-solver.test.ts`) fails if it ever falls back to brute-force behaviour. Through the real endpoint a cold plan takes about 25 ms with OSRM (matrix and route calls included) and about 6 ms once the matrix is cached.

### 4. API: `POST /api/v1/rides/optimize`

Stateless. Uses `authenticate()` with default options. Add it to the read-token allow-list in `isAllowedForScope`; otherwise read-only tokens get a 403 on every POST.

```ts
type LocationSpec =
  | { source: "live" }                 // resolved on the server, client coordinates are never trusted
  | { source: "home" }                 // the checkpoint the person picked as home
  | { source: "place" }                // the trip's place
  | { source: "checkpoint"; checkpoint_id: string }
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
  participants: {                      // at most 25
    user_id: string;
    role: "driver" | "passenger";
    passenger_seats?: number;          // drivers only, required, 0–8 (seats excluding the driver)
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
  location_source: "live" | "home" | "custom" | "checkpoint" | "place"; fix_age_s: number | null;
  passenger_ids?: string[];            // `destination` only: riders who get out where the route ends
}
interface CarRoute {
  driver_id: string; seats_used: number; seats_total: number;
  total_duration_s: number; total_distance_m: number; direct_duration_s: number;
  polyline: string; polyline_precision: 6; google_maps_url: string; stops: Stop[];
}
interface OptimizeResponse {
  direction: "to_place" | "from_place"; mode: string; depart_at: string;
  place: { label: string; latitude: number; longitude: number };
  objective_value: number; optimal: boolean; routing: "osrm" | "estimate";
  routes: CarRoute[];                  // only the cars that are on the road
  warnings: { code: WarningCode; user_id?: string; message: string }[];
}
// Warnings on a 200: the plan is usable, but look at it.
type WarningCode = "stale_gps_location" | "routing_estimated" | "unroutable_location"
  | "solver_timeout" | "maps_url_truncated";
```

Status codes (what was built; refusals are errors, not warnings, because there is no plan to show):

- **200** with `warnings` for a degraded plan.
- **400** validation: more than 25 people or 6 drivers, no driver, bad seats, a pin on a non-driver, malformed locations, `depart_at` more than 14 days ahead.
- **403** `{ "error": "not_sharing", "user_ids": [...] }`: someone's live position was asked for and they hide it from the caller.
- **404** an unknown participant (`user_ids`) or an unknown place checkpoint.
- **422** `{ "error": "unresolvable_location", "problems": [{ "user_id", "field": "origin" | "destination", "reason": "no_home_set" | "no_live_location" | "unknown_checkpoint" }] }`, or `{ "error": "no_feasible_plan", "warnings": [{ "code": "insufficient_seats" | "pin_infeasible", "message" }] }`.

Stops, as built: a rider's `detour_delta_s` is the same number on their pickup and their dropoff (the car's extra time because of that rider), so do not add the two. Riders who get out where the driver's route ends are not separate `dropoff` stops; they are listed in `passenger_ids` of the `destination` stop. A driver who is left out rides as a passenger and has no route of their own.

Google Maps link: `https://www.google.com/maps/dir/?api=1&origin=…&destination=…&waypoints=a%7Cb&travelmode=driving`. Google documents a cap on waypoints per URL (about 9; verify when implementing). Excess waypoints are dropped with `maps_url_truncated`.

Live positions: a new `latestPositions(userIds)` helper is extracted from `buildSnapshot()` (latest stored row vs in-memory point, whichever is newer) without the dwell seeding.

Staleness and sharing:

- A live fix is stale when `max(recorded_at, last_seen_at)` is older than 15 minutes (`LIVE_FIX_MAX_AGE_MS`). It is used with warning `stale_gps_location`. Past six hours, or with no fix at all, the planner falls back to the person's home when they have one, and otherwise answers 422 `no_live_location`. A phone that is stationary reports no GPS, so a recent heartbeat keeps an old position fresh.
- A participant (other than the caller) with `sharing.isHidden(p, caller)` cannot be used with `source: "live"`: 403 `not_sharing`. Their home is a public checkpoint and is **not** hidden, so they can still be planned with `home`, a checkpoint or a custom pin.
- `refresh_stale: true` first asks the stale phones (never those who hide from the caller, and only ones with a registered device) for a fresh position through `LocationRefreshCoordinator`, then plans with whatever arrived.

Abuse limits: at most 25 participants, one in-flight solve per user (`KeyedQueue` in `services/concurrency.ts`), and the matrix cache limits OSRM load.

Optional phase 2: `POST /api/v1/rides/plans` and `GET /api/v1/rides/plans/:id` (a `ride_plans` table with the request and result as `jsonb`, visible to participants, with an expiry). Notifying participants needs a new opt-in FCM message type (`fcm-service.ts` only sends `lt_cmd` commands today). Decide separately.

## Milestones

Pushing to `main` ships the server as `:latest`. Merge M4 only after OSRM runs in production; until then the endpoint would silently use the estimate fallback.

- [x] **M1. Infrastructure**
  - [x] OSRM prep job and service in the `~/legacy` compose project, no published port (reported deployed, not verified from here)
  - [x] `OSRM_URL` in the tracker server's environment (same)
  - [x] `docs/ride-planner.md` with the compose snippet, refresh procedure and measured sizes (prep took 2 min with a 3.7 GB RAM peak, the service uses about 670 MB; verified locally in Docker on the real centro extract)
- [x] **M2. Home and location resolution**
  - [x] `users.home_checkpoint_id` in `schema.sql` and `ensureBackendSchema()`
  - [x] `PUT /api/v1/profile/home`, `home_checkpoint_id` in `GET /api/v1/profile` and roster entries
  - [x] OpenAPI and README entries, server tests (deleted checkpoint, other user's checkpoint)
  - [x] Flutter: "Home" row on the profile tab with a checkpoint picker (`home_checkpoint_card.dart`)
  - [x] Flutter: `CheckpointsProvider` loads and saves the pick through the profile endpoints
  - [x] `latestPositions()`, staleness rule, sharing rule (`services/ride-locations.ts`), SQL verified on a real PostGIS
- [x] **M3. Solver and routing client**
  - [x] `services/routing/*` (OSRM, estimate, fallback, circuit breaker, cache)
  - [x] `services/ride-solver.ts`, exact (brute-force oracle), with the speed test and measured numbers
- [x] **M4. API** (OSRM is deployed, so the endpoint no longer falls back to estimates in production)
  - [x] `POST /api/v1/rides/optimize` in `app.ts`, read-token allow-list
  - [x] OpenAPI, README, Google Maps URL builder
  - [ ] (optional) plans endpoints
- [ ] **M5. Client**
  - [x] Models and `RideService` with typed refusals (`ride_plan.dart`, `ride_service.dart`), polyline decoder, `UserProfile.homeCheckpointId` from the roster
  - [x] `RidePlannerController`: squad, direction, place, mode, departure; debounced planning, newest request wins
  - [x] Screen: "To a place / Back home" toggle, place picker over checkpoints, per-person From / To / car pickers, seat stepper, add and remove people
  - [x] Loading, error, warning and blocker states; refresh of old positions; open in Maps and copy link; real ETAs and detours
  - [x] Tests: `ride_planner_test.dart` (screen), `ride_planner_controller_test.dart`, `ride_service_test.dart`, `roster_home_test.dart`
  - [x] Checked against a local server with real OSRM and PostGIS (both directions, refusals, live positions, stale warning)
  - [x] Draw the road lines on the native `MapScene` map (`ride_route_map.dart`); scene helpers and the placeholder are unit tested, and the map was checked on an emulator with real OSRM roads
  - [x] Try the whole planner screen on an emulator against a local server with a fake sign-in: sign-in, roster, server checkpoints, both directions, stale warnings with Refresh, Balanced detours, Copy link (share sheet) and Open in Maps (hands over to Google Maps)
- [ ] **M6. Web**
  - [x] `api/rides.ts`, `lib/ride-plan.ts` (polyline6 decoder, parser, car colour tokens), `stores/rides.ts`
  - [x] `RidePlanner.vue` panel and the Travel tab entry
  - [x] `RideLayer.vue` map layer with theme colours
  - [x] "Set as my home" on the Checkpoints tab, `Peer.homeCheckpointId`
  - [x] Tests: `ride-plan`, `rides-store`, `ride-planner`, `ride-layer`, `home-checkpoint`
  - [ ] Try it against the production server once this is merged and deployed (the web app is not deployed from the PR)

## Web

The browser map can plan rides too. It stays read-only about the viewer's own location: the planner reads everyone's position from the roster, exactly as the app does, and the viewer is just another member of the squad.

- **Entry:** a "Plan a group ride" button at the top of the Travel tab opens the planner in the side panel (`view === 'ride'` in `views/MapView.vue`); the back arrow returns to Travel. Closing it forgets the squad.
- **Panel** (`components/travel/RidePlanner.vue`): "To a place / Back home" toggle, a place picker over the shared checkpoints, mode, departure time, the squad (driver or rider, seats, a car lock for riders when there are two or more drivers, From and To per person, add and remove), then the result: warnings, a card per car with its stop timeline (worded like the phone's), "Open in Maps" (https links only) and "Copy link". Refusals are shown with names, and an old position gets a "Refresh positions" button.
- **Map** (`components/travel/RideLayer.vue`): one GeoJSON source with a casing and a coloured road per car, dots for starts and pickups, the place as a pill, and the camera fitted to the route only when the route changes (a replan to the same route does not move the view). The road fades while a newer plan loads. Colours come from theme tokens (`CAR_COLOR_TOKENS`), never hard-coded.
- **State** (`stores/rides.ts`): the same rules as the Flutter controller, debounced by 350 ms with the newest request winning, the last plan kept (dimmed) while the next loads, blockers instead of a request when someone hides their location and has no home (to the place) or has no home (back), and the same sentences for errors and warnings. `api/rides.ts` has the call (40 s timeout) and the typed refusals; `lib/ride-plan.ts` the wire types, the polyline6 decoder and the parser.
- **Home:** each place in the Checkpoints tab has a "Set as my home" button (`PUT /api/v1/profile/home`; pressing it again clears it). `stores/checkpoints.ts` reads the pick from `GET /api/v1/profile`, and the roster's `home_checkpoint_id` is `Peer.homeCheckpointId`.
- **Checked:** `npm run build`, `format:check` and 445 tests, plus a Playwright run of the real app (desktop and phone widths, Mapbox live) with the backend, auth and stream mocked at the network level. It looked at both directions, a stale warning, the blocker for someone with no home and the Checkpoints tab. It found, and the fix removed, clipped From / To labels and a place pill hidden under the map controls.

## Testing

Solver unit tests (`test/ride-solver.test.ts`, synthetic matrices, no network):

- Capacity overflow gives `insufficient_seats`; the driver's own seat is not double counted.
- A left-out driver becomes a passenger and takes a seat.
- A pinned driver is honoured; an infeasible pin warns.
- Pickup always precedes dropoff; a per-person destination adds a stop; a dropoff equal to the car's end point merges.
- Return trip: same-place pickups cost zero and each driver ends at their own home.
- One car beats two in `fastest_total`, while `balanced_detours` splits to cut the longest ride.
- A brute-force oracle on random instances of up to 6 people proves exactness.
- Speed (4 cars of 4 seats, 11 riders, solved exactly within the budget; an oversized group still answers quickly). Numbers are in the Performance paragraph above.

Other tests:

- Location resolution: stale versus heartbeat fixes, sharing blocks, missing home, deleted home checkpoint.
- `test/routing.test.ts`: polyline, estimate, the OSRM client against a fake `osrm-routed` on `node:http` (`/table`, `/route`, a `null` pair, bad shapes, timeouts), the fallback, the circuit breaker and the cache.
- `test/ride-planner.test.ts`, `ride-request.test.ts`, `maps-url.test.ts`, `ride-locations.test.ts`: planning both directions, sharing, homes, warnings, refresh, validation.
- `test/ride-locations.db.test.ts`: the SQL loaders on a real PostGIS, skipped unless `RIDE_TEST_DATABASE_URL` is set.
- `test/routing-osrm.integration.test.ts`: a real `osrm-routed` and whole plans on real roads, skipped unless `OSRM_TEST_URL` is set.
- Done by hand: the real server over HTTP on a throwaway PostGIS and a local OSRM, with read and write API tokens: 401 without credentials; 200 for both directions; 403 `not_sharing` after the person hid their location through `PUT /api/v1/sharing/:viewerId`, while their home still planned; 422 for a missing home or position; 400 and 404 cases; a read token refused on `PUT /api/v1/profile/home`; all requests in `api_token_requests`.
- Web: 445 tests in the whole suite, of which 76 are new (`ride-plan`, `rides-store`, `ride-planner`, `ride-layer`, `home-checkpoint`).
- Flutter: 67 tests across the screen, controller, service and roster parsing. A throwaway test also ran the Dart client against the real server on PostGIS and OSRM (plans, 403 / 404 / 422 refusals, a stale live position); it was not kept.
- Not done: an optional CI job against a real OSRM on a tiny extract.
- End to end with the emulator: use a throwaway PostGIS and `FIREBASE_SERVICE_ACCOUNT_JSON=''`, per CLAUDE.md, so no live pushes are sent.

## Open points

- Confirm the centro extract covers every region the group drives to, and that the VPS can spare about 4 GB of RAM for the prep job (the service itself needs about 700 MB). A trip outside the extract is estimated and warned about, not refused.
- Left-out driver on a return trip: the default `driver_required: true` is a proposal.
- Plans, sharing and notifications (phase 2) are undecided.
- Guests (people without an account) are not supported; the roster is real users only. A guest would need a custom pin and a name.

## Findings from the local end-to-end run

- Web and phone were run against the same local stack: PostGIS, OSRM on the centro extract, a fake OpenID provider, and the server with push disabled. Both sign in through the real OIDC flow.
- Both directions, the stale-position warning with its Refresh button, Balanced detours, Copy link and Open in Maps all worked. The web blocker for a person with no home also worked. The Refresh button was tried with fresh positions posted for the stale people: the warning cleared and the plan was unchanged.
- **Same-place stops were not grouped (fixed in #274).** On a return trip everyone is picked up at the same place, and both clients list each pickup as its own row at the same time ("Pick up Cy · Lakeside Cabin", "Pick up Bea · Lakeside Cabin"). The plan says consecutive stops at one place should be grouped, and neither client did it. #274 makes both clients show them as one row.
