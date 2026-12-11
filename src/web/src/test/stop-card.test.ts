import { mount } from '@vue/test-utils';
import { createPinia, setActivePinia } from 'pinia';
import { beforeEach, describe, expect, it } from 'vitest';
import StopCard from '../components/history/StopCard.vue';
import type { HistoryStop } from '../api/history';

beforeEach(() => {
    setActivePinia(createPinia());
});

describe('StopCard', () => {
    it('shows the arrived and left times with how long the stay lasted', () => {
        const stop: HistoryStop = {
            startAt: new Date(2026, 9, 15, 8, 30).getTime(),
            endAt: new Date(2026, 9, 15, 10, 15).getTime(),
            durationSeconds: 105 * 60,
            latitude: 45.07,
            longitude: 7.68,
            pointCount: 4
        };
        const card = mount(StopCard, {
            props: { stop },
            global: { stubs: { PlaceLabel: true } }
        });
        expect(card.get('[data-stop]').text()).toContain('08:30–10:15');
        expect(card.get('[data-stop]').text()).toContain('1h 45m');
    });
});
