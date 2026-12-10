import { msToKmh } from './format';
import { metersBetween } from './geo';
/** One recorded fix of a travel session. */
export interface ReplayPoint {
    latitude: number;
    longitude: number;
    /** m/s */
    speed: number;
    heading: number | null;
    /** Epoch ms. */
    recordedAt: number;
}

// Same pacing as the phone app. On-screen speed is constant whatever the recorded speed was: points
// are stored adaptively (dense through turns, sparse on straights), so each glide lasts in
// proportion to the distance it covers. A fixed time per segment would race down straights and
// crawl through corners.
export const TARGET_PLAYBACK_MS = 40_000;
/** Every speed option plays this many times faster than the base pace: "1x" covers a trip in ~20 s. */
export const BASE_SPEED = 2;
const MIN_PACE_MPS = 5;
const MIN_SEGMENT_MS = 16;
export const MAX_SEGMENT_MS = 3_000;
export const PLAYBACK_SPEEDS = [1, 2, 4] as const;

/** Speed (km/h) at which the replay line is fully green. Slower speeds fade through amber. */
export const SPEED_COLOR_MAX_KMH = 70;

/** Red at a standstill, orange and yellow through the middle, green at full speed. */
const SPEED_COLOR_STOPS: readonly (readonly [number, readonly [number, number, number]])[] = [
    [0, [244, 67, 54]],
    [0.35, [255, 152, 0]],
    [0.65, [255, 235, 59]],
    [1, [76, 175, 80]]
];

/** Colour for a recorded speed (m/s): red when slow, green when fast, blended between stops. */
export function speedColor(speedMps: number): string {
    const kmh = Number.isFinite(speedMps) ? msToKmh(Math.max(0, speedMps)) : 0;
    const ratio = Math.min(1, kmh / SPEED_COLOR_MAX_KMH);
    let index = 0;
    while (index < SPEED_COLOR_STOPS.length - 2 && ratio > SPEED_COLOR_STOPS[index + 1][0]) index++;
    const [start, from] = SPEED_COLOR_STOPS[index];
    const [end, to] = SPEED_COLOR_STOPS[index + 1];
    const t = end === start ? 0 : (ratio - start) / (end - start);
    const channels = from.map((value, channel) => Math.round(value + (to[channel] - value) * t));
    return `#${channels.map((value) => value.toString(16).padStart(2, '0')).join('')}`;
}

/** Great-circle distance in metres. */
export function haversine(aLat: number, aLon: number, bLat: number, bLon: number): number {
    return metersBetween({ lat: aLat, lng: aLon }, { lat: bLat, lng: bLon });
}

/**
 * How far a fix may be from both neighbours and still count as jitter. Sparse,
 * deliberate corners (a motorway exit recorded hundreds of metres apart) keep
 * their shape; dense noise on a straight is averaged away.
 */
const SMOOTH_RADIUS_METERS = 30;
const SMOOTH_PASSES = 2;

/**
 * GPS noise draws as a saw-tooth when the route is joined point to point.
 * Each interior fix is replaced by a 1-2-1 average of itself and its
 * neighbours, which rounds the jitter while keeping the endpoints, the point
 * count and each fix's speed/heading (so playback indices still line up).
 */
export function smoothTrack(points: ReplayPoint[]): ReplayPoint[] {
    if (points.length < 3) return points;
    let current = points;
    for (let pass = 0; pass < SMOOTH_PASSES; pass++) {
        const next: ReplayPoint[] = [current[0]];
        for (let i = 1; i < current.length - 1; i++) {
            const before = current[i - 1];
            const here = current[i];
            const after = current[i + 1];
            const dense =
                haversine(before.latitude, before.longitude, here.latitude, here.longitude) <= SMOOTH_RADIUS_METERS &&
                haversine(here.latitude, here.longitude, after.latitude, after.longitude) <= SMOOTH_RADIUS_METERS;
            if (!dense) {
                next.push(here);
                continue;
            }
            next.push({
                ...here,
                latitude: before.latitude * 0.25 + here.latitude * 0.5 + after.latitude * 0.25,
                longitude: before.longitude * 0.25 + here.longitude * 0.5 + after.longitude * 0.25
            });
        }
        next.push(current[current.length - 1]);
        current = next;
    }
    return current;
}

/** One stop of a Mapbox `line-gradient`: progress along the line (0..1) and its colour. */
export type SpeedStop = readonly [progress: number, color: string];

