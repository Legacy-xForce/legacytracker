import 'package:flutter/services.dart';
import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'package:legacytracker/src/data/models/map_viewer.dart';
import 'package:legacytracker/src/data/models/user_model.dart';
import 'package:legacytracker/src/data/network/backend.dart';
import 'package:legacytracker/src/features/location/tracking_engine.dart';
import 'package:legacytracker/src/features/tracking/tracking_controller.dart';

class _FakeBackend implements Backend {
  final mapActive = <bool>[];

  @override
  Stream<List<UserProfile>> get peerStream => const Stream.empty();

  @override
  Stream<List<MapViewer>> get viewerStream => const Stream.empty();

  @override
  Future<void> initialize() async {}

  @override
  void setMapActive(bool active) => mapActive.add(active);

  @override
  void suspend() {}

  @override
  void resume() {}

  @override
  Future<void> dispose() async {}
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  const channel = MethodChannel('legacytracker/tracking');
  final messenger =
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
  late List<MethodCall> calls;

  setUp(() {
    SharedPreferences.setMockInitialValues({});
    TrackingEngine.debugSupportedOverride = true;
    calls = [];
    messenger.setMockMethodCallHandler(channel, (call) async {
      calls.add(call);
      return null;
    });
  });

  tearDown(() {
    TrackingEngine.debugSupportedOverride = null;
    messenger.setMockMethodCallHandler(channel, null);
  });

  TrackingController controller(Backend backend) => TrackingController(
    backend: backend,
    baseUrl: 'http://localhost',
    getAccessToken: () => null,
  );

  List<Object?> visibility() => [
    for (final call in calls)
      if (call.method == 'setAppVisible') call.arguments['visible'],
  ];

  test(
    'going to the background reaches the engine before tracking is on',
    () async {
      // startTracking may already have told the engine `true`: the `false`
      // must not be dropped just because isTracking is not set yet (#266).
      final tracking = controller(_FakeBackend());
      tracking.didChangeAppLifecycleState(AppLifecycleState.paused);
      await pumpEventQueue();
      expect(tracking.isTracking, isFalse);
      expect(visibility(), [false]);
      tracking.dispose();
    },
  );

  test(
    'a controller created in the background does not claim the map is open',
    () {
      final binding = TestWidgetsFlutterBinding.instance;
      binding.handleAppLifecycleStateChanged(AppLifecycleState.hidden);
      binding.handleAppLifecycleStateChanged(AppLifecycleState.paused);
      addTearDown(() {
        binding.handleAppLifecycleStateChanged(AppLifecycleState.hidden);
        binding.handleAppLifecycleStateChanged(AppLifecycleState.inactive);
        binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
      });
      final backend = _FakeBackend();
      final tracking = controller(backend);
      tracking.setMapTabSelected(true);
      expect(backend.mapActive.last, isFalse);
      tracking.dispose();
    },
  );
}
