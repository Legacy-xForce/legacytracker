import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:legacytracker/src/data/models/ride_plan.dart';
import 'package:legacytracker/src/data/models/user_model.dart';
import 'package:legacytracker/src/data/network/checkpoint_service.dart';
import 'package:legacytracker/src/features/auth/auth_provider.dart';
import 'package:legacytracker/src/features/checkpoints/checkpoints_provider.dart';
import 'package:legacytracker/src/features/travel/calendar_ride_link_gate.dart';
import 'package:legacytracker/src/features/travel/ride_planner_screen.dart';
import 'package:provider/provider.dart';

const _channel = MethodChannel('legacytracker/ride_links');
const _event = '42';
const _driver = 'driver';
const _rider = 'rider';
const _home = 'a91331ac-fdf3-4f13-b79b-d5a21a628985';

String _rideLink(String leg) =>
    'com.legacy.legacytracker.open://app/ride?event=$_event&leg=$leg';

class _Auth extends ChangeNotifier implements AuthProvider {
  @override
  bool isAuthenticated = false;
  @override
  UserProfile? profile = UserProfile(id: _driver, name: 'Driver');
  @override
  String? get calendarAccessToken => isAuthenticated ? 'calendar-read' : null;
  @override
  String? get accessToken => isAuthenticated ? 'tracker-access' : null;
  @override
  Future<String> freshAccessToken() async => 'tracker-access';

  void finishSignIn() {
    isAuthenticated = true;
    notifyListeners();
  }

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

http.Response _json(Object body, [int status = 200]) => http.Response(
  jsonEncode(body),
  status,
  headers: {'content-type': 'application/json'},
);

void main() {
  testWidgets(
    'a cold ride link survives sign-in and a warm link opens the return plan',
    (tester) async {
      final auth = _Auth();
      final messenger = tester.binding.defaultBinaryMessenger;
      String? pending = _rideLink('outbound');
      messenger.setMockMethodCallHandler(_channel, (call) async {
        expect(call.method, 'takePending');
        final link = pending;
        pending = null;
        return link;
      });
      final loadedLegs = <String>[];
      final requests = <Map<String, dynamic>>[];
      final checkpoints = CheckpointsProvider(
        service: CheckpointService(baseUrl: 'https://tracker.test'),
      );
      addTearDown(() {
        checkpoints.dispose();
        auth.dispose();
      });

      try {
        Future<http.Response> respond(http.Request request) async {
          switch (request.url.path) {
            case '/events/$_event/ride-draft':
              expect(request.headers['authorization'], 'Bearer calendar-read');
              final leg = request.url.queryParameters['leg']!;
              loadedLegs.add(leg);
              return _json({
                'title': 'Calendar dinner',
                'address': 'Dinner venue',
                'point': {'latitude': 43.7, 'longitude': 10.4},
                'participants': [
                  {
                    'id': 1,
                    'authId': _driver,
                    'name': 'Driver',
                    'role': 'driver',
                    'passengerSeats': leg == 'return' ? 1 : 2,
                    'driverId': null,
                  },
                  {
                    'id': 2,
                    'authId': _rider,
                    'name': 'Rider',
                    'role': 'passenger',
                    'passengerSeats': 0,
                    'driverId': 1,
                  },
                ],
              });
            case '/api/v1/rides/profiles':
              expect(request.headers['authorization'], 'Bearer tracker-access');
              expect(request.url.queryParameters['ids'], '$_driver,$_rider');
              return _json([
                {'id': _driver, 'home_checkpoint_id': _home},
                {'id': _rider, 'home_checkpoint_id': _home},
              ]);
            case '/api/v1/rides/optimize':
              expect(request.headers['authorization'], 'Bearer tracker-access');
              final body = jsonDecode(request.body) as Map<String, dynamic>;
              requests.add(body);
              return _json({
                'direction': body['trip']['direction'],
                'depart_at': '2026-12-29T12:00:00Z',
                'place': {'label': 'Dinner venue'},
                'routes': [
                  {
                    'driver_id': _driver,
                    'seats_used': 1,
                    'seats_total': 2,
                    'total_duration_s': 300,
                    'total_distance_m': 1900,
                    'direct_duration_s': 300,
                    'polyline': '',
                    'google_maps_url': 'https://www.google.com/maps',
                    'stops': [],
                  },
                ],
              });
            case '/api/v1/mapbox/token':
              // Keep the map SDK out of the platform test.
              return _json({'error': 'No test map token'}, 503);
            default:
              fail('Unexpected HTTP request ${request.url}');
          }
        }

        await tester.pumpWidget(
          MultiProvider(
            providers: [
              ChangeNotifierProvider<AuthProvider>.value(value: auth),
              ChangeNotifierProvider<CheckpointsProvider>.value(
                value: checkpoints,
              ),
            ],
            child: MaterialApp(
              home: CalendarRideLinkGate(
                createClient: () => MockClient(respond),
                child: const Scaffold(body: Text('Tracker home')),
              ),
            ),
          ),
        );
        await tester.pump();
        expect(find.text('Tracker home'), findsOneWidget);
        expect(loadedLegs, isEmpty);

        auth.finishSignIn();
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 400));
        await tester.pumpAndSettle();
        RidePlannerScreen screen() =>
            tester.widget(find.byType(RidePlannerScreen));
        expect(screen().controller.eventTitle, 'Calendar dinner');
        expect(screen().controller.canPlan, isTrue);
        expect(screen().controller.direction, RideDirection.toPlace);
        expect(screen().controller.plan?.cars.single.driverId, _driver);
        expect(loadedLegs, ['outbound']);
        expect(requests.single['trip']['direction'], 'to_place');
        expect(requests.single['participants'].first['origin'], {
          'source': 'home',
        });

        pending = _rideLink('return');
        await messenger.handlePlatformMessage(
          _channel.name,
          const StandardMethodCodec().encodeMethodCall(
            const MethodCall('available'),
          ),
          (_) {},
        );
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 400));
        await tester.pumpAndSettle();
        expect(find.byType(RidePlannerScreen), findsOneWidget);
        expect(screen().controller.direction, RideDirection.fromPlace);
        expect(screen().controller.plan?.cars.single.driverId, _driver);
        expect(loadedLegs, ['outbound', 'return']);
        expect(requests.last['trip']['direction'], 'from_place');
        expect(requests.last['participants'].first['passenger_seats'], 1);
      } finally {
        await tester.pumpWidget(const SizedBox.shrink());
        await tester.pumpAndSettle();
        messenger.setMockMethodCallHandler(_channel, null);
      }
    },
  );
}
