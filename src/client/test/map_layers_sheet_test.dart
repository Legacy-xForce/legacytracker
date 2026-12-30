import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

import 'package:legacytracker/src/features/tracking/map_variant.dart';
import 'package:legacytracker/src/features/tracking/widgets/map_layers.dart';
import 'package:legacytracker/src/features/tracking/widgets/tracking_map_layer.dart';

/// Issue #263: the lighting choice lives in the map's layers sheet, not the
/// profile tab. It has to stay open while a pill is tapped, and it reports the
/// choice back so `MapSettings` persists it and the map applies it at once.
void main() {
  Finder pill(String label) => find.byWidgetPredicate(
    (widget) =>
        widget is Semantics && widget.properties.label == '$label map lighting',
  );

  bool selected(WidgetTester tester, String label) =>
      tester.widget<Semantics>(pill(label)).properties.selected ?? false;

  testWidgets('the compact map style menu selects a layer and closes', (
    tester,
  ) async {
    final layers = <MapLayer>[];
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: MapLayerButton(
            selectedLayer: MapLayer.standard,
            onLayerSelected: layers.add,
          ),
        ),
      ),
    );

    await tester.tap(find.byTooltip('Map style'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Satellite'));
    await tester.pumpAndSettle();

    expect(layers, [MapLayer.satellite]);
    expect(find.text('Satellite'), findsNothing);
  });

  testWidgets('the layers sheet offers map lighting and reports changes', (
    tester,
  ) async {
    final variants = <MapVariant>[];

    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: Center(
            child: Builder(
              builder: (context) => ElevatedButton(
                onPressed: () => showMapLayersSheet(
                  context,
                  selectedLayer: MapLayer.standard,
                  onLayerSelected: (_) {},
                  mapVariant: MapVariant.auto,
                  onMapVariantChanged: variants.add,
                  orientationLocked: true,
                  onOrientationLockChanged: (_) {},
                  view3d: false,
                  onView3dChanged: (_) {},
                ),
                child: const Text('Open layers'),
              ),
            ),
          ),
        ),
      ),
    );

    await tester.tap(find.text('Open layers'));
    await tester.pumpAndSettle();

    expect(find.text('Map type'), findsOneWidget);
    expect(find.text('Map lighting'), findsOneWidget);
    expect(find.text('Auto'), findsOneWidget);
    expect(pill('Auto'), findsOneWidget);
    expect(selected(tester, 'Auto'), isTrue);

    await tester.tap(pill('Night'));
    await tester.pump();

    expect(variants, [MapVariant.night]);
    expect(find.text('Map lighting'), findsOneWidget);
    expect(selected(tester, 'Night'), isTrue);
    expect(selected(tester, 'Auto'), isFalse);
  });
}
