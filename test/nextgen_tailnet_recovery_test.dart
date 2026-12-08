import 'dart:async';
import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:hermes_android/core/services/connection_manager.dart';
import 'package:hermes_android/core/services/tailnet_native.dart';
import 'package:hermes_android/core/services/tailnet_node.dart';
import 'package:hermes_android/core/services/tailnet_runtime.dart';
import 'package:hermes_android/core/services/tailnet_settings.dart';
import 'package:hermes_android/l10n/app_localizations.dart';
import 'package:hermes_android/nextgen/data/nextgen_gateway.dart';
import 'package:hermes_android/nextgen/nextgen_home.dart';
import 'package:hermes_android/nextgen/nextgen_preferences.dart';
import 'package:hermes_android/nextgen/theme/nextgen_theme.dart';
import 'package:hermes_android/nextgen/ui/connect_screen.dart';
import 'package:shared_preferences/shared_preferences.dart';

final class _MemoryStore implements CredentialStore {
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

final class _Backend implements TailnetNodeBackend {
  int starts = 0;
  int closes = 0;
  Completer<TailnetNativeStartResult>? startGate;
  bool failStart = false;

  @override
  Future<bool> isAvailable() async => true;

  @override
  Future<TailnetNativeStartResult> start({
    required String stateDirectory,
    required String authKey,
    required TailnetConnectionSettings settings,
  }) {
    starts++;
    if (failStart) {
      return Future.error(const TailnetNativeException('registration_failed'));
    }
    final gate = startGate;
    if (gate != null) return gate.future;
    return Future.value(_startResult);
  }

  @override
  Future<TailnetNodeStatus> status() async =>
      const TailnetNodeStatus(state: 'running');
  @override
  Future<void> close() async => closes++;
  @override
  Future<void> logout() async {}
}

const _startResult = TailnetNativeStartResult(
  status: TailnetNodeStatus(
    state: 'running',
    tailscaleIps: <String>['100.64.0.2'],
  ),
  proxyHost: '127.0.0.1',
  proxyPort: 1080,
  proxyUsername: 'ares',
  proxyPassword: 'proxy-secret',
);

final class _SilentGateway extends NextGenGateway {
  _SilentGateway(super.connection);

