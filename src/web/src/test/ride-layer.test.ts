import { mount } from '@vue/test-utils';
import type { Map as MapboxMap } from 'mapbox-gl';
import { createPinia, setActivePinia } from 'pinia';
import { beforeAll, beforeEach, describe, expect, it } from 'vitest';
import { defineComponent, h, shallowReactive, type ShallowRef } from 'vue';
import PeersMap from '../components/PeersMap.vue';
import RideLayer from '../components/travel/RideLayer.vue';
import { useMap } from '../lib/mapContext';
import { parseRidePlan, planGeometryKey, type RideMapPerson, type RidePlan } from '../lib/ride-plan';
import { parseCheckpoints, type Checkpoint } from '../stores/checkpoints';

beforeAll(() => {
    Object.defineProperty(HTMLElement.prototype, 'clientWidth', { configurable: true, value: 800 });
    Object.defineProperty(HTMLElement.prototype, 'clientHeight', { configurable: true, value: 600 });
});
beforeEach(() => setActivePinia(createPinia()));

const CABIN: Checkpoint = parseCheckpoints({
    checkpoints: [
        { id: 'cabin', name: 'Cabin', emoji: '🏔️', latitude: 43.8, longitude: 10.5, radius_m: 80, can_edit: true }
    ]
})[0];

const stop = (type: string, userId: string, label: string, lat: number, lng: number) => ({
    type,
    user_id: userId,
    label,
    latitude: lat,
    longitude: lng,
    eta: '2026-12-15T08:10:00.000Z',
    leg_duration_s: 600,
    detour_delta_s: 0,
    location_source: 'live'
});

/** Encodes a polyline6 like OSRM does. */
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

const LINE = encode([
    [43.7, 10.4],
    [43.8, 10.5]
]);

function planOf(over: { dimmed?: boolean; drivers?: number } = {}): RidePlan {
    const cars = Array.from({ length: over.drivers ?? 1 }, (_, i) => ({
        driver_id: `d${i}`,
        seats_used: 1,
        seats_total: 3,
        total_duration_s: 1200,
        total_distance_m: 20000,
        direct_duration_s: 1000,
        polyline: LINE,
        google_maps_url: 'https://www.google.com/maps/dir/',
        stops: [
            stop('start', `d${i}`, 'Driver home', 43.7 + i * 0.01, 10.4),
            stop('pickup', `p${i}`, 'Rider', 43.75, 10.45),
            // Dropped at the cabin itself: no second dot on top of the place.
            stop('dropoff', `p${i}`, 'Cabin', 43.8, 10.5),
            stop('destination', `d${i}`, 'Cabin', 43.8, 10.5)
        ]
    }));
    return parseRidePlan({
        direction: 'to_place',
        mode: 'fastest_total',
        depart_at: '2026-12-15T08:00:00.000Z',
        place: { label: 'Cabin' },
        optimal: true,
        routing: 'osrm',
        routes: cars,
        warnings: []
    });
}

interface Harness {
    plan: RidePlan | null;
    place: Checkpoint | null;
    dimmed: boolean;
    show: boolean;
    people?: RideMapPerson[];
    visibleRoutes?: ReadonlySet<string> | null;
}

/** The layer inside a real PeersMap, driven by reactive props so a test can replan and fade it. */
function mountLayer(initial: Partial<Harness> & Pick<Harness, 'plan' | 'place'>) {
    const state = shallowReactive<Harness>({ dimmed: false, show: true, ...initial });
    const injected: ShallowRef<MapboxMap | null>[] = [];
    const grabber = defineComponent({
        setup() {
            injected.push(useMap());
            return () => null;
        }
    });
    const wrapper = mount(PeersMap, {
        attachTo: document.body,
        props: { peers: [], selfId: '', selectedId: null, now: Date.now() },
        slots: {
            default: () => [
                h(grabber),
                state.show
                    ? h(RideLayer, {
                          plan: state.plan,
                          place: state.place,
                          dimmed: state.dimmed,
                          people: state.people,
                          visibleRoutes: state.visibleRoutes
                      })
                    : null
            ]
        }
    });
    // eslint-disable-next-line @typescript-eslint/no-explicit-any
    return { wrapper, state, map: () => injected[0].value as unknown as Record<string, any> };
}

const dots = () => [...document.querySelectorAll<HTMLElement>('.ride-stop:not(.ride-place)')];

