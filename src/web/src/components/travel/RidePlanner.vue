<script setup lang="ts">
import { computed, onBeforeUnmount, ref, watch } from 'vue';
import UserAvatar from '../UserAvatar.vue';
import Dialog from '../ui/Dialog.vue';
import Icon from '../ui/Icon.vue';
import IconButton from '../ui/IconButton.vue';
import ProgressBar from '../ui/ProgressBar.vue';
import StateBlock from '../ui/StateBlock.vue';
import Switch from '../ui/Switch.vue';
import { formatClock, formatDistance, formatTripDuration, plural } from '../../lib/format';
import {
    carColorToken,
    carIndexOf,
    longestDurationS,
    totalDurationS,
    type RideDirection,
    type RideLocation,
    type RideMode,
    type SavedRideSummary
} from '../../lib/ride-plan';
import { metersBetween } from '../../lib/geo';
import type { IconName } from '../../lib/icons';
import { usePeersStore } from '../../stores/peers';
import { hasPosition } from '../../lib/peers';
import { searchPlaces, type PlaceResult } from '../../lib/places';
import { fetchSavedRide, listSavedRides, saveRide } from '../../api/rides';
import { fetchRideDraft, fetchRideProfiles } from '../../api/calendar';
import type { CalendarRideLink } from '../../lib/calendar-ride';
import RideCarCard from './RideCarCard.vue';
import RideLocationSearch from './RideLocationSearch.vue';
import RidePickerOption from './RidePickerOption.vue';
import SegmentedControl from '../ui/SegmentedControl.vue';
import RideTimePicker from './RideTimePicker.vue';
import { useCheckpointsStore, type Checkpoint } from '../../stores/checkpoints';
import { MAX_DRIVERS, MAX_PASSENGER_SEATS, MAX_PEOPLE, useRidesStore, type RideMember } from '../../stores/rides';

const rides = useRidesStore();
const checkpoints = useCheckpointsStore();

const peers = usePeersStore();
const DIRECTIONS = [
    { id: 'to_place', label: 'Going there', icon: 'nearMe' },
    { id: 'from_place', label: 'Heading home', icon: 'homeFill' }
] as const satisfies readonly { id: RideDirection; label: string; icon: IconName }[];
const MODES = [
    { id: 'fastest_total', label: 'Least driving', icon: 'bolt' },
    { id: 'balanced_detours', label: 'Fair detours', icon: 'balance' }
] as const satisfies readonly { id: RideMode; label: string; icon: IconName }[];
const ROLES = [
    { id: 'passenger', label: 'Passenger', icon: 'seat' },
    { id: 'driver', label: 'Driver', icon: 'directionsCar' }
] as const;

const props = defineProps<{ calendarLink?: CalendarRideLink | null; sidebar?: boolean }>();
const sheet = ref<'place' | 'depart' | 'add' | 'person' | null>(null);
const editingId = ref<string | null>(null);
const locationSide = ref<'origin' | 'destination' | null>(null);
const locationQuery = ref('');
const editingMember = computed(() => rides.members.find(({ id }) => id === editingId.value));
const pickedPeople = ref(new Map<string, boolean>());
const peopleQuery = ref('');
const importing = ref(false);
const importError = ref('');
const savedDialog = ref<'save' | 'list' | null>(null);
const tripName = ref('');
const currentSavedTrip = ref<SavedRideSummary | null>(null);
const savedName = computed(() => currentSavedTrip.value?.name);
const savedTrips = ref<SavedRideSummary[]>([]);
const savedBusy = ref(false);
const savedError = ref('');
const savedNotice = ref('');
let savedSequence = 0;

function closeSavedDialog() {
    savedSequence++;
    savedDialog.value = null;
    savedBusy.value = false;
    savedError.value = '';
}

function openSaveDialog() {
    tripName.value = (savedName.value ?? rides.calendar?.title ?? rides.place?.name ?? '').slice(0, 80);
    savedNotice.value = '';
    savedDialog.value = 'save';
}

async function openSavedTrips() {
    savedDialog.value = 'list';
    savedTrips.value = [];
    savedNotice.value = '';
    await savedAction(async (current) => {
        const trips = await listSavedRides();
        if (current()) savedTrips.value = trips;
    }, 'Could not load saved trips.');
}

