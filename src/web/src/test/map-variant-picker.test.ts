/// <reference types="node" />
import { mount } from '@vue/test-utils';
import { readFileSync } from 'node:fs';
import { resolve } from 'node:path';
import { createPinia, setActivePinia } from 'pinia';
import { beforeEach, describe, expect, it } from 'vitest';
import MapVariantPicker from '../components/ui/MapVariantPicker.vue';
import { MAP_VARIANT_STORAGE_KEY } from '../lib/styles';
import { useAppearanceStore } from '../stores/appearance';

function mapRadios(): HTMLElement[] {
    const group = document.querySelector<HTMLElement>('[role="radiogroup"][aria-label="Map lighting"]');
    return group ? [...group.querySelectorAll<HTMLElement>('[role="radio"]')] : [];
}

function radio(label: string): HTMLElement {
    const found = mapRadios().find((option) => option.getAttribute('aria-label') === label);
    if (!found) throw new Error(`No map option labelled "${label}"`);
    return found;
}

describe('MapVariantPicker', () => {
    beforeEach(() => {
        localStorage.clear();
        document.body.replaceChildren();
        setActivePinia(createPinia());
    });

    function mountPicker() {
        return mount(MapVariantPicker, { attachTo: document.body });
    }

    it('offers Auto plus the four map variants, selecting Auto by default', () => {
        const wrapper = mountPicker();

        expect(mapRadios().map((option) => option.getAttribute('aria-label'))).toEqual([
            'Auto, follows the time of day',
            'Dawn',
            'Day',
            'Dusk',
            'Night'
        ]);
        expect(radio('Auto, follows the time of day').getAttribute('aria-checked')).toBe('true');
        wrapper.unmount();
    });

    it('persists the chosen variant for this device', async () => {
        const wrapper = mountPicker();

        radio('Night').click();
        await wrapper.vm.$nextTick();

        expect(useAppearanceStore().mapVariant).toBe('night');
        expect(localStorage.getItem(MAP_VARIANT_STORAGE_KEY)).toBe('night');
        expect(radio('Night').getAttribute('aria-checked')).toBe('true');
        expect(radio('Auto, follows the time of day').getAttribute('aria-checked')).toBe('false');
        wrapper.unmount();
    });
});

describe('map lighting placement', () => {
    const view = readFileSync(resolve(process.cwd(), 'src/views/MapView.vue'), 'utf8');
    const dialog = readFileSync(resolve(process.cwd(), 'src/components/ui/AppearanceDialog.vue'), 'utf8');

    it('lives in the top-right layers popover, not the Appearance dialog', () => {
        // Issue #263: both clients keep this setting with the layer choices.
        const popover = view.match(/<PopoverMenu v-model="styleMenu">[\s\S]*?<\/PopoverMenu>/)?.[0] ?? '';
        expect(popover).toContain('<MapVariantPicker />');
        expect(popover).toContain('icon="layers"');
        expect(dialog).not.toContain('MapVariantPicker');
    });
});
