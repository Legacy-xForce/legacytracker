import 'package:http/http.dart' as http;

import '../models/calendar_event.dart';
import '../models/calendar_ride.dart';
import 'api_client.dart';

class CalendarException implements Exception {
  CalendarException(this.message, {this.noAccess = false});

  final String message;

  /// The calendar refused the token (401/403): the account has no calendar
  /// access. Not an error to show; the overlay just isn't offered.
  final bool noAccess;

  @override
  String toString() => message;
}

/// Reads events from Legacy Calendar with the tracker's own access token.
class CalendarService {
  CalendarService({required String baseUrl, http.Client? httpClient})
    : _client = ApiClient(baseUrl: baseUrl, httpClient: httpClient);

  final ApiClient _client;

  /// Events overlapping [from]..[to]. `/events/upcoming` isn't used: it says
  /// nothing about events that have already started but not ended.
  Future<List<CalendarEvent>> list(
    String accessToken, {
    required DateTime from,
    required DateTime to,
  }) async {
    final http.Response response;
    try {
      response = await _client.send(
        () => _client.httpClient.get(
          _client.uri(
            '/events',
            queryParameters: {
              'start': from.toUtc().toIso8601String(),
              'end': to.toUtc().toIso8601String(),
            },
          ),
          headers: _client.headers(accessToken),
        ),
      );
    } on ApiException {
      throw CalendarException('Unable to reach the calendar.');
    }
    if (response.statusCode == 401 || response.statusCode == 403) {
      throw CalendarException('No calendar access.', noAccess: true);
    }
    if (response.statusCode != 200) {
      throw CalendarException('Calendar error (${response.statusCode}).');
    }
    try {
      final items = ApiClient.jsonValue(response) as List<dynamic>;
      return [
        for (final item in items)
          if (item is Map<String, dynamic>) ?CalendarEvent.tryParse(item),
      ];
    } on Object {
      throw CalendarException('Unexpected calendar response.');
    }
  }

  Future<CalendarRideDraft> rideDraft(
    String token,
    CalendarRideLink link,
  ) async {
    final response = await _client.send(
      () => _client.httpClient.get(
        _client.uri(
          '/events/${link.event}/ride-draft',
          queryParameters: {'leg': link.leg},
        ),
        headers: _client.headers(token),
      ),
    );
    if (response.statusCode == 401 || response.statusCode == 403) {
      throw CalendarException(
        'This account cannot plan rides for this event.',
        noAccess: true,
      );
    }
    if (response.statusCode != 200) {
      throw CalendarException('Could not load the event ride from Calendar.');
    }
    return CalendarRideDraft.fromJson(ApiClient.json(response));
  }

  void close() => _client.close();
}
