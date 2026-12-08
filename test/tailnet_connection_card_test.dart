import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:hermes_android/core/l10n/l10n.dart';
import 'package:hermes_android/core/services/connection_manager.dart';
import 'package:hermes_android/core/services/tailnet_native.dart';
import 'package:hermes_android/core/services/tailnet_node.dart';
import 'package:hermes_android/core/services/tailnet_runtime.dart';
import 'package:hermes_android/core/services/tailnet_settings.dart';
import 'package:hermes_android/core/widgets/tailnet_connection_card.dart';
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
  int logouts = 0;
  bool failStart = false;
  String? authKey;

  @override
  Future<bool> isAvailable() async => true;
  @override
  Future<TailnetNativeStartResult> start({
    required String stateDirectory,
    required String authKey,
    required TailnetConnectionSettings settings,
  }) async {
    starts++;
    this.authKey = authKey;
    if (failStart) {
      throw const TailnetNativeException('registration_failed');
    }
    return const TailnetNativeStartResult(
      status: TailnetNodeStatus(
        state: 'running',
        tailscaleIps: <String>['100.64.0.2'],
      ),
      proxyHost: '127.0.0.1',
      proxyPort: 1080,
      proxyUsername: 'ares',
      proxyPassword: 'proxy-secret',
    );
  }

  @override
  Future<TailnetNodeStatus> status() async => const TailnetNodeStatus(
    state: 'running',
    tailscaleIps: <String>['100.64.0.2'],
  );
  @override
  Future<void> close() async => closes++;
  @override
  Future<void> logout() async => logouts++;
}

Future<
  ({ConnectionManager manager, SavedConnection connection, _MemoryStore store})
>
_fixture() async {
  SharedPreferences.setMockInitialValues(<String, Object>{});
  final prefs = await SharedPreferences.getInstance();
  final store = _MemoryStore();
  final manager = ConnectionManager(
    prefs,
    credentialStore: store,
    nativePushSupported: false,
  );
  await manager.saveConnection('Tailnet', 'gateway.tailnet.example', 8642, '');
  final connection = manager.getConnections().single;
  return (manager: manager, connection: connection, store: store);
}

Future<void> _pump(
  WidgetTester tester, {
  required ConnectionManager manager,
  required SavedConnection connection,
  required TailnetRuntime runtime,
}) async {
  await tester.pumpWidget(
    MaterialApp(
      localizationsDelegates: AppLocalizations.localizationsDelegates,
      supportedLocales: AppLocalizations.supportedLocales,
      home: Scaffold(
        body: SingleChildScrollView(
          child: TailnetConnectionCard(
            connection: connection,
            connectionManager: manager,
            runtime: runtime,
          ),
        ),
      ),
    ),
  );
  await tester.pumpAndSettle();
}

