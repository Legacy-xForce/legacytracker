import assert from "node:assert/strict";
import { test } from "node:test";

import { LocationRefreshCoordinator } from "../src/services/location-refresh";

const BEFORE = "2026-01-01T00:00:00.000Z";
const FRESH = "2026-01-01T00:00:05.000Z";

function harness(send?: (userId: string) => Promise<void>) {
  const sent: string[] = [];
  const errors: unknown[] = [];
  const coordinator = new LocationRefreshCoordinator({
    timeoutMs: 25_000,
    send:
      send ??
      (async (userId) => {
        sent.push(userId);
      }),
    onError: (error) => errors.push(error),
  });
  return { coordinator, sent, errors };
}

test("an upload carrying a newer fix completes the request", async (t) => {
  t.mock.timers.enable({ apis: ["setTimeout"] });
  const { coordinator, sent } = harness();
  const outcome = coordinator.request("alice", BEFORE);
  assert.deepEqual(sent, ["alice"]);
  coordinator.noteUpload("alice", FRESH);
  assert.equal(await outcome, "updated");
});

test("a parked heartbeat or an old backlog does not complete the wait", async (t) => {
  t.mock.timers.enable({ apis: ["setTimeout"] });
  const { coordinator } = harness();
  const outcome = coordinator.request("alice", BEFORE);
  // Heartbeats re-send the parking spot with its original timestamp.
  coordinator.noteUpload("alice", BEFORE);
  // A backlog flushed on waking can still be older than what we held.
  coordinator.noteUpload("alice", "2025-12-31T23:55:00.000Z");
  t.mock.timers.tick(24_999);
  t.mock.timers.tick(1);
  assert.equal(await outcome, "timeout");
});

test("with no known position yet, any upload is an answer", async (t) => {
  t.mock.timers.enable({ apis: ["setTimeout"] });
  const { coordinator } = harness();
  const outcome = coordinator.request("alice", null);
  coordinator.noteUpload("alice", BEFORE);
  assert.equal(await outcome, "updated");
});

test("uploads from other users are ignored until the timeout", async (t) => {
  t.mock.timers.enable({ apis: ["setTimeout"] });
  const { coordinator } = harness();
  const outcome = coordinator.request("alice", BEFORE);
  coordinator.noteUpload("bob", FRESH);
  t.mock.timers.tick(24_999);
  coordinator.noteUpload("bob", FRESH);
  t.mock.timers.tick(1);
  assert.equal(await outcome, "timeout");
});

test("concurrent requests for one user share a single push", async (t) => {
  t.mock.timers.enable({ apis: ["setTimeout"] });
  const { coordinator, sent } = harness();
  const first = coordinator.request("alice", BEFORE);
  const second = coordinator.request("alice", BEFORE);
  assert.deepEqual(sent, ["alice"]);
  coordinator.noteUpload("alice", FRESH);
  assert.deepEqual(await Promise.all([first, second]), ["updated", "updated"]);
});

test("a finished request does not count later uploads for the next one", async (t) => {
  t.mock.timers.enable({ apis: ["setTimeout"] });
  const { coordinator, sent } = harness();
  const first = coordinator.request("alice", BEFORE);
  coordinator.noteUpload("alice", FRESH);
  await first;

  // Nothing pending: this upload must not satisfy a request made afterwards.
  coordinator.noteUpload("alice", FRESH);
  const second = coordinator.request("alice", FRESH);
  assert.deepEqual(sent, ["alice", "alice"]);
  t.mock.timers.tick(25_000);
  assert.equal(await second, "timeout");
});

test("a push failure is reported but the wait still runs to the timeout", async (t) => {
  t.mock.timers.enable({ apis: ["setTimeout"] });
  const failure = new Error("fcm down");
  const { coordinator, errors } = harness(async () => {
    throw failure;
  });
  const outcome = coordinator.request("alice", BEFORE);
  await Promise.resolve();
  await Promise.resolve();
  assert.deepEqual(errors, [failure]);
  // The phone may still have heard it through another path.
  coordinator.noteUpload("alice", FRESH);
  assert.equal(await outcome, "updated");
});
