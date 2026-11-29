import { mount } from '@vue/test-utils';
import { describe, expect, it } from 'vitest';
import AppSwitcher from '../components/AppSwitcher.vue';

describe('AppSwitcher', () => {
    it('shows the Legacy Apps grid with a GitHub badge on each app', async () => {
        const switcher = mount(AppSwitcher, { props: { current: 'tracker' } });
        const trigger = switcher.get('button');
        expect(trigger.attributes('aria-label')).toBe('Legacy apps');
        expect(trigger.findAll('circle')).toHaveLength(9);

        await trigger.trigger('click');
        const menu = switcher.get('[role="menu"]');
        expect(menu.text()).toContain('Legacy Apps');

        const apps = menu.findAll('a[role="menuitem"]');
        expect(apps.map((a) => a.text())).toEqual(['Calendar', 'Tracker', 'Auth', 'Casino']);
        expect(apps.map((a) => a.attributes('href'))).toEqual([
            'https://calendar.legacy-group.tech',
            window.location.origin,
            'https://auth.legacy-group.tech',
            'https://casino.legacy-group.tech'
        ]);
        expect(apps.every((a) => a.attributes('target') === undefined)).toBe(true);
        expect(apps[1].attributes('aria-current')).toBe('page');

        // Each tile carries a GitHub badge for its own repository.
        const github = menu.findAll('a').filter((a) => a.attributes('href')?.includes('github.com'));
        expect(github.map((a) => a.attributes('href'))).toEqual([
            'https://github.com/Legacy-xForce/legacy-calendar',
            'https://github.com/Legacy-xForce/legacytracker',
            'https://github.com/Legacy-xForce/legacy-auth',
            'https://github.com/Legacy-xForce/legacy-casino'
        ]);
        expect(github.every((a) => a.attributes('target') === '_blank')).toBe(true);
        expect(github.every((a) => a.attributes('rel') === 'noopener noreferrer')).toBe(true);
    });
});
