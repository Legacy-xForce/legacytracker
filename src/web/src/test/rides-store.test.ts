import { flushPromises } from '@vue/test-utils';
import { createPinia, setActivePinia } from 'pinia';
import { afterEach, beforeEach, describe, expect, it, vi } from 'vitest';
import { RideRefusal } from '../api/rides';
import type { Peer } from '../lib/peers';
import type { RideStop } from '../lib/ride-plan';
import { DEBOUNCE_MS, DEFAULT_PASSENGER_SEATS, MAX_PASSENGER_SEATS, useRidesStore } from '../stores/rides';
import { parseCheckpoints, useCheckpointsStore } from '../stores/checkpoints';
import { usePeersStore } from '../stores/peers';
import { jsonResponse, startSession } from './helpers';

// startSession signs in as 'u'.
const ME = 'u';

const checkpoint = (id: string, name: string) => ({
    id,
    name,
    emoji: '',
    latitude: 43.7,
    longitude: 10.4,
    radius_m: 80,
    created_by: ME,
    can_edit: true
});

const peer = (id: string, name: string, over: Partial<Peer> = {}): Peer => ({
    id,
    name,
    sharing: true,
    latitude: 43.7,
    longitude: 10.4,
    speed: 0,
    heading: null,
    recordedAt: Date.now(),
    hereSince: null,
    lastSeenAt: Date.now(),
    batteryLevel: null,
    isCharging: null,
    appVersion: null,
    homeCheckpointId: null,
    trackingIssues: [],
    ...over
});

const planBody = (tag = 'a') => ({
    direction: 'to_place',
    mode: 'fastest_total',
    depart_at: '2026-12-15T08:00:00.000Z',
    place: { label: tag },
    optimal: true,
    routing: 'osrm',
    routes: [],
    warnings: []
});

let fetchMock: ReturnType<typeof vi.fn>;
let optimizeBodies: Array<Record<string, unknown>>;
let optimizeAnswer: () => Promise<Response>;

function seedPeers(...list: Peer[]) {
    usePeersStore().peers = new Map(list.map((p) => [p.id, p]));
}

/** A store with a place on offer, you as driver and the given people on the map. */
async function ready(...list: Peer[]) {
    seedPeers(peer(ME, 'Ada'), ...list);
    useCheckpointsStore().checkpoints = parseCheckpoints({
        checkpoints: [checkpoint('cabin', 'Lakeside Cabin'), checkpoint('home1', 'Bea home')]
    });
    const rides = useRidesStore();
    rides.begin();
    await flushPromises();
    return rides;
}

beforeEach(async () => {
    localStorage.clear();
    setActivePinia(createPinia());
    fetchMock = vi.fn();
    vi.stubGlobal('fetch', fetchMock);
    await startSession();
    optimizeBodies = [];
    optimizeAnswer = async () => jsonResponse(planBody());
    fetchMock.mockImplementation(async (url: string, init?: RequestInit) => {
        const path = new URL(String(url)).pathname;
        if (path === '/api/v1/rides/optimize') {
            optimizeBodies.push(JSON.parse(String(init?.body)));
            return optimizeAnswer();
        }
        if (path === '/api/v1/profile') return jsonResponse({ id: ME, name: 'Ada', home_checkpoint_id: null });
        return jsonResponse({ checkpoints: [checkpoint('cabin', 'Lakeside Cabin'), checkpoint('home1', 'Bea home')] });
    });
    vi.useFakeTimers();
});

afterEach(() => {
    vi.useRealTimers();
    vi.unstubAllGlobals();
});

async function settle() {
    await vi.advanceTimersByTimeAsync(DEBOUNCE_MS + 10);
    await flushPromises();
}

