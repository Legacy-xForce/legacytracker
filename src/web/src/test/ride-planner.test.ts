import { DOMWrapper, flushPromises, mount, type VueWrapper } from '@vue/test-utils';
import { createPinia, setActivePinia } from 'pinia';
import { afterEach, beforeEach, describe, expect, it, vi } from 'vitest';
import RidePlanner from '../components/travel/RidePlanner.vue';
import { pictureUrl } from '../lib/avatars';
import type { Peer } from '../lib/peers';
import { parseCheckpoints, useCheckpointsStore } from '../stores/checkpoints';
import { usePeersStore } from '../stores/peers';
import { DEBOUNCE_MS, useRidesStore } from '../stores/rides';
import { jsonResponse, startSession } from './helpers';

const ME = 'u';
const rawCheckpoint = (id: string, name: string) => ({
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

function encode(points: Array<[number, number]>): string {
    let lastLat = 0;
    let lastLng = 0;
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
            const y = Math.round(lat * 1e6);
            const x = Math.round(lng * 1e6);
            const text = write(y - lastLat) + write(x - lastLng);
            lastLat = y;
            lastLng = x;
            return text;
        })
        .join('');
}

const stop = (over: Record<string, unknown>) => ({
    type: 'pickup',
    user_id: 'b',
    label: 'Bea home',
    latitude: 43.7,
    longitude: 10.4,
    eta: '2026-12-15T08:10:00.000Z',
    leg_duration_s: 600,
    detour_delta_s: 240,
    location_source: 'live',
    ...over
});

let mapsUrl = 'https://www.google.com/maps/dir/?api=1&origin=x';
let planWarnings: unknown[] = [];

const planBody = () => ({
    direction: 'to_place',
    mode: 'fastest_total',
    depart_at: '2026-12-15T08:00:00.000Z',
    place: { label: 'Lakeside Cabin' },
    optimal: true,
    routing: 'osrm',
    routes: [
        {
            driver_id: ME,
            seats_used: 1,
            seats_total: 3,
            total_duration_s: 1500,
            total_distance_m: 21000,
            direct_duration_s: 1200,
            polyline: encode([
                [43.7, 10.4],
                [43.8, 10.5]
            ]),
            google_maps_url: mapsUrl,
            stops: [
                stop({ type: 'start', user_id: ME, label: 'Ada home', detour_delta_s: 0 }),
                stop({}),
                stop({ type: 'dropoff', label: 'Lakeside Cabin' }),
                stop({ type: 'destination', user_id: ME, label: 'Lakeside Cabin', passenger_ids: ['b'] })
            ]
        }
    ],
    warnings: planWarnings
});

let fetchMock: ReturnType<typeof vi.fn>;
let optimizeBodies: Array<Record<string, unknown>>;
let optimizeAnswer: () => Promise<Response>;
let wrapper: VueWrapper;

async function mountPlanner(...others: Peer[]) {
    usePeersStore().peers = new Map([peer(ME, 'Ada'), ...others].map((p) => [p.id, p]));
    useCheckpointsStore().checkpoints = parseCheckpoints({
        checkpoints: [rawCheckpoint('cabin', 'Lakeside Cabin'), rawCheckpoint('home1', 'Bea home')]
    });
    wrapper = mount(RidePlanner, { attachTo: document.body });
    await flushPromises();
}

async function settle() {
    await vi.advanceTimersByTimeAsync(DEBOUNCE_MS + 10);
    await flushPromises();
}

function dialog() {
    return new DOMWrapper(document.body).findAll('[role="dialog"]').at(-1)!;
}

async function chooseLocation(side: 'origin' | 'destination', value: string) {
    await dialog().get(`[data-edit-location="${side}"]`).trigger('click');
    await dialog().get(`[data-location-choice="${value}"]`).trigger('click');
}

async function choosePlace() {
    await wrapper.get('[data-open-place]').trigger('click');
    await dialog().get('[data-place="cabin"]').trigger('click');
}

async function addPeople(...people: string[]) {
    await wrapper.get('[data-open-add]').trigger('click');
    for (const id of people) await dialog().get(`[data-add-member="${id}"]`).trigger('click');
    await dialog().get('[data-add-confirm]').trigger('click');
}

async function editPerson(id: string) {
    await wrapper.get(`[data-edit-member="${id}"]`).trigger('click');
}

async function setRole(id: string, role: 'driver' | 'passenger') {
    await editPerson(id);
    await dialog().get(`[data-role="${role}"]`).trigger('click');
    await dialog().get('[data-close-person]').trigger('click');
}

