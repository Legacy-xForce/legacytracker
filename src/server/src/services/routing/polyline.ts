import type { LatLng } from "./types";

/**
 * Encodes points as a Google/OSRM polyline. OSRM's `polyline6` uses 1e6
 * precision; Google's classic format uses 1e5.
 */
export function encodePolyline(points: LatLng[], precision = 6): string {
  const factor = 10 ** precision;
  let previousLat = 0;
  let previousLon = 0;
  let out = "";
  for (const point of points) {
    const lat = Math.round(point.latitude * factor);
    const lon = Math.round(point.longitude * factor);
    out += encodeValue(lat - previousLat) + encodeValue(lon - previousLon);
    previousLat = lat;
    previousLon = lon;
  }
  return out;
}

export function decodePolyline(encoded: string, precision = 6): LatLng[] {
  const factor = 10 ** precision;
  const points: LatLng[] = [];
  let index = 0;
  let lat = 0;
  let lon = 0;
  while (index < encoded.length) {
    const [dLat, afterLat] = decodeValue(encoded, index);
    const [dLon, afterLon] = decodeValue(encoded, afterLat);
    index = afterLon;
    lat += dLat;
    lon += dLon;
    points.push({ latitude: lat / factor, longitude: lon / factor });
  }
  return points;
}

function encodeValue(value: number): string {
  let v = value < 0 ? ~(value << 1) : value << 1;
  let out = "";
  while (v >= 0x20) {
    out += String.fromCharCode((0x20 | (v & 0x1f)) + 63);
    v >>= 5;
  }
  return out + String.fromCharCode(v + 63);
}

function decodeValue(encoded: string, start: number): [number, number] {
  let result = 0;
  let shift = 0;
  let index = start;
  let byte: number;
  do {
    if (index >= encoded.length) {
      throw new Error("Truncated polyline");
    }
    byte = encoded.charCodeAt(index++) - 63;
    result |= (byte & 0x1f) << shift;
    shift += 5;
  } while (byte >= 0x20);
  return [result & 1 ? ~(result >> 1) : result >> 1, index];
}
