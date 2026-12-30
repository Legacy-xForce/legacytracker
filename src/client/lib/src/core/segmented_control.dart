import 'package:flutter/material.dart';

import 'palette.dart';
import 'theme.dart';
import 'tokens.dart';

class SegmentOption<T> {
  const SegmentOption({
    required this.value,
    required this.label,
    this.icon,
    this.key,
    this.semanticLabel,
  });
  final T value;
  final Key? key;
  final IconData? icon;
  final String label;
  final String? semanticLabel;
}

/// A row of mutually exclusive choices on one track, the chosen one raised.
class AppSegmentedControl<T> extends StatelessWidget {
  const AppSegmentedControl({
    super.key,
    required this.options,
    required this.selected,
    required this.onSelected,
    this.dense = false,
    this.stacked = false,
  });

  final List<SegmentOption<T>> options;
  final T selected;
  final ValueChanged<T> onSelected;
  final bool dense;
  final bool stacked;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    final duration = AppMotion.of(context, AppMotion.long);
    final textStyle = stacked
        ? theme.textTheme.labelSmall!
        : theme.textTheme.labelLarge!;
    final fontSize = textStyle.fontSize!;
    final scaledFontSize = MediaQuery.textScalerOf(context).scale(fontSize);
    final count = options.length;
    final activeIndex = options.indexWhere(
      (option) => option.value == selected,
    );
    return Container(
      height:
          (dense ? 44 : 50) +
          (scaledFontSize - fontSize).clamp(0, double.infinity),
      padding: const EdgeInsets.all(4),
      decoration: BoxDecoration(
        color: scheme.surfaceContainerHighest,
        borderRadius: AppShape.full,
      ),
      child: Stack(
        children: [
          // The thumb slides under the chosen option, the full track height.
          AnimatedAlign(
            duration: duration,
            curve: AppMotion.emphasizedDecelerate,
            alignment: AlignmentDirectional(
              count == 1 ? 0 : -1 + 2 * activeIndex / (count - 1),
              0,
            ),
            child: FractionallySizedBox(
              widthFactor: 1 / count,
              heightFactor: 1,
              child: DecoratedBox(
                decoration: BoxDecoration(
                  color: scheme.primaryAction,
                  borderRadius: AppShape.full,
                  boxShadow: [
                    BoxShadow(
                      color: AppPalette.black.withValues(alpha: 0.18),
                      blurRadius: 4,
                      offset: const Offset(0, 1),
                    ),
                  ],
                ),
              ),
            ),
          ),
          Row(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              for (var i = 0; i < count; i++)
                Expanded(
                  child: Semantics(
                    button: true,
                    selected: i == activeIndex,
                    label: options[i].semanticLabel,
                    child: Material(
                      type: MaterialType.transparency,
                      child: InkWell(
                        key: options[i].key,
                        borderRadius: AppShape.full,
                        onTap: () => onSelected(options[i].value),
                        child: Padding(
                          padding: EdgeInsets.symmetric(
                            horizontal: stacked ? 2 : 8,
                          ),
                          child: Flex(
                            direction: stacked
                                ? Axis.vertical
                                : Axis.horizontal,
                            mainAxisAlignment: MainAxisAlignment.center,
                            children: [
                              if (options[i].icon case final icon?) ...[
                                Icon(
                                  icon,
                                  size: 18,
                                  color: i == activeIndex
                                      ? AppPalette.black
                                      : scheme.onSurfaceVariant,
                                ),
                                SizedBox(
                                  width: stacked ? 0 : 8,
                                  height: stacked ? 2 : 0,
                                ),
                              ],
                              Flexible(
                                child: AnimatedDefaultTextStyle(
                                  duration: duration,
                                  style: textStyle.copyWith(
                                    fontWeight: i == activeIndex
                                        ? FontWeight.w700
                                        : FontWeight.w500,
                                    color: i == activeIndex
                                        ? AppPalette.black
                                        : scheme.onSurfaceVariant,
                                  ),
                                  child: Text(
                                    options[i].label,
                                    maxLines: 1,
                                    overflow: TextOverflow.ellipsis,
                                  ),
                                ),
                              ),
                            ],
                          ),
                        ),
                      ),
                    ),
                  ),
                ),
            ],
          ),
        ],
      ),
    );
  }
}
