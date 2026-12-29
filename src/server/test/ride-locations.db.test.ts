// Runs the SQL of services/ride-locations.ts on a real PostGIS. Skipped unless
// RIDE_TEST_DATABASE_URL points at a throwaway database (PGlite has no PostGIS):
//
//   docker run -d --rm --name ride-pg -e POSTGRES_PASSWORD=x -e POSTGRES_DB=ride \
//     -p 127.0.0.1:55432:5432 postgis/postgis:17-3.5-alpine
//   RIDE_TEST_DATABASE_URL=postgres://postgres:x@127.0.0.1:55432/ride npm test
//
// The test works in a schema of its own and drops it afterwards, but never point
// it at the production database.
import assert from "node:assert/strict";
import fs from "node:fs";
import path from "node:path";
import { after, before, describe, it } from "node:test";

import { Pool } from "pg";

import {
  latestPositions,
  loadCheckpoints,
  loadHomes,
} from "../src/services/ride-location-repository";

const url = process.env.RIDE_TEST_DATABASE_URL;
const SCHEMA = `ride_test_${process.pid}`;
const CABIN = "0f1d3a52-7b8e-4c11-8a6e-2d9c4b7e1a90";
const FLAT = "6a0c7f7e-3d8b-4a54-9d0e-55f6f1f0c2b1";

describe("ride location SQL on PostGIS", { skip: !url }, () => {
  let pool: Pool;

  before(async () => {
    pool = new Pool({
      connectionString: url,
      max: 1, // one connection, so search_path sticks
    });
    await pool.query(`CREATE SCHEMA ${SCHEMA}`);
    await pool.query(`SET search_path TO ${SCHEMA}, public`);
    await pool.query(
      fs.readFileSync(path.join(__dirname, "../src/db/schema.sql"), "utf8"),
    );
    await pool.query(
      `INSERT INTO users (id, name, last_seen_at, home_checkpoint_id) VALUES
         ('ann', 'Ann', now() - interval '3 minutes', NULL),
         ('bob', 'Bob', NULL, NULL),
         ('cy',  'Cy',  now(), NULL)`,
    );
    await pool.query(
      `INSERT INTO checkpoints (id, name, location, radius_m, created_by) VALUES
         ('${CABIN}', 'Lakeside Cabin',
          ST_SetSRID(ST_MakePoint(11.5, 43.9), 4326)::geography, 100, 'ann'),
         ('${FLAT}', 'Bob''s flat',
          ST_SetSRID(ST_MakePoint(11.3, 43.8), 4326)::geography, 50, 'bob')`,
    );
    await pool.query(
      `UPDATE users SET home_checkpoint_id = '${FLAT}' WHERE id = 'bob'`,
    );
    await pool.query(
      `INSERT INTO location_history (user_id, recorded_at, location) VALUES
         ('ann', now() - interval '2 hours',
          ST_SetSRID(ST_MakePoint(10.0, 43.0), 4326)::geography),
         ('ann', now() - interval '10 minutes',
          ST_SetSRID(ST_MakePoint(11.25, 43.77), 4326)::geography)`,
    );
  });

  after(async () => {
    if (!pool) return;
    await pool.query(`DROP SCHEMA IF EXISTS ${SCHEMA} CASCADE`);
    await pool.end();
  });

  it("reads the newest stored position as longitude/latitude", async () => {
    const users = await latestPositions(
      pool,
      ["ann", "bob", "nobody"],
      new Map(),
    );
    assert.deepEqual([...users.keys()].sort(), ["ann", "bob"]);
    const ann = users.get("ann")!;
    assert.equal(ann.name, "Ann");
    assert.ok(ann.fix);
    assert.ok(Math.abs(ann.fix.latitude - 43.77) < 1e-9);
    assert.ok(Math.abs(ann.fix.longitude - 11.25) < 1e-9);
    assert.ok(Date.now() - Date.parse(ann.fix.recordedAt) < 11 * 60_000);
    assert.ok(ann.fix.lastSeenAt);
    assert.equal(users.get("bob")!.fix, null);
  });

  it("prefers a newer position held in memory", async () => {
    const recordedAt = new Date().toISOString();
    const users = await latestPositions(
      pool,
      ["ann"],
      new Map([["ann", { latitude: 1, longitude: 2, recordedAt }]]),
    );
    assert.equal(users.get("ann")!.fix?.latitude, 1);
    assert.equal(users.get("ann")!.fix?.recordedAt, recordedAt);
  });

  it("ignores an older position held in memory", async () => {
    const users = await latestPositions(
      pool,
      ["ann"],
      new Map([
        [
          "ann",
          {
            latitude: 1,
            longitude: 2,
            recordedAt: new Date(Date.now() - 3 * 3_600_000).toISOString(),
          },
        ],
      ]),
    );
    assert.ok(Math.abs(users.get("ann")!.fix!.latitude - 43.77) < 1e-9);
  });

  it("finds the home checkpoint of those who picked one", async () => {
    const homes = await loadHomes(pool, ["ann", "bob", "cy"]);
    assert.deepEqual([...homes.keys()], ["bob"]);
    const bob = homes.get("bob")!;
    assert.equal(bob.checkpointId, FLAT);
    assert.equal(bob.name, "Bob's flat");
    assert.ok(Math.abs(bob.latitude - 43.8) < 1e-9);
    assert.ok(Math.abs(bob.longitude - 11.3) < 1e-9);
  });

  it("forgets a home whose checkpoint was deleted", async () => {
    await pool.query(`DELETE FROM checkpoints WHERE id = '${FLAT}'`);
    assert.equal((await loadHomes(pool, ["bob"])).size, 0);
  });

  it("loads checkpoints by id and skips unknown or malformed ones", async () => {
    const found = await loadCheckpoints(pool, [
      CABIN,
      "not-a-uuid",
      "00000000-0000-4000-8000-000000000000",
    ]);
    assert.deepEqual([...found.keys()], [CABIN]);
    assert.equal(found.get(CABIN)!.name, "Lakeside Cabin");
    assert.ok(Math.abs(found.get(CABIN)!.latitude - 43.9) < 1e-9);
    assert.equal((await loadCheckpoints(pool, [])).size, 0);
  });
});
