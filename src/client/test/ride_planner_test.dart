import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:legacytracker/src/data/network/leaderboard_service.dart';
import 'package:legacytracker/src/features/travel/ride_planner_screen.dart';
import 'package:legacytracker/src/features/travel/travel_tab.dart';

void main() {
  Future<void> pumpPlanner(WidgetTester tester) async {
    // The narrowest phone the app supports, tall enough that both route
    // cards are laid out in the list. Any overflow fails the test.
    tester.view.physicalSize = const Size(360, 2200);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    await tester.pumpWidget(const MaterialApp(home: RidePlannerScreen()));
    await tester.pumpAndSettle();
  }

  Future<void> tapControl(WidgetTester tester, String key) async {
    final finder = find.byKey(Key(key));
    await tester.ensureVisible(finder);
    await tester.pumpAndSettle();
    await tester.tap(finder);
    await tester.pumpAndSettle();
  }

  Future<void> tapSheetOption(WidgetTester tester, String key) async {
    await tester.tap(find.byKey(Key(key)));
    await tester.pumpAndSettle();
  }

  String seatValue(WidgetTester tester, String driverId) {
    return tester.widget<Text>(find.byKey(Key('seats-value-$driverId'))).data!;
  }

  group('ride planner customization', () {
    testWidgets('shows the customize header, squad counts and sample plan', (
      tester,
    ) async {
      await pumpPlanner(tester);

      expect(find.text('Group Ride Planner'), findsOneWidget);
      expect(find.text('Route Optimizer · Customize & Plan'), findsOneWidget);
      expect(
        find.text('Customize cars, pickup, and drop-off points'),
        findsOneWidget,
      );
      expect(find.text('Optimal routing for 5 friends'), findsNothing);

      expect(find.text('Lakeside Cabin'), findsWidgets);
      expect(find.text('Squad & Cars Setup'), findsOneWidget);
      expect(find.text('5 People · 2 Drivers · 3 Passengers'), findsOneWidget);

      expect(find.text('Driver'), findsNWidgets(2));
      expect(find.text('Driving'), findsNWidgets(2));
      expect(find.text('To: Lakeside Cabin'), findsNWidgets(2));
      expect(find.text('Passenger'), findsNWidgets(3));
      expect(find.text('Needs ride'), findsNWidgets(3));
      expect(find.text('Car: You'), findsOneWidget);
      expect(find.text('Car: Maya'), findsNWidgets(2));
      expect(find.text('Drop: Lakeside Cabin'), findsNWidgets(2));
      expect(find.text('Drop: Train Station'), findsOneWidget);
      expect(find.text('+ Add Person / Car'), findsOneWidget);

      expect(find.text('You (driver)'), findsOneWidget);
      expect(find.text('Maya (driver)'), findsOneWidget);
      expect(find.text('21 min'), findsOneWidget);
      expect(find.text('23 min'), findsOneWidget);
      expect(
        find.text('44 min of driving · custom drop-offs included'),
        findsOneWidget,
      );
    });

    testWidgets('switches to balanced detours and resets the sample setup', (
      tester,
    ) async {
      await pumpPlanner(tester);

      await tester.tap(find.text('Balanced detours'));
      await tester.pumpAndSettle();
      expect(
        find.text('44 min of driving · custom drop-offs included'),
        findsOneWidget,
      );
      expect(find.text('22 min'), findsNWidgets(2));
      expect(find.text('2 of 4 seats · 15.9 km'), findsOneWidget);

      await tester.tap(find.text('Reset'));
      await tester.pumpAndSettle();
      expect(find.text('21 min'), findsOneWidget);
      expect(find.text('23 min'), findsOneWidget);
      expect(find.text('2 of 4 seats · 16.9 km'), findsOneWidget);
      expect(find.text('Plan reset to the sample setup.'), findsOneWidget);
    });

    testWidgets('a custom drop-off adds a stop and more driving time', (
      tester,
    ) async {
      await pumpPlanner(tester);

      await tapControl(tester, 'dropoff-selector-leo');
      await tapSheetOption(tester, 'dropoff-option-Train Station');

      expect(find.text('Drop: Train Station'), findsNWidgets(2));
      expect(
        find.text('47 min of driving · custom drop-offs included'),
        findsOneWidget,
      );
      expect(find.text('Drop off Leo · Train Station'), findsOneWidget);
      expect(find.text('24 min'), findsOneWidget);
    });

    testWidgets('moving a passenger to another car changes the seat counts', (
      tester,
    ) async {
      await pumpPlanner(tester);

      await tapControl(tester, 'car-selector-sam');
      await tapSheetOption(tester, 'car-option-you');

      expect(find.text('Car: You'), findsNWidgets(2));
      expect(find.text('3 of 4 seats · 17.8 km'), findsOneWidget);
      expect(find.text('2 of 3 seats · 12.6 km'), findsOneWidget);
    });

    testWidgets('the seat stepper changes capacity', (tester) async {
      await pumpPlanner(tester);

      expect(seatValue(tester, 'maya'), '3');
      await tapControl(tester, 'seats-plus-maya');
      expect(seatValue(tester, 'maya'), '4');
      await tapControl(tester, 'seats-minus-maya');
      expect(seatValue(tester, 'maya'), '3');

      await tapControl(tester, 'seats-minus-you');
      expect(seatValue(tester, 'you'), '3');
    });

    testWidgets('lowering seats moves overflow riders to another car', (
      tester,
    ) async {
      await pumpPlanner(tester);

      // Maya has two riders in three seats; two seats leave one needing a
      // lift, and You still has room.
      await tapControl(tester, 'seats-minus-maya');

      expect(seatValue(tester, 'maya'), '2');
      expect(find.text('3 of 4 seats · 19.0 km'), findsOneWidget);
      expect(find.text('2 of 2 seats · 11.4 km'), findsOneWidget);
      expect(
        find.text('44 min of driving · custom drop-offs included'),
        findsOneWidget,
      );
    });

    testWidgets('adds a passenger and a car to the squad', (tester) async {
      await pumpPlanner(tester);

      await tapControl(tester, 'add-person-car');
      await tapSheetOption(tester, 'add-passenger-option');
      expect(find.text('6 People · 2 Drivers · 4 Passengers'), findsOneWidget);
      expect(find.text('Added Alex as a passenger.'), findsOneWidget);

      await tapControl(tester, 'add-person-car');
      await tapSheetOption(tester, 'add-driver-option');
      expect(find.text('7 People · 3 Drivers · 4 Passengers'), findsOneWidget);
      expect(find.text('Driver'), findsNWidgets(3));
      expect(
        find.text('Added Priya as a driver with 4 seats.'),
        findsOneWidget,
      );
    });

    testWidgets('preview actions say they are coming soon', (tester) async {
      await pumpPlanner(tester);

      await tester.tap(find.text('Edit'));
      await tester.pumpAndSettle();
      expect(
        find.text('Editing the destination is coming soon.'),
        findsOneWidget,
      );

      await tester.ensureVisible(find.text('Open in Maps').first);
      await tester.pumpAndSettle();
      await tester.tap(find.text('Open in Maps').first);
      await tester.pumpAndSettle();
      expect(
        find.text('Opening turn-by-turn maps is coming soon.'),
        findsOneWidget,
      );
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
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();

      await tester.tap(find.text('Plan Group Ride'));
      await tester.pumpAndSettle();
      expect(find.byType(RidePlannerScreen), findsOneWidget);
      expect(find.text('Group Ride Planner'), findsOneWidget);
    });
  });
}
