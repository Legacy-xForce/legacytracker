import { numOrZero, time as parseTime } from '../lib/coerce';
import { ApiError, ensureOk, serverErrorText, trackerFetch } from './tracker';
import type { ReplayPoint } from '../lib/replay';

/** The person switched off sharing with us, so there is nothing to show. */
export class NotSharingError extends ApiError {
    constructor() {
        super('This person is not sharing their location with you.', 403);
    }
}

export interface HistorySession {
    startAt: number;
    endAt: number;
    durationSeconds: number;
    distanceMeters: number;
    avgSpeed: number;
    topSpeed: number;
    pointCount: number;
    /** Only present when the points were requested. */
    points: ReplayPoint[];
}

/** A stay between two trips: where they were, from arrival to departure. */
export interface HistoryStop {
    startAt: number;
    endAt: number;
    durationSeconds: number;
    latitude: number;
    longitude: number;
    pointCount: number;
}

export interface HistoryData {
    sessions: HistorySession[];
    stops: HistoryStop[];
}

const num = numOrZero;

/** NaN when absent, so a bad row can be told apart from a time at 0. */
function time(value: unknown): number {
    return parseTime(value) ?? NaN;
}

function parsePoint(raw: Record<string, unknown>): ReplayPoint | null {
    const recordedAt = time(raw.recorded_at);
    if (typeof raw.latitude !== 'number' || typeof raw.longitude !== 'number' || Number.isNaN(recordedAt)) return null;
    return {
        latitude: raw.latitude,
        longitude: raw.longitude,
        speed: num(raw.speed),
        heading: typeof raw.heading === 'number' ? raw.heading : null,
        recordedAt
    };
}

export function parseSessions(body: unknown): HistorySession[] {
    const sessions = (body as { sessions?: unknown } | null)?.sessions;
    if (!Array.isArray(sessions)) return [];
    const parsed: HistorySession[] = [];
    for (const raw of sessions as Record<string, unknown>[]) {
        const startAt = time(raw.start_at);
        const endAt = time(raw.end_at);
        if (Number.isNaN(startAt) || Number.isNaN(endAt)) continue;
        parsed.push({
            startAt,
            endAt,
            durationSeconds: num(raw.duration_seconds),
            distanceMeters: num(raw.distance_meters),
            avgSpeed: num(raw.avg_speed),
            topSpeed: num(raw.top_speed),
            pointCount: num(raw.point_count),
            points: Array.isArray(raw.points)
                ? (raw.points as Record<string, unknown>[])
                      .map(parsePoint)
                      .filter((point): point is ReplayPoint => point !== null)
                : []
        });
    }
    return parsed;
}

function parseStop(raw: Record<string, unknown>): HistoryStop | null {
    const startAt = time(raw.start_at);
    const endAt = time(raw.end_at);
    if (
        typeof raw.latitude !== 'number' ||
        typeof raw.longitude !== 'number' ||
        Number.isNaN(startAt) ||
        Number.isNaN(endAt)
    ) {
        return null;
    }
    return {
        startAt,
        endAt,
        durationSeconds: num(raw.duration_seconds),
        latitude: raw.latitude,
        longitude: raw.longitude,
        pointCount: num(raw.point_count)
    };
}

/** The stays between a history response's trips; older servers send none. */
export function parseStops(body: unknown): HistoryStop[] {
    const stops = (body as { stops?: unknown } | null)?.stops;
    if (!Array.isArray(stops)) return [];
    return (stops as Record<string, unknown>[]).map(parseStop).filter((stop): stop is HistoryStop => stop !== null);
}

/**
 * Erases the signed-in user's own stored points from `from` to `to` (both inclusive) and says how
 * many went. A trip is its start..end window; a day is the whole day. Nobody else's history can be
 * deleted, so there is no user to name.
 */
export async function deleteHistory(from: Date, to: Date): Promise<number> {
    const query = new URLSearchParams({ from: from.toISOString(), to: to.toISOString() });
    const response = await trackerFetch(`/api/v1/history?${query}`, { method: 'DELETE' });
    if (!response.ok) throw new ApiError(`Tracker error (${response.status}).`, response.status);
    const body = (await response.json().catch(() => null)) as { deleted?: unknown } | null;
    return num(body?.deleted);
}

/**
 * A person's travel sessions and the stops between them, between two instants. Without
 * `withPoints` only the summaries come back, which allows a much longer window.
 */
export async function fetchHistory(userId: string, from: Date, to: Date, withPoints: boolean): Promise<HistoryData> {
    const query = new URLSearchParams({ user_id: userId, from: from.toISOString(), to: to.toISOString() });
    if (!withPoints) query.set('points', 'false');
    const response = await trackerFetch(`/api/v1/history?${query}`);
    if (response.status === 403) {
        if ((await serverErrorText(response)) === 'not_sharing') throw new NotSharingError();
        throw new ApiError('Access denied.', 403);
    }
    await ensureOk(response);
    const body = await response.json();
    return { sessions: parseSessions(body), stops: parseStops(body) };
}
