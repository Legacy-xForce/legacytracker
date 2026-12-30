<script setup lang="ts">
import { computed, nextTick, onBeforeUnmount, onMounted, ref, watch } from 'vue';
import { useRoute, useRouter } from 'vue-router';
import CheckpointsLayer from '../components/CheckpointsLayer.vue';
import EventsLayer from '../components/EventsLayer.vue';
import PeersMap from '../components/PeersMap.vue';
import PlaceDraftLayer, { type PlaceDraft } from '../components/places/PlaceDraftLayer.vue';
import PlacesPanel from '../components/places/PlacesPanel.vue';
import ReplayLayer from '../components/ReplayLayer.vue';
import AppSwitcher from '../components/AppSwitcher.vue';
import UserAvatar from '../components/UserAvatar.vue';
import ApiTokensDialog from '../components/account/ApiTokensDialog.vue';
import LocationHistory from '../components/history/LocationHistory.vue';
import RideLayer from '../components/travel/RideLayer.vue';
import { calendarRideLink, type CalendarRideLeg } from '../lib/calendar-ride';
import type { CalendarEvent } from '../lib/events';
import RidePlanner from '../components/travel/RidePlanner.vue';
import TravelLeaderboard from '../components/travel/TravelLeaderboard.vue';
import MapControlButton from '../components/map/MapControlButton.vue';
import MapControlGroup from '../components/map/MapControlGroup.vue';
import StatusPill from '../components/map/StatusPill.vue';
import ViewersStack from '../components/map/ViewersStack.vue';
import PeopleSheet from '../components/people/PeopleSheet.vue';
import PersonDetail from '../components/people/PersonDetail.vue';
import PersonRow from '../components/people/PersonRow.vue';
import AppearanceDialog from '../components/ui/AppearanceDialog.vue';
import Icon from '../components/ui/Icon.vue';
import IconButton from '../components/ui/IconButton.vue';
import MenuItem from '../components/ui/MenuItem.vue';
import MapVariantPicker from '../components/ui/MapVariantPicker.vue';
import PopoverMenu from '../components/ui/PopoverMenu.vue';
import SegmentedControl from '../components/ui/SegmentedControl.vue';
import ScreensaverOverlay from '../components/ui/ScreensaverOverlay.vue';
import Spinner from '../components/ui/Spinner.vue';
import { useMediaQuery } from '../composables/useMediaQuery';
import { useNow } from '../composables/useNow';
import { useScreensaver } from '../composables/useScreensaver';
import { config } from '../config';
import type { Insets } from '../lib/camera';
import { moveFocus } from '../lib/focus';
import { decodeJwt } from '../lib/jwt';
import { hasPosition } from '../lib/peers';
import { storage } from '../lib/storage';
import { useAppearanceStore } from '../stores/appearance';
import { resolveMapPreset, MAP_STYLES, type MapStyle } from '../lib/styles';
import { useCheckpointsStore } from '../stores/checkpoints';
import { useEventsStore } from '../stores/events';
import { useHistoryStore } from '../stores/history';
import { useLeaderboardStore } from '../stores/leaderboard';
import { usePeersStore } from '../stores/peers';
import { useRidesStore } from '../stores/rides';
import { useSessionStore } from '../stores/session';
import { useSharingStore } from '../stores/sharing';
import type { LeaderboardEntry } from '../api/leaderboard';

const session = useSessionStore();
const appearance = useAppearanceStore();
const peers = usePeersStore();
const checkpoints = useCheckpointsStore();
const events = useEventsStore();
const history = useHistoryStore();
const sharing = useSharingStore();
const leaderboard = useLeaderboardStore();
const rides = useRidesStore();
const router = useRouter();
const route = useRoute();
const eventRide = computed(() => calendarRideLink(route.query));
// Nobody watching a map left open should keep every phone in realtime mode.
const { active: screensaverActive, wake: wakeFromScreensaverTimer } = useScreensaver();

