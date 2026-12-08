<script setup lang="ts">
withDefaults(defineProps<{ loading: boolean; label?: string }>(), { label: 'Loading' });
</script>

<template>
    <div class="h-[3px]" role="progressbar" :aria-label="label" :aria-busy="loading">
        <div v-if="loading" class="bg-primary/25 relative h-full overflow-hidden">
            <div class="bg-primary absolute inset-y-0 w-1/3 animate-[calendar-progress_1.1s_ease-in-out_infinite]" />
        </div>
    </div>
</template>

<style>
@keyframes calendar-progress {
    from {
        left: -33%;
    }
    to {
        left: 100%;
    }
}
</style>