  @override
  void start() {}
}

const _connectionId = 'conn-tailnet';
final _tailnetKey =
    'connection_tailnet_v1.${base64Url.encode(utf8.encode(_connectionId)).replaceAll('=', '')}';

String _savedConnection({bool enabled = true}) => jsonEncode(<String, Object>{
  'id': _connectionId,
  'label': 'Home',
  'host': '10.0.0.5',
  'port': 9119,
  'use_https': false,
  'single_login': true,
  'desktop_gateway_url': 'http://10.0.0.5:9119',
  'sign_in_method': 'none',
  'tailnet_enabled': enabled,
});

String _storedSettings({
  bool enabled = true,
  String hostname = 'ares-android',
}) => jsonEncode(<String, Object>{
  'settings': <String, Object>{
    'enabled': enabled,
    'control_url': '',
    'hostname': hostname,
    'ephemeral': true,
  },
  'auth_key': 'tskey-test-secret',
});

Future<void> _frames(WidgetTester tester, [int count = 12]) async {
  for (var i = 0; i < count; i++) {
    await tester.pump(const Duration(milliseconds: 50));
  }
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  late TailnetRuntime runtime;
  late _Backend backend;
  late _MemoryStore store;
  late ConnectionManager manager;
  late List<_SilentGateway> gateways;

  setUp(() async {
    runtime = TailnetRuntime.instance;
    runtime.resetForTesting();
    backend = _Backend();
    store = _MemoryStore();
    gateways = <_SilentGateway>[];
    store.values[_tailnetKey] = _storedSettings();
    SharedPreferences.setMockInitialValues(<String, Object>{
      'saved_connections': <String>[_savedConnection()],
      NextGenPreferences.currentConnectionKey: _connectionId,
    });
    final prefs = await SharedPreferences.getInstance();
    manager = ConnectionManager(
      prefs,
      credentialStore: store,
      nativePushSupported: false,
    );
    await manager.initialize();
    NextGenLook.instance.themeMode = ThemeMode.dark;
  });

  tearDown(() {
    runtime.resetForTesting();
  });

  Future<void> configureRuntime({bool available = true}) async {
    await runtime.configureForTesting(
      TailnetNodeService(
        backend: backend,
        settingsStore: TailnetSettingsStore(store),
        stateDirectory: '/no-backup/tailscale',
      ),
      available: available,
    );
  }

  Future<void> useDirectConnection() async {
    SharedPreferences.setMockInitialValues(<String, Object>{
      'saved_connections': <String>[_savedConnection(enabled: false)],
      NextGenPreferences.currentConnectionKey: _connectionId,
    });
    store.values[_tailnetKey] = _storedSettings(enabled: false);
    final prefs = await SharedPreferences.getInstance();
    manager = ConnectionManager(
      prefs,
      credentialStore: store,
      nativePushSupported: false,
    );
    await manager.initialize();
  }

  Future<void> openTailnetSettings(WidgetTester tester) async {
    await tester.tap(find.byTooltip('Chats'));
    await _frames(tester, 8);
    await tester.tap(find.text('Settings'));
    await _frames(tester, 12);
    final category = find.byKey(
      const ValueKey('settings-category-connections'),
    );
    await tester.ensureVisible(category);
    await _frames(tester, 8);
    await tester.tap(category);
    await _frames(tester, 16);
    final toggle = find.byKey(const Key('connection_tailnet_toggle'));
    await tester.ensureVisible(toggle);
    await _frames(tester, 8);
  }

  Future<void> tapTailnetToggle(WidgetTester tester) async {
    await tester.tap(find.byKey(const Key('connection_tailnet_toggle')));
    await _frames(tester, 32);
  }

  Future<List<String>> pumpHome(WidgetTester tester) async {
    final opened = <String>[];
    await tester.pumpWidget(
      MaterialApp(
        locale: const Locale('en'),
        localizationsDelegates: AppLocalizations.localizationsDelegates,
        supportedLocales: AppLocalizations.supportedLocales,
        theme: nextGenTheme(Brightness.dark, NextGenLook.instance),
        home: NextGenHome(
          connManager: manager,
          testGatewayFactory: (connection) {
            opened.add(connection.id);
            final gateway = _SilentGateway(connection);
            gateways.add(gateway);
            return gateway;
          },
        ),
      ),
    );
    await _frames(tester);
    return opened;
  }

  test('native probing never registers a node before the UI mounts', () async {
    FlutterSecureStorage.setMockInitialValues(<String, String>{
      _tailnetKey: _storedSettings(),
    });
    final connection = manager.getConnections().single;

    await runtime.initialize(
      <SavedConnection>[connection],
      selectedConnectionId: connection.id,
      backend: backend,
      stateDirectory: '/no-backup/tailscale',
      platformSupported: true,
    );

    expect(runtime.nativeSupportPresent, isTrue);
    expect(backend.starts, 0);
  });

  testWidgets('saved opt-in with unavailable native support can be disabled', (
    tester,
  ) async {
    await configureRuntime(available: false);
    final opened = await pumpHome(tester);

    expect(find.byKey(const ValueKey('ng-tailnet-recovery')), findsOneWidget);
    expect(opened, isEmpty);
    final toggle = find.byKey(const Key('connection_tailnet_toggle'));
    await tester.ensureVisible(toggle);
    await tester.tap(toggle);
    await _frames(tester, 24);

    expect(manager.getConnections().single.tailnetEnabled, isFalse);
    expect(opened, <String>[_connectionId]);
    expect(find.byType(NgConnectScreen), findsNothing);
    expect(find.byKey(const ValueKey('ng-tailnet-recovery')), findsNothing);
    expect(tester.takeException(), isNull);
  });

  testWidgets('disabling during registration fences the late native result', (
    tester,
  ) async {
    backend.startGate = Completer<TailnetNativeStartResult>();
    await configureRuntime();
    final opened = await pumpHome(tester);

    expect(backend.starts, 1);
    expect(find.byKey(const ValueKey('ng-tailnet-recovery')), findsOneWidget);
    final toggle = find.byKey(const Key('connection_tailnet_toggle'));
    await tester.ensureVisible(toggle);
    await tester.tap(toggle);
    await _frames(tester, 24);

    expect(manager.getConnections().single.tailnetEnabled, isFalse);
    expect(opened, <String>[_connectionId]);

    backend.startGate!.complete(_startResult);
    await _frames(tester, 24);

    expect(backend.closes, greaterThanOrEqualTo(1));
    expect(runtime.service!.activeConnectionId, isNull);
    expect(opened, <String>[_connectionId]);
    expect(find.byKey(const ValueKey('ng-tailnet-recovery')), findsNothing);
    expect(tester.takeException(), isNull);
  });

  testWidgets('Retry after a transient failure opens the recovered gateway', (
    tester,
  ) async {
    backend.failStart = true;
    await configureRuntime();
    final opened = await pumpHome(tester);

    expect(opened, isEmpty);
    expect(find.byKey(const ValueKey('ng-tailnet-recovery')), findsOneWidget);
    backend.failStart = false;
    final retry = find.byKey(const Key('tailnet_retry_button'));
    await tester.ensureVisible(retry);
    await tester.tap(retry);
    await _frames(tester, 32);

    expect(backend.starts, 2);
    expect(opened, <String>[_connectionId]);
    expect(find.byKey(const ValueKey('ng-tailnet-recovery')), findsNothing);
    expect(
      (await manager.readTailnetSettings(_connectionId)).hasAuthKey,
      isFalse,
    );
    expect(tester.takeException(), isNull);
  });

  testWidgets('successful Settings enable replaces the direct gateway', (
    tester,
  ) async {
    await useDirectConnection();
    await configureRuntime();
    final opened = await pumpHome(tester);
    final direct = gateways.single;
    expect(direct.connection.tailnetEnabled, isFalse);

    await openTailnetSettings(tester);
    await tapTailnetToggle(tester);

    expect(opened, <String>[_connectionId, _connectionId]);
    expect(direct.isDisposed, isTrue);
    expect(gateways.last.connection.tailnetEnabled, isTrue);
    expect(gateways.last.isDisposed, isFalse);
    expect(find.byKey(const ValueKey('ng-tailnet-recovery')), findsNothing);
    expect(
      (await manager.readTailnetSettings(_connectionId)).hasAuthKey,
      isFalse,
    );
    expect(tester.takeException(), isNull);
  });

  testWidgets('failed Settings enable disposes the old direct gateway', (
    tester,
  ) async {
    await useDirectConnection();
    await configureRuntime();
    final opened = await pumpHome(tester);
    final direct = gateways.single;

    await openTailnetSettings(tester);
    backend.failStart = true;
    await tapTailnetToggle(tester);

    expect(opened, <String>[_connectionId]);
    expect(direct.isDisposed, isTrue);
    expect(find.byKey(const ValueKey('ng-tailnet-recovery')), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  test(
    'disable and re-enable cannot publish or overwrite the stale start',
    () async {
      backend.startGate = Completer<TailnetNativeStartResult>();
      await configureRuntime();
      final connection = manager.getConnections().single;
      final first = runtime.start(connection);
      await Future<void>.delayed(Duration.zero);
      expect(backend.starts, 1);
      await runtime.stop(connection.id);
      await manager.updateTailnetConfiguration(
        connection.id,
        const TailnetConnectionSettings(enabled: false),
        clearAuthKey: true,
      );

      const replacement = TailnetConnectionSettings(
        enabled: true,
        hostname: 'ares-replacement',
        ephemeral: false,
      );
      final updated = await manager.updateTailnetConfiguration(
        connection.id,
        replacement,
        authKey: 'tskey-replacement-secret',
      );
      await expectLater(runtime.start(updated), throwsStateError);

      backend.startGate!.complete(_startResult);
      await first;
      final stored = await manager.readTailnetSettings(connection.id);
      expect(stored.settings.hostname, 'ares-replacement');
      expect(stored.settings.ephemeral, isFalse);
      expect(stored.hasAuthKey, isTrue);
      expect(
        await TailnetSettingsStore(store).authKeyForStart(connection.id),
        'tskey-replacement-secret',
      );
      expect(runtime.service!.activeConnectionId, isNull);

      await runtime.ensureStarted(updated);
      expect(backend.starts, 2);
      expect(runtime.service!.activeConnectionId, connection.id);
      await runtime.stop(connection.id);
    },
  );

  test(
    'concurrent starts are rejected before the first settings await',
    () async {
      backend.startGate = Completer<TailnetNativeStartResult>();
      await configureRuntime();
      final service = runtime.service!;
      final connection = manager.getConnections().single;

      final first = service.start(connection);
      await expectLater(service.start(connection), throwsStateError);
      await service.close();
      backend.startGate!.complete(_startResult);
      await first;
      expect(service.activeConnectionId, isNull);
    },
  );
}
