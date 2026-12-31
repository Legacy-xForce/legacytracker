<script setup lang="ts">
import { computed } from 'vue';
import Icon from '../ui/Icon.vue';
import IconButton from '../ui/IconButton.vue';
import ProgressBar from '../ui/ProgressBar.vue';
import SegmentedControl from '../ui/SegmentedControl.vue';
import { formatClock, formatTripDuration, plural } from '../../lib/format';
import type { IconName } from '../../lib/icons';
import { carColorToken, longestDurationS, totalDurationS, type RideMode } from '../../lib/ride-plan';
import { useRidesStore } from '../../stores/rides';
import RideCarCard from './RideCarCard.vue';

const rides = useRidesStore();
const MODES = [
    { id: 'fastest_total', label: 'Least driving', icon: 'bolt' },
    { id: 'balanced_detours', label: 'Fair detours', icon: 'balance' }
] as const satisfies readonly { id: RideMode; label: string; icon: IconName }[];
const staleWarning = computed(() => rides.plan?.warnings.some((w) => w.code === 'stale_gps_location') ?? false);
const finishAt = computed(() => {
    const times = rides.plan?.cars.flatMap((car) => car.stops.slice(-1).map((stop) => stop.eta)) ?? [];
    return times.length ? formatClock(Math.max(...times)) : '–';
});
function tokenColor(index: number): string {
    return `var(--color-${carColorToken(index)})`;
}
</script>

