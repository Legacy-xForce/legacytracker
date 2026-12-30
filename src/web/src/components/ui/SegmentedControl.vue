<script setup lang="ts" generic="T extends string | number">
import { computed } from 'vue';
import Icon from './Icon.vue';
import type { IconName } from '../../lib/icons';
import { moveFocus } from '../../lib/focus';

const props = defineProps<{
    kind?: 'direction' | 'mode' | 'role' | 'map-style' | 'period' | 'token-list' | 'panel';
    label: string;
    options: readonly { id: T; label: string; icon?: IconName; accessibleLabel?: string; descriptionId?: string }[];
    value: T;
    dense?: boolean;
    stacked?: boolean;
    iconsOnly?: boolean;
    radio?: boolean;
    panelId?: string;
}>();
const emit = defineEmits<{ select: [T] }>();
const optionRole = computed(() =>
    props.panelId ? 'tab' : props.radio ? 'radio' : props.kind === 'map-style' ? 'menuitemradio' : undefined
);

function onKeydown(event: KeyboardEvent) {
    if (!props.panelId && !props.radio) return;
    const option = moveFocus(event, 'button');
    if (!option) return;
    event.stopPropagation();
    option.click();
}
</script>

<template>
    <div
        class="bg-surface-container-highest relative flex rounded-full p-1"
        :class="dense ? 'h-11' : 'h-[50px]'"
        :role="panelId ? 'tablist' : radio ? 'radiogroup' : 'group'"
        :aria-label="label"
        @keydown="onKeydown"
    >
        <span class="pointer-events-none absolute inset-1" aria-hidden="true">
            <span
                class="ease-emphasized-decelerate duration-long block h-full transition-transform"
                :style="{
                    width: `${100 / options.length}%`,
                    transform: `translateX(${
                        Math.max(
                            0,
                            options.findIndex((option) => option.id === value)
                        ) * 100
                    }%)`
                }"
            >
                <span class="bg-action-primary shadow-level-1 block h-full rounded-full" />
            </span>
        </span>
        <button
            v-for="option in options"
            :key="option.id"
            type="button"
            class="ease-emphasized-decelerate duration-long relative flex min-w-0 flex-1 items-center justify-center rounded-full transition-colors"
            :class="[
                option.id === value ? 'font-bold text-black' : 'text-on-surface-variant font-medium',
                stacked ? 'type-label-sm flex-col gap-0.5 px-0.5' : 'type-label-lg gap-2 px-2'
            ]"
            :role="optionRole"
            :id="panelId ? `${panelId}-tab-${option.id}` : undefined"
            :aria-controls="panelId"
            :aria-label="option.accessibleLabel"
            :title="iconsOnly ? option.label : undefined"
            :aria-describedby="option.descriptionId"
            :aria-selected="panelId ? option.id === value : undefined"
            :aria-checked="radio || kind === 'map-style' ? option.id === value : undefined"
            :aria-pressed="optionRole ? undefined : option.id === value"
            :tabindex="panelId || radio ? (option.id === value ? 0 : -1) : undefined"
            :data-direction="kind === 'direction' ? option.id : undefined"
            :data-mode="kind === 'mode' ? option.id : undefined"
            :data-role="kind === 'role' ? option.id : undefined"
            :data-kind="kind === 'period' ? option.id : undefined"
            :data-everyone-tab="kind === 'token-list' && option.id === 'all' ? '' : undefined"
            :data-view="kind === 'panel' ? option.id : undefined"
            @click="emit('select', option.id)"
        >
            <Icon v-if="option.icon" :name="option.icon" :size="18" class="shrink-0" />
            <span :class="iconsOnly ? 'sr-only' : 'truncate'">{{ option.label }}</span>
        </button>
    </div>
</template>
