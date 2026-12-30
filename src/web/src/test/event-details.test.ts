/// <reference types="node" />
import { readFileSync } from 'node:fs';
import { resolve } from 'node:path';
import { mount } from '@vue/test-utils';
import { describe, expect, it } from 'vitest';
import EventDetails from '../components/map/EventDetails.vue';
import { isCalendarEventId } from '../lib/calendar-ride';
import { eventUrl, type CalendarEvent } from '../lib/events';

const NOW = Date.UTC(2026, 11, 29, 10);

function event(overrides: Partial<CalendarEvent> = {}): CalendarEvent {
    return {
        id: '42',
        title: 'Party',
        startTime: NOW + 60 * 60 * 1000,
        endTime: null,
        color: '#ff0000',
        location: 'Piazza Duomo, Milano',
        attendees: [
            { id: 'u1', name: 'Ada', pictureUrl: null },
            { id: 'u2', name: 'Bob', pictureUrl: null }
        ],
        point: [45.1, 9.2],
        ...overrides
    };
}

describe('EventDetails', () => {
    it('shows a few attendee pills and expands the rest', async () => {
        const attendees = [
            ...event().attendees,
            { id: 'u3', name: 'Cleo', pictureUrl: null },
            { id: 'u4', name: 'Dan', pictureUrl: null },
            { id: 'u5', name: 'Eve', pictureUrl: null }
        ];
        const wrapper = mount(EventDetails, { props: { event: event({ attendees }), now: NOW } });
        const toggle = wrapper.get('button[aria-expanded]');
        expect(wrapper.text()).toContain('5 going');
        expect(toggle.text()).toBe('+2 more');
        expect(toggle.attributes('aria-expanded')).toBe('false');

        const pills = wrapper.findAll('ul li').filter((li) => !li.find('button').exists());
        expect(pills).toHaveLength(3);
        expect(pills[0].text()).toContain('Ada');
        expect(pills[1].text()).toContain('Bob');
        for (const pill of pills) expect(pill.classes()).toContain('rounded-full');

        await toggle.trigger('click');
        expect(toggle.attributes('aria-expanded')).toBe('true');
        expect(toggle.text()).toBe('Show less');
        expect(wrapper.text()).toContain('Dan');
        expect(wrapper.text()).toContain('Eve');

        await toggle.trigger('click');
        expect(toggle.attributes('aria-expanded')).toBe('false');
        expect(wrapper.text()).not.toContain('Dan');
        expect(wrapper.text()).toContain('Ada');
    });

    it('shows all attendees without a toggle when there are three or fewer', () => {
        const wrapper = mount(EventDetails, { props: { event: event(), now: NOW } });
        expect(wrapper.findAll('ul li')).toHaveLength(2);
        expect(wrapper.find('button[aria-expanded]').exists()).toBe(false);
    });

    it('offers directions, both ride legs and the Legacy Calendar button', async () => {
        const wrapper = mount(EventDetails, { props: { event: event(), now: NOW } });
        const links = wrapper.findAll('a');

        const go = links.find((link) => link.text() === 'Go')!;
        expect(go.attributes('href')).toContain('destination=45.1,9.2');
        expect(go.attributes('target')).toBe('_blank');
        expect(go.classes()).toContain('primary-action');

        const calendar = links.find((link) => link.text().includes('Open in Legacy Calendar'))!;
        expect(calendar.attributes('href')).toBe(eventUrl(event()));
        expect(calendar.attributes('target')).toBe('_blank');
        expect(calendar.classes()).toContain('bg-secondary-container');
        expect(calendar.classes()).toContain('rounded-full');

        const there = wrapper.get('[data-ride-leg="outbound"]');
        const home = wrapper.get('[data-ride-leg="return"]');
        expect(there.text()).toContain('Ride there');
        expect(home.text()).toContain('Ride home');
        expect(there.classes()).toContain('bg-secondary-container');
        await there.trigger('click');
        await home.trigger('click');
        expect(wrapper.emitted('ride')).toEqual([['outbound'], ['return']]);
    });

    it('uses the address when there are no coordinates and hides Go without either', () => {
        const byAddress = mount(EventDetails, { props: { event: event({ point: null }), now: NOW } });
        const href = byAddress
            .findAll('a')
            .find((link) => link.text() === 'Go')!
            .attributes('href')!;
        expect(href).toContain('destination=Piazza%20Duomo%2C%20Milano');

        const nowhere = mount(EventDetails, {
            props: { event: event({ point: null, location: null }), now: NOW }
        });
        expect(nowhere.findAll('a').some((link) => link.text() === 'Go')).toBe(false);
    });

    it('only offers ride buttons for a Calendar event id', () => {
        expect(isCalendarEventId('42')).toBe(true);
        expect(isCalendarEventId('0')).toBe(false);
        const wrapper = mount(EventDetails, { props: { event: event({ id: 'not-numeric' }), now: NOW } });
        expect(wrapper.find('[data-ride-leg="outbound"]').exists()).toBe(false);
    });

    it('keeps Mapbox layers crisp and the popup close hover themed', () => {
        const css = readFileSync(resolve(process.cwd(), 'src/style.css'), 'utf8');
        expect(css).toContain('.mapboxgl-marker,\n.mapboxgl-popup {\n    will-change: auto;');
        const hoverStart = css.indexOf('.mapboxgl-popup-close-button:hover');
        const hover = css.slice(hoverStart, css.indexOf('}', hoverStart) + 1);
        expect(hover).toContain('color: var(--color-on-surface-variant)');
        expect(hover).not.toMatch(/#fff|#eee|\bwhite\b/i);
    });
});
