import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:legacytracker/src/data/models/checkpoint.dart';
import 'package:legacytracker/src/data/models/ride_plan.dart';
import 'package:legacytracker/src/data/models/location_model.dart';
import 'package:legacytracker/src/data/models/user_model.dart';
import 'package:legacytracker/src/data/network/leaderboard_service.dart';
import 'package:legacytracker/src/data/network/ride_service.dart';
import 'package:legacytracker/src/features/travel/ride_planner_controller.dart';
import 'package:legacytracker/src/features/travel/ride_planner_screen.dart';
import 'package:legacytracker/src/features/travel/ride_route_map.dart';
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

class _FakeRides extends Fake implements RideService {
  final List<RideRequest> requests = [];
  Object? failure;
  RidePlan plan = _plan();

  final saved = <String, (SavedRideSummary, RideRequest)>{};

  @override
  Future<SavedRideSummary> save(
    String accessToken,
    String name,
    RideRequest setup, {
    String? id,
  }) async {
    final summary = SavedRideSummary(
      id: id ?? 'saved-${saved.length}',
      name: name,
    );
    saved[summary.id] = (summary, setup);
    return summary;
  }

  @override
  Future<List<SavedRideSummary>> listSaved(String accessToken) async =>
      saved.values.map((entry) => entry.$1).toList();

  @override
  Future<RideRequest> fetchSaved(String accessToken, String id) async =>
      saved[id]!.$2;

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

  /// Opens the add sheet, ticks [ids] (as drivers for [drivers]) and adds.
  Future<void> addPeople(
    WidgetTester tester,
    List<String> ids, {
    List<String> drivers = const [],
  }) async {
    await tapKey(tester, 'add-person');
    for (final id in ids) {
      await tapKey(
        tester,
        drivers.contains(id) ? 'add-driver-$id' : 'add-member-$id',
      );
    }
    await tapKey(tester, 'add-confirm');
  }

  Future<void> choosePlace(WidgetTester tester) async {
    await tapKey(tester, 'place-card');
    await tapKey(tester, 'place-option-cabin');
  }

  Future<void> choosePlaceAndAddBob(WidgetTester tester) async {
    await choosePlace(tester);
    await addPeople(tester, ['bob']);
  }

  testWidgets('saves a named draft and reopens its settings', (tester) async {
    final controller = await pumpPlanner(tester);
    controller.setAvoidHighways(true);
    await tester.pumpAndSettle();
    await tester.tap(find.text('Save trip'));
    await tester.pumpAndSettle();
    await tester.enterText(find.byType(TextFormField), 'Weekend away');
    await tester.pump();
    await tester.tap(find.text('Save'));
    await tester.pumpAndSettle();

    expect(find.byType(AlertDialog), findsNothing);
    controller.setAvoidHighways(false);
    await tester.pump();
    await tester.tap(find.text('Saved trips'));
    await tester.pumpAndSettle();
    await tester.tap(
      find.descendant(
        of: find.byType(AlertDialog),
        matching: find.text('Weekend away'),
      ),
    );
    await tester.pumpAndSettle();

    expect(controller.avoidHighways, isTrue);
    expect(controller.place, isNull);
    expect(find.text('Weekend away'), findsOneWidget);
  });

  testWidgets('the map places a rider at home or at their latest shared fix', (
    tester,
  ) async {
    final controller = await pumpPlanner(tester);
    final home = controller.homeOf('bob')!;
    controller.addMembers([
      (controller.candidates.firstWhere((user) => user.id == 'bob'), false),
    ]);
    controller.setPlace(controller.checkpoints.first);
    final member = controller.members.firstWhere(
      (member) => member.id == 'bob',
    );
    member.user.lastLocation = LocationPoint(
      latitude: home.latitude + 0.0002,
      longitude: home.longitude,
    );
    await tester.pumpAndSettle();

    RideRouteMap map() =>
        tester.widget<RideRouteMap>(find.byType(RideRouteMap));
    RideMapPerson rider() =>
        map().people.firstWhere((person) => person.id == 'bob');
    expect(rider().position, home.center);
    expect(rider().color, map().colors.first);
    final route = map().plan;

    member.user.lastLocation = LocationPoint(
      latitude: home.latitude + 0.02,
      longitude: home.longitude,
    );
    await tester.pumpWidget(
      MaterialApp(home: RidePlannerScreen(controller: controller)),
    );
    await tester.pumpAndSettle();
    expect(rider().position.latitude, home.latitude + 0.02);
    expect(rider().color, map().colors.first);
    expect(map().plan, same(route));
  });

