import 'dart:convert';

import 'package:http/http.dart' as http;

import '../models/ride_plan.dart';
import 'api_client.dart';

/// Why a person's start or end could not be worked out.
class RideProblem {
  const RideProblem({
    required this.userId,
    required this.field,
    required this.reason,
  });

  final String userId;

  /// `origin` or `destination`.
  final String field;

  /// `no_home_set`, `no_live_location` or `unknown_checkpoint`.
  final String reason;
}

enum RideRefusalKind {
  /// Someone's live position was asked for, but they hide it from us.
  notSharing,

  /// Someone has no usable start or end (no home, no position).
  unresolvable,

  /// No arrangement of the cars carries everybody.
  noFeasiblePlan,

  /// A participant or the place does not exist (any more).
  unknown,

  /// The server rejected the request itself.
  invalid,
}

/// The server understood the request and said there is no plan. It carries the
/// facts, so the screen can name the people involved; [message] is the generic
/// fallback.
class RideRefusal extends ApiException {
  RideRefusal(
    this.kind,
    super.message, {
    super.status,
    this.userIds = const [],
    this.problems = const [],
    this.warningCodes = const [],
  });

  final RideRefusalKind kind;
  final List<String> userIds;
  final List<RideProblem> problems;
  final List<String> warningCodes;
}

/// Calculates group routes and manages the account’s saved trips.
class RideService {
  RideService({required String baseUrl, http.Client? httpClient})
    : _api = ApiClient(
        baseUrl: baseUrl,
        httpClient: httpClient,
        // Asking phones for a fresh position can take up to 25 s on the
        // server.
        timeout: const Duration(seconds: 40),
      );

  final ApiClient _api;

  void close() => _api.close();

  static const _savedPath = '/api/v1/rides/saved';

  Future<List<SavedRideSummary>> listSaved(String accessToken) async {
    final body = await _savedResponse(
      () => _api.httpClient.get(
        _api.uri(_savedPath),
        headers: _api.headers(accessToken),
      ),
      200,
      'Could not load saved trips.',
    );
    return [
      for (final trip in body['trips'] as List<dynamic>)
        SavedRideSummary.fromJson(trip as Map<String, dynamic>),
    ];
  }

  Future<RideRequest> fetchSaved(String accessToken, String id) async {
    final body = await _savedResponse(
      () => _api.httpClient.get(
        _api.uri('$_savedPath/${Uri.encodeComponent(id)}'),
        headers: _api.headers(accessToken),
      ),
      200,
      'Could not open this trip.',
    );
    return RideRequest.fromJson(body['setup'] as Map<String, dynamic>);
  }

  Future<SavedRideSummary> save(
    String accessToken,
    String name,
    RideRequest setup, {
    String? id,
  }) async {
    final path = id == null
        ? _savedPath
        : '$_savedPath/${Uri.encodeComponent(id)}';
    final write = id == null ? _api.httpClient.post : _api.httpClient.put;
    final body = await _savedResponse(
      () => write(
        _api.uri(path),
        headers: _api.headers(accessToken, json: true),
        body: jsonEncode({'name': name, 'setup': setup.toJson()}),
      ),
      id == null ? 201 : 200,
      'Could not save this trip.',
    );
    return SavedRideSummary.fromJson(body);
  }

  Future<Map<String, dynamic>> _savedResponse(
    Future<http.Response> Function() send,
    int expectedStatus,
    String fallback,
  ) async {
    final response = await _api.send(send);
    if (response.statusCode != expectedStatus) {
      throw ApiException(
        ApiClient.serverMessage(response) ?? fallback,
        status: response.statusCode,
      );
    }
    return ApiClient.json(response);
  }

  Future<RidePlan> optimize(String accessToken, RideRequest request) async {
    final response = await _api.send(
      () => _api.httpClient.post(
        _api.uri('/api/v1/rides/optimize'),
        headers: _api.headers(accessToken, json: true),
        body: jsonEncode(request.toJson()),
      ),
    );
    if (response.statusCode == 200) {
      try {
        return RidePlan.fromJson(ApiClient.json(response));
      } catch (_) {
        throw ApiException('The server sent a plan this app cannot read.');
      }
    }
    throw _refusal(response);
  }

  Never _refusal(http.Response response) {
    Map<String, dynamic> body = const {};
    try {
      body = ApiClient.json(response);
    } catch (_) {}
    final status = response.statusCode;
    final error = body['error'] as String?;
    List<String> strings(Object? value) => [
      for (final item in (value as List<dynamic>? ?? const [])) '$item',
    ];

    if (status == 403 && error == 'not_sharing') {
      throw RideRefusal(
        RideRefusalKind.notSharing,
        'Someone hides their location from you.',
        status: status,
        userIds: strings(body['user_ids']),
      );
    }
    if (status == 422 && error == 'unresolvable_location') {
      throw RideRefusal(
        RideRefusalKind.unresolvable,
        'Someone has no start or end to plan with.',
        status: status,
        problems: [
          for (final item in (body['problems'] as List<dynamic>? ?? const []))
            RideProblem(
              userId: (item as Map<String, dynamic>)['user_id'] as String,
              field: item['field'] as String? ?? 'origin',
              reason: item['reason'] as String? ?? '',
            ),
        ],
      );
    }
    if (status == 422 && error == 'no_feasible_plan') {
      throw RideRefusal(
        RideRefusalKind.noFeasiblePlan,
        'No arrangement of these cars works.',
        status: status,
        warningCodes: [
          for (final item in (body['warnings'] as List<dynamic>? ?? const []))
            (item as Map<String, dynamic>)['code'] as String? ?? '',
        ],
      );
    }
    if (status == 404) {
      throw RideRefusal(
        RideRefusalKind.unknown,
        'Someone in the plan, or the place, no longer exists.',
        status: status,
        userIds: strings(body['user_ids']),
      );
    }
    if (status == 400) {
      throw RideRefusal(
        RideRefusalKind.invalid,
        error ?? 'The plan could not be understood.',
        status: status,
      );
    }
    if (status == 403) {
      throw ApiException(
        error ?? 'You are not allowed to plan rides.',
        status: status,
      );
    }
    throw ApiException(
      'Something went wrong ($status). Try again.',
      status: status,
    );
  }
}

/// Checks Calendar identities without waiting for the live map roster.
extension CalendarRideProfiles on RideService {
  Future<Map<String, String?>> rideProfiles(
    String token,
    List<String> ids,
  ) async {
    final profiles = <String, String?>{};
    for (var start = 0; start < ids.length; start += 25) {
      final response = await _api.send(
        () => _api.httpClient.get(
          _api.uri(
            '/api/v1/rides/profiles',
            queryParameters: {'ids': ids.skip(start).take(25).join(',')},
          ),
          headers: _api.headers(token),
        ),
      );
      if (response.statusCode != 200) {
        throw ApiException(
          'Could not check the Tracker profiles for this event.',
        );
      }
      for (final profile in ApiClient.jsonValue(response) as List) {
        profiles[profile['id'] as String] =
            profile['home_checkpoint_id'] as String?;
      }
    }
    return profiles;
  }
}
