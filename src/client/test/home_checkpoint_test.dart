import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:legacytracker/src/data/models/checkpoint.dart';
import 'package:legacytracker/src/data/network/checkpoint_service.dart';
import 'package:legacytracker/src/features/checkpoints/checkpoints_provider.dart';
import 'package:legacytracker/src/features/tracking/widgets/home_checkpoint_card.dart';
import 'package:provider/provider.dart';
import 'package:shared_preferences/shared_preferences.dart';

Checkpoint _checkpoint(String id, String name, {String emoji = ''}) =>
    Checkpoint(
      id: id,
      name: name,
      emoji: emoji,
      latitude: 45,
      longitude: 9,
      radiusM: 80,
      canEdit: true,
    );

void main() {
  // What the fake server was asked to save, in order.
  late List<String?> saved;

  Future<CheckpointsProvider> pumpCard(
    WidgetTester tester, {
    List<Checkpoint> checkpoints = const [],
    int putStatus = 200,
  }) async {
    saved = [];
    SharedPreferences.setMockInitialValues({});
    final provider = CheckpointsProvider(
      service: CheckpointService(
        baseUrl: 'https://example.test',
        httpClient: MockClient((request) async {
          const json = {'content-type': 'application/json; charset=utf-8'};
          if (request.method == 'GET') {
            // The card refetches when it opens: keep what the test set up.
            return http.Response(
              request.url.path == '/api/v1/profile'
                  ? '{"home_checkpoint_id":null}'
                  : '{"checkpoints":[]}',
              200,
              headers: json,
            );
          }
          if (putStatus == 200) {
            saved.add(
              (jsonDecode(request.body)
                      as Map<String, dynamic>)['checkpoint_id']
                  as String?,
            );
          }
          return http.Response('{}', putStatus, headers: json);
        }),
      ),
      prefs: SharedPreferences.getInstance(),
    );
    provider.bindSession(userId: null, getAccessToken: () => 'token');
    addTearDown(provider.dispose);
    provider.debugSetCheckpoints(checkpoints);
    await tester.pumpWidget(
      ChangeNotifierProvider.value(
        value: provider,
        child: const MaterialApp(home: Scaffold(body: HomeCheckpointCard())),
      ),
    );
    await tester.pumpAndSettle();
    return provider;
  }

  testWidgets('picks a checkpoint as home and clears it again', (tester) async {
    final provider = await pumpCard(
      tester,
      checkpoints: [
        _checkpoint('home-id', 'Home', emoji: '🏠'),
        _checkpoint('work-id', 'Work'),
      ],
    );

    expect(find.text('No home set'), findsOneWidget);
    await tester.tap(find.byKey(const Key('home-checkpoint-tile')));
    await tester.pumpAndSettle();
    expect(find.text('Set home checkpoint'), findsOneWidget);

    await tester.tap(find.byKey(const Key('home-option-home-id')));
    await tester.pumpAndSettle();
    expect(provider.homeCheckpoint?.name, 'Home');
    expect(find.text('Home'), findsOneWidget);
    expect(saved, ['home-id']);

    await tester.tap(find.byKey(const Key('home-checkpoint-tile')));
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const Key('clear-home-option')));
    await tester.pumpAndSettle();
    expect(provider.homeCheckpoint, isNull);
    expect(find.text('No home set'), findsOneWidget);
    expect(saved, ['home-id', null]);
  });

  testWidgets('shows the server\'s message when saving is refused', (
    tester,
  ) async {
    final provider = await pumpCard(
      tester,
      checkpoints: [_checkpoint('home-id', 'Home')],
      putStatus: 404,
    );
    await tester.tap(find.byKey(const Key('home-checkpoint-tile')));
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const Key('home-option-home-id')));
    await tester.pumpAndSettle();
    expect(find.text('This checkpoint no longer exists.'), findsOneWidget);
    expect(provider.homeCheckpoint, isNull);
    expect(find.text('No home set'), findsOneWidget);
  });

  testWidgets('explains when there are no checkpoints to pick', (tester) async {
    await pumpCard(tester);

    await tester.tap(find.byKey(const Key('home-checkpoint-tile')));
    await tester.pumpAndSettle();
    expect(
      find.text(
        'No checkpoints yet. Add one from the map first, then pick it here '
        'as your home.',
      ),
      findsOneWidget,
    );
  });
}
