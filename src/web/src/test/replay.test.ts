import { describe, expect, it } from 'vitest';
import {
    haversine,
    MAX_SEGMENT_MS,
    ReplayTrack,
    smoothTrack,
    speedColor,
    speedGradient,
    SPEED_COLOR_MAX_KMH,
    TARGET_PLAYBACK_MS,
    type ReplayPoint
} from '../lib/replay';

function point(latitude: number, longitude: number, speed = 0): ReplayPoint {
    return { latitude, longitude, speed, heading: null, recordedAt: 0 };
}

describe('haversine', () => {
    it('measures about 111 km per degree of latitude', () => {
        expect(haversine(0, 0, 1, 0)).toBeGreaterThan(110_000);
        expect(haversine(0, 0, 1, 0)).toBeLessThan(112_000);
        expect(haversine(10, 10, 10, 10)).toBe(0);
    });
});

describe('speed colouring', () => {
    it('runs from red when stopped to green at full speed', () => {
        expect(speedColor(0)).toBe('#f44336');
        expect(speedColor(SPEED_COLOR_MAX_KMH / 3.6)).toBe('#4caf50');
        expect(speedColor(100)).toBe('#4caf50');
    });

    it('passes through amber and yellow on the way', () => {
        expect(speedColor(24 / 3.6)).not.toBe(speedColor(0));
        expect(speedColor(45 / 3.6)).not.toBe(speedColor(24 / 3.6));
        expect(speedColor(45 / 3.6)).not.toBe(speedColor(100));
    });

    it('blends continuously instead of snapping to a handful of bands', () => {
        const colors = new Set([0, 5, 10, 15, 20, 25, 30].map((kmh) => speedColor(kmh / 3.6)));
        expect(colors.size).toBeGreaterThan(4);
    });
});

describe('smoothTrack', () => {
    it('keeps the endpoints, the point count and each fix metadata', () => {
        const points = [point(0, 0, 1), point(0, 0.0001, 2), point(0.0002, 0.0001, 3), point(0, 0.0002, 4)];
        const smoothed = smoothTrack(points);
        expect(smoothed).toHaveLength(points.length);
        expect(smoothed[0]).toEqual(points[0]);
        expect(smoothed[smoothed.length - 1]).toEqual(points[points.length - 1]);
        expect(smoothed.map((fix) => fix.speed)).toEqual(points.map((fix) => fix.speed));
    });

    it('pulls a jittery fix back toward its neighbours', () => {
        const points = [point(0, 0), point(0, 0.0001), point(0.0002, 0.0002), point(0, 0.0003), point(0, 0.0004)];
        const smoothed = smoothTrack(points);
        expect(smoothed[2].latitude).toBeLessThan(points[2].latitude);
        expect(smoothed[2].latitude).toBeGreaterThan(0);
    });

    it('leaves sparse deliberate corners alone', () => {
        const points = [point(0, 0), point(0, 0.01), point(0.01, 0.02)];
        expect(smoothTrack(points)).toEqual(points);
    });
});

describe('speedGradient', () => {
    it('spans the route from 0 to 1 with ascending stops', () => {
        const stops = speedGradient([point(0, 0, 0), point(0, 0.001, 10), point(0, 0.002, 20)]);
        expect(stops[0][0]).toBe(0);
        expect(stops[stops.length - 1][0]).toBe(1);
        for (let i = 1; i < stops.length; i++) expect(stops[i][0]).toBeGreaterThan(stops[i - 1][0]);
    });

    it('places stops by distance, not by fix density', () => {
        const stops = speedGradient([point(0, 0, 0), point(0, 0.001, 0), point(0, 0.003, 40)]);
        const middle = stops.find(([progress]) => progress > 0 && progress < 1);
        expect(middle?.[0]).toBeCloseTo(1 / 3, 5);
    });

    it('has no gradient to draw for a single fix', () => {
        expect(speedGradient([point(5, 6)])).toEqual([]);
    });
});

describe('ReplayTrack', () => {
    // 10 km north in 20 equal steps: past the minimum pace and under the per-segment cap, so it plays in the target time.
    const steps = Array.from({ length: 21 }, (_, i) => point(i * 0.0045, 0));
    const line = new ReplayTrack(steps);
    const three = new ReplayTrack([point(0, 0), point(0.03, 0), point(0.06, 0), point(0.09, 0)]);

    it('plays a trip in about the target time', () => {
        expect(line.duration).toBeGreaterThan(TARGET_PLAYBACK_MS * 0.95);
        expect(line.duration).toBeLessThan(TARGET_PLAYBACK_MS * 1.05);
    });

    it('starts at the first fix and ends on the last', () => {
        expect(line.positionAt(-5)).toMatchObject({ index: 0, latitude: 0 });
        expect(line.positionAt(line.duration + 1000)).toMatchObject({ index: 20 });
    });

    it('interpolates linearly inside a segment', () => {
        const half = (three.starts[1] + three.starts[2]) / 2;
        const position = three.positionAt(half);
        expect(position.index).toBe(1);
        expect(position.latitude).toBeCloseTo(0.045, 5);
    });

    it('gives each segment time in proportion to its distance', () => {
        const uneven = new ReplayTrack([point(0, 0), point(0.00004, 0), point(0.00016, 0)]);
        const first = uneven.starts[1] - uneven.starts[0];
        const second = uneven.starts[2] - uneven.starts[1];
        expect(second / first).toBeCloseTo(3, 1);
    });

    it('caps the time spent across a gap', () => {
        const short = new ReplayTrack([point(0, 0), point(0.0001, 0), point(1, 0)]);
        expect(short.starts[2] - short.starts[1]).toBeLessThanOrEqual(MAX_SEGMENT_MS);
    });

    it('copes with a single fix', () => {
        const single = new ReplayTrack([point(5, 6)]);
        expect(single.duration).toBe(0);
        expect(single.positionAt(1000)).toEqual({ index: 0, latitude: 5, longitude: 6 });
    });
});
