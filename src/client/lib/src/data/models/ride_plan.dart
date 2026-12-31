import 'package:latlong2/latlong.dart';

import '../../core/polyline.dart';

/// Which way the group is travelling.
enum RideDirection {
  /// Everyone starts where they are and goes to the place.
  toPlace('to_place'),

  /// Everyone starts at the place and is dropped at their own home.
  fromPlace('from_place');

  const RideDirection(this.wire);
  final String wire;

  static RideDirection parse(String? value) => values.firstWhere(
    (direction) => direction.wire == value,
    orElse: () => RideDirection.toPlace,
  );
}

enum RideMode {
  /// The least combined driving time of all cars.
  fastestTotal('fastest_total'),

  /// Trades some total time for a shorter longest ride, so no driver is stuck
  /// with an unfair detour.
  balancedDetours('balanced_detours');

  const RideMode(this.wire);
  final String wire;

  static RideMode parse(String? value) => values.firstWhere(
    (mode) => mode.wire == value,
    orElse: () => RideMode.fastestTotal,
  );
}

enum RideLocationKind { live, home, place, checkpoint, custom }

/// Where a person starts or ends. `live` and `home` are resolved by the
/// server, so no coordinates travel for them.
class RideLocation {
  const RideLocation._(
    this.kind, {
    this.checkpointId,
    this.latitude,
    this.longitude,
    this.label,
  });

  const RideLocation.live() : this._(RideLocationKind.live);
  const RideLocation.home() : this._(RideLocationKind.home);
  const RideLocation.place() : this._(RideLocationKind.place);
  const RideLocation.checkpoint(String id)
    : this._(RideLocationKind.checkpoint, checkpointId: id);
  const RideLocation.custom({
    required double latitude,
    required double longitude,
    String? label,
  }) : this._(
         RideLocationKind.custom,
         latitude: latitude,
         longitude: longitude,
         label: label,
       );

  final RideLocationKind kind;
  final String? checkpointId;
  final double? latitude;
  final double? longitude;
  final String? label;

  static RideLocation? fromJson(Map<String, dynamic>? json) =>
      switch (json?['source']) {
        'live' => const RideLocation.live(),
        'home' => const RideLocation.home(),
        'place' => const RideLocation.place(),
        'checkpoint' => RideLocation.checkpoint(
          json!['checkpoint_id'] as String,
        ),
        'custom' => RideLocation.custom(
          latitude: (json!['latitude'] as num).toDouble(),
          longitude: (json['longitude'] as num).toDouble(),
          label: json['label'] as String?,
        ),
        _ => null,
      };

  Map<String, dynamic> toJson() => switch (kind) {
    RideLocationKind.live => {'source': 'live'},
    RideLocationKind.home => {'source': 'home'},
    RideLocationKind.place => {'source': 'place'},
    RideLocationKind.checkpoint => {
      'source': 'checkpoint',
      'checkpoint_id': checkpointId,
    },
    RideLocationKind.custom => {
      'source': 'custom',
      'latitude': latitude,
      'longitude': longitude,
      if (label != null) 'label': label,
    },
  };

  @override
  bool operator ==(Object other) =>
      other is RideLocation &&
      other.kind == kind &&
      other.checkpointId == checkpointId &&
      other.latitude == latitude &&
      other.longitude == longitude &&
      other.label == label;

  @override
  int get hashCode => Object.hash(kind, checkpointId, latitude, longitude);
}

/// One person in the request.
class RideParticipant {
  const RideParticipant({
    required this.userId,
    required this.isDriver,
    this.manualName,
    this.passengerSeats,
    this.driverRequired,
    this.preferredDriverId,
    this.origin,
    this.destination,
  });

  final String userId;
  final bool isDriver;
  final String? manualName;

  /// Seats besides the driver's own; drivers only.
  final int? passengerSeats;

  /// Drivers only; null lets the server decide by direction.
  final bool? driverRequired;

  /// Passengers only: lock the person to this driver's car.
  final String? preferredDriverId;

  /// Null keeps the server's default for the direction.
  final RideLocation? origin;
  final RideLocation? destination;

  factory RideParticipant.fromJson(Map<String, dynamic> json) =>
      RideParticipant(
        userId: json['user_id'] as String,
        isDriver: json['role'] == 'driver',
        manualName: json['manual_name'] as String?,
        passengerSeats: json['passenger_seats'] as int?,
        driverRequired: json['driver_required'] as bool?,
        preferredDriverId: json['preferred_driver_id'] as String?,
        origin: RideLocation.fromJson(json['origin'] as Map<String, dynamic>?),
        destination: RideLocation.fromJson(
          json['destination'] as Map<String, dynamic>?,
        ),
      );

