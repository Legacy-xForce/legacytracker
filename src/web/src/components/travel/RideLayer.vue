<script setup lang="ts">
import { Marker, type GeoJSONSource } from 'mapbox-gl';
import { onBeforeUnmount, shallowRef, watch } from 'vue';
import { centerShowing, framePadding } from '../../lib/camera';
import { boundsOf, circlePolygon, metersBetween, type LatLng } from '../../lib/geo';
import { redrawAfterStyleLoad } from '../../lib/mapbox';
import { useInsets, useMap } from '../../lib/mapContext';
import { palette, themeColor } from '../../lib/palette';
import { carColorToken, planGeometryKey, type RideMapPerson, type RidePlan } from '../../lib/ride-plan';
import { useAppearanceStore } from '../../stores/appearance';
import type { Checkpoint } from '../../stores/checkpoints';
import UserAvatar from '../UserAvatar.vue';

const props = defineProps<{
    plan: RidePlan | null;
    place: Checkpoint | null;
    /** A newer plan is on its way: the old one stays, faded. */
    dimmed: boolean;
    people?: RideMapPerson[];
    visibleRoutes?: ReadonlySet<string> | null;
}>();

const map = useMap();
const insets = useInsets();
const appearance = useAppearanceStore();

const SOURCE = 'lt-ride-routes';
const PLACE_AREA = 'lt-ride-place-area';
const CASING_LAYER = 'lt-ride-casing';
const ROAD_LAYER = 'lt-ride-road';
const Z_INDEX = 3;
/** A stop this close to the place is the place: no second dot on top of it. */
const AT_PLACE_M = 40;
/** The road is thinned to about this many points per car before the camera is fitted to it. */
const FIT_POINTS_PER_CAR = 120;
const STRIPE_WIDTH = 4;
const FADED = 0.4;
/** Clear space around the route: the map's own controls sit along the right edge. */
const FIT_MARGIN = 72;

let markers: Marker[] = [];
const personMarkers = new Map<string, Marker>();
const avatars = shallowRef<Array<RideMapPerson & { element: HTMLElement }>>([]);

function visiblePeople() {
    const visible = props.visibleRoutes;
    if (!visible) return props.people ?? [];
    const cars = props.plan?.cars ?? [];
    return (props.people ?? []).filter(({ carIndex }) => cars[carIndex] && visible.has(cars[carIndex].driverId));
}

function syncPeople() {
    const target = map.value;
    const people = target ? visiblePeople() : [];
    const groups = new Map<string, RideMapPerson[]>();
    for (const person of people) {
        const key = `${person.position.lat.toFixed(5)},${person.position.lng.toFixed(5)}`;
        const group = groups.get(key) ?? [];
        group.push(person);
        groups.set(key, group);
    }
    const active = new Set(people.map(({ id }) => id));
    for (const [id, marker] of personMarkers) {
        if (active.has(id)) continue;
        marker.remove();
        personMarkers.delete(id);
    }
    if (!target) {
        avatars.value = [];
        return;
    }
    avatars.value = [...groups.values()].flatMap((group) =>
        group.map((person, index) => {
            let marker = personMarkers.get(person.id);
            const position: [number, number] = [person.position.lng, person.position.lat];
            if (!marker) {
                const element = document.createElement('span');
                element.className = 'ride-person lt-marker';
                element.style.zIndex = `${Z_INDEX + 2}`;
                marker = new Marker({ element, anchor: 'center' }).setLngLat(position).addTo(target);
                personMarkers.set(person.id, marker);
            }
            const element = marker.getElement();
            const offset = (index - (group.length - 1) / 2) * 28;
            element.title = person.planned ? `${person.name} · Planned start` : person.name;
            element.setAttribute('role', 'img');
            element.setAttribute('aria-label', element.title);
            if (marker.getOffset().x !== offset) marker.setOffset([offset, 0]);
            const previous = marker.getLngLat();
            if (previous.lng !== position[0] || previous.lat !== position[1]) marker.setLngLat(position);
            return { ...person, element };
        })
    );
}

