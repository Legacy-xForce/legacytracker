import 'dart:io';

import 'package:firebase_messaging/firebase_messaging.dart';
import 'package:flutter/material.dart';
import 'package:permission_handler/permission_handler.dart'
    show openAppSettings;
import 'package:provider/provider.dart';

import '../../core/constants.dart';
import '../../core/firebase_bootstrap.dart';
import '../../core/widgets.dart';
import '../../data/network/checkpoint_notification_service.dart';
import '../../data/network/fcm_token_service.dart';
import '../auth/auth_provider.dart';

enum _PushStatus { ready, permissionRequired, unavailable }

class CheckpointNotificationsScreen extends StatefulWidget {
  const CheckpointNotificationsScreen({super.key});

  @override
  State<CheckpointNotificationsScreen> createState() =>
      _CheckpointNotificationsScreenState();
}

class _CheckpointNotificationsScreenState
    extends State<CheckpointNotificationsScreen>
    with WidgetsBindingObserver {
  final _service = CheckpointNotificationService(
    baseUrl: AppConstants.backendBaseUrl,
  );

  CheckpointNotificationPreferences? _preferences;
  _PushStatus? _pushStatus;
  String? _userId;
  String? _error;
  bool _busy = false;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    _load();
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    _service.close();
    super.dispose();
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state == AppLifecycleState.resumed &&
        !_busy &&
        _preferences?.enabled == true) {
      _checkPush();
    }
  }

  Future<String> _accessToken() =>
      context.read<AuthProvider>().freshAccessToken();

  Future<void> _load() => _update(_service.load, refreshDelivery: true);

  Future<void> _update(
    Future<CheckpointNotificationPreferences> Function(String) action, {
    bool requestPermission = false,
    bool refreshDelivery = false,
  }) async {
    if (_busy) return;
    setState(() {
      _busy = true;
      _error = null;
    });
    try {
      final preferences = await action(await _accessToken());
      if (!mounted) return;
      final checkDelivery =
          preferences.enabled &&
          (refreshDelivery ||
              _preferences?.enabled != true ||
              _preferences?.pushAvailable != preferences.pushAvailable);
      setState(() {
        _preferences = preferences;
        if (!preferences.users.any((user) => user.id == _userId)) {
          _userId = preferences.users.firstOrNull?.id;
        }
      });
      if (checkDelivery) {
        await _checkPush(requestPermission: requestPermission);
      }
    } catch (error) {
      if (mounted) setState(() => _error = error.toString());
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  Future<void> _checkPush({bool requestPermission = false}) async {
    final status = await _devicePushStatus(
      requestPermission: requestPermission,
    );
    if (mounted) setState(() => _pushStatus = status);
  }

  Future<_PushStatus> _devicePushStatus({
    required bool requestPermission,
  }) async {
    if (_preferences?.pushAvailable != true) return _PushStatus.unavailable;
    try {
      await ensureFirebase();
      final messaging = FirebaseMessaging.instance;
      final settings = requestPermission
          ? await messaging.requestPermission()
          : await messaging.getNotificationSettings();
      if (settings.authorizationStatus != AuthorizationStatus.authorized &&
          settings.authorizationStatus != AuthorizationStatus.provisional) {
        return _PushStatus.permissionRequired;
      }
      if (Platform.isIOS && await messaging.getAPNSToken() == null) {
        return _PushStatus.unavailable;
      }
      final token = await messaging.getToken();
      if (token == null || !mounted) return _PushStatus.unavailable;
      final registered = await registerFcmToken(
        baseUrl: AppConstants.backendBaseUrl,
        accessToken: await _accessToken(),
        token: token,
      );
      return registered ? _PushStatus.ready : _PushStatus.unavailable;
    } catch (_) {
      return _PushStatus.unavailable;
    }
  }

  Future<void> _allowPush() async {
    await _checkPush(requestPermission: true);
    if (mounted && _pushStatus == _PushStatus.permissionRequired) {
      await openAppSettings();
    }
  }

  @override
  Widget build(BuildContext context) {
    final preferences = _preferences;
    return Scaffold(
      appBar: AppBar(
        title: const Text('Checkpoint notifications'),
        actions: [
          IconButton(
            tooltip: 'Reload',
            onPressed: _busy ? null : _load,
            icon: const Icon(Icons.refresh),
          ),
        ],
      ),
      body: SafeArea(
        child: ListView(
          padding: const EdgeInsets.fromLTRB(16, 8, 16, 24),
          children: [
            if (_busy) const LinearProgressIndicator(),
            if (_error case final error?)
              Notice(
                icon: Icons.error_outline,
                text: error,
                action: TextButton(
                  onPressed: _load,
                  child: const Text('Reload'),
                ),
              ),
            if (preferences != null) ..._settings(preferences),
          ],
        ),
      ),
    );
  }

  List<Widget> _settings(CheckpointNotificationPreferences preferences) {
    final user = preferences.users
        .where((user) => user.id == _userId)
        .firstOrNull;
    return [
      SwitchListTile(
        contentPadding: EdgeInsets.zero,
        title: const Text('Arrival notifications'),
        value: preferences.enabled,
        onChanged: _busy
            ? null
            : (value) => _update(
                (token) => _service.setEnabled(token, value),
                requestPermission: value,
              ),
      ),
      if (preferences.enabled && _pushStatus == _PushStatus.permissionRequired)
        Notice(
          icon: Icons.notifications_off_outlined,
          text: 'Allow notifications on this device to receive arrival alerts.',
          action: TextButton(
            onPressed: _busy ? null : _allowPush,
            child: const Text('Allow'),
          ),
        ),
      if (preferences.enabled && _pushStatus == _PushStatus.unavailable)
        const Notice(
          icon: Icons.notifications_off_outlined,
          text: 'Push notifications are currently unavailable on this device.',
        ),
      const Divider(),
      if (user == null)
        const ListTile(title: Text('No other users are sharing with you.'))
      else ...[
        DropdownButtonFormField<String>(
          key: ValueKey(user.id),
          initialValue: user.id,
          isExpanded: true,
          decoration: const InputDecoration(labelText: 'Tracked user'),
          items: [
            for (final option in preferences.users)
              DropdownMenuItem(
                value: option.id,
                child: Text(option.name, overflow: TextOverflow.ellipsis),
              ),
          ],
          onChanged: _busy ? null : (id) => setState(() => _userId = id),
        ),
        SwitchListTile(
          contentPadding: EdgeInsets.zero,
          title: const Text('Include new checkpoints'),
          subtitle: Text(
            'Automatically follow new checkpoints for ${user.name}.',
          ),
          value: user.includeNewCheckpoints,
          onChanged: _busy
              ? null
              : (value) => _update(
                  (token) =>
                      _service.includeNewCheckpoints(token, user.id, value),
                ),
        ),
        if (preferences.checkpoints.isEmpty)
          const ListTile(title: Text('No checkpoints yet.'))
        else ...[
          Align(
            alignment: AlignmentDirectional.centerStart,
            child: TextButton.icon(
              onPressed:
                  _busy ||
                      user.checkpointIds.length ==
                          preferences.checkpoints.length
                  ? null
                  : () => _update(
                      (token) => _service.select(
                        token,
                        userIds: [user.id],
                        checkpointIds: preferences.checkpoints
                            .map((c) => c.id)
                            .toList(),
                        selected: true,
                      ),
                    ),
              icon: const Icon(Icons.select_all),
              label: const Text('Select all locations'),
            ),
          ),
          for (final checkpoint in preferences.checkpoints)
            Row(
              key: ValueKey(checkpoint.id),
              children: [
                Expanded(
                  child: CheckboxListTile(
                    contentPadding: EdgeInsets.zero,
                    controlAffinity: ListTileControlAffinity.leading,
                    title: Text(
                      checkpoint.emoji.isEmpty
                          ? checkpoint.name
                          : '${checkpoint.emoji} ${checkpoint.name}',
                    ),
                    value: user.checkpointIds.contains(checkpoint.id),
                    onChanged: _busy
                        ? null
                        : (value) => _update(
                            (token) => _service.select(
                              token,
                              userIds: [user.id],
                              checkpointIds: [checkpoint.id],
                              selected: value!,
                            ),
                          ),
                  ),
                ),
                PopupMenuButton<bool>(
                  enabled: !_busy,
                  tooltip: 'Actions for ${checkpoint.name}',
                  onSelected: (_) => _update(
                    (token) => _service.select(
                      token,
                      userIds: preferences.users.map((u) => u.id).toList(),
                      checkpointIds: [checkpoint.id],
                      selected: true,
                    ),
                  ),
                  itemBuilder: (_) => const [
                    PopupMenuItem(value: true, child: Text('Select all users')),
                  ],
                ),
              ],
            ),
        ],
      ],
    ];
  }
}
