import { defineStore } from 'pinia';
import { computed, ref, shallowRef, watch } from 'vue';
import { optimizeRide, RideRefusal } from '../api/rides';
import { ApiError } from '../api/tracker';
import { assignmentChanges, type CalendarRideDraft, type CalendarRideLink } from '../lib/calendar-ride';
import { decodeJwt } from '../lib/jwt';
import { metersBetween } from '../lib/geo';
import { hasPosition } from '../lib/peers';
import type { PlaceResult } from '../lib/places';
import { carIndexOf } from '../lib/ride-plan';
import type {
    RideDirection,
    RideLocation,
    RideMapPerson,
    RideMode,
    RidePlan,
    RideRequest,
    RideSetup,
    RideStop,
    RideWarning
} from '../lib/ride-plan';
import { useCheckpointsStore, type Checkpoint } from './checkpoints';
import { usePeersStore } from './peers';
import { useSessionStore } from './session';

/** Seats besides the driver's own that a new driver starts with. */
export const DEFAULT_PASSENGER_SEATS = 3;
export const MAX_PASSENGER_SEATS = 8;
/** The server plans at most this many people at once. */
export const MAX_PEOPLE = 25;
export const MAX_DRIVERS = 6;
/** Minutes a position may be old before the timeline says so. */
export const STALE_AFTER_S = 15 * 60;
/** A short pause after a change, so toggling a seat count a few times asks once. */
export const DEBOUNCE_MS = 350;

/** One person in the squad and what the planner knows about their ride. */
export interface RideMember {
    id: string;
    isDriver: boolean;
    manualName?: string;
    driverRequired?: boolean;
    /** Seats besides the driver's own; only meaningful for drivers. */
    passengerSeats: number;
    /** A driver this passenger must ride with; null lets the planner choose. */
    pinnedDriverId: string | null;
    overridesCalendarCar?: boolean;
    /**
     * Null means the direction's default: the live position going there, the place coming back;
     * the place going there, home coming back.
     */
    origin: RideLocation | null;
    destination: RideLocation | null;
}

/** Something that stops a plan from being asked for at all, with the person to blame. */
export interface RideBlocker {
    userId: string;
    message: string;
}

function newMember(id: string, isDriver: boolean): RideMember {
    return {
        id,
        isDriver,
        passengerSeats: DEFAULT_PASSENGER_SEATS,
        pinnedDriverId: null,
        origin: null,
        destination: null
    };
}

/**
 * The group ride planner: holds the squad, the trip and the mode, and asks the server for a plan
 * whenever any of them changes, after a short pause and with the newest request winning.
 */
