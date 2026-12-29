<script setup lang="ts">
import { computed } from 'vue';
import UserAvatar from '../UserAvatar.vue';
import Icon from '../ui/Icon.vue';
import IconButton from '../ui/IconButton.vue';
import { formatClock, formatDistance, formatTripDuration } from '../../lib/format';
import { extraMinutes, groupStops, type RideCar, type RideStop } from '../../lib/ride-plan';
import { showToast } from '../../lib/toast';
import { MAX_PASSENGER_SEATS, useRidesStore } from '../../stores/rides';

const props = defineProps<{ car: RideCar; color: string }>();
const rides = useRidesStore();
const rows = computed(() => groupStops(props.car.stops).map(stopText));

function stopText(group: RideStop[]) {
    const description = rides.describeStopGroup(group);
    const separator = description.indexOf(' · ');
    const title = description.slice(0, separator);
    let subtitle = description.slice(separator + 3);
    const stop = group[0];
    if (stop.type !== 'destination' && stop.source === 'live' && subtitle.startsWith(stop.label)) {
        subtitle = `Live position${subtitle.slice(stop.label.length)}`;
    }
    return { title, subtitle, stops: group, stop };
}

function openable(url: string): boolean {
    return /^https:\/\//.test(url);
}

async function copyLink(car: RideCar) {
    try {
        await navigator.clipboard.writeText(car.googleMapsUrl);
        showToast('Link copied');
    } catch {
        showToast('Could not copy the link');
    }
}

function carSummary(car: RideCar): string {
    const extra = extraMinutes(car);
    return `${car.seatsUsed} of ${car.seatsTotal} seats · ${formatDistance(car.totalDistanceM)}${extra > 0 ? ` · +${extra} min for riders` : ''}`;
}
</script>

<template>
    <li
        class="bg-surface-container-high overflow-hidden rounded-lg"
        :data-car="car.driverId"
        :style="{ '--ride-car-color': color }"
    >
        <header
            class="flex items-center gap-3 px-3.5 py-3"
            style="background: color-mix(in srgb, var(--ride-car-color) 16%, transparent)"
        >
            <UserAvatar
                :user-id="car.driverId"
                :name="rides.nameOf(car.driverId)"
                :size="40"
                :ring-color="color"
                :ring-width="2.5"
            />
            <div class="min-w-0 flex-1">
                <h4 class="type-title-md truncate font-bold">
                    {{ rides.nameOf(car.driverId) === 'You' ? 'Your car' : `${rides.nameOf(car.driverId)}’s car` }}
                </h4>
                <div class="flex gap-0.5" aria-hidden="true">
                    <Icon
                        v-for="seat in Math.min(car.seatsTotal, MAX_PASSENGER_SEATS)"
                        :key="seat"
                        :name="seat <= car.seatsUsed ? 'personFill' : 'person'"
                        :size="16"
                        :class="seat <= car.seatsUsed ? 'text-(--ride-car-color)' : 'text-outline'"
                    />
                </div>
            </div>
            <span class="type-title-lg shrink-0 font-extrabold tabular-nums">{{
                formatTripDuration(car.totalDurationS)
            }}</span>
        </header>
        <p class="type-body-sm text-on-surface-variant px-3.5 pt-2.5">{{ carSummary(car) }}</p>
        <ol class="px-3.5 pt-3 pb-1">
            <li v-for="(row, stopIndex) in rows" :key="stopIndex" class="group grid grid-cols-[44px_36px_1fr] gap-x-1">
                <time
                    :datetime="new Date(row.stop.eta).toISOString()"
                    class="type-label-md pt-1.5 font-bold tabular-nums"
                    >{{ formatClock(row.stop.eta) }}</time
                >
                <div class="relative flex justify-center pt-0.5 pb-3 group-last:pb-0" aria-hidden="true">
                    <span
                        class="absolute inset-y-0 w-0.5 bg-(--ride-car-color) opacity-50 group-first:top-3.5 group-last:bottom-auto group-last:h-3.5 group-only:hidden"
                    />
                    <span
                        v-if="row.stop.type === 'start'"
                        class="bg-surface-container-high relative mt-1 size-5 rounded-full border-4 border-(--ride-car-color)"
                    />
                    <span
                        v-else-if="row.stop.type === 'destination'"
                        class="relative grid size-[26px] place-items-center rounded-full bg-(--ride-car-color) text-white"
                        ><Icon name="flag" :size="15"
                    /></span>
                    <span v-else class="relative flex flex-col">
                        <UserAvatar
                            v-for="(stop, avatarIndex) in row.stops.slice(0, 3)"
                            :key="stop.userId"
                            :user-id="stop.userId"
                            :name="rides.nameOf(stop.userId)"
                            :size="26"
                            :ring-color="color"
                            :ring-width="2"
                            :class="{ '-mt-4': avatarIndex > 0 }"
                        />
                    </span>
                </div>
                <div class="min-w-0 pt-0.5 pb-3.5 group-last:pb-0">
                    <p class="type-body-md font-bold">{{ row.title }}</p>
                    <p class="type-body-sm text-on-surface-variant">{{ row.subtitle }}</p>
                </div>
            </li>
        </ol>
        <div class="flex gap-2 px-3.5 pt-2 pb-3.5">
            <a
                v-if="openable(car.googleMapsUrl)"
                :href="car.googleMapsUrl"
                target="_blank"
                rel="noopener noreferrer"
                class="bg-primary text-on-primary type-label-lg flex min-h-11 flex-1 items-center justify-center gap-2 rounded-full px-3 text-center font-semibold"
                data-open-maps
            >
                <Icon name="navigation" :size="18" /> Navigate in Google Maps
            </a>
            <IconButton
                icon="link"
                label="Copy the route link"
                class="border-outline-variant min-h-11 min-w-11 border"
                :icon-size="20"
                data-copy-link
                @click="copyLink(car)"
            />
        </div>
    </li>
</template>
