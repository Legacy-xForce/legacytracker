import 'package:http/http.dart' as http;

import '../models/leaderboard_entry.dart';
import 'api_client.dart';

class LeaderboardService {
  LeaderboardService({required String baseUrl, http.Client? httpClient})
    : _client = ApiClient(
        baseUrl: baseUrl,
        httpClient: httpClient,
        // Every trip in the period is rebuilt server-side; a long custom range
        // takes a moment.
        timeout: const Duration(seconds: 20),
      );

  final ApiClient _client;

  /// Who travelled furthest between [from] and [to], furthest first.
  Future<List<LeaderboardEntry>> fetch(
    String accessToken, {
    required DateTime from,
    required DateTime to,
  }) async {
    final response = await _client.send(
      () => _client.httpClient.get(
        _client.uri(
          '/api/v1/leaderboard',
          queryParameters: {
            'from': from.toUtc().toIso8601String(),
            'to': to.toUtc().toIso8601String(),
          },
        ),
        headers: _client.headers(accessToken),
      ),
    );

    if (response.statusCode != 200) {
      throw Exception('Unable to fetch the leaderboard: ${response.body}');
    }
    final data = ApiClient.json(response);
    return [
      for (final raw in data['entries'] as List<dynamic>? ?? const [])
        ?LeaderboardEntry.fromJson(raw as Map<String, dynamic>),
    ];
  }

  void close() => _client.close();
}
