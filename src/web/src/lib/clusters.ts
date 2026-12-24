import { metersBetween } from './geo';
/** A person's marker box (beam, badges and all), centred on their position. */
export const PEER_MARKER_SIZE: [number, number] = [152, 168];

/** The group bubble's geometry, the same as the phone app's. */
export const CLUSTER = {
    /** At most this many faces are drawn; the rest fold into a "+N" face. */
    maxFaces: 3,
    faceSize: 46,
    /** Faces overlap by 11 px. */
    faceStep: 35,
    padding: 4,
    bubbleHeight: 54,
    tailHeight: 8,
    tailHalfWidth: 8,
    dotSize: 12,
    height: 54 + 8 + 12 - 2
} as const;

/** Street-level zoom lets each person keep their own pin. */
export const CLUSTER_SPLIT_ZOOM = 17.75;

export interface ClusterMember {
    id: string;
    name: string;
    stale: boolean;
    /** Rounded km/h, when moving and online. */
    speed: number | null;
}

export function clusterSpeed(members: ClusterMember[]): string | null {
    const speeds = members.flatMap(({ speed }) => (speed === null ? [] : [speed]));
    if (!speeds.length) return null;
    const min = Math.min(...speeds);
    const max = Math.max(...speeds);
    return `${min === max ? min : `${min}–${max}`} km/h`;
}

export function clusterWidth(memberCount: number): number {
    const slots = memberCount > CLUSTER.maxFaces ? CLUSTER.maxFaces + 1 : memberCount;
    return CLUSTER.padding * 2 + CLUSTER.faceSize + (slots - 1) * CLUSTER.faceStep;
}

/** Where the bubble's tail dot (the shared location) sits inside its box. */
export function clusterAnchor(memberCount: number): [number, number] {
    return [clusterWidth(memberCount) / 2, CLUSTER.height - CLUSTER.dotSize / 2];
}

/**
 * On-screen distance under which people fold into one bubble. Sized to a marker's whole
 * footprint (avatar, badges, pulse), not just the avatar, so two markers never half-overlap.
 */
const CLUSTER_RADIUS_PX = 96;

/**
 * Real-world distance under which people may fold into one bubble. Zooming out shrinks the
 * on-screen gap between people, so the pixel radius alone would merge people kilometres apart;
 * this keeps a group meaning "actually together".
 */
const CLUSTER_MAX_METERS = 100;

interface GroupPoint {
    x: number;
    y: number;
    /** Real position; when both points have one, they must also be within `maxMeters`. */
    lat?: number;
    lng?: number;
}

function withinMeters(a: GroupPoint, b: GroupPoint, maxMeters: number): boolean {
    if (a.lat === undefined || a.lng === undefined || b.lat === undefined || b.lng === undefined) return true;
    return metersBetween({ lat: a.lat, lng: a.lng }, { lat: b.lat, lng: b.lng }) <= maxMeters;
}

/**
 * Groups points that fall within `radius` screen pixels *and* `maxMeters` real metres of a
 * group's running centroid. Greedy and order-dependent, like the app's; with a handful of people
 * on screen it looks the same as an optimal grouping. Returns groups of indexes into `points`.
 */
export function groupByDistance(
    points: GroupPoint[],
    radius = CLUSTER_RADIUS_PX,
    maxMeters = CLUSTER_MAX_METERS
): number[][] {
    const groups: number[][] = [];
    const centroids: GroupPoint[] = [];
    points.forEach((point, index) => {
        const found = centroids.findIndex(
            (c) => Math.hypot(point.x - c.x, point.y - c.y) <= radius && withinMeters(point, c, maxMeters)
        );
        if (found === -1) {
            groups.push([index]);
            centroids.push({ ...point });
            return;
        }
        const members = groups[found];
        members.push(index);
        const mean = (key: 'x' | 'y' | 'lat' | 'lng') => {
            const values = members.map((i) => points[i][key]);
            return values.some((v) => v === undefined)
                ? undefined
                : (values as number[]).reduce((sum, v) => sum + v, 0) / members.length;
        };
        centroids[found] = { x: mean('x')!, y: mean('y')!, lat: mean('lat'), lng: mean('lng') };
    });
    return groups;
}
