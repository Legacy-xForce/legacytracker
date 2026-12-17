/**
 * Legacy Auth's public profile picture URL for an account. It is the only
 * place pictures live; the tracker just points at it. An account without a
 * picture answers 404 there.
 */
export function profilePictureUrl(authIssuer: string, userId: string): string {
  return `${authIssuer.replace(/\/+$/, "")}/auth/profile-picture/${encodeURIComponent(userId)}`;
}
