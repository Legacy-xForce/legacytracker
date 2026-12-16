<script setup lang="ts">
import { computed, onBeforeUnmount, ref, watch } from 'vue';
import ConfirmDialog from '../ui/ConfirmDialog.vue';
import Icon from '../ui/Icon.vue';
import IconButton from '../ui/IconButton.vue';
import Slider from '../ui/Slider.vue';
import Spinner from '../ui/Spinner.vue';
import TextField from '../ui/TextField.vue';
import EmojiPickerDialog from './EmojiPickerDialog.vue';
import { searchPlaces, type PlaceResult } from '../../lib/places';
import { errorMessage } from '../../lib/errors';
import {
    CheckpointError,
    MAX_NAME_LENGTH,
    MAX_RADIUS_M,
    MIN_RADIUS_M,
    useCheckpointsStore,
    type Checkpoint
} from '../../stores/checkpoints';
import type { PlaceDraft } from './PlaceDraftLayer.vue';

const SEARCH_DEBOUNCE_MS = 700;
const DEFAULT_RADIUS_M = 100;

const props = defineProps<{
    /** What is under the crosshair: where a new place starts, and where an edited one moves to. */
    cursor: { latitude: number; longitude: number } | null;
    /** A place picked elsewhere (on the map) that should open in the editor. */
    request?: string | null;
}>();
const emit = defineEmits<{
    /** The place being drawn changed, or null when no editor is open. */
    draft: [draft: PlaceDraft | null];
    goto: [latitude: number, longitude: number];
    /** The requested place was taken up (or does not exist), so the request can be dropped. */
    handled: [];
}>();

const store = useCheckpointsStore();
const query = ref('');
const editing = ref<{ checkpoint: Checkpoint | null } | null>(null);
const name = ref('');
const emoji = ref('');
const pickingEmoji = ref(false);
const radius = ref(DEFAULT_RADIUS_M);
const point = ref({ latitude: 0, longitude: 0 });
const nameError = ref<string | null>(null);
const saveError = ref<string | null>(null);
const saving = ref(false);
const pendingDelete = ref<Checkpoint | null>(null);
const deleting = ref(false);
const listError = ref<string | null>(null);
const savingHome = ref(false);

const visible = computed(() => {
    const needle = query.value.trim().toLowerCase();
    return store.checkpoints
        .filter((checkpoint) => !needle || checkpoint.name.toLowerCase().includes(needle))
        .sort((a, b) => a.name.localeCompare(b.name));
});
// Everyone can look at a place; the editor is read-only for ones they can't change.
const readOnly = computed(() => editing.value?.checkpoint != null && !editing.value.checkpoint.canEdit);

function publish() {
    emit(
        'draft',
        editing.value ? { id: editing.value.checkpoint?.id ?? null, ...point.value, radius: radius.value } : null
    );
}

function open(checkpoint: Checkpoint | null) {
    editing.value = { checkpoint };
    name.value = checkpoint?.name ?? '';
    emoji.value = checkpoint?.emoji ?? '';
    pickingEmoji.value = false;
    radius.value = checkpoint?.radius ?? DEFAULT_RADIUS_M;
    point.value = checkpoint
        ? { latitude: checkpoint.latitude, longitude: checkpoint.longitude }
        : (props.cursor ?? { latitude: 0, longitude: 0 });
    nameError.value = null;
    saveError.value = null;
    resetSearch();
    searchQuery.value = '';
    results.value = [];
    publish();
    if (checkpoint) emit('goto', checkpoint.latitude, checkpoint.longitude);
}

function close() {
    resetSearch();
    editing.value = null;
    publish();
}

// The point is whatever is under the crosshair, unless the viewer may not change this place.
watch(
    () => props.cursor,
    (cursor) => {
        if (!editing.value || readOnly.value || !cursor) return;
        point.value = { latitude: cursor.latitude, longitude: cursor.longitude };
        publish();
    }
);
watch(radius, publish);

async function save() {
    const current = editing.value;
    if (!current) return;
    const trimmed = name.value.trim().replace(/\s+/g, ' ');
    if (!trimmed) {
        nameError.value = 'Give the checkpoint a name.';
        return;
    }
    nameError.value = null;
    saveError.value = null;
    saving.value = true;
    const input = { name: trimmed, emoji: emoji.value, ...point.value, radius: Math.round(radius.value) };
    try {
        if (current.checkpoint) await store.update(current.checkpoint.id, input);
        else await store.create(input);
        close();
    } catch (error) {
        if (error instanceof CheckpointError && error.nameTaken) nameError.value = error.message;
        else saveError.value = errorMessage(error);
    } finally {
        saving.value = false;
    }
}

