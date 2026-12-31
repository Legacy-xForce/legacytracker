import assert from "node:assert/strict";
import { describe, it } from "node:test";

import { parseRideRequest } from "../src/services/ride-request";

const NOW = new Date("2026-10-20T18:00:00.000Z");
const CP = "6a0c7f7e-3d8b-4a54-9d0e-55f6f1f0c2b1";

const valid = () => ({
  trip: { direction: "to_place", place: { checkpoint_id: CP } },
  mode: "fastest_total",
  participants: [
    { user_id: "a", role: "driver", passenger_seats: 3 },
    { user_id: "b", role: "passenger" },
  ],
});

function parse(change: (body: ReturnType<typeof valid>) => unknown) {
  const body = valid();
  return parseRideRequest(change(body) ?? body, NOW);
}

function rejects(
  change: (body: ReturnType<typeof valid>) => unknown,
  message?: RegExp,
) {
  const result = parse(change);
  assert.equal(result.ok, false);
  if (!result.ok && message) assert.match(result.error, message);
}

describe("a valid request", () => {
  it("accepts named guests only with a specific pickup or drop-off", () => {
    const body = valid();
    Object.assign(body.participants[1], {
      user_id: "guest:12345678-1234-4123-8123-123456789abc",
      manual_name: "A guest",
      origin: { source: "custom", latitude: 43.5, longitude: 11 },
    });
    assert.ok(parseRideRequest(body, NOW).ok);
    Object.assign(body.participants[1], { origin: { source: "live" } });
    assert.equal(parseRideRequest(body, NOW).ok, false);
    Object.assign(body.participants[1], {
      user_id: "real-user",
      origin: { source: "custom", latitude: 43.5, longitude: 11 },
    });
    assert.equal(parseRideRequest(body, NOW).ok, false);
  });
  it("is parsed with defaults", () => {
    const result = parse(() => undefined);
    assert.ok(result.ok);
    assert.equal(result.value.direction, "to_place");
    assert.equal(result.value.alpha, 0.6);
    assert.equal(result.value.refreshStale, false);
    assert.equal(result.value.departAt, null);
    assert.deepEqual(result.value.place, {
      checkpointId: CP,
      latitude: null,
      longitude: null,
      label: null,
    });
    assert.deepEqual(result.value.participants[0], {
      userId: "a",
      role: "driver",
      passengerSeats: 3,
      driverRequired: null,
      preferredDriverId: null,
      origin: null,
      destination: null,
    });
  });

  it("validates and parses the highway preference", () => {
    const enabled = parse((body) => ({ ...body, avoid_highways: true }));
    assert.ok(enabled.ok);
    assert.equal(enabled.value.avoidHighways, true);
    rejects((body) => ({ ...body, avoid_highways: "yes" }), /avoid_highways/);
  });

  it("accepts a place given as coordinates", () => {
    const result = parse((b) => {
      b.trip.place = {
        latitude: 43.7,
        longitude: 11.2,
        label: "  Lake   cabin ",
      } as never;
    });
    assert.ok(result.ok);
    assert.equal(result.value.place.label, "Lake cabin");
    assert.equal(result.value.place.latitude, 43.7);
  });

  it("parses every kind of location", () => {
    const result = parse((b) => {
      Object.assign(b.participants[1], {
        origin: { source: "custom", latitude: 1, longitude: 2, label: "Pin" },
        destination: { source: "checkpoint", checkpoint_id: CP.toUpperCase() },
      });
      Object.assign(b.participants[0], { origin: { source: "home" } });
    });
    assert.ok(result.ok);
    assert.deepEqual(result.value.participants[1].origin, {
      source: "custom",
      latitude: 1,
      longitude: 2,
      label: "Pin",
    });
    assert.deepEqual(result.value.participants[1].destination, {
      source: "checkpoint",
      checkpointId: CP,
    });
    assert.deepEqual(result.value.participants[0].origin, { source: "home" });
  });

  it("accepts a departure up to two weeks ahead", () => {
    const result = parse((b) => {
      (b.trip as Record<string, unknown>).depart_at = "2026-10-25T08:00:00Z";
    });
    assert.ok(result.ok);
    assert.equal(
      result.value.departAt?.toISOString(),
      "2026-10-25T08:00:00.000Z",
    );
  });

  it("accepts 25 people and a manual Calendar driver", () => {
    const body = valid();
    const participants: Record<string, unknown>[] = [
      {
        user_id: "calendar:-100",
        role: "driver",
        passenger_seats: 8,
        manual_name: "Guest",
        origin: { source: "custom", latitude: 43.5, longitude: 11 },
      },
      ...Array.from({ length: 24 }, (_, i) => ({
        user_id: `person-${i}`,
        role: i < 2 ? "driver" : "passenger",
        passenger_seats: i < 2 ? 8 : undefined,
      })),
    ];
    const result = parseRideRequest({ ...body, participants }, NOW);
    assert.ok(result.ok);
    assert.equal(result.value.participants.length, 25);
    assert.equal(result.value.participants[0].manualName, "Guest");

    participants[0].origin = { source: "live", latitude: 43.5, longitude: 11 };
    const unsafe = parseRideRequest({ ...body, participants }, NOW);
    assert.ok(!unsafe.ok);
    assert.match(unsafe.error, /manual participant/);
  });

  it("accepts a lock on a driver and a required driver", () => {
    const result = parse((b) => {
      Object.assign(b.participants[0], { driver_required: true });
      Object.assign(b.participants[1], { preferred_driver_id: "a" });
    });
    assert.ok(result.ok);
    assert.equal(result.value.participants[0].driverRequired, true);
    assert.equal(result.value.participants[1].preferredDriverId, "a");
  });
});

