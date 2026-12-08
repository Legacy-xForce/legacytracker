import 'dart:convert';

import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:http/http.dart' as http;
import 'package:shared_preferences/shared_preferences.dart';

import 'api_client.dart';

/// Long-lived upload credentials for the native tracking engine.
class DeviceCredentials {
  const DeviceCredentials({
    required this.deviceId,
    required this.token,
    required this.userId,
  });

  final String deviceId;
  final String token;
  final String userId;

  /// Value for the engine's `Authorization` header.
  String get authHeader => 'Device $token';
}

/// Whether this install still holds the account's upload credential.
class DeviceStatus {
  const DeviceStatus({required this.active, required this.replaced});

  final bool active;
  final bool replaced;
}

/// The account signed in on another phone, which took this install's
/// credential away. Registering again would take it back, so the app signs
/// out instead.
class DeviceReplacedException implements Exception {
  const DeviceReplacedException();

  @override
  String toString() => 'Signed in on another phone';
}

/// Registers this install with the server. The native engine uploads while
/// the app is closed — possibly for days — so it can't depend on the
/// short-lived session JWT; it presents a revocable device token instead.
class DeviceService {
  DeviceService({required String baseUrl, http.Client? httpClient})
    : _client = ApiClient(baseUrl: baseUrl, httpClient: httpClient);

  final ApiClient _client;

  Future<DeviceCredentials> register(
    String accessToken, {
    required String userId,
    required String platform,
    String? replaces,
  }) async {
    final response = await _client.send(
      () => _client.httpClient.post(
        _client.uri('/api/v1/devices'),
        headers: _client.headers(accessToken, json: true),
        body: jsonEncode({'platform': platform, 'replaces': ?replaces}),
      ),
    );
    if (response.statusCode == 409) {
      throw const DeviceReplacedException();
    }
    if (response.statusCode != 200) {
      throw Exception('Device registration failed (${response.statusCode})');
    }
    final body = ApiClient.json(response);
    return DeviceCredentials(
      deviceId: body['device_id'] as String,
      token: body['device_token'] as String,
      userId: userId,
    );
  }

  /// Whether [deviceId] still holds the account's credential. Null when the
  /// server can't be asked (offline, expired session): nothing changes then.
  Future<DeviceStatus?> status(String accessToken, String deviceId) async {
    try {
      final response = await _client.send(
        () => _client.httpClient.get(
          _client.uri('/api/v1/devices/$deviceId/status'),
          headers: _client.headers(accessToken),
        ),
      );
      if (response.statusCode != 200) return null;
      final body = ApiClient.json(response);
      return DeviceStatus(
        active: body['active'] == true,
        replaced: body['replaced'] == true,
      );
    } catch (_) {
      return null;
    }
  }

  /// Revokes [credentials] using the device token itself, so sign-out works
  /// even when the session JWT has already expired. [authHeader] overrides
  /// the stored token with the engine's current, rotated one.
  Future<void> unregister(
    DeviceCredentials credentials, {
    String? authHeader,
  }) async {
    await _client.send(
      () => _client.httpClient.delete(
        _client.uri('/api/v1/devices/${credentials.deviceId}'),
        headers: {'authorization': authHeader ?? credentials.authHeader},
      ),
    );
  }

  void close() => _client.close();
}

/// Where the device token itself lives. The token can upload for days while
/// the app is closed, so it gets the same secure storage as the OIDC grant;
/// the id and user stay in ordinary preferences. Tests swap in their own.
abstract interface class DeviceSecretStore {
  Future<String?> read();
  Future<void> write(String value);
  Future<void> delete();
}

class SecureDeviceSecretStore implements DeviceSecretStore {
  const SecureDeviceSecretStore();

  static const _secure = FlutterSecureStorage(
    iOptions: IOSOptions(
      accessibility: KeychainAccessibility.first_unlock_this_device,
    ),
  );
  static const _key = 'lt_device_token';

  @override
  Future<String?> read() => _secure.read(key: _key);

  @override
  Future<void> write(String value) => _secure.write(key: _key, value: value);

  @override
  Future<void> delete() => _secure.delete(key: _key);
}

/// Persists [DeviceCredentials] so registration happens once per install and
/// account rather than on every launch. The token stored here is the one
/// issued at registration: the server rotates it through the native engine's
/// uploads, so the engine holds the live copy (see `TrackingEngine.configure`).
class DeviceCredentialStore {
  DeviceCredentialStore._();

  static const _idKey = 'lt_device_id';
  static const _userKey = 'lt_device_user';

  /// The token's secure backend. Overridable so tests need no platform plugin.
  static DeviceSecretStore secrets = const SecureDeviceSecretStore();

  static Future<DeviceCredentials?> load(SharedPreferences prefs) async {
    final id = prefs.getString(_idKey);
    final user = prefs.getString(_userKey);
    // Older installs kept the token next to the id: move it out of plain
    // preferences the first time it is read.
    const legacyKey = 'lt_device_token';
    final legacy = prefs.getString(legacyKey);
    if (legacy != null) {
      await secrets.write(legacy);
      await prefs.remove(legacyKey);
    }
    final token = await secrets.read();
    if (id == null || token == null || user == null) return null;
    return DeviceCredentials(deviceId: id, token: token, userId: user);
  }

  static Future<void> save(
    SharedPreferences prefs,
    DeviceCredentials credentials,
  ) async {
    await prefs.setString(_idKey, credentials.deviceId);
    await prefs.setString(_userKey, credentials.userId);
    await secrets.write(credentials.token);
  }

  static Future<void> clear(SharedPreferences prefs) async {
    await prefs.remove(_idKey);
    await prefs.remove(_userKey);
    await secrets.delete();
  }
}
