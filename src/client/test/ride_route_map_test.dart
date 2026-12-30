import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:latlong2/latlong.dart';
import 'package:legacytracker/src/data/models/checkpoint.dart';
import 'package:legacytracker/src/data/models/ride_plan.dart';
import 'package:legacytracker/src/features/tracking/widgets/mapbox_map.dart';
import 'package:legacytracker/src/features/travel/ride_route_map.dart';

RideStop _stop(RideStopType type, String user, double lat, double lng) =>
    RideStop(
      type: type,
      userId: user,
      label: user,
      position: LatLng(lat, lng),
      eta: DateTime.utc(2026, 10, 20, 19),
      legDurationS: 60,
      detourDeltaS: 0,
      source: RideSource.live,
    );

RideCar _car(
  String driver, {
  List<LatLng> line = const [],
  List<RideStop>? stops,
}) => RideCar(
  driverId: driver,
  seatsUsed: 0,
  seatsTotal: 3,
  totalDurationS: 600,
  totalDistanceM: 5000,
  directDurationS: 600,
  line: line,
  googleMapsUrl: 'https://maps.example',
  stops:
      stops ??
      [
        _stop(RideStopType.start, driver, 43.0, 11.0),
        _stop(RideStopType.destination, driver, 43.5, 11.5),
      ],
);

RidePlan _plan(List<RideCar> cars) => RidePlan(
  direction: RideDirection.toPlace,
  mode: RideMode.fastestTotal,
  departAt: DateTime.utc(2026, 10, 20, 19),
  placeLabel: 'Cabin',
  optimal: true,
  estimated: false,
  cars: cars,
  warnings: const [],
);

const _cabin = Checkpoint(
  id: 'cabin',
  name: 'Cabin',
  latitude: 43.5,
  longitude: 11.5,
  radiusM: 80,
  canEdit: false,
);

const _colors = [Colors.red, Colors.green];