beforeEach(async () => {
    localStorage.clear();
    setActivePinia(createPinia());
    fetchMock = vi.fn();
    vi.stubGlobal('fetch', fetchMock);
    await startSession();
    optimizeBodies = [];
    mapsUrl = 'https://www.google.com/maps/dir/?api=1&origin=x';
    planWarnings = [];
    optimizeAnswer = async () => jsonResponse(planBody());
    fetchMock.mockImplementation(async (url: string, init?: RequestInit) => {
        const path = new URL(String(url)).pathname;
        if (path === '/api/v1/rides/optimize') {
            optimizeBodies.push(JSON.parse(String(init?.body)));
            return optimizeAnswer();
        }
        if (path === '/api/v1/profile') return jsonResponse({ id: ME, name: 'Ada', home_checkpoint_id: null });
        return jsonResponse({
            checkpoints: [rawCheckpoint('cabin', 'Lakeside Cabin'), rawCheckpoint('home1', 'Bea home')]
        });
    });
    vi.useFakeTimers();
});

afterEach(() => {
    wrapper?.unmount();
    vi.useRealTimers();
    vi.unstubAllGlobals();
});

describe('ride planner panel', () => {
    it('saves a named draft, reopens it after remounting and updates the same trip', async () => {
        await mountPlanner(peer('b', 'Bea'));
        await addPeople('b');
        await wrapper.get('[role="switch"][aria-label="Avoid highways"]').trigger('click');
        const accountFetch = fetchMock.getMockImplementation() as typeof fetch;
        let stored: { id: string; name: string; setup: unknown } | undefined;
        fetchMock.mockImplementation(async (url: string, init?: RequestInit) => {
            const path = new URL(url).pathname;
            if (path === '/api/v1/rides/saved' && init?.method === 'POST') {
                stored = { id: 'trip-1', ...JSON.parse(String(init.body)) };
                return jsonResponse({ id: stored!.id, name: stored!.name }, 201);
            }
            if (path === '/api/v1/rides/saved') {
                return jsonResponse({ trips: [{ id: stored!.id, name: stored!.name }] });
            }
            if (path === '/api/v1/rides/saved/trip-1') {
                if (init?.method === 'PUT') {
                    stored = { id: 'trip-1', ...JSON.parse(String(init.body)) };
                }
                return jsonResponse(stored);
            }
            return accountFetch(url, init);
        });
        const clickButton = async (label: string, container: VueWrapper | DOMWrapper<Element> = wrapper) => {
            await container
                .findAll('button')
                .find((button) => button.text() === label)!
                .trigger('click');
            await flushPromises();
        };

        await clickButton('Save trip');
        await dialog().get('input').setValue('Weekend away');
        await dialog().get('form').trigger('submit');
        await flushPromises();
        expect(stored?.setup).toMatchObject({
            trip: { place: null },
            avoid_highways: true,
            participants: [
                { user_id: ME, role: 'driver' },
                { user_id: 'b', role: 'passenger' }
            ]
        });

        wrapper.unmount();
        await mountPlanner(peer('b', 'Bea'));
        expect(useRidesStore().members).toHaveLength(1);
        await clickButton('Saved trips');
        await clickButton('Weekend away', dialog());
        expect(useRidesStore().members.map((member) => member.id)).toEqual([ME, 'b']);
        expect(useRidesStore().avoidHighways).toBe(true);
        expect(wrapper.text()).toContain('Weekend away');

        await clickButton('Save trip');
        await dialog().get('input').setValue('Sunday drive');
        await dialog().get('form').trigger('submit');
        await flushPromises();
        expect(stored?.name).toBe('Sunday drive');
        expect(fetchMock.mock.calls.some(([url, init]) => url.endsWith('/trip-1') && init?.method === 'PUT')).toBe(
            true
        );
    });

    it('sends the avoid highways setting when changed', async () => {
        await mountPlanner(peer('b', 'Bea'));
        await choosePlace();
        await addPeople('b');
        await settle();
        await wrapper.get('[role="switch"][aria-label="Avoid highways"]').trigger('click');
        await settle();
        expect(optimizeBodies.at(-1)?.avoid_highways).toBe(true);
    });

    it('lets a driver require their car and sends the choice to the planner', async () => {
        await mountPlanner(peer('b', 'Bea'));
        await choosePlace();
        await addPeople('b');
        await settle();
        await wrapper.get(`[data-edit-member="${ME}"]`).trigger('click');
        const toggle = dialog().get('[role="switch"][aria-label="Car always needed"]');
        expect(toggle.attributes('aria-checked')).toBe('false');
        await toggle.trigger('click');
        expect(toggle.attributes('aria-checked')).toBe('true');
        await settle();
        expect(optimizeBodies.at(-1)?.participants).toContainEqual(
            expect.objectContaining({ user_id: ME, driver_required: true })
        );
    });

    it('starts with you as the driver and asks for a place', async () => {
        await mountPlanner(peer('b', 'Bea'));
        expect(wrapper.findAll('[data-member]')).toHaveLength(1);
        expect(wrapper.find('[data-member]').text()).toContain('You');
        expect(wrapper.find('[data-missing]').text()).toBe('Pick where everyone is going.');
        await wrapper.findAll('[data-ride-planner] ol button')[0].trigger('click');
        expect(dialog().text()).toContain('Where is everyone going?');
        const options = dialog().findAll('[data-place]');
        expect(options.map((option) => option.attributes('data-place'))).toEqual(['home1', 'cabin']);
        expect(options[0].text()).toContain('Bea home');
        expect(options[1].text()).toContain('Lakeside Cabin');
    });

    it('plans once there is a place and a rider, and shows the cars', async () => {
        await mountPlanner(peer('b', 'Bea'));
        await choosePlace();
        await addPeople('b');
        expect(wrapper.findAll('[data-member]')).toHaveLength(2);
        await settle();
        expect(optimizeBodies).toHaveLength(1);

        const car = wrapper.find(`[data-car="${ME}"]`);
        expect(car.text()).toContain('Your car');
        expect(car.text()).toContain('1 of 3 seats');
        expect(car.text()).toContain('+5 min for riders');
        const lines = car.findAll('ol li').map((li) => li.text().replace(/\s+/g, ' '));
        expect(lines[0]).toMatch(/Start.*Live position/);
        expect(lines[1]).toMatch(/Pick up Bea.*Live position · \+4 min/);
        expect(lines[2]).toMatch(/Drop off Bea.*Live position/);
        expect(lines[3]).toMatch(/Arrive.*Lakeside Cabin · with Bea/);
        expect(wrapper.find('[data-missing]').exists()).toBe(false);
    });

    it('stacks rider profile photos at grouped pickup and drop-off stops', async () => {
        const bea = '2aa5aa19-3bd7-4e8f-a227-87ba83a103c0';
        const cy = 'e339ea3c-2861-401b-8a30-d8b514ed46b8';
        vi.stubGlobal(
            'Image',
            class {
                onload: (() => void) | null = null;
                set src(_url: string) {
                    void Promise.resolve().then(() => this.onload?.());
                }
            }
        );
        optimizeAnswer = async () => {
            const result = planBody();
            const car = result.routes[0];
            car.stops = [
                car.stops[0],
                stop({ user_id: bea }),
                stop({ user_id: cy, detour_delta_s: 0 }),
                stop({ type: 'dropoff', user_id: bea }),
                stop({ type: 'dropoff', user_id: cy }),
                car.stops[3]
            ];
            return jsonResponse(result);
        };
        await mountPlanner(peer(bea, 'Bea'), peer(cy, 'Cy'));
        await choosePlace();
        await addPeople(bea, cy);
        await settle();

        const rows = wrapper.get(`[data-car="${ME}"]`).findAll('ol li');
        expect(rows).toHaveLength(4);
        for (const row of rows.slice(1, 3)) {
            const photos = row.findAll('[data-stop-avatar]');
            expect(photos.map((avatar) => avatar.get('img').attributes('src'))).toEqual([
                pictureUrl(bea),
                pictureUrl(cy)
            ]);
            expect(photos[1].attributes('style')).toContain('top: 10px');
        }
        expect(rows[0].find('[data-stop-avatar]').exists()).toBe(false);
        expect(rows[3].find('[data-stop-avatar]').exists()).toBe(false);
    });

    it('hides and solos routes independently of trip optimization', async () => {
        optimizeAnswer = async () => {
            const result = planBody();
            result.routes.push({ ...result.routes[0], driver_id: 'b' });
            return jsonResponse(result);
        };
        await mountPlanner(peer('b', 'Bea'));
        await choosePlace();
        await addPeople('b');
        await settle();
        const rides = useRidesStore();
        const original = rides.plan;
        await wrapper.get('[data-toggle-route="b"]').trigger('click');
        expect(rides.visibleRoutes).toEqual(new Set([ME]));
        await wrapper.get('[data-solo-route="b"]').trigger('click');
        expect(rides.visibleRoutes).toEqual(new Set(['b']));
        await wrapper.get('[data-solo-route="b"]').trigger('click');
        expect(rides.visibleRoutes).toEqual(new Set([ME]));
        await wrapper.get('[data-show-all-routes]').trigger('click');
        expect(rides.visibleRoutes).toBeNull();
        expect(rides.plan).toBe(original);
        expect(optimizeBodies).toHaveLength(1);
    });

    it('changes seats, role and mode, each asking again', async () => {
        await mountPlanner(peer('b', 'Bea'));
        await choosePlace();
        await addPeople('b');
        await settle();
        expect(wrapper.find('[data-mode]').exists()).toBe(false);
        await wrapper.find('[data-seats-up]').trigger('click');
        await setRole('b', 'driver');
        await settle();
        expect(wrapper.get('[data-mode="fastest_total"]').attributes('aria-pressed')).toBe('true');
        await wrapper.get('[data-mode="balanced_detours"]').trigger('click');
        expect(wrapper.get('[data-mode="balanced_detours"]').attributes('aria-pressed')).toBe('true');
        await settle();
        expect(optimizeBodies).toHaveLength(3);
        expect(optimizeBodies[2]).toMatchObject({
            mode: 'balanced_detours',
            participants: [{ user_id: ME, passenger_seats: 4 }, { user_id: 'b' }]
        });
        await setRole('b', 'passenger');
        await setRole(ME, 'passenger');
        // No driver left: nothing to ask, and the panel says why.
        expect(wrapper.find('[data-missing]').text()).toContain('has to drive');
    });

    it('lets a rider be locked to a car once there are two', async () => {
        await mountPlanner(peer('b', 'Bea'), peer('c', 'Cy'));
        await choosePlace();
        await addPeople('b', 'c');
        await editPerson('c');
        expect(dialog().findAll('[data-car-option]')).toHaveLength(2);
        await dialog().get('[data-close-person]').trigger('click');
        await setRole('b', 'driver');
        await editPerson('c');
        await dialog().get('[data-car-option="b"]').trigger('click');
        await settle();
        expect(optimizeBodies.at(-1)?.participants).toContainEqual({
            user_id: 'c',
            role: 'passenger',
            preferred_driver_id: 'b'
        });
    });

    it('goes back home: new labels, and a blocker for whoever has no home', async () => {
        await mountPlanner(peer('b', 'Bea', { homeCheckpointId: 'home1' }));
        await choosePlace();
        await addPeople('b');
        await settle();
        await wrapper.find('[data-direction="from_place"]').trigger('click');
        expect(wrapper.text()).toContain('Leaving from');
        expect(wrapper.find('[data-blockers]').text()).toContain('You have no home set. Choose where to drop you off.');
        // Your own drop-off can be a place instead.
        await wrapper.get('[data-fix-member]').trigger('click');
        await chooseLocation('destination', 'cp:home1');
        expect(wrapper.find('[data-blockers]').exists()).toBe(false);
        await settle();
        expect(optimizeBodies.at(-1)).toMatchObject({
            trip: { direction: 'from_place' },
            participants: [
                { user_id: ME, destination: { source: 'checkpoint', checkpoint_id: 'home1' } },
                { user_id: 'b' }
            ]
        });
    });

    it('picks someone up from home when they hide their location', async () => {
        await mountPlanner(
            peer('b', 'Bea', { sharing: false, homeCheckpointId: 'home1', latitude: null, longitude: null })
        );
        await choosePlace();
        await addPeople('b');
        await editPerson('b');
        expect(dialog().get('[data-edit-location="origin"]').text()).toContain('Bea home');
        await settle();
        expect(optimizeBodies[0].participants).toContainEqual({
            user_id: 'b',
            role: 'passenger',
            origin: { source: 'home' }
        });
    });

    it('places assigned riders at their home center or their shared position as they move', async () => {
        await mountPlanner(peer('b', 'Bea', { homeCheckpointId: 'home1', latitude: 43.7002 }));
        await choosePlace();
        await addPeople('b');
        await settle();
        const rides = useRidesStore();
        const marker = () => rides.mapPeople.find(({ id }) => id === 'b');
        expect(marker()).toMatchObject({ carIndex: 0, position: { lat: 43.7, lng: 10.4 }, planned: false });

        const peers = usePeersStore();
        peers.peers = new Map(peers.peers).set('b', peer('b', 'Bea', { homeCheckpointId: 'home1', latitude: 43.75 }));
        expect(marker()).toMatchObject({ carIndex: 0, position: { lat: 43.75, lng: 10.4 }, planned: false });
        expect(optimizeBodies).toHaveLength(1);
    });

    it('removes someone, but never you', async () => {
        await mountPlanner(peer('b', 'Bea'));
        await addPeople('b');
        await editPerson(ME);
        expect(dialog().find('[data-remove]').exists()).toBe(false);
        await dialog().get('[data-close-person]').trigger('click');
        await editPerson('b');
        await dialog().get('[data-remove]').trigger('click');
        expect(wrapper.findAll('[data-member]')).toHaveLength(1);
    });

    it('sets a past clock time for tomorrow and goes back to leaving now', async () => {
        vi.setSystemTime(new Date(2030, 0, 2, 8));
        await mountPlanner(peer('b', 'Bea'));
        expect(wrapper.find('[data-leave-now]').exists()).toBe(false);
        await wrapper.get('[data-open-depart]').trigger('click');
        await dialog().get('[data-time-hour="7"]').trigger('click');
        await dialog().get('[data-time-minute="30"]').trigger('click');
        expect(useRidesStore().departAt).toBeNull();
        await dialog().get('form').trigger('submit');
        expect(useRidesStore().departAt).toBe(new Date(2030, 0, 3, 7, 30).getTime());
        await wrapper.find('[data-leave-now]').trigger('click');
        expect(useRidesStore().departAt).toBeNull();
    });

    it('links each car to Google Maps, only over https', async () => {
        await mountPlanner(peer('b', 'Bea'));
        await choosePlace();
        await addPeople('b');
        await settle();
        const link = wrapper.find('[data-open-maps]');
        expect(link.attributes('href')).toBe(mapsUrl);
        expect(link.attributes('target')).toBe('_blank');
        expect(link.attributes('rel')).toContain('noopener');

        mapsUrl = 'javascript:alert(1)';
        useRidesStore().retry();
        await settle();
        expect(wrapper.find('[data-open-maps]').exists()).toBe(false);
    });

    it('copies the link', async () => {
        const writeText = vi.fn().mockResolvedValue(undefined);
        vi.stubGlobal('navigator', { ...navigator, clipboard: { writeText } });
        await mountPlanner(peer('b', 'Bea'));
        await choosePlace();
        await addPeople('b');
        await settle();
        await wrapper.find('[data-copy-link]').trigger('click');
        expect(writeText).toHaveBeenCalledWith(mapsUrl);
    });

    it('explains a warning and offers fresh positions for an old one', async () => {
        planWarnings = [{ code: 'stale_gps_location', message: 'old', user_id: 'b' }];
        await mountPlanner(peer('b', 'Bea'));
        await choosePlace();
        await addPeople('b');
        await settle();
        expect(wrapper.find('[data-warnings]').text()).toContain("Bea's position is old");
        planWarnings = [];
        await wrapper.find('[data-refresh-positions]').trigger('click');
        await flushPromises();
        expect(optimizeBodies.at(-1)).toMatchObject({ refresh_stale: true });
        expect(wrapper.find('[data-refresh-positions]').exists()).toBe(false);
    });

    it('says why there is no plan, with names, and keeps the squad', async () => {
        optimizeAnswer = async () =>
            jsonResponse({ error: 'no_feasible_plan', warnings: [{ code: 'insufficient_seats' }] }, 422);
        await mountPlanner(peer('b', 'Bea'));
        await choosePlace();
        await addPeople('b');
        await settle();
        expect(wrapper.find('[role="alert"]').text()).toContain('not enough seats');
        expect(wrapper.findAll('[data-member]')).toHaveLength(2);
        optimizeAnswer = async () => jsonResponse(planBody());
        await wrapper.find('[role="alert"] button').trigger('click');
        await flushPromises();
        expect(wrapper.find('[role="alert"]').exists()).toBe(false);
        expect(wrapper.find(`[data-car="${ME}"]`).exists()).toBe(true);
    });

    it('forgets the squad when it is closed', async () => {
        await mountPlanner(peer('b', 'Bea'));
        await addPeople('b');
        wrapper.unmount();
        expect(useRidesStore().members).toEqual([]);
    });
});
