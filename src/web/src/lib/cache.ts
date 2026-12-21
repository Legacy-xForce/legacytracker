// A saved map is dropped whole once it is older than its TTL, so a cache left in
// localStorage does not keep answering with data from months ago.
export interface SavedCache<T> {
    at: number;
    entries: Record<string, T>;
}

/** The saved entries, or none when the file is missing, malformed or expired. */
export function readSavedCache<T>(raw: string | null, ttlMs: number, now = Date.now()): Record<string, T> {
    if (!raw) return {};
    try {
        const parsed = JSON.parse(raw) as Partial<SavedCache<T>> | null;
        if (!parsed || typeof parsed.at !== 'number' || !parsed.entries) return {};
        if (now - parsed.at > ttlMs) return {};
        return parsed.entries;
    } catch {
        return {};
    }
}

/** Serializes entries with the time they were saved, for [readSavedCache]. */
export function writeSavedCache<T>(entries: Record<string, T>, now = Date.now()): string {
    return JSON.stringify({ at: now, entries } satisfies SavedCache<T>);
}