const CHECKPOINTS_KEY = 'legacytracker.showCheckpoints';
const ORIENTATION_LOCK_KEY = 'legacytracker.orientationLocked';
const VIEW_3D_KEY = 'legacytracker.view3d';
const STYLE_KEY = 'legacytracker.mapStyle';
const EVENTS_REFRESH_MS = 5 * 60_000;
const SHEET_HEADER = 68;
const TAB_OPTIONS = [
    { id: 'people', icon: 'group', label: 'People' },
    { id: 'travel', icon: 'directionsCar', label: 'Travel' },
    { id: 'places', icon: 'place', label: 'Checkpoints' }
] as const;
let eventsTimer: ReturnType<typeof setInterval> | undefined;

const mapView = ref<InstanceType<typeof PeersMap> | null>(null);
const wide = useMediaQuery('(min-width: 768px)');
const viewportHeight = ref(window.innerHeight);
// Markers re-check staleness every few seconds; the panel's counters tick every second.
const mapNow = useNow();

const showCheckpoints = ref(storage.get(CHECKPOINTS_KEY) !== 'false');
const orientationLocked = ref(storage.get(ORIENTATION_LOCK_KEY) !== 'false');
const view3d = ref(storage.get(VIEW_3D_KEY) === 'true');
const mapStyle = ref<MapStyle>(readStyle());
// Re-evaluated as `now` ticks, so Auto crosses into dawn/day/dusk/night on its own.
const lightPreset = computed(() => resolveMapPreset(appearance.mapVariant, now.value));
const styleMenu = ref(false);
const accountMenu = ref(false);
const appearanceOpen = ref(false);
const apiTokensOpen = ref(false);
const sheetExpanded = ref(false);
const rideSheetFull = ref(false);
// The sheet's rows show "here for 12m": no need to tick them while it's collapsed.
const now = useNow(1_000, sheetExpanded);
const selectedId = ref<string | null>(null);
// The members of the cluster bubble that was tapped; the panel lists just them.
const groupIds = ref<string[] | null>(null);
const view = ref<'people' | 'group' | 'person' | 'history' | 'travel' | 'places' | 'ride'>('people');
// The saved place being drawn in the editor, and what is under the crosshair meanwhile.
const placeDraft = ref<PlaceDraft | null>(null);
const crosshair = ref<{ latitude: number; longitude: number } | null>(null);
const draftLayer = ref<InstanceType<typeof PlaceDraftLayer> | null>(null);

const mapStyleOptions = MAP_STYLES.map((option) => ({
    ...option,
    icon: option.id === 'satellite' ? ('satellite' as const) : ('map' as const)
}));

function readStyle(): MapStyle {
    const stored = storage.get(STYLE_KEY);
    return MAP_STYLES.some((s) => s.id === stored) ? (stored as MapStyle) : 'standard';
}

const selfId = computed(() => {
    const sub = session.accessToken ? decodeJwt(session.accessToken)?.sub : null;
    return typeof sub === 'string' ? sub : '';
});

// The app's list: you first, then everyone on the map, then those who hide from you.
const people = computed(() =>
    peers.list
        .filter((peer) => hasPosition(peer) || !peer.sharing)
        .sort((a, b) => {
            const rank = (id: string, sharing: boolean) => (id === selfId.value ? 0 : sharing ? 1 : 2);
            return rank(a.id, a.sharing) - rank(b.id, b.sharing) || a.name.localeCompare(b.name);
        })
);
// The panel's list: everyone normally, just the bubble's members in group view.
const listedPeople = computed(() =>
    groupIds.value ? people.value.filter((peer) => groupIds.value!.includes(peer.id)) : people.value
);
const onMap = computed(() => people.value.filter(hasPosition));
const self = computed(() => peers.peers.get(selfId.value) ?? null);
const selfPosition = computed(() =>
    self.value && hasPosition(self.value) ? { lat: self.value.latitude!, lng: self.value.longitude! } : null
);
const selected = computed(() => (selectedId.value ? (peers.peers.get(selectedId.value) ?? null) : null));
const replaying = computed(() => history.playing !== null);

