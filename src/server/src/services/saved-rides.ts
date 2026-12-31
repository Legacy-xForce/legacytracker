import type { Pool } from "pg";
import type { LocationSpec } from "./ride-locations";
import { parseRideSetup } from "./ride-request";

export const SAVED_RIDE_SCHEMA = [
  `CREATE TABLE IF NOT EXISTS saved_rides (
     id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
     user_id text NOT NULL REFERENCES users(id) ON DELETE CASCADE,
     name text NOT NULL CHECK (char_length(name) BETWEEN 1 AND 80),
     setup jsonb NOT NULL,
     created_at timestamptz NOT NULL DEFAULT now()
   )`,
  `CREATE INDEX IF NOT EXISTS saved_rides_owner_idx
   ON saved_rides (user_id, created_at DESC, id DESC)`,
];

export function isSavedRideId(id: string): boolean {
  return /^[0-9a-f]{8}-(?:[0-9a-f]{4}-){3}[0-9a-f]{12}$/i.test(id);
}

function location(spec: LocationSpec | null) {
  if (spec?.source === "checkpoint") {
    return { source: "checkpoint", checkpoint_id: spec.checkpointId };
  }
  return spec ?? undefined;
}

export function parseSavedRide(body: unknown) {
  if (typeof body !== "object" || body === null || Array.isArray(body)) {
    return { error: "Invalid saved trip." } as const;
  }
  const input = body as Record<string, unknown>;
  const name = typeof input.name === "string" ? input.name.trim() : "";
  if (!name || name.length > 80) {
    return { error: "Enter a trip name of up to 80 characters." } as const;
  }
  const parsed = parseRideSetup(input.setup, new Date());
  if (!parsed.ok) return { error: parsed.error } as const;
  const { place, departAt, direction, mode, avoidHighways, participants } =
    parsed.value;
  return {
    name,
    setup: {
      trip: {
        direction,
        place: place?.checkpointId
          ? { checkpoint_id: place.checkpointId }
          : place && {
              latitude: place.latitude,
              longitude: place.longitude,
              label: place.label ?? "",
            },
        depart_at: departAt?.toISOString(),
      },
      mode,
      avoid_highways: avoidHighways,
      participants: participants.map((person) => ({
        user_id: person.userId,
        manual_name: person.manualName,
        role: person.role,
        passenger_seats:
          person.role === "driver" ? person.passengerSeats : undefined,
        driver_required: person.driverRequired ?? undefined,
        preferred_driver_id: person.preferredDriverId ?? undefined,
        origin: location(person.origin),
        destination: location(person.destination),
      })),
    },
  };
}

type SavedRideSummary = { id: string; name: string };
type SavedRide = SavedRideSummary & { setup: unknown };

export class SavedRides {
  constructor(private readonly db: Pick<Pool, "query">) {}

  async list(userId: string): Promise<SavedRideSummary[]> {
    const { rows } = await this.db.query<SavedRideSummary>(
      `SELECT id, name FROM saved_rides WHERE user_id = $1
       ORDER BY created_at DESC, id DESC`,
      [userId],
    );
    return rows;
  }

  async get(userId: string, id: string): Promise<SavedRide | null> {
    const { rows } = await this.db.query<SavedRide>(
      "SELECT id, name, setup FROM saved_rides WHERE user_id = $1 AND id = $2",
      [userId, id],
    );
    return rows[0] ?? null;
  }

  async create(
    userId: string,
    input: { name: string; setup: unknown },
  ): Promise<SavedRideSummary> {
    const { rows } = await this.db.query<SavedRideSummary>(
      `INSERT INTO saved_rides (user_id, name, setup) VALUES ($1, $2, $3)
       RETURNING id, name`,
      [userId, input.name, input.setup],
    );
    return rows[0];
  }
  async update(
    userId: string,
    id: string,
    input: { name: string; setup: unknown },
  ): Promise<SavedRideSummary | null> {
    const { rows } = await this.db.query<SavedRideSummary>(
      `UPDATE saved_rides SET name = $3, setup = $4
       WHERE user_id = $1 AND id = $2 RETURNING id, name`,
      [userId, id, input.name, input.setup],
    );
    return rows[0] ?? null;
  }
}
