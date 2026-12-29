<script setup lang="ts">
import { computed, ref } from 'vue';
import UserAvatar from '../UserAvatar.vue';
import Icon from '../ui/Icon.vue';
import { EVENT_FALLBACK_COLOR, eventUrl, timing, type CalendarEvent } from '../../lib/events';
import { isCalendarEventId, type CalendarRideLeg } from '../../lib/calendar-ride';
import { directionsToUrl, directionsUrl } from '../../lib/navigation';

const props = defineProps<{ event: CalendarEvent; now: number }>();
const emit = defineEmits<{ ride: [leg: CalendarRideLeg] }>();

// Open by default, as before, but the long list can be folded away.
const attendeesOpen = ref(true);
const directionsHref = computed(() => {
    const point = props.event.point;
    if (point) return directionsUrl(point[0], point[1]);
    return props.event.location ? directionsToUrl(props.event.location) : null;
});
const canRide = computed(() => isCalendarEventId(props.event.id));
</script>

<template>
    <!-- Name, when it starts (or ends, once running) and who is coming, like the app's sheet. -->
    <div class="w-64">
        <div class="flex items-center gap-2.5">
            <span class="size-3.5 shrink-0 rounded" :style="{ background: event.color ?? EVENT_FALLBACK_COLOR }" />
            <h3 class="type-title-md font-semibold">{{ event.title }}</h3>
        </div>
        <p class="type-title-sm mt-2">{{ timing(event, now) }}</p>
        <p v-if="event.location" class="type-body-md text-on-surface-variant mt-1">{{ event.location }}</p>

        <p v-if="event.attendees.length === 0" class="type-label-lg mt-4">Nobody yet</p>
        <template v-else>
            <button
                type="button"
                class="type-label-lg hover:bg-on-surface/6 mt-4 flex w-full items-center justify-between rounded-sm py-1 text-left"
                :aria-expanded="attendeesOpen"
                @click="attendeesOpen = !attendeesOpen"
            >
                <span>{{ event.attendees.length }} going</span>
                <Icon
                    name="keyboardArrowDown"
                    :size="20"
                    class="transition-transform"
                    :class="{ 'rotate-180': attendeesOpen }"
                />
            </button>
            <ul v-if="attendeesOpen" class="mt-2 flex flex-wrap gap-1.5">
                <li
                    v-for="person in event.attendees"
                    :key="person.id"
                    class="bg-surface-container-highest type-label-md flex max-w-full min-w-0 items-center gap-1.5 rounded-full py-0.5 pr-2.5 pl-0.5"
                >
                    <UserAvatar :user-id="person.id" :name="person.name" :picture-url="person.pictureUrl" :size="22" />
                    <span class="truncate">{{ person.name }}</span>
                </li>
            </ul>
        </template>

        <div class="mt-4 space-y-2">
            <a
                v-if="directionsHref"
                :href="directionsHref"
                target="_blank"
                rel="noopener noreferrer"
                class="bg-primary text-on-primary type-label-lg flex h-[52px] w-full items-center justify-center gap-2 rounded-lg font-semibold transition hover:brightness-110"
            >
                <Icon name="directions" :size="18" />
                Go
            </a>
            <div v-if="canRide" class="grid grid-cols-2 gap-2">
                <button
                    type="button"
                    data-ride-leg="outbound"
                    class="bg-secondary-container text-on-secondary-container type-label-lg flex h-[52px] items-center justify-center gap-1.5 rounded-lg px-2 font-semibold whitespace-nowrap transition hover:brightness-110"
                    @click="emit('ride', 'outbound')"
                >
                    <Icon name="directionsCar" :size="18" />
                    Ride there
                </button>
                <button
                    type="button"
                    data-ride-leg="return"
                    class="bg-secondary-container text-on-secondary-container type-label-lg flex h-[52px] items-center justify-center gap-1.5 rounded-lg px-2 font-semibold whitespace-nowrap transition hover:brightness-110"
                    @click="emit('ride', 'return')"
                >
                    <Icon name="directionsCar" :size="18" />
                    Ride home
                </button>
            </div>
            <a
                :href="eventUrl(event)"
                target="_blank"
                rel="noopener noreferrer"
                class="bg-secondary-container text-on-secondary-container type-label-lg flex h-[52px] w-full items-center justify-center gap-2 rounded-lg font-semibold transition hover:brightness-110"
            >
                <Icon name="openInNew" :size="18" />
                Open in Legacy Calendar
            </a>
        </div>
    </div>
</template>