const expandedHeight = computed(() => Math.round(viewportHeight.value * 0.6));
const collapsedHeight = computed(() =>
    view.value === 'ride'
        ? Math.max(Math.round(viewportHeight.value * 0.1), Math.min(190, expandedHeight.value - 24))
        : SHEET_HEADER
);
const rideFullHeight = computed(() => Math.max(expandedHeight.value, viewportHeight.value - 72));
const sheetHeight = computed(() =>
    view.value === 'ride' && rideSheetFull.value
        ? rideFullHeight.value
        : sheetExpanded.value
          ? expandedHeight.value
          : collapsedHeight.value
);
const insets = computed<Insets>(() =>
    wide.value
        ? { top: 72, right: 72, bottom: 16, left: 404 }
        : {
              top: 72,
              right: 0,
              bottom: view.value === 'ride' && rideSheetFull.value ? expandedHeight.value : sheetHeight.value,
              left: 0
          }
);

function select(id: string) {
    selectedId.value = id;
    view.value = 'person';
    sheetExpanded.value = true;
}

function showPeople() {
    selectedId.value = null;
    groupIds.value = null;
    view.value = 'people';
}

/** Tapping a cluster bubble opens the panel on everyone folded into it. */
function openGroup(ids: string[]) {
    groupIds.value = ids;
    selectedId.value = null;
    view.value = 'group';
    sheetExpanded.value = true;
}

/** Back from a person returns to the group list when one is open. */
function back() {
    if (selectedId.value && groupIds.value) {
        selectedId.value = null;
        view.value = 'group';
    } else {
        showPeople();
    }
}

// Leaving the tab drops the editor with it.
watch(view, (now) => {
    if (now !== 'places') placeDraft.value = null;
    if (now !== 'ride') rideSheetFull.value = false;
});

function showPlaces() {
    selectedId.value = null;
    groupIds.value = null;
    view.value = 'places';
    sheetExpanded.value = true;
}

// A place tapped on the map opens in the panel's editor. The request waits for the Places view to
// mount, so the map's draft layer exists to fly to the place.
const requestedCheckpoint = ref<string | null>(null);
async function openCheckpoint(id: string) {
    showPlaces();
    await nextTick();
    requestedCheckpoint.value = id;
}

// 'people' also covers the selected-person view's list, which is not a tab of its own.
function tabActive(id: 'people' | 'travel' | 'places'): boolean {
    return id === 'travel'
        ? view.value === 'travel' || view.value === 'ride'
        : id === 'places'
          ? view.value === 'places'
          : view.value !== 'travel' && view.value !== 'places' && view.value !== 'ride';
}

// Arrow keys move between the panel's tabs and select as they go (automatic activation).
function onTabKey(event: KeyboardEvent) {
    moveFocus(event, '[role="tab"]')?.click();
}

function onCrosshair(latitude: number, longitude: number) {
    crosshair.value = { latitude, longitude };
}

// The viewer moved the map themselves, so nobody they picked is on screen any more:
// let go of the highlight, the camera and the details the marker opened.
function deselect() {
    selectedId.value = null;
    if (view.value === 'person') view.value = groupIds.value ? 'group' : 'people';
}

function showTravel() {
    if (eventRide.value) void router.replace({ name: 'map' });
    selectedId.value = null;
    groupIds.value = null;
    view.value = 'travel';
    // On phones the leaderboard needs the room; the people list is fine peeking.
    sheetExpanded.value = true;
    leaderboard.open();
}

/** The group ride planner, opened from the Travel tab. */
function showRide() {
    selectedId.value = null;
    groupIds.value = null;
    view.value = 'ride';
    sheetExpanded.value = true;
}