/** Makes `checkpoint` the viewer's home (or, when it already is, clears it). The ride planner starts from it. */
async function toggleHome(checkpoint: Checkpoint) {
    if (savingHome.value) return;
    savingHome.value = true;
    listError.value = null;
    try {
        await store.setHome(store.homeId === checkpoint.id ? null : checkpoint.id);
    } catch (error) {
        listError.value = errorMessage(error);
    } finally {
        savingHome.value = false;
    }
}

async function confirmDelete() {
    const target = pendingDelete.value;
    if (!target) return;
    deleting.value = true;
    listError.value = null;
    try {
        await store.remove(target.id);
    } catch (error) {
        listError.value = errorMessage(error);
    } finally {
        deleting.value = false;
        pendingDelete.value = null;
    }
}

// Search for a street or place and the crosshair jumps there.
const searchQuery = ref('');
const results = ref<PlaceResult[]>([]);
const searching = ref(false);
const searchError = ref<string | null>(null);
let debounce: ReturnType<typeof setTimeout> | undefined;
// A lookup that started before the query changed (or the editor closed) must not land.
let searchGeneration = 0;

function resetSearch() {
    clearTimeout(debounce);
    searchGeneration++;
    searching.value = false;
    searchError.value = null;
}

function onSearchInput() {
    clearTimeout(debounce);
    const mine = ++searchGeneration;
    const value = searchQuery.value.trim();
    if (value.length < 3) {
        results.value = [];
        searchError.value = null;
        searching.value = false;
        return;
    }
    debounce = setTimeout(async () => {
        searching.value = true;
        searchError.value = null;
        try {
            const found = await searchPlaces(value);
            if (mine !== searchGeneration || searchQuery.value.trim() !== value) return;
            results.value = found;
            searchError.value = found.length === 0 ? 'No places found.' : null;
        } catch {
            if (mine !== searchGeneration) return;
            searchError.value = 'Search is unavailable.';
        } finally {
            if (mine === searchGeneration) searching.value = false;
        }
    }, SEARCH_DEBOUNCE_MS);
}

function pick(place: PlaceResult) {
    results.value = [];
    searchQuery.value = '';
    point.value = { latitude: place.latitude, longitude: place.longitude };
    publish();
    emit('goto', place.latitude, place.longitude);
}

// A place tapped on the map opens at once; if the list is still loading it opens as soon as it has.
watch(
    () => [props.request, store.checkpoints] as const,
    ([id]) => {
        if (!id) return;
        const target = store.checkpoints.find((checkpoint) => checkpoint.id === id);
        if (target) open(target);
        if (target || store.loaded) emit('handled');
    },
    { immediate: true }
);

onBeforeUnmount(() => {
    clearTimeout(debounce);
    // Leaving the tab with an editor open must not leave its circle on the map.
    if (editing.value) emit('draft', null);
});
</script>

