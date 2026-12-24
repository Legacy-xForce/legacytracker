import 'dart:convert';

import 'package:http/http.dart' as http;

import 'api_client.dart';

typedef NotificationCheckpoint = ({String id, String name, String emoji});
typedef NotificationUser = ({
  String id,
  String name,
  bool includeNewCheckpoints,
  Set<String> checkpointIds,
});

class CheckpointNotificationPreferences {
  CheckpointNotificationPreferences.fromJson(Map<String, dynamic> json)
    : enabled = json['enabled'] as bool,
      pushAvailable = json['push_available'] as bool,
      checkpoints = (json['checkpoints'] as List).map((value) {
        final checkpoint = value as Map<String, dynamic>;
        return (
          id: checkpoint['id'] as String,
          name: checkpoint['name'] as String,
          emoji: checkpoint['emoji'] as String,
        );
      }).toList(),
      users = (json['users'] as List).map((value) {
        final user = value as Map<String, dynamic>;
        return (
          id: user['id'] as String,
          name: user['name'] as String,
          includeNewCheckpoints: user['include_new_checkpoints'] as bool,
          checkpointIds: (user['checkpoint_ids'] as List)
              .cast<String>()
              .toSet(),
        );
      }).toList();

  final bool enabled;
  final bool pushAvailable;
  final List<NotificationCheckpoint> checkpoints;
  final List<NotificationUser> users;
}

class CheckpointNotificationService {
  CheckpointNotificationService({required String baseUrl})
    : _api = ApiClient(baseUrl: baseUrl);

  final ApiClient _api;
  static const _path = '/api/v1/checkpoint-notifications';

  Future<CheckpointNotificationPreferences> load(String token) async {
    return _decode(
      await _api.send(
        () =>
            _api.httpClient.get(_api.uri(_path), headers: _api.headers(token)),
      ),
    );
  }

  Future<CheckpointNotificationPreferences> setEnabled(
    String token,
    bool value,
  ) => _change(token, {'enabled': value});

  Future<CheckpointNotificationPreferences> includeNewCheckpoints(
    String token,
    String userId,
    bool value,
  ) => _change(token, {'user_id': userId, 'include_new_checkpoints': value});

  Future<CheckpointNotificationPreferences> select(
    String token, {
    required List<String> userIds,
    required List<String> checkpointIds,
    required bool selected,
  }) => _change(token, {
    'user_ids': userIds,
    'checkpoint_ids': checkpointIds,
    'selected': selected,
  });

  Future<CheckpointNotificationPreferences> _change(
    String token,
    Map<String, dynamic> change,
  ) async {
    return _decode(
      await _api.send(
        () => _api.httpClient.patch(
          _api.uri(_path),
          headers: _api.headers(token, json: true),
          body: jsonEncode(change),
        ),
      ),
    );
  }

  CheckpointNotificationPreferences _decode(http.Response response) {
    if (response.statusCode != 200) {
      throw ApiException(
        ApiClient.serverMessage(response) ??
            'Unable to load checkpoint notifications. Try again.',
        status: response.statusCode,
      );
    }
    return CheckpointNotificationPreferences.fromJson(ApiClient.json(response));
  }

  void close() => _api.close();
}
