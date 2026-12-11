<script setup lang="ts">
import PlaceLabel from '../PlaceLabel.vue';
import Icon from '../ui/Icon.vue';
import type { HistoryStop } from '../../api/history';
import { formatClock, formatTripDuration } from '../../lib/format';

defineProps<{ stop: HistoryStop }>();
</script>

<template>
    <!-- One stay between trips: where they were, and from when to when. -->
    <div class="bg-surface-container rounded-md px-3.5 py-3" data-stop>
        <div class="flex items-center gap-3">
            <span
                class="bg-surface-container-highest text-on-surface-variant flex size-9 shrink-0 items-center justify-center rounded-full"
            >
                <Icon name="place" :size="20" />
            </span>
            <div class="min-w-0 flex-1">
                <PlaceLabel
                    class="type-body-md"
                    :subject="`stop:${stop.startAt}`"
                    :latitude="stop.latitude"
                    :longitude="stop.longitude"
                />
                <p class="type-body-sm text-on-surface-variant mt-0.5 tabular-nums">
                    {{ formatClock(stop.startAt) }}–{{ formatClock(stop.endAt) }} ·
                    {{ formatTripDuration(stop.durationSeconds) }}
                </p>
            </div>
        </div>
    </div>
</template>
