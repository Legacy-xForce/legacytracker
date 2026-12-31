import assert from "node:assert/strict";
import { test } from "node:test";
import { PGlite } from "@electric-sql/pglite";
import type { Pool } from "pg";
import { parseRideRequest } from "../src/services/ride-request";
import {
  parseSavedRide,
  SAVED_RIDE_SCHEMA,
  SavedRides,
} from "../src/services/saved-rides";

test("named drafts persist across requests and only their owner can read or update them", async () => {
  const db = new PGlite();
  try {
    await db.exec("CREATE TABLE users (id text PRIMARY KEY)");
    for (const statement of SAVED_RIDE_SCHEMA) await db.exec(statement);
    await db.exec("INSERT INTO users (id) VALUES ('owner'), ('other')");
    // Match pg's JSONB argument serialization while exercising the actual SQL.
    const connection = {
      query: (sql: string, values: unknown[]) =>
        db.query(
          sql,
          values.map((value) =>
            value && typeof value === "object" ? JSON.stringify(value) : value,
          ),
        ),
    } as unknown as Pick<Pool, "query">;

    const draft = parseSavedRide({
      name: "  Weekend away  ",
      setup: {
        trip: { direction: "from_place", place: null },
        mode: "balanced_detours",
        avoid_highways: true,
        participants: [],
        refresh_stale: true,
        routes: [{ stops: [42] }],
      },
    });
    assert.equal(draft.error, undefined);
    const created = await new SavedRides(connection).create("owner", draft);
    const rides = new SavedRides(connection);
    assert.deepEqual(await rides.list("owner"), [
      { id: created.id, name: "Weekend away" },
    ]);
    assert.deepEqual(await rides.list("other"), []);
    assert.equal(await rides.get("other", created.id), null);
    assert.equal(
      await rides.update("other", created.id, { ...draft, name: "Other" }),
      null,
    );
    const read = await rides.get("owner", created.id);
    assert.deepEqual(read?.setup, {
      trip: { direction: "from_place", place: null },
      mode: "balanced_detours",
      avoid_highways: true,
      participants: [],
    });
    assert.equal(parseRideRequest(read?.setup, new Date()).ok, false);

    const updated = await rides.update("owner", created.id, {
      ...draft,
      name: "Sunday drive",
    });
    assert.deepEqual(updated, { id: created.id, name: "Sunday drive" });
    assert.deepEqual(await rides.list("owner"), [updated]);
  } finally {
    await db.close();
  }
});
