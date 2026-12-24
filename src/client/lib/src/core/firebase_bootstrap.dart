import 'package:firebase_core/firebase_core.dart';
import 'package:firebase_messaging/firebase_messaging.dart';
import 'package:flutter/foundation.dart';

import '../../firebase_options.dart';

Future<void>? _initialization;

/// Initializes Firebase once, on first use.
///
/// [main] starts this after the first frame so a cold start never waits for
/// it; anything that needs Firebase (FCM token registration) awaits the same
/// future, so the order cannot race.
Future<void> ensureFirebase() => _initialization ??= _initialize();

Future<void> _initialize() async {
  try {
    await Firebase.initializeApp(
      options: DefaultFirebaseOptions.currentPlatform,
    );
    if (defaultTargetPlatform == TargetPlatform.iOS) {
      await FirebaseMessaging.instance
          .setForegroundNotificationPresentationOptions(
            alert: true,
            sound: true,
          );
    }
  } catch (_) {
    // Firebase not configured; live-mode pushes will be unavailable.
  }
}
