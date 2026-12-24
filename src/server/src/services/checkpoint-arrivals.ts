import type { Pool, PoolClient } from "pg";
import { haversineMeters, type LatLng } from "./geo";

export const CHECKPOINT_ARRIVAL_SCHEMA = [
  "ALTER TABLE checkpoints ADD COLUMN IF NOT EXISTS boundary_updated_at timestamptz NOT NULL DEFAULT now()",
  "ALTER TABLE user_fcm_tokens ADD COLUMN IF NOT EXISTS session_sid text",
  `CREATE TABLE IF NOT EXISTS checkpoint_notification_settings (
     recipient_id text PRIMARY KEY REFERENCES users(id) ON DELETE CASCADE,
     enabled_since timestamptz
   )`,
  `CREATE TABLE IF NOT EXISTS checkpoint_notification_users (
     recipient_id text NOT NULL REFERENCES checkpoint_notification_settings(recipient_id) ON DELETE CASCADE,
     tracked_id text NOT NULL REFERENCES users(id) ON DELETE CASCADE,
     include_new_since timestamptz,
     PRIMARY KEY (recipient_id, tracked_id),
     CHECK (recipient_id <> tracked_id)
   )`,
  `CREATE INDEX IF NOT EXISTS checkpoint_notification_users_tracked_idx
     ON checkpoint_notification_users (tracked_id)`,
  `CREATE TABLE IF NOT EXISTS checkpoint_notification_choices (
     recipient_id text NOT NULL,
     tracked_id text NOT NULL,
     checkpoint_id uuid NOT NULL REFERENCES checkpoints(id) ON DELETE CASCADE,
     selected boolean NOT NULL,
     changed_at timestamptz NOT NULL DEFAULT clock_timestamp(),
     PRIMARY KEY (recipient_id, tracked_id, checkpoint_id),
     FOREIGN KEY (recipient_id, tracked_id)
       REFERENCES checkpoint_notification_users(recipient_id, tracked_id) ON DELETE CASCADE
   )`,
  `CREATE TABLE IF NOT EXISTS checkpoint_arrival_state (
     user_id text PRIMARY KEY REFERENCES users(id) ON DELETE CASCADE,
     recorded_at timestamptz,
     snapshot jsonb
   )`,
];

type PreferenceChange =
  | { enabled: boolean }
  | { user_id: string; include_new_checkpoints: boolean }
  | { user_ids: string[]; checkpoint_ids: string[]; selected: boolean };

const uuid = /^[0-9a-f]{8}-(?:[0-9a-f]{4}-){3}[0-9a-f]{12}$/i;

function ids(value: unknown): string[] | null {
  if (
    !Array.isArray(value) ||
    !value.length ||
    !value.every((id) => typeof id === "string" && id.length > 0)
  ) {
    return null;
  }
  return [...new Set<string>(value)];
}

export function parseCheckpointNotificationChange(
  value: unknown,
): PreferenceChange | null {
  if (value == null || typeof value !== "object" || Array.isArray(value)) {
    return null;
  }
  const body = value as Record<string, unknown>;
  if (typeof body.enabled === "boolean" && Object.keys(body).length === 1) {
    return { enabled: body.enabled };
  }
  if (
    typeof body.user_id === "string" &&
    body.user_id.length > 0 &&
    typeof body.include_new_checkpoints === "boolean" &&
    Object.keys(body).length === 2
  ) {
    return {
      user_id: body.user_id,
      include_new_checkpoints: body.include_new_checkpoints,
    };
  }
  const userIds = ids(body.user_ids);
  const checkpointIds = ids(body.checkpoint_ids);
  if (
    typeof body.selected === "boolean" &&
    Object.keys(body).length === 3 &&
    userIds &&
    checkpointIds?.every((id) => uuid.test(id))
  ) {
    return {
      user_ids: userIds,
      checkpoint_ids: [...new Set(checkpointIds.map((id) => id.toLowerCase()))],
      selected: body.selected,
    };
  }
  return null;
}

type Preferences = {
  enabled: boolean;
  checkpoints: { id: string; name: string; emoji: string }[];
  users: {
    id: string;
    name: string;
    include_new_checkpoints: boolean;
    checkpoint_ids: string[];
  }[];
};

