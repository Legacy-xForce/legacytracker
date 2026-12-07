import { vi } from 'vitest';
import { STORAGE_KEY, useSessionStore } from '../stores/session';

const ISSUER = 'https://auth.legacy-group.tech';

export function b64url(value: unknown): string {
    return btoa(JSON.stringify(value)).replace(/\+/g, '-').replace(/\//g, '_').replace(/=+$/, '');
}

export function fakeJwt(claims: Record<string, unknown>): string {
    return `${b64url({ alg: 'ES256' })}.${b64url(claims)}.sig`;
}

export function tokenResponse(access: string, refresh = 'refresh-1') {
    return {
        access_token: access,
        refresh_token: refresh,
        token_type: 'Bearer',
        expires_in: 900,
        refresh_expires_in: 86400
    };
}

export function jsonResponse(body: unknown, status = 200): Response {
    return new Response(JSON.stringify(body), { status, headers: { 'content-type': 'application/json' } });
}

/**
 * Starts a session in tests: stores an OP grant and restores it. The fetch mock answers the
 * discovery request and the token refresh, so the caller's own mocks start from the first API call.
 */
export async function startSession(
    access = fakeJwt({ sub: 'u', username: 'ada', scopes: { tracker: true } })
): Promise<void> {
    vi.mocked(globalThis.fetch).mockImplementation(async (input: RequestInfo | URL) => {
        const url = new URL(input instanceof Request ? input.url : String(input));
        if (url.pathname === '/.well-known/openid-configuration') {
            return jsonResponse({
                issuer: ISSUER,
                authorization_endpoint: `${ISSUER}/authorize`,
                token_endpoint: `${ISSUER}/token`,
                end_session_endpoint: `${ISSUER}/logout`
            });
        }
        return jsonResponse(tokenResponse(access, 'stored-refresh-2'));
    });
    localStorage.setItem(
        STORAGE_KEY,
        JSON.stringify({ refreshToken: 'stored-refresh', idToken: 'id-token', calendar: true })
    );
    await useSessionStore().restore();
}
