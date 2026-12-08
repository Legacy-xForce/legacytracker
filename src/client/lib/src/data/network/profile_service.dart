import 'package:http/http.dart' as http;

import '../models/user_model.dart';
import 'api_client.dart';

class ProfileService {
  ProfileService({required String baseUrl, http.Client? httpClient})
    : _client = ApiClient(
        baseUrl: baseUrl,
        httpClient: httpClient,
        timeout: const Duration(seconds: 10),
      );

  final ApiClient _client;

  Future<UserProfile> fetchProfile(String accessToken) async {
    final response = await _client.send(
      () => _client.httpClient.get(
        _client.uri('/api/v1/profile'),
        headers: _client.headers(accessToken),
      ),
    );

    if (response.statusCode != 200) {
      throw Exception('Unable to fetch profile: ${response.body}');
    }

    return UserProfile.fromJson(ApiClient.json(response));
  }

  void close() => _client.close();
}