describe('squad and trip', () => {
    it('plans a searched place by coordinates and switches back to a checkpoint', async () => {
        const rides = await ready(peer('b', 'Bea'));
        rides.addMember('b');
        rides.setSearchedPlace({ label: 'A'.repeat(100), latitude: 43.1, longitude: 10.2 });
        await settle();
        expect((optimizeBodies.at(-1)?.trip as { place: unknown }).place).toEqual({
            label: 'A'.repeat(80),
            latitude: 43.1,
            longitude: 10.2
        });
        rides.setPlace('cabin');
        await settle();
        expect((optimizeBodies.at(-1)?.trip as { place: unknown }).place).toEqual({ checkpoint_id: 'cabin' });
    });

    it('prefills the outbound trip from home, then waits for a guest pickup', async () => {
        const rides = useRidesStore();
        rides.beginCalendar(
            { event: '2', leg: 'outbound' },
            {
                title: 'Dinner',
                address: 'Venue',
                point: { latitude: 43.1, longitude: 10.2 },
                participants: [
                    { id: 1, authId: ME, name: 'Ada', role: 'driver', passengerSeats: 3, driverId: null },
                    { id: -2, authId: null, name: 'Guest', role: 'passenger', passengerSeats: 0, driverId: 1 }
                ]
            },
            new Map([[ME, 'home1']])
        );
        await settle();
        expect(rides.blockers[0]?.message).toContain('Guest');
        expect(optimizeBodies).toHaveLength(0);
        rides.setOrigin('calendar:-2', { source: 'checkpoint', checkpoint_id: 'home1' });
        await settle();
        expect(optimizeBodies.at(-1)?.participants).toEqual([
            { user_id: ME, role: 'driver', passenger_seats: 3, driver_required: true, origin: { source: 'home' } },
            {
                user_id: 'calendar:-2',
                manual_name: 'Guest',
                role: 'passenger',
                preferred_driver_id: ME,
                origin: { source: 'checkpoint', checkpoint_id: 'home1' }
            }
        ]);
    });

    it('starts with you as the only driver', async () => {
        const rides = await ready();
        expect(rides.members).toHaveLength(1);
        expect(rides.members[0]).toMatchObject({ id: ME, isDriver: true, passengerSeats: DEFAULT_PASSENGER_SEATS });
        expect(rides.direction).toBe('to_place');
    });

    it('asks for nothing until a place, two people and a driver are chosen', async () => {
        const rides = await ready(peer('b', 'Bea'));
        expect(rides.canPlan).toBe(false);
        expect(rides.missing).toMatch(/where everyone is going/);
        rides.setPlace('cabin');
        expect(rides.missing).toMatch(/riding/);
        rides.addMember('b');
        expect(rides.missing).toBeNull();
        rides.setDriver(ME, false);
        expect(rides.missing).toMatch(/has to drive/);
        await settle();
        expect(optimizeBodies).toHaveLength(0);
    });

    it('keeps seats within bounds and ignores a repeat', async () => {
        const rides = await ready(peer('b', 'Bea'));
        rides.setSeats(ME, 99);
        expect(rides.members[0].passengerSeats).toBe(MAX_PASSENGER_SEATS);
        rides.setSeats(ME, -3);
        expect(rides.members[0].passengerSeats).toBe(0);
        rides.addMember('ghost');
        rides.addMember('ghost');
        expect(rides.members.filter((m) => m.id === 'ghost')).toHaveLength(1);
    });

    it('unpins riders from a driver who is removed or stops driving', async () => {
        const rides = await ready(peer('b', 'Bea'), peer('c', 'Cy'));
        rides.addMember('b', true);
        rides.addMember('c');
        rides.pinCar('c', 'b');
        expect(rides.members.find((m) => m.id === 'c')!.pinnedDriverId).toBe('b');
        rides.setDriver('b', false);
        expect(rides.members.find((m) => m.id === 'c')!.pinnedDriverId).toBeNull();
        rides.setDriver('b', true);
        rides.pinCar('c', 'b');
        rides.removeMember('b');
        expect(rides.members.find((m) => m.id === 'c')!.pinnedDriverId).toBeNull();
    });

    it('only pins to someone who drives', async () => {
        const rides = await ready(peer('b', 'Bea'), peer('c', 'Cy'));
        rides.addMember('b');
        rides.addMember('c');
        rides.pinCar('c', 'b');
        expect(rides.members.find((m) => m.id === 'c')!.pinnedDriverId).toBeNull();
    });

    it('forgets overrides when the direction flips', async () => {
        const rides = await ready(peer('b', 'Bea'));
        rides.addMember('b');
        rides.setOrigin('b', { source: 'checkpoint', checkpoint_id: 'home1' });
        rides.setDestination('b', { source: 'home' });
        rides.setDirection('from_place');
        expect(rides.members[1]).toMatchObject({ origin: null, destination: null });
    });

    it('forgets everything on reset', async () => {
        const rides = await ready(peer('b', 'Bea'));
        rides.setPlace('cabin');
        rides.addMember('b');
        rides.reset();
        expect(rides.members).toEqual([]);
        expect(rides.placeId).toBeNull();
        expect(rides.plan).toBeNull();
    });
});

