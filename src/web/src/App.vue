<script setup lang="ts">
import { useRoute } from 'vue-router';
import { calendarRideLink } from './lib/calendar-ride';
import MobileAppPrompt from './components/MobileAppPrompt.vue';
import ToastHost from './components/ui/ToastHost.vue';

const route = useRoute();
</script>

<template>
    <RouterView />
    <MobileAppPrompt
        v-if="route.name && route.name !== 'callback' && route.name !== 'ride-link' && !calendarRideLink(route.query)"
    />
    <ToastHost />
</template>