// This predicate also governs delivery, so the list and alerts use the same
// eligibility rules even when multiple API instances are running.
const eligibleUser = `u.id <> $1 AND NOT EXISTS (
  SELECT 1 FROM location_share_blocks b WHERE b.owner_id = u.id AND b.viewer_id = $1
)`;

const effectiveChoice =
  "COALESCE(choice.selected, c.created_at > rule.include_new_since, false)";

type Fix = LatLng & { accuracy: number | null };
export type ArrivalPoint = Fix & { recordedAt: string };

type Boundary = LatLng & { id: string; radius: number; revision: string };
type Membership = { inside: boolean; revision: string };
type Snapshot = {
  point: Fix;
  memberships: Record<string, Membership>;
};

export type CheckpointArrival = {
  checkpointId: string;
  recordedAt: string;
  revision: string;
};

const MAX_POINT_AGE_MS = 2 * 60_000;
const MAX_CLOCK_SKEW_MS = 30_000;

function freshPoint(point: ArrivalPoint, now: number): boolean {
  const age = now - Date.parse(point.recordedAt);
  return age >= -MAX_CLOCK_SKEW_MS && age <= MAX_POINT_AGE_MS;
}

/** An uncertain fix preserves the last confirmed state. Exits have a buffer
 * so fixes on either side of the line cannot generate repeated arrivals. */
function membership(
  point: Fix,
  boundary: Boundary,
  previous?: boolean,
): boolean | undefined {
  const distance = haversineMeters(point, boundary);
  const accuracy = point.accuracy ?? 0;
  if (accuracy > boundary.radius) return previous;
  if (distance + accuracy <= boundary.radius) return true;
  const buffer = Math.min(10, boundary.radius / 4);
  if (distance - accuracy > boundary.radius + buffer) return false;
  return previous;
}

async function transaction<T>(
  pool: Pool,
  work: (client: PoolClient) => Promise<T>,
): Promise<T> {
  const client = await pool.connect();
  try {
    await client.query("BEGIN");
    const result = await work(client);
    await client.query("COMMIT");
    return result;
  } catch (error) {
    await client.query("ROLLBACK");
    throw error;
  } finally {
    client.release();
  }
}

export class CheckpointArrivals {
  constructor(private readonly pool: Pool) {}

  async preferences(recipientId: string): Promise<Preferences> {
    const { rows } = await this.pool.query<Preferences>(
      `SELECT EXISTS (
         SELECT 1 FROM checkpoint_notification_settings
         WHERE recipient_id = $1 AND enabled_since IS NOT NULL
       ) AS enabled,
       (SELECT COALESCE(json_agg(catalog), '[]') FROM
         (SELECT id, name, emoji FROM checkpoints ORDER BY lower(name), id) catalog
       ) AS checkpoints,
       (SELECT COALESCE(json_agg(eligible), '[]') FROM (
         SELECT u.id, u.name, rule.include_new_since IS NOT NULL AS include_new_checkpoints,
           ARRAY(
             SELECT c.id FROM checkpoints c
             LEFT JOIN checkpoint_notification_choices choice
               ON choice.recipient_id = $1 AND choice.tracked_id = u.id
               AND choice.checkpoint_id = c.id
             WHERE ${effectiveChoice}
             ORDER BY lower(c.name), c.id
           ) AS checkpoint_ids
         FROM users u
         LEFT JOIN checkpoint_notification_users rule
           ON rule.recipient_id = $1 AND rule.tracked_id = u.id
         WHERE ${eligibleUser}
         ORDER BY lower(u.name), u.id
       ) eligible) AS users`,
      [recipientId],
    );
    return rows[0];
  }

