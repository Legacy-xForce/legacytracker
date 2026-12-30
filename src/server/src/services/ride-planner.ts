import { mapLimit } from "./concurrency";
import type { LatLng } from "./geo";
import { googleMapsUrl } from "./maps-url";
import {
  LIVE_FIX_MAX_AGE_MS,
  fixAgeSeconds,
  resolveLocation,
  type CheckpointSpot,
  type HomeSpot,
  type LocationProblem,
  type LocationSpec,
  type LocationSource,
  type PlannerWarning,
  type ResolvedPoint,
  type UserRow,
} from "./ride-locations";
import type {
  ParsedParticipant,
  RideRequest,
  TripDirection,
} from "./ride-request";
import { solveRides, type SolvedCar, type SolverPerson } from "./ride-solver";
import { encodePolyline } from "./routing/polyline";
import type { RoutingProvider } from "./routing/types";

/** Seconds spent at every stop that is not the end of a route. */
export const DEFAULT_DWELL_S = 60;
/** How long the solver may search once it has a first plan, in milliseconds. */
export const DEFAULT_SOLVER_BUDGET_MS = 15;
/** Phones asked for a fresh fix at once. */
const REFRESH_CONCURRENCY = 4;

export interface PlannerDeps {
  callerId: string;
  now: Date;
  routing: RoutingProvider;
  loadUsers(ids: readonly string[]): Promise<Map<string, UserRow>>;
  loadHomes(ids: readonly string[]): Promise<Map<string, HomeSpot>>;
  loadCheckpoints(ids: readonly string[]): Promise<Map<string, CheckpointSpot>>;
  /** Whether `ownerId` hides their live location from `viewerId`. */
  isHidden(ownerId: string, viewerId: string): boolean;
  /** Asks a phone for a fresh fix (resolves once it answered or gave up). */
  refresh?(userId: string, since: string | null): Promise<unknown>;
  dwellS?: number;
  budgetMs?: number;
}

export interface Stop {
  type: "start" | "pickup" | "dropoff" | "destination";
  user_id: string;
  label: string;
  latitude: number;
  longitude: number;
  /** When the car gets there (ISO 8601). */
  eta: string;
  /** Driving time from the previous stop; 0 at the same place. */
  leg_duration_s: number;
  /**
   * A rider's stops: how many seconds the car's trip grows because of them.
   * The same value sits on their pickup and their dropoff, so do not add them.
   */
  detour_delta_s: number;
  location_source: LocationSource;
  /** Live positions only: seconds since the phone last showed a sign of life. */
  fix_age_s: number | null;
  /** Destination stop only: riders who get out here. */
  passenger_ids?: string[];
}

export interface CarRoute {
  driver_id: string;
  /** Riders on this car; the driver's own seat is not counted. */
  seats_used: number;
  seats_total: number;
  total_duration_s: number;
  total_distance_m: number;
  /** What the driver would drive alone from their start to their end. */
  direct_duration_s: number;
  polyline: string;
  polyline_precision: 6;
  google_maps_url: string;
  stops: Stop[];
}

export interface OptimizeResponse {
  direction: TripDirection;
  mode: string;
  depart_at: string;
  place: { label: string; latitude: number; longitude: number };
  objective_value: number;
  /** False when the time budget ran out and a better plan may exist. */
  optimal: boolean;
  /** "estimate" when any number came from straight-line guesses. */
  routing: "osrm" | "estimate";
  routes: CarRoute[];
  warnings: PlannerWarning[];
}

export type PlanOutcome =
  | { status: 200; body: OptimizeResponse }
  | { status: 403 | 404 | 422; body: Record<string, unknown> };

/** Where people start and end when the request does not say. */
export function defaultSpec(
  direction: TripDirection,
  field: "origin" | "destination",
): LocationSpec {
  if (direction === "to_place") {
    return field === "origin" ? { source: "live" } : { source: "place" };
  }
  return field === "origin" ? { source: "place" } : { source: "home" };
}

const nodeKey = (p: LatLng) =>
  `${p.latitude.toFixed(4)},${p.longitude.toFixed(4)}`;

