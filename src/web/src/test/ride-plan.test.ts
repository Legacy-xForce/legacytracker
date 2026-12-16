import { createPinia, setActivePinia } from 'pinia';
import { afterEach, beforeEach, describe, expect, it, vi } from 'vitest';
import { optimizeRide, RideRefusal } from '../api/rides';
import { ApiError } from '../api/tracker';
import {
    decodePolyline,
    extraMinutes,
    groupStops,
    longestDurationS,
    parseRidePlan,
    totalDurationS
} from '../lib/ride-plan';
import type { RideRequest } from '../lib/ride-plan';
import { jsonResponse, startSession } from './helpers';

/** Encodes like OSRM does, so the decoder is checked against an independent writer. */
function encode(points: Array<[number, number]>, precision = 6): string {
    const factor = 10 ** precision;
    let previousLat = 0;
    let previousLng = 0;
    const write = (value: number) => {
        let rest = value < 0 ? ~(value << 1) : value << 1;
        let out = '';
        while (rest >= 0x20) {
            out += String.fromCharCode((0x20 | (rest & 0x1f)) + 63);
            rest >>= 5;
        }
        return out + String.fromCharCode(rest + 63);
    };
    return points
        .map(([lat, lng]) => {
            const y = Math.round(lat * factor);
            const x = Math.round(lng * factor);
            const text = write(y - previousLat) + write(x - previousLng);
            previousLat = y;
            previousLng = x;
            return text;
        })
        .join('');
}

const stop = (over: Record<string, unknown> = {}) => ({
    type: 'pickup',
    user_id: 'b',
    label: 'Bea',
    latitude: 43.7,
    longitude: 10.4,
    eta: '2026-12-15T08:10:00.000Z',
    leg_duration_s: 600,
    detour_delta_s: 240,
    location_source: 'live',
    fix_age_s: 30,
    ...over
});

const rawPlan = (over: Record<string, unknown> = {}) => ({
    direction: 'to_place',
    mode: 'fastest_total',
    depart_at: '2026-12-15T08:00:00.000Z',
    place: { label: 'Lakeside Cabin' },
    optimal: true,
    routing: 'osrm',
    routes: [
        {
            driver_id: 'a',
            seats_used: 1,
            seats_total: 3,
            total_duration_s: 1500,
            total_distance_m: 21000,
            direct_duration_s: 1200,
            polyline: encode([
                [43.7, 10.4],
                [43.8, 10.5]
            ]),
            google_maps_url: 'https://www.google.com/maps/dir/?api=1',
            stops: [
                stop({ type: 'start', user_id: 'a', label: 'Ada', detour_delta_s: 0 }),
                stop(),
                stop({ type: 'destination', user_id: 'a', label: 'Lakeside Cabin', passenger_ids: ['b'] })
            ]
        }
    ],
    warnings: [{ code: 'stale_gps_location', message: 'old', user_id: 'b' }],
    ...over
});

describe('decodePolyline', () => {
    it('reads the classic precision-5 example', () => {
        const points = decodePolyline('_p~iF~ps|U_ulLnnqC_mqNvxq`@', 5);
        expect(points).toEqual([
            { lat: 38.5, lng: -120.2 },
            { lat: 40.7, lng: -120.95 },
            { lat: 43.252, lng: -126.453 }
        ]);
    });

    it('round-trips precision 6, the default, including negative moves', () => {
        const source: Array<[number, number]> = [
            [43.771234, 11.254321],
            [43.7, 11.3],
            [43.65, 11.1]
        ];
        const decoded = decodePolyline(encode(source));
        expect(decoded.map((p) => [p.lat, p.lng])).toEqual(source);
    });

    it('gives nothing for nothing', () => {
        expect(decodePolyline('')).toEqual([]);
    });

    it('refuses a truncated string rather than inventing a point', () => {
        expect(() => decodePolyline(encode([[43.7, 10.4]]).slice(0, -1))).toThrow();
    });
});

describe('parseRidePlan', () => {
    it('reads cars, stops, the road and warnings', () => {
        const plan = parseRidePlan(rawPlan());
        expect(plan).toMatchObject({
            direction: 'to_place',
            mode: 'fastest_total',
            placeLabel: 'Lakeside Cabin',
            optimal: true,
            estimated: false
        });
        expect(plan.departAt).toBe(Date.parse('2026-12-15T08:00:00.000Z'));
        const car = plan.cars[0];
        expect(car.line).toHaveLength(2);
        expect(car.stops.map((s) => s.type)).toEqual(['start', 'pickup', 'destination']);
        expect(car.stops[1]).toMatchObject({ detourDeltaS: 240, fixAgeS: 30, source: 'live' });
        expect(car.stops[2].passengerIds).toEqual(['b']);
        expect(plan.warnings).toEqual([{ code: 'stale_gps_location', message: 'old', userId: 'b' }]);
    });

    it('marks straight-line guesses as estimated', () => {
        expect(parseRidePlan(rawPlan({ routing: 'estimate' })).estimated).toBe(true);
    });

    it('honours a different polyline precision', () => {
        const body = rawPlan();
        body.routes[0].polyline = encode([[43.7, 10.4]], 5);
        (body.routes[0] as Record<string, unknown>).polyline_precision = 5;
        expect(parseRidePlan(body).cars[0].line).toEqual([{ lat: 43.7, lng: 10.4 }]);
    });

    it('refuses what is not a plan', () => {
        expect(() => parseRidePlan(null)).toThrow();
        expect(() => parseRidePlan({ routes: 'x' })).toThrow();
        expect(() => parseRidePlan(rawPlan({ depart_at: 'soon' }))).toThrow();
        const noEta = rawPlan();
        (noEta.routes[0].stops[1] as Record<string, unknown>).eta = 'later';
        expect(() => parseRidePlan(noEta)).toThrow();
    });

    it('sums and compares the cars', () => {
        const plan = parseRidePlan(rawPlan());
        expect(totalDurationS(plan)).toBe(1500);
        expect(longestDurationS(plan)).toBe(1500);
        // 300 s more than driving alone is 5 minutes.
        expect(extraMinutes(plan.cars[0])).toBe(5);
        expect(extraMinutes({ ...plan.cars[0], totalDurationS: 1000 })).toBe(0);
    });
});

