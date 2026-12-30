import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

import 'package:legacytracker/src/core/theme.dart';
import 'package:legacytracker/src/features/settings/app_icon_card.dart';
import 'package:legacytracker/src/features/tracking/widgets/user_avatar.dart';

double contrast(Color a, Color b) {
  final hi = a.computeLuminance();
  final lo = b.computeLuminance();
  return (hi > lo ? hi + 0.05 : lo + 0.05) / (hi > lo ? lo + 0.05 : hi + 0.05);
}

void main() {
  testWidgets('the app icon picker renders selected labels with contrast', (
    tester,
  ) async {
    final theme = buildThemeFor(AppThemeId.catppuccinMocha);
    await tester.pumpWidget(
      MaterialApp(
        theme: theme,
        home: const Scaffold(body: AppIconCard()),
      ),
    );
    await tester.pumpAndSettle();

    Color? labelColor(String label) => tester
        .widget<RichText>(
          find.descendant(
            of: find.text(label),
            matching: find.byType(RichText),
          ),
        )
        .text
        .style
        ?.color;

    final fill = theme.chipTheme.selectedColor!;
    final defaultLabel = labelColor('Default');
    expect(defaultLabel, Colors.black);
    expect(contrast(defaultLabel!, fill), greaterThanOrEqualTo(4.5));

    await tester.tap(find.text('Blue'));
    await tester.pumpAndSettle();
    expect(labelColor('Blue'), Colors.black);
    expect(labelColor('Default'), theme.colorScheme.onSurface);
  });

  group('avatar initials', () {
    for (final color in [...avatarPalette, Colors.grey.shade600]) {
      test('read on #${color.toARGB32().toRadixString(16)}', () {
        expect(
          contrast(initialColorFor(color), color),
          greaterThanOrEqualTo(4.5),
        );
      });
    }

    test('picks the dark initial on light backgrounds', () {
      expect(initialColorFor(Colors.amber), const Color(0xFF1B1B1B));
      expect(initialColorFor(const Color(0xFF0D47A1)), Colors.white);
    });
  });

  group('action colours and selected controls', () {
    for (final option in appThemes) {
      test('${option.label} keeps black labels readable across controls', () {
        final data = buildThemeFor(option.id);
        final scheme = data.colorScheme;
        const selected = {WidgetState.selected};
        final primary = data.filledButtonTheme.style!;
        final tonal = tonalActionStyle(scheme);
        for (final style in [primary, tonal]) {
          final fill = style.backgroundColor!.resolve({})!;
          final label = style.foregroundColor!.resolve({})!;
          expect(label, Colors.black);
          expect(contrast(fill, label), greaterThanOrEqualTo(4.5));
        }
        expect(scheme.primaryAction, isNot(scheme.secondaryAction));
        expect(
          data.segmentedButtonTheme.style!.backgroundColor!.resolve(selected),
          scheme.primaryAction,
        );
        expect(
          data.segmentedButtonTheme.style!.foregroundColor!.resolve(selected),
          Colors.black,
        );
        expect(
          data.switchTheme.trackColor!.resolve(selected),
          scheme.primaryAction,
        );
        expect(data.switchTheme.thumbColor!.resolve(selected), Colors.black);
        expect(data.navigationBarTheme.indicatorColor, scheme.primaryAction);
        expect(
          data.navigationBarTheme.iconTheme!.resolve(selected)!.color,
          Colors.black,
        );
        expect(data.chipTheme.selectedColor, scheme.primaryAction);
      });
    }
  });

  group('status chips and banners', () {
    // Chip and banner text is on-surface; the accent only tints the fill.
    final accents = {
      'amber': (Colors.amber, 0.12),
      'blueGrey': (Colors.blueGrey, 0.14),
      'live red': (const Color(0xFFFF453A), 0.16),
    };
    for (final option in appThemes) {
      final scheme = buildThemeFor(option.id).colorScheme;
      for (final entry in accents.entries) {
        test('${option.label}: ${entry.key} tint', () {
          final (accent, alpha) = entry.value;
          final fill = Color.alphaBlend(
            accent.withValues(alpha: alpha),
            scheme.surfaceContainerLow,
          );
          expect(contrast(scheme.onSurface, fill), greaterThanOrEqualTo(4.5));
        });
      }
    }
  });
}
