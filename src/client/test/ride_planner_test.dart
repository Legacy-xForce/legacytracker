import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:legacytracker/src/data/models/checkpoint.dart';
import 'package:legacytracker/src/data/models/ride_plan.dart';
import 'package:legacytracker/src/data/models/user_model.dart';
import 'package:legacytracker/src/data/network/leaderboard_service.dart';
import 'package:legacytracker/src/data/network/ride_service.dart';
import 'package:legacytracker/src/features/travel/ride_planner_controller.dart';
import 'package:legacytracker/src/features/travel/ride_planner_screen.dart';
import 'package:legacytracker/src/features/travel/travel_tab.dart';

// Florence, Pisa and Siena, from the server's own encoder.
const _line = r'_onnrAo~~mT~kzAfdcs@~`tWwsuw@';

Map<String, dynamic> _stop(
  String type,
  String user,
  String label,
  String eta, {
  int detour = 0,
  int? fixAge,
  List<String>? riders,
}) => {
  'type': type,
  'user_id': user,
  'label': label,
  'latitude': 43.77,
  'longitude': 11.25,
  'eta': eta,
  'leg_duration_s': 600,
  'detour_delta_s': detour,
  'location_source': 'live',
  'fix_age_s': fixAge,
  'passenger_ids': ?riders,
};

RidePlan _plan({List<Map<String, dynamic>> warnings = const [], int? fixAge}) =>
    RidePlan.fromJson({
      'direction': 'to_place',
      'mode': 'fastest_total',
      'depart_at': '2026-10-20T19:30:00.000Z',
      'place': {'label': 'Cabin'},
      'optimal': true,
      'routing': 'osrm',
      'routes': [
        {
          'driver_id': 'me',
          'seats_used': 1,
          'seats_total': 3,
          'total_duration_s': 3120,
          'total_distance_m': 41800,
          'direct_duration_s': 2700,
          'polyline': _line,
          'polyline_precision': 6,
          'google_maps_url': 'https://www.google.com/maps/dir/?api=1&x=1',
          'stops': [
            _stop(
              'start',
              'me',
              'Home',
              '2026-10-20T19:30:00.000Z',
              fixAge: fixAge,
            ),
            _stop(
              'pickup',
              'bob',
              "Bob's flat",
              '2026-10-20T19:41:00.000Z',
              detour: 420,
            ),
            _stop(
              'destination',
              'me',
              'Cabin',
              '2026-10-20T20:22:00.000Z',
              riders: ['bob'],
            ),
          ],
        },
      ],
      'warnings': warnings,
    });

/// A return trip: the car starts at the place and collects Bob and Cy there.
RidePlan _returnPlan() => RidePlan.fromJson({
  'direction': 'from_place',
  'mode': 'fastest_total',
  'depart_at': '2026-10-20T19:30:00.000Z',
  'place': {'label': 'Cabin'},
  'optimal': true,
  'routing': 'osrm',
  'routes': [
    {
      'driver_id': 'me',
      'seats_used': 2,
      'seats_total': 3,
      'total_duration_s': 3120,
      'total_distance_m': 41800,
      'direct_duration_s': 2700,
      'polyline': _line,
      'polyline_precision': 6,
      'google_maps_url': 'https://www.google.com/maps/dir/?api=1&x=1',
      'stops': [
        _stop('start', 'me', 'Cabin', '2026-10-20T19:30:00.000Z'),
        _stop(
          'pickup',
          'bob',
          'Cabin',
          '2026-10-20T19:30:00.000Z',
          detour: 240,
        ),
        _stop('pickup', 'cy', 'Cabin', '2026-10-20T19:30:00.000Z'),
        _stop('destination', 'me', 'Home', '2026-10-20T20:22:00.000Z'),
      ],
    },
  ],
  'warnings': const <Map<String, dynamic>>[],
});

class _FakeRides implements RideService {
  final List<RideRequest> requests = [];
  Object? failure;
  RidePlan plan = _plan();

  @override
  void close() {}

