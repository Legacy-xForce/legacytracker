import { flushPromises, mount } from '@vue/test-utils';
import { createPinia, setActivePinia } from 'pinia';
import { afterEach, beforeEach, describe, expect, it, vi } from 'vitest';
import PlacesPanel from '../components/places/PlacesPanel.vue';
import { applyMessage, type Peer } from '../lib/peers';
import { CheckpointError, useCheckpointsStore } from '../stores/checkpoints';
import { jsonResponse, startSession } from './helpers';

let fetchMock: ReturnType<typeof vi.fn>;
let homeAnswer: () => Promise<Response>;
let profileHome: string | null;

const raw = (id: string, name: string) => ({
    id,
    name,
    emoji: '',
    latitude: 45,
    longitude: 9,
    radius_m: 80,
    created_by: 'u',
    can_edit: true
});

function homeWrites() {
    return fetchMock.mock.calls
        .filter(([url]) => String(url).includes('/api/v1/profile/home'))
        .map(([, init]) => JSON.parse(String((init as RequestInit).body)));
}

beforeEach(async () => {
    localStorage.clear();
    setActivePinia(createPinia());
    fetchMock = vi.fn();
    vi.stubGlobal('fetch', fetchMock);
    await startSession();
    profileHome = 'cp1';
    homeAnswer = async () => jsonResponse({ id: 'u', name: 'Ada', home_checkpoint_id: 'cp2' });
    fetchMock.mockImplementation(async (url: string, init?: RequestInit) => {
        const path = new URL(String(url)).pathname;
        if (path === '/api/v1/profile/home') return homeAnswer();
        if (path === '/api/v1/profile') return jsonResponse({ id: 'u', name: 'Ada', home_checkpoint_id: profileHome });
        return init?.method === 'DELETE'
            ? jsonResponse({})
            : jsonResponse({ checkpoints: [raw('cp1', 'Casa'), raw('cp2', 'Work')] });
    });
});

afterEach(() => vi.unstubAllGlobals());

describe('home checkpoint store', () => {
    it('reads the pick from the profile', async () => {
        const store = useCheckpointsStore();
        await store.loadHome();
        expect(store.homeId).toBe('cp1');
        profileHome = null;
        await store.loadHome();
        expect(store.homeId).toBeNull();
    });

    it('keeps what it knew when the profile cannot be read', async () => {
        const store = useCheckpointsStore();
        await store.loadHome();
        fetchMock.mockRejectedValue(new TypeError('offline'));
        await store.loadHome();
        expect(store.homeId).toBe('cp1');
    });

    it('shows a pick at once and sends it as the checkpoint id', async () => {
        const store = useCheckpointsStore();
        const pending = store.setHome('cp2');
        expect(store.homeId).toBe('cp2');
        await pending;
        expect(homeWrites()).toEqual([{ checkpoint_id: 'cp2' }]);
    });

    it('clears the home with null', async () => {
        const store = useCheckpointsStore();
        await store.loadHome();
        await store.setHome(null);
        expect(store.homeId).toBeNull();
        expect(homeWrites()).toEqual([{ checkpoint_id: null }]);
    });

    it('puts the old pick back when the server refuses', async () => {
        const store = useCheckpointsStore();
        await store.loadHome();
        homeAnswer = async () => jsonResponse({ error: 'unknown_checkpoint' }, 404);
        await expect(store.setHome('cp2')).rejects.toThrow('This checkpoint no longer exists.');
        expect(store.homeId).toBe('cp1');
        homeAnswer = async () => jsonResponse({}, 500);
        await expect(store.setHome('cp2')).rejects.toBeInstanceOf(CheckpointError);
        expect(store.homeId).toBe('cp1');
    });

    it('does not undo a newer pick when an older one is refused', async () => {
        const store = useCheckpointsStore();
        await store.loadHome();
        const gates: Array<(response: Response) => void> = [];
        homeAnswer = () => new Promise((resolve) => gates.push(resolve));
        const first = store.setHome('cp2').catch(() => undefined);
        const second = store.setHome(null);
        await vi.waitFor(() => expect(gates).toHaveLength(2));
        gates[0](jsonResponse({}, 404));
        gates[1](jsonResponse({}));
        await Promise.all([first, second]);
        expect(store.homeId).toBeNull();
    });

    it('drops a home that was just deleted, and forgets it on sign-out', async () => {
        const store = useCheckpointsStore();
        await store.load();
        await store.loadHome();
        await store.remove('cp1');
        expect(store.homeId).toBeNull();
        await store.loadHome();
        store.forgetHome();
        expect(store.homeId).toBeNull();
    });
});

