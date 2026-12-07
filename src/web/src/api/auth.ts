// The error family shared by every sign-in path.

/** A failed auth request, with a message fit to show the user. `status` is 0 when the server was unreachable. */
export class AuthError extends Error {
    constructor(
        message: string,
        readonly status: number
    ) {
        super(message);
    }
}

/** The auth server definitively refused the session, as opposed to a network failure, which is transient. */
export class AuthRejectedError extends AuthError {}
