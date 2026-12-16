import 'package:flutter/widgets.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../../data/models/checkpoint.dart';
import '../../data/network/checkpoint_service.dart';
import '../../data/network/api_client.dart';

/// The shared checkpoint list. Created above the [MaterialApp] so pushed
/// routes (history, the checkpoints screen) see it too. It refetches on
/// sign-in, app resume and after our own changes; other users' edits show up
/// at the next refresh rather than live. Whether they are drawn on the map is
/// a per-phone choice that is remembered. The home checkpoint lives on the
/// server (everyone's homes feed the group ride planner), so it is fetched with
/// the list and changed through the API rather than remembered here.
class CheckpointsProvider extends ChangeNotifier with WidgetsBindingObserver {
  CheckpointsProvider({
    required this._service,
    Future<SharedPreferences>? prefs,
  }) : _prefsFuture = prefs {
    WidgetsBinding.instance.addObserver(this);
    prefs?.then((loaded) {
      // A toggle made before the stored choice arrived wins.
      if (_showOnMapChanged) return;
      _showOnMap = loaded.getBool(_showOnMapKey) ?? true;
      _notify();
    }, onError: (_) {});
  }

  static const _showOnMapKey = 'checkpoints_on_map';

  final CheckpointService _service;
  final Future<SharedPreferences>? _prefsFuture;
  bool _showOnMap = true;
  bool _showOnMapChanged = false;
  String? _homeCheckpointId;
  // Bumped by every pick and by sign-out, so a slower earlier answer can't
  // overwrite a newer choice.
  int _homeEdits = 0;

  List<Checkpoint> _checkpoints = const [];
  bool _loading = false;
  String? _error;
  String? _userId;
  String? Function() _getAccessToken = () => null;
  int _generation = 0;
  bool _disposed = false;

  List<Checkpoint> get checkpoints => _checkpoints;

  /// Whether the map draws the checkpoints. Street labels still resolve names
  /// from the list either way.
  bool get showOnMap => _showOnMap;

  /// The checkpoint the signed-in user picked as home, if any.
  String? get homeCheckpointId => _homeCheckpointId;

  /// The chosen home checkpoint, or null when none is picked or it was deleted.
  Checkpoint? get homeCheckpoint {
    final id = _homeCheckpointId;
    if (id == null) return null;
    for (final checkpoint in _checkpoints) {
      if (checkpoint.id == id) return checkpoint;
    }
    return null;
  }

  /// Picks [id] as home (null clears it). The change shows at once and is
  /// rolled back if the server refuses it; the [ApiException] is rethrown so
  /// the caller can tell the user.
  Future<void> setHomeCheckpoint(String? id) async {
    if (id == _homeCheckpointId) return;
    final previous = _homeCheckpointId;
    final generation = _generation;
    final edit = ++_homeEdits;
    _homeCheckpointId = id;
    _notify();
    try {
      await _service.setHomeCheckpoint(_requireToken(), id);
    } catch (_) {
      if (generation == _generation && edit == _homeEdits) {
        _homeCheckpointId = previous;
        _notify();
      }
      rethrow;
    }
  }

  Future<void> setShowOnMap(bool value) async {
    if (value == _showOnMap) return;
    _showOnMap = value;
    _showOnMapChanged = true;
    _notify();
    try {
      await (await _prefsFuture)?.setBool(_showOnMapKey, value);
    } catch (_) {
      // Only the remembered choice is lost.
    }
  }

  Future<void> toggleShowOnMap() => setShowOnMap(!_showOnMap);
  bool get isLoading => _loading;
  String? get error => _error;

  /// Called whenever auth state changes. Loads for a newly signed-in user and
  /// clears everything on sign-out.
  void bindSession({
    required String? userId,
    required String? Function() getAccessToken,
  }) {
    _getAccessToken = getAccessToken;
    if (userId == _userId) return;
    _userId = userId;
    _generation++;
    // A request from the previous account may still be in flight; let the
    // new session start its own instead of waiting on it.
    _loading = false;
    _checkpoints = const [];
    _homeCheckpointId = null;
    _homeEdits++;
    _error = null;
    if (userId == null) {
      _notify();
    } else {
      refresh();
    }
  }

  @visibleForTesting
  void debugSetCheckpoints(List<Checkpoint> checkpoints) {
    _checkpoints = checkpoints;
    _notify();
  }

  Checkpoint? resolve(double latitude, double longitude) =>
      resolveCheckpoint(latitude, longitude, _checkpoints);

  Future<void> refresh() async {
    final token = _getAccessToken();
    if (token == null || _loading) return;
    final generation = _generation;
    final edits = _homeEdits;
    _loading = true;
    _error = null;
    _notify();
    // Fetched alongside the list; failing to read it leaves the last known
    // pick in place instead of failing the list.
    final home = _service
        .homeCheckpointId(token)
        .then<({String? id})?>((id) => (id: id), onError: (_) => null);
    try {
      final list = await _service.list(token);
      final fetchedHome = await home;
      if (generation != _generation) return;
      list.sort((a, b) => a.name.toLowerCase().compareTo(b.name.toLowerCase()));
      _checkpoints = list;
      // A pick made while this was in flight is newer than the answer.
      if (fetchedHome != null && edits == _homeEdits) {
        _homeCheckpointId = fetchedHome.id;
      }
    } on ApiException catch (e) {
      if (generation != _generation) return;
      _error = e.message;
    } finally {
      if (generation == _generation) {
        _loading = false;
        _notify();
      }
    }
  }

  Future<void> create({
    required String name,
    required double latitude,
    required double longitude,
    required int radiusM,
    String emoji = '',
  }) async {
    await _service.create(
      _requireToken(),
      name: name,
      latitude: latitude,
      longitude: longitude,
      radiusM: radiusM,
      emoji: emoji,
    );
    await _reload();
  }

  Future<void> update(
    String id, {
    required String name,
    required double latitude,
    required double longitude,
    required int radiusM,
    String emoji = '',
  }) async {
    await _service.update(
      _requireToken(),
      id,
      name: name,
      latitude: latitude,
      longitude: longitude,
      radiusM: radiusM,
      emoji: emoji,
    );
    await _reload();
  }

  Future<void> delete(String id) async {
    try {
      await _service.delete(_requireToken(), id);
    } on ApiException catch (e) {
      // Already gone elsewhere: the list is simply stale.
      if (e.message != 'This checkpoint no longer exists.') rethrow;
    }
    await _reload();
  }

  Future<void> _reload() async {
    _loading = false;
    await refresh();
  }

  String _requireToken() {
    final token = _getAccessToken();
    if (token == null) {
      throw ApiException("You're signed out. Sign in again to continue.");
    }
    return token;
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state == AppLifecycleState.resumed && _userId != null) refresh();
  }

  void _notify() {
    if (!_disposed) notifyListeners();
  }

  @override
  void dispose() {
    _disposed = true;
    WidgetsBinding.instance.removeObserver(this);
    super.dispose();
  }
}
