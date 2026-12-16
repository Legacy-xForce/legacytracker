import { num, time } from './coerce';
import { parseTrackingIssues, type TrackingIssue } from './tracking-issues';

/** One person on the map, as the tracker stream describes them. */
export interface Peer {
    id: string;
    name: string;
    /** False when they switched off sharing with us: no position, battery, app version or presence. */
    sharing: boolean;
    latitude: number | null;
    longitude: number | null;
    /** m/s */
    speed: number;
    heading: number | null;
    /** Epoch ms of the newest fix. */
    recordedAt: number | null;
    /** Epoch ms they arrived where they are now; null while travelling. */
    hereSince: number | null;
    lastSeenAt: number | null;
    batteryLevel: number | null;
    isCharging: boolean | null;
    /** Installed app version their phone last reported; null until it says. */
    appVersion: string | null;
    /** The checkpoint they picked as home, for the ride planner. Kept even when they hide their location. */
    homeCheckpointId: string | null;
    /** Phone settings that block their location updates, as they last reported them. */
    trackingIssues: TrackingIssue[];
}

// Same thresholds as the phone app: >= 1 m/s counts as moving, and silence
// beyond 90 minutes means the phone is off, offline or not sharing.
export const MOVING_SPEED = 1;
const STALE_AFTER_MS = 90 * 60_000;

export function isMoving(peer: Peer): boolean {
    return peer.sharing && peer.latitude !== null && peer.speed >= MOVING_SPEED;
}

export function hasPosition(peer: Peer): boolean {
    return peer.sharing && peer.latitude !== null && peer.longitude !== null;
}

export function isStale(peer: Peer, now: number): boolean {
    return peer.lastSeenAt === null || now - peer.lastSeenAt > STALE_AFTER_MS;
}

function applyUpdate(peers: Map<string, Peer>, payload: Record<string, unknown>): boolean {
    const id = payload.user_id;
    if (typeof id !== 'string' || id === '') return false;

    const existing = peers.get(id);
    const incomingName = typeof payload.username === 'string' ? payload.username : null;
    const peer: Peer = existing
        ? { ...existing }
        : {
              id,
              name: incomingName ?? id,
              sharing: true,
              latitude: null,
              longitude: null,
              speed: 0,
              heading: null,
              recordedAt: null,
              hereSince: null,
              lastSeenAt: null,
              batteryLevel: null,
              isCharging: null,
              appVersion: null,
              homeCheckpointId: null,
              trackingIssues: []
          };
    if (incomingName !== null && incomingName !== id) peer.name = incomingName;

    // Roster-only entries carry no coordinates; updates without them only refresh presence.
    const latitude = num(payload.latitude);
    const longitude = num(payload.longitude);
    if (latitude !== null && longitude !== null) {
        peer.latitude = latitude;
        peer.longitude = longitude;
        peer.speed = num(payload.speed) ?? 0;
        peer.heading = num(payload.heading);
        peer.recordedAt = time(payload.recorded_at) ?? Date.now();
    }
    // Sent with every update, coordinates or not; null while travelling.
    if ('here_since' in payload) peer.hereSince = time(payload.here_since);
    const lastSeenAt = time(payload.last_seen_at);
    if (lastSeenAt !== null) peer.lastSeenAt = lastSeenAt;
    const battery = num(payload.battery_level);
    if (battery !== null) peer.batteryLevel = Math.round(battery);
    if (typeof payload.is_charging === 'boolean') peer.isCharging = payload.is_charging;
    if (typeof payload.app_version === 'string' && payload.app_version !== '') {
        peer.appVersion = payload.app_version;
    }
    // Homes are public like checkpoints, so this is sent (and kept) whether or not they share.
    if ('home_checkpoint_id' in payload) {
        peer.homeCheckpointId =
            typeof payload.home_checkpoint_id === 'string' && payload.home_checkpoint_id !== ''
                ? payload.home_checkpoint_id
                : null;
    }
    // An empty list is a report that nothing is wrong; a missing field leaves it as it was.
    if (Array.isArray(payload.tracking_issues)) peer.trackingIssues = parseTrackingIssues(payload.tracking_issues);

    if ('sharing' in payload) {
        peer.sharing = payload.sharing !== false;
        if (!peer.sharing) {
            peer.latitude = null;
            peer.longitude = null;
            peer.speed = 0;
            peer.heading = null;
            peer.recordedAt = null;
            peer.hereSince = null;
            peer.lastSeenAt = null;
            peer.batteryLevel = null;
            peer.isCharging = null;
            peer.appVersion = null;
            peer.trackingIssues = [];
        }
    }

    // A repeat of what we already hold (a roster refresh, a presence ping) changes nothing.
    if (existing && samePeer(existing, peer)) return false;
    peers.set(id, peer);
    return true;
}

function samePeer(a: Peer, b: Peer): boolean {
    for (const key of Object.keys(a) as (keyof Peer)[]) {
        if (key === 'trackingIssues') continue;
        if (a[key] !== b[key]) return false;
    }
    return JSON.stringify(a.trackingIssues) === JSON.stringify(b.trackingIssues);
}

/**
 * Folds one stream message into `peers`: a `{type: 'snapshot', users}` roster, a single update, or
 * a list of updates. Returns whether anything changed. Mutates `peers`.
 */
export function applyMessage(peers: Map<string, Peer>, message: unknown): boolean {
    if (Array.isArray(message)) {
        return message.map((item) => applyMessage(peers, item)).some(Boolean);
    }
    if (message === null || typeof message !== 'object') return false;

    const payload = message as Record<string, unknown>;
    if (payload.type === 'snapshot' && Array.isArray(payload.users)) {
        // A snapshot is the whole roster: anyone missing from it has gone.
        const before = peers.size;
        peers.clear();
        for (const user of payload.users) {
            if (user !== null && typeof user === 'object') applyUpdate(peers, user as Record<string, unknown>);
        }
        return before > 0 || peers.size > 0;
    }
    return applyUpdate(peers, payload);
}
