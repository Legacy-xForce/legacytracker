<script setup lang="ts" generic="T extends string">
import Icon from './Icon.vue';
import type { IconName } from '../../lib/icons';

defineProps<{
    kind: 'direction' | 'mode' | 'role' | 'map-style';
    label: string;
    options: readonly { id: T; label: string; icon: IconName }[];
    value: T;
    dense?: boolean;
    raised?: boolean;
}>();
const emit = defineEmits<{ select: [T] }>();
</script>

<template>
    <div
        class="bg-surface-container-highest relative flex rounded-full p-1"
        :class="[dense ? 'h-11' : 'h-[50px]', { 'recessed-track': raised }]"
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
                <span
                    class="bg-action-primary shadow-level-1 duration-short block h-full rounded-full transition-transform"
                    :class="{ 'raised-control raised-thumb': raised }"
                />
            </span>
        </span>
        <button
            v-for="option in options"
            :key="option.id"
            type="button"
            class="type-label-lg ease-emphasized-decelerate duration-long relative flex min-w-0 flex-1 items-center justify-center gap-2 rounded-full px-2 transition-[color,transform]"
            :class="[
                option.id === value ? 'font-bold text-black' : 'text-on-surface-variant font-medium',
                { 'active:translate-y-px': raised }
            ]"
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

<style scoped>
.recessed-track {
    --shadow-level-inset:
        inset 0 -1px rgb(255 255 255 / 12%), inset 0 2px 3px color-mix(in srgb, var(--color-shadow) 42%, transparent);
    background-image: linear-gradient(to bottom, color-mix(in srgb, var(--color-shadow) 16%, transparent), transparent);
    box-shadow: var(--shadow-level-inset);
}

.recessed-track:has(button:active) .raised-thumb {
    transform: translateY(1px) scale(0.98);
}
</style>
