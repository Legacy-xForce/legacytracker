CREATE EXTENSION IF NOT EXISTS postgis;

CREATE TABLE IF NOT EXISTS users (
  id text PRIMARY KEY,
  name text NOT NULL,
  role text NOT NULL DEFAULT 'user',
  last_seen_at timestamptz,
  -- Latest power state reported with any location/heartbeat, so the WS
  -- snapshot can show battery badges even right after a server restart.
  battery_level integer,
  is_charging boolean,
  -- Installed app version reported with uploads, so the roster can tell which
  -- build a user is running even right after a server restart.
  app_version text,
  -- Phone settings the device last reported as blocking location updates
  -- (see services/tracking-issues.ts); empty when nothing is wrong.
  tracking_issues text[] NOT NULL DEFAULT '{}',
  created_at timestamptz NOT NULL DEFAULT now()
);

CREATE TABLE IF NOT EXISTS saved_rides (
  id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  user_id text NOT NULL REFERENCES users(id) ON DELETE CASCADE,
  name text NOT NULL CHECK (char_length(name) BETWEEN 1 AND 80),
  setup jsonb NOT NULL,
  created_at timestamptz NOT NULL DEFAULT now()
);

CREATE INDEX IF NOT EXISTS saved_rides_owner_idx
  ON saved_rides (user_id, created_at DESC, id DESC);

CREATE TABLE IF NOT EXISTS user_fcm_tokens (
  user_id text NOT NULL REFERENCES users(id),
  token text NOT NULL,
  updated_at timestamptz NOT NULL DEFAULT now(),
  PRIMARY KEY (user_id, token)
);

-- Pruning dead tokens deletes by token alone.
CREATE INDEX IF NOT EXISTS user_fcm_tokens_token_idx ON user_fcm_tokens (token);

-- Long-lived, revocable upload credentials for the native tracking engine.
-- Background uploads can't depend on the short-lived JWT: the app may stay
-- closed for days, and refreshing a rotating refresh token from two places
-- (native engine + Dart auth) races. Only sha256(token) is stored.
-- The engine alone rotates the token: a day-old token gets a replacement in
-- an upload response (see services/device-auth.ts).
CREATE TABLE IF NOT EXISTS devices (
  id text PRIMARY KEY,
  user_id text NOT NULL REFERENCES users(id),
  token_hash text NOT NULL UNIQUE,
  platform text,
  session_sid text,
  created_at timestamptz NOT NULL DEFAULT now(),
  last_seen_at timestamptz,
  revoked_at timestamptz,
  -- The token before the latest rotation; accepted until the replacement is
  -- first used, in case the response carrying it was lost.
  prev_token_hash text,
  token_issued_at timestamptz NOT NULL DEFAULT now()
);

CREATE INDEX IF NOT EXISTS devices_user_idx ON devices (user_id);
CREATE UNIQUE INDEX IF NOT EXISTS devices_prev_token_hash_idx ON devices (prev_token_hash);

-- Replaced tokens. One coming back means a second copy exists: the reuse is
-- logged and that hash is consumed, while the device keeps tracking.
CREATE TABLE IF NOT EXISTS device_token_history (
  token_hash text PRIMARY KEY,
  device_id text NOT NULL REFERENCES devices(id),
  retired_at timestamptz NOT NULL DEFAULT now()
);

CREATE INDEX IF NOT EXISTS device_token_history_device_idx ON device_token_history (device_id, retired_at);

-- Personal API tokens for integrations, sent as `X-API-Token`. They never
-- expire; the owner rotates or deletes them. `read` tokens may only read,
-- `write` tokens may do anything the owner's session can except manage
-- tokens and devices. `allowed_ips` holds addresses or CIDR prefixes the token
-- may be used from; empty means no restriction. Only sha256(token) is stored;
-- `token_hint` is a short, non-secret label for lists. Deleting a token sets
-- `deleted`, keeping the row (and its request trail) for auditing while
-- `authenticate` ignores it.
CREATE TABLE IF NOT EXISTS api_tokens (
  id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  user_id text NOT NULL REFERENCES users(id),
  name text NOT NULL,
  scope text NOT NULL CHECK (scope IN ('read', 'write')),
  token_hash text NOT NULL UNIQUE,
  token_hint text NOT NULL,
  allowed_ips text[] NOT NULL DEFAULT '{}',
  created_at timestamptz NOT NULL DEFAULT now(),
  last_used_at timestamptz,
  rotated_at timestamptz,
  deleted boolean NOT NULL DEFAULT false
);

CREATE INDEX IF NOT EXISTS api_tokens_user_idx ON api_tokens (user_id);

-- Every request made with an API token, including ones its scope or address
-- allowlist refused, so an owner can audit an integration and a leaked token
-- leaves a trail. Tokens are soft-deleted, so deleting one keeps this history;
-- a hard delete would remove it with the token. Query strings are never
-- stored.
CREATE TABLE IF NOT EXISTS api_token_requests (
  id bigserial PRIMARY KEY,
  token_id uuid NOT NULL REFERENCES api_tokens(id) ON DELETE CASCADE,
  user_id text NOT NULL,
  method text NOT NULL,
  path text NOT NULL,
  status_code integer NOT NULL,
  client_ip text,
  user_agent text,
  duration_ms integer,
  created_at timestamptz NOT NULL DEFAULT now()
);

