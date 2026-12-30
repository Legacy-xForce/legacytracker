import { readFileSync } from 'node:fs';
import { DOMWrapper, mount, type VueWrapper } from '@vue/test-utils';
import { createPinia, setActivePinia } from 'pinia';
import { afterEach, beforeEach, describe, expect, it, vi } from 'vitest';
import { parseRideRequest } from '../../../server/src/services/ride-request';
import { planRide } from '../../../server/src/services/ride-planner';
import { EstimateProvider } from '../../../server/src/services/routing/estimate';
import App from '../App.vue';
import { CALENDAR_RESOURCE } from '../api/oidc';
import { router } from '../router';
import { usePeersStore } from '../stores/peers';
import { useSessionStore } from '../stores/session';
import { fakeJwt, jsonResponse, startSession, tokenResponse } from './helpers';

const EVENT = '42';
const POINT = { latitude: 43.7, longitude: 10.4 };
const ACCOUNT = 'test-driver';
const HOME = '313f8aa2-adbe-11f0-b778-00155d0a6f69';
const PICKUP = 'eaa3a2aa-adbe-11f0-b778-00155d0a6f69';
const calendarToken = fakeJwt({ sub: ACCOUNT, aud: 'calendar' });
const trackerToken = fakeJwt({ sub: ACCOUNT, aud: 'tracker' });
const stop = { latitude: 43.72, longitude: 10.43 };
const handoffWait = { timeout: 10_000 };
let app: VueWrapper | undefined;
const optimized: unknown[] = [];

beforeEach(async () => {
    localStorage.clear();
    sessionStorage.clear();
    optimized.length = 0;
    const pinia = createPinia();
    setActivePinia(pinia);
    const fetch = vi.fn<typeof globalThis.fetch>();
    vi.stubGlobal('fetch', fetch);
    await startSession(trackerToken);
    vi.spyOn(usePeersStore(), 'start').mockImplementation(() => {});
    vi.spyOn(usePeersStore(), 'setMapActive').mockImplementation(() => {});
    vi.spyOn(usePeersStore(), 'stop').mockImplementation(() => {});
    fetch.mockImplementation(async (input, init) => {
        const url = new URL(input instanceof Request ? input.url : String(input));
        if (url.pathname === '/token') {
            const resource = new URLSearchParams(String(init?.body)).get('resource');
            return jsonResponse(tokenResponse(resource === CALENDAR_RESOURCE ? calendarToken : trackerToken));
        }
        if (url.pathname === `/events/${EVENT}/ride-draft`) {
            expect(new Headers(init?.headers).get('authorization')).toBe(`Bearer ${calendarToken}`);
            const returning = url.searchParams.get('leg') === 'return';
            return jsonResponse({
                title: 'Calendar dinner',
                address: 'Dinner venue',
                point: POINT,
                participants: [
                    {
                        id: 1,
                        authId: ACCOUNT,
                        name: 'Driver',
                        role: 'driver',
                        passengerSeats: returning ? 1 : 2,
                        driverId: null
                    },
                    {
                        id: -2,
                        authId: null,
                        name: 'Guest',
                        role: 'passenger',
                        passengerSeats: 0,
                        driverId: returning ? null : 1
                    }
                ]
            });
        }
        if (url.pathname === '/events') return jsonResponse([]);
        if (url.pathname === '/api/v1/rides/profiles') {
            expect(url.searchParams.get('ids')).toBe(ACCOUNT);
            return jsonResponse([{ id: ACCOUNT, home_checkpoint_id: HOME }]);
        }
        if (url.pathname === '/api/v1/checkpoints') {
            return jsonResponse({ checkpoints: [{ id: PICKUP, name: 'Guest pickup', ...stop, radius_m: 20 }] });
        }
        if (url.pathname === '/api/v1/profile') return jsonResponse({ id: ACCOUNT, home_checkpoint_id: HOME });
        if (url.pathname === '/api/v1/rides/optimize') {
            expect(new Headers(init?.headers).get('authorization')).toBe(`Bearer ${trackerToken}`);
            const body: unknown = JSON.parse(String(init?.body));
            const now = new Date();
            const request = parseRideRequest(body, now);
            if (!request.ok) return jsonResponse({ error: request.error }, 400);
            optimized.push(body);
            const outcome = await planRide(
                {
                    callerId: ACCOUNT,
                    now,
                    routing: new EstimateProvider(),
                    loadUsers: async () => new Map([[ACCOUNT, { id: ACCOUNT, name: 'Driver', fix: null }]]),
                    loadHomes: async () =>
                        new Map([[ACCOUNT, { checkpointId: HOME, name: 'Home', latitude: 43.8, longitude: 10.5 }]]),
                    loadCheckpoints: async () => new Map([[PICKUP, { id: PICKUP, name: 'Guest pickup', ...stop }]]),
                    isHidden: () => false
                },
                request.value
            );
            return jsonResponse(outcome.body, outcome.status);
        }
        return jsonResponse([]);
    });
});