  @override
  Future<RidePlan> optimize(String accessToken, RideRequest request) async {
    requests.add(request);
    if (failure != null) throw failure!;
    return plan;
  }
}

Checkpoint _checkpoint(String id, String name, {String emoji = ''}) =>
    Checkpoint(
      id: id,
      name: name,
      emoji: emoji,
      latitude: 43.7,
      longitude: 11.2,
      radiusM: 60,
      canEdit: false,
    );

void main() {
  late _FakeRides rides;
  late List<Uri> opened;
  late List<String> copied;

  setUp(() {
    rides = _FakeRides();
    opened = [];
    copied = [];
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(SystemChannels.platform, (call) async {
          if (call.method == 'Clipboard.setData') {
            copied.add((call.arguments as Map)['text'] as String);
          }
          return null;
        });
  });
  tearDown(() {
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(SystemChannels.platform, null);
  });

  Future<RidePlannerController> pumpPlanner(
    WidgetTester tester, {
    bool bobSharing = true,
    bool cyHasHome = false,
  }) async {
    // The narrowest phone the app supports, tall enough to lay out the whole
    // list. Any overflow fails the test.
    tester.view.physicalSize = const Size(360, 2600);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    final controller = RidePlannerController(
      service: rides,
      getAccessToken: () => 'token',
      self: UserProfile(id: 'me', name: 'Me'),
      peers: [
        UserProfile(id: 'bob', name: 'Bob', homeCheckpointId: 'flat')
          ..sharesWithMe = bobSharing,
        UserProfile(
          id: 'cy',
          name: 'Cy',
          homeCheckpointId: cyHasHome ? 'flat' : null,
        ),
      ],
      checkpoints: [
        _checkpoint('cabin', 'Cabin', emoji: '🏔'),
        _checkpoint('flat', "Bob's flat"),
      ],
      selfHomeCheckpointId: 'flat',
      debounce: Duration.zero,
    );
    await tester.pumpWidget(
      MaterialApp(
        home: RidePlannerScreen(
          controller: controller,
          openUrl: (url) async {
            opened.add(url);
            return true;
          },
        ),
      ),
    );
    await tester.pumpAndSettle();
    return controller;
  }

  Future<void> tapKey(WidgetTester tester, String key) async {
    final finder = find.byKey(Key(key));
    await tester.ensureVisible(finder);
    await tester.pumpAndSettle();
    await tester.tap(finder);
    await tester.pumpAndSettle();
  }

  Future<void> choosePlaceAndAddBob(WidgetTester tester) async {
    await tapKey(tester, 'place-card');
    await tapKey(tester, 'place-option-cabin');
    await tapKey(tester, 'add-person');
    await tapKey(tester, 'add-member-bob');
  }

  group('setting up the trip', () {
    testWidgets('starts with you as the driver and says what is missing', (
      tester,
    ) async {
      await pumpPlanner(tester);
      expect(find.text('Group Ride Planner'), findsOneWidget);
      expect(find.text('Choose a place'), findsOneWidget);
      expect(find.text('Pick where everyone is going.'), findsOneWidget);
      expect(find.text('1 person · 1 driver · 0 passengers'), findsOneWidget);
      expect(find.text('Driver'), findsOneWidget);
      expect(find.byKey(const Key('seats-value-me')), findsOneWidget);
      expect(rides.requests, isEmpty);
    });

    testWidgets('picking a place and a person asks for a plan', (tester) async {
      await pumpPlanner(tester);
      await choosePlaceAndAddBob(tester);

      expect(find.text('🏔 Cabin'), findsOneWidget);
      expect(rides.requests, hasLength(1));
      final request = rides.requests.single;
      expect(request.direction, RideDirection.toPlace);
      expect(request.placeCheckpointId, 'cabin');
      expect(request.participants.map((p) => p.userId), ['me', 'bob']);
      expect(find.text('1 person · 1 driver · 0 passengers'), findsNothing);
      expect(find.text('2 people · 1 driver · 1 passenger'), findsOneWidget);
    });

    testWidgets('lists nobody to add once everyone is in', (tester) async {
      await pumpPlanner(tester);
      await tapKey(tester, 'add-person');
      await tapKey(tester, 'add-member-bob');
      await tapKey(tester, 'add-person');
      await tapKey(tester, 'add-member-cy');
      await tapKey(tester, 'add-person');
      expect(find.text('Everyone is already in the squad.'), findsOneWidget);
    });

    testWidgets('adds someone as a driver from the sheet', (tester) async {
      await pumpPlanner(tester);
      await tapKey(tester, 'add-person');
      await tapKey(tester, 'add-driver-bob');
      expect(find.text('2 people · 2 drivers · 0 passengers'), findsOneWidget);
    });
  });

  group('the plan', () {
    testWidgets('shows the timeline with ETAs, riders and one detour', (
      tester,
    ) async {
      await pumpPlanner(tester);
      await choosePlaceAndAddBob(tester);

      expect(find.byKey(const Key('route-me')), findsOneWidget);
      expect(find.text('You (driver)'), findsOneWidget);
      expect(find.textContaining('1 of 3 seats'), findsOneWidget);
      expect(find.textContaining('41.8 km'), findsOneWidget);
      expect(find.textContaining('+7 min for riders'), findsOneWidget);
      expect(find.text('52 min'), findsOneWidget);
      expect(find.textContaining('52 min of driving'), findsOneWidget);

      expect(find.text("Pick up Bob · Bob's flat · +7 min"), findsOneWidget);
      expect(find.text('Arrive · Cabin (with Bob)'), findsOneWidget);
      // A dropoff of the same rider would not add the detour again.
      expect(find.textContaining('+7 min'), findsNWidgets(2));
    });

    testWidgets('lists pickups at one place as a single row', (tester) async {
      await pumpPlanner(tester);
      rides.plan = _returnPlan();
      await choosePlaceAndAddBob(tester);

      expect(find.text('Pick up Bob (+4 min), Cy · Cabin'), findsOneWidget);
      expect(find.textContaining('Pick up Bob ·'), findsNothing);
      expect(find.textContaining('Pick up Cy ·'), findsNothing);
      expect(find.text('Start · Cabin'), findsOneWidget);
    });

    testWidgets('opens the maps link and copies it', (tester) async {
      await pumpPlanner(tester);
      await choosePlaceAndAddBob(tester);

      await tapKey(tester, 'open-maps-me');
      expect(
        opened.single.toString(),
        'https://www.google.com/maps/dir/?api=1&x=1',
      );

      await tapKey(tester, 'copy-link-me');
      expect(copied.single, 'https://www.google.com/maps/dir/?api=1&x=1');
      expect(find.text('Link copied.'), findsOneWidget);
    });

    testWidgets('says so when the maps app cannot be opened', (tester) async {
      tester.view.physicalSize = const Size(360, 2600);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.reset);
      final controller = RidePlannerController(
        service: rides,
        getAccessToken: () => 'token',
        self: UserProfile(id: 'me', name: 'Me'),
        peers: [UserProfile(id: 'bob', name: 'Bob')],
        checkpoints: [_checkpoint('cabin', 'Cabin')],
        selfHomeCheckpointId: null,
        debounce: Duration.zero,
      );
      await tester.pumpWidget(
        MaterialApp(
          home: RidePlannerScreen(
            controller: controller,
            openUrl: (_) async => false,
          ),
        ),
      );
      await tester.pumpAndSettle();
      await choosePlaceAndAddBob(tester);
      await tapKey(tester, 'open-maps-me');
      expect(find.text('Could not open the maps app.'), findsOneWidget);
    });

    testWidgets('warns about an old position and refreshes on demand', (
      tester,
    ) async {
      rides.plan = _plan(
        fixAge: 1500,
        warnings: [
          {'code': 'stale_gps_location', 'user_id': 'bob', 'message': 'old'},
        ],
      );
      await pumpPlanner(tester);
      await choosePlaceAndAddBob(tester);

      expect(
        find.byKey(const Key('warning-stale_gps_location')),
        findsOneWidget,
      );
      expect(find.textContaining("Bob's position is old"), findsOneWidget);
      expect(find.textContaining('position 25 min old'), findsOneWidget);

      await tapKey(tester, 'refresh-positions');
      expect(rides.requests.last.refreshStale, isTrue);
    });
  });

  group('changing the setup', () {
    testWidgets('the seat stepper asks again and stops at one seat', (
      tester,
    ) async {
      await pumpPlanner(tester);
      await choosePlaceAndAddBob(tester);
      String seats() =>
          tester.widget<Text>(find.byKey(const Key('seats-value-me'))).data!;
      expect(seats(), '3');
      await tapKey(tester, 'seats-plus-me');
      expect(seats(), '4');
      expect(rides.requests.last.participants.first.passengerSeats, 4);
      await tapKey(tester, 'seats-minus-me');
      await tapKey(tester, 'seats-minus-me');
      await tapKey(tester, 'seats-minus-me');
      expect(seats(), '1');
      final count = rides.requests.length;
      await tapKey(tester, 'seats-minus-me'); // disabled at one seat
      expect(seats(), '1');
      expect(rides.requests, hasLength(count));
    });

    testWidgets('the mode toggle changes the objective', (tester) async {
      await pumpPlanner(tester);
      await choosePlaceAndAddBob(tester);
      await tapKey(tester, 'mode-balanced');
      expect(rides.requests.last.mode, RideMode.balancedDetours);
      await tapKey(tester, 'mode-fastest');
      expect(rides.requests.last.mode, RideMode.fastestTotal);
    });

    testWidgets('a passenger can be locked to a car', (tester) async {
      await pumpPlanner(tester);
      await tapKey(tester, 'add-person');
      await tapKey(tester, 'add-driver-cy');
      await tapKey(tester, 'place-card');
      await tapKey(tester, 'place-option-cabin');
      await tapKey(tester, 'add-person');
      await tapKey(tester, 'add-member-bob');

      expect(find.text('Car: Any'), findsOneWidget);
      await tapKey(tester, 'car-selector-bob');
      await tapKey(tester, 'car-option-cy');
      expect(find.text('Car: Cy'), findsOneWidget);
      final bob = rides.requests.last.participants.firstWhere(
        (p) => p.userId == 'bob',
      );
      expect(bob.preferredDriverId, 'cy');
    });

    testWidgets('the member menu changes the role and removes people', (
      tester,
    ) async {
      await pumpPlanner(tester);
      await choosePlaceAndAddBob(tester);

      await tapKey(tester, 'member-menu-bob');
      await tester.tap(find.byKey(const Key('member-role-bob')));
      await tester.pumpAndSettle();
      expect(find.text('2 people · 2 drivers · 0 passengers'), findsOneWidget);

      await tapKey(tester, 'member-menu-bob');
      await tester.tap(find.byKey(const Key('member-remove-bob')));
      await tester.pumpAndSettle();
      expect(find.text('1 person · 1 driver · 0 passengers'), findsOneWidget);
      expect(find.text('Add the people who are riding.'), findsOneWidget);
    });

    testWidgets('a time can be set and cleared', (tester) async {
      await pumpPlanner(tester);
      await choosePlaceAndAddBob(tester);
      expect(find.text('Leave now'), findsOneWidget);
      await tapKey(tester, 'depart-pill');
      await tester.tap(find.text('OK'));
      await tester.pumpAndSettle();
      expect(find.textContaining('Leave '), findsOneWidget);
      expect(find.text('Leave now'), findsNothing);
      expect(rides.requests.last.departAt, isNotNull);
      await tapKey(tester, 'depart-clear');
      expect(find.text('Leave now'), findsOneWidget);
      expect(rides.requests.last.departAt, isNull);
    });
  });

  group('going back', () {
    testWidgets('drops everyone at their own home', (tester) async {
      await pumpPlanner(tester, cyHasHome: true);
      await choosePlaceAndAddBob(tester);
      await tapKey(tester, 'direction-from');

      expect(find.text('Starting from'), findsOneWidget);
      expect(
        find.text('Everyone is dropped at their own home'),
        findsOneWidget,
      );
      expect(rides.requests.last.direction, RideDirection.fromPlace);
      // Nobody is asked where to go: homes are the default.
      expect(find.text('To: Home'), findsWidgets);
      expect(find.text('From: Cabin'), findsWidgets);
    });

    testWidgets('asks where to drop someone with no home', (tester) async {
      await pumpPlanner(tester);
      await choosePlaceAndAddBob(tester);
      await tapKey(tester, 'add-person');
      await tapKey(tester, 'add-member-cy');
      await tapKey(tester, 'direction-from');

      expect(find.byKey(const Key('blocker-cy')), findsOneWidget);
      expect(find.textContaining('Cy has no home set'), findsOneWidget);
      final before = rides.requests.length;

      await tapKey(tester, 'blocker-fix-cy');
      expect(find.text('Home'), findsOneWidget);
      // Home is not offered to someone who has none.
      expect(
        tester
            .widget<ListTile>(find.byKey(const Key('location-option-home')))
            .enabled,
        isFalse,
      );
      await tester.tap(find.byKey(const Key('location-option-flat')));
      await tester.pumpAndSettle();

      expect(find.byKey(const Key('blocker-cy')), findsNothing);
      expect(rides.requests.length, greaterThan(before));
      final cy = rides.requests.last.participants.firstWhere(
        (p) => p.userId == 'cy',
      );
      expect(cy.destination, const RideLocation.checkpoint('flat'));
    });

    testWidgets('someone hiding their location is collected from home', (
      tester,
    ) async {
      await pumpPlanner(tester, bobSharing: false);
      await choosePlaceAndAddBob(tester);
      expect(find.byKey(const Key('blocker-bob')), findsNothing);
      expect(find.textContaining('Home · '), findsWidgets);
      final bob = rides.requests.last.participants.firstWhere(
        (p) => p.userId == 'bob',
      );
      expect(bob.origin, const RideLocation.home());
    });
  });

  group('when the server says no', () {
    testWidgets('names the problem and tries again', (tester) async {
      rides.failure = RideRefusal(
        RideRefusalKind.noFeasiblePlan,
        'x',
        warningCodes: const ['insufficient_seats'],
      );
      await pumpPlanner(tester);
      await choosePlaceAndAddBob(tester);
      expect(find.byKey(const Key('plan-error')), findsOneWidget);
      expect(find.textContaining('not enough seats'), findsOneWidget);
      expect(find.byKey(const Key('route-me')), findsNothing);

      rides.failure = null;
      await tapKey(tester, 'retry-plan');
      expect(find.byKey(const Key('plan-error')), findsNothing);
      expect(find.byKey(const Key('route-me')), findsOneWidget);
    });

    testWidgets('a rejected request shows the reason it gives', (tester) async {
      rides.failure = RideRefusal(
        RideRefusalKind.invalid,
        'trip.place is required',
      );
      await pumpPlanner(tester);
      await choosePlaceAndAddBob(tester);
      expect(find.text('trip.place is required'), findsOneWidget);
    });
  });

  testWidgets('travel tab opens the planner from the top button', (
    tester,
  ) async {
    tester.view.physicalSize = const Size(360, 800);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    final service = LeaderboardService(
      baseUrl: 'https://example.test',
      httpClient: MockClient(
        (_) async => http.Response(jsonEncode({'entries': []}), 200),
      ),
    );
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: TravelTab(
            isActive: true,
            selfId: 'me',
            baseUrl: 'https://example.test',
            getAccessToken: () => 'token',
            service: service,
            withMap: false,
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();

    await tester.tap(find.text('Plan Group Ride'));
    await tester.pumpAndSettle();
    expect(find.byType(RidePlannerScreen), findsOneWidget);
    expect(find.text('Group Ride Planner'), findsOneWidget);
    // Without the app's providers there is only you.
    expect(find.text('1 person · 1 driver · 0 passengers'), findsOneWidget);
  });
}
