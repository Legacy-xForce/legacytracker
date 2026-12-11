import { defineStore } from 'pinia';
import { computed, ref, shallowRef } from 'vue';
import { deleteHistory, fetchHistory, NotSharingError, type HistorySession, type HistoryStop } from '../api/history';
import { addDays, addMonths, startOfDay, startOfMonth } from '../lib/dates';
import { ReplayTrack, smoothTrack } from '../lib/replay';

/** How far back the calendar goes, like the app. */
const MONTHS_BACK = 12;

export interface DaySummary {
    trips: number;
    distanceMeters: number;
    durationSeconds: number;
}

/** A month's trips per local day of the month, counted on the day they started. */
export function summarizeByDay(sessions: HistorySession[], month: Date): Map<number, DaySummary> {
    const days = new Map<number, DaySummary>();
    for (const session of sessions) {
        const start = new Date(session.startAt);
        if (start.getFullYear() !== month.getFullYear() || start.getMonth() !== month.getMonth()) continue;
        const day = days.get(start.getDate()) ?? { trips: 0, distanceMeters: 0, durationSeconds: 0 };
        days.set(start.getDate(), {
            trips: day.trips + 1,
            distanceMeters: day.distanceMeters + session.distanceMeters,
            durationSeconds: day.durationSeconds + session.durationSeconds
        });
    }
    return days;
}

function describe(reason: unknown, fallback: string): string {
    return reason instanceof NotSharingError ? reason.message : fallback;
}

export type TimelineEntry = { kind: 'trip'; session: HistorySession } | { kind: 'stop'; stop: HistoryStop };

/**
 * A day's trips with the stops between them interleaved, in the order they happened. Both lists
 * come back chronological; a stop belongs between the trip it starts at (its arrival) and the
 * next trip, which may share that same instant when the stay was split from recorded points.
 */
export function timelineEntries(trips: HistorySession[], stops: HistoryStop[]): TimelineEntry[] {
    const entries: TimelineEntry[] = [];
    let nextStop = 0;
    trips.forEach((session, index) => {
        entries.push({ kind: 'trip', session });
        const following = trips[index + 1];
        const stop = stops[nextStop];
        if (following && stop && stop.startAt >= session.endAt && stop.startAt <= following.startAt) {
            entries.push({ kind: 'stop', stop });
            nextStop += 1;
        }
    });
    return entries;
}

/**
 * One person's location history: a month calendar marking the days with trips, the picked day's
 * trips and stops, and the trip being replayed.
 */
