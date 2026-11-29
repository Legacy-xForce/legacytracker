import { mount } from '@vue/test-utils';
import { describe, expect, it } from 'vitest';
import AppSwitcher from '../components/AppSwitcher.vue';

describe('AppSwitcher', () => {
    it('links to the three apps in place and their repositories in new tabs', async () => {
        const switcher = mount(AppSwitcher, { props: { current: 'tracker' } });
        const trigger = switcher.get('button');
        expect(trigger.attributes('aria-label')).toBe('Legacy apps');
        expect(trigger.findAll('circle')).toHaveLength(9);

        await trigger.trigger('click');
        const menu = switcher.get('[role="menu"]');
        const items = menu.findAll('a[role="menuitem"]');

        const apps = items.slice(0, 3);
        expect(apps.map((a) => a.text().replace(/\s*Current$/, ''))).toEqual([
            'Legacy Calendar',
            'Legacy Tracker',
            'Legacy Auth'
        ]);
        expect(apps.map((a) => a.attributes('href'))).toEqual([
            'https://calendar.legacy-group.tech',
            window.location.origin,
            'https://auth.legacy-group.tech'
        ]);
        expect(apps.every((a) => a.attributes('target') === undefined)).toBe(true);
        expect(apps[1].attributes('aria-current')).toBe('page');

        const repos = items.slice(3);
        expect(repos.map((a) => a.attributes('href'))).toEqual([
            'https://github.com/Legacy-xForce/legacy-calendar',
            'https://github.com/Legacy-xForce/legacytracker',
            'https://github.com/Legacy-xForce/legacy-auth'
        ]);
        expect(repos.every((a) => a.attributes('target') === '_blank')).toBe(true);
        expect(repos.every((a) => a.attributes('rel') === 'noopener noreferrer')).toBe(true);
    });
});
