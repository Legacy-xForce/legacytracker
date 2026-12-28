<script setup lang="ts">
import { useRoute } from 'vue-router';
import MobileAppPrompt from './components/MobileAppPrompt.vue';
import ToastHost from './components/ui/ToastHost.vue';

const route = useRoute();
</script>

<template>
    <RouterView />
    <MobileAppPrompt v-if="route.name && route.name !== 'callback'" />
    <ToastHost />
</template>
