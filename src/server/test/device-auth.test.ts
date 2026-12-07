import assert from "node:assert/strict";
import { after, test } from "node:test";

import { PGlite } from "@electric-sql/pglite";
import type { Pool } from "pg";

import {
  DEVICE_SCHEMA,
  DeviceAuth,
  DeviceReplacedError,
  type DeviceAuthOptions,
} from "../src/services/device-auth";

// One in-process Postgres for the file (booting one takes about a second);
// each test starts from empty tables.
const db = new PGlite();
after(() => db.close());

async function harness(options: DeviceAuthOptions = {}) {
  await db.exec(
    "DROP TABLE IF EXISTS device_token_history, devices, users CASCADE",
  );
  await db.exec("CREATE TABLE users (id text PRIMARY KEY, name text NOT NULL)");
  // Twice: startup runs it on every boot.
  for (const statement of [...DEVICE_SCHEMA, ...DEVICE_SCHEMA]) {
    await db.exec(statement);
  }
  await db.query("INSERT INTO users (id, name) VALUES ('alice', 'Alice')");

  // DeviceAuth only uses `query(text, values)` and `rows` / `rowCount`.
  const pool = {
    query: async (text: string, values?: unknown[]) => {
      const result = await db.query(text, values as never[]);
      return { rows: result.rows, rowCount: result.affectedRows ?? 0 };
    },
  } as unknown as Pool;

  const reused: { deviceId: string; userId: string }[] = [];
  const auth = new DeviceAuth(pool, {
    ...options,
    onReuse: (device) => reused.push(device),
  });
  const { deviceId, token } = await auth.register("alice", "android", null);
  return { auth, deviceId, token, reused };
}

const alice = (deviceId: string) => ({
  deviceId,
  userId: "alice",
  userName: "Alice",
});

test("a registered token verifies; an unknown one doesn't", async () => {
  const { auth, deviceId, token } = await harness();
  assert.deepEqual(await auth.verify(token), alice(deviceId));
  assert.equal(await auth.verify("not-a-token"), null);
});

test("a token younger than a day is not rotated", async () => {
  const { auth, token } = await harness();
  // No verify() first: that would serve the rotation check from the cache and
  // skip the token_issued_at guard we mean to exercise.
  assert.equal(await auth.rotateIfDue(token), null);
});

test("a due token is replaced, and the old one works until the new one is used", async () => {
  const { auth, deviceId, token, reused } = await harness({
    rotateAfterMs: 0,
  });
  await auth.verify(token);
  const next = await auth.rotateIfDue(token);
  assert.ok(next);
  assert.notEqual(next, token);

  // The response carrying `next` may not have arrived yet.
  assert.deepEqual(await auth.verify(token), alice(deviceId));
  assert.deepEqual(await auth.verify(next), alice(deviceId));
  assert.deepEqual(await auth.verify(next), alice(deviceId));
  assert.deepEqual(reused, []);
});

test("a copied old token is consumed without issuing a new one", async () => {
  const { auth, deviceId, token, reused } = await harness({
    rotateAfterMs: 0,
  });
  // Cached before the rotation: the cache must not keep accepting it.
  await auth.verify(token);
  const next = await auth.rotateIfDue(token);
  assert.ok(next);
  await auth.verify(next);

  // The copy comes back. The upload is accepted and logged, but no credential
  // is handed out — the server cannot tell the phone from the copy-holder.
  assert.deepEqual(await auth.verify(token, true), alice(deviceId));
  assert.deepEqual(reused, [{ deviceId, userId: "alice" }]);
  assert.equal(await auth.rotateIfDue(token), null);

  // The copy is dead; the phone keeps its current token with no re-registration.
  assert.equal(await auth.verify(token, true), null);
  assert.deepEqual(await auth.verify(next), alice(deviceId));
});