  testWidgets('hiding a route only changes what the map shows', (tester) async {
    await pumpPlanner(tester);
    await choosePlaceAndAddBob(tester);
    RideRouteMap map() =>
        tester.widget<RideRouteMap>(find.byType(RideRouteMap));
    final plan = map().plan;
    expect(map().visibleDriverIds, isNull);
    await tapKey(tester, 'toggle-route-me');
    expect(map().visibleDriverIds, isEmpty);
    expect(map().people, isEmpty);
    await tapKey(tester, 'solo-route-me');
    expect(map().visibleDriverIds, {'me'});
    await tester.ensureVisible(find.text('Show all'));
    await tester.tap(find.text('Show all'));
    await tester.pumpAndSettle();
    expect(map().visibleDriverIds, isNull);
    expect(map().plan, same(plan));
    expect(rides.requests, hasLength(1));
  });

  group('setting up the trip', () {
    testWidgets('starts with you as the driver and a checklist', (
      tester,
    ) async {
      await pumpPlanner(tester);
      expect(find.text('Group Ride Planner'), findsOneWidget);
      expect(find.text('Choose a place'), findsOneWidget);
      expect(find.byKey(const Key('plan-missing')), findsOneWidget);
      expect(find.text('Choose where you are going'), findsOneWidget);
      expect(find.text('1 car · 3 free seats · 0 riders'), findsOneWidget);
      expect(find.text('Driver'), findsOneWidget);
      expect(find.byKey(const Key('seats-value-me')), findsOneWidget);
      expect(rides.requests, isEmpty);
    });

    testWidgets('the checklist opens the next step', (tester) async {
      await pumpPlanner(tester);
      await tapKey(tester, 'step-place');
      expect(find.text('Where is everyone going?'), findsOneWidget);
      await tester.tap(find.byKey(const Key('place-option-cabin')));
      await tester.pumpAndSettle();
      await tapKey(tester, 'step-people');
      expect(find.text("Who's coming?"), findsOneWidget);
    });

    testWidgets('typing a place starts a lookup in the place picker', (
      tester,
    ) async {
      await pumpPlanner(tester);
      await tapKey(tester, 'place-card');
      final search = find.byKey(const Key('sheet-search'));
      await tester.enterText(search, 'Via Roma');
      await tester.pump();
      expect(find.text('Searching…'), findsOneWidget);
      expect(find.byKey(const Key('place-option-cabin')), findsNothing);

      // Clearing the field cancels the lookup before the debounce expires.
      await tester.enterText(search, '');
      await tester.pumpAndSettle();
      expect(find.text('Searching…'), findsNothing);
      expect(find.byKey(const Key('place-option-cabin')), findsOneWidget);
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
      expect(find.byKey(const Key('plan-missing')), findsNothing);
      expect(find.text('1 car · 3 free seats · 1 rider'), findsOneWidget);
    });

    testWidgets('adds several people with one plan', (tester) async {
      await pumpPlanner(tester, cyHasHome: true);
      await choosePlace(tester);
      await tapKey(tester, 'add-person');
      expect(find.text('Choose people'), findsOneWidget);
      await tapKey(tester, 'add-member-bob');
      await tapKey(tester, 'add-member-cy');
      expect(find.text('Add 2 people'), findsOneWidget);
      // A second tap takes someone out again.
      await tapKey(tester, 'add-member-cy');
      await tapKey(tester, 'add-member-cy');
      await tapKey(tester, 'add-confirm');

      expect(rides.requests, hasLength(1));
      expect(rides.requests.single.participants.map((p) => p.userId), [
        'me',
        'bob',
        'cy',
      ]);
    });

    testWidgets('lists nobody to add once everyone is in', (tester) async {
      await pumpPlanner(tester);
      await addPeople(tester, ['bob', 'cy']);
      await tapKey(tester, 'add-person');
      expect(find.text('Everyone is already in the ride.'), findsOneWidget);
    });

    testWidgets('adds someone as a driver from the sheet', (tester) async {
      await pumpPlanner(tester);
      await addPeople(tester, ['bob'], drivers: ['bob']);
      expect(find.text('2 cars · 6 free seats · 0 riders'), findsOneWidget);
    });
  });

