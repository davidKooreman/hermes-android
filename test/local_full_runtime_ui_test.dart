// Widget coverage for the full on-device Hermes profile UI: the optional
// cloud-provider onboarding step, Settings → Local Hermes entries, the
// background toggle and native capability-driven notices. The native runtime
// lifecycle and background bridge are MethodChannel-boundary doubles; the
// dashboard wire is covered by local_full_runtime_loopback_test.dart.
import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:hermes_android/core/l10n/l10n.dart';
import 'package:hermes_android/core/services/connection_manager.dart';
import 'package:hermes_android/core/services/hermes_sign_in.dart';
import 'package:hermes_android/core/services/local_runtime_platform.dart';
import 'package:hermes_android/core/settings/settings_browser.dart';
import 'package:hermes_android/nextgen/data/local_background_controller.dart';
import 'package:hermes_android/nextgen/data/nextgen_gateway.dart';
import 'package:hermes_android/nextgen/nextgen_preferences.dart';
import 'package:hermes_android/nextgen/theme/nextgen_theme.dart';
import 'package:hermes_android/nextgen/ui/cloud_providers_page.dart';
import 'package:hermes_android/nextgen/ui/connect_screen.dart';
import 'package:hermes_android/nextgen/ui/local_runtime_screen.dart';
import 'package:hermes_android/nextgen/ui/nextgen_scope.dart';
import 'package:hermes_android/nextgen/ui/settings_page.dart';
import 'package:shared_preferences/shared_preferences.dart';

class _MemoryCredentials implements CredentialStore {
  final values = <String, String>{};
  @override
  String? readCached(String key) => values[key];
  @override
  Future<String?> read(String key) async => values[key];
  @override
  Future<void> write(String key, String value) async => values[key] = value;
  @override
  Future<void> delete(String key) async => values.remove(key);
}

class _Platform implements LocalRuntimePlatform {
  _Platform(this.caps, {bool installed = true})
    : status = LocalRuntimeStatus(
        supported: true,
        runtimeState: 'stopped',
        modelInstalled: installed,
        downloadState: installed ? 'ready' : 'idle',
      );

  final LocalRuntimeCapabilities caps;
  LocalRuntimeStatus status;
  final events = StreamController<LocalRuntimeStatus>.broadcast();

  @override
  Future<LocalRuntimeCapabilities> getCapabilities() async => caps;
  @override
  Future<LocalRuntimeStatus> getStatus() async => status;
  @override
  Stream<LocalRuntimeStatus> statusStream() => events.stream;

  @override
  Future<Map<String, Object?>> selectModel({String? modelId}) async => const {
    'ok': false,
    'errorCode': 'not_implemented',
  };
  @override
  Future<LocalRuntimeStartResult> startRuntime({String? modelId}) async {
    status = const LocalRuntimeStatus(
      supported: true,
      runtimeState: 'running',
      running: true,
      port: 41234,
      modelInstalled: true,
      downloadState: 'ready',
      generation: 1,
    );
    events.add(status);
    return const LocalRuntimeStartResult(
      ok: true,
      port: 41234,
      token: 'device-session-token',
      generation: 1,
    );
  }

  @override
  Future<void> stopRuntime() async {}
  @override
  Future<Map<String, Object?>> startDownload({String? modelId}) async => const {
    'ok': false,
  };
  @override
  Future<LocalRuntimeStatus> pauseDownload() async => status;
  @override
  Future<LocalRuntimeStatus> cancelDownload() async => status;
  @override
  Future<bool> deleteModel({String? modelId}) async => false;
}

class _Background implements LocalRuntimeBackgroundPlatform {
  _Background({this.available = true});
  final bool available;
  final calls = <bool>[];
  bool nativeEnabled = false;

  @override
  Future<LocalRuntimeBackgroundResult> setBackgroundEnabled(
    bool enabled,
  ) async {
    calls.add(enabled);
    if (!available) return LocalRuntimeBackgroundResult.unavailable;
    nativeEnabled = enabled;
    return LocalRuntimeBackgroundResult(ok: true, enabled: enabled);
  }

  @override
  Future<Map<String, Object?>> runtimeCapabilities() async => available
      ? {
          'profile': 'full',
          'backgroundSupported': true,
          'backgroundEnabled': nativeEnabled,
          'localModelForegroundOnly': true,
        }
      : const {};
}

