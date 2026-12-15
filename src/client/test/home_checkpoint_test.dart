import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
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
  Future<CheckpointsProvider> pumpCard(
    WidgetTester tester, {
    List<Checkpoint> checkpoints = const [],
  }) async {
    SharedPreferences.setMockInitialValues({});
    final provider = CheckpointsProvider(
      service: CheckpointService(baseUrl: 'https://example.test'),
      prefs: SharedPreferences.getInstance(),
    );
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
    expect(
      (await SharedPreferences.getInstance()).getString('home_checkpoint_id'),
      'home-id',
    );

    await tester.tap(find.byKey(const Key('home-checkpoint-tile')));
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const Key('clear-home-option')));
    await tester.pumpAndSettle();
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
