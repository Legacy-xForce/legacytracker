import 'package:flutter/material.dart';
import 'package:provider/provider.dart';

import '../../../data/network/api_client.dart';
import '../../checkpoints/checkpoints_provider.dart';

/// Lets the user pick one of the shared checkpoints as their home. The pick
/// is saved on the server, so the group ride planner can take everyone home.
class HomeCheckpointCard extends StatelessWidget {
  const HomeCheckpointCard({super.key});

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    final provider = context.watch<CheckpointsProvider?>();

    if (provider == null) {
      return const Card(
        clipBehavior: Clip.antiAlias,
        child: ListTile(
          leading: Icon(Icons.home_outlined),
          title: Text('Home checkpoint'),
          subtitle: Text('Checkpoints are unavailable right now.'),
        ),
      );
    }

    final home = provider.homeCheckpoint;
    final subtitle = switch (provider) {
      _ when home != null => 'Used as home in the ride planner',
      _ when provider.isLoading && provider.checkpoints.isEmpty =>
        'Loading checkpoints…',
      _ when provider.error != null && provider.checkpoints.isEmpty =>
        provider.error!,
      _ when provider.checkpoints.isEmpty =>
        'Add a checkpoint to pick it as your home',
      _ => 'Choose a checkpoint to use as home',
    };

    return Card(
      clipBehavior: Clip.antiAlias,
      child: ListTile(
        key: const Key('home-checkpoint-tile'),
        leading: SizedBox.square(
          dimension: 40,
          child: Center(
            child: home != null && home.emoji.isNotEmpty
                ? Text(home.emoji, style: theme.textTheme.headlineSmall)
                : Icon(
                    Icons.home_rounded,
                    color: home != null ? scheme.primary : null,
                  ),
          ),
        ),
        title: Text(home?.name ?? 'No home set'),
        subtitle: Text(subtitle),
        trailing: const Icon(Icons.chevron_right_rounded),
        onTap: () => _showHomePicker(context, provider),
      ),
    );
  }

  Future<void> _showHomePicker(
    BuildContext context,
    CheckpointsProvider provider,
  ) {
    // A fresh account or a failed first load gets another chance when opened.
    if (provider.checkpoints.isEmpty &&
        !provider.isLoading &&
        provider.error == null) {
      provider.refresh();
    }
    return showModalBottomSheet<void>(
      context: context,
      showDragHandle: true,
      isScrollControlled: true,
      builder: (sheetContext) => Consumer<CheckpointsProvider>(
        builder: (sheetContext, live, _) {
          final theme = Theme.of(sheetContext);
          final scheme = theme.colorScheme;
          final home = live.homeCheckpoint;
          final hasOptions = live.checkpoints.isNotEmpty;

          Widget content;
          if (hasOptions) {
            content = Flexible(
              child: ListView(
                shrinkWrap: true,
                children: [
                  for (final checkpoint in live.checkpoints)
                    ListTile(
                      key: Key('home-option-${checkpoint.id}'),
                      selected: checkpoint.id == live.homeCheckpointId,
                      leading: SizedBox.square(
                        dimension: 36,
                        child: Center(
                          child: checkpoint.emoji.isEmpty
                              ? const Icon(Icons.place_rounded)
                              : Text(
                                  checkpoint.emoji,
                                  style: theme.textTheme.titleLarge,
                                ),
                        ),
                      ),
                      title: Text(checkpoint.name),
                      subtitle: Text('${checkpoint.radiusM} m radius'),
                      trailing: checkpoint.id == live.homeCheckpointId
                          ? Icon(
                              Icons.check_circle_rounded,
                              color: scheme.primary,
                            )
                          : null,
                      onTap: () async {
                        Navigator.of(sheetContext).pop();
                        await _save(
                          context,
                          live,
                          checkpoint.id,
                          'Home checkpoint set to ${checkpoint.name}.',
                        );
                      },
                    ),
                ],
              ),
            );
          } else if (live.isLoading) {
            content = const Padding(
              padding: EdgeInsets.symmetric(vertical: 32),
              child: Center(child: CircularProgressIndicator()),
            );
          } else if (live.error != null) {
            content = Padding(
              padding: const EdgeInsets.fromLTRB(20, 8, 20, 24),
              child: Column(
                mainAxisSize: MainAxisSize.min,
                children: [
                  Text(
                    live.error!,
                    textAlign: TextAlign.center,
                    style: theme.textTheme.bodyMedium?.copyWith(
                      color: scheme.onSurfaceVariant,
                    ),
                  ),
                  const SizedBox(height: 12),
                  TextButton.icon(
                    onPressed: live.refresh,
                    icon: const Icon(Icons.refresh_rounded, size: 18),
                    label: const Text('Try again'),
                  ),
                ],
              ),
            );
          } else {
            content = Padding(
              padding: const EdgeInsets.fromLTRB(20, 8, 20, 28),
              child: Text(
                'No checkpoints yet. Add one from the map first, then pick it '
                'here as your home.',
                textAlign: TextAlign.center,
                style: theme.textTheme.bodyMedium?.copyWith(
                  color: scheme.onSurfaceVariant,
                ),
              ),
            );
          }

          return SafeArea(
            child: ConstrainedBox(
              constraints: BoxConstraints(
                maxHeight: MediaQuery.sizeOf(sheetContext).height * 0.7,
              ),
              child: Column(
                mainAxisSize: MainAxisSize.min,
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Padding(
                    padding: const EdgeInsets.fromLTRB(20, 0, 20, 8),
                    child: Text(
                      'Set home checkpoint',
                      style: theme.textTheme.titleMedium?.copyWith(
                        fontWeight: FontWeight.w700,
                      ),
                    ),
                  ),
                  if (home != null || live.homeCheckpointId != null)
                    ListTile(
                      key: const Key('clear-home-option'),
                      leading: const Icon(Icons.location_off_outlined),
                      title: const Text('Clear home'),
                      onTap: () async {
                        Navigator.of(sheetContext).pop();
                        await _save(
                          context,
                          live,
                          null,
                          'Home checkpoint cleared.',
                        );
                      },
                    ),
                  content,
                ],
              ),
            ),
          );
        },
      ),
    );
  }

  /// Saves the pick and says what happened; a refusal is shown, not thrown.
  static Future<void> _save(
    BuildContext context,
    CheckpointsProvider provider,
    String? id,
    String done,
  ) async {
    String message;
    try {
      await provider.setHomeCheckpoint(id);
      message = done;
    } on ApiException catch (e) {
      message = e.message;
    } catch (_) {
      message = "Couldn't save your home. Try again.";
    }
    if (!context.mounted) return;
    ScaffoldMessenger.maybeOf(
      context,
    )?.showSnackBar(SnackBar(content: Text(message)));
  }
}
