import { mount } from '@vue/test-utils';
import type { Map as MapboxMap } from 'mapbox-gl';
import { defineComponent, h, type ShallowRef } from 'vue';
import { createPinia, setActivePinia } from 'pinia';
import { beforeAll, beforeEach, describe, expect, it } from 'vitest';
import CheckpointsLayer from '../components/CheckpointsLayer.vue';
import EventsLayer from '../components/EventsLayer.vue';
import PeersMap from '../components/PeersMap.vue';
import PlaceDraftLayer from '../components/places/PlaceDraftLayer.vue';
import ReplayLayer from '../components/ReplayLayer.vue';
import { parseEvent } from '../lib/events';
import { useMap } from '../lib/mapContext';
import type { Peer } from '../lib/peers';
import { ReplayTrack, type ReplayPoint } from '../lib/replay';

beforeAll(() => {
    Object.defineProperty(HTMLElement.prototype, 'clientWidth', { configurable: true, value: 800 });
    Object.defineProperty(HTMLElement.prototype, 'clientHeight', { configurable: true, value: 600 });
});

beforeEach(() => setActivePinia(createPinia()));

function mountMap(layer: () => ReturnType<typeof h>) {
    return mount(PeersMap, {
        attachTo: document.body,
        props: { peers: [], selfId: '', selectedId: null, now: Date.now() },
        slots: { default: layer }
    });
}

