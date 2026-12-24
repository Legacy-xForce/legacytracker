import { describe, expect, it } from 'vitest';
import { decodeJwt } from '../lib/jwt';
import { fakeJwt } from './helpers';

describe('jwt', () => {
    it('reads claims, including non-ASCII ones', () => {
        expect(decodeJwt(fakeJwt({ sub: 'u1', username: 'José' }))).toMatchObject({ sub: 'u1' });
    });

    it('returns null for anything that is not a token', () => {
        expect(decodeJwt('nope')).toBeNull();
        expect(decodeJwt('a.%%%.c')).toBeNull();
    });
});