export const useHistoryStore = defineStore('history', () => {
    const userId = ref<string | null>(null);
    const userName = ref('');
    // Only your own trips can be deleted.
    const canDelete = ref(false);
    const deleting = ref(false);
    const deleteError = ref<string | null>(null);
    const month = ref(startOfMonth(new Date()));
    const days = shallowRef(new Map<number, DaySummary>());
    const monthLoading = ref(false);
    const monthError = ref<string | null>(null);
    const selectedDay = ref<Date | null>(null);
    const trips = shallowRef<HistorySession[]>([]);
    const stops = shallowRef<HistoryStop[]>([]);
    const tripsLoading = ref(false);
    const tripsError = ref<string | null>(null);
    const playing = shallowRef<{ session: HistorySession; track: ReplayTrack } | null>(null);
    // Answers to superseded requests (a quick tap through months or days) must not land.
    let monthRequest = 0;
    let dayRequest = 0;

    const currentMonth = computed(() => startOfMonth(new Date()));
    const canGoBack = computed(() => month.value > addMonths(currentMonth.value, -MONTHS_BACK));
    const canGoForward = computed(() => month.value < currentMonth.value);

    async function showMonth(next: Date) {
        if (!userId.value) return;
        const mine = ++monthRequest;
        const nextMonth = startOfMonth(next);
        // Moving to another month drops the day picked in the old one; refreshing
        // the same month (after a delete) must leave the day and its trips alone.
        if (nextMonth.getTime() !== month.value.getTime()) {
            dayRequest++;
            selectedDay.value = null;
            trips.value = [];
            stops.value = [];
            tripsLoading.value = false;
            tripsError.value = null;
        }
        month.value = nextMonth;
        days.value = new Map();
        monthLoading.value = true;
        monthError.value = null;
        try {
            const found = await fetchHistory(userId.value, month.value, addMonths(month.value, 1), false);
            if (mine !== monthRequest) return;
            days.value = summarizeByDay(found.sessions, month.value);
        } catch (reason) {
            if (mine !== monthRequest) return;
            monthError.value = describe(reason, "Couldn't load this month's trips.");
        } finally {
            if (mine === monthRequest) monthLoading.value = false;
        }
    }

    /** Loads a day's trips and stops with their points: street names for each end, ready to replay. */
    async function selectDay(day: Date) {
        if (!userId.value) return;
        const mine = ++dayRequest;
        selectedDay.value = startOfDay(day);
        trips.value = [];
        stops.value = [];
        tripsLoading.value = true;
        tripsError.value = deleteError.value = null;
        try {
            const found = await fetchHistory(userId.value, selectedDay.value, addDays(selectedDay.value, 1), true);
            if (mine !== dayRequest) return;
            trips.value = found.sessions;
            stops.value = found.stops;
        } catch (reason) {
            if (mine !== dayRequest) return;
            tripsError.value = describe(reason, "Couldn't load this day's trips.");
        } finally {
            if (mine === dayRequest) tripsLoading.value = false;
        }
    }

    /**
     * Erases `from`..`to` of your own history, then `apply` drops what that removed from the screen
     * and the calendar is reloaded. Returns whether it went through.
     */
    async function removeRange(from: Date, to: Date, apply: () => void): Promise<boolean> {
        const who = userId.value;
        if (!who || !canDelete.value || deleting.value) return false;
        deleting.value = true;
        deleteError.value = null;
        try {
            await deleteHistory(from, to);
        } catch {
            if (userId.value === who) deleteError.value = "Couldn't delete. Check your connection and try again.";
            return false;
        } finally {
            deleting.value = false;
        }
        // Closed (or switched person) while the request was out: nothing on screen to update.
        if (userId.value !== who) return true;
        apply();
        void showMonth(month.value);
        return true;
    }

    /** Deletes one trip, all the points between its start and end. */
    function deleteTrip(session: HistorySession): Promise<boolean> {
        return removeRange(new Date(session.startAt), new Date(session.endAt), () => {
            // By start, not identity: the session may arrive wrapped in a reactive proxy.
            trips.value = trips.value.filter((trip) => trip.startAt !== session.startAt);
            // Stops touching the trip are gone with it: their other end was this trip.
            stops.value = stops.value.filter((stop) => stop.startAt > session.endAt || stop.endAt < session.startAt);
            if (playing.value?.session.startAt === session.startAt) playing.value = null;
        });
    }

    /** Deletes everything recorded on the picked day, up to its last millisecond. */
    function deleteDay(): Promise<boolean> {
        const day = selectedDay.value;
        if (!day) return Promise.resolve(false);
        return removeRange(day, new Date(addDays(day, 1).getTime() - 1), () => {
            trips.value = [];
            stops.value = [];
            playing.value = null;
        });
    }

    function open(id: string, name: string, own = false) {
        close();
        userId.value = id;
        userName.value = name;
        canDelete.value = own;
        void showMonth(new Date());
    }

    function close() {
        monthRequest++;
        dayRequest++;
        userId.value = null;
        days.value = new Map();
        selectedDay.value = null;
        trips.value = [];
        stops.value = [];
        playing.value = null;
        canDelete.value = deleting.value = false;
        monthLoading.value = tripsLoading.value = false;
        monthError.value = tripsError.value = deleteError.value = null;
    }

    function play(session: HistorySession) {
        if (session.points.length === 0) {
            tripsError.value = 'There are no points to replay.';
            return;
        }
        playing.value = { session, track: new ReplayTrack(smoothTrack(session.points)) };
    }

    function stopReplay() {
        playing.value = null;
    }

    return {
        userId,
        userName,
        canDelete,
        deleting,
        deleteError,
        month,
        days,
        monthLoading,
        monthError,
        selectedDay,
        trips,
        stops,
        tripsLoading,
        tripsError,
        playing,
        canGoBack,
        canGoForward,
        open,
        close,
        showMonth,
        selectDay,
        deleteTrip,
        deleteDay,
        play,
        stopReplay
    };
});
