<script setup lang="ts">
import { computed, onBeforeUnmount, ref, watch } from 'vue';
import UserAvatar from '../UserAvatar.vue';
import Icon from '../ui/Icon.vue';
import IconButton from '../ui/IconButton.vue';
import ProgressBar from '../ui/ProgressBar.vue';
import StateBlock from '../ui/StateBlock.vue';
import Switch from '../ui/Switch.vue';
import { formatClock, formatDistance, formatTripDuration, plural } from '../../lib/format';
import {
    carColorToken,
    carIndexOf,
    extraMinutes,
    groupStops,
    longestDurationS,
    totalDurationS,
    type RideCar,
    type RideDirection,
    type RideLocation,
    type RideMode
} from '../../lib/ride-plan';
import { searchPlaces, type PlaceResult } from '../../lib/places';
import { showToast } from '../../lib/toast';
import { fetchRideDraft, fetchRideProfiles } from '../../api/calendar';
import type { CalendarRideLink } from '../../lib/calendar-ride';
import RideLocationSearch from './RideLocationSearch.vue';
import { useCheckpointsStore } from '../../stores/checkpoints';
import { MAX_PASSENGER_SEATS, MAX_PEOPLE, useRidesStore, type RideMember } from '../../stores/rides';

const rides = useRidesStore();
const checkpoints = useCheckpointsStore();

const DIRECTIONS: { id: RideDirection; label: string }[] = [
    { id: 'to_place', label: 'Going there' },
    { id: 'from_place', label: 'Heading home' }
];
const MODES: { id: RideMode; label: string }[] = [
    { id: 'fastest_total', label: 'Least driving' },
    { id: 'balanced_detours', label: 'Fair detours' }
];
const FIELD =
    'bg-surface-container-high text-on-surface type-body-md focus-visible:outline-primary h-11 w-full rounded-lg px-3 outline-offset-2';

const props = defineProps<{ calendarLink?: CalendarRideLink | null }>();
const importing = ref(false);
const importError = ref('');
let importSequence = 0;
async function loadDraft() {
    const sequence = ++importSequence;
    importError.value = '';
    const link = props.calendarLink;
    if (!link) {
        importing.value = false;
        rides.begin();
        return;
    }
    rides.reset();
    query.value = '';
    importing.value = true;
    try {
        const draft = await fetchRideDraft(link);
        const ids = draft.participants.flatMap((person) => (person.authId ? [person.authId] : []));
        const profiles = await fetchRideProfiles(ids);
        if (sequence !== importSequence) return;
        rides.beginCalendar(link, draft, profiles);
        query.value = draft.point ? '' : (draft.address ?? '');
    } catch (error) {
        if (sequence !== importSequence) return;
        importError.value = error instanceof Error ? error.message : 'Could not load the event ride.';
    } finally {
        if (sequence === importSequence) importing.value = false;
    }
}
const query = ref('');
const searchResults = ref<PlaceResult[]>([]);
const searchError = ref(false);
const searching = ref(false);
let searchSequence = 0;
let searchTimer: ReturnType<typeof setTimeout> | undefined;
watch(query, (value) => {
    const sequence = ++searchSequence;
    clearTimeout(searchTimer);
    searchResults.value = [];
    searchError.value = false;
    searching.value = false;
    if (value.trim().length < 3) return;
    searching.value = true;
    searchTimer = setTimeout(async () => {
        try {
            const results = await searchPlaces(value);
            if (sequence === searchSequence) searchResults.value = results;
        } catch {
            if (sequence === searchSequence) searchError.value = true;
        } finally {
            if (sequence === searchSequence) searching.value = false;
        }
    }, 500);
});
watch(() => props.calendarLink, loadDraft, { immediate: true });

function changeHomeSide(member: RideMember, location: RideLocation | null) {
    if (rides.direction === 'to_place') rides.setOrigin(member.id, location);
    else rides.setDestination(member.id, location);
}

onBeforeUnmount(() => {
    importSequence++;
    searchSequence++;
    clearTimeout(searchTimer);
    rides.reset();
});
function pickSearchResult(place: PlaceResult) {
    rides.setSearchedPlace(place);
    query.value = '';
}

