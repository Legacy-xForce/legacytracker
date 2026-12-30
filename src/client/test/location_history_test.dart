import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:legacytracker/src/data/models/user_model.dart';
import 'package:legacytracker/src/data/network/history_service.dart';
import 'package:legacytracker/src/features/tracking/widgets/location_history_screen.dart';

/// Opens this month's history with one trip per (day, km) pair. Wide and tall
/// enough that the calendar and the month overview are both on screen.
Future<void> openHistory(WidgetTester tester, List<(int, double)> trips) async {
  tester.view.physicalSize = const Size(800, 1800);
  tester.view.devicePixelRatio = 1;
  addTearDown(tester.view.reset);
  final now = DateTime.now();
  final sessions = [
    for (final (day, km) in trips)
      {
        'start_at': DateTime(
          now.year,
          now.month,
          day,
          8,
        ).toUtc().toIso8601String(),
        'end_at': DateTime(
          now.year,
          now.month,
          day,
          9,
        ).toUtc().toIso8601String(),
        'duration_seconds': 3600,
        'distance_meters': km * 1000,
        'avg_speed': 40,
        'top_speed': 60,
        'point_count': 0,
      },
  ];
  await tester.pumpWidget(
    MaterialApp(
      home: LocationHistoryScreen(
        user: UserProfile(id: 'me', name: 'Me'),
        baseUrl: 'https://example.test',
        accessToken: 'token',
        historyService: HistoryService(
          baseUrl: 'https://example.test',
          httpClient: MockClient(
            (_) async => http.Response(jsonEncode({'sessions': sessions}), 200),
          ),
        ),
      ),
    ),
  );
  await tester.pumpAndSettle();
}

/// One day with two trips and the long stay between them.
Future<void> openDayWithStop(WidgetTester tester) async {
  tester.view.physicalSize = const Size(800, 2400);
  tester.view.devicePixelRatio = 1;
  addTearDown(tester.view.reset);
  final now = DateTime.now();
  final day = DateTime(now.year, now.month, now.day);
  Map<String, Object> trip(DateTime start, int minutes) => {
    'start_at': start.toUtc().toIso8601String(),
    'end_at': start.add(Duration(minutes: minutes)).toUtc().toIso8601String(),
    'duration_seconds': minutes * 60,
    'distance_meters': 5000,
    'avg_speed': 5,
    'top_speed': 10,
    'point_count': 0,
  };
  final payload = {
    'sessions': [
      trip(day.add(const Duration(hours: 8)), 20),
      trip(day.add(const Duration(hours: 18)), 10),
    ],
    'stops': [
      {
        'start_at': day
            .add(const Duration(hours: 8, minutes: 20))
            .toUtc()
            .toIso8601String(),
        'end_at': day.add(const Duration(hours: 18)).toUtc().toIso8601String(),
        'duration_seconds': 9 * 3600 + 40 * 60,
        'latitude': 45.07,
        'longitude': 7.68,
        'point_count': 3,
      },
    ],
  };
  await tester.pumpWidget(
    MaterialApp(
      home: LocationHistoryScreen(
        user: UserProfile(id: 'me', name: 'Me'),
        baseUrl: 'https://example.test',
        accessToken: 'token',
        historyService: HistoryService(
          baseUrl: 'https://example.test',
          httpClient: MockClient(
            (_) async => http.Response(jsonEncode(payload), 200),
          ),
        ),
      ),
    ),
  );
  await tester.pumpAndSettle();
  await tester.tap(find.text('${now.day}').first);
  await tester.pumpAndSettle();
}

void main() {
  testWidgets('a day is labelled with its total km', (tester) async {
    await openHistory(tester, [(3, 6.2), (3, 6.2)]);
    expect(find.text('12km'), findsOneWidget);
  });

  testWidgets('the selected day shows the stop between its trips', (
    tester,
  ) async {
    await openDayWithStop(tester);
    expect(find.textContaining('08:20–18:00'), findsOneWidget);
    expect(find.textContaining('9h 40m'), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  testWidgets('distance scales the circle and preserves the tap target', (
    tester,
  ) async {
    await openHistory(tester, [(3, 6.2), (3, 6.2), (5, 120)]);
    final shortMarker = find.byKey(const ValueKey('history-marker-3'));
    final longMarker = find.byKey(const ValueKey('history-marker-5'));
    final shortSize = tester.getSize(shortMarker);
    final longSize = tester.getSize(longMarker);
    expect(shortSize.width, shortSize.height);
    expect(longSize.width, longSize.height);
    expect(longSize.width, greaterThan(shortSize.width));
    final shortDay = find.ancestor(
      of: shortMarker,
      matching: find.byType(InkWell),
    );
    final longDay = find.ancestor(
      of: longMarker,
      matching: find.byType(InkWell),
    );
    expect(tester.getSize(shortDay), tester.getSize(longDay));
    expect(
      tester.getRect(shortDay).top,
      lessThan(tester.getRect(shortMarker).top),
    );
    await tester.tapAt(tester.getRect(shortDay).topCenter + const Offset(0, 2));
    await tester.pumpAndSettle();
    expect(find.textContaining('2 trips ·'), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  test('fetchHistoryWithStops parses the stops beside the sessions', () async {
    final service = HistoryService(
      baseUrl: 'https://example.test',
      httpClient: MockClient(
        (_) async => http.Response(
          jsonEncode({
            'sessions': [
              {
                'start_at': '2026-10-15T08:00:00Z',
                'end_at': '2026-10-15T08:20:00Z',
                'duration_seconds': 1200,
                'distance_meters': 5000,
                'avg_speed': 5,
                'top_speed': 10,
                'point_count': 2,
              },
            ],
            'stops': [
              {
                'start_at': '2026-10-15T08:20:00Z',
                'end_at': '2026-10-15T18:00:00Z',
                'duration_seconds': 34800,
                'latitude': 45.07,
                'longitude': 7.68,
                'point_count': 3,
              },
            ],
          }),
          200,
        ),
      ),
    );
    final history = await service.fetchHistoryWithStops(
      'token',
      userId: 'me',
      from: DateTime(2026, 10, 15),
      to: DateTime(2026, 10, 16),
    );
    expect(history.sessions, hasLength(1));
    expect(history.stops, hasLength(1));
    expect(history.stops.single.latitude, 45.07);
    expect(history.stops.single.duration, const Duration(minutes: 580));
    // The sessions-only read used elsewhere is unchanged.
    final sessions = await service.fetchHistory(
      'token',
      userId: 'me',
      from: DateTime(2026, 10, 15),
      to: DateTime(2026, 10, 16),
    );
    expect(sessions.single.startAt, history.sessions.single.startAt);
  });
}