describe("a bad request", () => {
  it("needs an object with a trip", () => {
    assert.equal(parseRideRequest(null, NOW).ok, false);
    assert.equal(parseRideRequest([], NOW).ok, false);
    rejects((b) => ({ ...b, trip: undefined }), /trip is required/);
  });

  it("needs a known direction and mode", () => {
    rejects(
      (b) => void ((b.trip as Record<string, unknown>).direction = "sideways"),
      /direction/,
    );
    rejects(
      (b) => void ((b as Record<string, unknown>).mode = "cheapest"),
      /mode/,
    );
  });

  it("needs a place", () => {
    rejects(
      (b) => void ((b.trip as Record<string, unknown>).place = {}),
      /place/,
    );
    rejects(
      (b) =>
        void ((b.trip as Record<string, unknown>).place = {
          checkpoint_id: "x",
        }),
      /uuid/,
    );
    rejects(
      (b) =>
        void ((b.trip as Record<string, unknown>).place = {
          latitude: 91,
          longitude: 0,
        }),
      /place/,
    );
  });

  it("limits the departure", () => {
    rejects(
      (b) =>
        void ((b.trip as Record<string, unknown>).depart_at = "tomorrow-ish"),
      /depart_at/,
    );
    rejects(
      (b) =>
        void ((b.trip as Record<string, unknown>).depart_at =
          "2027-01-01T00:00:00Z"),
      /too far/,
    );
  });

  it("limits alpha to 0..1", () => {
    for (const alpha of [-0.1, 1.5, "0.5", Number.NaN]) {
      rejects(
        (b) => void ((b as Record<string, unknown>).alpha = alpha),
        /alpha/,
      );
    }
  });

  it("needs at least one driver", () => {
    rejects(
      (b) =>
        void (b.participants = [{ user_id: "b", role: "passenger" }] as never),
      /driver/,
    );
  });

  it("limits the group to 25 people and 6 drivers", () => {
    rejects(
      (b) =>
        void (b.participants = Array.from({ length: 26 }, (_, i) => ({
          user_id: `u${i}`,
          role: i === 0 ? "driver" : "passenger",
          passenger_seats: 3,
        })) as never),
      /25/,
    );
    rejects(
      (b) =>
        void (b.participants = Array.from({ length: 7 }, (_, i) => ({
          user_id: `u${i}`,
          role: "driver",
          passenger_seats: 1,
        })) as never),
      /6 drivers/,
    );
  });

  it("refuses the same person twice", () => {
    rejects(
      (b) =>
        void b.participants.push({ user_id: "a", role: "passenger" } as never),
      /twice/,
    );
  });

  it("needs sensible seats for drivers", () => {
    for (const seats of [undefined, -1, 9, 1.5, "3"]) {
      rejects(
        (b) =>
          void ((b.participants[0] as Record<string, unknown>).passenger_seats =
            seats),
        /passenger_seats/,
      );
    }
  });

  it("keeps driver and passenger options apart", () => {
    rejects(
      (b) => void Object.assign(b.participants[1], { driver_required: true }),
      /driver_required/,
    );
    rejects(
      (b) =>
        void Object.assign(b.participants[0], { preferred_driver_id: "a" }),
      /preferred_driver_id/,
    );
    rejects(
      (b) =>
        void Object.assign(b.participants[1], {
          preferred_driver_id: "nobody",
        }),
      /not a driver/,
    );
    rejects(
      (b) =>
        void Object.assign(b.participants[1], { preferred_driver_id: "b" }),
      /not a driver/,
    );
  });

  it("rejects an unknown or malformed location", () => {
    rejects(
      (b) =>
        void Object.assign(b.participants[1], { origin: { source: "gps" } }),
      /origin\.source/,
    );
    rejects(
      (b) => void Object.assign(b.participants[1], { origin: "live" }),
      /origin/,
    );
    rejects(
      (b) =>
        void Object.assign(b.participants[1], {
          destination: { source: "custom", latitude: 99, longitude: 0 },
        }),
      /destination/,
    );
    rejects(
      (b) =>
        void Object.assign(b.participants[1], {
          destination: { source: "checkpoint", checkpoint_id: "x" },
        }),
      /uuid/,
    );
  });
});