describe('planning', () => {
    it('sends one request after a burst of changes', async () => {
        const rides = await ready(peer('b', 'Bea'));
        rides.setPlace('cabin');
        rides.addMember('b');
        rides.setSeats(ME, 2);
        rides.setSeats(ME, 4);
        expect(rides.loading).toBe(true);
        await settle();
        expect(optimizeBodies).toHaveLength(1);
        expect(rides.loading).toBe(false);
        expect(rides.plan?.placeLabel).toBe('a');
        expect(optimizeBodies[0]).toMatchObject({
            trip: { direction: 'to_place', place: { checkpoint_id: 'cabin' } },
            mode: 'fastest_total',
            participants: [
                { user_id: ME, role: 'driver', passenger_seats: 4 },
                { user_id: 'b', role: 'passenger' }
            ]
        });
        expect(optimizeBodies[0]).not.toHaveProperty('refresh_stale');
    });

    it('lets only the newest request land', async () => {
        const rides = await ready(peer('b', 'Bea'));
        rides.setPlace('cabin');
        rides.addMember('b');
        const gates: Array<(response: Response) => void> = [];
        optimizeAnswer = () => new Promise((resolve) => gates.push(resolve));
        await settle();
        rides.setMode('balanced_detours');
        await settle();
        expect(gates).toHaveLength(2);
        // The newer answer arrives first, the stale one after: it must not replace it.
        gates[1](jsonResponse(planBody('new')));
        await flushPromises();
        gates[0](jsonResponse(planBody('old')));
        await flushPromises();
        expect(rides.plan?.placeLabel).toBe('new');
        expect(rides.loading).toBe(false);
    });

    it('keeps the last plan on screen while the next one loads', async () => {
        const rides = await ready(peer('b', 'Bea'));
        rides.setPlace('cabin');
        rides.addMember('b');
        await settle();
        const before = rides.plan;
        expect(before).not.toBeNull();
        rides.setMode('balanced_detours');
        expect(rides.loading).toBe(true);
        expect(rides.plan).toBe(before);
    });

    it('drops the plan when a change makes it impossible to ask for', async () => {
        const rides = await ready(peer('b', 'Bea'));
        rides.setPlace('cabin');
        rides.addMember('b');
        await settle();
        expect(rides.plan).not.toBeNull();
        rides.removeMember('b');
        expect(rides.plan).toBeNull();
        expect(rides.loading).toBe(false);
        await settle();
        expect(optimizeBodies).toHaveLength(1);
    });

    it('keeps a refusal and can retry', async () => {
        const rides = await ready(peer('b', 'Bea'));
        rides.setPlace('cabin');
        rides.addMember('b');
        optimizeAnswer = async () => jsonResponse({ error: 'no_feasible_plan', warnings: [] }, 422);
        await settle();
        expect(rides.plan).toBeNull();
        expect(rides.error).toBeInstanceOf(RideRefusal);
        optimizeAnswer = async () => jsonResponse(planBody());
        await rides.retry();
        expect(rides.error).toBeNull();
        expect(rides.plan).not.toBeNull();
    });

    it('asks phones for fresh positions only when told to', async () => {
        const rides = await ready(peer('b', 'Bea'));
        rides.setPlace('cabin');
        rides.addMember('b');
        await settle();
        await rides.refreshPositions();
        expect(optimizeBodies).toHaveLength(2);
        expect(optimizeBodies[1]).toMatchObject({ refresh_stale: true });
    });

    it('sends a departure time and a pinned car', async () => {
        const rides = await ready(peer('b', 'Bea'));
        rides.setPlace('cabin');
        rides.addMember('b');
        rides.pinCar('b', ME);
        rides.setDepartAt(Date.parse('2026-12-16T07:30:00.000Z'));
        await settle();
        expect(optimizeBodies[0]).toMatchObject({
            trip: { depart_at: '2026-12-16T07:30:00.000Z' },
            participants: [{ user_id: ME }, { user_id: 'b', preferred_driver_id: ME }]
        });
    });
});

