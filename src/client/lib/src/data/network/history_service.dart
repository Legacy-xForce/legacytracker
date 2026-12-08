import 'package:http/http.dart' as http;

import '../models/location_session.dart';
import 'api_client.dart';

/// The user whose history was requested has switched off sharing with us.
class NotSharingException implements Exception {
  const NotSharingException();

  @override
  String toString() => "This user isn't sharing their location with you.";
}

class HistoryService {
  HistoryService({required String baseUrl, http.Client? httpClient})
    : _client = ApiClient(
        baseUrl: baseUrl,
        httpClient: httpClient,
        timeout: const Duration(seconds: 10),
      );

  final ApiClient _client;

  Future<List<LocationSession>> fetchHistory(
    String accessToken, {
    required String userId,
    required DateTime from,
    required DateTime to,
    bool includePoints = true,
  }) async {
    final response = await _client.send(
      () => _client.httpClient.get(
        _client.uri(
          '/api/v1/history',
          queryParameters: {
            'user_id': userId,
            'from': from.toUtc().toIso8601String(),
            'to': to.toUtc().toIso8601String(),
            if (!includePoints) 'points': 'false',
          },
        ),
        headers: _client.headers(accessToken),
      ),
    );

    if (response.statusCode == 403 && response.body.contains('"not_sharing"')) {
      throw const NotSharingException();
    }
    if (response.statusCode != 200) {
      throw Exception('Unable to fetch history: ${response.body}');
    }

    final data = ApiClient.json(response);
    final sessions = List<Map<String, dynamic>>.from(
      data['sessions'] as List<dynamic>,
    );
    return sessions.map(LocationSession.fromJson).toList();
  }

  /// Erases the signed-in user's own stored points from [from] to [to] (both
  /// inclusive) and returns how many were removed. A trip is its start..end
  /// window, a day is the whole day. Nobody else's history can be deleted, so
  /// there is no user to name.
  Future<int> deleteHistory(
    String accessToken, {
    required DateTime from,
    required DateTime to,
  }) async {
    final response = await _client.send(
      () => _client.httpClient.delete(
        _client.uri(
          '/api/v1/history',
          queryParameters: {
            'from': from.toUtc().toIso8601String(),
            'to': to.toUtc().toIso8601String(),
          },
        ),
        headers: _client.headers(accessToken),
      ),
    );

    if (response.statusCode != 200) {
      throw Exception('Unable to delete history: ${response.body}');
    }
    final data = ApiClient.json(response);
    return (data['deleted'] as num?)?.toInt() ?? 0;
  }

  void close() => _client.close();
}
