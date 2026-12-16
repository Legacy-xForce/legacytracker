import type { Pool } from "pg";

/**
 * Turns "where is everyone" into coordinates for the ride planner: a live fix,
 * a saved home, a checkpoint, the trip's place, or a pin the caller dropped.
 *
 * The rules, in one place:
 * - Live position only for people who share it with the caller. Hiding applies
 *   to live GPS alone: a home is a pick from the public checkpoints.
 * - A fix is "stale" past 15 minutes. Age counts the newest of the fix and the
 *   last time the phone reported in, because a stationary phone sends
 *   heartbeats instead of new positions: an old fix does not mean it moved.
 * - A stale fix is used, with a warning. Past six hours, or with no fix at all,
 *   the person's home is used instead when they have one.
 */

/** A live fix older than this is flagged. */
export const LIVE_FIX_MAX_AGE_MS = 15 * 60_000;
/** Past this a live fix is replaced by the person's home when they have one. */
export const LIVE_FIX_HARD_MAX_AGE_MS = 6 * 60 * 60_000;

export interface Fix {
  latitude: number;
  longitude: number;
  /** When the phone took the fix (ISO 8601). */
  recordedAt: string;
  /** The last time the phone reported in at all, heartbeats included. */
  lastSeenAt: string | null;
}

export interface HomeSpot {
  checkpointId: string;
  name: string;
  latitude: number;
  longitude: number;
}

export interface CheckpointSpot {
  id: string;
  name: string;
  latitude: number;
  longitude: number;
}

export type LocationSpec =
  | { source: "live" }
  | { source: "home" }
  | { source: "place" }
  | { source: "checkpoint"; checkpointId: string }
  | {
      source: "custom";
      latitude: number;
      longitude: number;
      label: string | null;
    };

export type LocationSource =
  "live" | "home" | "custom" | "checkpoint" | "place";

export interface ResolvedPoint {
  latitude: number;
  longitude: number;
  label: string;
  source: LocationSource;
  /** Live fixes only: seconds since the newest sign of life. */
  fixAgeS: number | null;
}

export interface PlannerWarning {
  code: string;
  user_id?: string;
  message: string;
}

export interface LocationProblem {
  user_id: string;
  field: "origin" | "destination";
  reason:
    "not_sharing" | "no_home_set" | "no_live_location" | "unknown_checkpoint";
}

export interface ResolveContext {
  callerId: string;
  now: Date;
  place: { latitude: number; longitude: number; label: string };
  fixes: ReadonlyMap<string, Fix>;
  homes: ReadonlyMap<string, HomeSpot>;
  checkpoints: ReadonlyMap<string, CheckpointSpot>;
  names: ReadonlyMap<string, string>;
  /** Whether `ownerId` hides their live location from `viewerId`. */
  isHidden: (ownerId: string, viewerId: string) => boolean;
  liveMaxAgeMs?: number;
  liveHardMaxAgeMs?: number;
}

export type Resolution =
  | { ok: true; point: ResolvedPoint; warnings: PlannerWarning[] }
  | { ok: false; problem: LocationProblem };

/** Seconds since the phone last showed any sign of life. */
export function fixAgeSeconds(fix: Fix, now: Date): number {
  const recorded = Date.parse(fix.recordedAt);
  const seen = fix.lastSeenAt ? Date.parse(fix.lastSeenAt) : Number.NaN;
  const newest = Math.max(
    Number.isNaN(recorded) ? -Infinity : recorded,
    Number.isNaN(seen) ? -Infinity : seen,
  );
  return Math.max(0, Math.round((now.getTime() - newest) / 1000));
}

/** Whether the in-memory point should win over the stored row (a tie goes to memory). */
export function memoryIsNewer(
  memoryRecordedAt: string | undefined,
  storedRecordedAt: string | null,
): boolean {
  return (
    memoryRecordedAt !== undefined &&
    (storedRecordedAt === null || memoryRecordedAt >= storedRecordedAt)
  );
}

export function resolveLocation(
  context: ResolveContext,
  userId: string,
  spec: LocationSpec,
  field: "origin" | "destination",
): Resolution {
  const problem = (reason: LocationProblem["reason"]): Resolution => ({
    ok: false,
    problem: { user_id: userId, field, reason },
  });
  const name = context.names.get(userId) ?? userId;

  switch (spec.source) {
    case "place":
      return {
        ok: true,
        point: { ...context.place, source: "place", fixAgeS: null },
        warnings: [],
      };

    case "custom":
      return {
        ok: true,
        point: {
          latitude: spec.latitude,
          longitude: spec.longitude,
          label: spec.label ?? "Custom pin",
          source: "custom",
          fixAgeS: null,
        },
        warnings: [],
      };

    case "checkpoint": {
      const checkpoint = context.checkpoints.get(spec.checkpointId);
      if (!checkpoint) return problem("unknown_checkpoint");
      return {
        ok: true,
        point: {
          latitude: checkpoint.latitude,
          longitude: checkpoint.longitude,
          label: checkpoint.name,
          source: "checkpoint",
          fixAgeS: null,
        },
        warnings: [],
      };
    }

    case "home": {
      const home = context.homes.get(userId);
      if (!home) return problem("no_home_set");
      return { ok: true, point: homePoint(home), warnings: [] };
    }

    case "live": {
      if (
        userId !== context.callerId &&
        context.isHidden(userId, context.callerId)
      ) {
        return problem("not_sharing");
      }
      const home = context.homes.get(userId);
      const fix = context.fixes.get(userId);
      if (!fix) {
        if (!home) return problem("no_live_location");
        return {
          ok: true,
          point: homePoint(home),
          warnings: [
            {
              code: "stale_gps_location",
              user_id: userId,
              message: `${name} has no GPS location yet; using their home.`,
            },
          ],
        };
      }
      const ageS = fixAgeSeconds(fix, context.now);
      const maxS = (context.liveMaxAgeMs ?? LIVE_FIX_MAX_AGE_MS) / 1000;
      const hardS =
        (context.liveHardMaxAgeMs ?? LIVE_FIX_HARD_MAX_AGE_MS) / 1000;
      if (ageS > hardS && home) {
        return {
          ok: true,
          point: homePoint(home),
          warnings: [
            {
              code: "stale_gps_location",
              user_id: userId,
              message: `${name}'s GPS location is ${describeAge(ageS)} old; using their home.`,
            },
          ],
        };
      }
      return {
        ok: true,
        point: {
          latitude: fix.latitude,
          longitude: fix.longitude,
          label: name,
          source: "live",
          fixAgeS: ageS,
        },
        warnings:
          ageS > maxS
            ? [
                {
                  code: "stale_gps_location",
                  user_id: userId,
                  message: `${name}'s GPS location is ${describeAge(ageS)} old.`,
                },
              ]
            : [],
      };
    }
  }
}

