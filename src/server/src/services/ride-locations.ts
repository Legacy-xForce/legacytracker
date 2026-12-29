/**
 * Turns "where is everyone" into coordinates for the ride planner: a live fix,
 * a saved home, a checkpoint, the trip's place, or a pin the caller dropped.
 *
 * The rules, in one place:
 * - Live position only for people who share it with the caller. Hiding applies
 *   to live GPS alone: a home is a pick from the public checkpoints.
 * - A fix is "stale" past 15 minutes. Age counts the newest of the fix and the
 *   last time the phone reported in, because a stationary phone sends
 *   heartbeats instead of new positions: an old fix does not mean it moved.
 * - A stale fix is used, with a warning. Past six hours, or with no fix at all,
 *   the person's home is used instead when they have one.
 */

/** A live fix older than this is flagged. */
export const LIVE_FIX_MAX_AGE_MS = 15 * 60_000;
/** Past this a live fix is replaced by the person's home when they have one. */
export const LIVE_FIX_HARD_MAX_AGE_MS = 6 * 60 * 60_000;

export interface Fix {
  latitude: number;
  longitude: number;
  /** When the phone took the fix (ISO 8601). */
  recordedAt: string;
  /** The last time the phone reported in at all, heartbeats included. */
  lastSeenAt: string | null;
}

export interface UserRow {
  id: string;
  name: string;
  fix: Fix | null;
}

export interface HomeSpot {
  checkpointId: string;
  name: string;
  latitude: number;
  longitude: number;
}

export interface CheckpointSpot {
  id: string;
  name: string;
  latitude: number;
  longitude: number;
}

export type LocationSpec =
  | { source: "live" }
  | { source: "home" }
  | { source: "place" }
  | { source: "checkpoint"; checkpointId: string }
  | {
      source: "custom";
      latitude: number;
      longitude: number;
      label: string | null;
    };

export type LocationSource =
  "live" | "home" | "custom" | "checkpoint" | "place";

export interface ResolvedPoint {
  latitude: number;
  longitude: number;
  label: string;
  source: LocationSource;
  /** Live fixes only: seconds since the newest sign of life. */
  fixAgeS: number | null;
}

export interface PlannerWarning {
  code: string;
  user_id?: string;
  message: string;
}

export interface LocationProblem {
  user_id: string;
  field: "origin" | "destination";
  reason:
    "not_sharing" | "no_home_set" | "no_live_location" | "unknown_checkpoint";
}

export interface ResolveContext {
  callerId: string;
  now: Date;
  place: { latitude: number; longitude: number; label: string };
  fixes: ReadonlyMap<string, Fix>;
  homes: ReadonlyMap<string, HomeSpot>;
  checkpoints: ReadonlyMap<string, CheckpointSpot>;
  names: ReadonlyMap<string, string>;
  /** Whether `ownerId` hides their live location from `viewerId`. */
  isHidden: (ownerId: string, viewerId: string) => boolean;
  liveMaxAgeMs?: number;
  liveHardMaxAgeMs?: number;
}

export type Resolution =
  | { ok: true; point: ResolvedPoint; warnings: PlannerWarning[] }
  | { ok: false; problem: LocationProblem };

/** Seconds since the phone last showed any sign of life. */
export function fixAgeSeconds(fix: Fix, now: Date): number {
  const recorded = Date.parse(fix.recordedAt);
  const seen = fix.lastSeenAt ? Date.parse(fix.lastSeenAt) : Number.NaN;
  const newest = Math.max(
    Number.isNaN(recorded) ? -Infinity : recorded,
    Number.isNaN(seen) ? -Infinity : seen,
  );
  return Math.max(0, Math.round((now.getTime() - newest) / 1000));
}

/** Whether the in-memory point should win over the stored row (a tie goes to memory). */
export function memoryIsNewer(
  memoryRecordedAt: string | undefined,
  storedRecordedAt: string | null,
): boolean {
  return (
    memoryRecordedAt !== undefined &&
    (storedRecordedAt === null || memoryRecordedAt >= storedRecordedAt)
  );
}

export function resolveLocation(
  context: ResolveContext,
  userId: string,
  spec: LocationSpec,
  field: "origin" | "destination",
): Resolution {
  const problem = (reason: LocationProblem["reason"]): Resolution => ({
    ok: false,
    problem: { user_id: userId, field, reason },
  });
  const name = context.names.get(userId) ?? userId;

  switch (spec.source) {
    case "place":
      return {
        ok: true,
        point: { ...context.place, source: "place", fixAgeS: null },
        warnings: [],
      };

    case "custom":
      return {
        ok: true,
        point: {
          latitude: spec.latitude,
          longitude: spec.longitude,
          label: spec.label ?? "Custom pin",
          source: "custom",
          fixAgeS: null,
        },
        warnings: [],
      };

    case "checkpoint": {
      const checkpoint = context.checkpoints.get(spec.checkpointId);
      if (!checkpoint) return problem("unknown_checkpoint");
      return {
        ok: true,
        point: {
          latitude: checkpoint.latitude,
          longitude: checkpoint.longitude,
          label: checkpoint.name,
          source: "checkpoint",
          fixAgeS: null,
        },
        warnings: [],
      };
    }

    case "home": {
      const home = context.homes.get(userId);
      if (!home) return problem("no_home_set");
      return { ok: true, point: homePoint(home), warnings: [] };
    }

    case "live": {
      if (
        userId !== context.callerId &&
        context.isHidden(userId, context.callerId)
      ) {
        return problem("not_sharing");
      }
      const home = context.homes.get(userId);
      const fix = context.fixes.get(userId);
      if (!fix) {
        if (!home) return problem("no_live_location");
        return {
          ok: true,
          point: homePoint(home),
          warnings: [
            {
              code: "stale_gps_location",
              user_id: userId,
              message: `${name} has no GPS location yet; using their home.`,
            },
          ],
        };
      }
      const ageS = fixAgeSeconds(fix, context.now);
      const maxS = (context.liveMaxAgeMs ?? LIVE_FIX_MAX_AGE_MS) / 1000;
      const hardS =
        (context.liveHardMaxAgeMs ?? LIVE_FIX_HARD_MAX_AGE_MS) / 1000;
      if (ageS > hardS && home) {
        return {
          ok: true,
          point: homePoint(home),
          warnings: [
            {
              code: "stale_gps_location",
              user_id: userId,
              message: `${name}'s GPS location is ${describeAge(ageS)} old; using their home.`,
            },
          ],
        };
      }
      return {
        ok: true,
        point: {
          latitude: fix.latitude,
          longitude: fix.longitude,
          label: name,
          source: "live",
          fixAgeS: ageS,
        },
        warnings:
          ageS > maxS
            ? [
                {
                  code: "stale_gps_location",
                  user_id: userId,
                  message: `${name}'s GPS location is ${describeAge(ageS)} old.`,
                },
              ]
            : [],
      };
    }
  }
}

function homePoint(home: HomeSpot): ResolvedPoint {
  return {
    latitude: home.latitude,
    longitude: home.longitude,
    label: home.name,
    source: "home",
    fixAgeS: null,
  };
}

function describeAge(seconds: number): string {
  const minutes = Math.round(seconds / 60);
  if (minutes < 120) return `${minutes} min`;
  return `${Math.round(minutes / 60)} h`;
}
