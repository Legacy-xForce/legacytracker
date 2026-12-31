import { mount, flushPromises, DOMWrapper } from '@vue/test-utils';
import { createPinia, setActivePinia } from 'pinia';
import { afterEach, expect, it, vi } from 'vitest';
import RidePlanner from '../components/travel/RidePlanner.vue';
import { usePeersStore } from '../stores/peers';
import { useRidesStore } from '../stores/rides';
import { jsonResponse, startSession } from './helpers';
import type { Peer } from '../lib/peers';

const person = (id: string, latitude: number | null, sharing = true): Peer => ({
    id,
    name: id,
    sharing,
    latitude,
    longitude: latitude === null ? null : 10,
    speed: 0,
    heading: null,
    recordedAt: null,
    hereSince: null,
    lastSeenAt: null,
    batteryLevel: null,
    isCharging: null,
    appVersion: null,
    homeCheckpointId: null,
    trackingIssues: []
});

afterEach(() => {
    vi.unstubAllGlobals();
    document.body.innerHTML = '';
});

it('selects only visible people within the radius and adds a named guest', async () => {
    setActivePinia(createPinia());
    vi.stubGlobal(
        'fetch',
        vi.fn(async () => jsonResponse({ checkpoints: [] }))
    );
    await startSession();
    const peers = usePeersStore();
    peers.peers = new Map(
        [person('u', 43), person('near', 43.001), person('far', 44), person('hidden', 43, false)].map((p) => [p.id, p])
    );
    const wrapper = mount(RidePlanner, { attachTo: document.body });
    await flushPromises();
    await wrapper.get('[data-open-add]').trigger('click');
    const dialog = new DOMWrapper(document.body).get('[role="dialog"]');
    const buttons = dialog.findAll('button');
    await buttons.find((b) => b.text() === 'Select people in radius')!.trigger('click');
    expect(dialog.get('[data-add-member="near"]').attributes('aria-pressed')).toBe('true');
    expect(dialog.get('[data-add-member="far"]').attributes('aria-pressed')).toBe('false');
    expect(dialog.get('[data-add-member="hidden"]').attributes('aria-pressed')).toBe('false');
    await wrapper.setProps({ cursor: { latitude: 43, longitude: 10 } });
    await buttons.find((b) => b.text() === 'Choose area on map')!.trigger('click');
    await wrapper.setProps({ cursor: { latitude: 44, longitude: 10 } });
    expect(wrapper.emitted('radius-draft')?.at(-1)?.[0]).toMatchObject({ latitude: 44, longitude: 10, radius: 5000 });
    await wrapper
        .findAll('button')
        .find((b) => b.text() === 'Use this area')!
        .trigger('click');
    const updatedDialog = new DOMWrapper(document.body).get('[role="dialog"]');
    await updatedDialog.get('select').setValue('point');
    const coordinates = updatedDialog.findAll('input[type="number"]');
    await coordinates[0].setValue('44');
    await coordinates[1].setValue('10');
    await updatedDialog
        .findAll('button')
        .find((b) => b.text() === 'Select people in radius')!
        .trigger('click');
    expect(updatedDialog.get('[data-add-member="far"]').attributes('aria-pressed')).toBe('true');
    await updatedDialog.get('input[placeholder="Guest name"]').setValue(' Pat ');
    await updatedDialog.get('form').trigger('submit');
    const rides = useRidesStore();
    const guest = rides.members.find((m) => m.manualName === 'Pat')!;
    expect(rides.members.some((m) => m.id === 'near')).toBe(true);
    expect(rides.nameOf(guest.id)).toBe('Pat');
    expect(rides.blockers.some((b) => b.userId === guest.id)).toBe(true);
    wrapper.unmount();
});
