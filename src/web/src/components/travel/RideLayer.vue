<script setup lang="ts">
import { Marker, type GeoJSONSource } from 'mapbox-gl';
import { onBeforeUnmount, watch } from 'vue';
import { centerShowing, framePadding } from '../../lib/camera';
import { escapeHtml } from '../../lib/format';
import { boundsOf, metersBetween, type LatLng } from '../../lib/geo';
import { redrawAfterStyleLoad } from '../../lib/mapbox';
import { useInsets, useMap } from '../../lib/mapContext';
import { palette, themeColor } from '../../lib/palette';
import { carColorToken, planGeometryKey, type RidePlan } from '../../lib/ride-plan';
import { useAppearanceStore } from '../../stores/appearance';
import type { Checkpoint } from '../../stores/checkpoints';

const props = defineProps<{
    plan: RidePlan | null;
    place: Checkpoint | null;
    /** A newer plan is on its way: the old one stays, faded. */
    dimmed: boolean;
}>();

const map = useMap();
const insets = useInsets();
const appearance = useAppearanceStore();

const SOURCE = 'lt-ride-routes';
const CASING_LAYER = 'lt-ride-casing';
const ROAD_LAYER = 'lt-ride-road';
const Z_INDEX = 3;
/** A stop this close to the place is the place: no second dot on top of it. */
const AT_PLACE_M = 40;
/** The road is thinned to about this many points per car before the camera is fitted to it. */
const FIT_POINTS_PER_CAR = 120;
const FADED = 0.4;
/** Clear space around the route: the map's own controls sit along the right edge. */
const FIT_MARGIN = 72;

let markers: Marker[] = [];
// What the camera was last framed on, so a replan to the same route (or a theme change) leaves it alone.
let fittedKey = '';

function clearMarkers() {
    for (const marker of markers) marker.remove();
    markers = [];
}

function clearLayers() {
    const target = map.value;
    if (!target) return;
    for (const id of [ROAD_LAYER, CASING_LAYER]) {
        if (target.getLayer(id)) target.removeLayer(id);
    }
    if (target.getSource(SOURCE)) target.removeSource(SOURCE);
}

function dot(color: string, size: number, label: string): HTMLElement {
    const el = document.createElement('span');
    el.className = 'ride-stop lt-marker';
    el.style.background = color;
    el.style.width = `${size}px`;
    el.style.height = `${size}px`;
    el.style.zIndex = `${Z_INDEX}`;
    el.title = label;
    return el;
}

function placeMarker(place: Checkpoint): HTMLElement {
    const el = document.createElement('div');
    el.className = 'ride-place lt-marker';
    el.style.zIndex = `${Z_INDEX + 1}`;
    const glyph = place.emoji ? `<span class="emoji">${escapeHtml(place.emoji)}</span>` : '';
    el.innerHTML = `${glyph}<span>${escapeHtml(place.name)}</span>`;
    return el;
}

function thinned(line: LatLng[]): LatLng[] {
    if (line.length <= FIT_POINTS_PER_CAR) return line;
    const step = line.length / FIT_POINTS_PER_CAR;
    return Array.from({ length: FIT_POINTS_PER_CAR }, (_, i) => line[Math.floor(i * step)]);
}

function fit(plan: RidePlan | null, place: Checkpoint | null) {
    const target = map.value;
    if (!target) return;
    const points: LatLng[] = [];
    if (place) points.push({ lat: place.latitude, lng: place.longitude });
    for (const car of plan?.cars ?? []) {
        for (const stop of car.stops) points.push(stop.position);
        points.push(...thinned(car.line));
    }
    if (points.length === 0) return;
    const key = `${place?.id ?? ''}#${plan ? planGeometryKey(plan) : ''}`;
    if (key === fittedKey) return;
    fittedKey = key;
    if (points.length === 1) {
        const zoom = Math.max(target.getZoom(), 13);
        const center = centerShowing(target, points[0], zoom, insets.value);
        target.jumpTo({ center: [center.lng, center.lat], zoom });
        return;
    }
    target.fitBounds(boundsOf(points), { ...framePadding(insets.value, FIT_MARGIN), maxZoom: 16, duration: 0 });
}