  async change(
    recipientId: string,
    change: PreferenceChange,
  ): Promise<boolean> {
    return transaction(this.pool, async (db) => {
      await db.query(
        `INSERT INTO checkpoint_notification_settings (recipient_id) VALUES ($1)
         ON CONFLICT DO NOTHING`,
        [recipientId],
      );
      await db.query(
        `SELECT recipient_id FROM checkpoint_notification_settings
         WHERE recipient_id = $1 FOR UPDATE`,
        [recipientId],
      );
      if ("enabled" in change) {
        await db.query(
          `UPDATE checkpoint_notification_settings
           SET enabled_since = CASE WHEN $2
             THEN COALESCE(enabled_since, clock_timestamp()) ELSE NULL END
           WHERE recipient_id = $1`,
          [recipientId, change.enabled],
        );
        return true;
      }

      const userIds = "user_id" in change ? [change.user_id] : change.user_ids;
      const users = await db.query(
        `SELECT u.id FROM users u WHERE ${eligibleUser} AND u.id = ANY($2)
         ORDER BY u.id FOR KEY SHARE`,
        [recipientId, userIds],
      );
      if (users.rowCount !== userIds.length) return false;

      if ("checkpoint_ids" in change) {
        const checkpoints = await db.query(
          "SELECT id FROM checkpoints WHERE id = ANY($1::uuid[]) ORDER BY id FOR KEY SHARE",
          [change.checkpoint_ids],
        );
        if (checkpoints.rowCount !== change.checkpoint_ids.length) return false;
      }
      await db.query(
        `INSERT INTO checkpoint_notification_users (recipient_id, tracked_id)
         SELECT $1, id FROM unnest($2::text[]) AS id ON CONFLICT DO NOTHING`,
        [recipientId, userIds],
      );

      if ("user_id" in change) {
        // Establish one cutoff relative to concurrent checkpoint creations.
        await db.query("LOCK TABLE checkpoints IN SHARE MODE");
        if (!change.include_new_checkpoints) {
          // Save the current automatically selected checkpoints before clearing
          // the cutoff. Manual selections and exclusions take precedence.
          await db.query(
            `INSERT INTO checkpoint_notification_choices
               (recipient_id, tracked_id, checkpoint_id, selected, changed_at)
             SELECT $1, $2, c.id, true, c.created_at
             FROM checkpoints c JOIN checkpoint_notification_users rule
               ON rule.recipient_id = $1 AND rule.tracked_id = $2
               AND c.created_at > rule.include_new_since
             ORDER BY c.id FOR KEY SHARE OF c
             ON CONFLICT DO NOTHING`,
            [recipientId, change.user_id],
          );
        }
        await db.query(
          `UPDATE checkpoint_notification_users
           SET include_new_since = CASE WHEN $3
             THEN COALESCE(include_new_since, clock_timestamp()) ELSE NULL END
           WHERE recipient_id = $1 AND tracked_id = $2`,
          [recipientId, change.user_id, change.include_new_checkpoints],
        );
        return true;
      }

      await db.query(
        `INSERT INTO checkpoint_notification_choices AS existing
           (recipient_id, tracked_id, checkpoint_id, selected)
         SELECT $1, rule.tracked_id, c.id, $4
         FROM checkpoint_notification_users rule
         CROSS JOIN checkpoints c
         LEFT JOIN checkpoint_notification_choices choice
           ON choice.recipient_id = $1 AND choice.tracked_id = rule.tracked_id
           AND choice.checkpoint_id = c.id
         WHERE rule.recipient_id = $1 AND rule.tracked_id = ANY($2)
           AND c.id = ANY($3::uuid[]) AND ${effectiveChoice} <> $4
         ON CONFLICT (recipient_id, tracked_id, checkpoint_id) DO UPDATE
           SET selected = EXCLUDED.selected, changed_at = EXCLUDED.changed_at
           WHERE existing.selected <> EXCLUDED.selected`,
        [recipientId, userIds, change.checkpoint_ids, change.selected],
      );
      return true;
    });
  }

