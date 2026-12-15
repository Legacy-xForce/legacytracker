import 'dart:typed_data';

import 'package:flutter/material.dart';
import 'package:image_picker/image_picker.dart';
import 'package:provider/provider.dart';
import 'package:url_launcher/url_launcher.dart';

import '../../../core/constants.dart';
import '../../auth/api_tokens_screen.dart';
import '../../auth/auth_provider.dart';
import '../../debug/debug_log_screen.dart';
import '../../settings/app_icon.dart';
import '../../settings/app_icon_card.dart';
import '../../updates/app_updater.dart';
import '../../updates/app_updates_card.dart';
import '../../updates/update_channel_card.dart';
import '../local_avatar_store.dart';
import '../map_settings.dart';
import '../tracking_controller.dart';
import 'appearance_card.dart';
import 'home_checkpoint_card.dart';
import 'tracking_map_layer.dart';
import 'tracking_status_card.dart';
import 'user_avatar.dart';
import '../../../core/tokens.dart';
import '../../../core/dialogs.dart';

class TrackingProfileTab extends StatelessWidget {
  const TrackingProfileTab({super.key, required this.controller});

  final TrackingController controller;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final auth = context.watch<AuthProvider>();
    final avatarStore = context.watch<LocalAvatarStore>();
    final self = controller.selfProfile;
    final name = auth.username ?? auth.profile?.name ?? self.name;
    final role = auth.profile?.role ?? self.role;

    return SafeArea(
      bottom: false,
      child: ListView(
        padding: const EdgeInsets.fromLTRB(20, 12, 20, 32),
        children: [
          Text(
            'Profile',
            style: theme.textTheme.headlineSmall?.copyWith(
              fontWeight: FontWeight.w700,
            ),
          ),
          const SizedBox(height: 24),
          Center(
            child: _AvatarPicker(
              userId: self.id,
              name: name,
              avatarBytes: avatarStore.bytes,
              onTap: () => _showAvatarOptions(context, avatarStore),
            ),
          ),
          const SizedBox(height: 14),
          Center(
            child: Text(
              name,
              style: theme.textTheme.headlineSmall?.copyWith(
                fontWeight: FontWeight.w700,
              ),
            ),
          ),
          const SizedBox(height: 8),
          Center(child: _RoleChip(role: role)),
          const SizedBox(height: 28),
          const _SectionLabel('Location sharing'),
          TrackingStatusCard(controller: controller),
          const SizedBox(height: 24),
          const _SectionLabel('Home'),
          const HomeCheckpointCard(),
          const SizedBox(height: 24),
          const _SectionLabel('Appearance'),
          const AppearanceCard(),
          if (AppIcon.isSupported) ...[
            const SizedBox(height: 8),
            const AppIconCard(),
          ],
          const SizedBox(height: 24),
          const _SectionLabel('Map'),
          const DefaultMapStyleCard(),
          const SizedBox(height: 24),
          const _SectionLabel('Account'),
          Card(
            clipBehavior: Clip.antiAlias,
            child: ListTile(
              leading: const Icon(Icons.manage_accounts_rounded),
              title: const Text('Manage profile'),
              subtitle: const Text('Name, picture, password and passkeys'),
              trailing: const Icon(Icons.open_in_new_rounded),
              // Legacy Auth's own page, for every Legacy app.
              onTap: () => launchUrl(
                Uri.parse(AppConstants.accountSettingsUrl),
                mode: LaunchMode.externalApplication,
              ),
            ),
          ),
          const SizedBox(height: 24),
          const _SectionLabel('Integrations'),
          Card(
            clipBehavior: Clip.antiAlias,
            child: ListTile(
              leading: const Icon(Icons.api_rounded),
              title: const Text('API tokens'),
              subtitle: const Text(
                'Let scripts and other apps use the tracker',
              ),
              trailing: const Icon(Icons.chevron_right_rounded),
              onTap: () => Navigator.of(context).push(
                MaterialPageRoute(builder: (_) => const ApiTokensScreen()),
              ),
            ),
          ),
          if (AppUpdater.isSupported) ...[
            const SizedBox(height: 24),
            const _SectionLabel('App updates'),
            const UpdateChannelCard(),
            const SizedBox(height: 8),
            const AppUpdatesCard(),
          ],
          const SizedBox(height: 24),
          const _SectionLabel('Support'),
          Card(
            clipBehavior: Clip.antiAlias,
            child: ListTile(
              leading: const Icon(Icons.receipt_long_outlined),
              title: const Text('Activity log'),
              subtitle: const Text('Tracking events, for troubleshooting'),
              trailing: const Icon(Icons.chevron_right_rounded),
              onTap: () => Navigator.of(
                context,
              ).push(MaterialPageRoute(builder: (_) => const DebugLogScreen())),
            ),
          ),
          const SizedBox(height: 12),
          Card(
            clipBehavior: Clip.antiAlias,
            child: ListTile(
              leading: Icon(
                Icons.logout_rounded,
                color: theme.colorScheme.error,
              ),
              title: Text(
                'Sign out',
                style: TextStyle(color: theme.colorScheme.error),
              ),
              onTap: () => _confirmSignOut(context, auth),
            ),
          ),
        ],
      ),
    );
  }

  Future<void> _confirmSignOut(BuildContext context, AuthProvider auth) async {
    final confirmed = await confirmAction(
      context,
      title: 'Sign out?',
      message:
          'Your location stops being shared from this phone until you sign '
          'back in.',
      actionLabel: 'Sign out',
      destructive: true,
    );
    if (confirmed) await auth.logout();
  }

  /// A refused permission or a broken picker must not become an uncaught
  /// error in the tap handler.
  Future<void> _pickAvatar(
    BuildContext context,
    LocalAvatarStore avatarStore,
    ImageSource source,
  ) async {
    try {
      await avatarStore.pickImage(source);
    } catch (_) {
      if (!context.mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(content: Text('Couldn\'t open the photo picker.')),
      );
    }
  }

  Future<void> _showAvatarOptions(
    BuildContext context,
    LocalAvatarStore avatarStore,
  ) {
    return showModalBottomSheet<void>(
      context: context,
      builder: (sheetContext) {
        return SafeArea(
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              ListTile(
                leading: const Icon(Icons.photo_library_outlined),
                title: const Text('Choose from gallery'),
                onTap: () {
                  Navigator.of(sheetContext).pop();
                  _pickAvatar(context, avatarStore, ImageSource.gallery);
                },
              ),
              ListTile(
                leading: const Icon(Icons.photo_camera_outlined),
                title: const Text('Take a photo'),
                onTap: () {
                  Navigator.of(sheetContext).pop();
                  _pickAvatar(context, avatarStore, ImageSource.camera);
                },
              ),
              if (avatarStore.bytes != null)
                ListTile(
                  leading: const Icon(Icons.delete_outline),
                  title: const Text('Remove photo'),
                  onTap: () {
                    Navigator.of(sheetContext).pop();
                    avatarStore.clear();
                  },
                ),
              const SizedBox(height: 8),
            ],
          ),
        );
      },
    );
  }
}

