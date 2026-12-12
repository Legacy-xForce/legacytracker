import 'dart:async';

import 'package:flutter/material.dart';

import '../../core/dialogs.dart';
import 'app_updater.dart';

/// Asks for the one-time grant that makes updates silent, at every app open
/// until it is given.
///
/// Without the grant ("Install unknown apps" for this app), every update
/// either waits for a notification tap or sits in the profile tab; most
/// phones never open that tab, so they never get silent updates. This gate
/// therefore asks on each launch of the signed-in app — but only once per
/// launch: "Not now", a tap outside the dialog, and coming back from Settings
/// without granting all end the asking until the next launch. The profile
/// tab's card stays available in between.
///
/// Only asked where it can work: Android 12+ still needing the grant
/// ([AppUpdateStatus.needsSilentInstallSetup]) in a release build
/// ([AppUpdateStatus.automatic]), and never while an update is required —
/// the update-required screen owns that moment. Renders [child] unchanged
/// otherwise.
class AutoUpdateSetupGate extends StatefulWidget {
  const AutoUpdateSetupGate({super.key, required this.child});

  final Widget child;

  @override
  State<AutoUpdateSetupGate> createState() => _AutoUpdateSetupGateState();
}

class _AutoUpdateSetupGateState extends State<AutoUpdateSetupGate>
    with WidgetsBindingObserver, AppUpdateStatusWatcher<AutoUpdateSetupGate> {
  /// The dialog has been shown (or dismissed) during this mount.
  bool _prompted = false;

  /// The dialog is on screen; status events must not stack a second one.
  bool _promptOpen = false;

  /// The user is in the system Settings screen granting the permission:
  /// judge the result on resume instead of prompting again right away.
  bool _awaitingSettings = false;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    unawaited(AppUpdater.status().then(_apply));
  }

  @override
  void onAppUpdateStatus(AppUpdateStatus status) => _apply(status);

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    super.dispose();
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state != AppLifecycleState.resumed || _promptOpen) return;
    // Returning from Settings (or anywhere) may have changed the grant.
    unawaited(AppUpdater.status().then(_apply));
  }

  void _apply(AppUpdateStatus? status) {
    if (status == null || !mounted) return;

    if (_awaitingSettings) {
      _awaitingSettings = false;
      _reportSettingsResult(status);
      return;
    }
    _maybePrompt(status);
  }

  /// One prompt per mount: the first status that needs setup shows it, every
  /// later event in this launch leaves the user alone.
  void _maybePrompt(AppUpdateStatus status) {
    if (_prompted || _promptOpen) return;
    if (!AppUpdater.isSupported ||
        !status.automatic ||
        status.updateRequired ||
        !status.needsSilentInstallSetup) {
      return;
    }
    _prompted = true;
    _promptOpen = true;
    WidgetsBinding.instance.addPostFrameCallback((_) => _prompt());
  }

  Future<void> _prompt() async {
    if (!mounted) {
      _promptOpen = false;
      return;
    }
    // No prompt resolves this: the barrier, the back button and "Not now" all
    // land here as a refusal, which simply waits for the next launch.
    final allow = await confirmAction(
      context,
      title: 'Turn on auto-updates',
      message:
          'Allow Legacy Tracker to install apps once, in Android Settings. '
          'After that, updates install by themselves in the background — '
          'no install screens to tap through for every release. You can '
          'turn this off in Settings any time.',
      actionLabel: 'Allow in Settings',
      cancelLabel: 'Not now',
    );
    _promptOpen = false;
    if (!allow || !mounted) return;
    _awaitingSettings = true;
    await AppUpdater.openInstallSettings();
  }

  void _reportSettingsResult(AppUpdateStatus status) {
    final on = status.silentInstall;
    ScaffoldMessenger.of(context).showSnackBar(
      SnackBar(
        content: Text(
          on
              ? 'Auto-updates are on. Legacy Tracker will update itself in '
                    'the background.'
              : 'Auto-updates are still off. You can allow installs any '
                    'time under Profile → App updates.',
        ),
      ),
    );
  }

  @override
  Widget build(BuildContext context) => widget.child;
}