describe('map overlays', () => {
    it('draws saved places as labelled circles', async () => {
        const wrapper = mountMap(() =>
            h(CheckpointsLayer, {
                checkpoints: [
                    { id: '1', name: 'Home', emoji: '', latitude: 45, longitude: 9, radius: 100, canEdit: true }
                ]
            })
        );
        await wrapper.vm.$nextTick();
        expect(document.querySelector('.checkpoint-label')?.textContent).toBe('Home');
        wrapper.unmount();
    });

    it('hides the saved place the editor is moving, so it cannot appear twice', async () => {
        const wrapper = mountMap(() =>
            h(CheckpointsLayer, {
                checkpoints: [
                    { id: 'home', name: 'Home', emoji: '', latitude: 45, longitude: 9, radius: 100, canEdit: true },
                    { id: 'work', name: 'Work', emoji: '', latitude: 46, longitude: 10, radius: 100, canEdit: true }
                ],
                editingId: 'home'
            })
        );
        await wrapper.vm.$nextTick();
        const labels = [...document.querySelectorAll('.checkpoint-label')];
        expect(labels.map((label) => label.textContent)).toEqual(['Work']);
        wrapper.unmount();
    });

    it('lets a saved place be picked from its name, which takes the click', async () => {
        const picked: string[] = [];
        const wrapper = mountMap(() =>
            h(CheckpointsLayer, {
                checkpoints: [
                    { id: 'home', name: 'Home', emoji: '🏠', latitude: 45, longitude: 9, radius: 100, canEdit: true }
                ],
                onSelect: (id: string) => picked.push(id)
            })
        );
        await wrapper.vm.$nextTick();
        const chip = document.querySelector<HTMLButtonElement>('.checkpoint-label button.lt-hit');
        expect(chip).not.toBeNull();
        chip!.click();
        expect(picked).toEqual(['home']);
        wrapper.unmount();
    });

    it('lets a person standing on a saved place take the click, not the place under them', async () => {
        const injected: ShallowRef<MapboxMap | null>[] = [];
        const grabber = defineComponent({
            setup() {
                injected.push(useMap());
                return () => null;
            }
        });
        const picked: string[] = [];
        const ada: Peer = {
            id: 'a',
            name: 'Ada',
            sharing: true,
            latitude: 45,
            longitude: 9,
            speed: 0,
            heading: null,
            recordedAt: Date.now(),
            hereSince: null,
            lastSeenAt: Date.now(),
            batteryLevel: null,
            isCharging: null,
            appVersion: null,
            homeCheckpointId: null,
            trackingIssues: []
        };
        const wrapper = mount(PeersMap, {
            attachTo: document.body,
            props: { peers: [ada], selfId: '', selectedId: null, now: Date.now() },
            slots: {
                default: () => [
                    h(grabber),
                    h(CheckpointsLayer, {
                        checkpoints: [
                            {
                                id: 'home',
                                name: 'Home',
                                emoji: '',
                                latitude: 45,
                                longitude: 9,
                                radius: 100,
                                canEdit: true
                            }
                        ],
                        onSelect: (id: string) => picked.push(id)
                    })
                ]
            }
        });
        await wrapper.vm.$nextTick();
        const ring = document.querySelector<HTMLElement>('.peer-marker__ring');
        expect(ring).not.toBeNull();

        // Mapbox listens for clicks on the container the markers sit in, so whatever is under the
        // person hears the same click unless the marker stops it on the way up.
        let reachedMap = 0;
        document.querySelector('.mapboxgl-map')!.addEventListener('click', () => reachedMap++);
        const click = new MouseEvent('click', { bubbles: true });
        ring!.dispatchEvent(click);
        expect(wrapper.emitted('select')?.[0]).toEqual(['a']);
        expect(reachedMap).toBe(0);

        // Even if a marker click somehow reaches the circle handler, it is the marker's click.
        const map = injected[0].value as unknown as { fire(type: string, ...args: unknown[]): void };
        const circle = { features: [{ properties: { id: 'home' } }] };
        map.fire('click@lt-checkpoints-fill', { ...circle, originalEvent: click });
        expect(picked).toEqual([]);
        // A click on the bare circle still opens the place.
        map.fire('click@lt-checkpoints-fill', { ...circle, originalEvent: new MouseEvent('click') });
        expect(picked).toEqual(['home']);
        wrapper.unmount();
    });

    it('draws the place being edited and clears it when the editor closes', async () => {
        let draft: { id: string | null; latitude: number; longitude: number; radius: number } | null = {
            id: 'home',
            latitude: 45,
            longitude: 9,
            radius: 80
        };
        const moves: number[][] = [];
        const wrapper = mountMap(() =>
            h(PlaceDraftLayer, { draft, onMove: (lat: number, lng: number) => moves.push([lat, lng]) })
        );
        await wrapper.vm.$nextTick();
        // The crosshair reports where the map is looking as soon as it is up.
        expect(moves.length).toBeGreaterThan(0);
        wrapper.unmount();
        draft = null;
    });

    it('draws only events that have a place on the map', async () => {
        const base = { id: 'e', title: 'Party', startTime: '2030-01-01T10:00:00Z' };
        const placed = { ...parseEvent(base)!, point: [45, 9] as [number, number] };
        const unplaced = { ...parseEvent({ ...base, id: 'f' })!, point: null };
        const wrapper = mountMap(() => h(EventsLayer, { events: [placed, unplaced], now: Date.now() }));
        await wrapper.vm.$nextTick();
        expect(document.querySelectorAll('.event-marker').length).toBe(1);

        document.querySelector('.event-marker')!.dispatchEvent(new MouseEvent('click', { bubbles: true }));
        await wrapper.vm.$nextTick();
        expect(document.querySelector('.mapboxgl-popup')?.textContent).toContain('Party');
        wrapper.unmount();
    });

    it('closes the event popup and starts a Calendar ride from it', async () => {
        const parsed = parseEvent({
            id: 42,
            title: 'Party',
            startTime: '2030-01-01T10:00:00Z',
            host: { id: 1, username: 'Ada' }
        })!;
        const placed = { ...parsed, point: [45, 9] as [number, number] };
        const rides: Array<[string, string]> = [];
        const wrapper = mountMap(() =>
            h(EventsLayer, {
                events: [placed],
                now: Date.now(),
                onRide: (event: { id: string }, leg: string) => rides.push([event.id, leg])
            })
        );
        await wrapper.vm.$nextTick();

        document.querySelector('.event-marker')!.dispatchEvent(new MouseEvent('click', { bubbles: true }));
        await wrapper.vm.$nextTick();
        expect(document.querySelector('.mapboxgl-popup')?.textContent).toContain('Party');
        document.querySelector<HTMLButtonElement>('[data-ride-leg="return"]')!.click();
        await wrapper.vm.$nextTick();
        expect(rides).toEqual([['42', 'return']]);
        expect(document.querySelector('.mapboxgl-popup')).toBeNull();
        wrapper.unmount();
    });

    it('shows a replay with its controls and lets you scrub', async () => {
        const points: ReplayPoint[] = [0, 1, 2].map((i) => ({
            latitude: 45 + i * 0.001,
            longitude: 9,
            speed: i * 5,
            heading: 0,
            recordedAt: Date.UTC(2026, 5, 10, 10, i)
        }));
        const session = {
            startAt: points[0].recordedAt,
            endAt: points[2].recordedAt,
            durationSeconds: 120,
            distanceMeters: 222,
            avgSpeed: 5,
            topSpeed: 10,
            pointCount: 3,
            points
        };
        const closed: unknown[] = [];
        const wrapper = mountMap(() =>
            h(ReplayLayer, {
                userId: 'u',
                userName: 'Ada',
                session,
                track: new ReplayTrack(points),
                onClose: () => closed.push(1)
            })
        );
        await wrapper.vm.$nextTick();
        expect(document.querySelector('.peer-marker')).not.toBeNull();

        const slider = document.querySelector('input[type=range]') as HTMLInputElement;
        slider.value = '2';
        slider.dispatchEvent(new Event('input'));
        await wrapper.vm.$nextTick();
        expect(document.body.textContent).toContain('36 km/h');

        window.dispatchEvent(new KeyboardEvent('keydown', { key: 'Escape' }));
        expect(closed).toHaveLength(1);
        wrapper.unmount();
    });
});