describe('optimizeRide', () => {
    let fetchMock: ReturnType<typeof vi.fn>;
    const request: RideRequest = {
        trip: { direction: 'to_place', place: { checkpoint_id: 'c1' } },
        mode: 'fastest_total',
        participants: [{ user_id: 'a', role: 'driver', passenger_seats: 3 }]
    };

    beforeEach(async () => {
        localStorage.clear();
        setActivePinia(createPinia());
        fetchMock = vi.fn();
        vi.stubGlobal('fetch', fetchMock);
        await startSession();
    });
    afterEach(() => vi.unstubAllGlobals());

    function answer(body: unknown, status: number) {
        fetchMock.mockReset();
        fetchMock.mockImplementation(async () => jsonResponse(body, status));
    }

    async function refusal(): Promise<RideRefusal> {
        const error = await optimizeRide(request).catch((e: unknown) => e);
        expect(error).toBeInstanceOf(RideRefusal);
        return error as RideRefusal;
    }

    it('posts the request as JSON and reads the plan', async () => {
        answer(rawPlan(), 200);
        const plan = await optimizeRide(request);
        expect(plan.cars).toHaveLength(1);
        const [url, init] = fetchMock.mock.calls[0] as [string, RequestInit];
        expect(new URL(url).pathname).toBe('/api/v1/rides/optimize');
        expect(init.method).toBe('POST');
        expect(JSON.parse(String(init.body))).toEqual(request);
    });

    it('says so when the plan is unreadable', async () => {
        answer({ routes: 'nope' }, 200);
        await expect(optimizeRide(request)).rejects.toThrow('cannot read');
    });

    it('names who hides their location', async () => {
        answer({ error: 'not_sharing', user_ids: ['b', 'c'] }, 403);
        const error = await refusal();
        expect(error).toMatchObject({ kind: 'not_sharing', status: 403, userIds: ['b', 'c'] });
    });

    it('lists what is missing for each person', async () => {
        answer(
            { error: 'unresolvable_location', problems: [{ user_id: 'b', field: 'origin', reason: 'no_home_set' }, 7] },
            422
        );
        const error = await refusal();
        expect(error.kind).toBe('unresolvable');
        expect(error.problems).toEqual([{ userId: 'b', field: 'origin', reason: 'no_home_set' }]);
    });

    it('reports the seats and pins that make a plan impossible', async () => {
        answer({ error: 'no_feasible_plan', warnings: [{ code: 'insufficient_seats' }] }, 422);
        const error = await refusal();
        expect(error).toMatchObject({ kind: 'no_feasible_plan', warningCodes: ['insufficient_seats'] });
    });

    it('tells an unknown person or place from a bad request', async () => {
        answer({ error: 'unknown_user', user_ids: ['x'] }, 404);
        expect(await refusal()).toMatchObject({ kind: 'unknown', userIds: ['x'] });
        answer({ error: 'trip.place is required' }, 400);
        expect(await refusal()).toMatchObject({ kind: 'invalid', message: 'trip.place is required' });
    });

    it('falls back to a plain error for anything else', async () => {
        answer({}, 500);
        const error = await optimizeRide(request).catch((e: unknown) => e);
        expect(error).toBeInstanceOf(ApiError);
        expect(error).not.toBeInstanceOf(RideRefusal);
        expect((error as ApiError).message).toContain('500');
    });
});

describe('groupStops', () => {
    const at = (over: Record<string, unknown>) =>
        parseRidePlan(rawPlan({ routes: [{ ...rawPlan().routes[0], stops: [stop(over)] }] })).cars[0].stops[0];

    it('joins consecutive pickups at one place, and consecutive dropoffs', () => {
        const stops = [
            at({ type: 'start', user_id: 'a' }),
            at({ type: 'pickup', user_id: 'b' }),
            at({ type: 'pickup', user_id: 'c', latitude: 43.70005 }),
            at({ type: 'dropoff', user_id: 'b', latitude: 43.8 }),
            at({ type: 'dropoff', user_id: 'c', latitude: 43.8 }),
            at({ type: 'destination', user_id: 'a', latitude: 43.8 })
        ];
        expect(groupStops(stops).map((group) => group.map((s) => `${s.type}:${s.userId}`))).toEqual([
            ['start:a'],
            ['pickup:b', 'pickup:c'],
            ['dropoff:b', 'dropoff:c'],
            ['destination:a']
        ]);
    });

    it('keeps apart stops that are far away, of another kind, or not next to each other', () => {
        const far = [at({ user_id: 'b' }), at({ user_id: 'c', latitude: 43.71 })];
        expect(groupStops(far)).toHaveLength(2);
        const mixed = [at({ user_id: 'b' }), at({ type: 'dropoff', user_id: 'c' })];
        expect(groupStops(mixed)).toHaveLength(2);
        const apart = [at({ user_id: 'b' }), at({ user_id: 'x', latitude: 43.8 }), at({ user_id: 'c' })];
        expect(groupStops(apart)).toHaveLength(3);
    });
});
