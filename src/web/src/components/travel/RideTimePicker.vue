<script setup lang="ts">
import { computed, ref } from 'vue';
import IconButton from '../ui/IconButton.vue';

const props = defineProps<{ value: number | null }>();
const emit = defineEmits<{ confirm: [number]; cancel: [] }>();
const initial = new Date(props.value ?? Date.now());
const twelveHour = new Intl.DateTimeFormat(undefined, { hour: 'numeric' }).resolvedOptions().hour12 === true;
const hour = ref(initial.getHours());
const minute = ref(initial.getMinutes());
const field = ref<'hour' | 'minute'>('hour');
const manual = ref(false);
const displayHour = computed(() => (twelveHour ? hour.value % 12 || 12 : hour.value));
const pad = (value: number) => String(value).padStart(2, '0');
const dialOptions = computed(() => {
    if (field.value === 'minute') {
        return Array.from({ length: 12 }, (_, index) => ({
            value: index * 5,
            label: pad(index * 5),
            angle: index * 30,
            radius: 40
        }));
    }
    return Array.from({ length: twelveHour ? 12 : 24 }, (_, index) => ({
        value: index,
        label: index === 0 ? (twelveHour ? '12' : '00') : String(index),
        angle: (index % 12) * 30,
        radius: !twelveHour && (index === 0 || index > 12) ? 24 : 40
    }));
});
const active = computed(() => (field.value === 'minute' ? minute.value : twelveHour ? hour.value % 12 : hour.value));
const angle = computed(() => (field.value === 'minute' ? minute.value * 6 : (hour.value % 12) * 30));
const innerHour = computed(() => field.value === 'hour' && !twelveHour && (hour.value === 0 || hour.value > 12));

function setHour(value: number) {
    if (value < 0 || value > (twelveHour ? 12 : 23)) return;
    hour.value = twelveHour ? (hour.value >= 12 ? 12 : 0) + (value % 12) : value;
}

function pick(value: number) {
    if (field.value === 'hour') {
        setHour(value);
        field.value = 'minute';
    } else minute.value = value;
}

function pickDialPoint(event: MouseEvent) {
    const bounds = (event.currentTarget as HTMLElement).getBoundingClientRect();
    const x = event.clientX - bounds.left - bounds.width / 2;
    const y = event.clientY - bounds.top - bounds.height / 2;
    const turns = Math.atan2(x, -y) / (Math.PI * 2);
    if (field.value === 'minute') {
        minute.value = (Math.round(turns * 60) + 60) % 60;
        return;
    }
    const position = (Math.round(turns * 12) + 12) % 12;
    const inner = !twelveHour && Math.hypot(x, y) < bounds.width * 0.32;
    pick(twelveHour ? position : inner ? (position === 0 ? 0 : position + 12) : position || 12);
}

function setFromInput(event: Event, part: 'hour' | 'minute') {
    const value = (event.target as HTMLInputElement).valueAsNumber;
    if (!Number.isInteger(value)) return;
    if (part === 'hour') setHour(value);
    else if (value >= 0 && value <= 59) minute.value = value;
}

function confirm() {
    const now = new Date();
    const departure = new Date(now);
    departure.setHours(hour.value, minute.value, 0, 0);
    if (departure.getTime() < now.getTime() - 60_000) departure.setDate(departure.getDate() + 1);
    emit('confirm', departure.getTime());
}
</script>

