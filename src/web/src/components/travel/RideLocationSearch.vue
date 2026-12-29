<script setup lang="ts">
import { ref } from 'vue';
import { searchPlaces, type PlaceResult } from '../../lib/places';

const emit = defineEmits<{ pick: [PlaceResult] }>();
const query = ref('');
const results = ref<PlaceResult[]>([]);
const busy = ref(false);
const message = ref('');

async function search() {
    if (busy.value || query.value.trim().length < 3) return;
    busy.value = true;
    results.value = [];
    message.value = '';
    try {
        results.value = await searchPlaces(query.value.trim());
        if (!results.value.length) message.value = 'No matching places.';
    } catch {
        message.value = 'Search failed. Try again.';
    } finally {
        busy.value = false;
    }
}

function pick(point: PlaceResult) {
    emit('pick', point);
    results.value = [];
}
</script>

<template>
    <details class="type-body-sm">
        <summary class="text-primary cursor-pointer py-2">Search for a location</summary>
        <form class="flex items-center gap-2" @submit.prevent="search">
            <input
                v-model="query"
                aria-label="Address or place"
                placeholder="Address or place"
                class="bg-surface-container-high min-w-0 flex-1 rounded-lg px-3 py-2"
            />
            <button type="submit" class="text-primary p-2" :disabled="busy || query.trim().length < 3">Search</button>
        </form>
        <p v-if="busy || message" role="status">{{ busy ? 'Searching…' : message }}</p>
        <ul v-if="results.length" class="space-y-1">
            <li v-for="(point, index) in results" :key="index">
                <button
                    type="button"
                    class="hover:bg-on-surface/8 w-full rounded-lg p-2 text-left"
                    @click="pick(point)"
                >
                    {{ point.label }}
                </button>
            </li>
        </ul>
    </details>
</template>