const places = computed(() => [...checkpoints.checkpoints].sort((a, b) => a.name.localeCompare(b.name)));
const placeName = computed(() => rides.place?.name ?? 'the place');
const departValue = computed(() => (rides.departAt === null ? '' : toLocalInput(rides.departAt)));
const staleWarning = computed(() => rides.plan?.warnings.some((w) => w.code === 'stale_gps_location') ?? false);
const finishAt = computed(() => {
    const times = rides.plan?.cars.flatMap((car) => car.stops.slice(-1).map((stop) => stop.eta)) ?? [];
    return times.length ? formatClock(Math.max(...times)) : '–';
});
const memberColors = computed(
    () =>
        new Map(
            rides.members.flatMap(({ id }) => {
                const index = carIndexOf(rides.plan, id);
                return index < 0 ? [] : [[id, tokenColor(index)] as const];
            })
        )
);
const seatsLine = computed(
    () =>
        `${plural(rides.riders, 'rider')} · ${plural(rides.passengerSeats, 'free seat')} in ${plural(rides.drivers.length, 'car')}`
);

/** What a `datetime-local` input shows for an epoch time, in the viewer's zone. */
function toLocalInput(time: number): string {
    const date = new Date(time);
    const pad = (value: number) => String(value).padStart(2, '0');
    return `${date.getFullYear()}-${pad(date.getMonth() + 1)}-${pad(date.getDate())}T${pad(date.getHours())}:${pad(date.getMinutes())}`;
}

function onDepart(event: Event) {
    const value = (event.target as HTMLInputElement).value;
    const time = value ? new Date(value).getTime() : NaN;
    rides.setDepartAt(Number.isFinite(time) ? time : null);
}

// Native selects carry strings: '' is "the default", `cp:<id>` a saved place.
function customLabel(location: RideLocation | null) {
    return location?.source === 'custom' ? location.label : undefined;
}

function locationValue(location: RideLocation | null): string {
    if (!location) return '';
    return location.source === 'checkpoint' ? `cp:${location.checkpoint_id}` : location.source;
}

function parseLocation(value: string): RideLocation | null {
    if (value === 'live' || value === 'home' || value === 'place') return { source: value };
    if (value.startsWith('cp:')) return { source: 'checkpoint', checkpoint_id: value.slice(3) };
    return null;
}

function originDefault(member: RideMember): string {
    if (rides.direction === 'from_place') return placeName.value;
    return rides.effectiveOrigin(member)?.source === 'home' ? 'Home (location hidden)' : 'Live position';
}

function destinationDefault(): string {
    return rides.direction === 'from_place' ? 'Their home' : placeName.value;
}

function onAdd(event: Event) {
    const select = event.target as HTMLSelectElement;
    if (select.value) rides.addMember(select.value);
    select.value = '';
}

function onPin(member: RideMember, event: Event) {
    rides.pinCar(member.id, (event.target as HTMLSelectElement).value || null);
}