/** Open the Calendar carpool for an event from its map popup. */
function openEventRide(event: CalendarEvent, leg: CalendarRideLeg) {
    if (route.query.event === event.id && route.query.leg === leg) {
        showRide();
        return;
    }
    void router.push({ name: 'map', query: { event: event.id, leg } });
}

// Whether history was opened from travel, so back returns to the board instead of the people list.
const historyFromTravel = ref(false);

function openHistory() {
    if (!selected.value) return;
    historyFromTravel.value = false;
    history.open(selected.value.id, selected.value.name, selected.value.id === selfId.value);
    view.value = 'history';
}

/** A ranked person's own trips, from their travel entry. */
function openEntryHistory(entry: LeaderboardEntry) {
    historyFromTravel.value = true;
    history.open(entry.userId, entry.name, entry.userId === selfId.value);
    view.value = 'history';
    sheetExpanded.value = true;
}

function closeHistory() {
    history.close();
    view.value = historyFromTravel.value ? 'travel' : selected.value ? 'person' : groupIds.value ? 'group' : 'people';
}

function recenterOnSelf() {
    if (self.value && hasPosition(self.value)) mapView.value?.focus(self.value.id);
}

function toggleCheckpoints() {
    showCheckpoints.value = !showCheckpoints.value;
    storage.set(CHECKPOINTS_KEY, String(showCheckpoints.value));
}

function toggleOrientationLock() {
    orientationLocked.value = !orientationLocked.value;
    storage.set(ORIENTATION_LOCK_KEY, String(orientationLocked.value));
}

function toggleView3d() {
    view3d.value = !view3d.value;
    storage.set(VIEW_3D_KEY, String(view3d.value));
}

function chooseStyle(style: MapStyle) {
    mapStyle.value = style;
    storage.set(STYLE_KEY, style);
}

// A hidden tab is not a map anyone is looking at: tell the server so phones can stop streaming.
function onVisibility() {
    const visible = document.visibilityState === 'visible';
    peers.setMapActive(visible && !screensaverActive.value);
    // Nothing tells a browser its socket died silently; coming back always starts fresh.
    if (visible) {
        peers.reconnect();
        void events.refresh();
    }
}

// The screensaver means nobody is watching, even if the tab stayed visible.
watch(screensaverActive, (asleep) => {
    peers.setMapActive(!asleep && document.visibilityState === 'visible');
});

function wakeFromScreensaver() {
    wakeFromScreensaverTimer();
    // The socket may have died silently while the map sat unattended; waking starts fresh.
    peers.reconnect();
    void events.refresh();
}

function onOnline() {
    peers.reconnect();
}

function onResize() {
    viewportHeight.value = window.innerHeight;
}

function openAppearance() {
    accountMenu.value = false;
    appearanceOpen.value = true;
}

function openApiTokens() {
    accountMenu.value = false;
    apiTokensOpen.value = true;
}

function openDocs() {
    accountMenu.value = false;
    window.open(router.resolve({ name: 'docs' }).href, '_blank', 'noopener');
}

// Name, picture and credentials live in Legacy Auth, not in the tracker.
function openProfile() {
    accountMenu.value = false;
    window.open(`${config.authUrl}/settings`, '_blank', 'noopener');
}

async function signOut() {
    await session.logout();
    await router.replace({ name: 'login' });
}

watch(eventRide, (link) => {
    if (link) showRide();
});

onMounted(() => {
    if (eventRide.value) showRide();
    peers.start();
    void checkpoints.load();
    void checkpoints.loadHome();
    void events.refresh();
    void sharing.load();
    eventsTimer = setInterval(() => {
        if (document.visibilityState === 'visible') void events.refresh();
    }, EVENTS_REFRESH_MS);
    document.addEventListener('visibilitychange', onVisibility);
    window.addEventListener('online', onOnline);
    window.addEventListener('resize', onResize);
    // The tab may have been opened in the background.
    if (document.visibilityState !== 'visible') peers.setMapActive(false);
});