<template>
    <div class="px-3 pb-4">
        <div v-if="editing" class="space-y-3 px-1" data-place-editor>
            <div class="flex items-center gap-1">
                <IconButton icon="arrowBack" label="Back to places" class="-ml-2" @click="close" />
                <h3 class="type-title-md">
                    {{ !editing.checkpoint ? 'New checkpoint' : readOnly ? 'Checkpoint' : 'Edit checkpoint' }}
                </h3>
            </div>

            <template v-if="!readOnly">
                <TextField
                    v-model="searchQuery"
                    label="Search a street or place"
                    icon="search"
                    type="search"
                    autocomplete="off"
                    @input="onSearchInput"
                >
                    <template #suffix><Spinner v-if="searching" :size="18" class="text-primary mr-4" /></template>
                </TextField>
                <p v-if="searchError" class="type-body-sm text-on-surface-variant px-2">{{ searchError }}</p>
                <ul v-if="results.length" class="bg-surface-container-high overflow-hidden rounded-lg">
                    <li v-for="place in results" :key="`${place.latitude},${place.longitude}`">
                        <button
                            class="hover:bg-on-surface/6 type-body-md flex w-full items-center gap-3 px-4 py-2.5 text-left"
                            @click="pick(place)"
                        >
                            <Icon name="place" :size="20" />
                            <span class="line-clamp-2">{{ place.label }}</span>
                        </button>
                    </li>
                </ul>
                <p class="type-body-sm text-on-surface-variant px-2">Move the map to put the crosshair on the spot.</p>
            </template>

            <div class="flex items-center gap-2">
                <button
                    class="bg-surface-container-high hover:bg-surface-container-highest flex size-14 shrink-0 items-center justify-center rounded-lg disabled:opacity-60"
                    :aria-label="emoji ? `Change emoji, currently ${emoji}` : 'Choose an emoji'"
                    :title="emoji ? 'Change emoji' : 'Choose an emoji'"
                    :disabled="readOnly"
                    data-emoji-trigger
                    @click="pickingEmoji = true"
                >
                    <span v-if="emoji" class="text-2xl leading-none">{{ emoji }}</span>
                    <Icon v-else name="addReaction" class="text-on-surface-variant" />
                </button>
                <TextField
                    v-model="name"
                    label="Name"
                    icon="place"
                    :maxlength="MAX_NAME_LENGTH"
                    :disabled="readOnly"
                    name="checkpoint-name"
                    class="flex-1"
                    @input="nameError = null"
                />
            </div>
            <p v-if="nameError" class="type-body-sm text-error px-2" data-name-error>{{ nameError }}</p>

            <label class="type-label-lg block px-2">
                Radius: {{ Math.round(radius) }} m
                <Slider
                    v-model="radius"
                    :min="MIN_RADIUS_M"
                    :max="MAX_RADIUS_M"
                    :disabled="readOnly"
                    :value-label="`${Math.round(radius)} m`"
                    label="Radius in metres"
                    class="mt-1"
                />
            </label>

            <p v-if="saveError" class="type-body-sm text-error px-2">{{ saveError }}</p>
            <button
                v-if="!readOnly"
                class="bg-primary text-on-primary type-label-lg flex h-12 w-full items-center justify-center rounded-full disabled:opacity-60"
                :disabled="saving"
                data-save
                @click="save"
            >
                <Spinner v-if="saving" :size="20" />
                <template v-else>Save</template>
            </button>
        </div>

        <template v-else>
            <TextField v-model="query" label="Search checkpoints" icon="search" type="search" class="mb-3" />
            <button
                class="bg-primary-container text-on-primary-container type-label-lg mb-3 flex h-12 w-full items-center justify-center gap-2 rounded-full"
                data-add
                @click="open(null)"
            >
                <Icon name="add" :size="20" /> Add checkpoint
            </button>
            <p v-if="listError" class="type-body-sm text-error px-2 pb-2">{{ listError }}</p>
            <div v-if="!store.loaded" class="text-primary flex justify-center p-6"><Spinner :size="28" /></div>
            <p
                v-else-if="store.error && store.checkpoints.length === 0"
                class="type-body-md text-on-surface-variant p-4 text-center"
            >
                Couldn't load the checkpoints.
            </p>
            <p v-else-if="visible.length === 0" class="type-body-md text-on-surface-variant p-4 text-center">
                {{
                    store.checkpoints.length === 0
                        ? 'No checkpoints yet. Add one to see its name instead of the street when someone is there.'
                        : 'No checkpoints match your search.'
                }}
            </p>
            <ul v-else class="space-y-1">
                <li
                    v-for="checkpoint in visible"
                    :key="checkpoint.id"
                    class="hover:bg-on-surface/6 flex items-center gap-1 rounded-lg pr-1"
                    data-checkpoint
                >
                    <button
                        class="flex min-w-0 flex-1 items-center gap-3 px-3 py-2.5 text-left"
                        @click="open(checkpoint)"
                    >
                        <span class="flex size-6 shrink-0 items-center justify-center">
                            <span v-if="checkpoint.emoji" class="text-xl leading-none">{{ checkpoint.emoji }}</span>
                            <Icon v-else name="place" class="text-primary" :size="20" />
                        </span>
                        <span class="min-w-0">
                            <span class="type-title-sm block truncate">{{ checkpoint.name }}</span>
                            <span class="type-body-sm text-on-surface-variant block"
                                >{{ checkpoint.radius }} m radius</span
                            >
                        </span>
                    </button>
                    <IconButton
                        :icon="store.homeId === checkpoint.id ? 'homeFill' : 'home'"
                        :label="store.homeId === checkpoint.id ? 'Remove as my home' : 'Set as my home'"
                        :icon-size="22"
                        :variant="store.homeId === checkpoint.id ? 'primary' : 'muted'"
                        :aria-pressed="store.homeId === checkpoint.id"
                        :disabled="savingHome"
                        data-home
                        @click="toggleHome(checkpoint)"
                    />
                    <IconButton
                        v-if="checkpoint.canEdit"
                        icon="trash"
                        label="Delete"
                        :icon-size="22"
                        data-delete
                        @click="pendingDelete = checkpoint"
                    />
                </li>
            </ul>
        </template>

        <EmojiPickerDialog v-if="pickingEmoji" :emoji="emoji" @select="emoji = $event" @close="pickingEmoji = false" />

        <ConfirmDialog
            v-if="pendingDelete"
            title="Delete checkpoint?"
            :message="`“${pendingDelete.name}” will be removed for everyone. Locations inside it go back to showing the street name.`"
            confirm-label="Delete"
            :busy="deleting"
            @confirm="confirmDelete"
            @cancel="pendingDelete = null"
        />
    </div>
</template>