class _SectionLabel extends StatelessWidget {
  const _SectionLabel(this.text);

  final String text;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return Padding(
      padding: const EdgeInsets.only(left: 4, bottom: 8),
      child: Text(
        text.toUpperCase(),
        style: theme.textTheme.labelMedium?.copyWith(
          color: theme.colorScheme.onSurfaceVariant,
          fontWeight: FontWeight.w600,
          letterSpacing: 0.8,
        ),
      ),
    );
  }
}

class _RoleChip extends StatelessWidget {
  const _RoleChip({required this.role});

  final String role;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final label = role.isEmpty
        ? 'User'
        : '${role[0].toUpperCase()}${role.substring(1)}';
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 4),
      decoration: BoxDecoration(
        color: theme.colorScheme.secondaryContainer,
        borderRadius: AppShape.full,
      ),
      child: Text(
        label,
        style: theme.textTheme.labelMedium?.copyWith(
          color: theme.colorScheme.onSecondaryContainer,
          fontWeight: FontWeight.w600,
        ),
      ),
    );
  }
}

class _AvatarPicker extends StatelessWidget {
  const _AvatarPicker({
    required this.userId,
    required this.name,
    required this.avatarBytes,
    required this.onTap,
  });

  final String userId;
  final String name;
  final Uint8List? avatarBytes;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    return Semantics(
      button: true,
      label: 'Change photo',
      child: GestureDetector(
        onTap: onTap,
        child: Stack(
          clipBehavior: Clip.none,
          children: [
            UserAvatar(
              userId: userId,
              name: name,
              imageBytes: avatarBytes,
              size: 104,
            ),
            Positioned(
              right: -2,
              bottom: -2,
              child: Container(
                padding: const EdgeInsets.all(8),
                decoration: BoxDecoration(
                  color: scheme.primary,
                  shape: BoxShape.circle,
                  border: Border.all(color: scheme.surface, width: 3),
                ),
                child: Icon(
                  Icons.photo_camera_rounded,
                  size: 18,
                  color: scheme.onPrimary,
                ),
              ),
            ),
          ],
        ),
      ),
    );
  }
}

/// Picks the map style the app opens with.
class DefaultMapStyleCard extends StatelessWidget {
  const DefaultMapStyleCard({super.key});

  @override
  Widget build(BuildContext context) {
    final settings = context.watch<MapSettings>();
    return Card(
      child: Padding(
        padding: const EdgeInsets.all(16),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            const Text('Default map style'),
            const SizedBox(height: 4),
            Text(
              'Used whenever the map opens',
              style: Theme.of(context).textTheme.bodySmall,
            ),
            const SizedBox(height: 12),
            SizedBox(
              width: double.infinity,
              child: SegmentedButton<MapLayer>(
                showSelectedIcon: false,
                segments: const [
                  ButtonSegment(
                    value: MapLayer.standard,
                    icon: Icon(Icons.map_outlined),
                    label: Text('Standard'),
                  ),
                  ButtonSegment(
                    value: MapLayer.satellite,
                    icon: Icon(Icons.satellite_alt_outlined),
                    label: Text('Satellite'),
                  ),
                ],
                selected: {settings.defaultLayer},
                onSelectionChanged: (s) => settings.setDefaultLayer(s.first),
              ),
            ),
          ],
        ),
      ),
    );
  }
}