<template>
    <form class="mx-auto w-full max-w-sm space-y-4 px-5 pb-5" @submit.prevent="confirm">
        <h2 id="ride-depart-title" class="type-label-lg text-on-surface-variant font-semibold">
            {{ manual ? 'Enter time' : 'Leave at' }}
        </h2>
        <div class="flex items-center justify-center gap-1">
            <template v-for="part in ['hour', 'minute'] as const" :key="part">
                <span v-if="part === 'minute'" class="type-display-sm px-1">:</span>
                <input
                    v-if="manual"
                    type="number"
                    inputmode="numeric"
                    :min="part === 'hour' && twelveHour ? 1 : 0"
                    :max="part === 'minute' ? 59 : twelveHour ? 12 : 23"
                    :value="part === 'hour' ? displayHour : minute"
                    :aria-label="part === 'hour' ? 'Hour' : 'Minute'"
                    required
                    class="bg-surface-container-highest type-headline-sm h-16 w-18 min-w-0 rounded-sm text-center tabular-nums"
                    @input="setFromInput($event, part)"
                />
                <button
                    v-else
                    type="button"
                    class="type-display-sm h-16 w-18 rounded-sm tabular-nums"
                    :class="
                        part === field
                            ? 'bg-primary-container text-on-primary-container'
                            : 'bg-surface-container-highest'
                    "
                    :aria-label="part === 'hour' ? `Hour: ${displayHour}` : `Minute: ${pad(minute)}`"
                    :aria-pressed="field === part"
                    @click="field = part"
                >
                    {{ part === 'hour' ? (twelveHour ? displayHour : pad(displayHour)) : pad(minute) }}
                </button>
            </template>
            <div
                v-if="twelveHour"
                class="border-outline ml-2 flex h-16 flex-col overflow-hidden rounded-sm border"
                role="group"
                aria-label="Time of day"
            >
                <button
                    v-for="(label, period) in ['AM', 'PM']"
                    :key="label"
                    type="button"
                    class="type-label-md flex-1 px-2"
                    :class="
                        Math.floor(hour / 12) === period ? 'bg-secondary-container text-on-secondary-container' : ''
                    "
                    :aria-pressed="Math.floor(hour / 12) === period"
                    @click="hour = (hour % 12) + period * 12"
                >
                    {{ label }}
                </button>
            </div>
        </div>
        <div
            v-if="!manual"
            class="bg-surface-container-highest relative mx-auto aspect-square w-full max-w-64 rounded-full"
            :aria-label="field === 'hour' ? 'Choose an hour' : 'Choose minutes'"
            @click.self="pickDialPoint"
        >
            <span
                class="bg-primary pointer-events-none absolute bottom-1/2 left-1/2 w-0.5 origin-bottom"
                :style="{ height: innerHour ? '24%' : '40%', transform: `translateX(-50%) rotate(${angle}deg)` }"
                aria-hidden="true"
            />
            <span
                class="bg-primary pointer-events-none absolute top-1/2 left-1/2 size-2 -translate-1/2 rounded-full"
                aria-hidden="true"
            />
            <button
                v-for="option in dialOptions"
                :key="option.value"
                type="button"
                class="type-label-lg absolute grid size-9 -translate-1/2 place-items-center rounded-full"
                :class="option.value === active ? 'bg-primary text-on-primary font-bold' : 'hover:bg-on-surface/5'"
                :style="{
                    left: `${50 + Math.sin((option.angle * Math.PI) / 180) * option.radius}%`,
                    top: `${50 - Math.cos((option.angle * Math.PI) / 180) * option.radius}%`
                }"
                :aria-label="`${field === 'hour' ? 'Hour' : 'Minute'} ${option.label}`"
                :aria-pressed="option.value === active"
                :data-time-hour="field === 'hour' ? option.value : undefined"
                :data-time-minute="field === 'minute' ? option.value : undefined"
                @click="pick(option.value)"
            >
                {{ option.label }}
            </button>
        </div>
        <div class="flex items-center gap-3">
            <IconButton
                :icon="manual ? 'schedule' : 'keyboard'"
                :label="manual ? 'Use clock' : 'Enter time with keyboard'"
                @click="manual = !manual"
            />
            <div class="ml-auto flex items-center gap-2">
                <button
                    type="button"
                    class="text-primary type-label-lg min-h-11 rounded-full px-3"
                    @click="emit('cancel')"
                >
                    Cancel
                </button>
                <button type="submit" class="text-primary type-label-lg min-h-11 rounded-full px-3" data-close-depart>
                    OK
                </button>
            </div>
        </div>
    </form>
</template>
