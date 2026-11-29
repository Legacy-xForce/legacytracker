import 'dart:io' show Platform;

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';

/// Dart side of the Android launcher icon switch (android/.../IconChannel.kt).
///
/// iOS needs no switch: the system handles the Any / Dark / Tinted slots.
class AppIcon {
  AppIcon._();

  static const MethodChannel _methods = MethodChannel('legacytracker/app_icon');

  /// Lets tests exercise the channel calls on the host platform.
  @visibleForTesting
  static bool? debugSupportedOverride;

  static bool get isSupported =>
      debugSupportedOverride ?? (!kIsWeb && Platform.isAndroid);

  static Future<AppIconChoice> current() async {
    final value = await _invoke<String>('current');
    return AppIconChoice.fromValue(value);
  }

  static Future<void> select(AppIconChoice choice) =>
      _invoke<void>('select', {'icon': choice.value});

  static Future<T?> _invoke<T>(
    String method, [
    Map<String, Object?>? arguments,
  ]) async {
    if (!isSupported) return null;
    try {
      return await _methods.invokeMethod<T>(method, arguments);
    } on MissingPluginException {
      return null;
    }
  }
}

enum AppIconChoice {
  defaultIcon('default', 'Default'),
  light('light', 'Light'),
  blue('blue', 'Blue'),
  pink('pink', 'Pink');

  const AppIconChoice(this.value, this.label);

  final String value;
  final String label;

  static AppIconChoice fromValue(String? value) =>
      AppIconChoice.values
          .where((choice) => choice.value == value)
          .firstOrNull ??
      AppIconChoice.defaultIcon;
}
