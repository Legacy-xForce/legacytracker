import { num, time } from './coerce';
import { metersBetween, type LatLng } from './geo';

/** Which way the group travels: everyone to the place, or everyone from it to their own home. */
export type RideDirection = 'to_place' | 'from_place';

/** `fastest_total` is the least combined driving; `balanced_detours` also keeps the longest ride short. */
export type RideMode = 'fastest_total' | 'balanced_detours';

/** Where a person starts or ends. `live` and `home` are worked out by the server. */
export type RideLocation =
    | { source: 'live' }
    | { source: 'home' }
    | { source: 'place' }
    | { source: 'checkpoint'; checkpoint_id: string }
    | { source: 'custom'; latitude: number; longitude: number; label?: string };

export interface RideParticipant {
    user_id: string;
    manual_name?: string;
    role: 'driver' | 'passenger';
    /** Seats besides the driver's own; drivers only. */
    passenger_seats?: number;
    driver_required?: boolean;
    /** Passengers only: ride in this driver's car. */
    preferred_driver_id?: string;
    origin?: RideLocation;
    destination?: RideLocation;
}

/** What `POST /api/v1/rides/optimize` takes. */
export interface RideRequest {
    trip: {
        direction: RideDirection;
        place: { checkpoint_id: string } | { latitude: number; longitude: number; label: string };
        depart_at?: string;
    };
    mode: RideMode;
    avoid_highways?: boolean;
    /** Ask phones with an old position for a fresh one first (slower). */
    refresh_stale?: boolean;
    participants: RideParticipant[];
}

export interface RideSetup extends Omit<RideRequest, 'trip'> {
    trip: Omit<RideRequest['trip'], 'place'> & { place: RideRequest['trip']['place'] | null };
}

export interface SavedRideSummary {
    id: string;
    name: string;
}

export interface SavedRide extends SavedRideSummary {
    setup: RideSetup;
}

export type RideStopType = 'start' | 'pickup' | 'dropoff' | 'destination';
export type RideSource = 'live' | 'home' | 'custom' | 'checkpoint' | 'place';

export interface RideStop {
    type: RideStopType;
    userId: string;
    label: string;
    position: LatLng;
    /** Epoch ms. */
    eta: number;
    legDurationS: number;
    /**
     * Seconds the car's trip grows because of this rider. A rider's pickup and dropoff carry the
     * same number: say it once, never add them up.
     */
    detourDeltaS: number;
    source: RideSource;
    /** Live positions only: seconds since the phone last gave a sign of life. */
    fixAgeS: number | null;
    /** On the `destination` stop: the riders who get out where the route ends. */
    passengerIds: string[];
}

export interface RideCar {
    driverId: string;
    seatsUsed: number;
    seatsTotal: number;
    totalDurationS: number;
    totalDistanceM: number;
    /** What the driver would drive alone from their start to their end. */
    directDurationS: number;
    /** The road, decoded from the server's polyline. */
    line: LatLng[];
    googleMapsUrl: string;
    stops: RideStop[];
}

export interface RideWarning {
    code: string;
    message: string;
    userId: string | null;
}

export interface RidePlan {
    direction: RideDirection;
    mode: RideMode;
    /** Epoch ms. */
    departAt: number;
    placeLabel: string;
    /** False when the search ran out of time: a good plan, maybe not the best. */
    optimal: boolean;
    /** True when the times are straight-line guesses (no road network). */
    estimated: boolean;
    cars: RideCar[];
    warnings: RideWarning[];
}

export interface RideMapPerson {
    id: string;
    name: string;
    position: LatLng;
    carIndex: number;
    planned: boolean;
}

export function carIndexOf(plan: RidePlan | null, id: string): number {
    const cars = plan?.cars ?? [];
    const driverIndex = cars.findIndex((car) => car.driverId === id);
    if (driverIndex >= 0) return driverIndex;
    return cars.findIndex((car) =>
        car.stops.some((stop) => (stop.type !== 'start' && stop.userId === id) || stop.passengerIds.includes(id))
    );
}

/**
 * The theme tokens the cars are drawn in, in order (a plan has at most a handful). Tokens rather
 * than colours, so every theme reads; the map reads them with `themeColor`, the panel as CSS.
 */
export const CAR_COLOR_TOKENS = ['primary', 'paused', 'online', 'arrival', 'beam', 'ride-pink'] as const;

export function carColorToken(index: number): (typeof CAR_COLOR_TOKENS)[number] {
    return CAR_COLOR_TOKENS[index % CAR_COLOR_TOKENS.length];
}

/** A key that changes when the cars' stops move, so the camera refits for a new route only. */
export function planGeometryKey(plan: RidePlan): string {
    return plan.cars
        .map((car) =>
            car.stops.map((stop) => `${stop.position.lat.toFixed(5)},${stop.position.lng.toFixed(5)}`).join('|')
        )
        .join('/');
}

/** Stops this close count as the same place (two riders in one building, everyone at the start). */
const SAME_PLACE_M = 30;

/**
 * A car's stops as timeline rows: consecutive pickups (or consecutive dropoffs) at one place are one
 * row, because they happen together. On a return trip everyone is collected where the group is.
 */
