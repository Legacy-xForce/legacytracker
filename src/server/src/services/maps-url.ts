import type { LatLng } from "./geo";

/**
 * Google documents up to nine waypoints in a Maps URL (three in a mobile
 * browser, though the Maps app itself takes the full nine).
 * https://developers.google.com/maps/documentation/urls/get-started
 */
export const MAPS_URL_MAX_WAYPOINTS = 9;

export interface MapsUrl {
  url: string;
  /** How many waypoints did not fit and were left out. */
  dropped: number;
}

const coordinate = (p: LatLng) =>
  `${p.latitude.toFixed(6)},${p.longitude.toFixed(6)}`;

/**
 * A Google Maps directions link: from `origin` through `waypoints` to
 * `destination`, by car. Past the waypoint limit the ones in the middle are
 * dropped evenly, so the route keeps its overall shape; the first and the last
 * stop before the destination always stay.
 */
export function googleMapsUrl(
  origin: LatLng,
  waypoints: LatLng[],
  destination: LatLng,
  maxWaypoints = MAPS_URL_MAX_WAYPOINTS,
  avoidHighways = false,
): MapsUrl {
  const kept = thin(waypoints, maxWaypoints);
  const params = new URLSearchParams({
    api: "1",
    origin: coordinate(origin),
    destination: coordinate(destination),
    travelmode: "driving",
  });
  if (avoidHighways) params.set("avoid", "highways");
  if (kept.length > 0) {
    params.set("waypoints", kept.map(coordinate).join("|"));
  }
  return {
    url: `https://www.google.com/maps/dir/?${params.toString()}`,
    dropped: waypoints.length - kept.length,
  };
}

/** `max` of `items`, evenly spread, keeping the first and the last. */
function thin<T>(items: T[], max: number): T[] {
  if (items.length <= max) return items;
  if (max <= 0) return [];
  if (max === 1) return [items[0]];
  const out: T[] = [];
  for (let i = 0; i < max; i++) {
    out.push(items[Math.round((i * (items.length - 1)) / (max - 1))]);
  }
  return out;
}
