<script setup lang="ts">
import { computed } from 'vue';
import Icon from '../ui/Icon.vue';
import IconButton from '../ui/IconButton.vue';
import SegmentedControl from '../ui/SegmentedControl.vue';
import Switch from '../ui/Switch.vue';
import { formatClock } from '../../lib/format';
import type { IconName } from '../../lib/icons';
import type { RideDirection } from '../../lib/ride-plan';
import { useRidesStore } from '../../stores/rides';

const emit = defineEmits<{ place: []; depart: [] }>();
const rides = useRidesStore();
const DIRECTIONS = [
    { id: 'to_place', label: 'Going there', icon: 'nearMe' },
    { id: 'from_place', label: 'Heading home', icon: 'homeFill' }
] as const satisfies readonly { id: RideDirection; label: string; icon: IconName }[];
const going = computed(() => rides.direction === 'to_place');
const departureLabel = computed(() => {
    if (rides.departAt === null) return 'Leave now';
    const day = new Date(rides.departAt).toDateString() === new Date().toDateString() ? '' : ' tomorrow';
    return `Leave${day} at ${formatClock(rides.departAt)}`;
});
</script>

<template>
    <section class="space-y-3" aria-label="Trip">
        <SegmentedControl
            v-if="!rides.calendar"
            kind="direction"
            label="Direction"
            :options="DIRECTIONS"
            :value="rides.direction"
            @select="rides.setDirection"
        />

        <div v-if="rides.calendar" class="flex items-center justify-between gap-3 px-1">
            <span class="type-label-lg">Ignore previous plan</span>
            <Switch
                label="Ignore previous plan"
                :model-value="rides.ignorePreviousPlan"
                @update:model-value="rides.setIgnorePreviousPlan"
            />
        </div>

        <div v-if="rides.calendar" class="flex items-center justify-between gap-3 px-1">
            <span class="type-label-lg">All cars always needed</span>
            <Switch
                label="All cars always needed"
                :model-value="rides.allCarsAlwaysNeeded"
                @update:model-value="rides.setAllCarsAlwaysNeeded"
            />
        </div>

        <div class="flex items-center justify-between gap-3 px-1">
            <span class="type-label-lg">Avoid highways</span>
            <Switch
                label="Avoid highways"
                :model-value="rides.avoidHighways"
                @update:model-value="rides.setAvoidHighways"
            />
        </div>

        <div class="bg-surface-container-high overflow-hidden rounded-lg">
            <button
                type="button"
                class="hover:bg-on-surface/5 flex w-full items-center gap-3 px-3.5 py-3 text-left"
                data-open-place
                @click="emit('place')"
            >
                <span
                    class="flex size-10 shrink-0 items-center justify-center rounded-full text-white"
                    :class="rides.place ? 'bg-arrival' : 'bg-outline'"
                >
                    <Icon name="flag" :size="22" />
                </span>
                <span class="min-w-0 flex-1">
                    <span class="type-label-md text-on-surface-variant block">{{
                        going ? 'Going to' : 'Leaving from'
                    }}</span>
                    <span class="type-title-md block truncate font-bold" :class="{ 'text-primary': !rides.place }">
                        {{
                            rides.place
                                ? [rides.place.emoji, rides.place.name].filter(Boolean).join(' ')
                                : 'Choose a place'
                        }}
                    </span>
                    <span class="type-body-sm text-on-surface-variant block truncate">
                        {{
                            going
                                ? rides.calendar
                                    ? 'Pickup defaults to home'
                                    : 'Everyone is picked up where they are'
                                : 'Everyone is dropped at their own home'
                        }}
                    </span>
                </span>
                <Icon name="chevronRight" class="text-on-surface-variant" />
            </button>
            <div class="bg-outline-variant ml-[66px] h-px" />
            <div class="flex items-center pr-1">
                <button
                    type="button"
                    class="hover:bg-on-surface/5 flex min-h-12 min-w-0 flex-1 items-center gap-3 px-3.5 text-left"
                    data-open-depart
                    @click="emit('depart')"
                >
                    <span class="text-on-surface-variant flex w-10 shrink-0 justify-center"
                        ><Icon name="schedule" :size="22"
                    /></span>
                    <span class="type-title-sm min-w-0 flex-1 truncate font-semibold">
                        {{ departureLabel }}
                    </span>
                    <span v-if="rides.departAt === null" class="type-label-lg text-primary pr-2">Change</span>
                </button>
                <IconButton
                    v-if="rides.departAt !== null"
                    icon="close"
                    label="Leave now"
                    :icon-size="20"
                    data-leave-now
                    @click="rides.setDepartAt(null)"
                />
            </div>
        </div>
    </section>
</template>
