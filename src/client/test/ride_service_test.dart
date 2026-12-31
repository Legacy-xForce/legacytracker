import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:legacytracker/src/core/polyline.dart';
import 'package:legacytracker/src/data/models/ride_plan.dart';
import 'package:legacytracker/src/data/network/api_client.dart';
import 'package:legacytracker/src/data/network/ride_service.dart';

const _json = {'content-type': 'application/json; charset=utf-8'};

// Produced by the server's own encoder for Florence, Pisa and Siena.
const _line = r'_onnrAo~~mT~kzAfdcs@~`tWwsuw@';

Map<String, dynamic> _planJson({
  String direction = 'to_place',
  String routing = 'osrm',
  List<Map<String, dynamic>> warnings = const [],
}) => {
  'direction': direction,
  'mode': 'balanced_detours',
  'depart_at': '2026-10-20T19:30:00.000Z',
  'place': {'label': 'Lakeside Cabin', 'latitude': 43.9, 'longitude': 11.5},
  'objective_value': 3120,
  'optimal': true,
  'routing': routing,
  'routes': [
    {
      'driver_id': 'ann',
      'seats_used': 1,
      'seats_total': 3,
      'total_duration_s': 3120,
      'total_distance_m': 41800,
      'direct_duration_s': 2700,
      'polyline': _line,
      'polyline_precision': 6,
      'google_maps_url': 'https://www.google.com/maps/dir/?api=1&origin=a',
      'stops': [
        {
          'type': 'start',
          'user_id': 'ann',
          'label': 'Ann',
          'latitude': 43.7696,
          'longitude': 11.2558,
          'eta': '2026-10-20T19:30:00.000Z',
          'leg_duration_s': 0,
          'detour_delta_s': 0,
          'location_source': 'live',
          'fix_age_s': 42,
        },
        {
          'type': 'pickup',
          'user_id': 'bob',
          'label': "Bob's flat",
          'latitude': 43.7228,
          'longitude': 10.4017,
          'eta': '2026-10-20T19:41:00.000Z',
          'leg_duration_s': 660,
          'detour_delta_s': 420,
          'location_source': 'home',
          'fix_age_s': null,
        },
        {
          'type': 'destination',
          'user_id': 'ann',
          'label': 'Lakeside Cabin',
          'latitude': 43.3188,
          'longitude': 11.3308,
          'eta': '2026-10-20T20:22:00.000Z',
          'leg_duration_s': 2400,
          'detour_delta_s': 0,
          'location_source': 'place',
          'fix_age_s': null,
          'passenger_ids': ['bob'],
        },
      ],
    },
  ],
  'warnings': warnings,
};

RideRequest _request({RideDirection direction = RideDirection.toPlace}) =>
    RideRequest(
      direction: direction,
      placeCheckpointId: 'cp-1',
      mode: RideMode.balancedDetours,
      participants: const [
        RideParticipant(userId: 'ann', isDriver: true, passengerSeats: 3),
        RideParticipant(
          userId: 'bob',
          isDriver: false,
          preferredDriverId: 'ann',
          origin: RideLocation.home(),
          destination: RideLocation.custom(
            latitude: 43.5,
            longitude: 11.1,
            label: 'Train Station',
          ),
        ),
      ],
    );

RideService _service(http.Response Function(http.Request) answer) =>
    RideService(
      baseUrl: 'https://example.test',
      httpClient: MockClient((request) async => answer(request)),
    );