<template>
    <template v-if="rides.plan">
        <div :class="{ 'opacity-50': rides.loading }" data-plan>
            <div class="flex items-end justify-between gap-3 px-1">
                <div>
                    <p class="type-label-lg text-on-surface-variant">
                        {{ rides.direction === 'to_place' ? 'Everyone arrives by' : 'Everyone is home by' }}
                    </p>
                    <h3 class="type-display-sm font-extrabold tabular-nums">{{ finishAt }}</h3>
                </div>
                <div class="type-body-sm text-on-surface-variant pb-1 text-right">
                    <p>
                        {{ plural(rides.plan.cars.length, 'car') }} ·
                        {{ formatTripDuration(totalDurationS(rides.plan)) }} of driving
                    </p>
                    <p v-if="rides.plan.estimated">Estimated times</p>
                </div>
            </div>

            <div class="flex h-3.5 flex-col justify-center">
                <ProgressBar v-if="rides.loading" loading label="Planning rides" />
            </div>
            <div v-if="rides.drivers.length >= 2" class="mb-3">
                <SegmentedControl
                    kind="mode"
                    label="Planning mode"
                    dense
                    :options="MODES"
                    :value="rides.mode"
                    @select="rides.setMode"
                />
                <p class="type-body-sm text-on-surface-variant px-1 pt-1.5">
                    {{
                        rides.mode === 'fastest_total'
                            ? 'The shortest total time behind the wheel.'
                            : `No driver gets stuck with a much longer ride. Longest: ${formatTripDuration(longestDurationS(rides.plan))}.`
                    }}
                </p>
            </div>

            <section
                v-if="rides.plan.cars.length"
                class="bg-surface-container-high mb-3 rounded-lg px-3 py-2"
                aria-label="Routes on map"
            >
                <div class="flex items-center justify-between gap-2">
                    <h4 class="type-title-sm font-bold">Routes on map</h4>
                    <button
                        type="button"
                        class="secondary-action type-label-md min-h-9 rounded-full px-3 disabled:opacity-50"
                        :disabled="!rides.visibleRoutes"
                        data-show-all-routes
                        @click="rides.showAllRoutes()"
                    >
                        Show all
                    </button>
                </div>
                <ul>
                    <li
                        v-for="(car, index) in rides.plan.cars"
                        :key="car.driverId"
                        class="flex min-h-10 items-center gap-2"
                    >
                        <span
                            class="size-3 shrink-0 rounded-full"
                            :style="{ background: tokenColor(index) }"
                            aria-hidden="true"
                        />
                        <span class="type-body-md min-w-0 flex-1 truncate">{{ rides.nameOf(car.driverId) }}</span>
                        <IconButton
                            :icon="
                                !rides.visibleRoutes || rides.visibleRoutes.has(car.driverId)
                                    ? 'visibility'
                                    : 'visibilityOff'
                            "
                            :label="`Show route for ${rides.objectOf(car.driverId)} on map`"
                            :aria-pressed="!rides.visibleRoutes || rides.visibleRoutes.has(car.driverId)"
                            :data-toggle-route="car.driverId"
                            :icon-size="18"
                            @click="rides.toggleRoute(car.driverId)"
                        />
                        <button
                            type="button"
                            class="type-label-md min-h-10 rounded-full px-3"
                            :class="
                                rides.soloRoute === car.driverId
                                    ? 'primary-action'
                                    : 'text-primary hover:bg-on-surface/5'
                            "
                            :aria-label="`Show only the route for ${rides.objectOf(car.driverId)}`"
                            :aria-pressed="rides.soloRoute === car.driverId"
                            :data-solo-route="car.driverId"
                            @click="rides.showOnlyRoute(car.driverId)"
                        >
                            Only
                        </button>
                    </li>
                </ul>
            </section>

            <section
                v-if="rides.changes"
                class="bg-surface-container mb-3 space-y-2 rounded-xl p-3"
                aria-label="Changes from Calendar"
            >
                <h3 class="type-title-sm font-bold">Changes from Calendar</h3>
                <p v-if="!rides.changes.length" class="type-body-sm">No assignment changes</p>
                <ul v-else class="type-body-sm space-y-1">
                    <li
                        v-for="(change, index) in rides.changes"
                        :key="index"
                        :class="
                            change.action === 'add'
                                ? 'text-green-700 dark:text-green-300'
                                : 'text-red-700 dark:text-red-300'
                        "
                    >
                        <span aria-hidden="true">{{ change.action === 'add' ? '+' : '−' }}</span>
                        <span class="sr-only">{{ change.action === 'add' ? 'Added' : 'Removed' }} </span>
                        {{ change.text }}
                    </li>
                </ul>
            </section>
            <ul v-if="rides.plan.warnings.length" class="mb-3 space-y-2" data-warnings>
                <li
                    v-for="(warning, index) in rides.plan.warnings"
                    :key="`${warning.code}-${warning.userId ?? ''}-${index}`"
                    class="bg-surface-container-high type-body-md flex items-start gap-2 rounded-lg px-3 py-2"
                >
                    <Icon name="error" :size="20" class="text-on-surface-variant mt-0.5" />
                    <span>{{ rides.describeWarning(warning) }}</span>
                </li>
            </ul>
            <button
                v-if="staleWarning"
                class="text-primary type-label-lg hover:bg-on-surface/5 mb-3 flex items-center gap-1 rounded-full px-3 py-2"
                :disabled="rides.loading"
                data-refresh-positions
                @click="rides.refreshPositions()"
            >
                <Icon name="refresh" :size="18" /> Refresh positions
            </button>

            <ul class="space-y-3">
                <RideCarCard
                    v-for="(car, index) in rides.plan.cars"
                    :key="car.driverId"
                    :car="car"
                    :color="tokenColor(index)"
                />
            </ul>
            <p
                v-if="!rides.plan.optimal && !rides.plan.warnings.some((w) => w.code === 'solver_timeout')"
                class="type-body-sm text-on-surface-variant mt-3 px-1"
            >
                {{ rides.describeWarning({ code: 'solver_timeout', message: '', userId: null }) }}
            </p>
        </div>
    </template>
    <div v-else-if="rides.loading" role="status">
        <span class="sr-only">Planning rides</span>
        <div class="space-y-3.5 motion-safe:animate-pulse" aria-hidden="true">
            <div class="px-1">
                <div class="bg-surface-container-highest mb-2 h-3.5 w-33 rounded-full" />
                <div class="flex items-end justify-between">
                    <div class="bg-surface-container-highest h-8.5 w-22.5 rounded-full" />
                    <div class="bg-surface-container-highest h-3.5 w-24 rounded-full" />
                </div>
            </div>
            <div class="bg-surface-container rounded-lg p-3.5">
                <div class="mb-3.5 flex items-center gap-3">
                    <div class="bg-surface-container-highest size-9 shrink-0 rounded-full" />
                    <div class="bg-surface-container-highest h-4 w-28 rounded-full" />
                </div>
                <div class="bg-surface-container-highest mb-2.5 h-3 w-36 rounded-full" />
                <div class="bg-surface-container-highest h-3 w-28 rounded-full" />
            </div>
        </div>
    </div>
</template>