function paint() {
    const target = map.value;
    clearMarkers();
    clearLayers();
    if (!target) return;
    const plan = props.plan;
    const place = props.place;
    const accent = themeColor('primary');

    if (plan) {
        const colors = plan.cars.map((_, index) => themeColor(carColorToken(index), accent));
        const features = plan.cars.map((car, index) => ({
            type: 'Feature' as const,
            properties: { color: colors[index] },
            geometry: {
                type: 'LineString' as const,
                // A car with no road (it never left) is drawn along its stops.
                coordinates: (car.line.length > 1 ? car.line : car.stops.map((stop) => stop.position)).map((point) => [
                    point.lng,
                    point.lat
                ])
            }
        }));
        target.addSource(SOURCE, { type: 'geojson', data: { type: 'FeatureCollection', features } });
        const opacity = props.dimmed ? FADED : 1;
        // A dark edge keeps the road readable on any tiles; emissive 1 so night presets do not dim it.
        target.addLayer({
            id: CASING_LAYER,
            type: 'line',
            source: SOURCE,
            layout: { 'line-cap': 'round', 'line-join': 'round' },
            paint: {
                'line-color': palette.black,
                'line-opacity': 0.35 * opacity,
                'line-width': 8,
                'line-emissive-strength': 1
            }
        });
        target.addLayer({
            id: ROAD_LAYER,
            type: 'line',
            source: SOURCE,
            layout: { 'line-cap': 'round', 'line-join': 'round' },
            paint: {
                'line-color': ['get', 'color'],
                'line-opacity': opacity,
                'line-width': 5,
                'line-emissive-strength': 1
            }
        });
        plan.cars.forEach((car, index) => {
            for (const stop of car.stops) {
                if (stop.type === 'destination') continue;
                if (place && metersBetween(stop.position, { lat: place.latitude, lng: place.longitude }) < AT_PLACE_M) {
                    continue;
                }
                const size = stop.type === 'start' ? 16 : 12;
                const el = dot(colors[index], size, stop.label);
                markers.push(
                    new Marker({ element: el, anchor: 'center' })
                        .setLngLat([stop.position.lng, stop.position.lat])
                        .addTo(target)
                );
            }
        });
    }
    if (place) {
        markers.push(
            new Marker({ element: placeMarker(place), anchor: 'center' })
                .setLngLat([place.longitude, place.latitude])
                .addTo(target)
        );
    }
    fit(plan, place);
}

function draw() {
    redrawAfterStyleLoad(paint);
}

// Only the fade changes while a replan is in flight: no need to rebuild the layers for it.
function fade() {
    const target = map.value;
    if (!target || !props.plan || !target.getLayer(ROAD_LAYER)) return;
    const opacity = props.dimmed ? FADED : 1;
    target.setPaintProperty(ROAD_LAYER, 'line-opacity', opacity);
    target.setPaintProperty(CASING_LAYER, 'line-opacity', 0.35 * opacity);
}

watch(
    map,
    (target, previous) => {
        previous?.off('style.load', draw);
        target?.on('style.load', draw);
        fittedKey = '';
        draw();
    },
    { immediate: true }
);
watch(() => [props.plan, props.place], draw);
watch(() => props.dimmed, fade);
// Paint cannot read CSS variables, so a new theme redraws the roads with its own colours.
watch(() => appearance.theme, draw, { flush: 'post' });
onBeforeUnmount(() => {
    map.value?.off('style.load', draw);
    clearMarkers();
    clearLayers();
});

// Kept so a test (or a future caller) can read the source the roads come from.
defineExpose({
    sourceId: SOURCE,
    source: (): GeoJSONSource | undefined => map.value?.getSource(SOURCE) as GeoJSONSource
});
</script>

<template><span hidden /></template>

<style>
.ride-stop {
    display: block;
    border-radius: var(--radius-full);
    border: 3px solid var(--color-marker-ring);
    box-shadow: var(--shadow-level-1);
    pointer-events: auto;
}

.ride-place {
    display: flex;
    align-items: center;
    gap: 4px;
    padding: 4px 12px 4px 8px;
    border-radius: var(--radius-full);
    background: var(--color-primary);
    color: var(--color-on-primary);
    font-size: 12px;
    font-weight: 700;
    line-height: 16px;
    white-space: nowrap;
    box-shadow: var(--shadow-level-1);
    pointer-events: none;
}

.ride-place .emoji {
    font-size: 14px;
}
</style>
