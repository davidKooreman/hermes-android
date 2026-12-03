// First-run setup: NextGen is the default interface for new installs, a
// saved (or implied, upgraded-install) Classic is kept, and both setup
// screens open with the large Ares brand.
import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:hermes_android/core/services/android_launch_intent_service.dart';
import 'package:hermes_android/core/services/android_share_intent_service.dart';
import 'package:hermes_android/core/services/hermes_sign_in.dart';
import 'package:hermes_android/main.dart';
import 'package:hermes_android/nextgen/nextgen_home.dart';
import 'package:hermes_android/nextgen/nextgen_preferences.dart';
import 'package:hermes_android/nextgen/ui/brand.dart';
import 'package:shared_preferences/shared_preferences.dart';

const _brand = ValueKey('setup-brand-header');

String _savedConnection() => jsonEncode({
  'id': 'saved-id',
  'label': 'Saved',
  'host': 'example.invalid',
  'port': 8642,
  'use_https': false,
});

Finder get _choice => find.byWidgetPredicate((w) => w is SegmentedButton<bool>);

Set<bool> _selected(WidgetTester tester) =>
    tester.widget<SegmentedButton<bool>>(_choice).selected;

Future<void> _launch(
  WidgetTester tester,
  Map<String, Object> initial, {
  Size size = const Size(393, 852),
  double textScale = 1,
}) async {
  tester.view.physicalSize = size;
  tester.view.devicePixelRatio = 1;
  tester.platformDispatcher.textScaleFactorTestValue = textScale;
  addTearDown(tester.view.reset);
  addTearDown(tester.platformDispatcher.clearTextScaleFactorTestValue);
  SharedPreferences.setMockInitialValues(initial);
  await tester.pumpWidget(const StartupApp());
  await tester.pumpAndSettle();
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  const shareChannel = MethodChannel(AndroidShareIntentService.channelName);
  const launchChannel = MethodChannel(AndroidLaunchIntentService.channelName);
  final messenger =
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;

  setUp(() {
    FlutterSecureStorage.setMockInitialValues({});
    HermesSignInVault.resetForTesting(MemorySignInSecretStore());
    messenger.setMockMethodCallHandler(shareChannel, (_) async => null);
    messenger.setMockMethodCallHandler(launchChannel, (_) async => null);
    nextGenEnabled.value = false;
  });
  tearDown(() {
    messenger.setMockMethodCallHandler(shareChannel, null);
    messenger.setMockMethodCallHandler(launchChannel, null);
    nextGenEnabled.value = false;
  });

  group('install default', () {
    test('a fresh install resolves to NextGen and pins it', () async {
      SharedPreferences.setMockInitialValues({});
      final prefs = await SharedPreferences.getInstance();
      NextGenPreferences.load(prefs);
      expect(nextGenEnabled.value, isTrue);
      await NextGenPreferences.pinInstallDefault(prefs);
      expect(prefs.getBool(NextGenPreferences.enabledKey), isTrue);

      // Continuing without touching the choice: a gateway is saved, the app
      // relaunches, and NextGen is still the interface.
      await prefs.setStringList('saved_connections', [_savedConnection()]);
      nextGenEnabled.value = false;
      NextGenPreferences.load(prefs);
      expect(nextGenEnabled.value, isTrue);
    });

    test('an upgraded install that never chose keeps Classic', () async {
      SharedPreferences.setMockInitialValues({
        'saved_connections': [_savedConnection()],
      });
      final prefs = await SharedPreferences.getInstance();
      NextGenPreferences.load(prefs);
      expect(nextGenEnabled.value, isFalse);
      await NextGenPreferences.pinInstallDefault(prefs);
      expect(prefs.getBool(NextGenPreferences.enabledKey), isFalse);
      // The pinned Classic survives losing every connection.
      await prefs.remove('saved_connections');
      NextGenPreferences.load(prefs);
      expect(nextGenEnabled.value, isFalse);
    });

    test('a saved choice always wins and is never overwritten', () async {
      for (final saved in [true, false]) {
        for (final hasConnections in [true, false]) {
          SharedPreferences.setMockInitialValues({
            NextGenPreferences.enabledKey: saved,
            if (hasConnections) 'saved_connections': [_savedConnection()],
          });
          final prefs = await SharedPreferences.getInstance();
          NextGenPreferences.load(prefs);
          expect(nextGenEnabled.value, saved);
          await NextGenPreferences.pinInstallDefault(prefs);
          expect(prefs.getBool(NextGenPreferences.enabledKey), saved);
        }
      }
    });
  });

  testWidgets('fresh install opens NextGen setup with NextGen selected first', (
    tester,
  ) async {
    await _launch(tester, {});
    expect(find.byType(NextGenHome), findsOneWidget);
    expect(find.byType(HomeScreen), findsNothing);
    expect(nextGenEnabled.value, isTrue);
    final prefs = await SharedPreferences.getInstance();
    expect(prefs.getBool(NextGenPreferences.enabledKey), isTrue);

    expect(find.byKey(_brand), findsOneWidget);
    expect(
      find.descendant(
        of: find.byKey(_brand),
        matching: find.byType(NgBrandLogo),
      ),
      findsOneWidget,
    );
    expect(
      find.descendant(
        of: find.byKey(_brand),
        matching: find.byType(NgBrandWordmark),
      ),
      findsOneWidget,
    );
    expect(find.text('ARES'), findsOneWidget);
    // The brand sits above the welcome title and the choice.
    final brandBottom = tester.getBottomLeft(find.byKey(_brand)).dy;
    expect(
      tester.getTopLeft(find.text('Welcome to Ares')).dy,
      greaterThan(brandBottom),
    );
    expect(tester.getTopLeft(_choice).dy, greaterThan(brandBottom));
    expect(
      tester.getSize(find.byType(NgBrandLogo)).width,
      greaterThanOrEqualTo(72),
    );

    expect(_selected(tester), {true});
    final nextGenX = tester
        .getCenter(find.byKey(const Key('setup-interface-nextgen')))
        .dx;
    final classicX = tester
        .getCenter(find.byKey(const Key('setup-interface-classic')))
        .dx;
    expect(nextGenX, lessThan(classicX));
    expect(tester.takeException(), isNull);
  });

  testWidgets('choosing Classic in setup is saved and survives relaunch', (
    tester,
  ) async {
    await _launch(tester, {});
    await tester.tap(find.byKey(const Key('setup-interface-classic')));
    await tester.pumpAndSettle();
    expect(find.byType(HomeScreen), findsOneWidget);
    expect(nextGenEnabled.value, isFalse);
    final prefs = await SharedPreferences.getInstance();
    expect(prefs.getBool(NextGenPreferences.enabledKey), isFalse);

    // Relaunch with the same storage: Classic stays.
    final stored = {for (final key in prefs.getKeys()) key: prefs.get(key)!};
    await tester.pumpWidget(const SizedBox());
    await _launch(tester, stored);
    expect(find.byType(HomeScreen), findsOneWidget);
    expect(nextGenEnabled.value, isFalse);
  });

  testWidgets('saved Classic setup keeps Classic with the brand on top', (
    tester,
  ) async {
    await _launch(tester, {NextGenPreferences.enabledKey: false});
    expect(find.byType(HomeScreen), findsOneWidget);
    expect(find.byType(NextGenHome), findsNothing);
    expect(nextGenEnabled.value, isFalse);
    expect(_selected(tester), {false});
    expect(find.byKey(_brand), findsOneWidget);
    // The large wordmark replaces the app bar title on the empty screen.
    expect(find.text('ARES'), findsOneWidget);
    final brandBottom = tester.getBottomLeft(find.byKey(_brand)).dy;
    expect(tester.getTopLeft(_choice).dy, greaterThan(brandBottom));
    final prefs = await SharedPreferences.getInstance();
    expect(prefs.getBool(NextGenPreferences.enabledKey), isFalse);
  });

  testWidgets('an upgraded install with gateways stays in Classic', (
    tester,
  ) async {
    await _launch(tester, {
      'saved_connections': [_savedConnection()],
    });
    expect(find.byType(HomeScreen), findsOneWidget);
    expect(nextGenEnabled.value, isFalse);
    final prefs = await SharedPreferences.getInstance();
    expect(prefs.getBool(NextGenPreferences.enabledKey), isFalse);
    // Connected: no setup brand, the app bar keeps its title.
    expect(find.byKey(_brand), findsNothing);
    expect(find.text('ARES'), findsOneWidget);
  });

  for (final classic in [false, true]) {
    for (final size in [const Size(320, 568), const Size(568, 320)]) {
      testWidgets(
        '${classic ? 'Classic' : 'NextGen'} setup fits ${size.width.toInt()}x'
        '${size.height.toInt()} at 2x text',
        (tester) async {
          await _launch(
            tester,
            {if (classic) NextGenPreferences.enabledKey: false},
            size: size,
            textScale: 2,
          );
          expect(tester.takeException(), isNull);
          final header = tester.getRect(find.byKey(_brand));
          expect(header.left, greaterThanOrEqualTo(0));
          expect(header.right, lessThanOrEqualTo(size.width));
          final logo = tester.getRect(find.byType(NgBrandLogo));
          expect(logo.left, greaterThanOrEqualTo(0));
          expect(logo.right, lessThanOrEqualTo(size.width));
          // The rest of setup stays reachable by scrolling.
          await tester.scrollUntilVisible(
            find.byKey(const Key('setup-interface-choice')),
            200,
            scrollable: find.byType(Scrollable).first,
          );
          expect(tester.takeException(), isNull);
        },
      );
    }
  }

  testWidgets('desktop setup shows the larger brand', (tester) async {
    await _launch(tester, {}, size: const Size(1280, 900));
    expect(tester.getSize(find.byType(NgBrandLogo)).width, greaterThan(120));
    expect(tester.takeException(), isNull);
  });
}
