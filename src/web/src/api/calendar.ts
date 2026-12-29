import type { CalendarRideDraft, CalendarRideLink } from '../lib/calendar-ride';
import { trackerFetch } from './tracker';
import { config } from '../config';
import { parseEvent, type CalendarEvent } from '../lib/events';
import { useSessionStore } from '../stores/session';

/** `noAccess` means the calendar refused our token: the account has no calendar. */
export class CalendarError extends Error {
    constructor(
        message: string,
        readonly noAccess = false
    ) {
        super(message);
    }
}

/** Events overlapping `from`..`to`, read from Legacy Calendar with a calendar token from the same sign-in. */
export async function fetchEvents(from: Date, to: Date): Promise<CalendarEvent[]> {
    let token: string | null;
    try {
        token = await useSessionStore().getCalendarToken();
    } catch {
        throw new CalendarError('Unable to reach the sign-in server.');
    }
    if (!token) throw new CalendarError('No calendar access.', true);

    const query = new URLSearchParams({ start: from.toISOString(), end: to.toISOString() });
    let response: Response;
    try {
        response = await fetch(`${config.calendarUrl}/events?${query}`, {
            headers: { authorization: `Bearer ${token}` }
        });
    } catch {
        throw new CalendarError('Unable to reach the calendar.');
    }
    if (response.status === 401 || response.status === 403) throw new CalendarError('No calendar access.', true);
    if (!response.ok) throw new CalendarError(`Calendar error (${response.status}).`);
    const body: unknown = await response.json().catch(() => null);
    if (!Array.isArray(body)) throw new CalendarError('Unexpected calendar response.');
    return body.map(parseEvent).filter((event): event is CalendarEvent => event !== null);
}

export async function fetchRideDraft(link: CalendarRideLink): Promise<CalendarRideDraft> {
    const token = await useSessionStore().getCalendarToken();
    if (!token) throw new CalendarError('This account does not have Calendar access.', true);
    const query = new URLSearchParams({ leg: link.leg });
    const response = await fetch(`${config.calendarUrl}/events/${link.event}/ride-draft?${query}`, {
        headers: { authorization: `Bearer ${token}` },
        signal: AbortSignal.timeout(15000)
    });
    if (response.status === 401 || response.status === 403) {
        throw new CalendarError('This account cannot plan rides for this event.', true);
    }
    if (!response.ok) throw new CalendarError('Could not load the event ride from Calendar.');
    return (await response.json()) as CalendarRideDraft;
}

export async function fetchRideProfiles(ids: string[]): Promise<Map<string, string | null>> {
    const profiles = new Map<string, string | null>();
    for (let start = 0; start < ids.length; start += 25) {
        const query = new URLSearchParams({ ids: ids.slice(start, start + 25).join(',') });
        const response = await trackerFetch(`/api/v1/rides/profiles?${query}`);
        if (!response.ok) throw new CalendarError('Could not check the Tracker profiles for this event.');
        for (const profile of (await response.json()) as { id: string; home_checkpoint_id: string | null }[]) {
            profiles.set(profile.id, profile.home_checkpoint_id);
        }
    }
    return profiles;
}
