import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';

import 'package:legacytracker/src/features/updates/app_updater.dart';
import 'package:legacytracker/src/features/updates/auto_update_setup_gate.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  const channel = MethodChannel('legacytracker/updates');
  final messenger =
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
  final calls = <String>[];

  /// The status the mock channel currently answers with; tests swap it to
  /// simulate granting (or refusing) the permission in Settings.
  late Map<String, Object?> current;

  Map<String, Object?> status({
    bool installPermission = false,
    bool silentInstall = false,
    bool supportsSilentInstall = true,
    bool automatic = true,
    int minSupported = 0,
  }) => {
    'currentVersionCode': 11,
    'currentVersionName': '1.1.0',
    'availableVersionCode': null,
    'availableVersionName': null,
    'minSupportedCode': minSupported,
    'installPermission': installPermission,
    'silentInstall': silentInstall,
    'supportsSilentInstall': supportsSilentInstall,
    'automatic': automatic,
    'lastCheckAt': DateTime.now().millisecondsSinceEpoch,
  };

  Future<void> pumpGate(WidgetTester tester) async {
    AppUpdater.debugSupportedOverride = true;
    messenger.setMockMethodCallHandler(channel, (call) async {
      calls.add(call.method);
      return current;
    });
    await tester.pumpWidget(
      // A Scaffold like the signed-in app's, so result snackbars can show.
      const MaterialApp(
        home: AutoUpdateSetupGate(child: Scaffold(body: Text('the app'))),
      ),
    );
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 300));
  }

  Future<void> resume(WidgetTester tester) async {
    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.paused);
    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 300));
  }

  tearDown(() {
    AppUpdater.debugSupportedOverride = null;
    messenger.setMockMethodCallHandler(channel, null);
    calls.clear();
  });

  testWidgets('asks once on open when silent setup is one grant away', (
    tester,
  ) async {
    current = status();
    await pumpGate(tester);
    expect(find.text('Turn on auto-updates'), findsOneWidget);
    expect(find.text('Allow in Settings'), findsOneWidget);
    expect(find.text('the app'), findsOneWidget);

    await tester.tap(find.text('Not now'));
    await tester.pumpAndSettle();
    expect(find.text('Turn on auto-updates'), findsNothing);
    expect(calls, isNot(contains('openInstallSettings')));

    // The refusal settles this launch: resume must not ask again.
    calls.clear();
    await resume(tester);
    expect(find.text('Turn on auto-updates'), findsNothing);
  });

  testWidgets('allow opens the install settings screen', (tester) async {
    current = status();
    await pumpGate(tester);
    await tester.tap(find.text('Allow in Settings'));
    await tester.pumpAndSettle();
    expect(calls, contains('openInstallSettings'));
    expect(find.text('Turn on auto-updates'), findsNothing);
  });

  testWidgets('no prompt when silent installs are already set up', (
    tester,
  ) async {
    current = status(installPermission: true, silentInstall: true);
    await pumpGate(tester);
    expect(find.text('Turn on auto-updates'), findsNothing);
    expect(find.text('the app'), findsOneWidget);
  });

  testWidgets('no prompt where the Android version always asks', (
    tester,
  ) async {
    // Pre-Android 12: granting the permission cannot make installs silent,
    // so the dialog would promise something it cannot deliver.
    current = status(supportsSilentInstall: false);
    await pumpGate(tester);
    expect(find.text('Turn on auto-updates'), findsNothing);
  });

  testWidgets('no prompt in builds that never update automatically', (
    tester,
  ) async {
    current = status(automatic: false);
    await pumpGate(tester);
    expect(find.text('Turn on auto-updates'), findsNothing);
  });

  testWidgets('no prompt while an update is required', (tester) async {
    current = status(minSupported: 12);
    await pumpGate(tester);
    expect(find.text('Turn on auto-updates'), findsNothing);
  });

  testWidgets('nothing where the app cannot update itself', (tester) async {
    AppUpdater.debugSupportedOverride = false;
    current = status();
    messenger.setMockMethodCallHandler(channel, (call) async {
      calls.add(call.method);
      return current;
    });
    await tester.pumpWidget(
      // A Scaffold like the signed-in app's, so result snackbars can show.
      const MaterialApp(
        home: AutoUpdateSetupGate(child: Scaffold(body: Text('the app'))),
      ),
    );
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 300));
    expect(find.text('Turn on auto-updates'), findsNothing);
    expect(find.text('the app'), findsOneWidget);
  });

  testWidgets('returning from Settings with the grant confirms it', (
    tester,
  ) async {
    current = status();
    await pumpGate(tester);
    await tester.tap(find.text('Allow in Settings'));
    await tester.pumpAndSettle();
    expect(calls, contains('openInstallSettings'));

    current = status(installPermission: true, silentInstall: true);
    await resume(tester);
    expect(find.textContaining('Auto-updates are on'), findsOneWidget);
    expect(find.text('Turn on auto-updates'), findsNothing);
  });

  testWidgets('returning from Settings without the grant says so once', (
    tester,
  ) async {
    current = status();
    await pumpGate(tester);
    await tester.tap(find.text('Allow in Settings'));
    await tester.pumpAndSettle();

    await resume(tester);
    expect(find.textContaining('Auto-updates are still off'), findsOneWidget);
    // Not trapped in a dialog loop: the map is usable, next launch asks again.
    expect(find.text('Turn on auto-updates'), findsNothing);
    expect(find.text('the app'), findsOneWidget);
  });
}