export async function planRide(
  deps: PlannerDeps,
  request: RideRequest,
): Promise<PlanOutcome> {
  const registeredIds = request.participants
    .filter((p) => !p.manualName)
    .map((p) => p.userId);
  let users = await deps.loadUsers(registeredIds);
  const missing = registeredIds.filter((id) => !users.has(id));
  if (missing.length > 0) {
    return { status: 404, body: { error: "Unknown user", user_ids: missing } };
  }

  const specs = request.participants.map((p) => ({
    origin: p.origin ?? defaultSpec(request.direction, "origin"),
    destination: p.destination ?? defaultSpec(request.direction, "destination"),
  }));
  const checkpointIds = new Set<string>();
  if (request.place.checkpointId) checkpointIds.add(request.place.checkpointId);
  for (const spec of specs.flatMap((s) => [s.origin, s.destination])) {
    if (spec.source === "checkpoint") checkpointIds.add(spec.checkpointId);
  }
  const [homes, checkpoints] = await Promise.all([
    deps.loadHomes(registeredIds),
    deps.loadCheckpoints([...checkpointIds]),
  ]);

  let place: { latitude: number; longitude: number; label: string };
  if (request.place.checkpointId) {
    const checkpoint = checkpoints.get(request.place.checkpointId);
    if (!checkpoint) {
      return { status: 404, body: { error: "Checkpoint not found" } };
    }
    place = {
      latitude: checkpoint.latitude,
      longitude: checkpoint.longitude,
      label: request.place.label ?? checkpoint.name,
    };
  } else {
    place = {
      latitude: request.place.latitude as number,
      longitude: request.place.longitude as number,
      label: request.place.label ?? "Place",
    };
  }

  if (request.refreshStale && deps.refresh) {
    const refresh = deps.refresh;
    const stale = request.participants.filter((p, i) => {
      const usesLive =
        specs[i].origin.source === "live" ||
        specs[i].destination.source === "live";
      if (!usesLive) return false;
      if (p.userId !== deps.callerId && deps.isHidden(p.userId, deps.callerId))
        return false;
      const fix = users.get(p.userId)?.fix;
      return !fix || fixAgeSeconds(fix, deps.now) * 1000 > LIVE_FIX_MAX_AGE_MS;
    });
    if (stale.length > 0) {
      await mapLimit(stale, REFRESH_CONCURRENCY, (p) =>
        refresh(p.userId, users.get(p.userId)?.fix?.recordedAt ?? null).catch(
          () => null,
        ),
      );
      users = await deps.loadUsers(registeredIds);
    }
  }

  // ---- where everyone starts and ends --------------------------------------

  const context = {
    callerId: deps.callerId,
    now: deps.now,
    place,
    fixes: new Map(
      [...users].flatMap(([id, row]) =>
        row.fix ? [[id, row.fix] as const] : [],
      ),
    ),
    homes,
    checkpoints,
    names: new Map([...users].map(([id, row]) => [id, row.name] as const)),
    isHidden: deps.isHidden,
  };
  for (const person of request.participants) {
    if (person.manualName) context.names.set(person.userId, person.manualName);
  }
  const warnings: PlannerWarning[] = [];
  const problems: LocationProblem[] = [];
  const origins: ResolvedPoint[] = [];
  const destinations: ResolvedPoint[] = [];
  request.participants.forEach((p, i) => {
    for (const field of ["origin", "destination"] as const) {
      const resolution = resolveLocation(
        context,
        p.userId,
        specs[i][field],
        field,
      );
      if (!resolution.ok) {
        problems.push(resolution.problem);
        continue;
      }
      (field === "origin" ? origins : destinations)[i] = resolution.point;
      warnings.push(...resolution.warnings);
    }
  });
  const hidden = problems.filter((p) => p.reason === "not_sharing");
  if (hidden.length > 0) {
    return {
      status: 403,
      body: {
        error: "not_sharing",
        user_ids: [...new Set(hidden.map((p) => p.user_id))],
      },
    };
  }
  if (problems.length > 0) {
    return { status: 422, body: { error: "unresolvable_location", problems } };
  }

  // ---- the matrix -----------------------------------------------------------

  const points: LatLng[] = [];
  const nodeIndex = new Map<string, number>();
  const nodeFor = (p: LatLng): number => {
    const key = nodeKey(p);
    let index = nodeIndex.get(key);
    if (index === undefined) {
      index = points.length;
      points.push({ latitude: p.latitude, longitude: p.longitude });
      nodeIndex.set(key, index);
    }
    return index;
  };
  const originNode = origins.map(nodeFor);
  const destinationNode = destinations.map(nodeFor);
  const matrix = await deps.routing.matrix(points, request.avoidHighways);

  // ---- the plan -------------------------------------------------------------

  const indexOf = new Map(
    request.participants.map((p, i) => [p.userId, i] as const),
  );
  const dwellS = deps.dwellS ?? DEFAULT_DWELL_S;
  const people: SolverPerson[] = request.participants.map((p, i) => ({
    id: p.userId,
    origin: originNode[i],
    destination: destinationNode[i],
    isDriver: p.role === "driver",
    seats: p.passengerSeats,
    // The car of a trip home is parked where the trip starts: it has to go back.
    required:
      p.role === "driver" &&
      (p.driverRequired ?? request.direction === "from_place"),
    pin:
      p.preferredDriverId === null
        ? null
        : (indexOf.get(p.preferredDriverId) ?? null),
  }));
  const solved = solveRides({
    people,
    durations: matrix.durations,
    dwellS,
    mode: request.mode,
    alpha: request.alpha,
    budgetMs: deps.budgetMs ?? DEFAULT_SOLVER_BUDGET_MS,
  });
  if (!solved.ok) {
    return {
      status: 422,
      body: {
        error: "no_feasible_plan",
        warnings: [
          {
            code:
              solved.reason === "pin_infeasible"
                ? "pin_infeasible"
                : "insufficient_seats",
            message:
              solved.reason === "pin_infeasible"
                ? "Too many riders are locked to one car, or a lock points at someone who is not driving."
                : "There are not enough seats for everyone.",
          },
        ],
      },
    };
  }
  if (!solved.optimal) {
    warnings.push({
      code: "solver_timeout",
      message:
        "The search ran out of time; this is a good plan but maybe not the best one.",
    });
  }

  // ---- routes, stops and links ----------------------------------------------

  const departAt =
    request.departAt && request.departAt > deps.now
      ? request.departAt
      : deps.now;
  const routes = await Promise.all(
    solved.cars.map((car) =>
      buildRoute({
        car,
        people,
        participants: request.participants,
        origins,
        destinations,
        points,
        matrixDurations: matrix.durations,
        routing: deps.routing,
        avoidHighways: request.avoidHighways,
        departAt,
        dwellS,
      }),
    ),
  );

  let estimatedRoute = false;
  for (const built of routes) {
    estimatedRoute ||= built.estimated;
    if (built.mapsDropped > 0) {
      warnings.push({
        code: "maps_url_truncated",
        user_id: built.route.driver_id,
        message: `The Google Maps link for this car leaves out ${built.mapsDropped} stop(s); it holds at most 9.`,
      });
    }
  }
  if (matrix.source === "estimate" || estimatedRoute) {
    warnings.push({
      code: "routing_estimated",
      message:
        "The road network was not available, so times are straight-line estimates.",
    });
  } else if (matrix.estimated.length > 0) {
    const bad = new Set(matrix.estimated);
    request.participants.forEach((p, i) => {
      const where = [
        bad.has(originNode[i]) ? "start" : null,
        bad.has(destinationNode[i]) ? "destination" : null,
      ].filter((w) => w !== null);
      if (where.length === 0) return;
      warnings.push({
        code: "unroutable_location",
        user_id: p.userId,
        message: `${context.names.get(p.userId) ?? p.userId}'s ${where.join(" and ")} is not on the road network; times to it are estimated.`,
      });
    });
  }

  return {
    status: 200,
    body: {
      direction: request.direction,
      mode: request.mode,
      depart_at: departAt.toISOString(),
      place,
      objective_value: Math.round(solved.objective),
      optimal: solved.optimal,
      routing:
        matrix.source === "estimate" || estimatedRoute ? "estimate" : "osrm",
      routes: routes.map((built) => built.route),
      warnings,
    },
  };
}

