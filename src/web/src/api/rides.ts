import {
    parseRidePlan,
    type RidePlan,
    type RideRequest,
    type RideSetup,
    type SavedRide,
    type SavedRideSummary
} from '../lib/ride-plan';
import { ApiError, trackerFetch, trackerJson } from './tracker';

/** Asking phones for a fresh position can take the server up to 25 s. */
const TIMEOUT_MS = 40_000;

/** Why a person's start or end could not be worked out. */
export interface RideProblem {
    userId: string;
    /** `origin` or `destination`. */
    field: string;
    /** `no_home_set`, `no_live_location` or `unknown_checkpoint`. */
    reason: string;
}

export type RideRefusalKind =
    /** Someone's live position was asked for, but they hide it from the viewer. */
    | 'not_sharing'
    /** Someone has no usable start or end (no home, no position). */
    | 'unresolvable'
    /** No arrangement of the cars carries everybody. */
    | 'no_feasible_plan'
    /** A participant or the place does not exist (any more). */
    | 'unknown'
    /** The server rejected the request itself. */
    | 'invalid';

/**
 * The server understood the request and said there is no plan. It carries the facts, so the panel
 * can name the people involved; `message` is the generic fallback.
 */
export class RideRefusal extends ApiError {
    constructor(
        readonly kind: RideRefusalKind,
        message: string,
        status: number,
        readonly userIds: string[] = [],
        readonly problems: RideProblem[] = [],
        readonly warningCodes: string[] = []
    ) {
        super(message, status);
    }
}

function strings(value: unknown): string[] {
    return Array.isArray(value) ? value.map((item) => String(item)) : [];
}

function refusal(status: number, body: Record<string, unknown>): ApiError {
    const error = typeof body.error === 'string' ? body.error : null;
    if (status === 403 && error === 'not_sharing') {
        return new RideRefusal('not_sharing', 'Someone hides their location from you.', status, strings(body.user_ids));
    }
    if (status === 422 && error === 'unresolvable_location') {
        const problems = Array.isArray(body.problems) ? body.problems : [];
        return new RideRefusal(
            'unresolvable',
            'Someone has no start or end to plan with.',
            status,
            [],
            problems.flatMap((raw): RideProblem[] => {
                if (typeof raw !== 'object' || raw === null) return [];
                const item = raw as Record<string, unknown>;
                if (typeof item.user_id !== 'string') return [];
                return [
                    {
                        userId: item.user_id,
                        field: typeof item.field === 'string' ? item.field : 'origin',
                        reason: typeof item.reason === 'string' ? item.reason : ''
                    }
                ];
            })
        );
    }
    if (status === 422 && error === 'no_feasible_plan') {
        const warnings = Array.isArray(body.warnings) ? body.warnings : [];
        return new RideRefusal(
            'no_feasible_plan',
            'No arrangement of these cars works.',
            status,
            [],
            [],
            warnings.map((raw) => String((raw as { code?: unknown } | null)?.code ?? ''))
        );
    }
    if (status === 404) {
        return new RideRefusal(
            'unknown',
            'Someone in the plan, or the place, no longer exists.',
            status,
            strings(body.user_ids)
        );
    }
    if (status === 400) {
        return new RideRefusal('invalid', error ?? 'The plan could not be understood.', status);
    }
    if (status === 403) return new ApiError(error ?? 'You are not allowed to plan rides.', status);
    return new ApiError(`Something went wrong (${status}). Try again.`, status);
}

/** Plans the group's rides. The call is stateless: the server stores nothing. */
export async function optimizeRide(request: RideRequest): Promise<RidePlan> {
    const controller = new AbortController();
    const timer = setTimeout(() => controller.abort(), TIMEOUT_MS);
    let response: Response;
    try {
        response = await trackerFetch('/api/v1/rides/optimize', {
            method: 'POST',
            headers: { 'content-type': 'application/json' },
            body: JSON.stringify(request),
            signal: controller.signal
        });
    } finally {
        clearTimeout(timer);
    }
    const body = (await response.json().catch(() => ({}))) as unknown;
    if (response.status === 200) {
        try {
            return parseRidePlan(body);
        } catch {
            throw new ApiError('The server sent a plan this page cannot read.', 200);
        }
    }
    throw refusal(response.status, typeof body === 'object' && body !== null ? (body as Record<string, unknown>) : {});
}

const SAVED_RIDES = '/api/v1/rides/saved';

export async function listSavedRides(): Promise<SavedRideSummary[]> {
    return (await trackerJson<{ trips: SavedRideSummary[] }>(SAVED_RIDES)).trips;
}

export function fetchSavedRide(id: string): Promise<SavedRide> {
    return trackerJson<SavedRide>(`${SAVED_RIDES}/${encodeURIComponent(id)}`);
}

export function saveRide(name: string, setup: RideSetup, id?: string): Promise<SavedRideSummary> {
    const path = id ? `${SAVED_RIDES}/${encodeURIComponent(id)}` : SAVED_RIDES;
    return trackerJson<SavedRideSummary>(path, {
        method: id ? 'PUT' : 'POST',
        headers: { 'content-type': 'application/json' },
        body: JSON.stringify({ name, setup })
    });
}
