import type { Pool } from "pg";
import {
  memoryIsNewer,
  type CheckpointSpot,
  type Fix,
  type HomeSpot,
  type UserRow,
} from "./ride-locations";

export interface MemoryFix {
  latitude: number;
  longitude: number;
  recordedAt: string;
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
