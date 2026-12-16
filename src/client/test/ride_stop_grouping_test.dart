import 'package:flutter_test/flutter_test.dart';
import 'package:latlong2/latlong.dart';
import 'package:legacytracker/src/data/models/ride_plan.dart';

RideStop _stop(
  RideStopType type,
  String user, {
  double lat = 43.7,
  double lng = 10.4,
}) => RideStop(
  type: type,
  userId: user,
  label: 'Place',
  position: LatLng(lat, lng),
  eta: DateTime.utc(2026, 10, 20, 19, 30),
  legDurationS: 0,
  detourDeltaS: 0,
  source: RideSource.place,
);

List<String> _shape(List<List<RideStop>> groups) => [
  for (final group in groups)
    group.map((stop) => '${stop.type.name}:${stop.userId}').join('+'),
];

void main() {
  group('groupRideStops', () {
    test(
      'joins consecutive pickups at one place, and consecutive dropoffs',
      () {
        final groups = groupRideStops([
          _stop(RideStopType.start, 'a'),
          _stop(RideStopType.pickup, 'b'),
          _stop(RideStopType.pickup, 'c', lat: 43.70005),
          _stop(RideStopType.dropoff, 'b', lat: 43.8),
          _stop(RideStopType.dropoff, 'c', lat: 43.8),
          _stop(RideStopType.destination, 'a', lat: 43.8),
        ]);
        expect(_shape(groups), [
          'start:a',
          'pickup:b+pickup:c',
          'dropoff:b+dropoff:c',
          'destination:a',
        ]);
      },
    );

    test('keeps apart stops that are far, of another kind or not adjacent', () {
      expect(
        groupRideStops([
          _stop(RideStopType.pickup, 'b'),
          _stop(RideStopType.pickup, 'c', lat: 43.71),
        ]),
        hasLength(2),
      );
      expect(
        groupRideStops([
          _stop(RideStopType.pickup, 'b'),
          _stop(RideStopType.dropoff, 'c'),
        ]),
        hasLength(2),
      );
      expect(
        groupRideStops([
          _stop(RideStopType.pickup, 'b'),
          _stop(RideStopType.pickup, 'x', lat: 43.8),
          _stop(RideStopType.pickup, 'c'),
        ]),
        hasLength(3),
      );
    });

    test('an empty list has no rows', () {
      expect(groupRideStops(const []), isEmpty);
    });
  });
}
