import type { Pool } from "pg";

/**
 * Each user can pick one of the shared checkpoints as their home. Checkpoints
 * are already visible to everyone, so the pick needs no consent of its own and
 * is not hidden by `location_share_blocks`: that applies to live position only.
 * Deleting the checkpoint clears the pick.
 *
 * Idempotent, and it needs `checkpoints` to exist first. Run at startup by
 * `ensureBackendSchema()` and mirrored in `db/schema.sql`.
 */
export const HOME_CHECKPOINT_SCHEMA = `ALTER TABLE users ADD COLUMN IF NOT EXISTS home_checkpoint_id uuid
     REFERENCES checkpoints(id) ON DELETE SET NULL`;

const UUID = /^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$/i;

export type HomeCheckpointInput =
  { ok: true; checkpointId: string | null } | { ok: false; error: string };

/**
 * `{ "checkpoint_id": "<uuid>" }` sets the home, `{ "checkpoint_id": null }`
 * clears it. The key is required so an empty body is not mistaken for a clear.
 */
export function parseHomeCheckpointInput(body: unknown): HomeCheckpointInput {
  if (body == null || typeof body !== "object" || Array.isArray(body)) {
    return { ok: false, error: "Invalid body" };
  }
  const raw = body as Record<string, unknown>;
  if (!("checkpoint_id" in raw)) {
    return { ok: false, error: "checkpoint_id is required (or null to clear)" };
  }
  const id = raw.checkpoint_id;
  if (id === null) {
    return { ok: true, checkpointId: null };
  }
  if (typeof id !== "string" || !UUID.test(id)) {
    return { ok: false, error: "checkpoint_id must be a uuid or null" };
  }
  // Postgres folds case in a uuid; keep one spelling so clients can compare.
  return { ok: true, checkpointId: id.toLowerCase() };
}

/**
 * Stores the pick on the caller's own row. The foreign key decides whether the
 * checkpoint exists, so a checkpoint deleted a moment earlier can't slip past a
 * separate existence check. Returns false when it does not exist, or when there
 * is no such user row.
 */
export async function setHomeCheckpoint(
  pool: Pick<Pool, "query">,
  userId: string,
  checkpointId: string | null,
): Promise<boolean> {
  try {
    const result = await pool.query(
      "UPDATE users SET home_checkpoint_id = $2 WHERE id = $1",
      [userId, checkpointId],
    );
    return (result.rowCount ?? 0) > 0;
  } catch (error) {
    // 23503: foreign_key_violation, i.e. no checkpoint with that id.
    if ((error as { code?: unknown }).code === "23503") {
      return false;
    }
    throw error;
  }
}