function homePoint(home: HomeSpot): ResolvedPoint {
  return {
    latitude: home.latitude,
    longitude: home.longitude,
    label: home.name,
    source: "home",
    fixAgeS: null,
  };
}

function describeAge(seconds: number): string {
  const minutes = Math.round(seconds / 60);
  if (minutes < 120) return `${minutes} min`;
  return `${Math.round(minutes / 60)} h`;
}

// ---- reading the database ---------------------------------------------------

export interface MemoryFix {
  latitude: number;
  longitude: number;
  recordedAt: string;
}

export interface UserRow {
  id: string;
  name: string;
  fix: Fix | null;
}

/**
 * Each user's newest known position, for `userIds`: the newest stored row or
 * the in-memory point, whichever is newer. Live points are never stored, so the
 * memory can be ahead of history. Users that do not exist are left out.
 *
 * This is the cheap half of the roster snapshot: no dwell seeding.
 */
export async function latestPositions(
  pool: Pick<Pool, "query">,
  userIds: readonly string[],
  memory: ReadonlyMap<string, MemoryFix>,
): Promise<Map<string, UserRow>> {
  const { rows } = await pool.query<{
    id: string;
    name: string;
    last_seen_at: Date | null;
    recorded_at: Date | null;
    latitude: number | null;
    longitude: number | null;
  }>(
    `SELECT u.id, u.name, u.last_seen_at, l.recorded_at, l.latitude, l.longitude
     FROM users u
     LEFT JOIN LATERAL (
       SELECT recorded_at,
              ST_Y(location::geometry) AS latitude,
              ST_X(location::geometry) AS longitude
       FROM location_history
       WHERE user_id = u.id
       ORDER BY recorded_at DESC
       LIMIT 1
     ) l ON true
     WHERE u.id = ANY($1::text[])`,
    [userIds],
  );
  const result = new Map<string, UserRow>();
  for (const row of rows) {
    const lastSeenAt = row.last_seen_at
      ? new Date(row.last_seen_at).toISOString()
      : null;
    const storedAt = row.recorded_at
      ? new Date(row.recorded_at).toISOString()
      : null;
    const remembered = memory.get(row.id);
    let fix: Fix | null = null;
    if (memoryIsNewer(remembered?.recordedAt, storedAt) && remembered) {
      fix = {
        latitude: remembered.latitude,
        longitude: remembered.longitude,
        recordedAt: remembered.recordedAt,
        lastSeenAt,
      };
    } else if (
      storedAt !== null &&
      row.latitude !== null &&
      row.longitude !== null
    ) {
      fix = {
        latitude: row.latitude,
        longitude: row.longitude,
        recordedAt: storedAt,
        lastSeenAt,
      };
    }
    result.set(row.id, { id: row.id, name: row.name, fix });
  }
  return result;
}

/** The home checkpoint of each user in `userIds` that has one. */
export async function loadHomes(
  pool: Pick<Pool, "query">,
  userIds: readonly string[],
): Promise<Map<string, HomeSpot>> {
  const { rows } = await pool.query<{
    user_id: string;
    checkpoint_id: string;
    name: string;
    latitude: number;
    longitude: number;
  }>(
    `SELECT u.id AS user_id, c.id AS checkpoint_id, c.name,
            ST_Y(c.location::geometry) AS latitude,
            ST_X(c.location::geometry) AS longitude
     FROM users u
     JOIN checkpoints c ON c.id = u.home_checkpoint_id
     WHERE u.id = ANY($1::text[])`,
    [userIds],
  );
  return new Map(
    rows.map((row) => [
      row.user_id,
      {
        checkpointId: row.checkpoint_id,
        name: row.name,
        latitude: row.latitude,
        longitude: row.longitude,
      },
    ]),
  );
}

/** Checkpoints by id; unknown or malformed ids are simply absent. */
export async function loadCheckpoints(
  pool: Pick<Pool, "query">,
  ids: readonly string[],
): Promise<Map<string, CheckpointSpot>> {
  if (ids.length === 0) return new Map();
  const { rows } = await pool.query<CheckpointSpot>(
    `SELECT id, name,
            ST_Y(location::geometry) AS latitude,
            ST_X(location::geometry) AS longitude
     FROM checkpoints
     WHERE id::text = ANY($1::text[])`,
    [ids],
  );
  return new Map(rows.map((row) => [row.id, row]));
}