// ---- one car -------------------------------------------------------------------

interface BuildRouteInput {
  car: SolvedCar;
  people: SolverPerson[];
  participants: ParsedParticipant[];
  origins: ResolvedPoint[];
  destinations: ResolvedPoint[];
  points: LatLng[];
  matrixDurations: number[][];
  routing: RoutingProvider;
  avoidHighways?: boolean;
  departAt: Date;
  dwellS: number;
}

async function buildRoute(input: BuildRouteInput): Promise<{
  route: CarRoute;
  estimated: boolean;
  mapsDropped: number;
}> {
  const { car, people, participants, origins, destinations, points } = input;
  const driver = car.driver;
  const endNode = people[driver].destination;

  // Dropoffs at the very end, where the driver's own route ends, are listed on
  // the destination stop instead of as stops of their own.
  const events = car.stops.slice();
  const arrivals: number[] = [];
  while (events.length > 0) {
    const last = events[events.length - 1];
    if (last.kind !== "dropoff" || people[last.person].destination !== endNode)
      break;
    arrivals.unshift(last.person);
    events.pop();
  }

  interface Item {
    type: Stop["type"];
    person: number;
    point: ResolvedPoint;
    node: number;
  }
  const items: Item[] = [
    {
      type: "start",
      person: driver,
      point: origins[driver],
      node: people[driver].origin,
    },
    ...events.map((event): Item => {
      const p = people[event.person];
      return event.kind === "pickup"
        ? {
            type: "pickup",
            person: event.person,
            point: origins[event.person],
            node: p.origin,
          }
        : {
            type: "dropoff",
            person: event.person,
            point: destinations[event.person],
            node: p.destination,
          };
    }),
    {
      type: "destination",
      person: driver,
      point: destinations[driver],
      node: endNode,
    },
  ];

  // Consecutive stops at one place share a waypoint: no driving between them.
  const waypointOf: number[] = [];
  const waypoints: LatLng[] = [];
  let previousNode = -1;
  for (const item of items) {
    if (item.node !== previousNode) {
      waypoints.push(points[item.node]);
      previousNode = item.node;
    }
    waypointOf.push(waypoints.length - 1);
  }

  let routed = {
    polyline6: encodePolyline(waypoints.slice(0, 1)),
    legs: [] as { durationS: number; distanceM: number }[],
    source: "osrm" as "osrm" | "estimate",
  };
  if (waypoints.length >= 2) {
    routed = await input.routing.route(waypoints, input.avoidHighways);
  }

  const detours = new Map(
    car.passengers.map((p, i) => [p, car.riderDetourS[i]] as const),
  );
  let clock = input.departAt.getTime();
  let distance = 0;
  const stops: Stop[] = items.map((item, i) => {
    let legS = 0;
    if (i > 0 && waypointOf[i] !== waypointOf[i - 1]) {
      const leg = routed.legs[waypointOf[i] - 1];
      legS = leg.durationS;
      distance += leg.distanceM;
      // Time spent at the stop just left, except at the start.
      clock += (waypointOf[i - 1] > 0 ? input.dwellS : 0) * 1000 + legS * 1000;
    }
    const detour =
      item.type === "pickup" || item.type === "dropoff"
        ? Math.round(detours.get(item.person) ?? 0)
        : 0;
    const stop: Stop = {
      type: item.type,
      user_id: participants[item.person].userId,
      label: item.point.label,
      latitude: item.point.latitude,
      longitude: item.point.longitude,
      eta: new Date(clock).toISOString(),
      leg_duration_s: Math.round(legS),
      detour_delta_s: detour,
      location_source: item.point.source,
      fix_age_s: item.point.fixAgeS,
    };
    if (item.type === "destination") {
      stop.passenger_ids = arrivals.map((p) => participants[p].userId);
    }
    return stop;
  });

  // The link goes through each distinct place once, between the start and the end.
  const through = waypoints.slice(1, waypoints.length - 1);
  const start = waypoints[0];
  const end = waypoints[waypoints.length - 1];
  const maps = googleMapsUrl(
    start,
    through,
    end,
    undefined,
    input.avoidHighways,
  );

  return {
    route: {
      driver_id: participants[driver].userId,
      seats_used: car.passengers.length,
      seats_total: people[driver].seats,
      total_duration_s: Math.round((clock - input.departAt.getTime()) / 1000),
      total_distance_m: Math.round(distance),
      direct_duration_s: Math.round(
        input.matrixDurations[people[driver].origin][endNode],
      ),
      polyline: routed.polyline6,
      polyline_precision: 6,
      google_maps_url: maps.url,
      stops,
    },
    estimated: routed.source === "estimate",
    mapsDropped: maps.dropped,
  };
}