void main() {
  late TailnetRuntime runtime;
  late _Backend backend;
  late _MemoryStore store;

  setUp(() {
    runtime = TailnetRuntime.instance;
    runtime.resetForTesting();
    backend = _Backend();
    store = _MemoryStore();
  });

  tearDown(() => runtime.resetForTesting());

  Future<void> configure(_MemoryStore store, {bool available = true}) async {
    final service = TailnetNodeService(
      backend: backend,
      settingsStore: TailnetSettingsStore(store),
      stateDirectory: '/no-backup/tailscale',
    );
    await runtime.configureForTesting(service, available: available);
  }

  testWidgets('native absence disables enable and reports honest status', (
    tester,
  ) async {
    final fixture = await _fixture();
    await configure(store, available: false);
    await _pump(
      tester,
      manager: fixture.manager,
      connection: fixture.connection,
      runtime: runtime,
    );
    final toggle = tester.widget<SwitchListTile>(
      find.byKey(const Key('connection_tailnet_toggle')),
    );
    expect(toggle.onChanged, isNull);
    expect(find.byKey(const Key('tailnet_unavailable')), findsOneWidget);
    expect(find.textContaining('unavailable'), findsWidgets);
    expect(backend.starts, 0);
  });

  testWidgets('enable starts the real node and clears the secure auth key', (
    tester,
  ) async {
    final fixture = await _fixture();
    await configure(store);
    // The manager and runtime intentionally share one physical secure store.
    runtime.resetForTesting();
    final service = TailnetNodeService(
      backend: backend,
      settingsStore: TailnetSettingsStore(fixture.store),
      stateDirectory: '/no-backup/tailscale',
    );
    await runtime.configureForTesting(service);
    await _pump(
      tester,
      manager: fixture.manager,
      connection: fixture.connection,
      runtime: runtime,
    );
    await tester.enterText(
      find.byKey(const Key('tailnet_auth_key_field')),
      'tskey-widget-test-secret',
    );
    await tester.tap(find.byKey(const Key('connection_tailnet_toggle')));
    await tester.pumpAndSettle();
    expect(backend.starts, 1);
    expect(backend.authKey, 'tskey-widget-test-secret');
    expect(find.textContaining('100.64.0.2'), findsOneWidget);
    expect(fixture.manager.getConnections().single.tailnetEnabled, isTrue);
    expect(
      (await fixture.manager.readTailnetSettings(
        fixture.connection.id,
      )).hasAuthKey,
      isFalse,
    );
    expect(
      tester
          .widget<TextField>(find.byKey(const Key('tailnet_auth_key_field')))
          .controller!
          .text,
      isEmpty,
    );
    expect(runtime.service!.status.isRunning, isTrue);
  });

  testWidgets(
    'registration failure stays enabled but exposes retry and error',
    (tester) async {
      final fixture = await _fixture();
      runtime.resetForTesting();
      await runtime.configureForTesting(
        TailnetNodeService(
          backend: backend,
          settingsStore: TailnetSettingsStore(fixture.store),
          stateDirectory: '/no-backup/tailscale',
        ),
      );
      backend.failStart = true;
      await _pump(
        tester,
        manager: fixture.manager,
        connection: fixture.connection,
        runtime: runtime,
      );
      await tester.enterText(
        find.byKey(const Key('tailnet_auth_key_field')),
        'tskey-widget-test-secret',
      );
      await tester.tap(find.byKey(const Key('connection_tailnet_toggle')));
      await tester.pumpAndSettle();
      expect(find.textContaining('registration_failed'), findsOneWidget);
      expect(find.byKey(const Key('tailnet_retry_button')), findsOneWidget);
      expect(runtime.service!.status.isRunning, isFalse);
      expect(
        (await fixture.manager.readTailnetSettings(
          fixture.connection.id,
        )).hasAuthKey,
        isTrue,
      );
    },
  );

  testWidgets('invalid input never starts native registration', (tester) async {
    final fixture = await _fixture();
    runtime.resetForTesting();
    await runtime.configureForTesting(
      TailnetNodeService(
        backend: backend,
        settingsStore: TailnetSettingsStore(fixture.store),
        stateDirectory: '/no-backup/tailscale',
      ),
    );
    await _pump(
      tester,
      manager: fixture.manager,
      connection: fixture.connection,
      runtime: runtime,
    );
    await tester.enterText(
      find.byKey(const Key('tailnet_hostname_field')),
      'not valid',
    );
    await tester.tap(find.byKey(const Key('connection_tailnet_toggle')));
    await tester.pumpAndSettle();
    expect(backend.starts, 0);
    expect(find.byKey(const Key('tailnet_error_text')), findsOneWidget);
    expect(fixture.manager.getConnections().single.tailnetEnabled, isFalse);
  });

  testWidgets('Forget requires confirmation and erases opt-in', (tester) async {
    final fixture = await _fixture();
    runtime.resetForTesting();
    await runtime.configureForTesting(
      TailnetNodeService(
        backend: backend,
        settingsStore: TailnetSettingsStore(fixture.store),
        stateDirectory: '/no-backup/tailscale',
      ),
    );
    await fixture.manager.updateTailnetConfiguration(
      fixture.connection.id,
      const TailnetConnectionSettings(enabled: true),
      authKey: 'tskey-widget-test-secret',
    );
    final enabled = fixture.manager.getConnections().single;
    await _pump(
      tester,
      manager: fixture.manager,
      connection: enabled,
      runtime: runtime,
    );
    await tester.ensureVisible(find.byKey(const Key('tailnet_forget_button')));
    await tester.tap(find.byKey(const Key('tailnet_forget_button')));
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const Key('tailnet_forget_cancel')));
    await tester.pumpAndSettle();
    expect(backend.logouts, 0);
    await tester.tap(find.byKey(const Key('tailnet_forget_button')));
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const Key('tailnet_forget_confirm')));
    await tester.pumpAndSettle();
    expect(backend.logouts, 1);
    expect(fixture.manager.getConnections().single.tailnetEnabled, isFalse);
    expect(
      (await fixture.manager.readTailnetSettings(
        fixture.connection.id,
      )).hasAuthKey,
      isFalse,
    );
  });
}
