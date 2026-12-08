/** Elapsed time in its two most significant units: "42s", "12m 5s", "3h 20m", "42d 1h". */
export function formatElapsed(ms: number): string {
    const total = Math.max(0, Math.floor(ms / 1000));
    const days = Math.floor(total / 86400);
    const hours = Math.floor((total % 86400) / 3600);
    const minutes = Math.floor((total % 3600) / 60);
    const seconds = total % 60;
    if (days > 0) return hours > 0 ? `${days}d ${hours}h` : `${days}d`;
    if (hours > 0) return minutes > 0 ? `${hours}h ${minutes}m` : `${hours}h`;
    if (minutes > 0) return seconds > 0 ? `${minutes}m ${seconds}s` : `${minutes}m`;
    return `${seconds}s`;
}

/** How long ago, stable for a while: "just now", "5 min ago", "3 hours ago", "2 days ago". */
export function formatUpdatedAgo(ms: number): string {
    const minutes = Math.floor(Math.max(0, ms) / 60_000);
    if (minutes < 1) return 'just now';
    if (minutes < 60) return `${minutes} min ago`;
    const hours = Math.floor(minutes / 60);
    if (hours < 24) return hours === 1 ? '1 hour ago' : `${hours} hours ago`;
    const days = Math.floor(hours / 24);
    return days === 1 ? '1 day ago' : `${days} days ago`;
}

/** Local wall-clock time, "08:05". */
export function formatClock(time: number | Date): string {
    const date = new Date(time);
    return `${String(date.getHours()).padStart(2, '0')}:${String(date.getMinutes()).padStart(2, '0')}`;
}

export function formatDistance(meters: number): string {
    if (meters < 1000) return `${Math.round(meters)} m`;
    const km = meters / 1000;
    return `${km.toFixed(km < 10 ? 1 : 0)} km`;
}

/** A calendar day's total in whole km, short enough to sit under the day number: "12km". */
export function formatDayKilometers(meters: number): string {
    // Only days with trips get a label, so rounding down to "0km" would contradict the highlight.
    return `${Math.max(1, Math.round(meters / 1000))}km`;
}

export function escapeHtml(text: string): string {
    return text
        .replace(/&/g, '&amp;')
        .replace(/</g, '&lt;')
        .replace(/>/g, '&gt;')
        .replace(/"/g, '&quot;')
        .replace(/'/g, '&#39;');
}

export const MONTH_NAMES = [
    'January',
    'February',
    'March',
    'April',
    'May',
    'June',
    'July',
    'August',
    'September',
    'October',
    'November',
    'December'
];
const WEEKDAY_NAMES = ['Sunday', 'Monday', 'Tuesday', 'Wednesday', 'Thursday', 'Friday', 'Saturday'];

/** "Wednesday, 14 October", as the app titles a day. */
export function formatLongDay(date: Date): string {
    return `${WEEKDAY_NAMES[date.getDay()]}, ${date.getDate()} ${MONTH_NAMES[date.getMonth()]}`;
}

/** "October 2026". */
export function formatMonth(date: Date): string {
    return `${MONTH_NAMES[date.getMonth()]} ${date.getFullYear()}`;
}

/** A trip's length in whole minutes, truncated like the phone: "1h 5m", "2h", "12m" (never under "1m"). */
export function formatTripDuration(seconds: number): string {
    const minutes = Math.max(1, Math.floor(seconds / 60));
    const hours = Math.floor(minutes / 60);
    if (hours === 0) return `${minutes}m`;
    return minutes % 60 > 0 ? `${hours}h ${minutes % 60}m` : `${hours}h`;
}

/** "3 Oct", with the year appended when `withYear`. */
export function formatDayMonth(date: Date, withYear: boolean): string {
    const day = `${date.getDate()} ${MONTH_NAMES[date.getMonth()].slice(0, 3)}`;
    return withYear ? `${day} ${date.getFullYear()}` : day;
}

/** "3 Oct", or "3 Oct 2025" outside the current year. */
export function formatShortDate(time: number | Date, now: Date = new Date()): string {
    const date = new Date(time);
    return formatDayMonth(date, date.getFullYear() !== now.getFullYear());
}

/** Metres per second as whole km/h. */
export function formatSpeed(metersPerSecond: number): string {
    return `${Math.round(msToKmh(metersPerSecond))} km/h`;
}

/** Metres per second to kilometres per hour. */
export function msToKmh(metersPerSecond: number): number {
    return metersPerSecond * 3.6;
}

/** "1 trip", "3 trips". */
export function plural(count: number, singular: string, pluralForm = `${singular}s`): string {
    return `${count} ${count === 1 ? singular : pluralForm}`;
}
