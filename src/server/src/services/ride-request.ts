import { isValidCoordinate } from "./geo";
import type { LocationSpec } from "./ride-locations";
import { MAX_CAR_PASSENGERS, type RideMode } from "./ride-solver";

export const MAX_PARTICIPANTS = 25;
export const MAX_DRIVERS = 6;
export const DEFAULT_ALPHA = 0.6;
/** How far ahead a departure may be planned. */
export const MAX_DEPART_AHEAD_MS = 14 * 24 * 60 * 60_000;

export type TripDirection = "to_place" | "from_place";

export interface ParsedPlace {
  checkpointId: string | null;
  latitude: number | null;
  longitude: number | null;
  label: string | null;
}

export interface ParsedParticipant {
  userId: string;
  manualName?: string;
  role: "driver" | "passenger";
  /** Drivers: seats besides their own. */
  passengerSeats: number;
  /** null: the default for the direction. */
  driverRequired: boolean | null;
  preferredDriverId: string | null;
  origin: LocationSpec | null;
  destination: LocationSpec | null;
}

export interface RideRequest {
  direction: TripDirection;
  place: ParsedPlace;
  departAt: Date | null;
  mode: RideMode;
  alpha: number;
  refreshStale: boolean;
  avoidHighways?: boolean;
  participants: ParsedParticipant[];
}

type RideDraft = Omit<RideRequest, "place"> & { place: ParsedPlace | null };

export type RideRequestResult<T = RideRequest> =
  { ok: true; value: T } | { ok: false; error: string };

const UUID = /^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$/i;
const MAX_LABEL_LENGTH = 80;

type Obj = Record<string, unknown>;
const isObject = (v: unknown): v is Obj =>
  v !== null && typeof v === "object" && !Array.isArray(v);

const fail = (error: string): { ok: false; error: string } => ({
  ok: false,
  error,
});

function label(value: unknown, path: string): string | null | Error {
  if (value === undefined || value === null) return null;
  if (typeof value !== "string") return new Error(`${path} must be a string`);
  const text = value.trim().replace(/\s+/g, " ");
  if (text.length > MAX_LABEL_LENGTH) {
    return new Error(`${path} must be at most ${MAX_LABEL_LENGTH} characters`);
  }
  return text === "" ? null : text;
}

function coordinates(
  raw: Obj,
  path: string,
): { latitude: number; longitude: number } | Error {
  const { latitude, longitude } = raw;
  if (
    typeof latitude !== "number" ||
    typeof longitude !== "number" ||
    !Number.isFinite(latitude) ||
    !Number.isFinite(longitude) ||
    !isValidCoordinate(latitude, longitude)
  ) {
    return new Error(`${path} needs a valid latitude and longitude`);
  }
  return { latitude, longitude };
}

function parseSpec(raw: unknown, path: string): LocationSpec | Error | null {
  if (raw === undefined || raw === null) return null;
  if (!isObject(raw)) return new Error(`${path} must be an object`);
  switch (raw.source) {
    case "live":
    case "home":
    case "place":
      return { source: raw.source };
    case "checkpoint":
      if (
        typeof raw.checkpoint_id !== "string" ||
        !UUID.test(raw.checkpoint_id)
      ) {
        return new Error(`${path}.checkpoint_id must be a uuid`);
      }
      return {
        source: "checkpoint",
        checkpointId: raw.checkpoint_id.toLowerCase(),
      };
    case "custom": {
      const point = coordinates(raw, path);
      if (point instanceof Error) return point;
      const name = label(raw.label, `${path}.label`);
      if (name instanceof Error) return name;
      return { source: "custom", ...point, label: name };
    }
    default:
      return new Error(
        `${path}.source must be live, home, place, checkpoint or custom`,
      );
  }
}

/** Checks the body of `POST /api/v1/rides/optimize`. Nothing here touches the database. */
export function parseRideRequest(body: unknown, now: Date): RideRequestResult {
  const parsed = parseRideSetup(body, now, false);
  if (!parsed.ok) return parsed;
  const { place } = parsed.value;
  return place
    ? { ok: true, value: { ...parsed.value, place } }
    : fail("trip.place is required");
}

