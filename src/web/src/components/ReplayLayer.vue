<script setup lang="ts">
import { palette } from '../lib/palette';
import { Marker, type ExpressionSpecification } from 'mapbox-gl';
import { computed, onBeforeUnmount, onMounted, ref, watch } from 'vue';
import PeerMarker from './map/PeerMarker.vue';
import IconButton from './ui/IconButton.vue';
import Slider from './ui/Slider.vue';
import UserAvatar from './UserAvatar.vue';
import type { HistorySession } from '../api/history';
import { framePadding, holdAt, visibleCenter, type Insets } from '../lib/camera';
import { PEER_MARKER_SIZE } from '../lib/clusters';
import { boundsOf, type LatLng } from '../lib/geo';
import { formatClock, formatLongDay, formatSpeed, msToKmh } from '../lib/format';
import { modalActive } from '../lib/focus';
import { redrawAfterStyleLoad } from '../lib/mapbox';
import { useInsets, useMap } from '../lib/mapContext';
import { MOVING_SPEED } from '../lib/peers';
import { BASE_SPEED, PLAYBACK_SPEEDS, speedGradient, type ReplayTrack, type SpeedStop } from '../lib/replay';
import { VueMarker } from '../lib/vueMarker';

const props = defineProps<{ userId: string; userName: string; session: HistorySession; track: ReplayTrack }>();
const emit = defineEmits<{ close: [] }>();

const map = useMap();
const insets = useInsets();
const card = ref<HTMLElement | null>(null);
const elapsed = ref(0);
const playing = ref(false);
const speed = ref<number>(1);
const position = computed(() => props.track.positionAt(elapsed.value));
const current = computed(() => props.track.points[position.value.index]);

const ROUTE_SOURCE = 'lt-replay-route';
const EDGE_SOURCE = 'lt-replay-edge';
const EDGE_LAYER = 'lt-replay-edge-line';
const SPEED_LAYER = 'lt-replay-speed';

/** The speed ramp as a Mapbox line-gradient, interpolated continuously along the route. */
function gradientExpression(stops: SpeedStop[]): ExpressionSpecification {
    return [
        'interpolate',
        ['linear'],
        ['line-progress'],
        ...stops.flatMap(([progress, color]) => [progress, color])
    ] as ExpressionSpecification;
}

let rider: VueMarker<ReturnType<typeof riderProps>> | null = null;
let endpoints: Marker[] = [];
let riderKey = '';
let frame = 0;
let lastTick = 0;
// The camera rides along until the user pans away; playing or scrubbing brings it back.
let follow = true;
let zooming = false;
// A style change rebuilds the layers without restarting the trip.
let paintedTrack: ReplayTrack | null = null;
// The card's height, measured off the animation path: reading offsetHeight for every
// replay frame forced a layout each time.
let cardHeight = 0;
let cardObserver: ResizeObserver | null = null;

function riderProps() {
    const point = current.value;
    return {
        userId: props.userId,
        name: props.userName,
        self: false,
        selected: false,
        stale: false,
        moving: point.speed >= MOVING_SPEED,
        heading: point.heading,
        speedKmh: msToKmh(point.speed),
        battery: null,
        charging: false,
        // The replay marker sits over the route, so it can afford to be smaller than a live peer.
        compact: true
    };
}

/** The map's uncovered area, minus the controls card. */
function viewInsets(): Insets {
    return { ...insets.value, bottom: insets.value.bottom + cardHeight + 24 };
}

function endpoint(at: [number, number], color: string): Marker {
    const el = document.createElement('span');
    el.className = 'replay-endpoint';
    el.style.background = color;
    el.style.pointerEvents = 'none';
    el.style.zIndex = '2';
    return new Marker({ element: el, anchor: 'center' }).setLngLat(at).addTo(map.value!);
}

function removeLayers(): void {
    const target = map.value;
    if (!target) return;
    for (const id of [SPEED_LAYER, EDGE_LAYER]) {
        if (target.getLayer(id)) target.removeLayer(id);
    }
    for (const id of [ROUTE_SOURCE, EDGE_SOURCE]) {
        if (target.getSource(id)) target.removeSource(id);
    }
}

function draw() {
    redrawAfterStyleLoad(paint);
}

