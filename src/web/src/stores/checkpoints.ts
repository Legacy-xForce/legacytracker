import { defineStore } from 'pinia';
import { ref } from 'vue';
import { ApiError, serverErrorText, trackerFetch, trackerJson } from '../api/tracker';
import { haversine } from '../lib/replay';

export interface Checkpoint {
    id: string;
    name: string;
    /** One emoji shown next to the name, or an empty string. */
    emoji: string;
    latitude: number;
    longitude: number;
    /** Metres. */
    radius: number;
    /** Whether the caller created it or is an admin; the server decides. */
    canEdit: boolean;
}

export const MIN_RADIUS_M = 10;
export const MAX_RADIUS_M = 250;
export const MAX_NAME_LENGTH = 60;

/** What the editor submits. */
export interface CheckpointInput {
    name: string;
    latitude: number;
    longitude: number;
    radius: number;
    /** Omitted by older callers and the API's backwards-compatible path. */
    emoji?: string;
}

/** A save the server refused, with a message safe to show. `nameTaken` marks the 409. */
export class CheckpointError extends Error {
    constructor(
        message: string,
        readonly nameTaken = false
    ) {
        super(message);
    }
}

export function parseCheckpoints(body: unknown): Checkpoint[] {
    const list = (body as { checkpoints?: unknown } | null)?.checkpoints;
    if (!Array.isArray(list)) return [];
    const parsed: Checkpoint[] = [];
    for (const raw of list as Record<string, unknown>[]) {
        const { id, name, emoji, latitude, longitude, radius_m: radius, can_edit: canEdit } = raw;
        if (
            (typeof id !== 'string' && typeof id !== 'number') ||
            typeof name !== 'string' ||
            typeof latitude !== 'number' ||
            typeof longitude !== 'number' ||
            typeof radius !== 'number'
        ) {
            continue;
        }
        parsed.push({
            id: String(id),
            name,
            emoji: typeof emoji === 'string' ? emoji : '',
            latitude,
            longitude,
            radius,
            canEdit: canEdit === true
        });
    }
    return parsed;
}

/**
 * The saved place a point is inside, if any. Overlaps go to the smallest radius (the most specific
 * place); ties go to the nearest centre. Mirrors the server and the phone app.
 */
export function resolveCheckpoint(latitude: number, longitude: number, checkpoints: Checkpoint[]): Checkpoint | null {
    let best: Checkpoint | null = null;
    let bestDistance = Infinity;
    for (const checkpoint of checkpoints) {
        const meters = haversine(latitude, longitude, checkpoint.latitude, checkpoint.longitude);
        if (meters > checkpoint.radius) continue;
        if (!best || checkpoint.radius < best.radius || (checkpoint.radius === best.radius && meters < bestDistance)) {
            best = checkpoint;
            bestDistance = meters;
        }
    }
    return best;
}

function body(input: CheckpointInput): string {
    return JSON.stringify({
        name: input.name,
        emoji: input.emoji ?? '',
        latitude: input.latitude,
        longitude: input.longitude,
        radius_m: input.radius
    });
}

async function refused(response: Response): Promise<CheckpointError> {
    switch (response.status) {
        case 409:
            return new CheckpointError('A checkpoint with that name already exists.', true);
        case 403:
            return new CheckpointError("You can't change this checkpoint.");
        case 404:
            return new CheckpointError('This checkpoint no longer exists.');
        case 400: {
            return new CheckpointError((await serverErrorText(response)) ?? 'Invalid checkpoint.');
        }
        default:
            return new CheckpointError(`Something went wrong (${response.status}). Try again.`);
    }
}

/** Sends a change; an unreachable tracker and a refusal both come back as a `CheckpointError`. */
async function change(path: string, method: string, input?: CheckpointInput): Promise<void> {
    let response: Response;
    try {
        response = await trackerFetch(path, {
            method,
            ...(input ? { headers: { 'content-type': 'application/json' }, body: body(input) } : {})
        });
    } catch (error) {
        if (error instanceof ApiError && error.status === 0) {
            throw new CheckpointError('Unable to reach the server. Check your connection and try again.');
        }
        throw error;
    }
    if (!response.ok) throw await refused(response);
}

