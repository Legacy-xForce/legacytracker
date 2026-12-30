<script setup lang="ts" generic="T extends string">
import Icon from './Icon.vue';
import type { IconName } from '../../lib/icons';

defineProps<{
    kind: 'direction' | 'mode' | 'role' | 'map-style';
    label: string;
    options: readonly { id: T; label: string; icon: IconName }[];
    value: T;
    dense?: boolean;
}>();
const emit = defineEmits<{ select: [T] }>();
</script>

<template>
    <div
        class="bg-surface-container-highest relative flex rounded-full p-1"
        :class="dense ? 'h-11' : 'h-[50px]'"
        role="group"
        :aria-label="label"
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
            class="type-label-lg ease-emphasized-decelerate duration-long relative flex min-w-0 flex-1 items-center justify-center gap-2 rounded-full px-2 transition-colors"
            :class="option.id === value ? 'font-bold text-black' : 'text-on-surface-variant font-medium'"
            :role="kind === 'map-style' ? 'menuitemradio' : undefined"
            :aria-checked="kind === 'map-style' ? option.id === value : undefined"
            :aria-pressed="kind !== 'map-style' ? option.id === value : undefined"
            :data-direction="kind === 'direction' ? option.id : undefined"
            :data-mode="kind === 'mode' ? option.id : undefined"
            :data-role="kind === 'role' ? option.id : undefined"
            @click="emit('select', option.id)"
        >
            <Icon :name="option.icon" :size="18" />
            <span class="truncate">{{ option.label }}</span>
        </button>
    </div>
</template>
