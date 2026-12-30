<script setup lang="ts">
import Icon from '../ui/Icon.vue';

defineProps<{ label: string }>();
const query = defineModel<string>({ required: true });
</script>

<template>
    <label
        class="bg-surface-container-highest focus-within:outline-primary flex items-center gap-3 rounded-full px-4 focus-within:outline-2"
    >
        <Icon name="search" :size="20" class="text-on-surface-variant" />
        <span class="sr-only">{{ label }}</span>
        <input
            v-model="query"
            type="search"
            enterkeyhint="search"
            class="type-body-md min-h-11 min-w-0 flex-1 bg-transparent outline-none"
            placeholder="Search"
            autocomplete="off"
        />
    </label>
</template>
