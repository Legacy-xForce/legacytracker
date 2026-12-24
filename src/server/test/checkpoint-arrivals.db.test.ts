import assert from "node:assert/strict";
import { readFileSync } from "node:fs";
import { join } from "node:path";
import { after, before, describe, it } from "node:test";
import { Pool } from "pg";
import {
  CHECKPOINT_ARRIVAL_SCHEMA,
  CheckpointArrivals,
  parseCheckpointNotificationChange,
  type ArrivalPoint,
} from "../src/services/checkpoint-arrivals";

const url = process.env.RIDE_TEST_DATABASE_URL;
const schema = `checkpoint_arrivals_test_${process.pid}`;
const office = "0f1d3a52-7b8e-4c11-8a6e-2d9c4b7e1a90";
const park = "6a0c7f7e-3d8b-4a54-9d0e-55f6f1f0c2b1";
const station = "0c12e58b-a27d-43e8-92a1-6eff8a874824";

it("requires one well-formed settings change", () => {
  assert.equal(
    parseCheckpointNotificationChange({ enabled: true, extra: true }),
    null,
  );
  assert.equal(
    parseCheckpointNotificationChange({
      user_ids: ["alex"],
      checkpoint_ids: ["bad"],
      selected: true,
    }),
    null,
  );
  assert.deepEqual(
    parseCheckpointNotificationChange({
      user_ids: ["alex", "alex"],
      checkpoint_ids: [office.toUpperCase(), office],
      selected: true,
    }),
    { user_ids: ["alex"], checkpoint_ids: [office], selected: true },
  );
});