/** At most this many gradient stops; a style expression is far cheaper than a feature per fix. */
const MAX_GRADIENT_STOPS = 256;

/** 1-2-1 smoothing of the speed signal, so the colour ramp has no one-fix spikes. */
function smoothedSpeeds(points: ReplayPoint[]): number[] {
    let speeds = points.map((point) => point.speed);
    if (speeds.length < 3) return speeds;
    for (let pass = 0; pass < SMOOTH_PASSES; pass++) {
        const next = speeds.slice();
        for (let i = 1; i < speeds.length - 1; i++) next[i] = (speeds[i - 1] + 2 * speeds[i] + speeds[i + 1]) / 4;
        speeds = next;
    }
    return speeds;
}

/**
 * The route's speed colour as a continuous gradient over line progress, ready
 * for a Mapbox `line-gradient` expression. The stops are distance-based, so a
 * long straight keeps its colour instead of being stretched by fix density.
 */
export function speedGradient(points: ReplayPoint[]): SpeedStop[] {
    if (points.length < 2) return [];
    const meters = [0];
    for (let i = 1; i < points.length; i++) {
        const a = points[i - 1];
        const b = points[i];
        meters.push(meters[i - 1] + haversine(a.latitude, a.longitude, b.latitude, b.longitude));
    }
    const total = meters[meters.length - 1];
    const speeds = smoothedSpeeds(points);
    const stops: SpeedStop[] = [];
    const push = (progress: number, color: string) => {
        const last = stops[stops.length - 1];
        if (last && progress <= last[0]) stops[stops.length - 1] = [last[0], color];
        else stops.push([progress, color]);
    };
    if (total <= 0) return [[0, speedColor(speeds[0])]];
    const stride = Math.max(1, Math.ceil((points.length - 1) / (MAX_GRADIENT_STOPS - 1)));
    for (let i = 0; i < points.length; i += stride) push(meters[i] / total, speedColor(speeds[i]));
    push(1, speedColor(speeds[speeds.length - 1]));
    return stops;
}

interface ReplayPosition {
    /** Index of the fix the marker has most recently passed. */
    index: number;
    latitude: number;
    longitude: number;
}

/** A session's route, timed so a whole trip plays in about the target time at 1x. */
export class ReplayTrack {
    /** Playback time (ms, at 1x pace) at which each fix is reached; the first is 0. */
    readonly starts: number[] = [0];

    constructor(readonly points: ReplayPoint[]) {
        const meters: number[] = [];
        for (let i = 1; i < points.length; i++) {
            const a = points[i - 1];
            const b = points[i];
            meters.push(haversine(a.latitude, a.longitude, b.latitude, b.longitude));
        }
        const total = meters.reduce((sum, m) => sum + m, 0);
        const pace = Math.max(total / (TARGET_PLAYBACK_MS / 1000), MIN_PACE_MPS);
        for (const m of meters) {
            const ms = Math.min(MAX_SEGMENT_MS, Math.max(MIN_SEGMENT_MS, (m / pace) * 1000));
            this.starts.push(this.starts[this.starts.length - 1] + ms);
        }
    }

    /** Total playback time at 1x pace. */
    get duration(): number {
        return this.starts[this.starts.length - 1];
    }

    /** Where the marker is `elapsed` ms into the (1x pace) playback, interpolating linearly between fixes. */
    positionAt(elapsed: number): ReplayPosition {
        const points = this.points;
        if (elapsed <= 0 || points.length === 1) {
            return { index: 0, latitude: points[0].latitude, longitude: points[0].longitude };
        }
        const last = points.length - 1;
        if (elapsed >= this.duration) {
            return { index: last, latitude: points[last].latitude, longitude: points[last].longitude };
        }
        // Binary search for the segment containing `elapsed`.
        let low = 0;
        let high = last - 1;
        while (low < high) {
            const mid = (low + high + 1) >> 1;
            if (this.starts[mid] <= elapsed) low = mid;
            else high = mid - 1;
        }
        const a = points[low];
        const b = points[low + 1];
        const span = this.starts[low + 1] - this.starts[low];
        const t = span > 0 ? (elapsed - this.starts[low]) / span : 1;
        return {
            index: low,
            latitude: a.latitude + (b.latitude - a.latitude) * t,
            longitude: a.longitude + (b.longitude - a.longitude) * t
        };
    }
}
