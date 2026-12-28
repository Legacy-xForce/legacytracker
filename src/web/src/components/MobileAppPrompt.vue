<script setup lang="ts">
import { ref } from 'vue';
import Dialog from './ui/Dialog.vue';
import Icon from './ui/Icon.vue';

const DISMISSED_KEY = 'legacytracker.mobile-app-prompt-dismissed';
const ANDROID_PACKAGE = 'com.legacy.legacytracker';
// Matches the launch-only registration in AndroidManifest.xml and Info.plist.
const APP_SCHEME = 'com.legacy.legacytracker.open';
const ANDROID_INSTALL_URL = 'https://github.com/Legacy-xForce/legacytracker/releases/latest';
const IOS_INSTALL_URL = 'https://github.com/Legacy-xForce/legacytracker#install';

const { userAgent, maxTouchPoints } = navigator;
const android = /Android/i.test(userAgent);
// iPadOS Safari can identify itself as a Mac when showing desktop sites.
const ios = /iPhone|iPad|iPod/i.test(userAgent) || (/Macintosh/i.test(userAgent) && maxTouchPoints > 1);
const installUrl = android ? ANDROID_INSTALL_URL : IOS_INSTALL_URL;
const appUrl = android
    ? `intent://app#Intent;scheme=${APP_SCHEME};package=${ANDROID_PACKAGE};S.browser_fallback_url=${encodeURIComponent(installUrl)};end`
    : `${APP_SCHEME}://app`;

function wasDismissed(): boolean {
    try {
        return sessionStorage.getItem(DISMISSED_KEY) === '1';
    } catch {
        return false;
    }
}

const visible = ref((android || ios) && !wasDismissed());

function dismiss() {
    visible.value = false;
    try {
        sessionStorage.setItem(DISMISSED_KEY, '1');
    } catch {
        // The popup still closes when site storage is blocked.
    }
}
</script>

<template>
    <Dialog v-if="visible" centered labelledby="mobile-app-title" describedby="mobile-app-body" @close="dismiss">
        <div class="flex flex-col items-center p-6 text-center sm:p-8">
            <span
                class="bg-primary-container text-on-primary-container mb-5 flex size-16 items-center justify-center rounded-full"
            >
                <Icon name="mobile" :size="32" />
            </span>
            <h2 id="mobile-app-title" class="type-title-lg font-bold">Use the Legacy Tracker app</h2>
            <p id="mobile-app-body" class="type-body-md text-on-surface-variant mt-3">
                Share your location and see the live map on your phone.
            </p>
            <a
                :href="appUrl"
                class="bg-primary text-on-primary type-label-lg mt-6 flex min-h-12 w-full items-center justify-center rounded-full px-6 py-3 hover:brightness-110"
            >
                Open the app
            </a>
            <a :href="installUrl" class="text-primary type-label-lg flex min-h-12 items-center px-4 hover:underline">
                Install or update the app
            </a>
            <button
                type="button"
                class="text-on-surface-variant hover:bg-on-surface/8 type-label-lg min-h-12 w-full rounded-full px-4"
                data-autofocus
                @click="dismiss"
            >
                Continue on web
            </button>
        </div>
    </Dialog>
</template>