test("a retired token is only accepted by the upload path", async () => {
  const { auth, deviceId, token } = await harness({ rotateAfterMs: 0 });
  await auth.verify(token);
  const next = await auth.rotateIfDue(token);
  assert.ok(next);
  await auth.verify(next); // first use of the replacement retires `token`

  // Credential-mutating routes use strict verification: a copied retired
  // token must not be able to revoke the device.
  assert.equal(await auth.verify(token), null);
  // The upload route opts in, accepts the upload and consumes the copy.
  assert.deepEqual(await auth.verify(token, true), alice(deviceId));
});

test("a lost replacement is re-issued, and the lost one is retired", async () => {
  const { auth, deviceId, token, reused } = await harness({
    rotateAfterMs: 0,
  });
  await auth.verify(token);
  const lost = await auth.rotateIfDue(token);
  assert.ok(lost);

  // The phone never saw `lost` and retries with its old token.
  assert.deepEqual(await auth.verify(token), alice(deviceId));
  const reissued = await auth.rotateIfDue(token);
  assert.ok(reissued);
  assert.notEqual(reissued, lost);
  assert.deepEqual(await auth.verify(reissued), alice(deviceId));
  assert.deepEqual(reused, []);

  // Someone presenting the token the phone never received holds a copy. It
  // is reported and consumed, while the phone's token keeps working.
  assert.deepEqual(await auth.verify(lost, true), alice(deviceId));
  assert.deepEqual(reused, [{ deviceId, userId: "alice" }]);
  assert.equal(await auth.rotateIfDue(lost), null);
  assert.equal(await auth.verify(lost), null);
  assert.deepEqual(await auth.verify(reissued), alice(deviceId));
});

test("revoking rejects both the current and the previous token", async () => {
  const { auth, deviceId, token } = await harness({ rotateAfterMs: 0 });
  await auth.verify(token);
  const next = await auth.rotateIfDue(token);
  assert.ok(next);

  assert.equal(await auth.revoke(deviceId, "alice"), true);
  assert.equal(await auth.verify(token), null);
  assert.equal(await auth.verify(next), null);
});

test("only one of two concurrent rotations of a token wins", async () => {
  const { auth, token } = await harness({ rotateAfterMs: 0 });
  await auth.verify(token);
  const results = await Promise.all([
    auth.rotateIfDue(token),
    auth.rotateIfDue(token),
  ]);
  assert.equal(results.filter((value) => value !== null).length, 1);
});

test("a reused token never affects another user's device", async () => {
  const { auth, deviceId, token, reused } = await harness({ rotateAfterMs: 0 });
  await db.query("INSERT INTO users (id, name) VALUES ('bob', 'Bob')");
  const bob = await auth.register("bob", "ios", null);

  await auth.verify(token);
  const next = await auth.rotateIfDue(token);
  assert.ok(next);
  await auth.verify(next);
  assert.deepEqual(await auth.verify(token, true), alice(deviceId));
  await auth.rotateIfDue(token);

  assert.deepEqual(await auth.verify(bob.token), {
    deviceId: bob.deviceId,
    userId: "bob",
    userName: "Bob",
  });
  assert.notEqual(bob.deviceId, deviceId);
  assert.deepEqual(reused, [{ deviceId, userId: "alice" }]);
});

test("registering a phone signs the account's other phones out", async () => {
  const { auth, deviceId, token } = await harness();
  // Cached before: revoking must drop the cached identity too.
  await auth.verify(token);

  const second = await auth.register("alice", "ios", null);
  assert.notEqual(second.deviceId, deviceId);
  assert.deepEqual(
    second.replaced.map((device) => device.deviceId),
    [deviceId],
  );
  assert.equal(await auth.verify(token), null);
  assert.deepEqual(await auth.verify(second.token), alice(second.deviceId));
});

test("a replaced phone cannot take the account back by re-registering", async () => {
  const { auth, deviceId } = await harness();
  const second = await auth.register("alice", "ios", null);

  // The old app notices its upload was refused and tries to re-register.
  await assert.rejects(
    auth.register("alice", "android", deviceId),
    DeviceReplacedError,
  );
  // The phone that signed in keeps the credential.
  assert.deepEqual(await auth.verify(second.token), alice(second.deviceId));
});