LocalRuntimeCapabilities _caps({bool textOnly = false}) =>
    LocalRuntimeCapabilities(
      supported: true,
      buildEnabled: true,
      storageSufficient: true,
      memorySufficient: true,
      basicChatTextOnly: textOnly,
      runtimeForkShort: 'abc12345',
      runtimeForkBranch: 'feat/ares-mobile-full',
    );

Widget _app(Widget child) => MaterialApp(
  localizationsDelegates: AppLocalizations.localizationsDelegates,
  supportedLocales: AppLocalizations.supportedLocales,
  theme: nextGenTheme(Brightness.dark, NextGenLook.instance),
  home: child,
);

class _IdleGateway extends NextGenGateway {
  _IdleGateway(super.connection);
  @override
  void start() {}
}

Future<ConnectionManager> _manager() async {
  SharedPreferences.setMockInitialValues({});
  return ConnectionManager(
    await SharedPreferences.getInstance(),
    credentialStore: _MemoryCredentials(),
    nativePushSupported: false,
  );
}

Widget _settings(
  ConnectionManager manager,
  NextGenGateway gateway,
  List<SavedConnection> connections,
  LocalRuntimeController ctrl, {
  LocalCloudBackgroundController? background,
}) => _app(
  NgScope(
    connManager: manager,
    gateway: gateway,
    connections: connections,
    switchTo: (_) async {},
    addGateway: () async {},
    signOut: (_) async {},
    reload: () async {},
    signInAgain: () async {},
    localRuntime: ctrl,
    useLocalConnection: (_) async {},
    child: NgSettingsPage(
      initialCategory: SettingsCategory.connections,
      localBackground: background,
    ),
  ),
);