/** A saved trip may still be missing choices needed by the optimizer. */
export function parseRideSetup(
  body: unknown,
  now: Date,
  draft = true,
): RideRequestResult<RideDraft> {
  if (!isObject(body)) return fail("Invalid body");

  const trip = body.trip;
  if (!isObject(trip)) return fail("trip is required");
  if (trip.direction !== "to_place" && trip.direction !== "from_place") {
    return fail("trip.direction must be to_place or from_place");
  }
  const rawPlace = trip.place;
  let place: ParsedPlace | null = null;
  if (isObject(rawPlace)) {
    const placeLabel = label(rawPlace.label, "trip.place.label");
    if (placeLabel instanceof Error) return fail(placeLabel.message);
    if (
      rawPlace.checkpoint_id !== undefined &&
      rawPlace.checkpoint_id !== null
    ) {
      if (
        typeof rawPlace.checkpoint_id !== "string" ||
        !UUID.test(rawPlace.checkpoint_id)
      ) {
        return fail("trip.place.checkpoint_id must be a uuid");
      }
      place = {
        checkpointId: rawPlace.checkpoint_id.toLowerCase(),
        latitude: null,
        longitude: null,
        label: placeLabel,
      };
    } else {
      const point = coordinates(rawPlace, "trip.place");
      if (point instanceof Error) {
        return fail(
          "trip.place needs a checkpoint_id or a latitude and longitude",
        );
      }
      place = { checkpointId: null, ...point, label: placeLabel };
    }
  } else if (!draft || rawPlace != null) {
    return fail("trip.place is required");
  }

  let departAt: Date | null = null;
  if (trip.depart_at !== undefined && trip.depart_at !== null) {
    const parsed =
      typeof trip.depart_at === "string" ? new Date(trip.depart_at) : null;
    if (parsed === null || Number.isNaN(parsed.getTime())) {
      return fail("trip.depart_at must be an ISO 8601 date");
    }
    if (!draft && parsed.getTime() - now.getTime() > MAX_DEPART_AHEAD_MS) {
      return fail("trip.depart_at is too far ahead");
    }
    departAt = parsed;
  }

  if (body.mode !== "fastest_total" && body.mode !== "balanced_detours") {
    return fail("mode must be fastest_total or balanced_detours");
  }
  if (
    body.avoid_highways !== undefined &&
    typeof body.avoid_highways !== "boolean"
  ) {
    return fail("avoid_highways must be a boolean");
  }
  let alpha = DEFAULT_ALPHA;
  if (body.alpha !== undefined && body.alpha !== null) {
    if (
      typeof body.alpha !== "number" ||
      !(body.alpha >= 0 && body.alpha <= 1)
    ) {
      return fail("alpha must be a number between 0 and 1");
    }
    alpha = body.alpha;
  }
  if (
    body.refresh_stale !== undefined &&
    typeof body.refresh_stale !== "boolean"
  ) {
    return fail("refresh_stale must be a boolean");
  }

  if (
    !Array.isArray(body.participants) ||
    (!draft && body.participants.length === 0)
  ) {
    return fail("participants must be a non-empty array");
  }
  if (body.participants.length > MAX_PARTICIPANTS) {
    return fail(`At most ${MAX_PARTICIPANTS} participants`);
  }
  const participants: ParsedParticipant[] = [];
  const seen = new Set<string>();
  for (const [index, rawParticipant] of body.participants.entries()) {
    const path = `participants[${index}]`;
    if (!isObject(rawParticipant)) return fail(`${path} must be an object`);
    const userId = rawParticipant.user_id;
    if (typeof userId !== "string" || userId === "") {
      return fail(`${path}.user_id is required`);
    }
    if (seen.has(userId)) return fail(`${path}.user_id appears twice`);
    seen.add(userId);

    const role = rawParticipant.role;
    if (role !== "driver" && role !== "passenger") {
      return fail(`${path}.role must be driver or passenger`);
    }
    let passengerSeats = 0;
    if (role === "driver") {
      const seats = rawParticipant.passenger_seats;
      if (
        typeof seats !== "number" ||
        !Number.isInteger(seats) ||
        seats < 0 ||
        seats > MAX_CAR_PASSENGERS
      ) {
        return fail(
          `${path}.passenger_seats must be a whole number from 0 to ${MAX_CAR_PASSENGERS}`,
        );
      }
      passengerSeats = seats;
    }
    if (
      rawParticipant.driver_required !== undefined &&
      rawParticipant.driver_required !== null
    ) {
      if (
        role !== "driver" ||
        typeof rawParticipant.driver_required !== "boolean"
      ) {
        return fail(`${path}.driver_required is a boolean for drivers only`);
      }
    }
    let preferredDriverId: string | null = null;
    if (
      rawParticipant.preferred_driver_id !== undefined &&
      rawParticipant.preferred_driver_id !== null
    ) {
      if (
        role !== "passenger" ||
        typeof rawParticipant.preferred_driver_id !== "string"
      ) {
        return fail(
          `${path}.preferred_driver_id is a user id for passengers only`,
        );
      }
      preferredDriverId = rawParticipant.preferred_driver_id;
    }
    const origin = parseSpec(rawParticipant.origin, `${path}.origin`);
    if (origin instanceof Error) return fail(origin.message);
    const destination = parseSpec(
      rawParticipant.destination,
      `${path}.destination`,
    );
    if (destination instanceof Error) return fail(destination.message);

    const manualName = label(rawParticipant.manual_name, `${path}.manual_name`);
    if (manualName instanceof Error) return fail(manualName.message);
    if (userId.startsWith("calendar:") || rawParticipant.manual_name != null) {
      if (!/^calendar:-?[1-9][0-9]{0,15}$/.test(userId) || !manualName) {
        return fail(
          `${path}: a manual participant needs a Calendar id and name`,
        );
      }
      const homeSide = trip.direction === "to_place" ? origin : destination;
      const venueSide = trip.direction === "to_place" ? destination : origin;
      if (
        !draft &&
        ((homeSide?.source !== "custom" && homeSide?.source !== "checkpoint") ||
          (venueSide !== null && venueSide.source !== "place"))
      ) {
        return fail(
          `${path}: choose a pickup or drop-off point for the manual participant`,
        );
      }
    }

    participants.push({
      userId,
      ...(manualName ? { manualName } : {}),
      role,
      passengerSeats,
      driverRequired:
        typeof rawParticipant.driver_required === "boolean"
          ? rawParticipant.driver_required
          : null,
      preferredDriverId,
      origin,
      destination,
    });
  }

  const drivers = participants.filter((p) => p.role === "driver");
  if (!draft && drivers.length === 0)
    return fail("At least one participant must be a driver");
  if (!draft && drivers.length > MAX_DRIVERS)
    return fail(`At most ${MAX_DRIVERS} drivers`);
  for (const p of participants) {
    if (
      p.preferredDriverId !== null &&
      !drivers.some((d) => d.userId === p.preferredDriverId)
    ) {
      return fail(
        `${p.userId}: preferred_driver_id is not a driver in this trip`,
      );
    }
  }

  return {
    ok: true,
    value: {
      direction: trip.direction,
      place,
      departAt,
      mode: body.mode,
      alpha,
      refreshStale: body.refresh_stale === true,
      avoidHighways: body.avoid_highways === true,
      participants,
    },
  };
}
