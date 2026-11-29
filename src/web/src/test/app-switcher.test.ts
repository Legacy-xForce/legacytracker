import { mount } from '@vue/test-utils';
import { describe, expect, it } from 'vitest';
import AppSwitcher from '../components/AppSwitcher.vue';

describe('AppSwitcher', () => {
    it('shows the Legacy Apps grid and one GitHub link for the current project', async () => {
        const switcher = mount(AppSwitcher, { props: { current: 'tracker' } });
        const trigger = switcher.get('button');
        expect(trigger.attributes('aria-label')).toBe('Legacy apps');
        expect(trigger.findAll('circle')).toHaveLength(9);

        await trigger.trigger('click');
        const menu = switcher.get('[role="menu"]');
        expect(menu.text()).toContain('Legacy Apps');

        const apps = menu.findAll('a[role="menuitem"]');
        expect(apps.map((a) => a.text())).toEqual(['Calendar', 'Tracker', 'Auth']);
        expect(apps.map((a) => a.attributes('href'))).toEqual([
            'https://calendar.legacy-group.tech',
            window.location.origin,
            'https://auth.legacy-group.tech'
        ]);
        expect(apps.every((a) => a.attributes('target') === undefined)).toBe(true);
        expect(apps[1].attributes('aria-current')).toBe('page');

        // The footer has a single GitHub icon, for this app's repository only.
        const footer = menu.findAll('a').filter((a) => a.attributes('href')?.includes('github.com'));
        expect(footer).toHaveLength(1);
        expect(footer[0].attributes('href')).toBe('https://github.com/Legacy-xForce/legacytracker');
        expect(footer[0].attributes('target')).toBe('_blank');
        expect(footer[0].attributes('rel')).toBe('noopener noreferrer');
    });
});
