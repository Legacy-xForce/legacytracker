import { mount } from '@vue/test-utils';
import { afterEach, describe, expect, it, vi } from 'vitest';
import { nextTick } from 'vue';
import { createMemoryHistory, createRouter } from 'vue-router';
import App from '../App.vue';

let closeSite: (() => void) | undefined;

afterEach(() => {
    closeSite?.();
    closeSite = undefined;
    sessionStorage.clear();
    vi.unstubAllGlobals();
});

async function openSite(userAgent: string, maxTouchPoints: number, path = '/login') {
    closeSite?.();
    vi.stubGlobal('navigator', { userAgent, maxTouchPoints });

    const page = { template: '<main>Page</main>' };
    const router = createRouter({
        history: createMemoryHistory(),
        routes: [
            { path: '/login', name: 'login', component: page },
            { path: '/callback', name: 'callback', component: page }
        ]
    });
    await router.push(path);
    const app = document.createElement('div');
    app.id = 'app';
    document.body.append(app);
    const wrapper = mount(App, { attachTo: app, global: { plugins: [router] } });
    closeSite = () => {
        wrapper.unmount();
        app.remove();
    };
    await nextTick();
    return app;
}

const dialog = () => document.querySelector<HTMLElement>('[role="dialog"]');

describe('mobile app prompt', () => {
    it('targets the Android app and provides an APK fallback', async () => {
        await openSite('Mozilla/5.0 (Linux; Android 15)', 5);
        const [open, install] = dialog()!.querySelectorAll('a');
        const releases = 'https://github.com/Legacy-xForce/legacytracker/releases/latest';
        expect(open.getAttribute('href')).toBe(
            `intent://app#Intent;scheme=com.legacy.legacytracker.open;package=com.legacy.legacytracker;S.browser_fallback_url=${encodeURIComponent(releases)};end`
        );
        expect(install.getAttribute('href')).toBe(releases);
    });

    it.each(['Mozilla/5.0 (iPhone)', 'Mozilla/5.0 (Macintosh; Intel Mac OS X 10_15_7)'])(
        'links to the iOS app for a touch device reporting %s',
        async (userAgent) => {
            await openSite(userAgent, 5);
            expect(dialog()?.querySelector('a')?.getAttribute('href')).toBe('com.legacy.legacytracker.open://app');
        }
    );

    it('skips desktop browsers and the sign-in callback', async () => {
        await openSite('Mozilla/5.0 (Macintosh; Intel Mac OS X 10_15_7)', 0);
        expect(dialog()).toBeNull();

        await openSite('Mozilla/5.0 (iPhone)', 5, '/callback');
        expect(dialog()).toBeNull();
    });

    it('dismisses the dialog and remembers the choice on reload in the same tab', async () => {
        const app = await openSite('Mozilla/5.0 (iPhone)', 5);
        const continueOnWeb = dialog()!.querySelector('button')!;
        expect(continueOnWeb.textContent?.trim()).toBe('Continue on web');
        expect(document.activeElement).toBe(continueOnWeb);
        expect(app.hasAttribute('inert')).toBe(true);

        continueOnWeb.click();
        await nextTick();
        expect(dialog()).toBeNull();
        expect(app.hasAttribute('inert')).toBe(false);

        await openSite('Mozilla/5.0 (iPhone)', 5);
        expect(dialog()).toBeNull();
    });
});