export const useRidesStore = defineStore('rides', () => {
    const session = useSessionStore();
    const peers = usePeersStore();
    const checkpoints = useCheckpointsStore();

    const members = ref<RideMember[]>([]);
    const direction = ref<RideDirection>('to_place');
    const mode = ref<RideMode>('fastest_total');
    const avoidHighways = ref(false);
    const placeId = ref<string | null>(null);
    const searchedPlace = ref<PlaceResult | null>(null);
    const calendar = shallowRef<{
        title: string;
        profiles: Map<string, string | null>;
        names: Map<string, string>;
        cars: string[];
        assignments: Map<string, string>;
    } | null>(null);
    const ignorePreviousPlan = ref(false);
    const allCarsAlwaysNeeded = ref(false);
    const changes = computed(() =>
        calendar.value && plan.value
            ? assignmentChanges(plan.value, calendar.value.cars, calendar.value.assignments, nameOf)
            : null
    );
    /** Epoch ms the cars leave; null means now. */
    const departAt = ref<number | null>(null);

    /** The newest plan the server gave; kept on screen (dimmed) while the next is on its way. */
    const plan = shallowRef<RidePlan | null>(null);
    const hiddenRoutes = ref(new Set<string>());
    const soloRoute = ref<string | null>(null);
    const visibleRoutes = computed<ReadonlySet<string> | null>(() => {
        const cars = plan.value?.cars ?? [];
        if (soloRoute.value && cars.some(({ driverId }) => driverId === soloRoute.value)) {
            return new Set([soloRoute.value]);
        }
        const visible = cars.filter(({ driverId }) => !hiddenRoutes.value.has(driverId));
        return visible.length === cars.length ? null : new Set(visible.map(({ driverId }) => driverId));
    });

    function toggleRoute(driverId: string) {
        const visible = visibleRoutes.value;
        const cars = plan.value?.cars ?? [];
        const hidden = new Set(cars.filter((car) => visible && !visible.has(car.driverId)).map((car) => car.driverId));
        if (!hidden.delete(driverId)) hidden.add(driverId);
        soloRoute.value = null;
        hiddenRoutes.value = hidden;
    }

    function showOnlyRoute(driverId: string) {
        soloRoute.value = soloRoute.value === driverId ? null : driverId;
    }

    function showAllRoutes() {
        soloRoute.value = null;
        hiddenRoutes.value.clear();
    }

    /** Why there is no plan: a refusal or a failure of the call itself. */
    const error = shallowRef<unknown>(null);
    const loading = ref(false);
    let sequence = 0;
    let timer: ReturnType<typeof setTimeout> | undefined;

    const selfId = computed(() => {
        const sub = session.accessToken ? decodeJwt(session.accessToken)?.sub : null;
        return typeof sub === 'string' ? sub : '';
    });

    const place = computed<Checkpoint | null>(
        () =>
            checkpointById(placeId.value) ??
            (searchedPlace.value
                ? {
                      id: `search:${searchedPlace.value.latitude},${searchedPlace.value.longitude}`,
                      name: searchedPlace.value.label,
                      emoji: '',
                      latitude: searchedPlace.value.latitude,
                      longitude: searchedPlace.value.longitude,
                      radius: 10,
                      canEdit: false
                  }
                : null)
    );
    const drivers = computed(() => members.value.filter((member) => member.isDriver));
    const passengers = computed(() => members.value.filter((member) => !member.isDriver));
    /** People on the map who are not in the squad yet. */
    const candidates = computed(() =>
        peers.list.filter((peer) => !members.value.some((member) => member.id === peer.id))
    );
    /** Seats in all the cars on offer, drivers excluded. */
    const passengerSeats = computed(() => drivers.value.reduce((sum, driver) => sum + driver.passengerSeats, 0));
    /** Riders who need a seat, left-out drivers not counted. */
    const riders = computed(() => passengers.value.length);

    function checkpointById(id: string | null | undefined): Checkpoint | null {
        if (!id) return null;
        return checkpoints.checkpoints.find((checkpoint) => checkpoint.id === id) ?? null;
    }

    function isYou(userId: string): boolean {
        return userId !== '' && userId === selfId.value;
    }

    function nameOf(userId: string): string {
        if (isYou(userId)) return 'You';
        return (
            calendar.value?.names.get(userId) ??
            member(userId)?.manualName ??
            peers.peers.get(userId)?.name ??
            'Someone'
        );
    }

    /** How a sentence refers to `userId` as the object ("pick up you"). */
    function objectOf(userId: string): string {
        return isYou(userId) ? 'you' : nameOf(userId);
    }

    /** "Your" or "Bob's". */
    function possessiveOf(userId: string): string {
        return isYou(userId) ? 'Your' : `${nameOf(userId)}'s`;
    }

    const have = (userId: string) => (isYou(userId) ? 'have' : 'has');
    const be = (userId: string) => (isYou(userId) ? 'are' : 'is');

    /** Whether `userId` lets the viewer see their live position. You always do. */
    function sharesWithMe(userId: string): boolean {
        return isYou(userId) || peers.peers.get(userId)?.sharing !== false;
    }

    /** The checkpoint `userId` picked as home, if it still exists. */
    function homeOf(userId: string): Checkpoint | null {
        return checkpointById(
            calendar.value?.profiles.get(userId) ??
                (isYou(userId) ? checkpoints.homeId : peers.peers.get(userId)?.homeCheckpointId)
        );
    }

    const mapPeople = computed(() =>
        members.value.flatMap((member): RideMapPerson[] => {
            const peer = peers.peers.get(member.id);
            const carIndex = carIndexOf(plan.value, member.id);
            const start = plan.value?.cars[carIndex]?.stops.find(
                (stop) =>
                    stop.userId === member.id &&
                    (stop.type === 'start' || stop.type === 'pickup') &&
                    (stop.source !== 'live' || peer?.sharing !== false)
            );
            const live = peer && hasPosition(peer) ? { lat: peer.latitude!, lng: peer.longitude! } : null;
            const home = homeOf(member.id);
            const center = home ? { lat: home.latitude, lng: home.longitude } : null;
            const position =
                live && home && center && metersBetween(live, center) <= home.radius
                    ? center
                    : (live ?? start?.position);
            return position
                ? [
                      {
                          id: member.id,
                          name: member.manualName ?? peer?.name ?? nameOf(member.id),
                          position,
                          carIndex,
                          planned: !live
                      }
                  ]
                : [];
        })
    );

    function hasHome(userId: string): boolean {
        return calendar.value?.profiles.has(userId)
            ? !!calendar.value.profiles.get(userId) || !!homeOf(userId)
            : !!homeOf(userId);
    }

    /**
     * Where `member` starts, as the planner will use it: their own choice, else home for someone
     * who hides their location, else null (the direction's default).
     */
    function effectiveOrigin(member: RideMember): RideLocation | null {
        if (member.origin) return member.origin;
        if (calendar.value && direction.value === 'to_place' && !member.manualName) return { source: 'home' };
        if (direction.value === 'to_place' && !sharesWithMe(member.id) && homeOf(member.id)) return { source: 'home' };
        return null;
    }

    /** People the plan cannot be asked for yet, with a sentence each. */
    const blockers = computed<RideBlocker[]>(() => {
        const blocked: RideBlocker[] = [];
        for (const member of members.value) {
            const name = nameOf(member.id);
            if (calendar.value || member.manualName) {
                const going = direction.value === 'to_place';
                const homeSide = going ? member.origin : member.destination;
                const canUseHome = !member.manualName && hasHome(member.id);
                if ((!homeSide || homeSide.source === 'home') && !canUseHome) {
                    const reason = member.manualName ? 'needs a location' : 'has no home set';
                    blocked.push({
                        userId: member.id,
                        message: `${name} ${reason}. Choose where to ${going ? 'pick them up' : 'drop them off'}.`
                    });
                }
                continue;
            }
            if (direction.value === 'to_place') {
                if (!member.origin && !sharesWithMe(member.id) && !homeOf(member.id)) {
                    blocked.push({
                        userId: member.id,
                        message: `${name} hides their location and ${have(member.id)} no home set. Choose where to pick ${objectOf(member.id)} up.`
                    });
                }
            } else if (!member.destination && !homeOf(member.id)) {
                blocked.push({
                    userId: member.id,
                    message: `${name} ${have(member.id)} no home set. Choose where to drop ${objectOf(member.id)} off.`
                });
            }
        }
        return blocked;
    });

    /** Whether enough is chosen to ask for a plan. */
    const canPlan = computed(
        () =>
            place.value !== null &&
            members.value.length >= 2 &&
            members.value.length <= MAX_PEOPLE &&
            drivers.value.length > 0 &&
            drivers.value.length <= MAX_DRIVERS &&
            blockers.value.length === 0
    );

    /** What stops the plan, as a hint for the panel; null when it can be made. */
    const missing = computed<string | null>(() => {
        if (members.value.length > MAX_PEOPLE || drivers.value.length > MAX_DRIVERS) {
            return `Choose up to ${MAX_PEOPLE} people and ${MAX_DRIVERS} drivers to calculate a plan.`;
        }
        if (place.value === null) {
            return direction.value === 'to_place'
                ? 'Pick where everyone is going.'
                : 'Pick where everyone is leaving from.';
        }
        if (members.value.length < 2) return 'Add the people who are riding.';
        if (drivers.value.length === 0) return 'Someone has to drive: make one person a driver.';
        return null;
    });

    function effectiveDriverId(person: RideMember): string | null {
        if (person.isDriver) return null;
        if (person.overridesCalendarCar) return person.pinnedDriverId;
        if (ignorePreviousPlan.value) return null;
        const assigned = calendar.value?.assignments.get(person.id);
        return assigned && member(assigned)?.isDriver ? assigned : null;
    }

    function setIgnorePreviousPlan(ignore: boolean) {
        if (!calendar.value || ignorePreviousPlan.value === ignore) return;
        ignorePreviousPlan.value = ignore;
        changed();
    }

    function setAllCarsAlwaysNeeded(required: boolean) {
        if (allCarsAlwaysNeeded.value === required) return;
        allCarsAlwaysNeeded.value = required;
        changed();
    }

    function buildRequest(refreshStale = false): RideRequest {
        const setup = buildSetup(refreshStale);
        return { ...setup, trip: { ...setup.trip, place: setup.trip.place! } };
    }

    function buildSetup(refreshStale = false, saving = false): RideSetup {
        return {
            trip: {
                direction: direction.value,
                place: searchedPlace.value
                    ? { ...searchedPlace.value, label: searchedPlace.value.label.slice(0, 80) }
                    : placeId.value
                      ? { checkpoint_id: placeId.value }
                      : null,
                ...(departAt.value !== null ? { depart_at: new Date(departAt.value).toISOString() } : {})
            },
            mode: mode.value,
            ...(avoidHighways.value ? { avoid_highways: true } : {}),
            ...(refreshStale ? { refresh_stale: true } : {}),
            participants: members.value.map((member) => {
                const origin = saving && !calendar.value ? member.origin : effectiveOrigin(member);
                const driverId = effectiveDriverId(member);
                return {
                    user_id: member.id,
                    ...(member.manualName ? { manual_name: member.manualName } : {}),
                    ...(member.isDriver && (allCarsAlwaysNeeded.value || member.driverRequired !== undefined)
                        ? { driver_required: allCarsAlwaysNeeded.value || member.driverRequired! }
                        : {}),
                    role: member.isDriver ? ('driver' as const) : ('passenger' as const),
                    ...(member.isDriver ? { passenger_seats: member.passengerSeats } : {}),
                    ...(driverId ? { preferred_driver_id: driverId } : {}),
                    ...(origin ? { origin } : {}),
                    ...(member.destination ? { destination: member.destination } : {})
                };
            })
        };
    }

    function savedSetup(): RideSetup {
        return buildSetup(false, true);
    }

    function restoreSetup(setup: RideSetup) {
        reset();
        direction.value = setup.trip.direction;
        mode.value = setup.mode;
        avoidHighways.value = setup.avoid_highways ?? false;
        departAt.value = setup.trip.depart_at ? Date.parse(setup.trip.depart_at) : null;
        const savedPlace = setup.trip.place;
        if (savedPlace) {
            if ('checkpoint_id' in savedPlace) placeId.value = savedPlace.checkpoint_id;
            else searchedPlace.value = savedPlace;
        }
        members.value = setup.participants.map((person) => ({
            ...newMember(person.user_id, person.role === 'driver'),
            manualName: person.manual_name,
            driverRequired: person.driver_required,
            passengerSeats: person.passenger_seats ?? DEFAULT_PASSENGER_SEATS,
            pinnedDriverId: person.preferred_driver_id ?? null,
            overridesCalendarCar: !!person.preferred_driver_id,
            origin: person.origin ?? null,
            destination: person.destination ?? null
        }));
        changed();
    }

    // --- Planning. ---

    function finish(mine: number, next: RidePlan | null, failure: unknown) {
        // A newer change started another request: this answer is about the past.
        if (mine !== sequence) return;
        loading.value = false;
        plan.value = next;
        error.value = failure;
    }

    async function run(mine: number, refreshStale: boolean) {
        try {
            finish(mine, await optimizeRide(buildRequest(refreshStale)), null);
        } catch (failure) {
            finish(mine, null, failure);
        }
    }

    /** Plans again after the setup changed: whatever was in flight is about an older setup. */
    function changed() {
        clearTimeout(timer);
        const mine = ++sequence;
        if (!canPlan.value) {
            plan.value = null;
            error.value = null;
            loading.value = false;
            return;
        }
        loading.value = true;
        timer = setTimeout(() => void run(mine, false), DEBOUNCE_MS);
    }

    /** Plans again right now, first asking phones with an old position for a fresh one (slower). */
    async function refreshPositions() {
        if (!canPlan.value) return;
        clearTimeout(timer);
        const mine = ++sequence;
        loading.value = true;
        await run(mine, true);
    }

    /** Tries again after a failure. */
    async function retry() {
        if (!canPlan.value) return;
        clearTimeout(timer);
        const mine = ++sequence;
        loading.value = true;
        await run(mine, false);
    }

    // Someone's home or sharing changing under an open panel can unblock (or block) the plan.
    watch(canPlan, () => {
        if (members.value.length > 0) changed();
    });

    // --- Changing the setup: every change plans again. ---

    /** Starts a fresh plan with you as the driver. */
    function begin() {
        reset();
        members.value = [newMember(selfId.value, true)];
        void checkpoints.load();
        void checkpoints.loadHome();
    }

    function beginCalendar(link: CalendarRideLink, draft: CalendarRideDraft, profiles: Map<string, string | null>) {
        reset();
        allCarsAlwaysNeeded.value = true;
        direction.value = link.leg === 'return' ? 'from_place' : 'to_place';
        const ids = new Map(
            draft.participants.map((person) => [
                person.id,
                person.authId && profiles.has(person.authId) ? person.authId : `calendar:${person.id}`
            ])
        );
        const names = new Map(draft.participants.map((person) => [ids.get(person.id)!, person.name]));
        const cars: string[] = [];
        const assignments = new Map<string, string>();
        members.value = draft.participants.map((person) => {
            const id = ids.get(person.id)!;
            const member = newMember(id, person.role === 'driver');
            if (id.startsWith('calendar:')) member.manualName = person.name.slice(0, 80).trim();
            if (member.isDriver) {
                cars.push(id);
                member.passengerSeats = person.passengerSeats;
            }
            if (person.driverId !== null) {
                const driverId = ids.get(person.driverId);
                if (driverId) assignments.set(id, driverId);
            }
            return member;
        });
        calendar.value = { title: draft.title, profiles, names, cars, assignments };
        searchedPlace.value = draft.point ? { ...draft.point, label: draft.address || draft.title } : null;
        void checkpoints.load();
        void checkpoints.loadHome();
        changed();
    }

    function setDriverRequired(id: string, required: boolean) {
        const driver = member(id);
        if (!driver?.isDriver) return;
        driver.driverRequired = required;
        changed();
    }

    /** Forgets everything: the panel was closed. */
    function reset() {
        showAllRoutes();
        clearTimeout(timer);
        sequence++;
        members.value = [];
        calendar.value = null;
        ignorePreviousPlan.value = false;
        allCarsAlwaysNeeded.value = false;
        direction.value = 'to_place';
        mode.value = 'fastest_total';
        avoidHighways.value = false;
        placeId.value = null;
        searchedPlace.value = null;
        departAt.value = null;
        plan.value = null;
        error.value = null;
        loading.value = false;
    }

    function setDirection(next: RideDirection) {
        if (next === direction.value) return;
        direction.value = next;
        // Overrides were chosen for the other direction.
        for (const member of members.value) {
            member.origin = null;
            member.destination = null;
        }
        changed();
    }

    function setAvoidHighways(avoid: boolean) {
        if (avoidHighways.value === avoid) return;
        avoidHighways.value = avoid;
        changed();
    }

    function setMode(next: RideMode) {
        if (next === mode.value) return;
        mode.value = next;
        changed();
    }

    function setPlace(id: string) {
        if (placeId.value === id && !searchedPlace.value) return;
        searchedPlace.value = null;
        placeId.value = id;
        changed();
    }

    function setSearchedPlace(place: PlaceResult) {
        placeId.value = null;
        searchedPlace.value = place;
        changed();
    }

    /** A time in the future, or null for now. */
    function setDepartAt(time: number | null) {
        if (time === departAt.value) return;
        departAt.value = time;
        changed();
    }

    function member(userId: string): RideMember | undefined {
        return members.value.find((candidate) => candidate.id === userId);
    }

    function addMember(userId: string, driver = false) {
        addMembers([[userId, driver]]);
    }

    function addMembers(people: Iterable<readonly [string, boolean]>) {
        const before = members.value.length;
        for (const [userId, driver] of people) {
            if (members.value.length >= MAX_PEOPLE) break;
            if (!member(userId)) members.value.push(newMember(userId, driver));
        }
        if (members.value.length !== before) changed();
    }

    function removeMember(userId: string) {
        const before = members.value.length;
        members.value = members.value.filter((candidate) => candidate.id !== userId);
        if (members.value.length === before) return;
        for (const other of members.value) {
            if (other.pinnedDriverId === userId) other.pinnedDriverId = null;
        }
        changed();
    }

    function setDriver(userId: string, isDriver: boolean) {
        const target = member(userId);
        if (!target || target.isDriver === isDriver) return;
        target.isDriver = isDriver;
        target.pinnedDriverId = null;
        if (!isDriver) {
            for (const other of members.value) {
                if (other.pinnedDriverId === userId) other.pinnedDriverId = null;
            }
        }
        changed();
    }

    function setSeats(userId: string, seats: number) {
        const target = member(userId);
        if (!target) return;
        const next = Math.min(MAX_PASSENGER_SEATS, Math.max(0, Math.round(seats)));
        if (next === target.passengerSeats) return;
        target.passengerSeats = next;
        changed();
    }

    /** Locks a passenger to a driver's car; null goes back to "any car". */
    function pinCar(passengerId: string, driverId: string | null) {
        const target = member(passengerId);
        if (!target || target.isDriver) return;
        if (driverId !== null && member(driverId)?.isDriver !== true) return;
        target.pinnedDriverId = driverId;
        target.overridesCalendarCar = true;
        changed();
    }

    function setOrigin(userId: string, location: RideLocation | null) {
        const target = member(userId);
        if (!target) return;
        target.origin = location;
        changed();
    }

    function setDestination(userId: string, location: RideLocation | null) {
        const target = member(userId);
        if (!target) return;
        target.destination = location;
        changed();
    }

    // --- Words. ---

    function names(ids: Iterable<string>): string {
        const list = [...new Set(ids)].map(nameOf);
        if (list.length <= 1) return list.join('');
        return `${list.slice(0, -1).join(', ')} and ${list[list.length - 1]}`;
    }

    /** A sentence for `failure`, with names instead of ids. */
    function describeError(failure: unknown): string {
        if (!(failure instanceof RideRefusal)) {
            return failure instanceof ApiError ? failure.message : 'Something went wrong. Try again.';
        }
        switch (failure.kind) {
            case 'not_sharing': {
                const who = new Set(failure.userIds);
                return `${names(who)} ${who.size === 1 ? 'hides' : 'hide'} their location from you. Pick where to collect them, or use their home.`;
            }
            case 'unresolvable': {
                const parts = failure.problems.map((problem) => {
                    const name = nameOf(problem.userId);
                    const has = have(problem.userId);
                    if (problem.reason === 'no_home_set') return `${name} ${has} no home set`;
                    if (problem.reason === 'no_live_location') return `${name} ${has} no known position`;
                    return `${possessiveOf(problem.userId)} place is no longer there`;
                });
                return `${parts.join('; ')}. Choose where for them.`;
            }
            case 'no_feasible_plan':
                if (failure.warningCodes.includes('pin_infeasible')) {
                    return 'A rider is locked to a car that cannot take them. Unlock them or add seats.';
                }
                return 'There are not enough seats for everyone. Add seats or another driver.';
            case 'unknown':
                return 'Someone in the plan, or the place, no longer exists. Pick again.';
            default:
                return failure.message;
        }
    }

    /** One line of a car's timeline, worded like the phone's. */
    function describeStop(stop: RideStop): string {
        switch (stop.type) {
            case 'start': {
                const old = stop.fixAgeS !== null && stop.fixAgeS > STALE_AFTER_S;
                return `Start · ${stop.label}${old ? ` · position ${Math.round(stop.fixAgeS! / 60)} min old` : ''}`;
            }
            case 'pickup': {
                // The rider's detour is the same on pickup and dropoff: it is said once, here.
                const detour = Math.round(stop.detourDeltaS / 60);
                return `Pick up ${objectOf(stop.userId)} · ${stop.label}${detour >= 1 ? ` · +${detour} min` : ''}`;
            }
            case 'dropoff':
                return `Drop off ${objectOf(stop.userId)} · ${stop.label}`;
            default: {
                const riders = stop.passengerIds.map(objectOf);
                return `Arrive · ${stop.label}${riders.length ? ` (with ${riders.join(', ')})` : ''}`;
            }
        }
    }

    /** One timeline row: a single stop as `describeStop` words it, several at one place as one line. */
    function describeStopGroup(group: RideStop[]): string {
        if (group.length === 1) return describeStop(group[0]);
        const first = group[0];
        if (first.type === 'pickup') {
            // Each rider's detour is said once, on the pickup.
            const riders = group.map((stop) => {
                const detour = Math.round(stop.detourDeltaS / 60);
                return `${objectOf(stop.userId)}${detour >= 1 ? ` (+${detour} min)` : ''}`;
            });
            return `Pick up ${riders.join(', ')} · ${first.label}`;
        }
        return `Drop off ${group.map((stop) => objectOf(stop.userId)).join(', ')} · ${first.label}`;
    }

    /** A sentence for `warning`, with names instead of ids. */
    function describeWarning(warning: RideWarning): string {
        const id = warning.userId;
        switch (warning.code) {
            case 'stale_gps_location':
                return `${id === null ? "Someone's" : possessiveOf(id)} position is old. Refresh positions, or pick where to collect ${id === null ? 'them' : objectOf(id)}.`;
            case 'routing_estimated':
                return 'The road network is not available, so the times are rough estimates.';
            case 'unroutable_location':
                return `${id === null ? 'A start' : nameOf(id)} ${id === null ? 'is' : be(id)} outside the mapped area: that part is an estimate.`;
            case 'solver_timeout':
                return 'This is a good plan, but there may be a slightly better one.';
            case 'maps_url_truncated':
                return 'Too many stops for one Google Maps link: some are left out of it.';
            default:
                return warning.message;
        }
    }

    return {
        members,
        direction,
        mode,
        placeId,
        place,
        departAt,
        plan,
        visibleRoutes,
        soloRoute,
        toggleRoute,
        showOnlyRoute,
        showAllRoutes,
        error,
        loading,
        selfId,
        drivers,
        passengers,
        candidates,
        passengerSeats,
        riders,
        blockers,
        canPlan,
        missing,
        begin,
        beginCalendar,
        calendar,
        ignorePreviousPlan,
        setIgnorePreviousPlan,
        allCarsAlwaysNeeded,
        setAllCarsAlwaysNeeded,
        effectiveDriverId,
        changes,
        setDriverRequired,
        reset,
        setDirection,
        setMode,
        avoidHighways,
        setAvoidHighways,
        setPlace,
        setSearchedPlace,
        setDepartAt,
        addMember,
        addMembers,
        removeMember,
        setDriver,
        setSeats,
        pinCar,
        setOrigin,
        setDestination,
        refreshPositions,
        retry,
        buildRequest,
        savedSetup,
        restoreSetup,
        effectiveOrigin,
        nameOf,
        objectOf,
        possessiveOf,
        homeOf,
        mapPeople,
        sharesWithMe,
        checkpointById,
        describeError,
        describeWarning,
        describeStop,
        describeStopGroup
    };
});
