<script setup lang="ts">
import Icon from '../ui/Icon.vue';
import type { IconName } from '../../lib/icons';

defineProps<{
    label: string;
    subtitle?: string;
    icon: IconName;
    emoji?: string;
    selected?: boolean;
    disabled?: boolean;
    trailing?: string;
}>();
</script>

<template>
    <button
        type="button"
        class="enabled:hover:bg-on-surface/5 flex min-h-14 w-full items-center gap-4 rounded-lg px-4 py-2 text-left disabled:opacity-45"
        :aria-pressed="selected"
        :disabled="disabled"
    >
        <span
            class="type-title-md grid size-10 shrink-0 place-items-center rounded-full"
            :class="
                selected ? 'bg-primary-container text-primary' : 'bg-surface-container-highest text-on-surface-variant'
            "
        >
            <span v-if="emoji" aria-hidden="true">{{ emoji }}</span>
            <Icon v-else :name="icon" />
        </span>
        <span class="min-w-0 flex-1">
            <span class="type-body-lg block" :class="{ 'text-primary': selected }">{{ label }}</span>
            <span v-if="subtitle" class="type-body-md text-on-surface-variant block">{{ subtitle }}</span>
        </span>
        <Icon v-if="selected" name="checkCircle" class="text-primary" />
        <span v-else-if="trailing" class="type-label-md text-on-surface-variant shrink-0">{{ trailing }}</span>
    </button>
</template>