onBeforeUnmount(() => {
    document.removeEventListener('visibilitychange', onVisibility);
    window.removeEventListener('online', onOnline);
    window.removeEventListener('resize', onResize);
    clearInterval(eventsTimer);
    peers.stop();
    history.close();
    events.reset();
    sharing.reset();
    leaderboard.reset();
    rides.reset();
    checkpoints.forgetHome();
});

// The session can end under us: refused refresh, lost access, sign-out in another tab or app.
watch(
    () => session.isAuthenticated,
    (signedIn) => {
        if (!signedIn) {
            const link = eventRide.value;
            void router.replace({ name: 'login', query: link ? { ...link } : undefined });
        }
    }
);

// A replay wants the map: fold the sheet away on phones.
watch(replaying, (isReplaying) => {
    if (isReplaying && !wide.value) sheetExpanded.value = false;
});
</script>

<template>
    <div class="bg-surface relative h-full overflow-hidden">
        <PeersMap
            ref="mapView"
            :peers="view === 'ride' ? [] : onMap"
            :self-id="selfId"
            :selected-id="selectedId"
            :now="mapNow"
            :map-style="mapStyle"
            :light-preset="lightPreset"
            :insets="insets"
            :hidden="replaying"
            :orientation-locked="orientationLocked"
            :view3d="view3d"
            @select="select"
            @deselect="deselect"
            @group="openGroup"
        >
            <CheckpointsLayer
                v-if="(showCheckpoints || view === 'places') && !replaying"
                :checkpoints="checkpoints.checkpoints"
                :editing-id="placeDraft?.id ?? null"
                @select="openCheckpoint"
            />
            <PlaceDraftLayer
                v-if="view === 'places' && !replaying"
                ref="draftLayer"
                :draft="placeDraft"
                @move="onCrosshair"
            />
            <RideLayer
                v-if="view === 'ride' && !replaying"
                :plan="rides.plan"
                :place="rides.place"
                :dimmed="rides.loading"
                :people="rides.mapPeople"
                :visible-routes="rides.visibleRoutes"
            />
            <EventsLayer
                v-if="events.available && events.enabled && !replaying"
                :events="events.events"
                @ride="openEventRide"
            />
            <ReplayLayer
                v-if="history.playing && history.userId"
                :key="history.playing.session.startAt"
                :user-id="history.userId"
                :user-name="history.userName"
                :session="history.playing.session"
                :track="history.playing.track"
                @close="history.stopReplay()"
            />
        </PeersMap>

        <!-- The point a saved place is set on, in the middle of the part of the map nothing covers. -->
        <div
            v-if="placeDraft && view === 'places'"
            class="pointer-events-none absolute z-[1000] flex items-center justify-center"
            :style="{
                top: `${insets.top}px`,
                right: `${insets.right}px`,
                bottom: `${insets.bottom}px`,
                left: `${insets.left}px`
            }"
        >
            <Icon name="add" :size="32" class="text-primary" />
        </div>

        <div
            v-if="view !== 'ride' || wide"
            class="absolute top-3 z-[1000] flex items-center gap-2"
            :class="wide ? 'left-[404px]' : 'left-4'"
        >
            <StatusPill :status="peers.status" />
            <ViewersStack :viewers="peers.viewers" :self-id="selfId" />
        </div>

        <div v-if="view === 'ride' && !wide" class="absolute top-3 right-3 left-3 z-[1000] flex items-center gap-2.5">
            <IconButton
                icon="arrowBack"
                label="Back to Travel"
                class="bg-surface-container-high shadow-level-2 size-12"
                @click="showTravel"
            />
            <h2
                class="bg-surface-container-high shadow-level-2 type-title-sm flex min-w-0 items-center gap-2 rounded-full px-4 py-2.5 font-bold"
            >
                <Icon name="directionsCar" :size="18" class="text-primary" /><span class="truncate"
                    >Group Ride Planner</span
                >
            </h2>
        </div>

        <div v-if="view !== 'ride' || wide" class="absolute top-3 right-3 z-[1001] flex flex-col items-end gap-3">
            <AppSwitcher current="tracker" />
            <PopoverMenu v-model="accountMenu">
                <template #trigger>
                    <button
                        class="bg-surface-container-high shadow-level-1 flex size-12 items-center justify-center rounded-full"
                        :aria-label="`Account: ${session.username}`"
                        :title="session.username"
                        @click="accountMenu = !accountMenu"
                    >
                        <UserAvatar :user-id="selfId" :name="session.username || '?'" :size="40" />
                    </button>
                </template>
                <div class="flex items-center gap-3 px-4 pt-2 pb-3">
                    <UserAvatar :user-id="selfId" :name="session.username || '?'" :size="40" />
                    <div class="min-w-0">
                        <p class="type-title-sm truncate">{{ session.username }}</p>
                        <p class="type-body-sm text-on-surface-variant">Legacy account</p>
                    </div>
                </div>
                <div class="bg-outline-variant mx-3 mb-2 h-px" />
                <MenuItem icon="person" label="Manage profile" @click="openProfile" />
                <MenuItem icon="palette" label="Appearance" @click="openAppearance" />
                <MenuItem icon="api" label="API tokens" @click="openApiTokens" />
                <MenuItem icon="menuBook" label="API documentation" @click="openDocs" />
                <div class="bg-outline-variant mx-3 my-2 h-px" />
                <MenuItem icon="logout" label="Sign out" @click="signOut" />
            </PopoverMenu>

            <MapControlGroup>
                <PopoverMenu v-model="styleMenu">
                    <template #trigger>
                        <MapControlButton icon="layers" label="Layers" @click="styleMenu = !styleMenu" />
                    </template>
                    <div class="min-w-[220px] px-2">
                        <SegmentedControl
                            kind="map-style"
                            label="Map style"
                            dense
                            raised
                            :options="mapStyleOptions"
                            :value="mapStyle"
                            @select="chooseStyle"
                        />
                    </div>
                    <div class="bg-outline-variant mx-3 my-2 h-px" />
                    <p class="type-body-sm text-on-surface-variant px-4 pb-2">
                        Map lighting &middot; Auto follows the time of day
                    </p>
                    <div class="px-4 pb-4">
                        <MapVariantPicker />
                    </div>
                    <div class="bg-outline-variant mx-3 mb-2 h-px" />
                    <div class="space-y-1 px-2">
                        <MenuItem
                            class="rounded-full"
                            icon="explore"
                            label="Lock orientation"
                            :checked="orientationLocked"
                            @click="toggleOrientationLock"
                        />
                        <MenuItem
                            class="rounded-full"
                            icon="view3d"
                            label="3D view"
                            :checked="view3d"
                            @click="toggleView3d"
                        />
                        <MenuItem
                            class="rounded-full"
                            v-if="events.available"
                            icon="event"
                            label="Events"
                            :checked="events.enabled"
                            @click="events.setEnabled(!events.enabled)"
                        />
                        <MenuItem
                            class="rounded-full"
                            icon="place"
                            label="Saved places"
                            :checked="showCheckpoints"
                            @click="toggleCheckpoints"
                        />
                    </div>
                </PopoverMenu>
                <MapControlButton
                    v-if="view !== 'ride'"
                    icon="fitAll"
                    label="Show everyone"
                    @click="mapView?.fitEveryone()"
                />
            </MapControlGroup>
            <!-- Only when the map can be turned and no longer faces north. -->
            <MapControlGroup v-if="!orientationLocked && mapView?.turned">
                <MapControlButton icon="explore" label="Reset north" @click="mapView?.resetNorth()" />
            </MapControlGroup>
        </div>

        <!-- Bottom right, clear of the Mapbox attribution: under the zoom buttons on wide screens, above the sheet on phones. -->
        <div
            v-if="view !== 'ride' || wide"
            class="duration-medium absolute right-3 z-[1000] flex flex-col items-end gap-3 transition-[bottom]"
            :class="wide ? 'bottom-8' : undefined"
            :style="wide ? undefined : { bottom: `${sheetHeight + 12}px` }"
        >
            <MapControlGroup v-if="wide">
                <MapControlButton icon="add" label="Zoom in" @click="mapView?.zoomBy(1)" />
                <MapControlButton icon="remove" label="Zoom out" @click="mapView?.zoomBy(-1)" />
            </MapControlGroup>
            <MapControlGroup v-if="self && hasPosition(self)">
                <MapControlButton
                    :icon="mapView?.following === selfId ? 'myLocation' : 'locationSearching'"
                    label="My location"
                    @click="recenterOnSelf"
                />
            </MapControlGroup>
        </div>

        <PeopleSheet
            v-model:expanded="sheetExpanded"
            :wide="wide"
            v-model:full="rideSheetFull"
            :planner="view === 'ride' && !wide"
            :full-height="view === 'ride' ? rideFullHeight : undefined"
            :collapsed-height="collapsedHeight"
            :expanded-height="expandedHeight"
        >
            <template #header>
                <template v-if="view === 'ride'">
                    <IconButton icon="arrowBack" label="Back to Travel" class="-ml-2" @click="showTravel" />
                    <h2 class="type-title-md ml-1.5 flex min-w-0 items-center gap-2 font-bold">
                        <Icon name="directionsCar" :size="18" class="text-primary" />
                        <span class="truncate">Group Ride Planner</span>
                    </h2>
                </template>
                <template
                    v-else-if="
                        view === 'people' || view === 'travel' || view === 'places' || (view === 'person' && !selected)
                    "
                >
                    <template v-if="view === 'travel'">
                        <h2 class="type-title-md font-bold">Travel</h2>
                    </template>
                    <template v-else-if="view === 'places'">
                        <h2 class="type-title-md font-bold">Checkpoints</h2>
                    </template>
                    <template v-else>
                        <h2 class="type-title-md font-bold">People</h2>
                        <span
                            class="bg-secondary-container text-on-secondary-container type-label-md ml-2 rounded-full px-2 py-0.5 font-bold"
                            >{{ people.length }}</span
                        >
                    </template>
                    <!-- Switches the panel between the people list and the travel leaderboard. -->
                    <span
                        class="bg-surface-container-high ml-auto flex rounded-full p-1"
                        role="tablist"
                        aria-label="Panel"
                        @keydown="onTabKey"
                    >
                        <button
                            v-for="option in TAB_OPTIONS"
                            :key="option.id"
                            class="flex h-11 w-12 items-center justify-center rounded-full transition-colors"
                            :class="
                                tabActive(option.id)
                                    ? 'primary-action'
                                    : 'text-on-surface-variant hover:bg-on-surface/6'
                            "
                            role="tab"
                            :id="`panel-tab-${option.id}`"
                            aria-controls="panel-tabpanel"
                            :aria-selected="tabActive(option.id)"
                            :tabindex="tabActive(option.id) ? 0 : -1"
                            :aria-label="option.label"
                            :title="option.label"
                            :data-view="option.id"
                            @click="
                                option.id === 'travel'
                                    ? showTravel()
                                    : option.id === 'places'
                                      ? showPlaces()
                                      : showPeople()
                            "
                        >
                            <Icon :name="option.icon" :size="20" />
                        </button>
                    </span>
                </template>
                <div v-else-if="view === 'group'" class="flex w-full min-w-0 items-center gap-3">
                    <IconButton icon="arrowBack" label="All people" class="-ml-2" @click="back" />
                    <h2 id="group-panel-heading" class="type-title-md truncate font-bold">Group</h2>
                    <span
                        class="bg-secondary-container text-on-secondary-container type-label-md rounded-full px-2 py-0.5 font-bold"
                        >{{ listedPeople.length }}</span
                    >
                    <IconButton
                        icon="zoomIn"
                        label="Zoom to people"
                        :icon-size="20"
                        :disabled="!listedPeople.some(hasPosition)"
                        class="ml-auto"
                        @click="mapView?.zoomToGroup(groupIds ?? [])"
                    />
                </div>
                <template v-else>
                    <IconButton
                        icon="arrowBack"
                        :label="view === 'history' ? 'Back' : groupIds ? 'Group' : 'All people'"
                        class="-ml-2"
                        @click="view === 'history' ? closeHistory() : back()"
                    />
                    <div v-if="view === 'history'" class="ml-1.5 min-w-0">
                        <h2 class="type-title-md leading-tight font-bold">Location history</h2>
                        <p class="type-body-sm text-on-surface-variant truncate">{{ history.userName }}</p>
                    </div>
                    <h2 v-else class="type-title-md ml-1.5">{{ groupIds ? 'Group' : 'All people' }}</h2>
                </template>
            </template>

            <div
                id="panel-tabpanel"
                class="contents"
                :role="
                    view === 'group'
                        ? 'region'
                        : view === 'history' || view === 'ride' || selected
                          ? undefined
                          : 'tabpanel'
                "
                :aria-labelledby="
                    view === 'group'
                        ? 'group-panel-heading'
                        : view === 'history' || view === 'ride' || selected
                          ? undefined
                          : `panel-tab-${tabActive('travel') ? 'travel' : tabActive('places') ? 'places' : 'people'}`
                "
            >
                <LocationHistory v-if="view === 'history'" />
                <RidePlanner v-else-if="view === 'ride'" :calendar-link="eventRide" :sidebar="wide" />
                <TravelLeaderboard
                    v-else-if="view === 'travel'"
                    :self-id="selfId"
                    @history="openEntryHistory"
                    @plan="showRide"
                />
                <PlacesPanel
                    v-else-if="view === 'places'"
                    :cursor="crosshair"
                    :request="requestedCheckpoint"
                    @handled="requestedCheckpoint = null"
                    @draft="placeDraft = $event"
                    @goto="(lat, lng) => draftLayer?.goto(lat, lng)"
                />
                <PersonDetail
                    v-else-if="view === 'person' && selected"
                    :key="selected.id"
                    :peer="selected"
                    :self="selected.id === selfId"
                    :now="now"
                    :viewer="selfPosition"
                    @history="openHistory"
                />
                <div v-else class="px-3 pb-4" :class="{ 'border-outline-variant border-t pt-2': view === 'group' }">
                    <div v-if="!peers.loaded" class="text-primary flex justify-center p-6"><Spinner :size="28" /></div>
                    <p
                        v-else-if="listedPeople.length === 0"
                        class="type-body-md text-on-surface-variant p-4 text-center"
                    >
                        {{ groupIds ? 'Nobody in this group is on the map.' : 'Nobody is sharing yet.' }}
                    </p>
                    <div v-else class="space-y-1">
                        <PersonRow
                            v-for="peer in listedPeople"
                            :key="peer.id"
                            :peer="peer"
                            :self="peer.id === selfId"
                            :selected="peer.id === selectedId"
                            :show-speed="view === 'group'"
                            :now="now"
                            @select="select(peer.id)"
                        />
                    </div>
                </div>
            </div>
        </PeopleSheet>

        <AppearanceDialog v-model="appearanceOpen" />
        <ApiTokensDialog v-if="apiTokensOpen" @close="apiTokensOpen = false" />
        <ScreensaverOverlay v-if="screensaverActive" @wake="wakeFromScreensaver" />
    </div>
</template>