  group('the plan', () {
    testWidgets('shows the timeline with riders and one detour', (
      tester,
    ) async {
      await pumpPlanner(tester);
      await choosePlaceAndAddBob(tester);

      expect(find.byKey(const Key('route-me')), findsOneWidget);
      expect(find.text('Your car'), findsOneWidget);
      expect(find.text('Everyone arrives by'), findsOneWidget);
      expect(find.byKey(const Key('plan-finish')), findsOneWidget);
      expect(find.textContaining('1 of 3 seats'), findsOneWidget);
      expect(find.textContaining('41.8 km'), findsOneWidget);
      expect(find.textContaining('+7 min for riders'), findsOneWidget);
      expect(find.text('52 min'), findsOneWidget);
      expect(find.text('1 car · 52 min of driving'), findsOneWidget);

      expect(find.text('Pick up Bob'), findsOneWidget);
      expect(find.text('Live position · +7 min'), findsOneWidget);
      expect(find.text('Arrive'), findsOneWidget);
      expect(find.text('Cabin · with Bob'), findsOneWidget);
      // A dropoff of the same rider would not add the detour again.
      expect(find.textContaining('+7 min'), findsNWidgets(2));
      // Bob's row says which car he is in.
      expect(find.text('In your car'), findsOneWidget);
      expect(find.text('Drives 1 rider'), findsOneWidget);
    });

    testWidgets('lists pickups at one place as a single row', (tester) async {
      await pumpPlanner(tester);
      rides.plan = _returnPlan();
      await choosePlaceAndAddBob(tester);

      expect(find.text('Pick up Bob and Cy'), findsOneWidget);
      expect(find.text('Live position · Bob +4 min'), findsOneWidget);
      expect(find.text('Pick up Bob'), findsNothing);
      expect(find.text('Start'), findsOneWidget);
    });

    testWidgets('says when a driver is not needed', (tester) async {
      await pumpPlanner(tester);
      await choosePlace(tester);
      await addPeople(tester, ['bob'], drivers: ['bob']);
      // The plan only uses your car.
      expect(find.byKey(const Key('idle-bob')), findsOneWidget);
      expect(
        find.text("Bob's car is not needed: Bob rides along."),
        findsOneWidget,
      );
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
      expect(
        find.text('Old position for Bob: the times may be off.'),
        findsOneWidget,
      );
      expect(find.text('Live position · 25 min old'), findsOneWidget);
      expect(find.byKey(const Key('issue-bob')), findsOneWidget);

      await tapKey(tester, 'refresh-positions');
      expect(rides.requests.last.refreshStale, isTrue);
      await tapKey(tester, 'issue-bob');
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

    testWidgets('the mode toggle shows with two cars', (tester) async {
      await pumpPlanner(tester);
      await choosePlaceAndAddBob(tester);
      expect(find.byKey(const Key('mode-balanced')), findsNothing);

      await tapKey(tester, 'member-bob');
      await tapKey(tester, 'role-driver-bob');
      await tapKey(tester, 'person-done');
      await tapKey(tester, 'mode-balanced');
      expect(rides.requests.last.mode, RideMode.balancedDetours);
      await tapKey(tester, 'mode-fastest');
      expect(rides.requests.last.mode, RideMode.fastestTotal);
    });

    testWidgets('a passenger can be locked to a car', (tester) async {
      await pumpPlanner(tester);
      await choosePlace(tester);
      await addPeople(tester, ['bob', 'cy'], drivers: ['cy']);

      await tapKey(tester, 'member-bob');
      expect(
        tester
            .widget<ChoiceChip>(find.byKey(const Key('car-option-any')))
            .selected,
        isTrue,
      );
      await tapKey(tester, 'car-option-cy');
      expect(
        tester
            .widget<ChoiceChip>(find.byKey(const Key('car-option-cy')))
            .selected,
        isTrue,
      );
      final bob = rides.requests.last.participants.firstWhere(
        (p) => p.userId == 'bob',
      );
      expect(bob.preferredDriverId, 'cy');
    });

    testWidgets('the person sheet changes the role and removes people', (
      tester,
    ) async {
      await pumpPlanner(tester);
      await choosePlaceAndAddBob(tester);

      await tapKey(tester, 'member-bob');
      await tapKey(tester, 'role-driver-bob');
      expect(find.byKey(const Key('sheet-seats-value-bob')), findsOneWidget);
      await tapKey(tester, 'person-done');
      expect(find.text('2 cars · 6 free seats · 0 riders'), findsOneWidget);

      await tapKey(tester, 'member-bob');
      await tapKey(tester, 'member-remove-bob');
      expect(find.text('1 car · 3 free seats · 0 riders'), findsOneWidget);
      expect(find.byKey(const Key('plan-missing')), findsOneWidget);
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

      expect(find.text('Leaving from'), findsOneWidget);
      expect(
        find.text('Everyone is dropped at their own home'),
        findsOneWidget,
      );
      expect(rides.requests.last.direction, RideDirection.fromPlace);
      // Nobody is asked where to go: homes are the default.
      await tapKey(tester, 'member-bob');
      expect(find.text('Home'), findsOneWidget);
      expect(find.text('Cabin'), findsOneWidget);
    });

    testWidgets('asks where to drop someone with no home', (tester) async {
      await pumpPlanner(tester);
      await choosePlace(tester);
      await addPeople(tester, ['bob', 'cy']);
      await tapKey(tester, 'direction-from');

      expect(find.byKey(const Key('plan-blocked')), findsOneWidget);
      expect(
        find.text('Choose where to drop Cy to see the plan.'),
        findsOneWidget,
      );
      expect(find.byKey(const Key('issue-cy')), findsOneWidget);
      final before = rides.requests.length;

      await tapKey(tester, 'blocker-fix-cy');
      expect(find.text('Drop Cy at'), findsOneWidget);
      // Home is not offered to someone who has none.
      expect(
        tester
            .widget<ListTile>(find.byKey(const Key('location-option-home')))
            .enabled,
        isFalse,
      );
      await tester.tap(find.byKey(const Key('location-option-flat')));
      await tester.pumpAndSettle();

      expect(find.byKey(const Key('plan-blocked')), findsNothing);
      expect(find.byKey(const Key('issue-cy')), findsNothing);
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
      expect(find.byKey(const Key('plan-blocked')), findsNothing);
      expect(find.text("From Home · Bob's flat"), findsOneWidget);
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

    testWidgets('marks the person it names and lets you choose', (
      tester,
    ) async {
      rides.failure = RideRefusal(
        RideRefusalKind.unresolvable,
        'x',
        problems: const [
          RideProblem(
            userId: 'bob',
            field: 'origin',
            reason: 'no_live_location',
          ),
        ],
      );
      await pumpPlanner(tester);
      await choosePlaceAndAddBob(tester);
      expect(find.byKey(const Key('plan-error')), findsNothing);
      expect(
        find.text('Choose where to pick up Bob to see the plan.'),
        findsOneWidget,
      );
      expect(find.text('No known position · Choose'), findsOneWidget);

      rides.failure = null;
      await tapKey(tester, 'issue-bob');
      expect(find.text('Pick up Bob from'), findsOneWidget);
      await tester.tap(find.byKey(const Key('location-option-flat')));
      await tester.pumpAndSettle();
      expect(find.byKey(const Key('route-me')), findsOneWidget);
      expect(
        rides.requests.last.participants.last.origin,
        const RideLocation.checkpoint('flat'),
      );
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
    // Without the app's providers there is only you: no plan yet.
    expect(find.byKey(const Key('plan-missing')), findsOneWidget);
  });
}
