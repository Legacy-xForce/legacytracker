<script setup lang="ts">
import SegmentedControl from './SegmentedControl.vue';
import type { IconName } from '../../lib/icons';
import { MAP_VARIANTS, type MapVariant } from '../../lib/styles';
import { useAppearanceStore } from '../../stores/appearance';

/**
 * The map lighting choice (issue #86): Auto follows the local clock, the rest
 * pin a preset. Lives in the map's layers popup; saved on this device only.
 */
const appearance = useAppearanceStore();

const MAP_VARIANT_ICONS: Record<MapVariant, IconName> = {
    auto: 'brightnessAuto',
    dawn: 'wbTwilight',
    day: 'lightMode',
    dusk: 'partlyCloudyDay',
    night: 'darkMode'
};

const options = MAP_VARIANTS.map((option) => ({
    ...option,
    icon: MAP_VARIANT_ICONS[option.id],
    accessibleLabel: option.id === 'auto' ? 'Auto, follows the time of day' : option.label
}));
</script>

<template>
    <SegmentedControl
        label="Map lighting"
        radio
        stacked
        :options="options"
        :value="appearance.mapVariant"
        @select="appearance.setMapVariant"
    />
</template>