  Map<String, dynamic> toJson() => {
    'user_id': userId,
    if (manualName != null) 'manual_name': manualName,
    'role': isDriver ? 'driver' : 'passenger',
    if (isDriver && passengerSeats != null) 'passenger_seats': passengerSeats,
    if (isDriver && driverRequired != null) 'driver_required': driverRequired,
    if (!isDriver && preferredDriverId != null)
      'preferred_driver_id': preferredDriverId,
    if (origin != null) 'origin': origin!.toJson(),
    if (destination != null) 'destination': destination!.toJson(),
  };
}

/// What `POST /api/v1/rides/optimize` takes.
class RideRequest {
  const RideRequest({
    required this.direction,
    this.placeCheckpointId,
    this.placeLatitude,
    this.placeLongitude,
    this.placeLabel,
    required this.mode,
    required this.participants,
    this.departAt,
    this.refreshStale = false,
    this.avoidHighways = false,
  });

  final RideDirection direction;
  final String? placeCheckpointId;
  final double? placeLatitude;
  final double? placeLongitude;
  final String? placeLabel;
  final RideMode mode;
  final List<RideParticipant> participants;
  final DateTime? departAt;

  /// Ask phones with an old position for a fresh one first (slower).
  final bool refreshStale;
  final bool avoidHighways;

  factory RideRequest.fromJson(Map<String, dynamic> json) {
    final trip = json['trip'] as Map<String, dynamic>;
    final place = trip['place'] as Map<String, dynamic>?;
    final departure = trip['depart_at'] as String?;
    return RideRequest(
      direction: RideDirection.parse(trip['direction'] as String?),
      placeCheckpointId: place?['checkpoint_id'] as String?,
      placeLatitude: (place?['latitude'] as num?)?.toDouble(),
      placeLongitude: (place?['longitude'] as num?)?.toDouble(),
      placeLabel: place?['label'] as String?,
      mode: RideMode.parse(json['mode'] as String?),
      departAt: departure == null ? null : DateTime.parse(departure),
      avoidHighways: json['avoid_highways'] == true,
      participants: [
        for (final person in json['participants'] as List<dynamic>)
          RideParticipant.fromJson(person as Map<String, dynamic>),
      ],
    );
  }

  Map<String, dynamic> toJson() => {
    'trip': {
      'direction': direction.wire,
      'place': placeCheckpointId != null
          ? {'checkpoint_id': placeCheckpointId}
          : placeLatitude == null || placeLongitude == null
          ? null
          : {
              'latitude': placeLatitude,
              'longitude': placeLongitude,
              'label': placeLabel,
            },
      if (departAt != null) 'depart_at': departAt!.toUtc().toIso8601String(),
    },
    'mode': mode.wire,
    if (avoidHighways) 'avoid_highways': true,
    if (refreshStale) 'refresh_stale': true,
    'participants': [for (final p in participants) p.toJson()],
  };
}

class SavedRideSummary {
  const SavedRideSummary({required this.id, required this.name});

  final String id;
  final String name;

  factory SavedRideSummary.fromJson(Map<String, dynamic> json) =>
      SavedRideSummary(id: json['id'] as String, name: json['name'] as String);
}

enum RideStopType { start, pickup, dropoff, destination }

/// Stops this close count as one place (two riders in one building, or
/// everyone at the start of a return trip).
const _samePlaceM = 30;

/// A car's stops as timeline rows: consecutive pickups (or consecutive
/// dropoffs) at one place are one row, because they happen together.
List<List<RideStop>> groupRideStops(List<RideStop> stops) {
  const distance = Distance();
  final groups = <List<RideStop>>[];
  for (final stop in stops) {
    final head = groups.isEmpty ? null : groups.last.first;
    final together =
        head != null &&
        (stop.type == RideStopType.pickup ||
            stop.type == RideStopType.dropoff) &&
        head.type == stop.type &&
        distance.as(LengthUnit.Meter, head.position, stop.position) <=
            _samePlaceM;
    if (together) {
      groups.last.add(stop);
    } else {
      groups.add([stop]);
    }
  }
  return groups;
}

/// Where a stop's coordinates came from.
enum RideSource { live, home, custom, checkpoint, place }

class RideStop {
  const RideStop({
    required this.type,
    required this.userId,
    required this.label,
    required this.position,
    required this.eta,
    required this.legDurationS,
    required this.detourDeltaS,
    required this.source,
    this.fixAgeS,
    this.passengerIds = const [],
  });

  final RideStopType type;
  final String userId;
  final String label;
  final LatLng position;
  final DateTime eta;
  final int legDurationS;

  /// Seconds the car's trip grows because of this rider. The pickup and the
  /// dropoff of one rider carry the same number: do not add them up.
  final int detourDeltaS;
  final RideSource source;

  /// Live positions only: seconds since the phone last gave a sign of life.
  final int? fixAgeS;

