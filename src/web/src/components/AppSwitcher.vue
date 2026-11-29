<script setup lang="ts">
import { computed, onBeforeUnmount, onMounted, ref } from 'vue';

type AppId = 'calendar' | 'tracker' | 'auth' | 'casino';

const props = defineProps<{ current: AppId }>();

const apps: { id: AppId; name: string; url: string; repo: string }[] = [
    {
        id: 'calendar',
        name: 'Calendar',
        url: 'https://calendar.legacy-group.tech',
        repo: 'https://github.com/Legacy-xForce/legacy-calendar'
    },
    {
        id: 'tracker',
        name: 'Tracker',
        url: 'https://tracker.legacy-group.tech',
        repo: 'https://github.com/Legacy-xForce/legacytracker'
    },
    {
        id: 'auth',
        name: 'Auth',
        url: 'https://auth.legacy-group.tech',
        repo: 'https://github.com/Legacy-xForce/legacy-auth'
    },
    {
        id: 'casino',
        name: 'Casino',
        url: 'https://casino.legacy-group.tech',
        repo: 'https://github.com/Legacy-xForce/legacy-casino'
    }
];

// The app we are in stays on the current origin, so local builds don't jump to production.
const appLinks = computed(() =>
    apps.map((app) => ({ ...app, url: app.id === props.current ? window.location.origin : app.url }))
);
const GITHUB_PATH =
    'M12 .5C5.73.5.5 5.73.5 12c0 5.08 3.29 9.39 7.86 10.91.58.11.79-.25.79-.56 0-.28-.01-1.01-.02-1.98-3.2.7-3.88-1.54-3.88-1.54-.52-1.33-1.28-1.68-1.28-1.68-1.05-.72.08-.71.08-.71 1.16.08 1.77 1.19 1.77 1.19 1.03 1.77 2.7 1.26 3.36.96.1-.75.4-1.26.73-1.55-2.55-.29-5.23-1.28-5.23-5.69 0-1.26.45-2.29 1.19-3.1-.12-.29-.52-1.46.11-3.05 0 0 .97-.31 3.18 1.18a11 11 0 0 1 5.79 0c2.2-1.49 3.17-1.18 3.17-1.18.63 1.59.23 2.76.12 3.05.74.81 1.18 1.84 1.18 3.1 0 4.42-2.68 5.39-5.24 5.68.41.36.78 1.06.78 2.14 0 1.55-.01 2.8-.01 3.18 0 .31.21.68.8.56A11.51 11.51 0 0 0 23.5 12C23.5 5.73 18.27.5 12 .5Z';

const open = ref(false);
const root = ref<HTMLElement | null>(null);

function onPointerDown(event: PointerEvent) {
    if (open.value && root.value && !root.value.contains(event.target as Node)) open.value = false;
}

function onKeyDown(event: KeyboardEvent) {
    if (!open.value) return;
    if (event.key === 'Escape') {
        open.value = false;
        root.value?.querySelector<HTMLElement>('button')?.focus();
    } else if (event.key === 'Tab') {
        open.value = false;
    }
}

onMounted(() => {
    document.addEventListener('pointerdown', onPointerDown);
    document.addEventListener('keydown', onKeyDown);
});
onBeforeUnmount(() => {
    document.removeEventListener('pointerdown', onPointerDown);
    document.removeEventListener('keydown', onKeyDown);
});
</script>

<template>
    <div ref="root" class="relative">
        <button
            type="button"
            class="bg-surface-container-high shadow-level-1 flex size-12 items-center justify-center rounded-full"
            aria-label="Legacy apps"
            aria-haspopup="menu"
            :aria-expanded="open"
            @click="open = !open"
        >
            <svg viewBox="0 0 18 18" class="size-5" fill="currentColor" aria-hidden="true">
                <circle cx="3" cy="3" r="1.5" />
                <circle cx="9" cy="3" r="1.5" />
                <circle cx="15" cy="3" r="1.5" />
                <circle cx="3" cy="9" r="1.5" />
                <circle cx="9" cy="9" r="1.5" />
                <circle cx="15" cy="9" r="1.5" />
                <circle cx="3" cy="15" r="1.5" />
                <circle cx="9" cy="15" r="1.5" />
                <circle cx="15" cy="15" r="1.5" />
            </svg>
        </button>

        <Transition
            enter-from-class="opacity-0 scale-95"
            leave-to-class="opacity-0 scale-95"
            enter-active-class="transition duration-short ease-standard"
            leave-active-class="transition duration-short ease-standard"
        >
            <div
                v-if="open"
                role="menu"
                aria-label="Legacy Apps"
                class="bg-surface-container-high shadow-level-3 absolute top-[calc(100%+0.5rem)] right-0 z-10 w-80 origin-top-right rounded-xl p-4"
            >
                <p class="type-title-sm m-0 mb-3 px-1">Legacy <span class="text-on-surface-variant">Apps</span></p>
                <div class="grid grid-cols-4 gap-1">
                    <div
                        v-for="app in appLinks"
                        :key="app.id"
                        class="relative flex flex-col items-center gap-2 rounded-xl p-2"
                        :class="app.id === current ? 'bg-surface-container' : 'hover:bg-on-surface/6'"
                    >
                        <a
                            role="menuitem"
                            :href="app.url"
                            :aria-current="app.id === current ? 'page' : undefined"
                            class="flex flex-col items-center gap-2 no-underline"
                        >
                            <span class="relative block size-12">
                                <img
                                    v-if="app.id === 'casino'"
                                    src="/brand/casino.svg"
                                    class="absolute inset-0 size-full"
                                    alt=""
                                    aria-hidden="true"
                                />
                                <template v-else>
                                    <img
                                        :src="`/brand/${app.id}-dark.svg`"
                                        class="app-mark-dark absolute inset-0 size-full"
                                        alt=""
                                        aria-hidden="true"
                                    />
                                    <img
                                        :src="`/brand/${app.id}-light.svg`"
                                        class="app-mark-light absolute inset-0 hidden size-full"
                                        alt=""
                                        aria-hidden="true"
                                    />
                                </template>
                            </span>
                            <span class="type-body-sm text-on-surface text-center leading-tight">{{ app.name }}</span>
                        </a>
                        <a
                            :href="app.repo"
                            :aria-label="`${app.name} source on GitHub`"
                            title="View source on GitHub"
                            target="_blank"
                            rel="noopener noreferrer"
                            class="text-on-surface-variant hover:text-on-surface bg-surface-container-highest absolute right-1 bottom-6 flex size-5 items-center justify-center rounded-full"
                        >
                            <svg viewBox="0 0 24 24" class="size-3" fill="currentColor" aria-hidden="true">
                                <path :d="GITHUB_PATH" />
                            </svg>
                        </a>
                    </div>
                </div>
            </div>
        </Transition>
    </div>
</template>

<style scoped>
.app-mark-light {
    display: none;
}

html[data-theme='catppuccin-latte'] .app-mark-dark {
    display: none;
}

html[data-theme='catppuccin-latte'] .app-mark-light {
    display: block;
}
</style>