function clearPeople() {
    for (const marker of personMarkers.values()) marker.remove();
    personMarkers.clear();
}

// What the camera was last framed on, so a replan to the same route (or a theme change) leaves it alone.
let fittedKey = '';

function clearMarkers() {
    for (const marker of markers) marker.remove();
    markers = [];
}

function clearLayers() {
    const target = map.value;
    if (!target) return;
    for (const id of [ROAD_LAYER, CASING_LAYER, PLACE_AREA]) {
        if (target.getLayer(id)) target.removeLayer(id);
    }
    if (target.getSource(SOURCE)) target.removeSource(SOURCE);
    if (target.getSource(PLACE_AREA)) target.removeSource(PLACE_AREA);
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

function placeMarker(place: Checkpoint, color: string): HTMLElement {
    const label = [place.emoji, place.name].filter(Boolean).join(' ');
    const element = dot(color, 25, label);
    element.classList.add('ride-place');
    element.style.zIndex = `${Z_INDEX + 1}`;
    element.setAttribute('role', 'img');
    element.setAttribute('aria-label', label);
    return element;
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
        if (props.visibleRoutes && !props.visibleRoutes.has(car.driverId)) continue;
        for (const stop of car.stops) points.push(stop.position);
        points.push(...thinned(car.line));
    }
    if (points.length === 0) return;
    const { top, right, bottom, left } = insets.value;
    const visibleKey = props.visibleRoutes ? JSON.stringify([...props.visibleRoutes]) : 'all';
    const key = `${top},${right},${bottom},${left}#${place?.id ?? ''}#${plan ? planGeometryKey(plan) : ''}#${visibleKey}`;
    if (key === fittedKey) return;
    fittedKey = key;
    if (plan) points.push(...visiblePeople().map(({ position }) => position));
    if (points.length === 1) {
        const zoom = Math.max(target.getZoom(), 13);
        const center = centerShowing(target, points[0], zoom, insets.value);
        target.jumpTo({ center: [center.lng, center.lat], zoom });
        return;
    }
    const { clientWidth, clientHeight } = target.getContainer();
    const available = Math.min(clientWidth - left - right, clientHeight - top - bottom);
    const margin = Math.min(FIT_MARGIN, Math.max(0, available / 4));
    target.fitBounds(boundsOf(points), { ...framePadding(insets.value, margin), maxZoom: 16, duration: 0 });
}