-- The activity view pages by `id DESC` within one token, so this index both
-- filters and orders without a sort.
CREATE INDEX IF NOT EXISTS api_token_requests_token_id_idx
  ON api_token_requests (token_id, id DESC);

-- Retention deletes by age; nothing queries by user_id.
CREATE INDEX IF NOT EXISTS api_token_requests_created_at_idx
  ON api_token_requests (created_at);

CREATE TABLE IF NOT EXISTS location_history (
  id bigserial PRIMARY KEY,
  user_id text NOT NULL REFERENCES users(id),
  recorded_at timestamptz NOT NULL,
  location geography(Point, 4326) NOT NULL,
  speed double precision NOT NULL DEFAULT 0,
  heading double precision,
  -- Horizontal accuracy (metres, 68% radius) as reported by the device.
  accuracy double precision,
  -- 'move' | 'trip_start' | 'trip_end' | 'ping' | 'heartbeat' (new engine),
  -- 'foreground' (legacy clients). 'live' points are broadcast-only and never
  -- stored.
  source text,
  created_at timestamptz NOT NULL DEFAULT now()
);

-- Idempotent re-flush after a partial upload failure.
CREATE UNIQUE INDEX IF NOT EXISTS location_history_user_recorded_uniq
  ON location_history (user_id, recorded_at);

CREATE INDEX IF NOT EXISTS location_history_location_gist_idx
  ON location_history USING GIST (location);

-- Shared named circles ("Home", "Office"). Everyone with the tracker scope
-- sees them; only the creator or an admin may change one. Names are unique
-- case-insensitively, ignoring surrounding whitespace.
CREATE TABLE IF NOT EXISTS checkpoints (
  id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  name text NOT NULL,
  emoji text NOT NULL DEFAULT '',
  location geography(Point, 4326) NOT NULL,
  radius_m integer NOT NULL CHECK (radius_m BETWEEN 10 AND 250),
  created_by text NOT NULL REFERENCES users(id),
  created_at timestamptz NOT NULL DEFAULT now(),
  updated_at timestamptz NOT NULL DEFAULT now()
);

CREATE UNIQUE INDEX IF NOT EXISTS checkpoints_name_uniq
  ON checkpoints (lower(btrim(name)));

-- The checkpoint a user picked as their home (group ride planner). After
-- checkpoints because of the foreign key; deleting the checkpoint clears it.
ALTER TABLE users ADD COLUMN IF NOT EXISTS home_checkpoint_id uuid
  REFERENCES checkpoints(id) ON DELETE SET NULL;

CREATE INDEX IF NOT EXISTS checkpoints_location_gist_idx
  ON checkpoints USING GIST (location);

-- A user's opt-out from showing their location to one specific other user.
-- Sharing is on by default, so only the pairs switched off have a row.
CREATE TABLE IF NOT EXISTS location_share_blocks (
  owner_id text NOT NULL REFERENCES users(id),
  viewer_id text NOT NULL REFERENCES users(id),
  created_at timestamptz NOT NULL DEFAULT now(),
  PRIMARY KEY (owner_id, viewer_id)
);

-- Checkpoint arrival subscriptions and the last confirmed observations.
ALTER TABLE checkpoints ADD COLUMN IF NOT EXISTS boundary_updated_at timestamptz NOT NULL DEFAULT now();

ALTER TABLE user_fcm_tokens ADD COLUMN IF NOT EXISTS session_sid text;

CREATE TABLE IF NOT EXISTS checkpoint_notification_settings (
     recipient_id text PRIMARY KEY REFERENCES users(id) ON DELETE CASCADE,
     enabled_since timestamptz
   );

CREATE TABLE IF NOT EXISTS checkpoint_notification_users (
     recipient_id text NOT NULL REFERENCES checkpoint_notification_settings(recipient_id) ON DELETE CASCADE,
     tracked_id text NOT NULL REFERENCES users(id) ON DELETE CASCADE,
     include_new_since timestamptz,
     PRIMARY KEY (recipient_id, tracked_id),
     CHECK (recipient_id <> tracked_id)
   );

CREATE INDEX IF NOT EXISTS checkpoint_notification_users_tracked_idx
     ON checkpoint_notification_users (tracked_id);

CREATE TABLE IF NOT EXISTS checkpoint_notification_choices (
     recipient_id text NOT NULL,
     tracked_id text NOT NULL,
     checkpoint_id uuid NOT NULL REFERENCES checkpoints(id) ON DELETE CASCADE,
     selected boolean NOT NULL,
     changed_at timestamptz NOT NULL DEFAULT clock_timestamp(),
     PRIMARY KEY (recipient_id, tracked_id, checkpoint_id),
     FOREIGN KEY (recipient_id, tracked_id)
       REFERENCES checkpoint_notification_users(recipient_id, tracked_id) ON DELETE CASCADE
   );

CREATE TABLE IF NOT EXISTS checkpoint_arrival_state (
     user_id text PRIMARY KEY REFERENCES users(id) ON DELETE CASCADE,
     recorded_at timestamptz,
     snapshot jsonb
   );
