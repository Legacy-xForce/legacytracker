<script setup lang="ts">
import { computed, onBeforeUnmount, onMounted, ref } from 'vue';

type AppId = 'calendar' | 'tracker' | 'auth';

const props = defineProps<{ current: AppId }>();

const apps: { id: AppId; name: string; url: string }[] = [
    { id: 'calendar', name: 'Legacy Calendar', url: 'https://calendar.legacy-group.tech' },
    { id: 'tracker', name: 'Legacy Tracker', url: 'https://tracker.legacy-group.tech' },
    { id: 'auth', name: 'Legacy Auth', url: 'https://auth.legacy-group.tech' }
];

const repositories: { id: AppId; name: string; url: string }[] = [
    { id: 'calendar', name: 'Legacy Calendar', url: 'https://github.com/Legacy-xForce/legacy-calendar' },
    { id: 'tracker', name: 'Legacy Tracker', url: 'https://github.com/Legacy-xForce/legacytracker' },
    { id: 'auth', name: 'Legacy Auth', url: 'https://github.com/Legacy-xForce/legacy-auth' }
];

// The app we are in stays on the current origin, so local builds don't jump to production.
const appLinks = computed(() =>
    apps.map((app) => ({ ...app, url: app.id === props.current ? window.location.origin : app.url }))
);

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
                aria-label="Legacy apps"
                class="bg-surface-container-high shadow-level-3 absolute top-[calc(100%+0.5rem)] right-0 z-10 w-64 origin-top-right rounded-lg py-2"
            >
                <p class="type-body-sm text-on-surface-variant px-4 pb-1.5">Apps</p>
                <a
                    v-for="app in appLinks"
                    :key="app.id"
                    role="menuitem"
                    :href="app.url"
                    :aria-current="app.id === current ? 'page' : undefined"
                    class="type-body-lg hover:bg-on-surface/6 flex h-11 items-center gap-3 px-4 no-underline"
                    :class="app.id === current ? 'text-primary' : 'text-on-surface'"
                >
                    <span
                        class="size-2 shrink-0 rounded-full"
                        :class="app.id === current ? 'bg-primary' : 'bg-on-surface-variant'"
                        aria-hidden="true"
                    ></span>
                    <span class="flex-1">{{ app.name }}</span>
                    <span v-if="app.id === current" class="type-body-sm text-on-surface-variant">Current</span>
                </a>
                <div class="bg-outline-variant mx-3 my-2 h-px" />
                <p class="type-body-sm text-on-surface-variant px-4 pb-1.5">Source on GitHub</p>
                <a
                    v-for="repo in repositories"
                    :key="repo.id"
                    role="menuitem"
                    :href="repo.url"
                    :aria-label="`${repo.name} source on GitHub`"
                    target="_blank"
                    rel="noopener noreferrer"
                    class="type-body-lg text-on-surface hover:bg-on-surface/6 flex h-11 items-center gap-3 px-4 no-underline"
                >
                    <span class="text-on-surface-variant w-4 shrink-0 text-center text-xs" aria-hidden="true">GH</span>
                    <span class="flex-1">{{ repo.name }}</span>
                    <span class="text-on-surface-variant text-xs" aria-hidden="true">↗</span>
                </a>
            </div>
        </Transition>
    </div>
</template>
