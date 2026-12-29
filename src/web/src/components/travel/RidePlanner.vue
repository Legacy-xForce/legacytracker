<script setup lang="ts">
import { computed, onBeforeUnmount, ref, watch } from 'vue';
import UserAvatar from '../UserAvatar.vue';
import Dialog from '../ui/Dialog.vue';
import Icon from '../ui/Icon.vue';
import IconButton from '../ui/IconButton.vue';
import ProgressBar from '../ui/ProgressBar.vue';
import StateBlock from '../ui/StateBlock.vue';
import Switch from '../ui/Switch.vue';
import { formatClock, formatTripDuration, plural } from '../../lib/format';
import {
    carColorToken,
    carIndexOf,
    longestDurationS,
    totalDurationS,
    type RideDirection,
    type RideLocation,
    type RideMode
} from '../../lib/ride-plan';
import { searchPlaces, type PlaceResult } from '../../lib/places';
import { fetchRideDraft, fetchRideProfiles } from '../../api/calendar';
import type { CalendarRideLink } from '../../lib/calendar-ride';
import RideCarCard from './RideCarCard.vue';
import RideLocationSearch from './RideLocationSearch.vue';
import { useCheckpointsStore } from '../../stores/checkpoints';
import { MAX_DRIVERS, MAX_PASSENGER_SEATS, MAX_PEOPLE, useRidesStore, type RideMember } from '../../stores/rides';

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
const sheet = ref<'place' | 'depart' | 'add' | 'person' | null>(null);
const editingId = ref<string | null>(null);
const locationSide = ref<'origin' | 'destination' | null>(null);
const locationQuery = ref('');
const editingMember = computed(() => rides.members.find(({ id }) => id === editingId.value));
const pickedPeople = ref(new Map<string, boolean>());
const peopleQuery = ref('');
const importing = ref(false);
const importError = ref('');
let importSequence = 0;
async function loadDraft() {
    const sequence = ++importSequence;
    importError.value = '';
    sheet.value = null;
    locationSide.value = null;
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

onBeforeUnmount(() => {
    importSequence++;
    searchSequence++;
    clearTimeout(searchTimer);
    rides.reset();
});
function pickSearchResult(place: PlaceResult) {
    rides.setSearchedPlace(place);
    query.value = '';
    sheet.value = null;
}

const places = computed(() => [...checkpoints.checkpoints].sort((a, b) => a.name.localeCompare(b.name)));
const aboveLimits = computed(() => rides.members.length > MAX_PEOPLE || rides.drivers.length > MAX_DRIVERS);
const going = computed(() => rides.direction === 'to_place');
const orderedMembers = computed(() => [...rides.drivers, ...rides.passengers]);
const matchingPlaces = computed(() =>
    places.value.filter(({ name }) => name.toLocaleLowerCase().includes(query.value.trim().toLocaleLowerCase()))
);
const matchingPeople = computed(() =>
    rides.candidates.filter(({ name }) =>
        name.toLocaleLowerCase().includes(peopleQuery.value.trim().toLocaleLowerCase())
    )
);
const checklist = computed(() => [
    {
        label: going.value ? 'Choose where you are going' : 'Choose where you start',
        done: !!rides.place,
        action: () => {
            sheet.value = 'place';
        }
    },
    { label: "Add who's coming", done: rides.members.length >= 2, action: openAdd },
    {
        label: 'Someone has to drive',
        done: rides.drivers.length > 0,
        action: rides.members.length >= 2 ? () => editPerson(rides.members[0].id) : null
    }
]);
const nextStep = computed(() => checklist.value.findIndex(({ done }) => !done));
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
const seatsLine = computed(() =>
    rides.drivers.length
        ? `${plural(rides.drivers.length, 'car')} · ${plural(rides.passengerSeats, 'free seat')} · ${plural(rides.riders, 'rider')}`
        : plural(rides.members.length, 'person', 'people')
);

function editPerson(id: string) {
    editingId.value = id;
    sheet.value = 'person';
}

function openAdd() {
    pickedPeople.value.clear();
    peopleQuery.value = '';
    sheet.value = 'add';
}

function toggleCandidate(id: string, driver: boolean) {
    const current = pickedPeople.value.get(id);
    if (!driver && current !== undefined) pickedPeople.value.delete(id);
    else if (current !== undefined || rides.members.length + pickedPeople.value.size < MAX_PEOPLE) {
        pickedPeople.value.set(id, driver && current !== true);
    }
}

function addPickedPeople() {
    rides.addMembers(pickedPeople.value);
    sheet.value = null;
}

function statusFor(member: RideMember): string {
    const index = carIndexOf(rides.plan, member.id);
    const car = rides.plan?.cars[index];
    if (car?.driverId === member.id) return car.seatsUsed ? `Drives ${plural(car.seatsUsed, 'rider')}` : 'Drives alone';
    if (car && member.isDriver) return `Rides with ${rides.objectOf(car.driverId)} · car not needed`;
    const pinned = rides.effectiveDriverId(member);
    const driver = pinned ?? car?.driverId;
    if (driver)
        return `${pinned ? 'Always in' : 'In'} ${driver === rides.selfId ? 'your car' : `${rides.nameOf(driver)}’s car`}`;
    return member.isDriver ? 'Driver' : 'Passenger';
}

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

function locationLabel(member: RideMember, side: 'origin' | 'destination'): string {
    const location = side === 'origin' ? rides.effectiveOrigin(member) : member.destination;
    switch (location?.source) {
        case 'live':
            return 'Live position';
        case 'home':
            return rides.homeOf(member.id)?.name ?? 'Home';
        case 'place':
            return placeName.value;
        case 'checkpoint':
            return rides.checkpointById(location.checkpoint_id)?.name ?? 'A checkpoint';
        case 'custom':
            return location.label ?? 'A pin';
    }
    if (rides.calendar) return member.manualName ? 'Choose a location' : 'Home';
    return side === 'origin'
        ? going.value
            ? 'Live position'
            : placeName.value
        : going.value
          ? placeName.value
          : 'Home';
}

const locationRows = computed(() => {
    const member = editingMember.value;
    if (!member) return [];
    return (['origin', 'destination'] as const)
        .filter((side) => !rides.calendar || (side === 'origin') === going.value)
        .map((side) => ({
            side,
            label:
                side === 'origin'
                    ? member.isDriver
                        ? 'Starts from'
                        : 'Picked up from'
                    : member.isDriver
                      ? 'Ends at'
                      : 'Dropped at',
            value: locationLabel(member, side)
        }));
});

function openLocation(side: 'origin' | 'destination') {
    locationQuery.value = '';
    locationSide.value = side;
}

function chooseMemberLocation(location: RideLocation | null) {
    const member = editingMember.value;
    if (!member || !locationSide.value) return;
    if (locationSide.value === 'origin') rides.setOrigin(member.id, location);
    else rides.setDestination(member.id, location);
    locationSide.value = null;
}

function nameFor(member: RideMember): string {
    return rides.nameOf(member.id);
}

function tokenColor(index: number): string {
    return `var(--color-${carColorToken(index)})`;
}
</script>

<template>
    <div v-if="importing || importError" class="space-y-4 p-4" aria-live="polite">
        <p>{{ importing ? 'Loading the Calendar carpool…' : importError }}</p>
        <button v-if="importError" type="button" class="text-primary font-medium" @click="loadDraft">Try again</button>
    </div>
    <div v-else class="mx-auto w-full max-w-[640px] space-y-5 px-4 pt-1 pb-8" data-ride-planner>
        <h3 v-if="rides.calendar" class="type-title-md font-bold">{{ rides.calendar.title }}</h3>
        <!-- The trip: which way, and the place. -->
        <section class="space-y-3" aria-label="Trip">
            <div
                v-if="!rides.calendar"
                class="bg-surface-container-high flex rounded-full p-1"
                role="group"
                aria-label="Direction"
            >
                <button
                    v-for="option in DIRECTIONS"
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

            <div class="bg-surface-container-high overflow-hidden rounded-lg">
                <button
                    type="button"
                    class="hover:bg-on-surface/5 flex w-full items-center gap-3 px-3.5 py-3 text-left"
                    data-open-place
                    @click="sheet = 'place'"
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
                        @click="sheet = 'depart'"
                    >
                        <span class="text-on-surface-variant flex w-10 shrink-0 justify-center"
                            ><Icon name="schedule" :size="22"
                        /></span>
                        <span class="type-title-sm min-w-0 flex-1 truncate font-semibold">
                            {{
                                rides.departAt === null
                                    ? 'Leave now'
                                    : `Leave ${new Intl.DateTimeFormat(undefined, { weekday: 'short', hour: 'numeric', minute: '2-digit' }).format(rides.departAt)}`
                            }}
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

        <!-- What stops a plan, then the plan. -->
        <section aria-label="Plan" aria-live="polite">
            <ul v-if="!rides.missing && rides.blockers.length" class="mb-3 space-y-2" data-blockers>
                <li
                    v-for="blocker in rides.blockers"
                    :key="blocker.userId"
                    class="bg-error-container text-on-error-container type-body-md flex items-start gap-2 rounded-lg px-3 py-2"
                >
                    <Icon name="error" :size="20" class="mt-0.5" />
                    <span class="flex-1">{{ blocker.message }}</span>
                    <button
                        type="button"
                        class="type-label-lg hover:bg-on-surface/5 shrink-0 rounded-full px-2"
                        :data-fix-member="blocker.userId"
                        @click="editPerson(blocker.userId)"
                    >
                        Choose
                    </button>
                </li>
            </ul>
            <div v-if="rides.missing && !aboveLimits" class="bg-primary-container/45 rounded-lg px-4 pt-3.5 pb-2">
                <h3 class="type-title-sm font-bold">Plan the ride in three steps</h3>
                <p class="sr-only" data-missing>{{ rides.missing }}</p>
                <ol class="mt-1">
                    <li v-for="(step, index) in checklist" :key="step.label">
                        <button
                            type="button"
                            class="type-body-lg enabled:hover:bg-on-surface/5 flex min-h-10 w-full items-center gap-3 rounded-md py-2 text-left"
                            :disabled="step.done || !step.action"
                            @click="step.action?.()"
                        >
                            <Icon v-if="step.done" name="checkCircle" class="text-primary" />
                            <span
                                v-else
                                class="type-label-sm border-outline text-on-surface-variant grid size-6 shrink-0 place-items-center rounded-full border-2 font-extrabold"
                                :class="{
                                    'border-primary text-primary': index === nextStep
                                }"
                                >{{ index + 1 }}</span
                            >
                            <span
                                class="flex-1"
                                :class="step.done ? 'text-on-surface-variant' : { 'font-bold': index === nextStep }"
                                >{{ step.label }}</span
                            >
                            <Icon v-if="step.action && index === nextStep" name="chevronRight" class="text-primary" />
                        </button>
                    </li>
                </ol>
            </div>
            <p v-else-if="rides.missing" class="bg-surface-container-high rounded-lg p-3" data-missing>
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

                    <div v-if="rides.drivers.length >= 2" class="mb-3">
                        <div
                            class="bg-surface-container-high flex rounded-full p-1"
                            role="group"
                            aria-label="Planning mode"
                        >
                            <button
                                v-for="option in MODES"
                                :key="option.id"
                                type="button"
                                class="type-label-md flex min-h-9 flex-1 items-center justify-center gap-1.5 rounded-full font-semibold"
                                :class="
                                    rides.mode === option.id
                                        ? 'bg-secondary-container text-on-secondary-container'
                                        : 'text-on-surface-variant hover:bg-on-surface/5'
                                "
                                :aria-pressed="rides.mode === option.id"
                                :data-mode="option.id"
                                @click="rides.setMode(option.id)"
                            >
                                <Icon :name="option.id === 'fastest_total' ? 'bolt' : 'balance'" :size="16" />{{
                                    option.label
                                }}
                            </button>
                        </div>
                        <p class="type-body-sm text-on-surface-variant px-1 pt-1.5">
                            {{
                                rides.mode === 'fastest_total'
                                    ? 'The shortest total time behind the wheel.'
                                    : `No driver gets stuck with a much longer ride. Longest: ${formatTripDuration(longestDurationS(rides.plan))}.`
                            }}
                        </p>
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
            <div v-else-if="rides.loading" class="pt-2">
                <ProgressBar loading label="Planning rides" />
            </div>
        </section>

        <section aria-label="Who's coming">
            <div class="mb-2.5 flex items-center justify-between gap-2">
                <div>
                    <h3 class="type-title-md font-bold">Who's coming</h3>
                    <p
                        class="type-body-sm"
                        :class="
                            rides.drivers.length && rides.riders > rides.passengerSeats
                                ? 'text-error font-semibold'
                                : 'text-on-surface-variant'
                        "
                        data-seats
                    >
                        {{ seatsLine }}
                    </p>
                </div>
                <button
                    type="button"
                    class="bg-secondary-container text-on-secondary-container type-label-lg flex min-h-10 items-center gap-2 rounded-full px-4 font-semibold disabled:opacity-50"
                    :disabled="rides.members.length >= MAX_PEOPLE"
                    data-open-add
                    @click="openAdd"
                >
                    <Icon name="personAdd" :size="18" /> Add
                </button>
            </div>
            <ul class="bg-surface-container-high overflow-hidden rounded-lg">
                <li v-for="(member, index) in orderedMembers" :key="member.id" data-member>
                    <div v-if="index > 0" class="bg-outline-variant ml-[66px] h-px" />
                    <button
                        type="button"
                        class="hover:bg-on-surface/5 flex w-full items-center gap-3 px-3.5 py-2.5 text-left"
                        :data-edit-member="member.id"
                        @click="editPerson(member.id)"
                    >
                        <span class="relative">
                            <UserAvatar
                                :user-id="member.id"
                                :name="nameFor(member)"
                                :size="40"
                                :ring-color="memberColors.get(member.id)"
                                :ring-width="2"
                            />
                            <span
                                v-if="member.isDriver"
                                class="border-surface-container-high absolute -right-1 -bottom-0.5 flex size-5 items-center justify-center rounded-full border-2 text-white"
                                :style="{ background: memberColors.get(member.id) ?? 'var(--color-primary)' }"
                                ><Icon name="directionsCar" :size="11"
                            /></span>
                        </span>
                        <span class="min-w-0 flex-1">
                            <span class="type-title-sm block truncate font-bold">{{ nameFor(member) }}</span>
                            <span class="type-body-sm text-on-surface-variant block truncate">{{
                                statusFor(member)
                            }}</span>
                        </span>
                        <Icon name="chevronRight" :size="20" class="text-on-surface-variant" />
                    </button>
                    <div v-if="member.isDriver" class="mx-3.5 ml-[66px] flex items-center gap-2 pb-2">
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
                </li>
            </ul>
            <p
                v-if="rides.candidates.length && rides.members.length < 2"
                class="type-body-sm text-on-surface-variant mt-2.5"
            >
                Tap someone to change their role, seats or where they are picked up.
            </p>
        </section>

        <Dialog v-if="sheet === 'place'" labelledby="ride-place-title" bottom-sheet @close="sheet = null">
            <div class="space-y-3 px-5 pb-5">
                <h2 id="ride-place-title" class="type-title-lg font-bold">
                    {{ going ? 'Where is everyone going?' : 'Where is everyone leaving from?' }}
                </h2>
                <label class="bg-surface-container-high flex items-center gap-2 rounded-full px-4">
                    <Icon name="search" :size="20" />
                    <span class="sr-only">Search for a place or address</span>
                    <input
                        v-model="query"
                        type="search"
                        class="type-body-md focus-visible:outline-primary min-h-12 min-w-0 flex-1 bg-transparent"
                        placeholder="Search for a place or address"
                        autocomplete="off"
                    />
                </label>
                <p v-if="searching" class="type-body-sm" role="status">Searching…</p>
                <p v-else-if="searchError" class="type-body-sm" role="status">Search failed. Please try again.</p>
                <ul v-if="searchResults.length">
                    <li v-for="result in searchResults" :key="`${result.latitude},${result.longitude},${result.label}`">
                        <button
                            type="button"
                            class="hover:bg-on-surface/5 flex w-full items-center gap-3 rounded-lg p-2 text-left"
                            @click="pickSearchResult(result)"
                        >
                            <Icon name="place" class="text-primary" />{{ result.label }}
                        </button>
                    </li>
                </ul>
                <h3 v-if="matchingPlaces.length" class="type-label-lg text-on-surface-variant">Checkpoints</h3>
                <ul v-if="matchingPlaces.length">
                    <li v-for="place in matchingPlaces" :key="place.id">
                        <button
                            type="button"
                            class="hover:bg-on-surface/5 flex min-h-14 w-full items-center gap-3 rounded-lg px-2 text-left"
                            :aria-pressed="place.id === rides.placeId"
                            :data-place="place.id"
                            @click="
                                rides.setPlace(place.id);
                                query = '';
                                sheet = null;
                            "
                        >
                            <span
                                class="bg-surface-container-highest flex size-10 shrink-0 items-center justify-center rounded-full"
                            >
                                <template v-if="place.emoji">{{ place.emoji }}</template
                                ><Icon v-else :name="place.id === checkpoints.homeId ? 'home' : 'place'" />
                            </span>
                            <span class="type-body-lg flex-1">{{ place.name }}</span>
                            <Icon v-if="place.id === rides.placeId" name="checkCircle" class="text-primary" />
                        </button>
                    </li>
                </ul>
                <p
                    v-else-if="!searchResults.length && !searching && !searchError"
                    class="type-body-sm text-on-surface-variant"
                >
                    {{ query.trim().length >= 3 ? 'No places found.' : 'Search for a place or address.' }}
                </p>
            </div>
        </Dialog>

        <Dialog v-if="sheet === 'depart'" labelledby="ride-depart-title" bottom-sheet @close="sheet = null">
            <div class="space-y-3 px-5 pb-5">
                <h2 id="ride-depart-title" class="type-title-lg font-bold">When are you leaving?</h2>
                <label class="type-label-lg block"
                    >Departure time
                    <input
                        type="datetime-local"
                        :class="FIELD"
                        :value="departValue"
                        :min="toLocalInput(Date.now())"
                        data-depart
                        @change="onDepart"
                    />
                </label>
                <button
                    type="button"
                    class="bg-primary text-on-primary type-label-lg min-h-12 w-full rounded-full font-semibold"
                    data-close-depart
                    @click="sheet = null"
                >
                    Done
                </button>
            </div>
        </Dialog>

        <Dialog v-if="sheet === 'add'" labelledby="ride-add-title" bottom-sheet @close="sheet = null">
            <div class="space-y-2 px-5 pb-5">
                <h2 id="ride-add-title" class="type-title-lg font-bold">Who's coming?</h2>
                <p v-if="!rides.candidates.length" class="type-body-md pb-3">Everyone is already in the ride.</p>
                <template v-else>
                    <p class="type-body-sm text-on-surface-variant">
                        Tap people to add them. Tap the car to make someone a driver.
                    </p>
                    <input
                        v-if="rides.candidates.length > 6"
                        v-model="peopleQuery"
                        type="search"
                        :class="FIELD"
                        aria-label="Find people"
                        placeholder="Search people"
                    />
                    <ul>
                        <li
                            v-for="person in matchingPeople"
                            :key="person.id"
                            class="border-outline-variant flex items-center gap-2 border-b last:border-b-0"
                        >
                            <button
                                type="button"
                                class="hover:bg-on-surface/5 flex min-h-14 min-w-0 flex-1 items-center gap-3 rounded-lg px-2 text-left"
                                :aria-pressed="pickedPeople.has(person.id)"
                                :data-add-member="person.id"
                                @click="toggleCandidate(person.id, false)"
                            >
                                <UserAvatar :user-id="person.id" :name="person.name" :size="36" />
                                <span class="type-title-sm flex-1 truncate">{{ person.name }}</span>
                                <Icon
                                    v-if="pickedPeople.has(person.id)"
                                    name="checkCircle"
                                    :size="20"
                                    class="text-primary"
                                />
                            </button>
                            <IconButton
                                icon="directionsCar"
                                :label="`Make ${person.name} a driver`"
                                :aria-pressed="pickedPeople.get(person.id) === true"
                                :data-add-driver="person.id"
                                :variant="pickedPeople.get(person.id) ? 'filled' : 'muted'"
                                @click="toggleCandidate(person.id, true)"
                            />
                        </li>
                    </ul>
                    <p v-if="!matchingPeople.length" class="type-body-sm text-on-surface-variant py-3">
                        No matching people.
                    </p>
                    <button
                        type="button"
                        class="bg-primary text-on-primary type-label-lg flex min-h-12 w-full items-center justify-center gap-2 rounded-full font-semibold disabled:opacity-50"
                        :disabled="!pickedPeople.size"
                        data-add-confirm
                        @click="addPickedPeople"
                    >
                        <Icon name="group" :size="20" />{{
                            pickedPeople.size ? `Add ${plural(pickedPeople.size, 'person', 'people')}` : 'Choose people'
                        }}
                    </button>
                </template>
            </div>
        </Dialog>

        <Dialog
            v-if="sheet === 'person' && editingMember"
            labelledby="ride-person-title"
            bottom-sheet
            @close="sheet = null"
        >
            <div v-for="member in [editingMember]" :key="member.id" class="space-y-3 px-5 pb-5">
                <div class="flex items-center gap-3">
                    <UserAvatar
                        :user-id="member.id"
                        :name="nameFor(member)"
                        :size="52"
                        :ring-color="memberColors.get(member.id)"
                        :ring-width="2"
                    />
                    <div class="min-w-0 flex-1">
                        <h2 id="ride-person-title" class="type-title-lg truncate font-bold">{{ nameFor(member) }}</h2>
                        <p class="type-body-sm text-on-surface-variant">{{ statusFor(member) }}</p>
                    </div>
                    <IconButton
                        v-if="rides.calendar || member.id !== rides.selfId"
                        icon="close"
                        :label="`Remove ${nameFor(member)}`"
                        data-remove
                        @click="
                            rides.removeMember(member.id);
                            sheet = null;
                        "
                    />
                </div>
                <div class="bg-surface-container-high flex rounded-full p-1" role="group" aria-label="Role">
                    <button
                        v-for="driver in [false, true]"
                        :key="String(driver)"
                        class="type-label-md flex min-h-10 flex-1 items-center justify-center gap-2 rounded-full px-3 font-semibold transition-colors"
                        :class="
                            member.isDriver === driver
                                ? 'bg-secondary-container text-on-secondary-container'
                                : 'text-on-surface-variant hover:bg-on-surface/5'
                        "
                        :aria-pressed="member.isDriver === driver"
                        :data-role="driver ? 'driver' : 'passenger'"
                        @click="rides.setDriver(member.id, driver)"
                    >
                        <Icon :name="driver ? 'directionsCar' : 'seat'" :size="18" />{{
                            driver ? 'Driver' : 'Passenger'
                        }}
                    </button>
                </div>
                <div v-if="member.isDriver" class="space-y-2">
                    <p class="type-label-lg text-on-surface-variant font-semibold">Free seats for passengers</p>
                    <div class="bg-surface-container-high mx-auto flex w-fit items-center gap-3 rounded-full p-1">
                        <IconButton
                            icon="remove"
                            label="Fewer passenger seats"
                            :disabled="member.passengerSeats <= 0"
                            @click="rides.setSeats(member.id, member.passengerSeats - 1)"
                        />
                        <output class="type-title-md min-w-8 text-center font-bold tabular-nums">{{
                            member.passengerSeats
                        }}</output>
                        <IconButton
                            icon="add"
                            label="More passenger seats"
                            :disabled="member.passengerSeats >= MAX_PASSENGER_SEATS"
                            @click="rides.setSeats(member.id, member.passengerSeats + 1)"
                        />
                    </div>
                </div>
                <div v-else-if="rides.drivers.length" class="space-y-2">
                    <p class="type-label-lg text-on-surface-variant font-semibold">Rides in</p>
                    <div class="flex flex-wrap gap-2" role="group" :aria-label="`Car for ${nameFor(member)}`">
                        <button
                            v-for="driver in [null, ...rides.drivers]"
                            :key="driver?.id ?? ''"
                            type="button"
                            class="border-outline-variant type-label-lg flex min-h-9 items-center gap-2 rounded-md border px-3"
                            :class="
                                (driver?.id ?? null) === rides.effectiveDriverId(member)
                                    ? 'bg-secondary-container text-on-secondary-container'
                                    : 'hover:bg-on-surface/5'
                            "
                            :aria-pressed="(driver?.id ?? null) === rides.effectiveDriverId(member)"
                            :data-car-option="driver?.id ?? ''"
                            @click="rides.pinCar(member.id, driver?.id ?? null)"
                        >
                            <UserAvatar v-if="driver" :user-id="driver.id" :name="nameFor(driver)" :size="22" />
                            <Icon v-else name="autoAwesome" :size="16" />
                            {{
                                driver
                                    ? driver.id === rides.selfId
                                        ? 'Your car'
                                        : `${nameFor(driver)}’s car`
                                    : 'Any car'
                            }}
                        </button>
                    </div>
                </div>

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
                <div class="space-y-2">
                    <p class="type-label-lg text-on-surface-variant font-semibold">Route</p>
                    <div class="bg-surface-container-high overflow-hidden rounded-lg">
                        <template v-for="(row, index) in locationRows" :key="row.side">
                            <div v-if="index" class="bg-outline-variant ml-16 h-px" />
                            <button
                                type="button"
                                class="hover:bg-on-surface/5 flex min-h-14 w-full items-center gap-3 px-3 py-2 text-left"
                                :data-edit-location="row.side"
                                @click="openLocation(row.side)"
                            >
                                <span
                                    class="bg-surface-container-highest text-on-surface-variant grid size-10 shrink-0 place-items-center rounded-full"
                                    ><Icon :name="row.side === 'origin' ? 'tripOrigin' : 'flag'" :size="20"
                                /></span>
                                <span class="min-w-0 flex-1">
                                    <span class="type-body-sm text-on-surface-variant block">{{ row.label }}</span>
                                    <span class="type-title-sm block truncate font-semibold">{{ row.value }}</span>
                                </span>
                                <Icon name="edit" :size="18" class="text-primary" />
                            </button>
                        </template>
                    </div>
                </div>
                <button
                    type="button"
                    class="bg-primary text-on-primary type-label-lg min-h-12 w-full rounded-full font-semibold"
                    data-close-person
                    @click="sheet = null"
                >
                    Done
                </button>
            </div>
        </Dialog>
        <Dialog
            v-if="sheet === 'person' && locationSide && editingMember"
            labelledby="ride-member-location-title"
            bottom-sheet
            :z="1901"
            @close="locationSide = null"
        >
            <div class="space-y-2 px-5 pb-5">
                <h2 id="ride-member-location-title" class="type-title-lg font-bold">
                    {{
                        locationSide === 'origin'
                            ? `Pick up ${rides.objectOf(editingMember.id)} from`
                            : `Drop ${rides.objectOf(editingMember.id)} at`
                    }}
                </h2>
                <RideLocationSearch
                    v-if="rides.calendar"
                    @pick="chooseMemberLocation({ source: 'custom', ...$event, label: $event.label.slice(0, 80) })"
                />
                <input
                    v-else-if="places.length > 6"
                    v-model="locationQuery"
                    type="search"
                    :class="FIELD"
                    aria-label="Find a checkpoint"
                    placeholder="Search checkpoints"
                />
                <ul>
                    <li v-if="!editingMember.manualName">
                        <button
                            type="button"
                            class="hover:bg-on-surface/5 flex min-h-12 w-full items-center gap-3 rounded-lg px-2 text-left"
                            data-location-choice="automatic"
                            @click="chooseMemberLocation(null)"
                        >
                            <Icon name="autoAwesome" class="text-primary" /><span class="flex-1">Automatic</span>
                            <Icon v-if="!editingMember[locationSide]" name="checkCircle" class="text-primary" />
                        </button>
                    </li>
                    <li v-if="!rides.calendar && locationSide === 'origin' && rides.sharesWithMe(editingMember.id)">
                        <button
                            type="button"
                            class="hover:bg-on-surface/5 flex min-h-12 w-full items-center gap-3 rounded-lg px-2 text-left"
                            data-location-choice="live"
                            @click="chooseMemberLocation({ source: 'live' })"
                        >
                            <Icon name="myLocation" class="text-primary" /><span class="flex-1">Live location</span>
                            <Icon
                                v-if="editingMember[locationSide]?.source === 'live'"
                                name="checkCircle"
                                class="text-primary"
                            />
                        </button>
                    </li>
                    <li v-if="!editingMember.manualName && rides.homeOf(editingMember.id)">
                        <button
                            type="button"
                            class="hover:bg-on-surface/5 flex min-h-12 w-full items-center gap-3 rounded-lg px-2 text-left"
                            data-location-choice="home"
                            @click="chooseMemberLocation({ source: 'home' })"
                        >
                            <Icon name="home" class="text-primary" /><span class="flex-1">Home</span>
                            <Icon
                                v-if="editingMember[locationSide]?.source === 'home'"
                                name="checkCircle"
                                class="text-primary"
                            />
                        </button>
                    </li>
                    <li v-if="!rides.calendar && rides.place">
                        <button
                            type="button"
                            class="hover:bg-on-surface/5 flex min-h-12 w-full items-center gap-3 rounded-lg px-2 text-left"
                            data-location-choice="place"
                            @click="chooseMemberLocation({ source: 'place' })"
                        >
                            <Icon name="flag" class="text-primary" /><span class="flex-1">{{ placeName }}</span>
                            <Icon
                                v-if="editingMember[locationSide]?.source === 'place'"
                                name="checkCircle"
                                class="text-primary"
                            />
                        </button>
                    </li>
                </ul>
                <h3 v-if="places.length" class="type-label-lg text-on-surface-variant">Checkpoints</h3>
                <ul>
                    <li
                        v-for="place in places.filter(({ name }) =>
                            name.toLocaleLowerCase().includes(locationQuery.trim().toLocaleLowerCase())
                        )"
                        :key="place.id"
                    >
                        <button
                            type="button"
                            class="hover:bg-on-surface/5 flex min-h-12 w-full items-center gap-3 rounded-lg px-2 text-left"
                            :data-location-choice="`cp:${place.id}`"
                            @click="chooseMemberLocation({ source: 'checkpoint', checkpoint_id: place.id })"
                        >
                            <Icon name="place" class="text-primary" />{{ place.name }}
                        </button>
                    </li>
                </ul>
            </div>
        </Dialog>
    </div>
</template>