describe('places panel home button', () => {
    async function mountPanel() {
        const wrapper = mount(PlacesPanel, {
            props: { cursor: { latitude: 10, longitude: 20 } },
            attachTo: document.body
        });
        const store = useCheckpointsStore();
        await store.load();
        await store.loadHome();
        await flushPromises();
        return wrapper;
    }

    const homeButtons = (wrapper: Awaited<ReturnType<typeof mountPanel>>) => wrapper.findAll('[data-home]');

    it('marks the current home and offers the others', async () => {
        const wrapper = await mountPanel();
        // Listed by name: Casa, then Work.
        const [casa, work] = homeButtons(wrapper);
        expect(casa.attributes('aria-label')).toBe('Remove as my home');
        expect(casa.attributes('aria-pressed')).toBe('true');
        expect(work.attributes('aria-label')).toBe('Set as my home');
        expect(work.attributes('aria-pressed')).toBe('false');
        wrapper.unmount();
    });

    it('picks another place as home', async () => {
        const wrapper = await mountPanel();
        await homeButtons(wrapper)[1].trigger('click');
        await flushPromises();
        expect(homeWrites()).toEqual([{ checkpoint_id: 'cp2' }]);
        expect(homeButtons(wrapper)[1].attributes('aria-pressed')).toBe('true');
        expect(homeButtons(wrapper)[0].attributes('aria-pressed')).toBe('false');
        wrapper.unmount();
    });

    it('clears the home when it is pressed again', async () => {
        const wrapper = await mountPanel();
        await homeButtons(wrapper)[0].trigger('click');
        await flushPromises();
        expect(homeWrites()).toEqual([{ checkpoint_id: null }]);
        expect(homeButtons(wrapper)[0].attributes('aria-pressed')).toBe('false');
        wrapper.unmount();
    });

    it('says why a pick failed and leaves the home alone', async () => {
        const wrapper = await mountPanel();
        homeAnswer = async () => jsonResponse({ error: 'unknown_checkpoint' }, 404);
        await homeButtons(wrapper)[1].trigger('click');
        await flushPromises();
        expect(wrapper.text()).toContain('This checkpoint no longer exists.');
        expect(homeButtons(wrapper)[0].attributes('aria-pressed')).toBe('true');
        wrapper.unmount();
    });
});

describe('roster home', () => {
    const roster = (users: Record<string, unknown>[]) => {
        const peers = new Map<string, Peer>();
        applyMessage(peers, { type: 'snapshot', users });
        return peers;
    };

    it('reads each person’s home, even one who hides their location', () => {
        const peers = roster([
            { user_id: 'a', username: 'Ada', sharing: true, home_checkpoint_id: 'cp1' },
            { user_id: 'b', username: 'Bea', sharing: false, home_checkpoint_id: 'cp2' },
            { user_id: 'c', username: 'Cy', sharing: true }
        ]);
        expect(peers.get('a')?.homeCheckpointId).toBe('cp1');
        expect(peers.get('b')?.homeCheckpointId).toBe('cp2');
        expect(peers.get('c')?.homeCheckpointId).toBeNull();
    });

    it('follows a changed home, and clears it', () => {
        const peers = roster([{ user_id: 'a', username: 'Ada', home_checkpoint_id: 'cp1' }]);
        expect(applyMessage(peers, { type: 'update', user_id: 'a', home_checkpoint_id: 'cp2' })).toBe(true);
        expect(peers.get('a')?.homeCheckpointId).toBe('cp2');
        applyMessage(peers, { type: 'update', user_id: 'a', home_checkpoint_id: null });
        expect(peers.get('a')?.homeCheckpointId).toBeNull();
    });

    it('keeps the home across an update that does not mention it', () => {
        const peers = roster([{ user_id: 'a', username: 'Ada', home_checkpoint_id: 'cp1' }]);
        applyMessage(peers, { type: 'update', user_id: 'a', latitude: 1, longitude: 2 });
        expect(peers.get('a')?.homeCheckpointId).toBe('cp1');
    });
});