function paint() {
    const target = map.value;
    clearMarkers();
    clearLayers();
    if (!target) return;
    const plan = props.plan;
    const place = props.place;
    const accent = themeColor('primary');
    const arrival = themeColor('arrival', '#ff453a');

    if (place) {
        target.addSource(PLACE_AREA, {
            type: 'geojson',
            data: {
                type: 'Feature',
                properties: {},
                geometry: {
                    type: 'Polygon',
                    coordinates: [circlePolygon({ lat: place.latitude, lng: place.longitude }, place.radius)]
                }
            }
        });
        target.addLayer({
            id: PLACE_AREA,
            type: 'fill',
            source: PLACE_AREA,
            paint: { 'fill-color': arrival, 'fill-opacity': 0.14, 'fill-outline-color': arrival }
        });
    }

    if (plan) {
        const colors = plan.cars.map((_, index) => themeColor(carColorToken(index), accent));
        const visibleCars = plan.cars
            .map((car, index) => ({ car, color: colors[index] }))
            .filter(
                ({ car }) =>
                    (!props.visibleRoutes || props.visibleRoutes.has(car.driverId)) &&
                    (car.line.length > 1 || car.stops.length > 1)
            );
        const routes = visibleCars.map(({ car }) =>
            car.line.length > 1 ? car.line : car.stops.map((stop) => stop.position)
        );
        const pointKey = (point: LatLng) => `${point.lat.toFixed(6)},${point.lng.toFixed(6)}`;
        const segmentKey = (a: LatLng, b: LatLng) => [pointKey(a), pointKey(b)].sort().join('|');
        const users = new Map<string, number[]>();
        routes.forEach((points, index) => {
            for (let i = 1; i < points.length; i++) {
                const key = segmentKey(points[i - 1], points[i]);
                const cars = users.get(key) ?? [];
                if (!cars.includes(index)) cars.push(index);
                users.set(key, cars);
            }
        });
        const features = routes.flatMap((points, index) => {
            const segments: Array<{ offset: number; coordinates: number[][] }> = [];
            for (let i = 1; i < points.length; i++) {
                const cars = users.get(segmentKey(points[i - 1], points[i]))!;
                const spacing = Math.min(STRIPE_WIDTH, 8 / Math.max(1, cars.length - 1));
                const direction = pointKey(points[i - 1]) < pointKey(points[i]) ? 1 : -1;
                const offset = (cars.indexOf(index) - (cars.length - 1) / 2) * spacing * direction;
                const start = [points[i - 1].lng, points[i - 1].lat];
                const end = [points[i].lng, points[i].lat];
                const previous = segments.at(-1);
                if (previous && previous.offset === offset) previous.coordinates.push(end);
                else segments.push({ offset, coordinates: [start, end] });
            }
            return segments.map(({ offset, coordinates }) => ({
                type: 'Feature' as const,
                properties: { color: visibleCars[index].color, offset },
                geometry: { type: 'LineString' as const, coordinates }
            }));
        });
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
                'line-width': STRIPE_WIDTH + 4,
                'line-offset': ['get', 'offset'],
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
                'line-width': STRIPE_WIDTH,
                'line-offset': ['get', 'offset'],
                'line-emissive-strength': 1
            }
        });
        visibleCars.forEach(({ car, color }) => {
            for (const stop of car.stops) {
                if (place && metersBetween(stop.position, { lat: place.latitude, lng: place.longitude }) < AT_PLACE_M) {
                    continue;
                }
                const el = dot(stop.type === 'destination' ? arrival : color, 20, stop.label);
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
            new Marker({ element: placeMarker(place, arrival), anchor: 'center' })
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
        clearPeople();
        draw();
        syncPeople();
    },
    { immediate: true }
);
watch(() => [props.plan, props.place, props.visibleRoutes], draw);
watch(() => props.dimmed, fade);
watch(() => [props.people, props.plan, props.visibleRoutes], syncPeople);
watch(insets, () => fit(props.plan, props.place), { flush: 'post' });
// Paint cannot read CSS variables, so a new theme redraws the roads with its own colours.
watch(() => appearance.theme, draw, { flush: 'post' });
onBeforeUnmount(() => {
    map.value?.off('style.load', draw);
    clearPeople();
    clearMarkers();
    clearLayers();
});

// Kept so a test (or a future caller) can read the source the roads come from.
defineExpose({
    sourceId: SOURCE,
    source: (): GeoJSONSource | undefined => map.value?.getSource(SOURCE) as GeoJSONSource
});
</script>

<template>
    <Teleport v-for="person in avatars" :key="person.id" :to="person.element">
        <UserAvatar
            :user-id="person.id"
            :name="person.name"
            :size="26"
            :ring-color="
                person.carIndex < 0 ? 'var(--color-outline)' : `var(--color-${carColorToken(person.carIndex)})`
            "
            :ring-width="3"
        />
    </Teleport>
</template>

<style>
.ride-person {
    border-radius: var(--radius-full);
    box-shadow: var(--shadow-level-1);
    pointer-events: auto;
}

.ride-stop {
    display: block;
    border-radius: var(--radius-full);
    border: 3px solid var(--color-marker-ring);
    box-shadow: var(--shadow-level-1);
    pointer-events: auto;
}

.ride-place {
    border-width: 4px;
}
</style>