/// Scrolls [target] into view, failing on an assertion (not a lookup
/// StateError) when the product never builds it.
Future<void> _reveal(WidgetTester tester, Finder target) async {
  try {
    await tester.scrollUntilVisible(
      target,
      200,
      scrollable: find.byType(Scrollable).last,
    );
  } on StateError {
    // Fall through to the assertion below.
  }
  expect(target, findsOneWidget);
  await tester.ensureVisible(target);
  await tester.pumpAndSettle();
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  group('onboarding: optional cloud provider step after Use this device', () {
    Future<(List<SavedConnection>, _Platform)> openStep(
      WidgetTester tester,
    ) async {
      final manager = await _manager();
      final platform = _Platform(_caps());
      final ctrl = LocalRuntimeController(
        platform: platform,
        healthProbe: (_, _) async => true,
      );
      final connected = <SavedConnection>[];
      await tester.pumpWidget(
        _app(
          NgConnectScreen(
            connManager: manager,
            onConnected: connected.add,
            localRuntime: ctrl,
          ),
        ),
      );
      await tester.pumpAndSettle();
      final run = find.byKey(const ValueKey('ng-connect-run-local'));
      await tester.scrollUntilVisible(
        run,
        200,
        scrollable: find.byType(Scrollable).first,
      );
      await tester.tap(run);
      await tester.pumpAndSettle();
      final use = find.byKey(const ValueKey('ng-local-use-device-btn'));
      await tester.scrollUntilVisible(
        use,
        200,
        scrollable: find.byType(Scrollable).last,
      );
      await tester.tap(use);
      await tester.pumpAndSettle();
      return (connected, platform);
    }

    testWidgets('step is shown before connecting and Skip finishes setup', (
      tester,
    ) async {
      final (connected, _) = await openStep(tester);
      expect(
        find.byKey(const ValueKey('ng-onboarding-cloud-step')),
        findsOneWidget,
      );
      expect(find.text('Connect a cloud provider (optional)'), findsOneWidget);
      expect(connected, isEmpty, reason: 'the optional step comes first');

      await tester.tap(find.byKey(const ValueKey('ng-onboarding-cloud-skip')));
      await tester.pumpAndSettle();
      expect(connected, hasLength(1));
      expect(connected.single.isLocalDevice, isTrue);
      expect(
        find.byKey(const ValueKey('ng-onboarding-cloud-step')),
        findsNothing,
      );
    });

    testWidgets('Connect opens provider setup for the device account', (
      tester,
    ) async {
      final (connected, _) = await openStep(tester);
      expect(
        find.byKey(const ValueKey('ng-onboarding-cloud-connect')),
        findsOneWidget,
      );
      await tester.tap(
        find.byKey(const ValueKey('ng-onboarding-cloud-connect')),
      );
      await tester.pumpAndSettle();
      expect(find.byType(NgCloudProvidersPage), findsOneWidget);
      final page = tester.widget<NgCloudProvidersPage>(
        find.byType(NgCloudProvidersPage),
      );
      expect(page.connection.isLocalDevice, isTrue);
      expect(connected, isEmpty);

      await tester.pageBack();
      await tester.pumpAndSettle();
      // Back on the step: finishing still connects exactly once.
      await tester.tap(find.byKey(const ValueKey('ng-onboarding-cloud-skip')));
      await tester.pumpAndSettle();
      expect(connected, hasLength(1));
    });
  });

  group('Settings for the device account', () {
    testWidgets(
      'model management, picker and provider sign-in are offered on the device account',
      (tester) async {
        final manager = await _manager();
        final local = await manager.saveLocalDeviceConnection(
          port: 41234,
          sessionToken: 'device-session-token',
        );
        final ctrl = LocalRuntimeController(platform: _Platform(_caps()));
        await ctrl.refresh();
        final gateway = _IdleGateway(local);
        addTearDown(gateway.dispose);
        await tester.pumpWidget(
          _settings(
            manager,
            gateway,
            [local],
            ctrl,
            background: LocalCloudBackgroundController(
              platform: _Background(),
              requestNotificationPermission: () async => true,
            ),
          ),
        );
        await tester.pumpAndSettle();
        final ids = tester
            .widget<SettingsBrowser>(find.byType(SettingsBrowser))
            .items
            .map((item) => item.id)
            .toSet();
        expect(
          ids,
          containsAll(['models', 'ng.models.picker', 'provider.oauth']),
        );
      },
    );

    testWidgets(
      'Local Hermes card has a Cloud providers entry that opens setup',
      (tester) async {
        final manager = await _manager();
        final local = await manager.saveLocalDeviceConnection(
          port: 41234,
          sessionToken: 'device-session-token',
        );
        final ctrl = LocalRuntimeController(platform: _Platform(_caps()));
        await ctrl.refresh();
        final gateway = _IdleGateway(local);
        addTearDown(gateway.dispose);
        await tester.pumpWidget(
          _settings(
            manager,
            gateway,
            [local],
            ctrl,
            background: LocalCloudBackgroundController(
              platform: _Background(),
              requestNotificationPermission: () async => true,
            ),
          ),
        );
        await tester.pumpAndSettle();
        final row = find.byKey(
          const ValueKey('ng-settings-local-cloud-providers'),
        );
        await _reveal(tester, row);
        expect(find.text('Cloud providers'), findsWidgets);
        await tester.tap(row);
        await tester.pumpAndSettle();
        expect(find.byType(NgCloudProvidersPage), findsOneWidget);
        final page = tester.widget<NgCloudProvidersPage>(
          find.byType(NgCloudProvidersPage),
        );
        expect(page.connection.id, local.id);
        // The active device account reuses its own authenticated client.
        expect(identical(page.client, gateway.dashboard), isTrue);
      },
    );

    testWidgets(
      'Cloud providers entry targets the device account while a remote account is active',
      (tester) async {
        final manager = await _manager();
        final remote = await manager.saveSingleLoginConnection(
          url: GatewayUrl.parse('https://remote.example.com'),
          signInMethod: 'password',
          label: 'Remote',
          username: 'alice',
          password: 'pw',
        );
        final local = await manager.saveLocalDeviceConnection(
          port: 41234,
          sessionToken: 'device-session-token',
        );
        final ctrl = LocalRuntimeController(platform: _Platform(_caps()));
        await ctrl.refresh();
        final gateway = _IdleGateway(remote);
        addTearDown(gateway.dispose);
        await tester.pumpWidget(
          _settings(
            manager,
            gateway,
            [remote, local],
            ctrl,
            background: LocalCloudBackgroundController(
              platform: _Background(),
              requestNotificationPermission: () async => true,
            ),
          ),
        );
        await tester.pumpAndSettle();
        final row = find.byKey(
          const ValueKey('ng-settings-local-cloud-providers'),
        );
        await _reveal(tester, row);
        await tester.tap(row);
        await tester.pumpAndSettle();
        final page = tester.widget<NgCloudProvidersPage>(
          find.byType(NgCloudProvidersPage),
        );
        expect(page.connection.id, local.id);
        expect(page.client, isNull, reason: 'page owns a device-scoped client');
      },
    );
  });

  group('Keep working in background for cloud models', () {
    Future<void> pumpToggle(
      WidgetTester tester,
      LocalCloudBackgroundController background,
    ) async {
      final manager = await _manager();
      final local = await manager.saveLocalDeviceConnection(
        port: 41234,
        sessionToken: 'device-session-token',
      );
      final ctrl = LocalRuntimeController(platform: _Platform(_caps()));
      await ctrl.refresh();
      final gateway = _IdleGateway(local);
      addTearDown(gateway.dispose);
      await tester.pumpWidget(
        _settings(manager, gateway, [local], ctrl, background: background),
      );
      await tester.pumpAndSettle();
      final row = find.byKey(const ValueKey('ng-settings-local-background'));
      await _reveal(tester, row);
      expect(
        find.text('Keep working in background for cloud models'),
        findsOneWidget,
      );
    }

    Switch toggle(WidgetTester tester) => tester.widget<Switch>(
      find.byKey(const ValueKey('ng-settings-local-background-switch')),
    );

    testWidgets(
      'granting notifications enables native background and persists',
      (tester) async {
        final native = _Background();
        var asked = 0;
        final background = LocalCloudBackgroundController(
          platform: native,
          requestNotificationPermission: () async {
            asked++;
            return true;
          },
        );
        await pumpToggle(tester, background);
        expect(toggle(tester).value, isFalse);
        await tester.tap(
          find.byKey(const ValueKey('ng-settings-local-background-switch')),
        );
        await tester.pumpAndSettle();
        expect(asked, 1);
        expect(native.calls, [true]);
        expect(toggle(tester).value, isTrue);
        final prefs = await SharedPreferences.getInstance();
        expect(prefs.getBool(LocalCloudBackgroundController.prefsKey), isTrue);

        await tester.tap(
          find.byKey(const ValueKey('ng-settings-local-background-switch')),
        );
        await tester.pumpAndSettle();
        expect(native.calls, [true, false]);
        expect(toggle(tester).value, isFalse);
        expect(prefs.getBool(LocalCloudBackgroundController.prefsKey), isFalse);
      },
    );

    testWidgets('denied notifications keep it off without touching native', (
      tester,
    ) async {
      final native = _Background();
      final background = LocalCloudBackgroundController(
        platform: native,
        requestNotificationPermission: () async => false,
      );
      await pumpToggle(tester, background);
      await tester.tap(
        find.byKey(const ValueKey('ng-settings-local-background-switch')),
      );
      await tester.pumpAndSettle();
      expect(native.calls, isEmpty);
      expect(toggle(tester).value, isFalse);
      expect(
        find.text(
          'Allow notifications for Ares to keep working in the background.',
        ),
        findsOneWidget,
      );
      final prefs = await SharedPreferences.getInstance();
      expect(prefs.getBool(LocalCloudBackgroundController.prefsKey), isNull);
    });

    testWidgets('a build without the native bridge reports it and stays off', (
      tester,
    ) async {
      final native = _Background(available: false);
      final background = LocalCloudBackgroundController(
        platform: native,
        requestNotificationPermission: () async => true,
      );
      await pumpToggle(tester, background);
      await tester.tap(
        find.byKey(const ValueKey('ng-settings-local-background-switch')),
      );
      await tester.pumpAndSettle();
      expect(native.calls, [true]);
      expect(toggle(tester).value, isFalse);
      expect(
        find.text(
          "This build can't keep Hermes running in the background yet.",
        ),
        findsOneWidget,
      );
    });
  });

  group('native capability-driven Local Hermes notices', () {
    Future<void> pumpScreen(
      WidgetTester tester, {
      required bool textOnly,
    }) async {
      final manager = await _manager();
      final ctrl = LocalRuntimeController(
        platform: _Platform(_caps(textOnly: textOnly)),
      );
      await tester.pumpWidget(
        _app(
          NgLocalRuntimeScreen(
            connManager: manager,
            controller: ctrl,
            onConnected: (_) {},
          ),
        ),
      );
      await tester.pumpAndSettle();
    }

    testWidgets('full profile drops the zero-tool experimental notice', (
      tester,
    ) async {
      await pumpScreen(tester, textOnly: false);
      expect(find.textContaining('without agent tools'), findsNothing);
      expect(find.textContaining('(no tools, non-thinking)'), findsNothing);
      expect(
        find.textContaining('Hermes runs on this device with its tools'),
        findsOneWidget,
      );
    });

    testWidgets('a text-only native runtime keeps the honest restriction', (
      tester,
    ) async {
      await pumpScreen(tester, textOnly: true);
      expect(find.textContaining('without agent tools'), findsOneWidget);
    });
  });
}
