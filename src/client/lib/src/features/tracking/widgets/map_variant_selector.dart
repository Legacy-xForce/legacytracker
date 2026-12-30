import 'package:flutter/material.dart';

import '../../../core/palette.dart';
import '../../../core/theme.dart';
import '../map_variant.dart';

/// The "Map lighting" pills in the map's layers sheet: the same variant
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
    return Wrap(
      spacing: 8,
      runSpacing: 8,
      children: [
        for (final variant in MapVariant.values)
          _VariantPill(
            icon: _icons[variant]!,
            label: variant.label,
            selected: selected == variant,
            onTap: () => onChanged(variant),
          ),
      ],
    );
  }
}

class _VariantPill extends StatelessWidget {
  const _VariantPill({
    required this.icon,
    required this.label,
    required this.selected,
    required this.onTap,
  });

  final IconData icon;
  final String label;
  final bool selected;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;

    return Semantics(
      button: true,
      selected: selected,
      label: '$label map lighting',
      child: Material(
        color: selected ? scheme.primaryAction : scheme.surfaceContainerHigh,
        shape: StadiumBorder(
          side: BorderSide(
            color: selected ? scheme.primaryAction : scheme.outlineVariant,
            width: selected ? 1.5 : 1,
          ),
        ),
        clipBehavior: Clip.antiAlias,
        child: InkWell(
          onTap: onTap,
          child: ConstrainedBox(
            constraints: const BoxConstraints(minHeight: 44),
            child: Padding(
              padding: const EdgeInsets.symmetric(horizontal: 14),
              child: Row(
                mainAxisSize: MainAxisSize.min,
                children: [
                  Icon(
                    icon,
                    size: 18,
                    color: selected
                        ? AppPalette.black
                        : scheme.onSurfaceVariant,
                  ),
                  const SizedBox(width: 8),
                  Text(
                    label,
                    style: Theme.of(context).textTheme.labelLarge?.copyWith(
                      fontWeight: selected ? FontWeight.w700 : FontWeight.w500,
                      color: selected ? AppPalette.black : scheme.onSurface,
                    ),
                  ),
                  if (selected) ...[
                    const SizedBox(width: 6),
                    Icon(
                      Icons.check_rounded,
                      size: 17,
                      color: AppPalette.black,
                    ),
                  ],
                ],
              ),
            ),
          ),
        ),
      ),
    );
  }
}
