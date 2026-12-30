import 'package:flutter/material.dart';

import '../../../core/segmented_control.dart';
import '../map_variant.dart';

/// The "Map lighting" control in the map's layers sheet: the same variant
/// selector the web has - Auto follows the time of day, the rest pin one of
/// Mapbox Standard's four presets. Saved on this device only.
class MapVariantSelector extends StatelessWidget {
  const MapVariantSelector({
    super.key,
    required this.selected,
    required this.onChanged,
  });

  final MapVariant selected;
  final ValueChanged<MapVariant> onChanged;

  static const _icons = {
    MapVariant.auto: Icons.brightness_auto_rounded,
    MapVariant.dawn: Icons.wb_twilight_rounded,
    MapVariant.day: Icons.light_mode_rounded,
    MapVariant.dusk: Icons.cloud_rounded,
    MapVariant.night: Icons.dark_mode_rounded,
  };

  @override
  Widget build(BuildContext context) {
    return AppSegmentedControl<MapVariant>(
      stacked: true,
      options: [
        for (final variant in MapVariant.values)
          SegmentOption(
            value: variant,
            label: variant.label,
            semanticLabel: '${variant.label} map lighting',
            icon: _icons[variant],
          ),
      ],
      selected: selected,
      onSelected: onChanged,
    );
  }
}