test("a phone signed out for inactivity may register again", async () => {
  const { auth, deviceId } = await harness();
  await db.query(
    "UPDATE devices SET last_seen_at = now() - interval '31 days'",
  );
  await auth.revokeInactive(30);

  // Signing in again takes the credential back; it is not a replacement.
  const again = await auth.register("alice", "android", deviceId);
  assert.notEqual(again.deviceId, deviceId);
  assert.deepEqual(await auth.verify(again.token), alice(again.deviceId));
});

test("a phone that went quiet for the whole window is signed out", async () => {
  const { auth, token } = await harness();
  await auth.verify(token);
  await db.query(
    "UPDATE devices SET last_seen_at = now() - interval '31 days'",
  );

  assert.equal((await auth.revokeInactive(30)).length, 1);
  assert.equal(await auth.verify(token), null);
});

test("inactivity counts from registration for a phone that never uploaded", async () => {
  const { auth, token } = await harness();
  await db.query("UPDATE devices SET created_at = now() - interval '31 days'");

  assert.equal((await auth.revokeInactive(30)).length, 1);
  assert.equal(await auth.verify(token), null);
});

test("a phone still reporting is not swept", async () => {
  const { auth, deviceId, token } = await harness();
  await auth.verify(token);
  await db.query(
    "UPDATE devices SET last_seen_at = now() - interval '29 days'",
  );

  assert.equal((await auth.revokeInactive(30)).length, 0);
  assert.deepEqual(await auth.verify(token), alice(deviceId));
});

test("revoked devices are deleted after the retention window", async () => {
  const { auth, deviceId } = await harness();
  await db.query(
    "INSERT INTO device_token_history (token_hash, device_id) VALUES ('retired', $1)",
    [deviceId],
  );
  await auth.revoke(deviceId, "alice");
  await db.query(
    "UPDATE devices SET revoked_at = now() - interval '31 days' WHERE id = $1",
    [deviceId],
  );

  assert.equal(await auth.pruneRevoked(30), 1);
  const devices = await db.query("SELECT id FROM devices");
  const history = await db.query("SELECT token_hash FROM device_token_history");
  assert.deepEqual(devices.rows, []);
  assert.deepEqual(history.rows, []);
});

test("a device revoked inside the retention window is still recognised", async () => {
  const { auth, deviceId, token } = await harness();
  await auth.revoke(deviceId, "alice");
  await db.query(
    "UPDATE devices SET revoked_at = now() - interval '29 days' WHERE id = $1",
    [deviceId],
  );

  assert.equal(await auth.pruneRevoked(30), 0);
  const devices = await db.query("SELECT id FROM devices");
  assert.deepEqual(devices.rows, [{ id: deviceId }]);
});

test("a back-channel logout signs out the phone registered with that session", async () => {
  const { auth, deviceId, token } = await harness();
  await db.query("UPDATE devices SET session_sid = 'sid-1'");

  assert.deepEqual(await auth.revokeSession("other-sid"), []);
  assert.deepEqual(await auth.verify(token), alice(deviceId));

  assert.deepEqual(await auth.revokeSession("sid-1"), [
    { deviceId, sessionSid: "sid-1" },
  ]);
  assert.equal(await auth.verify(token), null);
});

test("status tells a live phone from a replaced one", async () => {
  const { auth, deviceId } = await harness();
  await db.query("INSERT INTO users (id, name) VALUES ('bob', 'Bob')");

  assert.deepEqual(await auth.status(deviceId, "alice"), {
    active: true,
    replaced: false,
  });

  const second = await auth.register("alice", "ios", null);
  assert.deepEqual(await auth.status(deviceId, "alice"), {
    active: false,
    replaced: true,
  });
  assert.deepEqual(await auth.status(second.deviceId, "alice"), {
    active: true,
    replaced: false,
  });
  assert.deepEqual(await auth.status("unknown", "alice"), {
    active: false,
    replaced: false,
  });
  assert.deepEqual(await auth.status(deviceId, "bob"), {
    active: false,
    replaced: false,
  });
});