function nameFor(member: RideMember): string {
    return rides.nameOf(member.id);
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

function tokenColor(index: number): string {
    return `var(--color-${carColorToken(index)})`;
}

function carSummary(car: RideCar): string {
    const extra = extraMinutes(car);
    return `${car.seatsUsed} of ${car.seatsTotal} seats · ${formatDistance(car.totalDistanceM)}${extra > 0 ? ` · +${extra} min for riders` : ''}`;
}
</script>

<template>
    <div v-if="importing || importError" class="space-y-4 p-4" aria-live="polite">
        <p>{{ importing ? 'Loading the Calendar carpool…' : importError }}</p>
        <button v-if="importError" type="button" class="text-primary font-medium" @click="loadDraft">Try again</button>
    </div>
    <div v-else class="space-y-5 px-4 pt-1 pb-8" data-ride-planner>
        <h3 v-if="rides.calendar" class="type-title-md font-bold">{{ rides.calendar.title }}</h3>
        <!-- The trip: which way, and the place. -->
        <section class="space-y-3" aria-label="Trip">
            <div class="bg-surface-container flex rounded-full p-1" role="group" aria-label="Direction">
                <button
                    v-for="option in rides.calendar
                        ? DIRECTIONS.filter((entry) => entry.id === rides.direction)
                        : DIRECTIONS"
                    :key="option.id"
                    class="type-label-lg flex min-h-11 flex-1 items-center justify-center gap-2 rounded-full py-2 font-semibold transition-colors"
                    :class="
                        rides.direction === option.id
                            ? 'bg-secondary-container text-on-secondary-container'
                            : 'text-on-surface-variant hover:bg-on-surface/5'
                    "
                    :aria-pressed="rides.direction === option.id"
                    :data-direction="option.id"
                    @click="rides.setDirection(option.id)"
                >
                    <Icon :name="option.id === 'to_place' ? 'nearMe' : 'homeFill'" :size="18" />
                    {{ option.label }}
                </button>
            </div>

            <div v-if="rides.calendar" class="flex items-center justify-between gap-3 px-1">
                <span class="type-label-lg">Ignore previous plan</span>
                <Switch
                    label="Ignore previous plan"
                    :model-value="rides.ignorePreviousPlan"
                    @update:model-value="rides.setIgnorePreviousPlan"
                />
            </div>

            <div class="bg-surface-container-high rounded-xl">
                <label class="flex items-center gap-3 p-3">
                    <span
                        class="flex size-10 shrink-0 items-center justify-center rounded-full"
                        :class="
                            rides.place
                                ? 'bg-arrival text-white'
                                : 'bg-surface-container-highest text-on-surface-variant'
                        "
                    >
                        <Icon name="place" :size="22" />
                    </span>
                    <span class="min-w-0 flex-1">
                        <span class="type-label-md text-on-surface-variant block">
                            {{
                                rides.direction === 'to_place'
                                    ? 'Where is everyone going?'
                                    : 'Where is everyone leaving from?'
                            }}
                        </span>
                        <select
                            class="type-title-md text-on-surface focus-visible:outline-primary min-h-9 w-full bg-transparent font-bold"
                            :value="rides.placeId ?? ''"
                            data-place
                            @change="rides.setPlace(($event.target as HTMLSelectElement).value)"
                        >
                            <option value="" disabled>{{ rides.place?.name ?? 'Choose a saved place' }}</option>
                            <option v-for="place in places" :key="place.id" :value="place.id">
                                {{ place.emoji ? `${place.emoji} ` : '' }}{{ place.name }}
                            </option>
                        </select>
                    </span>
                </label>
                <div class="border-outline-variant border-t px-3 py-2">
                    <label class="type-label-md text-on-surface-variant mb-1 block px-1" for="ride-place-search"
                        >Search for a place or address</label
                    >
                    <input
                        id="ride-place-search"
                        v-model="query"
                        :class="FIELD"
                        type="search"
                        placeholder="Search places"
                        autocomplete="off"
                    />
                    <p v-if="searching" class="type-body-sm px-1" role="status">Searching…</p>
                    <p v-else-if="searchError" class="type-body-sm px-1" role="status">
                        Search failed. Please try again.
                    </p>
                    <p
                        v-else-if="query.trim().length >= 3 && searchResults.length === 0"
                        class="type-body-sm px-1"
                        role="status"
                    >
                        No places found.
                    </p>
                    <ul v-if="searchResults.length" class="bg-surface-container-high rounded-lg">
                        <li
                            v-for="result in searchResults"
                            :key="`${result.latitude},${result.longitude},${result.label}`"
                        >
                            <button
                                class="hover:bg-on-surface/5 w-full px-3 py-2 text-left"
                                @click="pickSearchResult(result)"
                            >
                                {{ result.label }}
                            </button>
                        </li>
                    </ul>
                </div>
            </div>

            <div class="grid grid-cols-2 gap-2">
                <div class="bg-surface-container-high rounded-lg px-3 py-2">
                    <span class="type-label-sm text-on-surface-variant block">Mode</span>
                    <select
                        class="type-body-md text-on-surface w-full bg-transparent outline-none"
                        :value="rides.mode"
                        aria-label="Mode"
                        data-mode
                        @change="rides.setMode(($event.target as HTMLSelectElement).value as RideMode)"
                    >
                        <option v-for="option in MODES" :key="option.id" :value="option.id">{{ option.label }}</option>
                    </select>
                </div>
                <label class="bg-surface-container-high rounded-lg px-3 py-2">
                    <span class="type-label-sm text-on-surface-variant block">Leave</span>
                    <input
                        type="datetime-local"
                        class="type-body-md text-on-surface w-full bg-transparent outline-none"
                        :value="departValue"
                        :min="toLocalInput(Date.now())"
                        data-depart
                        @change="onDepart"
                    />
                </label>
            </div>
            <button
                v-if="rides.departAt !== null"
                class="text-primary type-label-lg hover:bg-on-surface/5 flex items-center gap-1 rounded-full px-3 py-2"
                data-leave-now
                @click="rides.setDepartAt(null)"
            >
                <Icon name="schedule" :size="18" /> Leave now
            </button>
        </section>

        <!-- What stops a plan, then the plan. -->
        <section aria-label="Plan" aria-live="polite">
            <ul v-if="rides.blockers.length" class="mb-3 space-y-2" data-blockers>
                <li
                    v-for="blocker in rides.blockers"
                    :key="blocker.userId"
                    class="bg-error-container text-on-error-container type-body-md flex items-start gap-2 rounded-lg px-3 py-2"
                >
                    <Icon name="error" :size="20" class="mt-0.5" />
                    <span>{{ blocker.message }}</span>
                </li>
            </ul>
            <p v-if="rides.missing" class="type-body-md text-on-surface-variant px-1" data-missing>
                {{ rides.missing }}
            </p>

            <StateBlock
                v-if="rides.error"
                kind="error"
                :message="rides.describeError(rides.error)"
                @retry="rides.retry()"
            />

            <template v-if="rides.plan">
                <ProgressBar :loading="rides.loading" label="Planning rides" />
                <div :class="{ 'opacity-50': rides.loading }" data-plan>
                    <div class="mb-4 flex items-end justify-between gap-3 px-1">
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
                            <p v-if="rides.plan.cars.length > 1">
                                Longest {{ formatTripDuration(longestDurationS(rides.plan)) }}
                            </p>
                            <p v-if="rides.plan.estimated">Estimated times</p>
                        </div>
                    </div>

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
                        <li
                            v-for="(car, index) in rides.plan.cars"
                            :key="car.driverId"
                            class="bg-surface-container overflow-hidden rounded-xl"
                            :data-car="car.driverId"
                        >
                            <div class="flex">
                                <div class="w-1 shrink-0" :style="{ background: tokenColor(index) }" />
                                <div class="min-w-0 flex-1 space-y-3 p-3">
                                    <div class="flex items-center gap-3">
                                        <UserAvatar
                                            :user-id="car.driverId"
                                            :name="rides.nameOf(car.driverId)"
                                            :size="36"
                                            :ring-color="tokenColor(index)"
                                            :ring-width="2"
                                        />
                                        <div class="min-w-0 flex-1">
                                            <p class="type-title-sm truncate">
                                                {{ rides.nameOf(car.driverId) }} (driver) ·
                                                {{ formatTripDuration(car.totalDurationS) }}
                                            </p>
                                            <p class="type-body-sm text-on-surface-variant">{{ carSummary(car) }}</p>
                                        </div>
                                    </div>

                                    <ol class="space-y-2">
                                        <li
                                            v-for="(group, stopIndex) in groupStops(car.stops)"
                                            :key="stopIndex"
                                            class="group relative flex min-h-7 items-start gap-3"
                                        >
                                            <span
                                                class="absolute top-2 -bottom-4 left-[5px] w-0.5 opacity-35 group-last:hidden"
                                                :style="{ background: tokenColor(index) }"
                                                aria-hidden="true"
                                            />
                                            <span
                                                class="bg-surface-container relative mt-1 size-3 shrink-0 rounded-full border-2"
                                                :style="{ borderColor: tokenColor(index) }"
                                                aria-hidden="true"
                                            />
                                            <span
                                                class="type-label-md text-on-surface-variant w-11 shrink-0 tabular-nums"
                                            >
                                                {{ formatClock(group[0].eta) }}
                                            </span>
                                            <span class="type-body-md min-w-0">{{
                                                rides.describeStopGroup(group)
                                            }}</span>
                                        </li>
                                    </ol>

                                    <div class="flex flex-wrap gap-2">
                                        <a
                                            v-if="openable(car.googleMapsUrl)"
                                            :href="car.googleMapsUrl"
                                            target="_blank"
                                            rel="noopener noreferrer"
                                            class="bg-primary-container text-on-primary-container type-label-lg flex h-10 items-center gap-1 rounded-full px-4"
                                            data-open-maps
                                        >
                                            <Icon name="openInNew" :size="18" /> Open in Maps
                                        </a>
                                        <button
                                            class="text-primary type-label-lg hover:bg-on-surface/5 flex h-10 items-center gap-1 rounded-full px-3"
                                            data-copy-link
                                            @click="copyLink(car)"
                                        >
                                            <Icon name="contentCopy" :size="18" /> Copy link
                                        </button>
                                    </div>
                                </div>
                            </div>
                        </li>
                    </ul>
                    <p
                        v-if="!rides.plan.optimal && !rides.plan.warnings.some((w) => w.code === 'solver_timeout')"
                        class="type-body-sm text-on-surface-variant mt-3 px-1"
                    >
                        {{ rides.describeWarning({ code: 'solver_timeout', message: '', userId: null }) }}
                    </p>
                </div>
            </template>
            <div v-else-if="rides.loading" class="pt-2">
                <ProgressBar loading label="Planning rides" />
            </div>
        </section>

        <!-- Who is going, who drives, and where each one starts and ends. -->
        <section aria-label="Squad and cars">
            <div class="mb-2 flex items-baseline justify-between px-1">
                <h3 class="type-title-sm font-bold">Squad &amp; cars</h3>
                <span class="type-body-sm text-on-surface-variant" data-seats>{{ seatsLine }}</span>
            </div>
            <ul class="space-y-2">
                <li
                    v-for="member in rides.members"
                    :key="member.id"
                    class="bg-surface-container space-y-2 rounded-xl p-3"
                    data-member
                >
                    <div class="flex items-center gap-3">
                        <UserAvatar
                            :user-id="member.id"
                            :name="nameFor(member)"
                            :size="40"
                            :ring-color="memberColors.get(member.id)"
                            :ring-width="2"
                        />
                        <div class="min-w-0 flex-1 space-y-1">
                            <span class="type-title-sm block truncate font-bold">{{ nameFor(member) }}</span>
                            <div
                                class="bg-surface-container-high flex w-fit rounded-full p-0.5"
                                role="group"
                                aria-label="Role"
                            >
                                <button
                                    v-for="driver in [true, false]"
                                    :key="String(driver)"
                                    class="type-label-md min-h-9 rounded-full px-3 font-semibold transition-colors"
                                    :class="
                                        member.isDriver === driver
                                            ? 'bg-secondary-container text-on-secondary-container'
                                            : 'text-on-surface-variant hover:bg-on-surface/5'
                                    "
                                    :aria-pressed="member.isDriver === driver"
                                    :data-role="driver ? 'driver' : 'passenger'"
                                    @click="rides.setDriver(member.id, driver)"
                                >
                                    {{ driver ? 'Driver' : 'Rider' }}
                                </button>
                            </div>
                        </div>
                        <IconButton
                            v-if="rides.calendar || member.id !== rides.selfId"
                            icon="close"
                            :label="`Remove ${nameFor(member)}`"
                            :icon-size="20"
                            variant="muted"
                            data-remove
                            @click="rides.removeMember(member.id)"
                        />
                    </div>

                    <div v-if="member.isDriver" class="flex items-center gap-2 pl-12">
                        <span class="type-body-sm text-on-surface-variant flex-1">
                            {{ plural(member.passengerSeats, 'seat') }} for riders
                        </span>
                        <IconButton
                            icon="remove"
                            :label="`Fewer seats in ${nameFor(member)}'s car`"
                            :icon-size="20"
                            variant="muted"
                            :disabled="member.passengerSeats <= 0"
                            data-seats-down
                            @click="rides.setSeats(member.id, member.passengerSeats - 1)"
                        />
                        <IconButton
                            icon="add"
                            :label="`More seats in ${nameFor(member)}'s car`"
                            :icon-size="20"
                            variant="muted"
                            :disabled="member.passengerSeats >= MAX_PASSENGER_SEATS"
                            data-seats-up
                            @click="rides.setSeats(member.id, member.passengerSeats + 1)"
                        />
                    </div>
                    <label v-else-if="rides.drivers.length > 1 || rides.effectiveDriverId(member)" class="block pl-12">
                        <span class="type-label-sm text-on-surface-variant block">Car</span>
                        <select
                            :class="FIELD"
                            :value="rides.effectiveDriverId(member) ?? ''"
                            :aria-label="`Car for ${nameFor(member)}`"
                            data-pin
                            @change="onPin(member, $event)"
                        >
                            <option value="">Any car</option>
                            <option v-for="driver in rides.drivers" :key="driver.id" :value="driver.id">
                                {{ rides.nameOf(driver.id) }}'s car
                            </option>
                        </select>
                    </label>

                    <label
                        v-if="rides.calendar && member.isDriver && rides.direction === 'from_place'"
                        class="type-label-sm flex items-center gap-2"
                    >
                        <input
                            type="checkbox"
                            :checked="member.driverRequired !== false"
                            @change="rides.setDriverRequired(member.id, ($event.target as HTMLInputElement).checked)"
                        />
                        Keep this car on the return trip
                    </label>
                    <div v-if="rides.calendar">
                        <label class="block">
                            <span class="type-label-sm text-on-surface-variant block">
                                {{ rides.direction === 'to_place' ? 'Pickup' : 'Drop-off' }}
                            </span>
                            <select
                                :class="FIELD"
                                :aria-label="`Pickup or drop-off for ${nameFor(member)}`"
                                :value="
                                    locationValue(rides.direction === 'to_place' ? member.origin : member.destination)
                                "
                                @change="
                                    changeHomeSide(member, parseLocation(($event.target as HTMLSelectElement).value))
                                "
                            >
                                <option value="">{{ member.manualName ? 'Choose a location' : 'Home' }}</option>
                                <option disabled value="custom">
                                    {{
                                        customLabel(
                                            rides.direction === 'to_place' ? member.origin : member.destination
                                        ) || 'Custom location'
                                    }}
                                </option>
                                <option v-for="place in places" :key="place.id" :value="`cp:${place.id}`">
                                    {{ place.name }}
                                </option>
                            </select>
                        </label>
                        <RideLocationSearch
                            @pick="
                                changeHomeSide(member, {
                                    source: 'custom',
                                    ...$event,
                                    label: $event.label.slice(0, 80)
                                })
                            "
                        />
                    </div>
                    <div v-else class="grid grid-cols-2 gap-2">
                        <label class="block">
                            <span class="type-label-sm text-on-surface-variant block">From</span>
                            <select
                                :class="FIELD"
                                :value="locationValue(member.origin)"
                                :aria-label="`Start for ${nameFor(member)}`"
                                data-origin
                                @change="
                                    rides.setOrigin(
                                        member.id,
                                        parseLocation(($event.target as HTMLSelectElement).value)
                                    )
                                "
                            >
                                <option value="">{{ originDefault(member) }}</option>
                                <option v-if="rides.direction === 'from_place'" value="live">Live position</option>
                                <option value="home">Home</option>
                                <option v-for="place in places" :key="place.id" :value="`cp:${place.id}`">
                                    {{ place.name }}
                                </option>
                            </select>
                        </label>
                        <label class="block">
                            <span class="type-label-sm text-on-surface-variant block">To</span>
                            <select
                                :class="FIELD"
                                :value="locationValue(member.destination)"
                                :aria-label="`End for ${nameFor(member)}`"
                                data-destination
                                @change="
                                    rides.setDestination(
                                        member.id,
                                        parseLocation(($event.target as HTMLSelectElement).value)
                                    )
                                "
                            >
                                <option value="">{{ destinationDefault() }}</option>
                                <option v-if="rides.direction === 'to_place'" value="home">Home</option>
                                <option v-for="place in places" :key="place.id" :value="`cp:${place.id}`">
                                    {{ place.name }}
                                </option>
                            </select>
                        </label>
                    </div>
                </li>
            </ul>

            <label class="mt-2 block">
                <span class="sr-only">Add someone</span>
                <select
                    :class="FIELD"
                    :disabled="rides.candidates.length === 0 || rides.members.length >= MAX_PEOPLE"
                    data-add-member
                    @change="onAdd"
                >
                    <option value="">
                        {{
                            rides.members.length >= MAX_PEOPLE
                                ? `At most ${MAX_PEOPLE} people`
                                : rides.candidates.length === 0
                                  ? 'Everyone is in'
                                  : 'Add someone…'
                        }}
                    </option>
                    <option v-for="peer in rides.candidates" :key="peer.id" :value="peer.id">{{ peer.name }}</option>
                </select>
            </label>
        </section>
    </div>
</template>
