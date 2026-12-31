# Legacy Tracker — Server

Node.js/TypeScript backend for the Legacy Tracker real-time location sharing app. Built with [Fastify](https://www.fastify.io/) and PostgreSQL (PostGIS).

## Features

- REST API for user profiles
- Batched, idempotent location ingestion from the app's native tracking engine, with WebSocket broadcast to connected viewers
- Live mode: while someone has the map open, devices are pushed (FCM) to stream in realtime; otherwise they batch
- Long-lived device tokens for background uploads, one-time tickets for WebSocket upgrades
- Personal API tokens (`X-API-Token`, read or write) for integrations, each
  optionally limited to the addresses that may use it
- Trip/session history for replay

See [`docs/location-tracking.md`](../../docs/location-tracking.md) for the end-to-end design.

## Requirements

- Node.js ≥ 18
- PostgreSQL with the **PostGIS** extension

## Getting started

### 1. Apply the database schema

```bash
psql $DATABASE_URL -f src/db/schema.sql
```

### 2. Configure environment

Create a `.env` file (or export variables):

| Variable       | Default                                    | Description              |
|----------------|--------------------------------------------|--------------------------|
| `DATABASE_URL` | `postgres://localhost:5432/legacytracker`  | PostgreSQL connection URL |
| `PORT`         | `3000`                                     | HTTP/WS listen port      |
| `FIREBASE_SERVICE_ACCOUNT_JSON` | — | Service-account JSON for FCM tracking commands (live mode). Without it devices only batch. |
| `ANDROID_RELEASES_REPO` | `Legacy-xForce/legacytracker` | GitHub repository whose `android-v*` releases the app updates itself from. Empty disables update checks. |
| `GITHUB_TOKEN` | — | Optional; raises GitHub's API rate limit for the release lookups. |
| `AUTH_JWKS_URI` | `https://auth.legacy-group.tech/.well-known/jwks.json` | Legacy Auth's JWKS, used to verify access tokens. |
| `AUTH_ISSUER` | `https://auth.legacy-group.tech` | `iss` required in access tokens; must match Legacy Auth's `JWT_ISSUER`. |
| `ANDROID_MIN_SUPPORTED_CODE` | `0` | Oldest Android build (`version_code`) still allowed; older builds show "Update required". |
| `AUTH_ALLOWED_CLIENTS` | `tracker-spa,tracker-mobile` | OIDC clients (`client_id`) whose access tokens are accepted, and the `aud` of back-channel logout tokens. |
| `AUTH_MOBILE_CLIENT` | `tracker-mobile` | The only OIDC client allowed to register devices and request Mapbox tokens. |
| `DEVICE_INACTIVITY_DAYS` | `30` | A phone that has not uploaded for this many days is signed out (its device token is revoked). |
| `DEVICE_RETENTION_DAYS` | `30` | Revoked device rows (and their retired-token history) are deleted this many days after revocation. |
| `CORS_ALLOWED_ORIGINS` | — | Comma-separated browser origins allowed to call the API. Unset reflects any origin (and logs a warning). |
| `WEB_APP_URL` | `https://legacytracker.pages.dev` | Web map that a browser opening the API root (`GET /`) is redirected to. |
| `TRUSTED_PROXY_CIDRS` | Cloudflare's published ranges plus `loopback` and `uniquelocal` | Comma-separated networks whose `X-Forwarded-For` entries are believed. Sets Fastify's `trustProxy`, so it decides what `request.ip` is, which the logs carry. API token address checks resolve their own client address instead (see [API tokens](#api-tokens)); a wrong list here only mislabels logs. |
| `MAPBOX_SECRET_TOKEN` | — | Mapbox secret token with `tokens:write`, `styles:read` and `fonts:read`. Server-side only; mints the app's temporary tokens. The app cannot show a map until this is set. |
| `MAPBOX_USERNAME` | — | Mapbox account that owns the temporary tokens. |
| `OSRM_URL` | — | Base URL of the `osrm-routed` that road-routes the group ride planner, e.g. `http://osrm:5000` on the Docker network (see `docs/ride-planner.md`). Unset, or when OSRM is down, the planner falls back to straight-line estimates and says so (`routing: "estimate"`). |
| `OSRM_TIMEOUT_MS` | `2000` | How long one OSRM request may take before the planner estimates instead. Three failures in a row pause OSRM for 30 s. |
| `ROUTING_ROAD_FACTOR` | `1.3` | Straight-line fallback: road length over crow-flies distance. |
| `ROUTING_SPEED_KMH` | `45` | Straight-line fallback: average speed. |
| `MAPBOX_TOKEN_TTL_SECONDS` | `3300` | Lifetime of minted temporary tokens (60–3600). Tokens are cached per user and renewed five minutes before expiry. |

### 3. Run

```bash
# development (ts-node, no build step)
npm run dev

# production
npm run build
npm start

# unit tests (session building, live-mode controller, dwell tracking)
npm test
```

Schema changes are applied idempotently at startup by `ensureBackendSchema()`.

### Running the app against a local server

The app talks to production unless built with `BACKEND_URL`. From the Android
emulator the host machine is `10.0.2.2` (debug builds allow cleartext HTTP):

```bash
cd src/client
flutter run --dart-define=BACKEND_URL=http://10.0.2.2:3000
```

Leave `FIREBASE_SERVICE_ACCOUNT_JSON` empty when pointing a dev server at a
shared database: with it set, opening the map sends "go live" pushes to every
registered device.

### Docker

```bash
docker build -t legacytracker-server .
docker run -p 3000:3000 -e DATABASE_URL=<url> legacytracker-server
```

The image exposes port `3000` and defines a `HEALTHCHECK` against `/health` for Coolify.

## API reference

All REST endpoints require an `Authorization: Bearer <access_token>` header or an `X-API-Token` header (see [API tokens](#api-tokens)). The access token is verified against Legacy Auth's JWKS (`AUTH_JWKS_URI`), must be ES256 with `iss` = `AUTH_ISSUER`, and has the OpenID Provider shape (header `typ: at+jwt`): `aud` must be `tracker` and `client_id` one of `AUTH_ALLOWED_CLIENTS` (otherwise `401`). The RFC 9068 `scope` decides access: `tracker.write` may do anything, `tracker.read` only what a read API token may (otherwise `403 { "error": "This session is read-only" }`), neither is `403`. Legacy password-login tokens are no longer accepted (Phase 4 of `docs/oidc-migration.md`).

The user identity is taken from the `sub` claim. When a user row is created, the server stores the human-readable display name from the token claims (`display_name`, then `name`, then the login username) when available, instead of defaulting to the UUID subject.

The web app renders this reference, with examples, from the OpenAPI document in `src/web/src/lib/openapi.ts` using Scalar at `/docs`.

### API tokens

Personal tokens for integrations: they act as the user who created them, never
expire and don't rotate by themselves. Send one as
`X-API-Token: legacy-tracker-01a15968-64aa-707d-8904-a6a408611289`; it takes
precedence over `Authorization`.

- `read` tokens may make every `GET` request plus `POST /api/v1/streams/ticket`
  (their WebSocket stream ignores uploads). Anything else is `403 { "error": "This API token is read-only" }`.
- `write` tokens may do anything the user's session can, except the
  session-only routes below (`403`).
- Token management, `POST /api/v1/devices` and `POST /api/v1/fcm-token` need a
  signed-in session, so a leaked token can't mint replacements. Changing a
  token's allowed addresses is session-only too, and only the web app and the
  phone app do it.
- A token may list the addresses allowed to use it (`allowed_ips`: plain IPv4 or
  IPv6, or CIDR prefixes such as `198.51.100.0/24`, at most 32). Anything else
  is `403 { "error": "This API token is not allowed from your address" }`, and
  the rejection is logged with the address it saw. An empty list, which is what
  every token starts with, allows any address; uploads through a device token
  and the WebSocket itself (a single-use ticket) are not filtered.
- The address a token is judged against is the hop our proxy reported: the
  rightmost `X-Forwarded-For` entry, or the socket peer when no proxy is in
  front. Behind Cloudflare that hop is one of *their* addresses for everyone,
  so a request whose edge falls inside Cloudflare's published ranges is answered
  with the visitor named by `CF-Connecting-IP`, and any other request keeps its
  edge. That header is believed only on that proof of where the request came
  from, because Traefik forwards it untouched and a caller reaching us directly
  could bring its own. Since the edge is what the proxy saw on the wire rather
  than anything the caller wrote, a request that skips the CDN is still matched
  by its real address. `TRUSTED_PROXY_CIDRS` (see
  [Environment](#2-configure-environment)) shapes `request.ip`, which the
  rejection log carries. See `src/services/client-address.ts`.
- Restricting addresses is defence in depth, not an access boundary: the origin
  is reachable directly as well as through Cloudflare, which is worth closing
  for its own sake (firewall 443 to their ranges, or a tunnel).
- Only `sha256(token)` is stored: the value is shown once, at creation or
  rotation. Up to 25 tokens per user. Deleting one marks it
  `deleted = true` (soft delete) instead of removing the row, so its request
  history stays in the database for inspection; deleted tokens no longer
  authenticate, count against the limit or appear in the API.
- Every request made with a token is written to `api_token_requests` (method,
  path without the query string, status, client address, user agent and
  duration), including requests the scope or address allowlist refused.
- For security, live token metadata and these trails are visible to every
  signed-in user: `GET /api/v1/api-tokens/all` lists everyone's live tokens
  (owner included) and any live token's trail can be read by id. Secrets are
  never part of either, and only the owner can create, rotate, edit or delete.
  Deleted tokens are not exposed by the API; inspect them in the database.
- Removing someone's tracker access also ends their integrations: a
  back-channel logout reporting lost access (see [Sign-out](#sign-out-back-channel-logout))
  marks that user's tokens deleted, as does a legacy JWT that lacks
  `scopes.tracker`.

| Method   | Path                              | Auth | Description |
|----------|-----------------------------------|------|-------------|
| `GET`    | `/api/v1/api-tokens`              | JWT  | `{ "tokens": [{ "id", "name", "scope", "token_hint", "allowed_ips", "created_at", "last_used_at", "rotated_at" }], "your_ip": "203.0.113.7" }`, newest first. |
| `GET`    | `/api/v1/api-tokens/all`          | JWT  | `{ "tokens": [...] }` with every user's live tokens, ordered by owner then newest first. Each entry adds `user_id` and `user_name` to the summary. Any signed-in user may call it. Deleted tokens are not listed. |
| `POST`   | `/api/v1/api-tokens`              | JWT  | Body `{ "name"?: "Home Assistant", "scope": "read" \| "write" }`. `201` with the summary plus `token`. `400` on a bad scope or at the limit. |
| `POST`   | `/api/v1/api-tokens/:id/rotate`   | JWT  | Replaces the value (the old one stops working at once); returns the summary plus the new `token`. `404` if not yours. |
| `PATCH`  | `/api/v1/api-tokens/:id`          | JWT  | Body `{ "allowed_ips": ["203.0.113.7", "198.51.100.0/24"] }` replaces the list (empty lifts the restriction). Returns the summary; applies to the next request at once. `400` on an entry that is not an address or prefix, `404` if not yours. |
| `DELETE` | `/api/v1/api-tokens/:id`          | JWT  | `{ "deleted": true }`, or `404`. The row is kept with `deleted = true` to preserve its request history. |
| `GET`    | `/api/v1/api-tokens/:id/requests` | JWT  | `{ "requests": [{ "id", "method", "path", "status_code", "client_ip", "user_agent", "duration_ms", "created_at" }], "has_more": false, "next_before": null }`, newest first. Any signed-in user may read any live token's trail. `limit` is 1–200 (default 50); pass `next_before` back as `before` for older entries. `404` if no live token has that id. |

### Profile

| Method  | Path                    | Description |
|---------|-------------------------|-------------|
| `GET`   | `/api/v1/profile`       | The current user's profile: `{ "id", "name", "profile_picture_url", "role", "home_checkpoint_id" }`. |
| `PUT`   | `/api/v1/profile/home`  | Body `{ "checkpoint_id": "<uuid>" \| null }` picks one of the shared checkpoints as your home, or clears it. Returns the profile. `400` on a missing key or a malformed id, `404` if no checkpoint has that id. Deleting the checkpoint clears the pick. Everyone can see it, also people you hide your location from: checkpoints are public, and the group ride planner needs it to plan a ride home. |

Profile pictures live in Legacy Auth, which is the source of truth: users
change them on Legacy Auth's settings page, and the tracker stores no image.
Every user object the API returns — the profile, roster/snapshot entries,
live and presence updates, history and leaderboard entries — carries
`profile_picture_url`, the public `<AUTH_ISSUER>/auth/profile-picture/<user_id>`
URL (it answers `404` when the account has no picture).

### Sharing

Everyone sees everyone by default; a user can hide their location from individual people.

| Method | Path                           | Description |
|--------|--------------------------------|-------------|
| `GET`  | `/api/v1/sharing`              | `{ "hidden_from": ["<userId>", …] }`: who you currently hide your location from. |
| `PUT`  | `/api/v1/sharing/:viewerId`    | Body `{ "enabled": boolean }`. `false` hides you from that person, `true` shows you again. `400` if `enabled` is not a boolean or `viewerId` is you, `404` for an unknown user. |

### Group rides

Plans who drives whom for a group going to a place, or coming back from it. Stateless: nothing is stored, so
read-only tokens may call it. See `src/services/ride-planner.ts` and `docs/group-ride-planner.md`.

| Method | Path                      | Description |
|--------|---------------------------|-------------|
| `POST` | `/api/v1/rides/optimize`  | Body `{ "trip": { "direction": "to_place" \| "from_place", "place": { "checkpoint_id" \| "latitude", "longitude", "label"? }, "depart_at"? }, "mode": "fastest_total" \| "balanced_detours", "alpha"?, "refresh_stale"?, "participants": [{ "user_id", "manual_name"?, "role": "driver" \| "passenger", "passenger_seats"?, "driver_required"?, "preferred_driver_id"?, "origin"?, "destination"? }] }` where a location is `{ "source": "live" \| "home" \| "place" }`, `{ "source": "checkpoint", "checkpoint_id" }` or `{ "source": "custom", "latitude", "longitude", "label"? }`. Returns `{ "routes": [{ "driver_id", "seats_used", "seats_total", "total_duration_s", "total_distance_m", "direct_duration_s", "polyline" (precision 6), "google_maps_url", "stops": [{ "type": "start" \| "pickup" \| "dropoff" \| "destination", "user_id", "label", "latitude", "longitude", "eta", "leg_duration_s", "detour_delta_s", "location_source", "fix_age_s", "passenger_ids"? }] }], "warnings": [{ "code", "user_id"?, "message" }], "optimal", "routing": "osrm" \| "estimate", … }`. `400` on a malformed body (more than 25 people or 6 drivers, no driver, a lock on a non-driver…); `403 { "error": "not_sharing", "user_ids" }` when `live` is asked for someone who hides from you; `404` for an unknown user or place; `422` when no plan exists (`unresolvable_location` with `problems`, or `no_feasible_plan` with an `insufficient_seats` or `pin_infeasible` warning). Warnings: `stale_gps_location`, `routing_estimated`, `unroutable_location`, `solver_timeout`, `maps_url_truncated`. |

Saved trips belong to the signed-in account. Saving a trip stores its planner setup, including location choices.
The planner recalculates routes when the saved setup is opened. Creating or updating a trip needs a write session.

| Method | Path | Description |
|--------|------|-------------|
| `GET` | `/api/v1/rides/saved` | Returns `{ "trips": [{ "id", "name" }] }` in newest-first order. |
| `POST` | `/api/v1/rides/saved` | Accepts `{ "name", "setup" }`. Names may have up to 80 characters. Draft setups may have a null `trip.place` and an empty `participants` array. Returns `201` with `{ "id", "name" }`. |
| `GET` | `/api/v1/rides/saved/:id` | Returns `{ "id", "name", "setup" }` or `404` if the account has no trip with that ID. |
| `PUT` | `/api/v1/rides/saved/:id` | Replaces the name and setup using the same body as creation. Returns `{ "id", "name" }` or `404`. |

Calendar participants without Tracker profiles use request-local ids of the form `calendar:<participant id>` and the optional `manual_name` field. Specify a custom location or checkpoint on the home side of the trip for each of these participants. The authenticated `GET /api/v1/rides/profiles?ids=<comma-separated account ids>` endpoint returns the matching Tracker ids and home checkpoint ids for up to 25 accounts.

Going to a place, people start from their live position (or `home`, or a pin) and arrive at `trip.place`; coming
back, everyone starts at `trip.place` and each is dropped at their own home. A passenger can be dropped
somewhere else on the way with a per-person `destination`. A driver may be left out of the plan and ride
along, unless `driver_required` (the default coming back, where every car is parked at the start).

### Checkpoints (named places)

Shared circular places. A person inside one is shown as "at <name>" instead of a street.

| Method   | Path                       | Description |
|----------|----------------------------|-------------|
| `GET`    | `/api/v1/checkpoints`      | Every checkpoint, newest first, each with `can_edit` for the caller. |
| `POST`   | `/api/v1/checkpoints`      | Body `{ "name", "emoji", "latitude", "longitude", "radius_m" }` (one emoji or `""`, radius 10-250 m). `201` with the checkpoint, `400` on invalid input, `409` if the name is taken. |
| `PATCH`  | `/api/v1/checkpoints/:id`  | Same fields; omit `emoji` to keep the stored one. Only the creator may edit: `403` otherwise, `404` if it does not exist, `409` on a name clash. |
| `DELETE` | `/api/v1/checkpoints/:id`  | Creator only. `{ "deleted": true }`, `403`, or `404`. |

Checkpoint arrival preferences require a signed-in session. Both routes return
`{ "enabled", "push_available", "checkpoints": [{ "id", "name", "emoji" }], "users": [{ "id", "name", "include_new_checkpoints", "checkpoint_ids" }] }`.
The user list contains other users who currently share with the caller.

| Method | Path | Description |
|--------|------|-------------|
| `GET` | `/api/v1/checkpoint-notifications` | Read the caller's preferences. Alerts are off by default. |
| `PATCH` | `/api/v1/checkpoint-notifications` | Send one change shape. `{ "enabled": boolean }` pauses or resumes alerts. `{ "user_id": string, "include_new_checkpoints": boolean }` controls future checkpoints for one user. `{ "user_ids": string[], "checkpoint_ids": string[], "selected": boolean }` updates all specified pairs. Returns `409` when a user or checkpoint is no longer available. |

### Health

`GET /health` returns `200 {"status":"ok"}`; it is the container healthcheck and needs no auth.

### Devices

The app's native tracking engine uploads while the app is closed, so it uses a
long-lived device token instead of the user JWT.

| Method   | Path                    | Auth | Description |
|----------|-------------------------|------|-------------|
| `POST`   | `/api/v1/devices`       | JWT  | Body `{ "platform": "android", "replaces": "<old device id>" }` (both optional). Returns `{ "device_id", "device_token" }`. **One phone per account:** every other phone of the account is signed out (its token is revoked as `replaced` and its streams are closed), and a phone signed out that way gets `409 {"error":"device_replaced"}` on re-registration until the user signs in again. OpenID Provider tokens must come from `AUTH_MOBILE_CLIENT` (the app), otherwise `403`. |
| `GET`    | `/api/v1/devices/:id/status` | JWT, read API token, or that device's own token | Returns `{ "active": bool, "replaced": bool }`: whether the phone still holds the account's credential, and whether another phone took it. |
| `DELETE` | `/api/v1/devices/:id`   | JWT, write API token, or that device's own token | Revokes the token (sign-out). |

Device tokens rotate: an upload that sends `Authorization: Device <token>` and
`X-Token-Rotation: 1` gets `device_token` (the replacement) in its response once
the token is 24 hours old. The old token keeps working until the replacement is
first used. If a replaced token comes back it means a second copy exists: the
reuse is logged with the device and user id, and that hash is consumed — no new
token is issued to whoever presented it, and the device is not revoked. The
real phone keeps tracking with its current token without any user action.
Clients that don't send the header keep their token unchanged.

Only `sha256(token)` is stored.

A phone that has not uploaded for `DEVICE_INACTIVITY_DAYS` (default 30) is
signed out: its token is revoked as `inactive` and it has to register again.
A back-channel logout also revokes the phone registered with that OP session,
and lost access revokes every device of the account. Device rows stay readable
for `DEVICE_RETENTION_DAYS` (default 30) after revocation so an old token that
comes back is recognised as retired, then they are deleted — the table does not
grow forever with reinstalls and old phones.

### Mapbox tokens

Release builds of the phone app contain no Mapbox token. Before creating the
map they ask the tracker for a short-lived temporary token, which the server
mints with its `MAPBOX_SECRET_TOKEN` and caches per user until five minutes
before expiry.

| Method | Path                     | Auth | Description |
|--------|--------------------------|------|-------------|
| `POST` | `/api/v1/mapbox/token`   | JWT  | Session-only; OpenID Provider tokens must come from `AUTH_MOBILE_CLIENT` (the app), otherwise `403`. Returns `{ "token": "tk.…", "expires_at": "2026-10-25T13:00:00.000Z" }` with `Cache-Control: no-store`. `503` when `MAPBOX_SECRET_TOKEN`/`MAPBOX_USERNAME` are not configured or Mapbox refuses the request. |

The endpoint refuses API tokens and never logs the minted token or the secret.
Temporary tokens cannot be revoked or restricted to URLs, so they expire within
an hour and are renewed ahead of time; see [`docs/mapbox.md`](../../docs/mapbox.md).

### App updates

| Method | Path                          | Auth | Description |
|--------|-------------------------------|------|-------------|
| `GET`  | `/api/v1/app/android/latest`  | none | The current stable Android release: `{ "version_code", "version_name", "apk_url", "sha256", "size", "notes", "published_at", "min_supported_code" }` (builds below `min_supported_code` must update first), or 204 when none is published. Never returns a prerelease. |
| `GET`  | `/api/v1/app/android/nightly` | none | The newest CI build from the rolling `nightly` prerelease. Same fields, plus `"channel": "nightly"` and `"commit": "<short sha>"`; `version_name` also carries the commit. 204 when the prerelease has no complete build. Only a device whose owner chose the nightly channel calls this. |

Stable releases are GitHub releases tagged `android-v<name>+<code>`, read every
five minutes; a new one is announced to every device with an FCM
`lt_cmd: update` push. Nightly builds are raw `--release` APKs published by CI
to the `nightly` prerelease, named `legacytracker-<short sha>.apk`; they are
never pushed and the stable endpoint ignores them twice over (prerelease flag
and tag). See [`docs/app-updates.md`](../../docs/app-updates.md).

### Location

| Method | Path                    | Description                                                                  |
|--------|-------------------------|------------------------------------------------------------------------------|
| `POST` | `/api/v1/location`      | Ingest one or more points. Auth: `Bearer <JWT>`, `Device <token>` or a write API token. |
| `POST` | `/api/v1/users/:userId/location-refresh` | Wakes that user's phone for a fresh fix and waits (up to 25 s) for a fix newer than the one already held to report in. `200` with their roster entry, `504 device_unreachable`, `403 not_sharing`, `409 no_device`, `404`. Auth: `Bearer <JWT>` or a write API token. |

Request body (single object or array, any order):

```json
{
  "coords": {
    "latitude": 45.0703,
    "longitude": 7.6869,
    "speed": 12.5,
    "heading": 270,
    "accuracy": 4.8
  },
  "timestamp": "2026-06-13T10:00:00.000Z",
  "source": "move",
  "battery_level": 81,
  "is_charging": false,
  "app_version": "1.9.2",
  "tracking_issues": ["battery_optimization"]
}
```

`tracking_issues` (optional): the phone settings that currently block or delay
location updates, sent by the device on the newest point of an upload. Codes:
`location_services_off`, `location_permission`, `background_location`,
`precise_location`, `battery_optimization`; unknown codes are dropped. `[]`
means nothing is wrong; leaving the field out (older builds) keeps the last
report. Stored in `users.tracking_issues` and sent to viewers as
`tracking_issues` on snapshot entries and live/presence updates (never in the
redacted entry of a user who hides from the viewer). See
`services/tracking-issues.ts`.

`app_version` (optional): the installed app version (`1.9.2`) the phone sends
with every point. The newest report wins and is stored in `users.app_version`;
leaving the field out (older builds) keeps the last one. Like battery, it is
sent to viewers on snapshot entries and live/presence updates, and omitted from
the redacted entry of a user who hides from the viewer.

`source`: `trip_start` / `move` / `trip_end` (recorded path), `ping` (on-demand
fix), `heartbeat` (parked liveness), `live` (realtime while watched — broadcast
only, **never stored**). Inserts are idempotent on `(user_id, recorded_at)`.

Response: `{ "received", "stored", "live_ttl_s" }` — `live_ttl_s > 0`
tells the device to stream realtime for that long. A rotated device token adds
`"device_token"` (sent with `Cache-Control: no-store`).

### Tracking commands (FCM)

Data-only messages sent to every registered token when live mode changes:
`{ "type": "tracking_command", "lt_cmd": "live" | "idle" | "refresh" | "update", "lt_ttl": "600" }`.
`refresh` asks one device for a fresh fix (`location-refresh`); `update` announces a new Android release.
`live` goes out at high priority (60 s TTL) when the first viewer opens the
map and is renewed every 4 min; `idle` follows 45 s after the last viewer
leaves. iOS uses background pushes (`apns-push-type: background`, priority 5).
Tokens FCM reports as unregistered are pruned.

### History

| Method | Path              | Description |
|--------|-------------------|-------------|
| `GET`  | `/api/v1/history` | Query `user_id` (default: caller), `from`, `to` (ISO 8601). Returns `{ "user_id", "profile_picture_url", "sessions": [...], "stops": [...] }`: trips with `start_at`, `end_at`, `duration_seconds`, `distance_meters`, `avg_speed`, `top_speed`, `point_count` and `points`, plus the stays between consecutive trips as `stops` with `start_at` (arrival), `end_at` (next departure), `duration_seconds`, `latitude`, `longitude` and `point_count` — a stay is at least 10 minutes at the same spot, so a gap spent travelling unrecorded is not one. With `points=false` the points are left out — the app's trip calendar fetches a month of summaries that way. Windows are capped at 30 days (93 without points) and at 100000 points; when the cap bites, the response carries `"truncated": true` and only the newest points in the window are returned. |
| `DELETE` | `/api/v1/history` | Query `from`, `to` (ISO 8601, both required, both inclusive). Erases the **caller's own** stored points in that window and returns `{ "deleted": n }`. A trip is deleted with its `start_at`..`end_at`, a day with its whole local day; trips aren't stored, they are derived from the points. There is no `user_id`: nobody can delete someone else's history. Needs a signed-in user (not a device token); windows are capped at 30 days. |

### Travel leaderboard

| Method | Path | Description |
|---|---|---|
| `GET`  | `/api/v1/leaderboard` | Query `from`, `to` (ISO 8601, both required; windows are capped at 366 days). Returns `{ "from", "to", "entries": [...] }`, furthest first: `user_id`, `username`, `profile_picture_url`, `rank` (equal distances share one), `distance_meters`, `duration_seconds` (time on trips), `avg_speed` (distance over that time), `top_speed` (m/s) and `trip_count`. Built from the same trips as `/api/v1/history`, so drift while parked doesn't count. Only people with a trip in the window are listed, plus the caller; people who hide their location from the caller are left out. |

### WebSocket stream

| Method | Path               | Description                                       |
|--------|--------------------|---------------------------------------------------|
| `POST` | `/api/v1/streams/ticket` | Issue a single-use ticket (60 s TTL). Returns `{ "ticket": "<uuid>" }`. |
| `GET`  | `/api/v1/stream?ticket=<uuid>` | Upgrade to WebSocket. Receives a `snapshot` message on connect, then live location updates. |

#### WebSocket messages (server → client)

**Snapshot** (sent once on connect):

```json
{
  "type": "snapshot",
  "users": [
    { "user_id": "alice", "username": "alice", "profile_picture_url": "https://auth.legacy-group.tech/auth/profile-picture/alice", "latitude": 45.07, "longitude": 7.68, "speed": 0, "heading": null, "recorded_at": "...", "here_since": "..." }
  ]
}
```

The snapshot uses each user's newest point (in memory or the latest stored row),
so it is complete right after a restart.

Each entry also carries `home_checkpoint_id` (the checkpoint the user picked as
home, or `null`). It is present on redacted entries too (`{ "user_id",
"username", "sharing": false, "home_checkpoint_id" }`): hiding your location
does not hide a pick from the public checkpoints. It is not part of live updates;
it changes with the next snapshot.

`here_since` is when the user arrived where they are now (the app's "Here
for"): the start of the run of points within 100 m of each other with no trip
point in between. It is `null` until a user has any location. The newest
point's `recorded_at` can't serve: a parked phone still sends fresh fixes while
someone watches. See `services/dwell-tracker.ts`.

**Live update** (broadcast on ingest when a user's newest point moved forward):

```json
{ "user_id": "alice", "username": "alice", "profile_picture_url": "https://auth.legacy-group.tech/auth/profile-picture/alice", "latitude": 45.07, "longitude": 7.68, "speed": 12.5, "heading": 270, "recorded_at": "...", "here_since": "...", "battery_level": 81, "is_charging": false, "app_version": "1.9.2", "tracking_issues": [], "last_seen_at": "..." }
```

**Presence update** (same position, or an older batch arriving late): the same
message without coordinates — refreshes `last_seen_at`, `here_since`, battery
and app version only.

**Signed out** (just before the server closes the socket, after a back-channel
logout for the session that opened it): `{ "type": "signed_out" }`. Clients
drop their tokens and show the sign-in screen.

#### WebSocket messages (client → server)

`{ "type": "map_active", "active": true }` — whether this viewer's map is on
screen; drives live mode.

### Sign-out (back-channel logout)

| Method | Path | Description |
|--------|------|-------------|
| `POST` | `/auth/backchannel-logout` | Called by Legacy Auth, not by clients. Form body `logout_token=<JWT>` ([OIDC Back-Channel Logout](https://openid.net/specs/openid-connect-backchannel-1_0.html)): ES256 from `AUTH_ISSUER`, `typ: logout+jwt`, `aud` one of `AUTH_ALLOWED_CLIENTS`, at most 5 min old, the back-channel `events` member, no `nonce`. `200`, or `400` for an invalid token. |

A token with `sid` closes the WebSocket streams opened with that OP session
(`signed_out` message); one with only `sub` closes all of the user's
session streams (API-token streams stay). When `events` also holds
`urn:legacy:event:access-revoked` (the account lost the tracker scope or was
disabled), the user's API tokens are deleted and all of their streams close.

## Project layout

```
src/
  app.ts       # Fastify app, routes, startup
  config/      # PostgreSQL connection pool
  db/          # schema.sql
  services/    # one module per concern: auth and tokens, live mode, FCM,
               # dwell and trips, sharing, checkpoints, app releases, ...
test/          # node:test unit tests (npm test)
```