void main() {
  group('rideLines', () {
    test('draws a casing under every car\'s road, in the car\'s colour', () {
      final plan = _plan([
        _car('a', line: const [LatLng(43, 11), LatLng(43.2, 11.2)]),
        _car('b', line: const [LatLng(44, 11), LatLng(44.2, 11.2)]),
      ]);
      final lines = rideLines(plan, _colors);
      expect(lines.map((l) => l.id), [
        'casing-a',
        'route-a',
        'casing-b',
        'route-b',
      ]);
      expect(lines[0].layer, MapPolylineLayer.casing);
      expect(lines[1].layer, MapPolylineLayer.route);
      expect(lines[1].color, Colors.red);
      expect(lines[3].color, Colors.green);
      expect(lines[1].points, hasLength(2));
    });

    test(
      'offsets shared roads, then centers a solo route without changing its color',
      () {
        const road = [LatLng(43, 11), LatLng(43.2, 11.2)];
        final plan = _plan([_car('a', line: road), _car('b', line: road)]);
        final lines = rideLines(plan, _colors);
        expect(lines.map((line) => line.offset), [-2, -2, 2, 2]);

        final solo = rideLines(plan, _colors, visibleDriverIds: {'b'});
        expect(solo.map((line) => line.id), ['casing-b', 'route-b']);
        expect(solo.last.color, Colors.green);
        expect(solo.last.offset, 0);
        expect(rideLines(plan, _colors, visibleDriverIds: {}), isEmpty);
      },
    );

    test('falls back to the stops when there is no road line', () {
      final lines = rideLines(_plan([_car('a')]), _colors);
      expect(lines.last.points, [
        const LatLng(43.0, 11.0),
        const LatLng(43.5, 11.5),
      ]);
    });

    test('centers independent sections and offsets the shared section', () {
      const a = LatLng(43, 11);
      const b = LatLng(43.1, 11.1);
      const c = LatLng(43.2, 11.2);
      const d = LatLng(43.3, 11.3);
      final lines = rideLines(
        _plan([
          _car('a', line: [a, b, c]),
          _car('b', line: [d, b, c]),
        ]),
        _colors,
      );
      expect(
        lines
            .where((line) => line.layer == MapPolylineLayer.route)
            .map((line) => line.offset),
        [0, -2, 0, 2],
      );
    });

    test('limits the offset when many cars share a route', () {
      final plan = _plan(List.generate(8, (index) => _car('$index')));
      final offsets = rideLines(plan, _colors).map((line) => line.offset);
      expect(offsets.reduce((a, b) => a > b ? a : b), closeTo(4, 0.0001));
    });

    test('reuses colours when there are more cars than colours', () {
      final plan = _plan([_car('a'), _car('b'), _car('c')]);
      final lines = rideLines(plan, _colors);
      expect(lines.where((l) => l.id == 'route-c').single.color, Colors.red);
    });

    test('dims every line together', () {
      final plan = _plan([_car('a')]);
      final lines = rideLines(plan, _colors, opacity: 0.5);
      expect(lines.last.opacity, 0.5);
      expect(lines.first.opacity, closeTo(0.175, 1e-9));
    });

    test('draws nothing without a plan or colours', () {
      expect(rideLines(null, _colors), isEmpty);
      expect(rideLines(_plan([_car('a')]), const []), isEmpty);
    });
  });

  group('rideStops', () {
    test('lists every stop with its car and type', () {
      final plan = _plan([
        _car(
          'a',
          stops: [
            _stop(RideStopType.start, 'a', 43, 11),
            _stop(RideStopType.pickup, 'bob', 43.1, 11.1),
            _stop(RideStopType.destination, 'a', 43.5, 11.5),
          ],
        ),
        _car('b'),
      ]);
      final dots = rideStops(plan);
      expect(dots.map((d) => d.id), ['a:0', 'a:1', 'a:2', 'b:0', 'b:1']);
      expect(dots[1].type, RideStopType.pickup);
      expect(dots[3].car, 1);
      expect(rideStops(null), isEmpty);
    });
  });

  group('rideFitPoints', () {
    test('holds the place alone before there is a plan', () {
      expect(rideFitPoints(null, _cabin), [_cabin.center]);
      expect(rideFitPoints(null, null), isEmpty);
    });

    test('covers the place, the stops and a thinned road', () {
      final line = [for (var i = 0; i < 1000; i++) LatLng(43 + i / 1000, 11)];
      final points = rideFitPoints(_plan([_car('a', line: line)]), _cabin);
      // Place + 2 stops + at most ~120 road points, not 1000.
      expect(points.length, lessThanOrEqualTo(1 + 2 + 125));
      expect(points, contains(_cabin.center));
      expect(points, contains(line.first));
    });
  });

  group('rideGeometryKey', () {
    test('is stable for the same routes and changes when they move', () {
      final a = _plan([
        _car('a', line: const [LatLng(43, 11), LatLng(43.2, 11.2)]),
      ]);
      final same = _plan([
        _car('a', line: const [LatLng(43, 11), LatLng(43.2, 11.2)]),
      ]);
      final moved = _plan([
        _car('a', line: const [LatLng(43, 11), LatLng(43.3, 11.2)]),
      ]);
      expect(rideGeometryKey(a, _cabin), rideGeometryKey(same, _cabin));
      expect(rideGeometryKey(a, _cabin), isNot(rideGeometryKey(moved, _cabin)));
      expect(rideGeometryKey(a, _cabin), isNot(rideGeometryKey(null, _cabin)));
    });

    test('changes with the place', () {
      const other = Checkpoint(
        id: 'other',
        name: 'Other',
        latitude: 43.5,
        longitude: 11.5,
        radiusM: 80,
        canEdit: false,
      );
      expect(
        rideGeometryKey(null, _cabin),
        isNot(rideGeometryKey(null, other)),
      );
    });
  });

  testWidgets('shows a placeholder when there is no way to get a token', (
    tester,
  ) async {
    await tester.pumpWidget(
      const MaterialApp(
        home: Scaffold(
          body: RideRouteMap(
            plan: null,
            place: null,
            colors: _colors,
            dimmed: false,
          ),
        ),
      ),
    );
    expect(
      find.text('The map needs a connection to the server'),
      findsOneWidget,
    );
  });
}
