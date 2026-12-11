import { createPinia, setActivePinia } from 'pinia';
import { afterEach, beforeEach, describe, expect, it, vi } from 'vitest';
import { fetchHistory, NotSharingError, parseSessions, parseStops } from '../api/history';
import { useSessionStore } from '../stores/session';
import { jsonResponse, startSession } from './helpers';

let fetchMock: ReturnType<typeof vi.fn>;

beforeEach(async () => {
    localStorage.clear();
    setActivePinia(createPinia());
    fetchMock = vi.fn();
    vi.stubGlobal('fetch', fetchMock);
    await startSession();
});

afterEach(() => vi.unstubAllGlobals());

describe('parseSessions', () => {
    it('reads summaries and points, dropping unusable ones', () => {
        const sessions = parseSessions({
            sessions: [
                {
                    start_at: '2026-06-10T10:00:00Z',
                    end_at: '2026-06-10T10:30:00Z',
                    duration_seconds: 1800,
                    distance_meters: 12000.5,
                    avg_speed: 6,
                    top_speed: 20,
                    point_count: 2,
                    points: [
                        { latitude: 1, longitude: 2, speed: 3, heading: 90, recorded_at: '2026-06-10T10:00:00Z' },
                        { latitude: 'x', longitude: 2, recorded_at: '2026-06-10T10:01:00Z' }
                    ]
                },
                { start_at: 'bad', end_at: 'bad' }
            ]
        });
        expect(sessions).toHaveLength(1);
        expect(sessions[0].distanceMeters).toBe(12000.5);
        expect(sessions[0].points).toEqual([
            { latitude: 1, longitude: 2, speed: 3, heading: 90, recordedAt: Date.parse('2026-06-10T10:00:00Z') }
        ]);
    });

    it('treats summary-only responses as having no points', () => {
        const [session] = parseSessions({
            sessions: [{ start_at: '2026-06-10T10:00:00Z', end_at: '2026-06-10T10:30:00Z' }]
        });
        expect(session.points).toEqual([]);
    });
});

describe('parseStops', () => {
    it('reads a stop with its times and place, dropping unusable ones', () => {
        const stops = parseStops({
            stops: [
                {
                    start_at: '2026-06-10T10:30:00Z',
                    end_at: '2026-06-10T12:15:00Z',
                    duration_seconds: 6300,
                    latitude: 45.07,
                    longitude: 7.68,
                    point_count: 3
                },
                { start_at: 'bad', end_at: '2026-06-10T12:15:00Z', latitude: 45.07, longitude: 7.68 },
                { start_at: '2026-06-10T10:30:00Z', end_at: '2026-06-10T12:15:00Z', latitude: 'x', longitude: 7.68 }
            ]
        });
        expect(stops).toEqual([
            {
                startAt: Date.parse('2026-06-10T10:30:00Z'),
                endAt: Date.parse('2026-06-10T12:15:00Z'),
                durationSeconds: 6300,
                latitude: 45.07,
                longitude: 7.68,
                pointCount: 3
            }
        ]);
    });

    it('treats a response without stops as having none', () => {
        expect(parseStops({ sessions: [] })).toEqual([]);
        expect(parseStops(null)).toEqual([]);
    });
});

describe('fetchHistory', () => {
    it('asks for summaries only unless points are wanted', async () => {
        fetchMock.mockImplementation(async () => jsonResponse({ sessions: [], stops: [] }));
        await fetchHistory('u2', new Date(0), new Date(1000), false);
        await fetchHistory('u2', new Date(0), new Date(1000), true);
        expect(String(fetchMock.mock.calls[1][0])).toContain('points=false');
        expect(String(fetchMock.mock.calls[2][0])).not.toContain('points=');
    });

    it('reports a hidden person without locking the user out', async () => {
        fetchMock.mockResolvedValue(jsonResponse({ error: 'not_sharing' }, 403));
        await expect(fetchHistory('u2', new Date(0), new Date(1000), false)).rejects.toBeInstanceOf(NotSharingError);
        expect(useSessionStore().isAuthenticated).toBe(true);
    });

    it('signs out when the account lost tracker access', async () => {
        fetchMock.mockResolvedValue(jsonResponse({ error: 'Missing tracker scope' }, 403));
        await expect(fetchHistory('u2', new Date(0), new Date(1000), false)).rejects.toThrow('Access denied.');
        const session = useSessionStore();
        expect(session.isAuthenticated).toBe(false);
        expect(session.signInError).toBe("This account can't use Legacy Tracker.");
    });
});
