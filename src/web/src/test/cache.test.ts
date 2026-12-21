import { describe, expect, it } from 'vitest';
import { readSavedCache, writeSavedCache } from '../lib/cache';

describe('saved cache', () => {
    it('round-trips entries while they are fresh', () => {
        const raw = writeSavedCache({ a: [1, 2] }, 1000);
        expect(readSavedCache<number[]>(raw, 500, 1200)).toEqual({ a: [1, 2] });
    });

    it('drops the whole cache once it is older than its TTL', () => {
        const raw = writeSavedCache({ a: [1, 2] }, 1000);
        expect(readSavedCache(raw, 500, 1600)).toEqual({});
    });

    it('ignores missing or malformed data', () => {
        expect(readSavedCache(null, 500)).toEqual({});
        expect(readSavedCache('not json', 500)).toEqual({});
        expect(readSavedCache('{"entries":{}}', 500)).toEqual({});
    });
});