describe('homes and hidden locations', () => {
    it('blocks planning for someone who hides and has no home', async () => {
        const rides = await ready(peer('b', 'Bea', { sharing: false, latitude: null, longitude: null }));
        rides.setPlace('cabin');
        rides.addMember('b');
        expect(rides.blockers).toHaveLength(1);
        expect(rides.blockers[0].message).toBe(
            'Bea hides their location and has no home set. Choose where to pick Bea up.'
        );
        expect(rides.canPlan).toBe(false);
        await settle();
        expect(optimizeBodies).toHaveLength(0);
    });

    it('collects a hidden person from their home, and plans once it is known', async () => {
        const rides = await ready(peer('b', 'Bea', { sharing: false, latitude: null, longitude: null }));
        rides.setPlace('cabin');
        rides.addMember('b');
        expect(rides.canPlan).toBe(false);
        // Bea picks a home: the next roster message carries it.
        seedPeers(peer(ME, 'Ada'), peer('b', 'Bea', { sharing: false, homeCheckpointId: 'home1' }));
        await settle();
        expect(rides.blockers).toEqual([]);
        expect(optimizeBodies).toHaveLength(1);
        expect(optimizeBodies[0]).toMatchObject({
            participants: [{ user_id: ME }, { user_id: 'b', origin: { source: 'home' } }]
        });
    });

    it('does not move someone who shares their location', async () => {
        const rides = await ready(peer('b', 'Bea'));
        rides.setPlace('cabin');
        rides.addMember('b');
        await settle();
        expect(optimizeBodies[0].participants).toEqual([
            { user_id: ME, role: 'driver', passenger_seats: DEFAULT_PASSENGER_SEATS },
            { user_id: 'b', role: 'passenger' }
        ]);
    });

    it('needs everyone to have a home on the way back, unless dropped elsewhere', async () => {
        const rides = await ready(peer('b', 'Bea', { homeCheckpointId: 'home1' }));
        rides.setPlace('cabin');
        rides.addMember('b');
        rides.setDirection('from_place');
        expect(rides.blockers.map((b) => b.userId)).toEqual([ME]);
        expect(rides.blockers[0].message).toBe('You have no home set. Choose where to drop you off.');
        rides.setDestination(ME, { source: 'checkpoint', checkpoint_id: 'home1' });
        expect(rides.blockers).toEqual([]);
        await settle();
        expect(optimizeBodies.at(-1)).toMatchObject({
            trip: { direction: 'from_place' },
            participants: [{ user_id: ME, destination: { source: 'checkpoint', checkpoint_id: 'home1' } }, {}]
        });
    });

    it('treats your own home as the one you picked', async () => {
        const rides = await ready(peer('b', 'Bea'));
        useCheckpointsStore().homeId = 'home1';
        expect(rides.homeOf(ME)?.id).toBe('home1');
        expect(rides.homeOf('b')).toBeNull();
        // A home that was deleted is no home.
        useCheckpointsStore().homeId = 'gone';
        expect(rides.homeOf(ME)).toBeNull();
    });
});