// Uses the same isolated PostGIS test database as the ride location tests.
describe("checkpoint arrivals on PostGIS", { skip: !url }, () => {
  let pool: Pool;
  let arrivals: CheckpointArrivals;

  async function addCheckpoint(id: string, name: string, latitude: number) {
    await pool.query(
      `INSERT INTO checkpoints (id, name, created_by, location, radius_m)
       VALUES ($1, $2, 'viewer', ST_SetSRID(ST_MakePoint(7, $3), 4326)::geography, 50)`,
      [id, name, latitude],
    );
  }

  before(async () => {
    pool = new Pool({
      connectionString: url,
      options: `-c search_path=${schema},public`,
    });
    await pool.query(`CREATE SCHEMA ${schema}`);
    await pool.query(
      readFileSync(join(__dirname, "../src/db/schema.sql"), "utf8"),
    );
    for (const statement of CHECKPOINT_ARRIVAL_SCHEMA)
      await pool.query(statement);
    arrivals = new CheckpointArrivals(pool);
    await pool.query(
      "INSERT INTO users (id, name) VALUES ('viewer', 'Viewer'), ('alex', 'Alex'), ('sam', 'Sam')",
    );
    await addCheckpoint(office, "Office", 45);
  });

  after(async () => {
    if (!pool) return;
    await pool.query(`DROP SCHEMA IF EXISTS ${schema} CASCADE`);
    await pool.end();
  });

  it("keeps per-user future checkpoints and explicit exclusions across changes", async () => {
    const read = () => arrivals.preferences("viewer");
    const initial = await read();
    assert.equal(initial.enabled, false);
    assert.deepEqual(
      initial.users.map((user) => user.checkpoint_ids),
      [[], []],
    );

    await arrivals.change("viewer", {
      user_id: "alex",
      include_new_checkpoints: true,
    });
    await addCheckpoint(park, "Park", 45.01);
    assert.deepEqual(
      (await read()).users.map((user) => user.checkpoint_ids),
      [[park], []],
    );

    assert.equal(
      await arrivals.change("viewer", {
        user_ids: ["alex", "sam"],
        checkpoint_ids: [office],
        selected: true,
      }),
      true,
    );
    await arrivals.change("viewer", {
      user_ids: ["alex"],
      checkpoint_ids: [park],
      selected: false,
    });
    await arrivals.change("viewer", {
      user_id: "alex",
      include_new_checkpoints: false,
    });
    await addCheckpoint(station, "Station", 45.02);
    assert.deepEqual(
      (await read()).users.map((user) => user.checkpoint_ids),
      [[office], [office]],
    );

    await arrivals.change("viewer", { enabled: true });
    await arrivals.change("viewer", { enabled: false });
    assert.equal((await read()).enabled, false);
    assert.deepEqual(
      (await read()).users.map((user) => user.checkpoint_ids),
      [[office], [office]],
    );
    assert.equal(
      await arrivals.change("viewer", {
        user_ids: ["viewer"],
        checkpoint_ids: [office],
        selected: true,
      }),
      false,
    );
  });

  it("preserves automatic selections when disabling the future toggle", async () => {
    await arrivals.change("viewer", {
      user_id: "sam",
      include_new_checkpoints: true,
    });
    const library = "bcbffb40-376b-4dfb-842b-b5f268563576";
    await addCheckpoint(library, "Library", 45.03);
    await arrivals.change("viewer", {
      user_id: "sam",
      include_new_checkpoints: false,
    });
    const user = (await arrivals.preferences("viewer")).users.find(
      (entry) => entry.id === "sam",
    );
    assert.deepEqual(user?.checkpoint_ids, [library, office]);
    await pool.query("DELETE FROM checkpoints WHERE id = $1", [library]);
    assert.deepEqual(
      (await arrivals.preferences("viewer")).users[1].checkpoint_ids,
      [office],
    );
  });

  it("notifies only on confirmed transitions and rechecks subscription, privacy and session", async () => {
    await arrivals.change("viewer", { enabled: true });
    await pool.query(
      `INSERT INTO devices (id, user_id, token_hash, session_sid)
       VALUES (gen_random_uuid()::text, 'viewer', 'unused-test-device', 'active-session');
       INSERT INTO user_fcm_tokens (user_id, token, session_sid)
       VALUES ('viewer', 'test-push-token', 'active-session')`,
    );
    const startedAt = Date.now() + 1000;
    const point = (ms: number, meters: number, accuracy = 4): ArrivalPoint => ({
      latitude: 45 + meters / 111_195,
      longitude: 7,
      accuracy,
      recordedAt: new Date(startedAt + ms).toISOString(),
    });
    const observe = (fix: ArrivalPoint) =>
      arrivals.observe("alex", [fix], startedAt + 500);
    assert.deepEqual(await observe(point(0, 0)), [], "initial occupancy");
    assert.deepEqual(
      await observe(point(10, 52)),
      [],
      "GPS jitter at the boundary",
    );
    assert.deepEqual(await observe(point(20, 200, 150)), [], "low accuracy");
    assert.deepEqual(await observe(point(30, 0)), [], "still inside");
    assert.deepEqual(await observe(point(40, 100)), [], "confirmed exit");
    const entry = point(50, 0);
    const concurrent = await Promise.all([observe(entry), observe(entry)]);
    const events = concurrent.flat();
    assert.equal(events.length, 1, "concurrent retry");
    assert.equal(events[0].checkpointId, office);
    assert.deepEqual(await observe(point(45, 100)), [], "out-of-order fix");
    assert.deepEqual(await observe(point(-500_000, 100)), [], "stale backlog");
    const restarted = new CheckpointArrivals(pool);
    assert.deepEqual(
      await restarted.observe("alex", [point(60, 0)], startedAt + 500),
      [],
    );
    assert.deepEqual(
      (await arrivals.recipients("alex", events[0])).map((r) => r.token),
      ["test-push-token"],
    );

    await pool.query(
      "INSERT INTO location_share_blocks (owner_id, viewer_id) VALUES ('alex', 'viewer')",
    );
    assert.deepEqual(await arrivals.recipients("alex", events[0]), []);
    assert.deepEqual(
      (await arrivals.preferences("viewer")).users.map((u) => u.id),
      ["sam"],
    );
    await pool.query(
      "DELETE FROM location_share_blocks WHERE owner_id = 'alex'",
    );

    const next = await arrivals.observe(
      "alex",
      [point(70, 100), point(80, 0)],
      startedAt + 500,
    );
    assert.equal(next.length, 1, "exit and re-entry in one upload");
    await pool.query(
      "UPDATE devices SET revoked_at = clock_timestamp() WHERE user_id = 'viewer'",
    );
    assert.deepEqual(await arrivals.recipients("alex", next[0]), []);

    // A changed boundary surrounding a user already there starts occupied.
    await pool.query(
      `UPDATE checkpoints SET location = ST_SetSRID(ST_MakePoint(7, 45), 4326)::geography,
       boundary_updated_at = clock_timestamp() WHERE id = $1`,
      [park],
    );
    assert.deepEqual(await observe(point(90, 0)), []);
  });
});
