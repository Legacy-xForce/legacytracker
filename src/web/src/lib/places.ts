import { trimOldest } from './lru';
import { nominatim, type Throttle } from './throttle';

const SEARCH_URL = 'https://nominatim.openstreetmap.org/search';
const MAX_CACHED = 100;
const CACHE_TTL_MS = 10 * 60 * 1000;

export interface PlaceResult {
    label: string;
    latitude: number;
    longitude: number;
}

interface CachedResults {
    results: PlaceResult[];
    at: number;
}

// The same text searched again (a backspace, a reopened panel) costs nothing.
const cache = new Map<string, CachedResults>();

function cacheKey(query: string): string {
    return query.trim().toLowerCase().replace(/\s+/g, ' ');
}

/** Streets and places matching `query`, for aiming the saved-place editor. Throws when the lookup fails. */
export async function searchPlaces(
    query: string,
    options: { fetch?: typeof fetch; throttle?: Throttle } = {}
): Promise<PlaceResult[]> {
    const key = cacheKey(query);
    const cached = cache.get(key);
    if (cached) {
        if (Date.now() - cached.at > CACHE_TTL_MS) {
            cache.delete(key);
        } else {
            // Re-inserting keeps a hot query from being trimmed.
            cache.delete(key);
            cache.set(key, cached);
            return cached.results;
        }
    }
    await (options.throttle ?? nominatim).acquire();
    const params = new URLSearchParams({ format: 'jsonv2', q: query, limit: '5' });
    const response = await (options.fetch ?? fetch)(`${SEARCH_URL}?${params}`, {
        headers: { accept: 'application/json' }
    });
    if (!response.ok) throw new Error(`Place search error (${response.status}).`);
    const rows = (await response.json()) as { lat?: string; lon?: string; display_name?: string }[];
    const results: PlaceResult[] = [];
    for (const row of rows) {
        const latitude = Number(row.lat);
        const longitude = Number(row.lon);
        if (!Number.isFinite(latitude) || !Number.isFinite(longitude)) continue;
        results.push({ label: row.display_name ?? `${latitude}, ${longitude}`, latitude, longitude });
    }
    cache.set(key, { results, at: Date.now() });
    trimOldest(cache, MAX_CACHED);
    return results;
}