void main() {
  test(
    'saves, lists and reopens the same trip setup on another client',
    () async {
      final setup = _request(direction: RideDirection.fromPlace);
      final calls = <String>[];
      Map<String, dynamic>? stored;
      http.Response server(http.Request request) {
        expect(request.headers['authorization'], 'Bearer session-token');
        calls.add('${request.method} ${request.url.path}');
        const summary = {'id': 'trip-1', 'name': 'Weekend away'};
        if (request.method == 'POST') {
          stored = jsonDecode(request.body) as Map<String, dynamic>;
          expect(stored!['name'], 'Weekend away');
          return http.Response(jsonEncode(summary), 201, headers: _json);
        }
        final data = request.url.path.endsWith('/trip-1')
            ? {...summary, 'setup': stored!['setup']}
            : {
                'trips': [summary],
              };
        return http.Response(jsonEncode(data), 200, headers: _json);
      }

      final writer = _service(server);
      final reader = _service(server);
      addTearDown(writer.close);
      addTearDown(reader.close);
      final saved = await writer.save('session-token', 'Weekend away', setup);
      final list = await reader.listSaved('session-token');
      expect(list.single.name, saved.name);
      final reopened = await reader.fetchSaved('session-token', list.single.id);
      expect(reopened.toJson(), setup.toJson());
      expect(calls, [
        'POST /api/v1/rides/saved',
        'GET /api/v1/rides/saved',
        'GET /api/v1/rides/saved/trip-1',
      ]);
    },
  );

  group('decodePolyline', () {
    test('reads precision 6 from the server', () {
      final points = decodePolyline(_line);
      expect(points, hasLength(3));
      expect(points[0].latitude, closeTo(43.7696, 1e-6));
      expect(points[0].longitude, closeTo(11.2558, 1e-6));
      expect(points[1].longitude, closeTo(10.4017, 1e-6));
      expect(points[2].latitude, closeTo(43.3188, 1e-6));
    });

    test("matches Google's documented example at precision 5", () {
      final points = decodePolyline(
        '_p~iF~ps|U_ulLnnqC_mqNvxq`@',
        precision: 5,
      );
      expect(points, hasLength(3));
      expect(points[0].latitude, closeTo(38.5, 1e-9));
      expect(points[0].longitude, closeTo(-120.2, 1e-9));
      expect(points[2].latitude, closeTo(43.252, 1e-9));
      expect(points[2].longitude, closeTo(-126.453, 1e-9));
    });

    test('is empty for nothing and refuses a truncated line', () {
      expect(decodePolyline(''), isEmpty);
      expect(() => decodePolyline('_p~iF~ps|'), throwsFormatException);
    });
  });

  group('RideRequest', () {
    test('writes the wire format the server documents', () {
      final json = _request().toJson();
      expect(json['mode'], 'balanced_detours');
      expect(json.containsKey('refresh_stale'), isFalse);
      expect(json['trip'], {
        'direction': 'to_place',
        'place': {'checkpoint_id': 'cp-1'},
      });
      final people = json['participants'] as List<dynamic>;
      expect(people[0], {
        'user_id': 'ann',
        'role': 'driver',
        'passenger_seats': 3,
      });
      expect(people[1], {
        'user_id': 'bob',
        'role': 'passenger',
        'preferred_driver_id': 'ann',
        'origin': {'source': 'home'},
        'destination': {
          'source': 'custom',
          'latitude': 43.5,
          'longitude': 11.1,
          'label': 'Train Station',
        },
      });
    });

    test('sends the departure in UTC and asks to refresh when told to', () {
      final json = RideRequest(
        direction: RideDirection.fromPlace,
        placeCheckpointId: 'cp-1',
        mode: RideMode.fastestTotal,
        refreshStale: true,
        departAt: DateTime.utc(2026, 10, 20, 19, 30),
        participants: const [
          RideParticipant(
            userId: 'ann',
            isDriver: true,
            passengerSeats: 2,
            driverRequired: true,
            destination: RideLocation.checkpoint('cp-9'),
          ),
        ],
      ).toJson();
      expect(json['refresh_stale'], isTrue);
      expect((json['trip'] as Map)['direction'], 'from_place');
      expect((json['trip'] as Map)['depart_at'], '2026-10-20T19:30:00.000Z');
      final ann = (json['participants'] as List).single as Map;
      expect(ann['driver_required'], isTrue);
      expect(ann['destination'], {
        'source': 'checkpoint',
        'checkpoint_id': 'cp-9',
      });
    });

    test('keeps seats off passengers and pins off drivers', () {
      const passenger = RideParticipant(
        userId: 'bob',
        isDriver: false,
        passengerSeats: 3,
        driverRequired: true,
      );
      const driver = RideParticipant(
        userId: 'ann',
        isDriver: true,
        preferredDriverId: 'x',
      );
      expect(passenger.toJson().keys, ['user_id', 'role']);
      expect(driver.toJson().keys, ['user_id', 'role']);
    });
  });

  group('RideService.optimize', () {
    test(
      'posts the request with the bearer token and reads the plan',
      () async {
        late http.Request seen;
        final plan = await _service((request) {
          seen = request;
          return http.Response(jsonEncode(_planJson()), 200, headers: _json);
        }).optimize('token-1', _request());

        expect(seen.method, 'POST');
        expect(seen.url.path, '/api/v1/rides/optimize');
        expect(seen.headers['authorization'], 'Bearer token-1');
        expect(seen.headers['content-type'], contains('application/json'));
        expect((jsonDecode(seen.body) as Map)['participants'], hasLength(2));

        expect(plan.direction, RideDirection.toPlace);
        expect(plan.mode, RideMode.balancedDetours);
        expect(plan.placeLabel, 'Lakeside Cabin');
        expect(plan.optimal, isTrue);
        expect(plan.estimated, isFalse);
        expect(plan.departAt, DateTime.utc(2026, 10, 20, 19, 30));
        final car = plan.cars.single;
        expect(car.driverId, 'ann');
        expect(car.seatsUsed, 1);
        expect(car.seatsTotal, 3);
        expect(car.line, hasLength(3));
        expect(car.extraMinutes, 7);
        expect(plan.totalDurationS, 3120);
        expect(plan.longestDurationS, 3120);
        expect(car.stops.map((s) => s.type), [
          RideStopType.start,
          RideStopType.pickup,
          RideStopType.destination,
        ]);
        final pickup = car.stops[1];
        expect(pickup.source, RideSource.home);
        expect(pickup.detourDeltaS, 420);
        expect(pickup.fixAgeS, isNull);
        expect(car.stops[0].fixAgeS, 42);
        expect(car.stops[2].passengerIds, ['bob']);
      },
    );

    test('reads warnings and an estimated plan', () async {
      final plan = await _service(
        (_) => http.Response(
          jsonEncode(
            _planJson(
              routing: 'estimate',
              warnings: [
                {
                  'code': 'stale_gps_location',
                  'user_id': 'bob',
                  'message': 'old',
                },
              ],
            ),
          ),
          200,
          headers: _json,
        ),
      ).optimize('t', _request());
      expect(plan.estimated, isTrue);
      expect(plan.warnings.single.code, 'stale_gps_location');
      expect(plan.warnings.single.userId, 'bob');
    });

    Future<RideRefusal> refused(int status, Object body) async {
      try {
        await _service(
          (_) => http.Response(jsonEncode(body), status, headers: _json),
        ).optimize('t', _request());
      } on RideRefusal catch (refusal) {
        return refusal;
      }
      fail('expected a refusal');
    }

    test('names who hides their location (403)', () async {
      final refusal = await refused(403, {
        'error': 'not_sharing',
        'user_ids': ['bob'],
      });
      expect(refusal.kind, RideRefusalKind.notSharing);
      expect(refusal.userIds, ['bob']);
    });

    test('lists who has no start or end (422)', () async {
      final refusal = await refused(422, {
        'error': 'unresolvable_location',
        'problems': [
          {'user_id': 'cy', 'field': 'destination', 'reason': 'no_home_set'},
        ],
      });
      expect(refusal.kind, RideRefusalKind.unresolvable);
      expect(refusal.problems.single.userId, 'cy');
      expect(refusal.problems.single.field, 'destination');
      expect(refusal.problems.single.reason, 'no_home_set');
    });

    test('says when the cars cannot carry everyone (422)', () async {
      final refusal = await refused(422, {
        'error': 'no_feasible_plan',
        'warnings': [
          {'code': 'insufficient_seats', 'message': 'not enough'},
        ],
      });
      expect(refusal.kind, RideRefusalKind.noFeasiblePlan);
      expect(refusal.warningCodes, ['insufficient_seats']);
    });

    test('reports unknown people (404) and bad requests (400)', () async {
      final unknown = await refused(404, {
        'error': 'Unknown user',
        'user_ids': ['ghost'],
      });
      expect(unknown.kind, RideRefusalKind.unknown);
      expect(unknown.userIds, ['ghost']);
      final invalid = await refused(400, {'error': 'trip.place is required'});
      expect(invalid.kind, RideRefusalKind.invalid);
      expect(invalid.message, 'trip.place is required');
    });

    test('turns other failures into a plain ApiException', () async {
      await expectLater(
        _service(
          (_) => http.Response('{"error":"This API token is read-only"}', 403),
        ).optimize('t', _request()),
        throwsA(
          isA<ApiException>()
              .having((e) => e is RideRefusal, 'is a refusal', isFalse)
              .having((e) => e.status, 'status', 403),
        ),
      );
      await expectLater(
        _service((_) => http.Response('oops', 500)).optimize('t', _request()),
        throwsA(isA<ApiException>().having((e) => e.status, 'status', 500)),
      );
    });

    test('is unreachable when the connection fails', () async {
      final service = RideService(
        baseUrl: 'https://example.test',
        httpClient: MockClient((_) async => throw http.ClientException('x')),
      );
      await expectLater(
        service.optimize('t', _request()),
        throwsA(
          isA<ApiException>().having(
            (e) => e.message,
            'message',
            kUnreachableMessage,
          ),
        ),
      );
    });

    test('does not crash on a plan it cannot read', () async {
      await expectLater(
        _service(
          (_) => http.Response('{"routes":[{"driver_id":1}]}', 200),
        ).optimize('t', _request()),
        throwsA(isA<ApiException>()),
      );
    });
  });
}
