<script setup lang="ts">
import Icon from './Icon.vue';
import type { IconName } from '../../lib/icons';

withDefaults(
    defineProps<{
        icon: IconName;
        /** The accessible name; also the tooltip unless `title` says otherwise. */
        label: string;
        title?: string;
        iconSize?: number;
        iconClass?: string | Record<string, boolean>;
        size?: 'sm' | 'md' | 'lg';
        variant?: 'plain' | 'muted' | 'subtle' | 'primary' | 'filled' | 'tonal';
    }>(),
    { iconSize: 24, size: 'md', variant: 'plain' }
);

const SIZES = { sm: 'size-7', md: 'size-10', lg: 'size-14' } as const;
const VARIANTS = {
    plain: 'hover:bg-on-surface/6',
    muted: 'text-on-surface-variant hover:bg-on-surface/6',
    subtle: 'text-on-surface-variant hover:bg-on-surface/10',
    primary: 'text-primary hover:bg-on-surface/6',
    filled: 'primary-action hover:brightness-110',
    tonal: 'secondary-action hover:brightness-110'
} as const;
</script>

<template>
    <button
        type="button"
        :aria-label="label"
        :title="title ?? label"
        class="flex shrink-0 items-center justify-center rounded-full disabled:opacity-50"
        :class="[SIZES[size], VARIANTS[variant]]"
    >
        <Icon :name="icon" :size="iconSize" :class="iconClass" />
    </button>
</template>
