<script setup lang="ts">
import { ref } from 'vue';
import { useModal } from '../../lib/focus';

/** A full-screen sheet on phones unless centred: scrim, focus trap and Escape. */
const props = defineProps<{
    labelledby: string;
    describedby?: string;
    centered?: boolean;
    z?: number;
    escapeAction?: () => void;
}>();
const emit = defineEmits<{ close: [] }>();

const panel = ref<HTMLElement | null>(null);
useModal(panel, undefined, () => (props.escapeAction ? props.escapeAction() : emit('close')));
</script>

<template>
    <Teleport to="body">
        <div
            class="fixed inset-0 flex justify-center"
            :class="
                centered
                    ? 'bg-scrim/60 items-center p-6 backdrop-blur-2xl'
                    : 'bg-scrim/32 items-stretch sm:items-center sm:p-6'
            "
            :style="{ zIndex: z ?? 1900 }"
            @click.self="emit('close')"
        >
            <section
                ref="panel"
                tabindex="-1"
                role="dialog"
                aria-modal="true"
                :aria-labelledby="labelledby"
                :aria-describedby="describedby"
                class="bg-surface-container scroll-panel shadow-level-3 flex w-full flex-col overflow-y-auto outline-none"
                :class="centered ? 'max-h-full max-w-sm rounded-xl' : 'sm:max-h-[90vh] sm:max-w-lg sm:rounded-xl'"
            >
                <slot />
            </section>
        </div>
    </Teleport>
</template>
