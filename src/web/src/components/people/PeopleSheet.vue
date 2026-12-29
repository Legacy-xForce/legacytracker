<script setup lang="ts">
import { computed, ref } from 'vue';

const props = defineProps<{
    /** Wide screens get a floating side panel; narrow ones the app's bottom sheet. */
    wide: boolean;
    /** Collapsed, the sheet still shows its header, so it is obvious there's something to pull up. */
    collapsedHeight: number;
    expandedHeight: number;
    /** The ride planner has a third snap point above its resting height. */
    fullHeight?: number;
    planner?: boolean;
}>();
const expanded = defineModel<boolean>('expanded', { required: true });
const full = defineModel<boolean>('full', { default: false });

const dragHeight = ref<number | null>(null);
let start: { y: number; height: number } | null = null;
let last = { y: 0, time: 0, velocity: 0 };

const stops = computed(() =>
    props.fullHeight && props.fullHeight > props.expandedHeight
        ? [props.collapsedHeight, props.expandedHeight, props.fullHeight]
        : [props.collapsedHeight, props.expandedHeight]
);
const restingHeight = computed(
    () => (full.value && props.fullHeight) || (expanded.value ? props.expandedHeight : props.collapsedHeight)
);
const height = computed(() => dragHeight.value ?? restingHeight.value);

function snap(index: number) {
    expanded.value = index > 0;
    full.value = index > 1;
}

function cycle() {
    snap((stops.value.indexOf(restingHeight.value) + 1) % stops.value.length);
}

function onPointerDown(event: PointerEvent) {
    // Buttons in the header (back) keep their own meaning.
    if (props.wide || (event.target as Element).closest('button')) return;
    start = { y: event.clientY, height: height.value };
    last = { y: event.clientY, time: event.timeStamp, velocity: 0 };
    (event.currentTarget as Element).setPointerCapture(event.pointerId);
}

function onPointerMove(event: PointerEvent) {
    if (!start) return;
    const dy = event.clientY - start.y;
    if (dragHeight.value === null && Math.abs(dy) < 6) return;
    dragHeight.value = Math.min(stops.value.at(-1)!, Math.max(props.collapsedHeight, start.height - dy));
    const elapsed = event.timeStamp - last.time;
    if (elapsed > 0) last = { y: event.clientY, time: event.timeStamp, velocity: (event.clientY - last.y) / elapsed };
}

function onPointerUp() {
    if (!start) return;
    start = null;
    const dragged = dragHeight.value;
    if (dragged === null) {
        cycle();
        return;
    }
    const heights = stops.value;
    const nearest = heights.reduce(
        (best, point, index) => (Math.abs(point - dragged) < Math.abs(heights[best] - dragged) ? index : best),
        0
    );
    if (last.velocity < -0.5) snap(Math.min(heights.length - 1, nearest + Number(heights[nearest] < dragged)));
    else if (last.velocity > 0.5) snap(Math.max(0, nearest - Number(heights[nearest] > dragged)));
    else snap(nearest);
    dragHeight.value = null;
}
</script>

<template>
    <section
        v-if="wide"
        class="bg-surface-container-low shadow-level-3 absolute top-3 bottom-3 left-3 z-[1000] flex w-[380px] flex-col overflow-hidden rounded-xl"
    >
        <header class="flex h-[68px] shrink-0 items-center px-5">
            <slot name="header" />
        </header>
        <div class="scroll-panel min-h-0 flex-1 overflow-y-auto">
            <slot />
        </div>
    </section>
    <section
        v-else
        class="bg-surface-container-low shadow-level-3 absolute inset-x-0 bottom-0 z-[1000] flex flex-col overflow-hidden rounded-t-xl"
        :class="{ 'ease-standard duration-long transition-[height]': dragHeight === null }"
        :style="{ height: `${height}px` }"
    >
        <header
            class="flex shrink-0 cursor-grab touch-none flex-col items-center select-none"
            :class="planner ? 'h-7' : 'h-[68px]'"
            :role="planner ? 'button' : undefined"
            :tabindex="planner ? 0 : undefined"
            :aria-label="planner ? 'Resize ride planner' : undefined"
            @keydown.enter.self.prevent="cycle"
            @keydown.space.self.prevent="cycle"
            @pointerdown="onPointerDown"
            @pointermove="onPointerMove"
            @pointerup="onPointerUp"
            @pointercancel="onPointerUp"
        >
            <span class="bg-on-surface-variant/40 mt-2.5 h-1 w-9 rounded-full" />
            <div v-if="!planner" class="flex w-full flex-1 items-center px-5">
                <slot name="header" />
            </div>
        </header>
        <div class="scroll-panel min-h-0 flex-1 overflow-y-auto pb-[env(safe-area-inset-bottom)]">
            <slot />
        </div>
    </section>
</template>
