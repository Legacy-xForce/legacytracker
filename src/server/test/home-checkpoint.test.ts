import assert from "node:assert/strict";
import { after, beforeEach, describe, it } from "node:test";

import { PGlite } from "@electric-sql/pglite";
import type { Pool } from "pg";

import {
  HOME_CHECKPOINT_SCHEMA,
  parseHomeCheckpointInput,
  setHomeCheckpoint,
} from "../src/services/home-checkpoint";

const OFFICE = "6a0c7f7e-3d8b-4a54-9d0e-55f6f1f0c2b1";
const CABIN = "0f1d3a52-7b8e-4c11-8a6e-2d9c4b7e1a90";

describe("parseHomeCheckpointInput", () => {
  it("accepts a uuid and normalises its case", () => {
    assert.deepEqual(parseHomeCheckpointInput({ checkpoint_id: OFFICE }), {
      ok: true,
      checkpointId: OFFICE,
    });
    assert.deepEqual(
      parseHomeCheckpointInput({ checkpoint_id: OFFICE.toUpperCase() }),
      { ok: true, checkpointId: OFFICE },
    );
  });

  it("accepts null to clear the home", () => {
    assert.deepEqual(parseHomeCheckpointInput({ checkpoint_id: null }), {
      ok: true,
      checkpointId: null,
    });
  });

  it("refuses a body that does not name the key, so {} never clears", () => {
    for (const body of [{}, null, undefined, "x", 3, [], [OFFICE]]) {
      assert.equal(parseHomeCheckpointInput(body).ok, false, String(body));
    }
  });

  it("refuses anything that is not a uuid", () => {
    for (const id of ["", "home", "123", OFFICE + "0", 5, true, {}, []]) {
      assert.equal(
        parseHomeCheckpointInput({ checkpoint_id: id }).ok,
        false,
        String(id),
      );
    }
  });
});

// One in-process Postgres for the file; the tables are rebuilt per test.
const db = new PGlite();
after(() => db.close());

const pool = {
  query: async (text: string, values?: unknown[]) => {
    const result = await db.query(text, values as never[]);
    return { rows: result.rows, rowCount: result.affectedRows ?? 0 };
  },
} as unknown as Pool;

async function homeOf(userId: string): Promise<string | null> {
  const { rows } = await db.query<{ home_checkpoint_id: string | null }>(
    "SELECT home_checkpoint_id FROM users WHERE id = $1",
    [userId],
  );
  return rows[0].home_checkpoint_id;
}

describe("setHomeCheckpoint", () => {
  beforeEach(async () => {
    await db.exec("DROP TABLE IF EXISTS users, checkpoints CASCADE");
    await db.exec("CREATE TABLE users (id text PRIMARY KEY, name text)");
    await db.exec("CREATE TABLE checkpoints (id uuid PRIMARY KEY)");
    // Twice: startup runs it on every boot.
    await db.exec(HOME_CHECKPOINT_SCHEMA);
    await db.exec(HOME_CHECKPOINT_SCHEMA);
    await db.exec(
      `INSERT INTO users VALUES ('alice', 'Alice'), ('bob', 'Bob')`,
    );
    await db.exec(`INSERT INTO checkpoints VALUES ('${OFFICE}'), ('${CABIN}')`);
  });

  it("starts unset", async () => {
    assert.equal(await homeOf("alice"), null);
  });

  it("sets, changes and clears the caller's own home", async () => {
    assert.equal(await setHomeCheckpoint(pool, "alice", OFFICE), true);
    assert.equal(await homeOf("alice"), OFFICE);
    assert.equal(await setHomeCheckpoint(pool, "alice", CABIN), true);
    assert.equal(await homeOf("alice"), CABIN);
    assert.equal(await setHomeCheckpoint(pool, "alice", null), true);
    assert.equal(await homeOf("alice"), null);
  });

  it("changes nobody else's home", async () => {
    await setHomeCheckpoint(pool, "alice", OFFICE);
    await setHomeCheckpoint(pool, "bob", CABIN);
    assert.equal(await homeOf("alice"), OFFICE);
    assert.equal(await homeOf("bob"), CABIN);
  });

  it("lets several people share one checkpoint as home", async () => {
    await setHomeCheckpoint(pool, "alice", OFFICE);
    await setHomeCheckpoint(pool, "bob", OFFICE);
    assert.equal(await homeOf("alice"), OFFICE);
    assert.equal(await homeOf("bob"), OFFICE);
  });

  it("refuses an unknown checkpoint and keeps the previous pick", async () => {
    await setHomeCheckpoint(pool, "alice", OFFICE);
    const unknown = "11111111-1111-4111-8111-111111111111";
    assert.equal(await setHomeCheckpoint(pool, "alice", unknown), false);
    assert.equal(await homeOf("alice"), OFFICE);
  });

  it("reports an unknown user instead of pretending it worked", async () => {
    assert.equal(await setHomeCheckpoint(pool, "nobody", OFFICE), false);
  });

  it("clears the pick when its checkpoint is deleted", async () => {
    await setHomeCheckpoint(pool, "alice", OFFICE);
    await setHomeCheckpoint(pool, "bob", CABIN);
    await db.exec(`DELETE FROM checkpoints WHERE id = '${OFFICE}'`);
    assert.equal(await homeOf("alice"), null);
    assert.equal(await homeOf("bob"), CABIN);
  });
});
