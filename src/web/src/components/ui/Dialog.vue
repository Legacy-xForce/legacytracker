<script setup lang="ts">
import { ref } from 'vue';
import { useModal } from '../../lib/focus';

/** A full-screen sheet on phones unless centred: scrim, focus trap and Escape. */
const props = defineProps<{
    labelledby: string;
    describedby?: string;
    centered?: boolean;
    bottomSheet?: boolean;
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
                    : bottomSheet
                      ? 'bg-scrim/32 items-end sm:items-center sm:p-6'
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
                :class="
                    centered
                        ? 'max-h-full max-w-sm rounded-xl'
                        : bottomSheet
                          ? 'bg-surface-container-low max-h-[85dvh] rounded-t-xl pb-[env(safe-area-inset-bottom)] sm:max-w-lg sm:rounded-xl'
                          : 'sm:max-h-[90vh] sm:max-w-lg sm:rounded-xl'
                "
            >
                <div
                    v-if="bottomSheet"
                    class="bg-on-surface-variant/40 mx-auto mt-2.5 mb-3.5 h-1 w-9 shrink-0 rounded-full"
                    aria-hidden="true"
                />
                <slot />
            </section>
        </div>
    </Teleport>
</template>
