<script setup lang="ts">
import { computed, onMounted } from 'vue';
import { useRoute, useRouter } from 'vue-router';
import { calendarRideLink } from '../lib/calendar-ride';

const route = useRoute();
const router = useRouter();
const link = computed(() => calendarRideLink(route.query));
const { userAgent, maxTouchPoints } = navigator;
const android = /Android/i.test(userAgent);
const ios = /iPhone|iPad|iPod/i.test(userAgent) || (/Macintosh/i.test(userAgent) && maxTouchPoints > 1);
const mobile = android || ios;
const web = computed(() => (link.value ? { name: 'map', query: { ...link.value } } : { name: 'map' }));
const appUrl = computed(() => {
    if (!link.value) return '';
    const query = new URLSearchParams({ ...link.value });
    const target = `app/ride?${query}`;
    const scheme = 'com.legacy.legacytracker.open';
    const fallback = new URL(
        router.resolve({ name: 'ride-link', query: { ...link.value, stay: '1' } }).href,
        window.location.origin
    );
    return android
        ? `intent://${target}#Intent;scheme=${scheme};package=com.legacy.legacytracker;S.browser_fallback_url=${encodeURIComponent(fallback.href)};end`
        : `${scheme}://${target}`;
});

onMounted(() => {
    if (!link.value) return;
    if (!mobile) {
        void router.replace(web.value);
        return;
    }
    if (route.query.stay !== '1') window.location.assign(appUrl.value);
});
</script>

<template>
    <main class="flex min-h-full items-center justify-center p-6">
        <section class="bg-surface-container w-full max-w-sm space-y-4 rounded-xl p-6 text-center">
            <h1 class="type-title-lg font-bold">{{ link?.leg === 'return' ? 'Plan ride home' : 'Plan ride there' }}</h1>
            <template v-if="link">
                <a
                    v-if="mobile"
                    :href="appUrl"
                    class="bg-primary text-on-primary type-label-lg flex min-h-12 items-center justify-center rounded-full px-5"
                >
                    Open in Tracker
                </a>
                <RouterLink :to="web" class="text-primary type-label-lg flex min-h-12 items-center justify-center">
                    Continue on web
                </RouterLink>
            </template>
            <p v-else>This ride link is invalid.</p>
        </section>
    </main>
</template>