describe('ride layer', () => {
    it('draws each car as a casing and a coloured road from one source', async () => {
        const { wrapper, map } = mountLayer({ plan: planOf({ drivers: 2 }), place: CABIN });
        await wrapper.vm.$nextTick();
        const source = map().getSource('lt-ride-routes');
        const features = source.data.features;
        expect(features).toHaveLength(2);
        expect(features[0].geometry.coordinates).toHaveLength(2);
        expect(features[0].properties.color).toBeTruthy();
        expect(map().getLayer('lt-ride-casing')).toBeDefined();
        expect(map().getLayer('lt-ride-road').paint['line-color']).toEqual(['get', 'color']);
        wrapper.unmount();
    });

    it('separates overlapping lines and hides routes, stops and avatars without changing the car colour', async () => {
        const people = ['Ari', 'Bea'].map((name, carIndex) => ({
            id: `p${carIndex}`,
            name,
            position: { lat: 43.75, lng: 10.45 },
            carIndex,
            planned: false
        }));
        const { wrapper, state, map } = mountLayer({ plan: planOf({ drivers: 2 }), place: CABIN, people });
        await wrapper.vm.$nextTick();
        const features = () => map().getSource('lt-ride-routes').data.features;
        expect(features()[0].geometry).toEqual(features()[1].geometry);
        expect(features()[0].properties.offset).toBe(-2);
        const second = features()[1].properties;
        expect(second.offset).toBeGreaterThan(0);
        const road = map().getLayer('lt-ride-road');
        expect(road.paint['line-offset']).toEqual(['get', 'offset']);

        state.visibleRoutes = new Set(['d1']);
        await wrapper.vm.$nextTick();
        expect(features().map(({ properties }: { properties: unknown }) => properties)).toEqual([
            { ...second, offset: 0 }
        ]);
        expect(dots()).toHaveLength(2);
        expect(
            [...document.querySelectorAll('.ride-person')].map((marker) => marker.getAttribute('aria-label'))
        ).toEqual(['Bea']);

        state.visibleRoutes = new Set();
        await wrapper.vm.$nextTick();
        expect(features()).toHaveLength(0);
        expect(dots()).toHaveLength(0);
        expect(document.querySelector('.ride-person')).toBeNull();
        expect(document.querySelector('.ride-place')).not.toBeNull();
        wrapper.unmount();
    });

    it('keeps a car-coloured avatar above the pickup while live movement leaves the route intact', async () => {
        const rider: RideMapPerson = {
            id: 'p1',
            name: 'Bea',
            position: { lat: 43.75, lng: 10.45 },
            carIndex: 1,
            planned: false
        };
        const { wrapper, state, map } = mountLayer({ plan: planOf({ drivers: 2 }), place: CABIN, people: [rider] });
        await wrapper.vm.$nextTick();
        const avatar = document.querySelector<HTMLElement>('.ride-person')!;
        expect(avatar.title).toBe('Bea');
        expect(Number(avatar.style.zIndex)).toBeGreaterThan(Number(dots()[0].style.zIndex));
        expect(avatar.firstElementChild?.getAttribute('style')).toContain('width: 26px');
        expect(avatar.innerHTML).toContain('var(--color-paused)');
        const route = map().getSource('lt-ride-routes');
        state.people = [{ ...rider, position: { lat: 43.78, lng: 10.46 } }];
        await wrapper.vm.$nextTick();
        expect(document.querySelector('.ride-person')).toBe(avatar);
        expect(map().getSource('lt-ride-routes')).toBe(route);
        wrapper.unmount();
        expect(document.querySelector('.ride-person')).toBeNull();
    });

    it('marks the place with an arrival dot, its radius and its accessible name', async () => {
        const { wrapper, map } = mountLayer({ plan: planOf(), place: CABIN });
        await wrapper.vm.$nextTick();
        expect(document.querySelector('.ride-place')?.getAttribute('aria-label')).toBe('🏔️ Cabin');
        expect(map().getSource('lt-ride-place-area').data.geometry.type).toBe('Polygon');
        wrapper.unmount();
    });

    it('dots the starts and pickups, but not the place or its arrival', async () => {
        const { wrapper } = mountLayer({ plan: planOf(), place: CABIN });
        await wrapper.vm.$nextTick();
        expect(dots().map((dot) => dot.title)).toEqual(['Driver home', 'Rider']);
        wrapper.unmount();
    });

    it('draws only the place before there is a plan', async () => {
        const { wrapper, map } = mountLayer({ plan: null, place: CABIN });
        await wrapper.vm.$nextTick();
        expect(document.querySelector('.ride-place')).not.toBeNull();
        expect(dots()).toHaveLength(0);
        expect(map().getSource('lt-ride-routes')).toBeUndefined();
        // The camera went to the place.
        expect(map().center).toEqual([10.5, 43.8]);
        wrapper.unmount();
    });

    it('draws nothing without a place or a plan', async () => {
        const { wrapper, map } = mountLayer({ plan: null, place: null });
        await wrapper.vm.$nextTick();
        expect(document.querySelector('.ride-place')).toBeNull();
        expect(map().getSource('lt-ride-routes')).toBeUndefined();
        wrapper.unmount();
    });

    it('fits the camera on the route', async () => {
        const { wrapper, map } = mountLayer({ plan: planOf(), place: CABIN });
        await wrapper.vm.$nextTick();
        const [lng, lat] = map().center;
        expect(lng).toBeGreaterThan(10.4);
        expect(lng).toBeLessThan(10.5);
        expect(lat).toBeGreaterThan(43.7);
        expect(lat).toBeLessThan(43.8);
        wrapper.unmount();
    });

    it('fades the road while a new plan loads, without rebuilding it', async () => {
        const { wrapper, state, map } = mountLayer({ plan: planOf(), place: CABIN });
        await wrapper.vm.$nextTick();
        const before = map().getSource('lt-ride-routes');
        expect(map().getLayer('lt-ride-road').paint['line-opacity']).toBe(1);
        state.dimmed = true;
        await wrapper.vm.$nextTick();
        expect(map().getLayer('lt-ride-road').paint['line-opacity']).toBe(0.4);
        expect(map().getLayer('lt-ride-casing').paint['line-opacity']).toBeCloseTo(0.14);
        expect(map().getSource('lt-ride-routes')).toBe(before);
        state.dimmed = false;
        await wrapper.vm.$nextTick();
        expect(map().getLayer('lt-ride-road').paint['line-opacity']).toBe(1);
        wrapper.unmount();
    });

    it('refits only when the route moves, not on a replan to the same one', async () => {
        const { wrapper, state, map } = mountLayer({ plan: planOf(), place: CABIN });
        await wrapper.vm.$nextTick();
        // The viewer pans away; the same route comes back from a replan.
        map().center = [0, 0];
        state.plan = planOf();
        await wrapper.vm.$nextTick();
        expect(map().center).toEqual([0, 0]);
        // A different route is something new to look at.
        state.plan = planOf({ drivers: 2 });
        await wrapper.vm.$nextTick();
        expect(map().center).not.toEqual([0, 0]);
        wrapper.unmount();
    });

    it('swaps the old plan for the new one', async () => {
        const { wrapper, state, map } = mountLayer({ plan: planOf(), place: CABIN });
        await wrapper.vm.$nextTick();
        state.plan = planOf({ drivers: 2 });
        await wrapper.vm.$nextTick();
        expect(map().getSource('lt-ride-routes').data.features).toHaveLength(2);
        state.plan = null;
        await wrapper.vm.$nextTick();
        expect(map().getSource('lt-ride-routes')).toBeUndefined();
        expect(dots()).toHaveLength(0);
        expect(document.querySelectorAll('.ride-place')).toHaveLength(1);
        wrapper.unmount();
    });

    it('removes its layers and markers when it is taken off the map', async () => {
        const { wrapper, state, map } = mountLayer({ plan: planOf(), place: CABIN });
        await wrapper.vm.$nextTick();
        state.show = false;
        await wrapper.vm.$nextTick();
        expect(map().getSource('lt-ride-routes')).toBeUndefined();
        expect(map().getSource('lt-ride-place-area')).toBeUndefined();
        expect(map().getLayer('lt-ride-road')).toBeUndefined();
        expect(map().getLayer('lt-ride-casing')).toBeUndefined();
        expect(document.querySelector('.ride-place')).toBeNull();
        expect(dots()).toHaveLength(0);
        wrapper.unmount();
    });
});

describe('planGeometryKey', () => {
    it('stays the same for the same stops, and changes when one moves', () => {
        expect(planGeometryKey(planOf())).toBe(planGeometryKey(planOf()));
        expect(planGeometryKey(planOf())).not.toBe(planGeometryKey(planOf({ drivers: 2 })));
    });
});