export function groupStops(stops: RideStop[]): RideStop[][] {
    const groups: RideStop[][] = [];
    for (const stop of stops) {
        const last = groups[groups.length - 1];
        const head = last?.[0];
        const together =
            head !== undefined &&
            (stop.type === 'pickup' || stop.type === 'dropoff') &&
            head.type === stop.type &&
            metersBetween(head.position, stop.position) <= SAME_PLACE_M;
        if (together) last.push(stop);
        else groups.push([stop]);
    }
    return groups;
}

/** Minutes the riders add to a driver's own trip (never negative). */
export function extraMinutes(car: RideCar): number {
    const extra = car.totalDurationS - car.directDurationS;
    return extra <= 0 ? 0 : Math.round(extra / 60);
}

export function totalDurationS(plan: RidePlan): number {
    return plan.cars.reduce((sum, car) => sum + car.totalDurationS, 0);
}

export function longestDurationS(plan: RidePlan): number {
    return plan.cars.reduce((longest, car) => Math.max(longest, car.totalDurationS), 0);
}

/**
 * Decodes an encoded polyline: OSRM's `polyline6` (precision 6, the default here) or Google's
 * (precision 5). Throws on a truncated string.
 */
export function decodePolyline(encoded: string, precision = 6): LatLng[] {
    const factor = 10 ** precision;
    const points: LatLng[] = [];
    let index = 0;
    let lat = 0;
    let lng = 0;

    const next = (): number => {
        let result = 0;
        let shift = 0;
        let byte: number;
        do {
            if (index >= encoded.length) throw new Error('Truncated polyline');
            byte = encoded.charCodeAt(index++) - 63;
            result |= (byte & 0x1f) << shift;
            shift += 5;
        } while (byte >= 0x20);
        return result & 1 ? ~(result >> 1) : result >> 1;
    };

    while (index < encoded.length) {
        lat += next();
        lng += next();
        points.push({ lat: lat / factor, lng: lng / factor });
    }
    return points;
}

const STOP_TYPES: RideStopType[] = ['start', 'pickup', 'dropoff', 'destination'];
const SOURCES: RideSource[] = ['live', 'home', 'custom', 'checkpoint', 'place'];

function record(value: unknown): Record<string, unknown> {
    if (typeof value !== 'object' || value === null) throw new Error('Not an object');
    return value as Record<string, unknown>;
}

function text(value: unknown): string {
    if (typeof value !== 'string') throw new Error('Not a string');
    return value;
}

function whole(value: unknown): number {
    const parsed = num(value);
    if (parsed === null) throw new Error('Not a number');
    return Math.round(parsed);
}

function parseStop(raw: unknown): RideStop {
    const stop = record(raw);
    const lat = num(stop.latitude);
    const lng = num(stop.longitude);
    const eta = time(stop.eta);
    if (lat === null || lng === null || eta === null) throw new Error('Bad stop');
    const type = STOP_TYPES.find((candidate) => candidate === stop.type) ?? 'dropoff';
    const source = SOURCES.find((candidate) => candidate === stop.location_source) ?? 'custom';
    const fixAge = num(stop.fix_age_s);
    return {
        type,
        userId: text(stop.user_id),
        label: text(stop.label),
        position: { lat, lng },
        eta,
        legDurationS: whole(stop.leg_duration_s),
        detourDeltaS: whole(stop.detour_delta_s),
        source,
        fixAgeS: fixAge === null ? null : Math.round(fixAge),
        passengerIds: Array.isArray(stop.passenger_ids)
            ? stop.passenger_ids.filter((id): id is string => typeof id === 'string')
            : []
    };
}

function parseCar(raw: unknown): RideCar {
    const car = record(raw);
    if (!Array.isArray(car.stops)) throw new Error('Bad car');
    return {
        driverId: text(car.driver_id),
        seatsUsed: whole(car.seats_used),
        seatsTotal: whole(car.seats_total),
        totalDurationS: whole(car.total_duration_s),
        totalDistanceM: whole(car.total_distance_m),
        directDurationS: whole(car.direct_duration_s),
        line: decodePolyline(text(car.polyline), num(car.polyline_precision) ?? 6),
        googleMapsUrl: text(car.google_maps_url),
        stops: car.stops.map(parseStop)
    };
}

/** Reads the server's plan. Throws when it is not one: the caller reports "a plan this page cannot read". */
export function parseRidePlan(body: unknown): RidePlan {
    const plan = record(body);
    if (!Array.isArray(plan.routes)) throw new Error('Bad plan');
    const departAt = time(plan.depart_at);
    if (departAt === null) throw new Error('Bad plan');
    const place = typeof plan.place === 'object' && plan.place !== null ? (plan.place as Record<string, unknown>) : {};
    const warnings = Array.isArray(plan.warnings) ? plan.warnings : [];
    return {
        direction: plan.direction === 'from_place' ? 'from_place' : 'to_place',
        mode: plan.mode === 'balanced_detours' ? 'balanced_detours' : 'fastest_total',
        departAt,
        placeLabel: typeof place.label === 'string' ? place.label : '',
        optimal: plan.optimal !== false,
        estimated: plan.routing === 'estimate',
        cars: plan.routes.map(parseCar),
        warnings: warnings.flatMap((raw): RideWarning[] => {
            if (typeof raw !== 'object' || raw === null) return [];
            const warning = raw as Record<string, unknown>;
            if (typeof warning.code !== 'string') return [];
            return [
                {
                    code: warning.code,
                    message: typeof warning.message === 'string' ? warning.message : '',
                    userId: typeof warning.user_id === 'string' ? warning.user_id : null
                }
            ];
        })
    };
}
