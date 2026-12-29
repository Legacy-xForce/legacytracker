import 'dart:async';
import 'dart:io' show Platform;

import 'package:flutter/material.dart';
import 'package:http/http.dart' as http;
import 'package:latlong2/latlong.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../../core/constants.dart';
import '../../data/models/location_model.dart';
import '../../data/models/map_viewer.dart';
import '../../data/models/user_model.dart';
import '../../data/network/backend.dart';
import '../../data/network/device_service.dart';
import '../location/battery_service.dart';
import '../location/tracking_engine.dart';
import '../location/tracking_permissions.dart';
import '../updates/app_updater.dart';
import 'last_known_center.dart';

/// UI-side view of location sharing.
///
/// Recording and uploading happen in the native [TrackingEngine], which keeps
/// running when this controller (and the whole Flutter UI) is gone. This
/// controller configures the engine, mirrors its fixes into the map while the
/// app is open, and keeps the WebSocket that delivers everyone else's
/// positions.
class TrackingController extends ChangeNotifier with WidgetsBindingObserver {
  TrackingController({
    required this.backend,
    required this.baseUrl,
    required this.getAccessToken,
    DeviceService? deviceService,
    BatteryService? batteryService,
    UserProfile? initialProfile,
    this.onDeviceReplaced,
  }) : deviceService = deviceService ?? DeviceService(baseUrl: baseUrl),
       batteryService = batteryService ?? BatteryService(),
       selfProfile = initialProfile ?? UserProfile(id: 'me', name: 'You') {
    WidgetsBinding.instance.addObserver(this);
    unawaited(_restoreCenter());
    unawaited(_readOwnAppVersion());
    _peerSubscription = backend.peerStream.listen((data) {
      peers = data;
      _notify();
    });
    _viewerSubscription = backend.viewerStream.listen((data) {
      viewers = data;
      _notify();
    });
  }

  final Backend backend;
  final String baseUrl;
  final String? Function() getAccessToken;
  final DeviceService deviceService;
  final BatteryService batteryService;
  final UserProfile selfProfile;

  /// The account signed in on another phone, which took this install's
  /// upload credential away. The app signs out instead of registering again.
  final VoidCallback? onDeviceReplaced;

  bool isTracking = false;
  bool permissionGranted = false;
  LocationPoint? lastLocation;
  List<UserProfile> peers = [];

  /// Who has the live map open right now, ourselves included.
  List<MapViewer> viewers = [];
  TrackingStatus status = const TrackingStatus();

  StreamSubscription<List<UserProfile>>? _peerSubscription;
  StreamSubscription<List<MapViewer>>? _viewerSubscription;
  StreamSubscription<Map<String, dynamic>>? _engineSubscription;
  StreamSubscription<void>? _batterySubscription;
  Timer? _batteryRefreshTimer;
  bool _reregistering = false;
  bool _awaitingAnchor = false;

  LatLng get mapCenter {
    if (lastLocation != null &&
        lastLocation!.latitude.isFinite &&
        lastLocation!.longitude.isFinite) {
      return LatLng(lastLocation!.latitude, lastLocation!.longitude);
    }
    // Before the engine's first fix lands, fall back to where this device
    // last saw the user, so the map opens on a place instead of the globe.
    return _cachedCenter ?? AppConstants.defaultMapCenter;
  }

  late final LastKnownCenter _lastCenter = LastKnownCenter(selfProfile.id);
  LatLng? _cachedCenter;
  LatLng? _lastStoredCenter;
  bool _disposed = false;

  /// Whether the map has a real place to open on: a live fix, or the one
  /// cached from the last session.
  bool get hasKnownLocation => lastLocation != null || _cachedCenter != null;

  /// The engine knows the installed version natively; the UI's own profile
  /// (which the stream deliberately skips) reads it from the updater instead.
  Future<void> _readOwnAppVersion() async {
    final status = await AppUpdater.status();
    if (_disposed || status == null || status.currentVersionName.isEmpty) {
      return;
    }
    selfProfile.appVersion = status.currentVersionName;
    _notify();
  }

  Future<void> _restoreCenter() async {
    final center = await _lastCenter.load();
    if (center == null || _disposed) return;
    _cachedCenter = center;
    if (lastLocation == null) _notify();
  }