  /// On the `destination` stop: riders who get out where the route ends.
  final List<String> passengerIds;

  factory RideStop.fromJson(Map<String, dynamic> json) => RideStop(
    type: RideStopType.values.firstWhere(
      (type) => type.name == json['type'],
      orElse: () => RideStopType.dropoff,
    ),
    userId: json['user_id'] as String,
    label: json['label'] as String,
    position: LatLng(
      (json['latitude'] as num).toDouble(),
      (json['longitude'] as num).toDouble(),
    ),
    eta: DateTime.parse(json['eta'] as String),
    legDurationS: (json['leg_duration_s'] as num).toInt(),
    detourDeltaS: (json['detour_delta_s'] as num).toInt(),
    source: RideSource.values.firstWhere(
      (source) => source.name == json['location_source'],
      orElse: () => RideSource.custom,
    ),
    fixAgeS: (json['fix_age_s'] as num?)?.toInt(),
    passengerIds: [
      for (final id in (json['passenger_ids'] as List<dynamic>? ?? const []))
        id as String,
    ],
  );
}

/// One car's route.
class RideCar {
  const RideCar({
    required this.driverId,
    required this.seatsUsed,
    required this.seatsTotal,
    required this.totalDurationS,
    required this.totalDistanceM,
    required this.directDurationS,
    required this.line,
    required this.googleMapsUrl,
    required this.stops,
  });

  final String driverId;
  final int seatsUsed;
  final int seatsTotal;
  final int totalDurationS;
  final int totalDistanceM;

  /// What the driver would drive alone from their start to their end.
  final int directDurationS;

  /// The road, decoded from the server's polyline.
  final List<LatLng> line;
  final String googleMapsUrl;
  final List<RideStop> stops;

  /// Minutes the riders add to the driver's own trip.
  int get extraMinutes {
    final extra = totalDurationS - directDurationS;
    return extra <= 0 ? 0 : (extra / 60).round();
  }

  factory RideCar.fromJson(Map<String, dynamic> json) => RideCar(
    driverId: json['driver_id'] as String,
    seatsUsed: (json['seats_used'] as num).toInt(),
    seatsTotal: (json['seats_total'] as num).toInt(),
    totalDurationS: (json['total_duration_s'] as num).toInt(),
    totalDistanceM: (json['total_distance_m'] as num).toInt(),
    directDurationS: (json['direct_duration_s'] as num).toInt(),
    line: decodePolyline(
      json['polyline'] as String,
      precision: (json['polyline_precision'] as num?)?.toInt() ?? 6,
    ),
    googleMapsUrl: json['google_maps_url'] as String,
    stops: [
      for (final stop in json['stops'] as List<dynamic>)
        RideStop.fromJson(stop as Map<String, dynamic>),
    ],
  );
}

/// A usable plan that deserves a second look.
class RideWarning {
  const RideWarning({required this.code, required this.message, this.userId});

  final String code;
  final String message;
  final String? userId;

  factory RideWarning.fromJson(Map<String, dynamic> json) => RideWarning(
    code: json['code'] as String,
    message: json['message'] as String? ?? '',
    userId: json['user_id'] as String?,
  );
}

/// What the server planned.
class RidePlan {
  const RidePlan({
    required this.direction,
    required this.mode,
    required this.departAt,
    required this.placeLabel,
    required this.optimal,
    required this.estimated,
    required this.cars,
    required this.warnings,
  });

  final RideDirection direction;
  final RideMode mode;
  final DateTime departAt;
  final String placeLabel;

  /// False when the search ran out of time: a good plan, maybe not the best.
  final bool optimal;

  /// True when the times are straight-line guesses (no road network).
  final bool estimated;
  final List<RideCar> cars;
  final List<RideWarning> warnings;

  int get totalDurationS =>
      cars.fold(0, (sum, car) => sum + car.totalDurationS);

  int get longestDurationS => cars.fold(
    0,
    (longest, car) =>
        car.totalDurationS > longest ? car.totalDurationS : longest,
  );

  factory RidePlan.fromJson(Map<String, dynamic> json) => RidePlan(
    direction: RideDirection.parse(json['direction'] as String?),
    mode: RideMode.parse(json['mode'] as String?),
    departAt: DateTime.parse(json['depart_at'] as String),
    placeLabel:
        (json['place'] as Map<String, dynamic>?)?['label'] as String? ?? '',
    optimal: json['optimal'] as bool? ?? true,
    estimated: json['routing'] == 'estimate',
    cars: [
      for (final car in json['routes'] as List<dynamic>)
        RideCar.fromJson(car as Map<String, dynamic>),
    ],
    warnings: [
      for (final warning in json['warnings'] as List<dynamic>? ?? const [])
        RideWarning.fromJson(warning as Map<String, dynamic>),
    ],
  );
}
