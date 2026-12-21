import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'app.dart';
import 'src/core/constants.dart';
import 'src/core/firebase_bootstrap.dart';
import 'src/features/updates/app_updater.dart';
import 'src/features/updates/update_channel.dart';

void main() async {
  WidgetsFlutterBinding.ensureInitialized();
  await SystemChrome.setPreferredOrientations([DeviceOrientation.portraitUp]);

  // The updater is configured before the first frame (the update-required gate
  // reads its state as soon as it mounts), but its checks run natively in the
  // background from here on.
  final prefs = await SharedPreferences.getInstance();
  final channel = UpdateChannel.parse(
    prefs.getString(UpdateChannelSettings.storageKey),
  );
  unawaited(
    AppUpdater.configure(AppConstants.backendBaseUrl, channel: channel),
  );

  runApp(App());

  // Firebase is only needed to register this device's FCM token; tracking
  // commands ("someone opened the map") are handled by the native tracking
  // engine directly, so no Dart background-message handler is registered —
  // that would boot a Flutter engine for every push. Starting it after the
  // first frame keeps it off the cold-start path; the token registration
  // awaits ensureFirebase() itself.
  unawaited(ensureFirebase());
}