function paint() {
    const sameTrack = paintedTrack === props.track;
    const resumeAt = sameTrack ? elapsed.value : 0;
    const resumePlaying = sameTrack && playing.value;
    const resumeFollowing = sameTrack ? follow : true;
    stop();
    clear();
    const target = map.value;
    if (!target) return;
    const points = props.track.points;
    const route: [number, number][] = points.map((point) => [point.longitude, point.latitude]);
    const start: LatLng = { lat: points[0].latitude, lng: points[0].longitude };
    rider = new VueMarker(start, PeerMarker, riderProps(), PEER_MARKER_SIZE, [
        PEER_MARKER_SIZE[0] / 2,
        PEER_MARKER_SIZE[1] / 2
    ]);
    rider.setZIndex(1000);
    rider.addTo(target);

    target.addSource(EDGE_SOURCE, {
        type: 'geojson',
        data: {
            type: 'Feature',
            properties: {},
            geometry: { type: 'LineString', coordinates: route }
        }
    });
    const gradient = speedGradient(points);
    target.addSource(ROUTE_SOURCE, {
        type: 'geojson',
        // line-gradient needs per-vertex progress, which Mapbox only computes
        // when the source asks for line metrics.
        lineMetrics: true,
        data: {
            type: 'Feature',
            properties: {},
            geometry: { type: 'LineString', coordinates: route }
        }
    });
    // A dark edge keeps the route readable on any tiles, as on the phone.
    // Emissive at 1: the Standard style dims non-emissive lines to black under
    // the dawn/dusk/night presets, which is what made the route go dark.
    target.addLayer({
        id: EDGE_LAYER,
        type: 'line',
        source: EDGE_SOURCE,
        layout: { 'line-cap': 'round', 'line-join': 'round' },
        paint: { 'line-color': palette.black, 'line-opacity': 0.35, 'line-width': 8, 'line-emissive-strength': 1 }
    });
    // One line whose colour blends along the route: red when slow, green when
    // fast, with no banding between speed steps.
    target.addLayer({
        id: SPEED_LAYER,
        type: 'line',
        source: ROUTE_SOURCE,
        layout: { 'line-cap': 'round', 'line-join': 'round' },
        paint: {
            'line-color': gradient.length ? gradient[0][1] : palette.black,
            'line-gradient': gradientExpression(gradient),
            'line-width': 5,
            'line-emissive-strength': 1
        }
    });

    endpoints = [endpoint(route[0], 'var(--color-online)'), endpoint(route[route.length - 1], 'var(--color-arrival)')];
    target.on('dragstart', unfollow);
    target.on('zoomstart', onZoomStart);
    target.on('zoomend', onZoomEnd);
    // Start on the whole trip, not just its first point. A style change keeps the current frame.
    if (!sameTrack) {
        if (route.length > 1) {
            target.fitBounds(boundsOf(points.map((point) => ({ lat: point.latitude, lng: point.longitude }))), {
                ...framePadding(viewInsets(), 56),
                maxZoom: 17,
                duration: 0
            });
        } else target.jumpTo({ center: route[0], zoom: 15 });
    }
    paintedTrack = props.track;
    elapsed.value = resumeAt;
    follow = resumeFollowing;
    render();
    if (resumePlaying) {
        playing.value = true;
        lastTick = performance.now();
        frame = requestAnimationFrame(tick);
    }
}

function clear() {
    const target = map.value;
    target?.off('dragstart', unfollow).off('zoomstart', onZoomStart).off('zoomend', onZoomEnd);
    removeLayers();
    for (const marker of endpoints) marker.remove();
    endpoints = [];
    rider?.destroy();
    rider = null;
    riderKey = '';
}

function unfollow() {
    follow = false;
}

function onZoomStart() {
    zooming = true;
}

function onZoomEnd() {
    zooming = false;
}

/** Moves the rider; its look (speed badge, heading) only changes when a new fix is reached. */
function render() {
    if (!rider || !map.value) return;
    const at: LatLng = { lat: position.value.latitude, lng: position.value.longitude };
    rider.setLatLng(at);
    const key = `${position.value.index}`;
    if (key !== riderKey) {
        riderKey = key;
        rider.update(riderProps());
    }
    if (follow && !zooming) holdAt(map.value, at, visibleCenter(map.value, viewInsets()));
}

function tick(time: number) {
    if (!playing.value) return;
    elapsed.value = Math.min(props.track.duration, elapsed.value + (time - lastTick) * speed.value * BASE_SPEED);
    lastTick = time;
    render();
    if (elapsed.value >= props.track.duration) playing.value = false;
    else frame = requestAnimationFrame(tick);
}

