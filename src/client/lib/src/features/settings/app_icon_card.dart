import 'package:flutter/material.dart';

import 'app_icon.dart';

/// "App icon" card in the profile tab, shown on Android only.
class AppIconCard extends StatefulWidget {
  const AppIconCard({super.key});

  @override
  State<AppIconCard> createState() => _AppIconCardState();
}

class _AppIconCardState extends State<AppIconCard> {
  AppIconChoice _selected = AppIconChoice.defaultIcon;

  @override
  void initState() {
    super.initState();
    AppIcon.current().then((choice) {
      if (mounted) setState(() => _selected = choice);
    });
  }

  Future<void> _select(AppIconChoice choice) async {
    setState(() => _selected = choice);
    await AppIcon.select(choice);
  }

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    return Card(
      clipBehavior: Clip.antiAlias,
      child: Padding(
        padding: const EdgeInsets.fromLTRB(16, 16, 16, 18),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            const Text('App icon'),
            const SizedBox(height: 4),
            Text(
              'Some launchers take a moment to show the new icon.',
              style: Theme.of(
                context,
              ).textTheme.bodySmall?.copyWith(color: scheme.onSurfaceVariant),
            ),
            const SizedBox(height: 14),
            Wrap(
              spacing: 8,
              runSpacing: 8,
              children: [
                for (final choice in AppIconChoice.values)
                  ChoiceChip(
                    label: Text(choice.label),
                    selected: _selected == choice,
                    onSelected: (_) => _select(choice),
                  ),
              ],
            ),
          ],
        ),
      ),
    );
  }
}