  /** Serializes observations across workers, and advances the watermark even
   * for an uncertain fix. Retried and reordered points cannot replay visits. */
  async observe(
    userId: string,
    points: readonly ArrivalPoint[],
    now = Date.now(),
  ): Promise<CheckpointArrival[]> {
    const fresh = points.filter((point) => freshPoint(point, now));
    if (fresh.length === 0) return [];

    return transaction(this.pool, async (db) => {
      await db.query(
        `INSERT INTO checkpoint_arrival_state (user_id) VALUES ($1)
         ON CONFLICT DO NOTHING`,
        [userId],
      );
      const { rows: states } = await db.query<{
        snapshot: Snapshot | null;
        recorded_at: Date | null;
      }>(
        `SELECT snapshot, recorded_at FROM checkpoint_arrival_state
         WHERE user_id = $1 FOR UPDATE`,
        [userId],
      );
      let snapshot = states[0].snapshot;
      let watermark = states[0].recorded_at?.toISOString();
      if (watermark && fresh[fresh.length - 1].recordedAt <= watermark)
        return [];
      if (!watermark) {
        const { rows } = await db.query<Fix>(
          `SELECT ST_Y(location::geometry) AS latitude,
             ST_X(location::geometry) AS longitude, accuracy
           FROM location_history WHERE user_id = $1 AND recorded_at < $2
           ORDER BY recorded_at DESC LIMIT 1`,
          [userId, fresh[0].recordedAt],
        );
        if (rows[0]) snapshot = { point: rows[0], memberships: {} };
      }
      const { rows: boundaries } = await db.query<Boundary>(
        `SELECT id, ST_Y(location::geometry) AS latitude,
           ST_X(location::geometry) AS longitude, radius_m AS radius,
           boundary_updated_at::text AS revision FROM checkpoints`,
      );
      const arrivals: CheckpointArrival[] = [];
      for (const point of fresh) {
        if (watermark && point.recordedAt <= watermark) continue;
        const memberships: Record<string, Membership> = {};
        for (const boundary of boundaries) {
          const saved = snapshot?.memberships[boundary.id];
          const previous =
            saved?.revision === boundary.revision
              ? saved.inside
              : snapshot && membership(snapshot.point, boundary);
          const inside = membership(point, boundary, previous ?? undefined);
          if (inside === undefined) continue;
          memberships[boundary.id] = { inside, revision: boundary.revision };
          if (inside && previous === false) {
            arrivals.push({
              checkpointId: boundary.id,
              recordedAt: point.recordedAt,
              revision: boundary.revision,
            });
          }
        }
        const { latitude, longitude, accuracy } = point;
        snapshot = { point: { latitude, longitude, accuracy }, memberships };
        watermark = point.recordedAt;
      }

      if (snapshot && watermark !== states[0].recorded_at?.toISOString()) {
        await db.query(
          `UPDATE checkpoint_arrival_state SET snapshot = $2, recorded_at = $3
           WHERE user_id = $1`,
          [userId, snapshot, watermark],
        );
      }
      return arrivals;
    });
  }

  async recipients(userId: string, arrival: CheckpointArrival) {
    const { rows } = await this.pool.query<{
      recipient_id: string;
      token: string;
      checkpoint_name: string;
      tracked_name: string;
    }>(
      `SELECT rule.recipient_id, f.token, c.name AS checkpoint_name, u.name AS tracked_name
       FROM checkpoint_notification_users rule
       JOIN checkpoint_notification_settings settings USING (recipient_id)
       JOIN users u ON u.id = rule.tracked_id
       JOIN checkpoints c ON c.id = $2 AND c.boundary_updated_at = $4::timestamptz
       LEFT JOIN checkpoint_notification_choices choice
         ON choice.recipient_id = rule.recipient_id AND choice.tracked_id = rule.tracked_id
         AND choice.checkpoint_id = c.id
       JOIN user_fcm_tokens f ON f.user_id = rule.recipient_id
       WHERE rule.tracked_id = $1 AND settings.enabled_since <= $3::timestamptz
         AND c.boundary_updated_at <= $3::timestamptz
         AND CASE WHEN choice.selected IS NOT NULL
           THEN choice.selected AND choice.changed_at <= $3::timestamptz
           ELSE c.created_at > rule.include_new_since END
         AND NOT EXISTS (
           SELECT 1 FROM location_share_blocks b
           WHERE b.owner_id = rule.tracked_id AND b.viewer_id = rule.recipient_id
         )
         AND EXISTS (
           SELECT 1 FROM devices d WHERE d.user_id = f.user_id AND d.revoked_at IS NULL
             AND d.session_sid = f.session_sid
         )
         AND NOT EXISTS (
           SELECT 1 FROM user_fcm_tokens newer
           WHERE (newer.token = f.token AND newer.user_id <> f.user_id
                  AND newer.updated_at >= f.updated_at)
              OR (newer.user_id = f.user_id AND newer.session_sid = f.session_sid
                  AND (newer.updated_at, newer.token) > (f.updated_at, f.token))
         )`,
      [userId, arrival.checkpointId, arrival.recordedAt, arrival.revision],
    );
    return rows;
  }
}