afterEach(() => {
    app?.unmount();
    app = undefined;
    vi.restoreAllMocks();
    vi.unstubAllGlobals();
});

describe('Calendar ride handoff', { timeout: 20_000 }, () => {
    it.each([
        { leg: 'outbound', wide: false, layout: 'bottom-sheet' },
        { leg: 'return', wide: true, layout: 'sidebar' }
    ])('plans a $leg ride with the planner in the $layout', async ({ leg, wide, layout }) => {
        vi.stubGlobal('matchMedia', (media: string) => ({
            media,
            matches: wide && media === '(min-width: 768px)',
            addEventListener: vi.fn(),
            removeEventListener: vi.fn()
        }));
        await router.push(`/ride?event=${EVENT}&leg=${leg}`);
        app = mount(App, { attachTo: document.body, global: { plugins: [router] } });
        await vi.waitFor(() => expect(app?.text()).toContain('Calendar dinner'), handoffWait);
        expect(router.currentRoute.value.query).toEqual({ event: EVENT, leg });
        const panel = app.get(`[data-panel-layout="${layout}"]`);
        expect(panel.find('[data-ride-planner]').exists()).toBe(true);
        expect(panel.find('[aria-label="Back to Travel"]').exists()).toBe(wide);
        expect(app.text()).toContain('Guest needs a location');
        expect(optimized).toEqual([]);

        await app.get('[data-fix-member="calendar:-2"]').trigger('click');
        const body = new DOMWrapper(document.body);
        const dialog = body.get('[role="dialog"]');
        expect(dialog.classes().includes('tracker-sidebar')).toBe(wide);
        await dialog.get('[data-edit-location]').trigger('click');
        expect(body.get('[aria-labelledby="ride-member-location-title"]').classes().includes('tracker-sidebar')).toBe(
            wide
        );
        await new DOMWrapper(document.body).get(`[data-location-choice="cp:${PICKUP}"]`).trigger('click');
        await dialog.get('[data-close-person]').trigger('click');
        await vi.waitFor(() => expect(app?.find('[data-plan]').exists()).toBe(true), handoffWait);
        expect(app.findAll('h2').some((heading) => heading.text() === 'Calendar dinner')).toBe(true);
        const going = leg === 'outbound';
        const expectedLocation = { source: 'checkpoint', checkpoint_id: PICKUP };
        expect(optimized.at(-1)).toMatchObject({
            trip: { direction: going ? 'to_place' : 'from_place', place: { ...POINT, label: 'Dinner venue' } },
            participants: [
                {
                    user_id: ACCOUNT,
                    role: 'driver',
                    passenger_seats: going ? 2 : 1,
                    ...(going ? { origin: { source: 'home' } } : {})
                },
                {
                    user_id: 'calendar:-2',
                    manual_name: 'Guest',
                    role: 'passenger',
                    [going ? 'origin' : 'destination']: expectedLocation
                }
            ]
        });
        expect(app.get('[aria-label="Changes from Calendar"]').text()).toContain(
            going ? 'No assignment changes' : 'Guest with You'
        );
        const ignore = app.get('[role="switch"][aria-label="Ignore previous plan"]');
        const allCars = app.get('[role="switch"][aria-label="All cars always needed"]');
        expect(allCars.attributes('aria-checked')).toBe('true');
        expect(optimized.at(-1)).toMatchObject({ participants: [{ driver_required: true }, expect.anything()] });
        const beforeAllCars = optimized.length;
        await allCars.trigger('click');
        await vi.waitFor(() => expect(optimized.length).toBeGreaterThan(beforeAllCars), handoffWait);
        expect(
            (optimized.at(-1) as { participants: { driver_required?: boolean }[] }).participants[0].driver_required
        ).toBeUndefined();
        await allCars.trigger('click');
        expect(ignore.attributes('aria-checked')).toBe('false');
        expect(optimized.at(-1)).toMatchObject({
            participants: [expect.anything(), going ? { preferred_driver_id: ACCOUNT } : expect.anything()]
        });
        if (going) {
            for (const ignorePlan of [true, false]) {
                const before = optimized.length;
                await ignore.trigger('click');
                expect(ignore.attributes('aria-checked')).toBe(String(ignorePlan));
                await vi.waitFor(() => expect(optimized.length).toBeGreaterThan(before), handoffWait);
                const request = optimized.at(-1) as { participants: { preferred_driver_id?: string }[] };
                expect(request.participants[1]?.preferred_driver_id).toBe(ignorePlan ? undefined : ACCOUNT);
            }
        }
    });

    it.each([
        { userAgent: 'Android', android: true },
        { userAgent: 'iPhone', android: false }
    ])('hands over the ride on $userAgent with the event and direction intact', async ({ userAgent, android }) => {
        vi.stubGlobal('navigator', { userAgent, maxTouchPoints: 5 });
        await router.push(`/ride?event=${EVENT}&leg=return&stay=1`);
        app = mount(App, { global: { plugins: [router] } });
        const href = app
            .findAll('a')
            .find((anchor) => anchor.text() === 'Open in Tracker')!
            .attributes('href');
        if (!href) throw new Error('Open in Tracker is missing its destination');
        const scheme = 'com.legacy.legacytracker.open';
        if (android) {
            expect(href).toContain(
                `intent://app/ride?event=${EVENT}&leg=return#Intent;scheme=${scheme};package=com.legacy.legacytracker;`
            );
            const encoded = /S\.browser_fallback_url=([^;]+)/.exec(href)?.[1];
            if (!encoded) throw new Error('The Android ride link is missing its web fallback');
            expect(new URL(decodeURIComponent(encoded)).searchParams.get('stay')).toBe('1');
            const manifest = readFileSync('../client/android/app/src/main/AndroidManifest.xml', 'utf8');
            expect(manifest).toContain(`android:scheme="${scheme}" android:host="app"`);
        } else {
            expect(href).toBe(`${scheme}://app/ride?event=${EVENT}&leg=return`);
            expect(readFileSync('../client/ios/Runner/Info.plist', 'utf8')).toContain(`<string>${scheme}</string>`);
        }

        await app
            .findAll('a')
            .find((anchor) => anchor.text() === 'Continue on web')!
            .trigger('click');
        await vi.waitFor(() => expect(app?.text()).toContain('Calendar dinner'), handoffWait);
        expect(router.currentRoute.value.name).toBe('map');
        expect(router.currentRoute.value.query).toEqual({ event: EVENT, leg: 'return' });
    });

    it('keeps the ride through Tracker sign-in', async () => {
        useSessionStore().expire();
        await router.push(`/ride?event=${EVENT}&leg=return`);
        app = mount(App, { global: { plugins: [router] } });
        await vi.waitFor(() => expect(router.currentRoute.value.name).toBe('login'), handoffWait);
        expect(router.currentRoute.value.query).toEqual({ event: EVENT, leg: 'return' });
    });
});