function play() {
    if (props.track.points.length < 2) return;
    if (elapsed.value >= props.track.duration) elapsed.value = 0;
    playing.value = true;
    follow = true;
    lastTick = performance.now();
    frame = requestAnimationFrame(tick);
}

function stop() {
    playing.value = false;
    cancelAnimationFrame(frame);
}

function seek(index: number) {
    stop();
    elapsed.value = props.track.starts[index] ?? 0;
    follow = true;
    render();
}

function onKey(event: KeyboardEvent) {
    // A dialog on top owns Escape: close it, not the replay underneath.
    if (event.key === 'Escape' && !modalActive()) emit('close');
}

watch([map, () => props.track], draw, { immediate: true });
watch(
    map,
    (target, previous) => {
        previous?.off('style.load', draw);
        target?.on('style.load', draw);
    },
    { immediate: true }
);
window.addEventListener('keydown', onKey);
onMounted(() => {
    if (!card.value) return;
    cardHeight = card.value.offsetHeight;
    if (typeof ResizeObserver === 'undefined') return;
    cardObserver = new ResizeObserver(([entry]) => (cardHeight = (entry.target as HTMLElement).offsetHeight));
    cardObserver.observe(card.value);
});
onBeforeUnmount(() => {
    stop();
    cardObserver?.disconnect();
    window.removeEventListener('keydown', onKey);
    map.value?.off('style.load', draw);
    clear();
});
</script>

<template>
    <div
        class="pointer-events-none absolute z-[1000] flex justify-center"
        :style="{ left: `${insets.left + 12}px`, right: `${insets.right + 12}px`, bottom: `${insets.bottom + 12}px` }"
    >
        <div
            ref="card"
            class="bg-surface-container-low shadow-level-3 pointer-events-auto w-full max-w-[560px] rounded-xl px-5 pt-4 pb-4"
        >
            <div class="flex items-center gap-3">
                <UserAvatar :user-id="userId" :name="userName" :size="36" />
                <div class="min-w-0 flex-1">
                    <p class="type-title-md truncate font-semibold">{{ userName }}</p>
                    <p class="type-body-sm text-on-surface-variant truncate">
                        {{ formatLongDay(new Date(session.startAt)) }} · {{ formatClock(session.startAt) }} –
                        {{ formatClock(session.endAt) }}
                    </p>
                </div>
                <IconButton
                    icon="close"
                    label="Close replay"
                    title="Close (Esc)"
                    variant="muted"
                    @click="emit('close')"
                />
            </div>
            <div class="type-title-md mt-3 flex items-center justify-between font-bold tabular-nums">
                <span data-testid="replay-time">{{ formatClock(current.recordedAt) }}</span>
                <span>{{ formatSpeed(current.speed) }}</span>
            </div>
            <Slider
                class="my-1"
                label="Position in the trip"
                :value-label="formatClock(current.recordedAt)"
                :min="0"
                :max="track.points.length - 1"
                :model-value="position.index"
                :disabled="track.points.length < 2"
                @update:model-value="seek"
            />
            <div class="flex items-center gap-4">
                <div
                    class="border-outline flex h-10 flex-1 overflow-hidden rounded-full border"
                    role="group"
                    aria-label="Speed"
                >
                    <button
                        v-for="(option, i) in PLAYBACK_SPEEDS"
                        :key="option"
                        class="type-label-lg flex-1 transition-colors"
                        :class="[
                            speed === option
                                ? 'bg-secondary-container text-on-secondary-container'
                                : 'text-on-surface hover:bg-on-surface/5',
                            i > 0 ? 'border-outline border-l' : ''
                        ]"
                        :aria-pressed="speed === option"
                        @click="speed = option"
                    >
                        {{ option }}x
                    </button>
                </div>
                <IconButton
                    :icon="playing ? 'pause' : 'playArrow'"
                    :label="playing ? 'Pause' : 'Play'"
                    :icon-size="30"
                    size="lg"
                    variant="filled"
                    class="transition"
                    @click="playing ? stop() : play()"
                />
            </div>
        </div>
    </div>
</template>

<style>
.replay-endpoint {
    display: block;
    width: 18px;
    height: 18px;
    border-radius: var(--radius-full);
    border: 3px solid var(--color-marker-ring);
    box-shadow: var(--shadow-level-1);
}
</style>