/** Sends the home pick: `null` clears it. A refusal or an unreachable tracker comes back as a `CheckpointError`. */
async function changeHome(checkpointId: string | null): Promise<void> {
    let response: Response;
    try {
        response = await trackerFetch('/api/v1/profile/home', {
            method: 'PUT',
            headers: { 'content-type': 'application/json' },
            body: JSON.stringify({ checkpoint_id: checkpointId })
        });
    } catch (error) {
        if (error instanceof ApiError && error.status === 0) {
            throw new CheckpointError('Unable to reach the server. Check your connection and try again.');
        }
        throw error;
    }
    if (response.ok) return;
    if (response.status === 404) throw new CheckpointError('This checkpoint no longer exists.');
    if (response.status === 400) {
        throw new CheckpointError((await serverErrorText(response)) ?? 'Invalid home.');
    }
    throw new CheckpointError(`Something went wrong (${response.status}). Try again.`);
}

/** The saved places everyone shares. Anyone can see them; only a creator or an admin changes one. */
export const useCheckpointsStore = defineStore('checkpoints', () => {
    const checkpoints = ref<Checkpoint[]>([]);
    const error = ref(false);
    const loaded = ref(false);
    // The checkpoint the signed-in user picked as their home; the ride planner starts people there.
    const homeId = ref<string | null>(null);
    let homeRequest = 0;
    // Answers to superseded loads (e.g. a create's reload racing the first one) must not land.
    let request = 0;

    async function load() {
        const mine = ++request;
        try {
            const next = parseCheckpoints(await trackerJson('/api/v1/checkpoints'));
            if (mine !== request) return;
            checkpoints.value = next;
            error.value = false;
        } catch {
            if (mine !== request) return;
            error.value = true;
        } finally {
            if (mine === request) loaded.value = true;
        }
    }

    /** Reads the home pick from the profile. A failed read keeps what was known. */
    async function loadHome() {
        const mine = ++homeRequest;
        try {
            const profile = await trackerJson<{ home_checkpoint_id?: unknown }>('/api/v1/profile');
            if (mine !== homeRequest) return;
            homeId.value = typeof profile.home_checkpoint_id === 'string' ? profile.home_checkpoint_id : null;
        } catch {
            // The picker still works; the next load corrects it.
        }
    }

    /** Forgets the home pick (the viewer signed out); it belongs to one account. */
    function forgetHome() {
        homeRequest++;
        homeId.value = null;
    }

    /**
     * Picks `id` as home (null clears it). Shown at once and put back when the server refuses; a
     * newer pick or load is never overwritten by this one's answer.
     */
    async function setHome(id: string | null) {
        const previous = homeId.value;
        const mine = ++homeRequest;
        homeId.value = id;
        try {
            await changeHome(id);
        } catch (error) {
            if (mine === homeRequest) homeId.value = previous;
            throw error;
        }
    }

    async function create(input: CheckpointInput) {
        await change('/api/v1/checkpoints', 'POST', input);
        await load();
    }

    async function update(id: string, input: CheckpointInput) {
        await change(`/api/v1/checkpoints/${encodeURIComponent(id)}`, 'PATCH', input);
        await load();
    }

    async function remove(id: string) {
        await change(`/api/v1/checkpoints/${encodeURIComponent(id)}`, 'DELETE');
        checkpoints.value = checkpoints.value.filter((checkpoint) => checkpoint.id !== id);
        // The server clears a home that was this place.
        if (homeId.value === id) homeId.value = null;
    }

    function resolve(latitude: number, longitude: number): Checkpoint | null {
        return resolveCheckpoint(latitude, longitude, checkpoints.value);
    }

    return { checkpoints, error, loaded, homeId, load, loadHome, setHome, forgetHome, create, update, remove, resolve };
});