async function savedAction(action: (current: () => boolean) => Promise<void>, fallback: string) {
    if (savedBusy.value) return;
    const sequence = ++savedSequence;
    const current = () => sequence === savedSequence;
    savedBusy.value = true;
    savedError.value = '';
    try {
        await action(current);
    } catch (error) {
        if (current()) savedError.value = error instanceof Error ? error.message : fallback;
    } finally {
        if (current()) savedBusy.value = false;
    }
}

async function saveCurrentRide() {
    const name = tripName.value.trim();
    if (!name) return;
    await savedAction(async (current) => {
        const trip = await saveRide(name, rides.savedSetup(), currentSavedTrip.value?.id);
        if (!current()) return;
        currentSavedTrip.value = trip;
        savedNotice.value = 'Trip saved.';
        closeSavedDialog();
    }, 'Could not save this trip.');
}

async function openSavedRide(id: string) {
    await savedAction(async (current) => {
        const trip = await fetchSavedRide(id);
        if (!current()) return;
        rides.restoreSetup(trip.setup);
        currentSavedTrip.value = trip;
        query.value = '';
        closeSavedDialog();
    }, 'Could not open this trip.');
}

let importSequence = 0;
async function loadDraft() {
    const sequence = ++importSequence;
    importError.value = '';
    closeSavedDialog();
    currentSavedTrip.value = null;
    savedNotice.value = '';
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
const activeSearch = computed(() => {
    if (sheet.value === 'place') return query.value;
    if (sheet.value === 'person' && locationSide.value && (rides.calendar || editingMember.value?.manualName))
        return locationQuery.value;
    return '';
});
watch(activeSearch, (value) => {
    const sequence = ++searchSequence;
    clearTimeout(searchTimer);
    searchResults.value = [];
    searchError.value = false;
    searching.value = false;
    if (value.trim().length < 3) return;
    searching.value = true;
    searchTimer = setTimeout(async () => {
        try {
            const results = await searchPlaces(value.trim());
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
    savedSequence++;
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
const departureLabel = computed(() => {
    if (rides.departAt === null) return 'Leave now';
    const day = new Date(rides.departAt).toDateString() === new Date().toDateString() ? '' : ' tomorrow';
    return `Leave${day} at ${formatClock(rides.departAt)}`;
});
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

function confirmDeparture(time: number) {
    rides.setDepartAt(time);
    sheet.value = null;
}

function distanceTo(place: Checkpoint): string | undefined {
    const self = peers.peers.get(rides.selfId);
    if (!self || !hasPosition(self)) return undefined;
    return formatDistance(
        metersBetween({ lat: self.latitude!, lng: self.longitude! }, { lat: place.latitude, lng: place.longitude })
    );
}

function locationLabel(member: RideMember, side: 'origin' | 'destination'): string {
    const location = side === 'origin' ? rides.effectiveOrigin(member) : member.destination;
    switch (location?.source) {
        case 'live':
            return 'Live position';
        case 'home': {
            const home = rides.homeOf(member.id);
            return home ? `Home · ${home.name}` : 'Home';
        }
        case 'place':
            return placeName.value;
        case 'checkpoint':
            return rides.checkpointById(location.checkpoint_id)?.name ?? 'A checkpoint';
        case 'custom':
            return location.label ?? 'A pin';
    }
    if ((side === 'origin') === going.value && (rides.calendar || member.manualName)) {
        return member.manualName ? 'Choose a location' : 'Home';
    }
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
        .filter((side) => (!rides.calendar && !member.manualName) || (side === 'origin') === going.value)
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

const currentLocation = computed(() => {
    const member = editingMember.value;
    return member && locationSide.value ? member[locationSide.value] : null;
});

const locationOptions = computed(() => {
    const member = editingMember.value;
    const side = locationSide.value;
    if (!member || !side) return [];
    const current = currentLocation.value;
    const options: {
        id: string;
        icon: IconName;
        label: string;
        subtitle?: string;
        selected: boolean;
        disabled?: boolean;
        value: RideLocation | null;
    }[] = [];
    if (!member.manualName) {
        const defaultLabel =
            side === 'origin'
                ? going.value
                    ? rides.calendar
                        ? 'Their home'
                        : 'Their live location'
                    : 'Where the ride starts'
                : going.value
                  ? 'Where the ride ends'
                  : 'Their home';
        options.push({
            id: 'automatic',
            icon: 'autoAwesome',
            label: 'Automatic',
            subtitle: defaultLabel,
            selected: !current,
            value: null
        });
    }
    if (!rides.calendar && !member.manualName && side === 'origin' && going.value) {
        const shared = rides.sharesWithMe(member.id);
        options.push({
            id: 'live',
            icon: 'myLocation',
            label: 'Live location',
            subtitle: shared ? undefined : 'Hidden from you',
            selected: current?.source === 'live',
            disabled: !shared,
            value: { source: 'live' }
        });
    }
    if (!member.manualName) {
        const home = rides.homeOf(member.id);
        options.push({
            id: 'home',
            icon: 'home',
            label: 'Home',
            subtitle: home?.name ?? 'No home checkpoint chosen',
            selected: current?.source === 'home',
            disabled: !home,
            value: { source: 'home' }
        });
    }
    if (!rides.calendar && !member.manualName) {
        options.push({
            id: 'place',
            icon: 'flag',
            label: placeName.value,
            subtitle: "The trip's place",
            selected: current?.source === 'place',
            value: { source: 'place' }
        });
    }
    return options;
});

const matchingLocationPlaces = computed(() =>
    places.value.filter(({ name }) => name.toLocaleLowerCase().includes(locationQuery.value.trim().toLocaleLowerCase()))
);

function chooseCustomLocation(result: PlaceResult) {
    chooseMemberLocation({ source: 'custom', ...result, label: result.label.slice(0, 80) });
}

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
    <div v-if="importing" class="mx-auto w-full max-w-[640px] px-4 pt-1 pb-8" role="status">
        <span class="sr-only">Loading the Calendar carpool</span>
        <div class="space-y-3 motion-safe:animate-pulse" aria-hidden="true">
            <div class="bg-surface-container-highest h-5 w-42 rounded-full" />
            <div class="bg-surface-container-highest h-14 rounded-lg" />
            <div class="bg-surface-container-highest h-14 rounded-lg" />
            <div class="bg-surface-container-highest mt-6 h-4 w-28 rounded-full" />
            <div class="bg-surface-container-highest h-16 rounded-lg" />
            <div class="bg-surface-container-highest h-16 rounded-lg" />
        </div>
    </div>
    <div v-else-if="importError" class="space-y-4 p-4" aria-live="polite">
        <p>{{ importError }}</p>
        <button type="button" class="text-primary font-medium" @click="loadDraft">Try again</button>
    </div>
    <div v-else class="mx-auto w-full max-w-[640px] space-y-5 px-4 pt-1 pb-8" data-ride-planner>
        <div class="space-y-2">
            <h2 v-if="savedName" class="type-title-md break-words">{{ savedName }}</h2>
            <div class="flex flex-wrap gap-2">
                <button
                    type="button"
                    class="type-label-lg bg-primary text-on-primary min-h-11 rounded-full px-4"
                    @click="openSaveDialog"
                >
                    Save trip
                </button>
                <button
                    type="button"
                    class="type-label-lg bg-secondary-container text-on-secondary-container min-h-11 rounded-full px-4"
                    @click="openSavedTrips"
                >
                    Saved trips
                </button>
            </div>
            <p v-if="savedNotice" role="status" class="type-body-sm text-on-surface-variant">{{ savedNotice }}</p>
        </div>

        <Dialog v-if="savedDialog" centered labelledby="saved-ride-title" @close="closeSavedDialog">
            <div class="space-y-4 p-6">
                <h2 id="saved-ride-title" class="type-headline-sm">
                    {{ savedDialog === 'save' ? 'Save trip' : 'Saved trips' }}
                </h2>
                <form v-if="savedDialog === 'save'" class="space-y-4" @submit.prevent="saveCurrentRide">
                    <label class="type-label-lg block">
                        Trip name
                        <input
                            v-model="tripName"
                            required
                            maxlength="80"
                            :disabled="savedBusy"
                            class="type-body-lg border-outline mt-1 min-h-12 w-full rounded-md border px-3"
                        />
                    </label>
                    <p v-if="savedError" role="alert" class="type-body-sm text-error">{{ savedError }}</p>
                    <div class="flex justify-end gap-2">
                        <button
                            type="button"
                            class="type-label-lg text-primary min-h-11 px-4"
                            @click="closeSavedDialog"
                        >
                            Cancel
                        </button>
                        <button
                            type="submit"
                            class="type-label-lg bg-primary text-on-primary min-h-11 rounded-full px-4 disabled:opacity-40"
                            :disabled="savedBusy || !tripName.trim()"
                        >
                            {{ savedBusy ? 'Saving…' : 'Save' }}
                        </button>
                    </div>
                </form>
                <div v-else class="space-y-3">
                    <p v-if="savedBusy" role="status" class="type-body-md">Loading…</p>
                    <p v-if="savedError" role="alert" class="type-body-sm text-error">{{ savedError }}</p>
                    <p v-if="!savedBusy && !savedError && !savedTrips.length" class="type-body-md">
                        No saved trips yet.
                    </p>
                    <ul v-if="savedTrips.length">
                        <li v-for="trip in savedTrips" :key="trip.id">
                            <button
                                type="button"
                                class="type-body-lg hover:bg-surface-container-high min-h-12 w-full rounded-md px-2 text-start break-words"
                                :disabled="savedBusy"
                                @click="openSavedRide(trip.id)"
                            >
                                {{ trip.name }}
                            </button>
                        </li>
                    </ul>
                    <div class="flex justify-end gap-2">
                        <button
                            v-if="savedError && !savedTrips.length"
                            type="button"
                            class="type-label-lg text-primary min-h-11 px-4"
                            @click="openSavedTrips"
                        >
                            Try again
                        </button>
                        <button
                            type="button"
                            class="type-label-lg text-primary min-h-11 px-4"
                            @click="closeSavedDialog"
                        >
                            Close
                        </button>
                    </div>
                </div>
            </div>
        </Dialog>

        <!-- The trip: which way, and the place. -->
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
                                <span class="type-body-md min-w-0 flex-1 truncate">{{
                                    rides.nameOf(car.driverId)
                                }}</span>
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
                    class="primary-action type-label-lg flex min-h-10 items-center gap-2 rounded-full px-4 disabled:opacity-50"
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

        <Dialog
            v-if="sheet === 'place'"
            labelledby="ride-place-title"
            bottom-sheet
            :sidebar="sidebar"
            @close="sheet = null"
        >
            <h2 id="ride-place-title" class="type-title-lg px-5 pb-2 font-bold">
                {{ going ? 'Where is everyone going?' : 'Where does the ride start?' }}
            </h2>
            <div class="px-4 pt-1 pb-2">
                <RideLocationSearch v-model="query" label="Search for a place or address" />
            </div>
            <h3 v-if="places.length" class="type-label-lg text-on-surface-variant px-5 pt-3.5 pb-1 font-bold">
                Checkpoints
            </h3>
            <ul>
                <li v-for="place in matchingPlaces" :key="place.id">
                    <RidePickerOption
                        :label="place.name"
                        :icon="place.id === checkpoints.homeId ? 'home' : 'place'"
                        :emoji="place.id === checkpoints.homeId ? '' : place.emoji"
                        :subtitle="place.id === checkpoints.homeId ? 'Your home' : undefined"
                        :selected="place.id === rides.placeId"
                        :trailing="distanceTo(place)"
                        :data-place="place.id"
                        @click="
                            rides.setPlace(place.id);
                            query = '';
                            sheet = null;
                        "
                    />
                </li>
                <li v-for="result in searchResults" :key="`${result.latitude},${result.longitude},${result.label}`">
                    <RidePickerOption :label="result.label" icon="place" @click="pickSearchResult(result)" />
                </li>
            </ul>
            <p v-if="searching || searchError" class="type-body-md px-5 py-3" role="status">
                {{ searching ? 'Searching…' : 'Search failed. Please try again.' }}
            </p>
            <p
                v-else-if="!matchingPlaces.length && !searchResults.length"
                class="type-body-md text-on-surface-variant px-5 py-3"
            >
                {{ query.trim() ? `Nothing matches “${query.trim()}”.` : 'Search for a place or address.' }}
            </p>
            <div class="h-2 shrink-0" />
        </Dialog>

        <Dialog
            v-if="sheet === 'depart'"
            labelledby="ride-depart-title"
            bottom-sheet
            :sidebar="sidebar"
            @close="sheet = null"
        >
            <RideTimePicker :value="rides.departAt" @confirm="confirmDeparture" @cancel="sheet = null" />
        </Dialog>

        <Dialog
            v-if="sheet === 'add'"
            labelledby="ride-add-title"
            bottom-sheet
            :sidebar="sidebar"
            @close="sheet = null"
        >
            <div class="space-y-2 px-5 pb-5">
                <h2 id="ride-add-title" class="type-title-lg font-bold">Who's coming?</h2>
                <p v-if="!rides.candidates.length" class="type-body-md pb-3">Everyone is already in the ride.</p>
                <template v-else>
                    <p class="type-body-sm text-on-surface-variant">
                        Tap people to add them. Tap the car to make someone a driver.
                    </p>
                    <RideLocationSearch v-if="rides.candidates.length > 6" v-model="peopleQuery" label="Find people" />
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
                        class="primary-action type-label-lg flex min-h-12 w-full items-center justify-center gap-2 rounded-full disabled:opacity-50"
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
            :sidebar="sidebar"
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
                <SegmentedControl
                    kind="role"
                    label="Role"
                    :options="ROLES"
                    :value="member.isDriver ? 'driver' : 'passenger'"
                    @select="rides.setDriver(member.id, $event === 'driver')"
                />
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
                                    ? 'primary-action border-action-primary'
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

                <div v-if="member.isDriver" class="type-label-sm flex items-center justify-between gap-2">
                    <span>Car always needed</span>
                    <Switch
                        label="Car always needed"
                        :model-value="
                            rides.allCarsAlwaysNeeded || (member.driverRequired ?? rides.direction === 'from_place')
                        "
                        :disabled="rides.allCarsAlwaysNeeded"
                        @update:model-value="rides.setDriverRequired(member.id, $event)"
                    />
                </div>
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
                    class="primary-action type-label-lg min-h-12 w-full rounded-full"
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
            :sidebar="sidebar"
            :z="1901"
            @close="locationSide = null"
        >
            <h2 id="ride-member-location-title" class="type-title-lg px-5 pb-2 font-bold">
                {{
                    locationSide === 'origin'
                        ? `Pick up ${rides.objectOf(editingMember.id)} from`
                        : `Drop ${rides.objectOf(editingMember.id)} at`
                }}
            </h2>
            <div v-if="rides.calendar || editingMember?.manualName || places.length > 8" class="px-4 pt-1 pb-2">
                <RideLocationSearch v-model="locationQuery" label="Search for a location" />
            </div>
            <ul v-if="!locationQuery.trim()">
                <li v-for="option in locationOptions" :key="option.id">
                    <RidePickerOption
                        :label="option.label"
                        :subtitle="option.subtitle"
                        :icon="option.icon"
                        :selected="option.selected"
                        :disabled="option.disabled"
                        :data-location-choice="option.id"
                        @click="chooseMemberLocation(option.value)"
                    />
                </li>
            </ul>
            <h3 v-if="places.length" class="type-label-lg text-on-surface-variant px-5 pt-3.5 pb-1 font-bold">
                Checkpoints
            </h3>
            <ul>
                <li v-for="place in matchingLocationPlaces" :key="place.id">
                    <RidePickerOption
                        :label="[place.emoji, place.name].filter(Boolean).join(' ')"
                        icon="pinDrop"
                        :selected="
                            currentLocation?.source === 'checkpoint' && currentLocation.checkpoint_id === place.id
                        "
                        :data-location-choice="`cp:${place.id}`"
                        @click="chooseMemberLocation({ source: 'checkpoint', checkpoint_id: place.id })"
                    />
                </li>
                <li v-for="result in searchResults" :key="`${result.latitude},${result.longitude},${result.label}`">
                    <RidePickerOption :label="result.label" icon="place" @click="chooseCustomLocation(result)" />
                </li>
            </ul>
            <p v-if="searching || searchError" class="type-body-md px-5 py-3" role="status">
                {{ searching ? 'Searching…' : 'Search failed. Please try again.' }}
            </p>
            <p
                v-else-if="locationQuery.trim() && !matchingLocationPlaces.length && !searchResults.length"
                class="type-body-md text-on-surface-variant px-5 py-3"
            >
                Nothing matches “{{ locationQuery.trim() }}”.
            </p>
            <div class="h-2 shrink-0" />
        </Dialog>
    </div>
</template>