  /// Keep the newest fix for the next cold start. Written only when the
  /// position moved a block, so a drive does not hammer the preferences.
  void _rememberCenter(LocationPoint point) {
    final stored = _lastStoredCenter;
    if (stored != null &&
        (point.latitude - stored.latitude).abs() < 0.0005 &&
        (point.longitude - stored.longitude).abs() < 0.0005) {
      return;
    }
    final center = LatLng(point.latitude, point.longitude);
    _lastStoredCenter = center;
    _cachedCenter = center;
    unawaited(_lastCenter.save(center));
  }

  // ── App lifecycle ─────────────────────────────────────────────────────────

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    switch (state) {
      case AppLifecycleState.resumed:
        _setAppForeground(true);
        // Permissions may have been changed in Settings meanwhile.
        if (isTracking) unawaited(_rearm());
        // The account may have signed in on another phone meanwhile.
        unawaited(_checkDeviceStillCurrent());
        break;
      case AppLifecycleState.paused:
      case AppLifecycleState.detached:
        _setAppForeground(false);
        break;
      default:
        break;
    }
  }

  // Whether TrackingScreen currently has its Map tab selected, and whether
  // the app itself is in the foreground — combined, these decide whether the
  // live map is actually visible to the user right now. The Map tab is the
  // landing tab. The app is foregrounded unless the lifecycle already says
  // otherwise: iOS can start Flutter for a background launch, where no
  // `paused` ever follows to correct a default of true.
  bool _isMapTabSelected = true;
  bool _isAppForeground = _startsInForeground(
    WidgetsBinding.instance.lifecycleState,
  );

  static bool _startsInForeground(AppLifecycleState? state) => switch (state) {
    AppLifecycleState.hidden ||
    AppLifecycleState.paused ||
    AppLifecycleState.detached => false,
    _ => true,
  };

  void _setAppForeground(bool foreground) {
    if (foreground) {
      backend.resume();
    } else {
      backend.suspend();
    }
    _isAppForeground = foreground;
    _syncMapActive();
    // Always, even while startTracking is still running: it may already have
    // told the engine `true`, and skipping this `false` left GPS on (#266).
    // While tracking is off the engine only remembers it.
    unawaited(TrackingEngine.setAppVisible(foreground));
    if (!isTracking) return;
    if (foreground) {
      _startBatteryMonitoring();
      unawaited(refreshStatus());
    } else {
      _stopBatteryMonitoring();
    }
  }

  /// Forwarded from [TrackingScreen] whenever the Map tab becomes or stops
  /// being the visible tab, so the server only asks devices to stream live
  /// while someone can actually see them move.
  void setMapTabSelected(bool selected) {
    _isMapTabSelected = selected;
    _syncMapActive();
  }

  int _openRideMaps = 0;

  /// Keep live positions flowing while a ride map is open over another tab.
  VoidCallback openRideMap() {
    _openRideMaps++;
    _syncMapActive();
    return () {
      _openRideMaps--;
      _syncMapActive();
    };
  }

  void _syncMapActive() {
    if (_disposed) return;
    backend.setMapActive(
      _isAppForeground && (_isMapTabSelected || _openRideMaps > 0),
    );
  }

  // ── Tracking ──────────────────────────────────────────────────────────────

  Future<void> startTracking() async {
    if (isTracking) return;

    // The realtime stream is what shows everyone else on the map, so it must
    // not wait on our own location permission. Best-effort: recording and the
    // UI both work without it.
    backend.initialize().catchError((_) {});

    // The device registration also authorizes arrival pushes. It must exist
    // even when this phone declines to share its own location.
    final configured = await _configureEngine();
    permissionGranted = await TrackingPermissions.request();
    if (!permissionGranted) {
      _notify();
      return;
    }

    _engineSubscription ??= TrackingEngine.events.listen(_onEngineEvent);
    if (configured) {
      await TrackingEngine.start();
      await TrackingEngine.setAppVisible(_isAppForeground);
      _startBatteryMonitoring();
      // Sharing is only really on once the engine accepted the config.
      isTracking = true;
    }
    _notify();
    unawaited(refreshStatus());
  }

  /// Pauses sharing: the engine disarms every trigger. Already-recorded
  /// points still upload.
  Future<void> stopTracking() async {
    if (!isTracking) return;
    await TrackingEngine.stop();
    _stopBatteryMonitoring();
    isTracking = false;
    _notify();
    unawaited(refreshStatus());
  }

  Future<void> refreshStatus() async {
    if (_disposed) return;
    status = await TrackingEngine.status();
    if (_disposed) return;
    _syncSelfDwell();
    _notify();
  }

  /// Our own "Here for" comes from the engine's parking anchor — the time it
  /// decided we stopped — not from the newest fix, which is seconds old
  /// whenever the app is open.
  void _syncSelfDwell() {
    selfProfile.travelling = status.mode == TrackingMode.moving;
    selfProfile.hereSince = status.mode == TrackingMode.stationary
        ? status.stationarySince
        : null;
    // Only while sharing: with it off nothing is expected to update.
    selfProfile.trackingIssues = isTracking && status.mode != TrackingMode.off
        ? status.issues
        : const [];
  }

  /// Re-applies configuration so the engine picks up permission changes.
  Future<void> _rearm() async {
    await TrackingEngine.start();
    await refreshStatus();
  }

  Future<bool> _configureEngine() async {
    final credential = await _uploadCredential();
    if (credential == null) {
      unawaited(TrackingEngine.log('auth', 'Not configured: no session'));
      return false;
    }
    // The engine may hold a newer, rotated token than ours; use whichever
    // it actually uploads with.
    final effective = await TrackingEngine.configure(
      baseUrl: baseUrl,
      authHeader: credential.header,
      userId: selfProfile.id,
      batterySaver: selfProfile.batterySavingEnabled,
      deviceId: credential.deviceId,
    );
    unawaited(_migrateLegacyQueue(effective ?? credential.header));
    return true;
  }

  /// One-time upgrade step from the previous Dart/foreground-service
  /// implementation: uploads any points still sitting in its
  /// SharedPreferences outbox (already in the server's payload format), then
  /// removes its leftover keys.
  Future<void> _migrateLegacyQueue(String authHeader) async {
    final prefs = await SharedPreferences.getInstance();
    final raw = prefs.getString(_legacyOutboxKey);
    if (raw != null && raw.isNotEmpty && raw != '[]') {
      try {
        final response = await http
            .post(
              Uri.parse('$baseUrl/api/v1/location'),
              headers: {
                'content-type': 'application/json',
                'authorization': authHeader,
              },
              body: raw,
            )
            .timeout(const Duration(seconds: 30));
        // 400: nothing usable in there; anything else non-2xx: retry later.
        if (response.statusCode >= 300 && response.statusCode != 400) return;
        unawaited(
          TrackingEngine.log('upload', 'Uploaded the pre-upgrade queue'),
        );
      } catch (_) {
        return;
      }
    }
    for (final key in _legacyKeys) {
      await prefs.remove(key);
    }
  }

  static const _legacyOutboxKey = 'pending_location_points';
  static const _legacyKeys = [
    _legacyOutboxKey,
    'pacing_mode',
    'battery_saving_enabled',
    'app_foreground',
    'bg_base_url',
    'bg_current_interval_ms',
    'bg_service_running',
    'debug_activity_log',
    'debug_last_tick',
    'debug_last_success',
  ];

  /// The engine's upload credential: this install's device token, registered
  /// once per account. Falls back to the session JWT against servers without
  /// device registration — refreshed into the engine whenever the app opens.
  /// [deviceId] is null for that fallback.
  Future<({String header, String? deviceId})?> _uploadCredential({
    bool forceRegister = false,
  }) async {
    final prefs = await SharedPreferences.getInstance();
    final cached = await DeviceCredentialStore.load(prefs);
    final ({String header, String? deviceId})? cachedCredential = cached == null
        ? null
        : (header: cached.authHeader, deviceId: cached.deviceId);
    final accessToken = getAccessToken();
    if (!forceRegister && cached != null && cached.userId == selfProfile.id) {
      // Another phone may have signed in since this one last ran: its
      // credential is gone and registering again would take the account back.
      final status = accessToken == null
          ? null
          : await deviceService.status(accessToken, cached.deviceId);
      if (status?.replaced == true) {
        _reportDeviceReplaced();
        return null;
      }
      if (status?.active != false) return cachedCredential;
    }
    if (accessToken == null) return cachedCredential;
    try {
      final credentials = await deviceService.register(
        accessToken,
        userId: selfProfile.id,
        platform: Platform.operatingSystem,
        replaces: cached?.deviceId,
      );
      await DeviceCredentialStore.save(prefs, credentials);
      unawaited(TrackingEngine.log('auth', 'Registered upload credentials'));
      return (header: credentials.authHeader, deviceId: credentials.deviceId);
    } on DeviceReplacedException {
      unawaited(
        TrackingEngine.log(
          'auth',
          'This phone was signed out by a sign-in on another phone',
        ),
      );
      onDeviceReplaced?.call();
      return null;
    } catch (error) {
      unawaited(
        TrackingEngine.log(
          'auth',
          'Device registration failed ($error); using the session token',
        ),
      );
      return (header: 'Bearer $accessToken', deviceId: null);
    }
  }

  void _reportDeviceReplaced() {
    unawaited(
      TrackingEngine.log(
        'auth',
        'This phone was signed out by a sign-in on another phone',
      ),
    );
    onDeviceReplaced?.call();
  }

  /// Whether this install's stored device is still the account's. Called when
  /// the app comes back to the foreground; does nothing without a stored
  /// credential.
  Future<void> _checkDeviceStillCurrent() async {
    final prefs = await SharedPreferences.getInstance();
    final cached = await DeviceCredentialStore.load(prefs);
    if (cached == null || cached.userId != selfProfile.id) return;
    final accessToken = getAccessToken();
    if (accessToken == null) return;
    final status = await deviceService.status(accessToken, cached.deviceId);
    if (status?.replaced == true) _reportDeviceReplaced();
  }

  void _onEngineEvent(Map<String, dynamic> event) {
    switch (event['type']) {
      case 'location':
        final point = TrackingFix.fromMap(event).toLocationPoint();
        if (!point.latitude.isFinite || !point.longitude.isFinite) return;
        lastLocation = point;
        _rememberCenter(point);
        selfProfile.lastLocation = point;
        _notify();
        // The engine anchors the parking spot on its first fix without a
        // state change of its own; pick the anchor up as soon as it exists.
        if (isTracking &&
            !_awaitingAnchor &&
            status.mode != TrackingMode.moving &&
            status.stationarySince == null) {
          _awaitingAnchor = true;
          unawaited(
            refreshStatus().whenComplete(() => _awaitingAnchor = false),
          );
        }
        break;
      case 'state':
      case 'upload':
        unawaited(refreshStatus());
        break;
      case 'auth_required':
        unawaited(_reregister());
        break;
    }
  }

  /// The server rejected the engine's credential (revoked, or an expired
  /// session-token fallback): register a fresh one.
  Future<void> _reregister() async {
    if (_reregistering) return;
    _reregistering = true;
    try {
      final credential = await _uploadCredential(forceRegister: true);
      if (credential == null) return;
      await TrackingEngine.configure(
        baseUrl: baseUrl,
        authHeader: credential.header,
        userId: selfProfile.id,
        batterySaver: selfProfile.batterySavingEnabled,
        deviceId: credential.deviceId,
      );
    } finally {
      _reregistering = false;
    }
  }

  // Keep [selfProfile]'s battery fields fresh for our own marker: react to
  // charging-state changes immediately and re-poll the level periodically
  // (the platform doesn't push level changes). The engine reports battery
  // to the server itself.
  void _startBatteryMonitoring() {
    _refreshBattery();
    _batterySubscription?.cancel();
    _batterySubscription = batteryService.onChanged.listen(
      (_) => _refreshBattery(),
    );
    _batteryRefreshTimer?.cancel();
    _batteryRefreshTimer = Timer.periodic(
      const Duration(minutes: 1),
      (_) => _refreshBattery(),
    );
  }

  void _stopBatteryMonitoring() {
    _batterySubscription?.cancel();
    _batterySubscription = null;
    _batteryRefreshTimer?.cancel();
    _batteryRefreshTimer = null;
  }

  Future<void> _refreshBattery() async {
    final snapshot = await batteryService.read();
    if (_disposed) return;
    if (snapshot.level == null && snapshot.isCharging == null) return;
    selfProfile.batteryLevel = snapshot.level;
    selfProfile.isCharging = snapshot.isCharging;
    _notify();
  }

  void setSelfProfile(UserProfile profile) {
    final previousBatterySavingEnabled = selfProfile.batterySavingEnabled;
    selfProfile.name = profile.name;
    selfProfile.role = profile.role;
    selfProfile.batterySavingEnabled = profile.batterySavingEnabled;
    if (isTracking &&
        previousBatterySavingEnabled != profile.batterySavingEnabled) {
      unawaited(_configureEngine());
    }
    _notify();
  }

  void _notify() {
    if (!_disposed) notifyListeners();
  }

  @override
  void dispose() {
    // The engine is deliberately left running: tracking outlives the UI.
    // Signing out stops it (see AuthProvider).
    _disposed = true;
    WidgetsBinding.instance.removeObserver(this);
    _engineSubscription?.cancel();
    _peerSubscription?.cancel();
    _viewerSubscription?.cancel();
    _stopBatteryMonitoring();
    backend.dispose();
    super.dispose();
  }
}
