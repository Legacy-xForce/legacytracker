import 'package:http/http.dart' as http;

import 'api_client.dart';

/// A forced refresh that failed, with a message safe to show to the user.
class LocationRefreshException implements Exception {
  LocationRefreshException(this.message);

  /// What the user sees when the phone couldn't be reached.
  static const unreachableMessage =
      'Unable to reach device for location update. The device may be '
      'offline or in battery saver mode.';

  final String message;

  @override
  String toString() => message;
}

/// Asks the server to wake another user's phone for a fresh position.
class LocationRefreshService {
  LocationRefreshService({required String baseUrl, http.Client? httpClient})
    : _client = ApiClient(
        baseUrl: baseUrl,
        httpClient: httpClient,
        // The server answers once the phone has reported in, or after ~25 s,
        // so the client waits a little longer than that before giving up.
        timeout: const Duration(seconds: 35),
      );

  final ApiClient _client;

  /// Completes once [userId]'s phone has uploaded a fresh position (it also
  /// reaches us over the realtime stream). Throws [LocationRefreshException]
  /// when it doesn't.
  Future<void> refresh(
    String accessToken,
    String userId, {
    required String name,
  }) async {
    final http.Response response;
    try {
      response = await _client.send(
        () => _client.httpClient.post(
          _client.uri(
            '/api/v1/users/${Uri.encodeComponent(userId)}/location-refresh',
          ),
          headers: _client.headers(accessToken),
        ),
      );
    } on ApiException {
      throw LocationRefreshException(
        'Unable to reach the server. Check your connection and try again.',
      );
    }
    if (response.statusCode == 200) return;
    if (response.statusCode == 403 &&
        ApiClient.serverMessage(response) == 'not_sharing') {
      throw LocationRefreshException(
        "$name isn't sharing their location with you.",
      );
    }
    throw LocationRefreshException(LocationRefreshException.unreachableMessage);
  }

  void close() => _client.close();
}
