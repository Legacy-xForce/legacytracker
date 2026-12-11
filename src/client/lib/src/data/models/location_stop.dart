import 'location_model.dart';

/// A stay between two trips: where the person was, from arrival to departure.
class LocationStop {
  final DateTime startAt;
  final DateTime endAt;
  final double durationSeconds;
  final double latitude;
  final double longitude;
  final int pointCount;

  const LocationStop({
    required this.startAt,
    required this.endAt,
    required this.durationSeconds,
    required this.latitude,
    required this.longitude,
    required this.pointCount,
  });

  Duration get duration => Duration(seconds: durationSeconds.round());

  /// The place stayed at, as a point (timed at the arrival).
  LocationPoint get point => LocationPoint(
    latitude: latitude,
    longitude: longitude,
    timestamp: startAt,
  );

  factory LocationStop.fromJson(Map<String, dynamic> json) {
    return LocationStop(
      startAt: DateTime.parse(json['start_at'] as String),
      endAt: DateTime.parse(json['end_at'] as String),
      durationSeconds: (json['duration_seconds'] as num?)?.toDouble() ?? 0,
      latitude: (json['latitude'] as num).toDouble(),
      longitude: (json['longitude'] as num).toDouble(),
      pointCount: (json['point_count'] as num?)?.toInt() ?? 0,
    );
  }
}
