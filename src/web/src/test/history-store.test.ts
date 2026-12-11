import { describe, expect, it } from 'vitest';
import type { HistorySession, HistoryStop } from '../api/history';
import { formatLongDay, formatMonth, formatTripDuration } from '../lib/format';
import { addMonths, startOfMonth } from '../lib/dates';
import { summarizeByDay, timelineEntries } from '../stores/history';

function trip(start: Date, minutes: number, meters: number): HistorySession {
    return {
        startAt: start.getTime(),
        endAt: start.getTime() + minutes * 60_000,
        durationSeconds: minutes * 60,
        distanceMeters: meters,
        avgSpeed: 5,
        topSpeed: 10,
        pointCount: 10,
        points: []
    };
}

describe('summarizeByDay', () => {
    it('adds up each local day of the month, by the day trips started', () => {
        const october = new Date(2026, 9, 1);
        const days = summarizeByDay(
            [
                trip(new Date(2026, 9, 14, 8, 0), 20, 5000),
                trip(new Date(2026, 9, 14, 18, 30), 10, 1500),
                trip(new Date(2026, 9, 3, 23, 50), 30, 9000),
                // Another month: not counted.
                trip(new Date(2026, 8, 30, 12, 0), 5, 100)
            ],
            october
        );
        expect([...days.keys()].sort((a, b) => a - b)).toEqual([3, 14]);
        expect(days.get(14)).toEqual({ trips: 2, distanceMeters: 6500, durationSeconds: 1800 });
    });
});

function stop(at: Date, minutes: number): HistoryStop {
    return {
        startAt: at.getTime(),
        endAt: at.getTime() + minutes * 60_000,
        durationSeconds: minutes * 60,
        latitude: 45.07,
        longitude: 7.68,
        pointCount: 2
    };
}

describe('timelineEntries', () => {
    it('weaves each stop between the trip it follows and the next one', () => {
        const morning = trip(new Date(2026, 9, 14, 8, 0), 30, 5000);
        const evening = trip(new Date(2026, 9, 14, 18, 0), 20, 4000);
        const midday = stop(new Date(2026, 9, 14, 8, 30), 570);
        const entries = timelineEntries([morning, evening], [midday]);
        expect(entries.map((entry) => entry.kind)).toEqual(['trip', 'stop', 'trip']);
    });

    it('places a stop that shares the boundary instant with both trips', () => {
        // A sustained-stop split: the next trip starts at the stay's first fix.
        const first = trip(new Date(2026, 9, 14, 8, 0), 30, 5000);
        const second = trip(new Date(2026, 9, 14, 8, 30), 20, 4000);
        const stay = stop(new Date(2026, 9, 14, 8, 30), 12);
        expect(timelineEntries([first, second], [stay]).map((entry) => entry.kind)).toEqual(['trip', 'stop', 'trip']);
    });

    it('skips stops that belong to no pair of trips', () => {
        const only = trip(new Date(2026, 9, 14, 8, 0), 30, 5000);
        const before = stop(new Date(2026, 9, 14, 6, 0), 60);
        const after = stop(new Date(2026, 9, 14, 8, 30), 60);
        expect(timelineEntries([only], [before, after]).map((entry) => entry.kind)).toEqual(['trip']);
    });
});

describe('months', () => {
    it('steps a month at a time from its first day', () => {
        expect(startOfMonth(new Date(2026, 9, 14, 13))).toEqual(new Date(2026, 9, 1));
        expect(addMonths(new Date(2026, 0, 1), -1)).toEqual(new Date(2025, 11, 1));
    });
});

describe('history formatting', () => {
    it('names days and months like the app', () => {
        expect(formatLongDay(new Date(2026, 9, 14))).toBe('Wednesday, 14 October');
        expect(formatMonth(new Date(2026, 9, 14))).toBe('October 2026');
    });

    it('rounds trips to whole minutes, never under one', () => {
        expect(formatTripDuration(20)).toBe('1m');
        expect(formatTripDuration(12 * 60)).toBe('12m');
        expect(formatTripDuration(65 * 60)).toBe('1h 5m');
        expect(formatTripDuration(120 * 60)).toBe('2h');
    });
});
