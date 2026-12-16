import assert from "node:assert/strict";
import { describe, it } from "node:test";

import {
  fixAgeSeconds,
  memoryIsNewer,
  resolveLocation,
  type CheckpointSpot,
  type Fix,
  type HomeSpot,
  type ResolveContext,
} from "../src/services/ride-locations";

const NOW = new Date("2026-10-20T12:00:00.000Z");
const minutesAgo = (m: number) =>
  new Date(NOW.getTime() - m * 60_000).toISOString();

const fix = (
  recordedMinutes: number,
  seenMinutes: number | null = null,
): Fix => ({
  latitude: 43.77,
  longitude: 11.25,
  recordedAt: minutesAgo(recordedMinutes),
  lastSeenAt: seenMinutes === null ? null : minutesAgo(seenMinutes),
});

const home: HomeSpot = {
  checkpointId: "cp-home",
  name: "Maya's flat",
  latitude: 43.5,
  longitude: 11.0,
};

function context(overrides: Partial<ResolveContext> = {}): ResolveContext {
  const checkpoints = new Map<string, CheckpointSpot>([
    [
      "cp-station",
      {
        id: "cp-station",
        name: "Train Station",
        latitude: 43.6,
        longitude: 11.1,
      },
    ],
  ]);
  return {
    callerId: "caller",
    now: NOW,
    place: { latitude: 43.9, longitude: 11.5, label: "Lakeside Cabin" },
    fixes: new Map([["maya", fix(1)]]),
    homes: new Map([["maya", home]]),
    checkpoints,
    names: new Map([["maya", "Maya"]]),
    isHidden: () => false,
    ...overrides,
  };
}

const live = { source: "live" } as const;

describe("fix age", () => {
  it("counts from the newest sign of life, heartbeats included", () => {
    // Parked for an hour, but the phone reported in a minute ago.
    assert.equal(fixAgeSeconds(fix(60, 1), NOW), 60);
    assert.equal(fixAgeSeconds(fix(10, null), NOW), 600);
  });

  it("is never negative when the phone's clock runs ahead", () => {
    assert.equal(fixAgeSeconds(fix(-5), NOW), 0);
  });

  it("prefers the in-memory point unless the stored row is newer", () => {
    assert.equal(memoryIsNewer("2026-10-20T10:00:00.000Z", null), true);
    assert.equal(
      memoryIsNewer("2026-10-20T10:00:00.000Z", "2026-10-20T10:00:00.000Z"),
      true,
    );
    assert.equal(
      memoryIsNewer("2026-10-20T09:00:00.000Z", "2026-10-20T10:00:00.000Z"),
      false,
    );
    assert.equal(memoryIsNewer(undefined, "2026-10-20T10:00:00.000Z"), false);
  });
});

