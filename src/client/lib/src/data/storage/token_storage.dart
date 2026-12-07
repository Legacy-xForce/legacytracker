import 'dart:convert';

import 'package:flutter_secure_storage/flutter_secure_storage.dart';

/// An OpenID Connect grant: what survives a restart. Access tokens are kept
/// in memory only.
class StoredGrant {
  StoredGrant({
    required this.refreshToken,
    required this.idToken,
    required this.calendar,
    required this.userId,
    required this.username,
  });

  final String refreshToken;

  /// Sent as the hint when signing out at the OP.
  final String? idToken;

  /// Whether the grant was asked for the calendar too.
  final bool calendar;

  /// Who signed in, so the app can start offline.
  final String userId;
  final String username;

  StoredGrant withRefreshToken(String refreshToken) => StoredGrant(
    refreshToken: refreshToken,
    idToken: idToken,
    calendar: calendar,
    userId: userId,
    username: username,
  );

  Map<String, dynamic> toJson() => {
    'refresh_token': refreshToken,
    'id_token': idToken,
    'calendar': calendar,
    'user_id': userId,
    'username': username,
  };

  static StoredGrant? fromJson(Object? json) {
    if (json is! Map) return null;
    final refreshToken = json['refresh_token'];
    final userId = json['user_id'];
    if (refreshToken is! String || userId is! String) return null;
    final username = json['username'];
    final idToken = json['id_token'];
    return StoredGrant(
      refreshToken: refreshToken,
      idToken: idToken is String ? idToken : null,
      calendar: json['calendar'] == true,
      userId: userId,
      username: username is String ? username : userId,
    );
  }
}

/// Where the session lives: the OIDC grant in the platform's secure storage
/// (Keychain, Android Keystore-backed encrypted preferences).
class TokenStorage {
  TokenStorage({FlutterSecureStorage? secure})
    : _secure = secure ?? const FlutterSecureStorage(iOptions: _iosOptions);

  /// The plugin's iOS default (`whenUnlocked`) makes the grant unreadable and
  /// unwritable the moment the screen locks, and a refresh already in flight
  /// when the app is backgrounded can still finish after that: the OP rotates
  /// the token, the write fails, and the next refresh replays the spent token,
  /// which the OP revokes the grant for. `first_unlock_this_device` stays
  /// available after the first unlock following a reboot (a background-capable
  /// app needs that), without letting the token leave this phone.
  static const _iosOptions = IOSOptions(
    accessibility: KeychainAccessibility.first_unlock_this_device,
  );

  static const _grantKey = 'oidc_grant';

  final FlutterSecureStorage _secure;

  Future<StoredGrant?> loadGrant() async {
    final raw = await _secure.read(key: _grantKey);
    if (raw == null) return null;
    try {
      return StoredGrant.fromJson(jsonDecode(raw));
    } catch (_) {
      return null;
    }
  }

  Future<void> saveGrant(StoredGrant grant) =>
      _secure.write(key: _grantKey, value: jsonEncode(grant.toJson()));

  Future<void> clear() => _secure.delete(key: _grantKey);
}
