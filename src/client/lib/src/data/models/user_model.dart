import 'location_model.dart';
import 'tracking_issue.dart';

class UserProfile {
  final String id;
  String name;
  String role;
  bool locationTrackingPaused;
  bool missingPermissions;
  bool batterySavingEnabled;

  /// False when this user has switched off sharing their location with us:
  /// they stay in the roster, but nothing about where they are comes through.
  bool sharesWithMe;
  int? batteryLevel;
  bool? isCharging;

  /// Installed app version this user's phone last reported; null until it does.
  String? appVersion;

  /// The checkpoint this user picked as their home, if any. Homes are public
  /// (so are checkpoints), and the group ride planner takes people home to it.
  String? homeCheckpointId;

  /// Phone settings this user's device last reported as blocking location
  /// updates; empty when nothing is wrong (or nothing was reported yet).
  List<TrackingIssue> trackingIssues;
  LocationPoint? lastLocation;

  /// Server-reported time this user's device last reached the server (trip
  /// upload, live point, on-demand ping or parked heartbeat).
  DateTime? lastSeenAt;

  /// When this user arrived where they are now — the start of the "Here for"
  /// counter. The newest fix can't serve as that: a parked phone still
  /// reports a fresh fix every few seconds while someone watches.
  DateTime? hereSince;

  /// Set on our own profile from the tracking engine (a trip is being
  /// recorded); peers are judged by their latest speed instead.
  bool? travelling;

  bool get isTravelling => travelling ?? (lastLocation?.isMoving ?? false);

  UserProfile({
    required this.id,
    required this.name,
    this.role = 'user',
    this.locationTrackingPaused = false,
    this.missingPermissions = false,
    this.batterySavingEnabled = false,
    this.sharesWithMe = true,
    this.batteryLevel,
    this.isCharging,
    this.appVersion,
    this.homeCheckpointId,
    this.trackingIssues = const [],
    this.lastLocation,
    this.lastSeenAt,
    this.hereSince,
  });

  /// The profile endpoint's reply (`GET /api/v1/profile`).
  factory UserProfile.fromJson(Map<String, dynamic> data) => UserProfile(
    id: data['id'] as String,
    name: data['name'] as String,
    role: data['role'] as String? ?? 'user',
    locationTrackingPaused: data['location_tracking_paused'] as bool? ?? false,
    missingPermissions: data['missing_permissions'] as bool? ?? false,
    batterySavingEnabled: data['battery_saving_enabled'] as bool? ?? false,
    batteryLevel: (data['battery_level'] as num?)?.toInt(),
    isCharging: data['is_charging'] as bool?,
    appVersion: data['app_version'] as String?,
    homeCheckpointId: data['home_checkpoint_id'] as String?,
  );

  /// Whether we haven't heard from this user's device for long enough that
  /// their marker should be greyed out. Parked devices check in about every
  /// half hour (longer in deep Doze) and answer a live ping within seconds
  /// of someone opening the map, so silence beyond this means the phone is
  /// off, offline or not sharing.
  static const staleThreshold = Duration(minutes: 90);

  bool get isStale {
    final seen = lastSeenAt;
    if (seen == null) return true;
    return DateTime.now().difference(seen) > staleThreshold;
  }
}