describe("live location", () => {
  it("uses a fresh fix without a warning", () => {
    const result = resolveLocation(context(), "maya", live, "origin");
    assert.ok(result.ok);
    assert.equal(result.point.source, "live");
    assert.equal(result.point.label, "Maya");
    assert.equal(result.point.fixAgeS, 60);
    assert.deepEqual(result.warnings, []);
  });

  it("uses a stale fix but warns", () => {
    const result = resolveLocation(
      context({ fixes: new Map([["maya", fix(40)]]) }),
      "maya",
      live,
      "origin",
    );
    assert.ok(result.ok);
    assert.equal(result.point.source, "live");
    assert.equal(result.warnings[0].code, "stale_gps_location");
    assert.equal(result.warnings[0].user_id, "maya");
  });

  it("does not call a parked phone stale while it keeps reporting in", () => {
    const result = resolveLocation(
      context({ fixes: new Map([["maya", fix(300, 2)]]) }),
      "maya",
      live,
      "origin",
    );
    assert.ok(result.ok);
    assert.deepEqual(result.warnings, []);
  });

  it("falls back to home when the fix is very old", () => {
    const result = resolveLocation(
      context({ fixes: new Map([["maya", fix(60 * 8)]]) }),
      "maya",
      live,
      "origin",
    );
    assert.ok(result.ok);
    assert.equal(result.point.source, "home");
    assert.equal(result.point.label, "Maya's flat");
    assert.equal(result.warnings[0].code, "stale_gps_location");
  });

  it("keeps a very old fix when there is no home to fall back to", () => {
    const result = resolveLocation(
      context({ fixes: new Map([["maya", fix(60 * 8)]]), homes: new Map() }),
      "maya",
      live,
      "origin",
    );
    assert.ok(result.ok);
    assert.equal(result.point.source, "live");
    assert.equal(result.warnings[0].code, "stale_gps_location");
  });

  it("uses home for someone who never reported a position", () => {
    const result = resolveLocation(
      context({ fixes: new Map() }),
      "maya",
      live,
      "origin",
    );
    assert.ok(result.ok);
    assert.equal(result.point.source, "home");
    assert.equal(result.warnings[0].code, "stale_gps_location");
  });

  it("is a problem for someone with no position and no home", () => {
    const result = resolveLocation(
      context({ fixes: new Map(), homes: new Map() }),
      "maya",
      live,
      "origin",
    );
    assert.deepEqual(result, {
      ok: false,
      problem: { user_id: "maya", field: "origin", reason: "no_live_location" },
    });
  });

  it("refuses someone who hides their location from the caller", () => {
    const result = resolveLocation(
      context({
        isHidden: (owner, viewer) => owner === "maya" && viewer === "caller",
      }),
      "maya",
      live,
      "origin",
    );
    assert.deepEqual(result, {
      ok: false,
      problem: { user_id: "maya", field: "origin", reason: "not_sharing" },
    });
  });

  it("lets people use their own location even if they hide from everyone", () => {
    const result = resolveLocation(
      context({
        callerId: "maya",
        isHidden: () => true,
      }),
      "maya",
      live,
      "origin",
    );
    assert.ok(result.ok);
  });
});

describe("home", () => {
  it("is not hidden by location sharing", () => {
    const result = resolveLocation(
      context({ isHidden: () => true }),
      "maya",
      { source: "home" },
      "destination",
    );
    assert.ok(result.ok);
    assert.equal(result.point.source, "home");
    assert.equal(result.point.latitude, 43.5);
  });

  it("is a problem when none is set", () => {
    const result = resolveLocation(
      context({ homes: new Map() }),
      "maya",
      { source: "home" },
      "destination",
    );
    assert.deepEqual(result, {
      ok: false,
      problem: { user_id: "maya", field: "destination", reason: "no_home_set" },
    });
  });
});

describe("the other sources", () => {
  it("resolves the trip's place", () => {
    const result = resolveLocation(
      context(),
      "maya",
      { source: "place" },
      "destination",
    );
    assert.ok(result.ok);
    assert.equal(result.point.label, "Lakeside Cabin");
    assert.equal(result.point.source, "place");
  });

  it("resolves a custom pin, with a default label", () => {
    const result = resolveLocation(
      context(),
      "maya",
      { source: "custom", latitude: 1, longitude: 2, label: null },
      "origin",
    );
    assert.ok(result.ok);
    assert.equal(result.point.label, "Custom pin");
    assert.equal(result.point.source, "custom");
  });

  it("resolves a checkpoint and reports an unknown one", () => {
    const found = resolveLocation(
      context(),
      "maya",
      { source: "checkpoint", checkpointId: "cp-station" },
      "destination",
    );
    assert.ok(found.ok);
    assert.equal(found.point.label, "Train Station");

    const missing = resolveLocation(
      context(),
      "maya",
      { source: "checkpoint", checkpointId: "cp-gone" },
      "destination",
    );
    assert.deepEqual(missing, {
      ok: false,
      problem: {
        user_id: "maya",
        field: "destination",
        reason: "unknown_checkpoint",
      },
    });
  });
});