describe('words', () => {
    it('names people, and says "you" for you', async () => {
        const rides = await ready(peer('b', 'Bea'));
        expect(rides.nameOf(ME)).toBe('You');
        expect(rides.objectOf(ME)).toBe('you');
        expect(rides.possessiveOf(ME)).toBe('Your');
        expect(rides.possessiveOf('b')).toBe("Bea's");
        expect(rides.nameOf('stranger')).toBe('Someone');
    });

    it('words a row of stops at one place, with each detour said once', async () => {
        const rides = await ready(peer('b', 'Bea'), peer('c', 'Cy'));
        const stop = (type: 'pickup' | 'dropoff', userId: string, detourDeltaS: number): RideStop => ({
            type,
            userId,
            label: 'Lakeside Cabin',
            position: { lat: 43.7, lng: 10.4 },
            eta: 0,
            legDurationS: 0,
            detourDeltaS,
            source: 'place',
            fixAgeS: null,
            passengerIds: []
        });
        expect(rides.describeStopGroup([stop('pickup', 'b', 240)])).toBe('Pick up Bea · Lakeside Cabin · +4 min');
        expect(rides.describeStopGroup([stop('pickup', 'b', 240), stop('pickup', 'c', 0)])).toBe(
            'Pick up Bea (+4 min), Cy · Lakeside Cabin'
        );
        expect(rides.describeStopGroup([stop('dropoff', 'b', 240), stop('dropoff', 'c', 0)])).toBe(
            'Drop off Bea, Cy · Lakeside Cabin'
        );
    });

    it('explains each refusal with names', async () => {
        const rides = await ready(peer('b', 'Bea'), peer('c', 'Cy'));
        const refuse = (...args: ConstructorParameters<typeof RideRefusal>) => new RideRefusal(...args);
        expect(rides.describeError(refuse('not_sharing', '', 403, ['b']))).toMatch(/^Bea hides their location/);
        expect(rides.describeError(refuse('not_sharing', '', 403, ['b', 'c']))).toMatch(/^Bea and Cy hide their/);
        expect(
            rides.describeError(
                refuse(
                    'unresolvable',
                    '',
                    422,
                    [],
                    [
                        { userId: ME, field: 'destination', reason: 'no_home_set' },
                        { userId: 'c', field: 'origin', reason: 'no_live_location' }
                    ]
                )
            )
        ).toBe('You have no home set; Cy has no known position. Choose where for them.');
        expect(rides.describeError(refuse('no_feasible_plan', '', 422, [], [], ['insufficient_seats']))).toMatch(
            /not enough seats/
        );
        expect(rides.describeError(refuse('no_feasible_plan', '', 422, [], [], ['pin_infeasible']))).toMatch(/locked/);
        expect(rides.describeError(new Error('boom'))).toBe('Something went wrong. Try again.');
    });

    it('explains warnings, fixing "you" and plurals', async () => {
        const rides = await ready(peer('b', 'Bea'));
        const warn = (code: string, userId: string | null = null) =>
            rides.describeWarning({ code, message: 'raw', userId });
        expect(warn('stale_gps_location', ME)).toMatch(/^Your position is old/);
        expect(warn('stale_gps_location', 'b')).toMatch(/^Bea's position is old/);
        expect(warn('unroutable_location', ME)).toMatch(/^You are outside/);
        expect(warn('unroutable_location', 'b')).toMatch(/^Bea is outside/);
        expect(warn('routing_estimated')).toMatch(/rough estimates/);
        expect(warn('something_new')).toBe('raw');
    });
});
