import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:hermes_android/core/l10n/l10n.dart';
import 'package:hermes_android/core/settings/settings_browser.dart';
import 'package:hermes_android/core/services/config_backup_service.dart';
import 'package:hermes_android/core/services/connection_manager.dart';
import 'package:hermes_android/core/services/hermes_sign_in.dart';
import 'package:hermes_android/core/services/local_runtime_platform.dart';
import 'package:hermes_android/core/services/server_profile_switcher.dart';
import 'package:hermes_android/nextgen/data/chat_controller.dart';
import 'package:hermes_android/nextgen/ui/chat_view.dart';
import 'package:hermes_android/nextgen/data/nextgen_gateway.dart';
import 'package:hermes_android/nextgen/nextgen_home.dart';
import 'package:hermes_android/nextgen/nextgen_preferences.dart';
import 'package:hermes_android/nextgen/theme/nextgen_theme.dart';
import 'package:hermes_android/nextgen/ui/connect_screen.dart';
import 'package:hermes_android/nextgen/ui/nextgen_scope.dart';
import 'package:hermes_android/nextgen/ui/settings_page.dart';
import 'package:shared_preferences/shared_preferences.dart';

class _NoopStartGateway extends NextGenGateway {
  _NoopStartGateway(super.connection);
  @override
  void start() {}
}

class _InMemoryCredentialStore implements CredentialStore {
  final Map<String, String> values = <String, String>{};

  @override
  String? readCached(String key) => values[key];

  @override
  Future<String?> read(String key) async => values[key];

  @override
  Future<void> write(String key, String value) async {
    values[key] = value;
  }

  @override
  Future<void> delete(String key) async {
    values.remove(key);
  }
}

class _HeldCredentialStore extends _InMemoryCredentialStore {
  final entered = Completer<void>();
  final release = Completer<void>();
  bool held = false;
  @override
  Future<void> write(String key, String value) async {
    if (!held) {
      held = true;
      entered.complete();
      await release.future;
    }
    await super.write(key, value);
  }
}

class _FakeLocalRuntimePlatform implements LocalRuntimePlatform {
  _FakeLocalRuntimePlatform({
    required this.capabilities,
    LocalRuntimeStatus? initialStatus,
  }) : status =
           initialStatus ??
           LocalRuntimeStatus(
             supported: capabilities.supported,
             runtimeState: capabilities.supported ? 'stopped' : 'unsupported',
             totalBytes: capabilities.model?.expectedBytes ?? 639446688,
           );

  LocalRuntimeCapabilities capabilities;
  LocalRuntimeStatus status;
  final StreamController<LocalRuntimeStatus> statusEvents =
      StreamController<LocalRuntimeStatus>.broadcast();

  int startDownloadCalls = 0;
  int pauseDownloadCalls = 0;
  int cancelDownloadCalls = 0;
  int startRuntimeCalls = 0;
  int stopRuntimeCalls = 0;

  Completer<LocalRuntimeStartResult>? pendingStart;
  LocalRuntimeStartResult Function()? onStartRuntime;

  void emitStatus(LocalRuntimeStatus next) {
    status = next;
    statusEvents.add(next);
  }

  @override
  Future<LocalRuntimeCapabilities> getCapabilities() async => capabilities;

  @override
  Future<LocalRuntimeStatus> getStatus() async => status;

  @override
  Stream<LocalRuntimeStatus> statusStream() => statusEvents.stream;

  @override
  Future<Map<String, Object?>> selectModel({String? modelId}) async => const {
    'ok': false,
    'errorCode': 'not_implemented',
  };

  @override
  Future<Map<String, Object?>> startDownload({String? modelId}) async {
    startDownloadCalls++;
    emitStatus(
      LocalRuntimeStatus(
        supported: true,
        runtimeState: status.runtimeState,
        modelId: modelId ?? 'qwen3-0.6b-q8_0',
        modelInstalled: false,
        downloadState: 'downloading',
        downloadedBytes: 100 * 1024 * 1024,
        totalBytes: 639446688,
      ),
    );
    return {'ok': true, 'downloadState': 'downloading'};
  }

  @override
  Future<LocalRuntimeStatus> pauseDownload() async {
    pauseDownloadCalls++;
    emitStatus(
      LocalRuntimeStatus(
        supported: true,
        runtimeState: status.runtimeState,
        modelId: status.modelId,
        modelInstalled: false,
        downloadState: 'paused',
        downloadedBytes: status.downloadedBytes,
        totalBytes: status.totalBytes,
      ),
    );
    return status;
  }

  @override
  Future<LocalRuntimeStatus> cancelDownload() async {
    cancelDownloadCalls++;
    emitStatus(
      LocalRuntimeStatus(
        supported: true,
        runtimeState: status.runtimeState,
        modelId: status.modelId,
        modelInstalled: false,
        downloadState: 'idle',
        downloadedBytes: 0,
        totalBytes: status.totalBytes,
      ),
    );
    return status;
  }

  @override
  Future<bool> deleteModel({String? modelId}) async {
    emitStatus(
      LocalRuntimeStatus(
        supported: true,
        runtimeState: 'stopped',
        running: false,
        port: 0,
        modelId: status.modelId,
        modelInstalled: false,
        downloadState: 'idle',
        downloadedBytes: 0,
        totalBytes: status.totalBytes,
      ),
    );
    return true;
  }

  @override
  Future<LocalRuntimeStartResult> startRuntime({String? modelId}) async {
    startRuntimeCalls++;
    if (pendingStart != null) {
      return pendingStart!.future;
    }
    final res =
        onStartRuntime?.call() ??
        const LocalRuntimeStartResult(
          ok: true,
          port: 41234,
          token: 'secret-local-token-1',
          modelId: 'qwen3-0.6b-q8_0',
          nCtx: 2048,
          generation: 1,
        );
    if (res.ok) {
      emitStatus(
        LocalRuntimeStatus(
          supported: true,
          runtimeState: 'running',
          running: true,
          port: res.port,
          generation: res.generation,
          nCtx: res.nCtx,
          modelId: res.modelId ?? 'qwen3-0.6b-q8_0',
          modelInstalled: true,
          downloadState: 'ready',
          downloadedBytes: 639446688,
          totalBytes: 639446688,
        ),
      );
    }
    return res;
  }

  Completer<void>? pendingStop;

  @override
  Future<void> stopRuntime() async {
    stopRuntimeCalls++;
    await pendingStop?.future;
    emitStatus(
      LocalRuntimeStatus(
        supported: true,
        runtimeState: 'stopped',
        running: false,
        port: 0,
        modelId: status.modelId,
        modelInstalled: status.modelInstalled,
        downloadState: status.downloadState,
        downloadedBytes: status.downloadedBytes,
        totalBytes: status.totalBytes,
      ),
    );
  }
}

LocalRuntimeCapabilities _supportedCaps({
  bool storageOk = true,
  bool memOk = true,
}) {
  return LocalRuntimeCapabilities(
    supported: true,
    buildEnabled: true,
    abi: 'arm64-v8a',
    apiLevel: 35,
    totalRamBytes: 4 * 1024 * 1024 * 1024,
    availableRamBytes: 2 * 1024 * 1024 * 1024,
    freeStorageBytes: storageOk ? 4 * 1024 * 1024 * 1024 : 100 * 1024 * 1024,
    requiredFreeStorageBytes: 950 * 1024 * 1024,
    estimatedMinRuntimeRamBytes: 1600000000,
    recommendedContextLength: 2048,
    recommendedThreads: 2,
    storageSufficient: storageOk,
    memorySufficient: memOk,
    runtimeForkCommit: 'ac696a8de263828fa40047385c11de8338bd24db',
    runtimeForkShort: 'ac696a8d',
    runtimeUpstreamBaseCommit: '13bed071c448c7b2d63a89cc1db1eae2005aaf35',
    runtimeUpstreamBaseShort: '13bed071',
    runtimeForkBranch: 'feat/ares-generation-speed',
    runtimePublishedUpstream: false,
    llamaCppCommit: '1579b02545274244eb159d204218d8dfab37baf0',
    model: const LocalRuntimeModelSpec(
      id: 'qwen3-0.6b-q8_0',
      displayName: 'Qwen3 0.6B (Q8_0)',
      filename: 'Qwen3-0.6B-Q8_0.gguf',
      repository: 'https://huggingface.co/Qwen/Qwen3-0.6B-GGUF',
      revision: '23749fefcc72300e3a2ad315e1317431b06b590a',
      expectedBytes: 639446688,
      expectedSha256:
          '9465e63a22add5354d9bb4b99e90117043c7124007664907259bd16d043bb031',
      license: 'Apache-2.0',
      fp16KvBytesAt4096: 469762048,
    ),
  );
}

Widget _wrapApp(Widget child) {
  return MaterialApp(
    localizationsDelegates: AppLocalizations.localizationsDelegates,
    supportedLocales: AppLocalizations.supportedLocales,
    theme: nextGenTheme(Brightness.dark, NextGenLook.instance),
    home: child,
  );
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  testWidgets(
    'local empty chat never advertises tools before the server confirms them',
    (tester) async {
      SharedPreferences.setMockInitialValues({});
      final prefs = await SharedPreferences.getInstance();
      final manager = ConnectionManager(
        prefs,
        credentialStore: _InMemoryCredentialStore(),
        nativePushSupported: false,
      );
      final connection = await manager.saveLocalDeviceConnection(
        port: 41234,
        sessionToken: 'local-test-secret',
      );
      final gateway = _NoopStartGateway(connection);
      final chat = NgChatController(gateway);
      await tester.pumpWidget(
        _wrapApp(
          NgScope(
            connManager: manager,
            gateway: gateway,
            connections: [connection],
            switchTo: (_) async {},
            addGateway: () async {},
            signOut: (_) async {},
            reload: () async {},
            signInAgain: () async {},
            child: Scaffold(body: NgChatView(chat: chat)),
          ),
        ),
      );
      await tester.pump(const Duration(milliseconds: 300));
      expect(find.textContaining('It can run tools'), findsNothing);
      expect(find.textContaining('can use tools here'), findsNothing);
      // No zero-tool claim either: capabilities come from the server.
      expect(find.textContaining('without agent tools'), findsNothing);
      expect(find.text('Hermes is running on this device.'), findsOneWidget);
      await tester.pumpWidget(const SizedBox.shrink());
      chat.dispose();
      gateway.dispose();
      await tester.pump(const Duration(seconds: 31));
    },
  );

  group('ConnectionManager stable local account & provenance', () {
    test(
      'preserves stable id across port/token restarts, keeps secret in secure store only, and isolates remote accounts/backups',
      () async {
        SharedPreferences.setMockInitialValues({});
        final prefs = await SharedPreferences.getInstance();
        final credStore = _InMemoryCredentialStore();
        final manager = ConnectionManager(
          prefs,
          credentialStore: credStore,
          nativePushSupported: false,
        );
        await manager.initialize();

        // Save an existing remote single-login account first.
        final remote = await manager.saveSingleLoginConnection(
          url: GatewayUrl.parse('https://hermes.example.com'),
          signInMethod: 'token',
          label: 'Remote Box',
          deploymentToken: 'remote-secret-token',
        );

        // Save local device account #1 on ephemeral port 41001.
        final local1 = await manager.saveLocalDeviceConnection(
          port: 41001,
          sessionToken: 'local-secret-1',
        );
        expect(local1.id, ConnectionManager.localDeviceConnectionId);
        expect(local1.isLocalDevice, isTrue);
        expect(local1.port, 41001);
        expect(local1.deploymentToken, 'local-secret-1');

        // Restart local worker on ephemeral port 45002 with rotated secret.
        final local2 = await manager.saveLocalDeviceConnection(
          port: 45002,
          sessionToken: 'local-secret-2',
        );
        expect(local2.id, local1.id);
        expect(local2.port, 45002);
        expect(local2.deploymentToken, 'local-secret-2');

        // Exactly 2 accounts exist (1 local + 1 remote), never duplicated on port change.
        final all = await manager.loadConnectionsWithSecrets();
        expect(all.length, 2);
        expect(all.where((c) => c.isLocalDevice).length, 1);
        expect(all.any((c) => c.id == remote.id), isTrue);

        // Secrets must NEVER appear in plaintext SharedPreferences!
        final rawPrefs = prefs.getStringList('saved_connections')!.join('\n');
        expect(rawPrefs, isNot(contains('local-secret-1')));
        expect(rawPrefs, isNot(contains('local-secret-2')));
        expect(rawPrefs, isNot(contains('remote-secret-token')));
        expect(credStore.values.values.join('\n'), contains('local-secret-2'));
        expect(
          credStore.values.values.join('\n'),
          isNot(contains('local-secret-1')),
        );

        // Remote saveSingleLoginConnection cannot forge local_device.
        await expectLater(
          () => manager.saveSingleLoginConnection(
            url: GatewayUrl.parse('http://127.0.0.1:45002'),
            signInMethod: SavedConnection.localDeviceSignInMethod,
          ),
          throwsArgumentError,
        );

        // ConfigBackupService.export excludes native local device account.
        final backupService = ConfigBackupService(
          connectionManager: manager,
          preferences: prefs,
        );
        final exported = await backupService.export(appVersion: '5.0.5');
        expect(exported.connections.length, 1);
        expect(exported.connections.single.id, remote.id);
        expect(exported.connections.any((c) => c.isLocalDevice), isFalse);

        // Importing a crafted backup claiming local_device cannot impersonate or overwrite native local identity!
        final forged = SavedConnection(
          id: ConnectionManager.localDeviceConnectionId,
          label: 'Forged Local',
          host: '127.0.0.1',
          port: 9999,
          apiKey: '',
          desktopGatewayUrl: 'http://127.0.0.1:9999',
          dashboardPortOverride: 9999,
          singleLogin: true,
          signInMethod: SavedConnection.localDeviceSignInMethod,
          deploymentToken: 'attacker-token',
        );
        await manager.importConnections([
          forged,
          remote,
        ], replaceExisting: true);

        final afterImport = await manager.loadConnectionsWithSecrets();
        final localAfter = afterImport.singleWhere((c) => c.isLocalDevice);
        expect(localAfter.port, 45002);
        expect(localAfter.deploymentToken, 'local-secret-2');
      },
    );
  });

  group('LocalRuntimeController lifecycle & generation races', () {
    test(
      'owner switch during held secure write rolls back local binding',
      () async {
        SharedPreferences.setMockInitialValues({});
        final prefs = await SharedPreferences.getInstance();
        final store = _HeldCredentialStore();
        final manager = ConnectionManager(
          prefs,
          credentialStore: store,
          nativePushSupported: false,
        );
        await manager.initialize();
        final fake = _FakeLocalRuntimePlatform(capabilities: _supportedCaps());
        final ctrl = LocalRuntimeController(
          platform: fake,
          healthProbe: (_, _) async => true,
        );
        var ownerCurrent = true;
        final binding = ctrl.ensureRunningAndBind(
          manager,
          isCurrent: () => ownerCurrent,
        );
        await store.entered.future;
        ownerCurrent = false;
        store.release.complete();
        expect(await binding, isNull);
        expect(
          (await manager.loadConnectionsWithSecrets()).where(
            (c) => c.isLocalDevice,
          ),
          isEmpty,
        );
        expect(store.values, isEmpty);
        ctrl.dispose();
      },
    );

    test(
      'stale native status cannot clear or resurrect a newer runtime',
      () async {
        final fake = _FakeLocalRuntimePlatform(capabilities: _supportedCaps());
        final ctrl = LocalRuntimeController(
          platform: fake,
          healthProbe: (_, _) async => true,
        );
        await ctrl.refresh();
        await ctrl.startRuntime();
        fake.emitStatus(
          const LocalRuntimeStatus(
            supported: true,
            runtimeState: 'running',
            running: true,
            generation: 4,
            port: 41234,
          ),
        );
        await Future<void>.delayed(Duration.zero);
        fake.emitStatus(
          const LocalRuntimeStatus(
            supported: true,
            runtimeState: 'stopped',
            generation: 2,
          ),
        );
        await Future<void>.delayed(Duration.zero);
        expect(ctrl.isRunning, isTrue);
        fake.emitStatus(
          const LocalRuntimeStatus(
            supported: true,
            runtimeState: 'stopped',
            generation: 5,
          ),
        );
        await Future<void>.delayed(Duration.zero);
        fake.emitStatus(
          const LocalRuntimeStatus(
            supported: true,
            runtimeState: 'running',
            running: true,
            generation: 4,
            port: 41234,
          ),
        );
        await Future<void>.delayed(Duration.zero);
        expect(ctrl.status.running, isFalse);
        expect(ctrl.livePort, 0);
        ctrl.dispose();
      },
    );

    test(
      'held compensating stop blocks start2 and stale native status is rejected',
      () async {
        final fake = _FakeLocalRuntimePlatform(capabilities: _supportedCaps());
        final first = Completer<LocalRuntimeStartResult>();
        fake.pendingStart = first;
        final ctrl = LocalRuntimeController(
          platform: fake,
          healthProbe: (_, _) async => true,
        );
        await ctrl.refresh();
        final start1 = ctrl.startRuntime();
        await Future<void>.delayed(Duration.zero);
        await ctrl.stopRuntime();
        fake.pendingStop = Completer<void>();
        first.complete(
          const LocalRuntimeStartResult(
            ok: true,
            port: 41001,
            token: 'old',
            generation: 1,
          ),
        );
        await Future<void>.delayed(Duration.zero);
        expect(fake.stopRuntimeCalls, 2);
        fake.pendingStart = null;
        fake.onStartRuntime = () => const LocalRuntimeStartResult(
          ok: true,
          port: 41002,
          token: 'new',
          generation: 4,
        );
        final start2 = ctrl.startRuntime();
        await Future<void>.delayed(Duration.zero);
        expect(
          fake.startRuntimeCalls,
          1,
          reason: 'start2 must wait for compensating stop',
        );
        fake.pendingStop!.complete();
        expect((await start1).cancelled, isTrue);
        expect((await start2).ok, isTrue);
        expect(ctrl.livePort, 41002);
        fake.emitStatus(
          const LocalRuntimeStatus(
            supported: true,
            runtimeState: 'running',
            running: true,
            port: 41002,
            generation: 4,
          ),
        );
        await Future<void>.delayed(Duration.zero);
        fake.emitStatus(
          const LocalRuntimeStatus(
            supported: true,
            runtimeState: 'stopped',
            generation: 2,
          ),
        );
        await Future<void>.delayed(Duration.zero);
        expect(ctrl.isRunning, isTrue);
        expect(ctrl.livePort, 41002);
        ctrl.dispose();
      },
    );

    test(
      'Stop during held secure credential write never saves or selects stale endpoint',
      () async {
        SharedPreferences.setMockInitialValues({});
        final prefs = await SharedPreferences.getInstance();
        final store = _HeldCredentialStore();
        final manager = ConnectionManager(
          prefs,
          credentialStore: store,
          nativePushSupported: false,
        );
        await manager.initialize();
        final fake = _FakeLocalRuntimePlatform(capabilities: _supportedCaps());
        final ctrl = LocalRuntimeController(
          platform: fake,
          healthProbe: (_, _) async => true,
        );
        final binding = ctrl.ensureRunningAndBind(manager);
        await store.entered.future;
        await ctrl.stopRuntime();
        store.release.complete();
        expect(await binding, isNull);
        expect(
          (await manager.loadConnectionsWithSecrets()).where(
            (c) => c.isLocalDevice,
          ),
          isEmpty,
        );
        expect(
          store.values.values.join(),
          isNot(contains('secret-local-token-1')),
        );
        ctrl.dispose();
      },
    );

    test(
      'single-flight start and stop during in-flight start compensates without leaking stale endpoint',
      () async {
        final fake = _FakeLocalRuntimePlatform(
          capabilities: _supportedCaps(),
          initialStatus: const LocalRuntimeStatus(
            supported: true,
            runtimeState: 'stopped',
            modelInstalled: true,
            downloadState: 'ready',
            downloadedBytes: 639446688,
            totalBytes: 639446688,
          ),
        );
        final completer = Completer<LocalRuntimeStartResult>();
        fake.pendingStart = completer;

        final ctrl = LocalRuntimeController(
          platform: fake,
          healthProbe: (_, _) async => true,
        );
        await ctrl.refresh();

        // Two concurrent start calls must share a single native invocation.
        final f1 = ctrl.startRuntime();
        final f2 = ctrl.startRuntime();
        await Future<void>.delayed(Duration.zero);
        expect(fake.startRuntimeCalls, 1);

        // User taps Stop while start is still in flight!
        await ctrl.stopRuntime();
        expect(fake.stopRuntimeCalls, 1);

        // Late start finishes afterwards -> must be discarded & compensated!
        completer.complete(
          const LocalRuntimeStartResult(
            ok: true,
            port: 49999,
            token: 'late-stale-token',
            modelId: 'qwen3-0.6b-q8_0',
            nCtx: 2048,
          ),
        );
        final r1 = await f1;
        final r2 = await f2;
        expect(r1.cancelled, isTrue);
        expect(r2.cancelled, isTrue);
        expect(ctrl.isRunning, isFalse);
        expect(ctrl.livePort, 0);
        // Compensating stop was invoked for the late worker start.
        expect(fake.stopRuntimeCalls, greaterThanOrEqualTo(2));
      },
    );

    test(
      'health probe failure aborts readiness and compensates with stopRuntime',
      () async {
        final fake = _FakeLocalRuntimePlatform(
          capabilities: _supportedCaps(),
          initialStatus: const LocalRuntimeStatus(
            supported: true,
            runtimeState: 'stopped',
            modelInstalled: true,
            downloadState: 'ready',
          ),
        );
        final ctrl = LocalRuntimeController(
          platform: fake,
          healthProbe: (_, _) async => false,
        );
        await ctrl.refresh();

        final res = await ctrl.startRuntime();
        expect(res.ok, isFalse);
        expect(res.errorCode, 'health_check_failed');
        expect(ctrl.isRunning, isFalse);
        expect(fake.stopRuntimeCalls, 1);
      },
    );
  });

  group('UI capability gating, explicit consent, and settings', () {
    testWidgets(
      'unsupported build/device hides Run Hermes on this device in NgConnectScreen',
      (tester) async {
        SharedPreferences.setMockInitialValues({});
        final prefs = await SharedPreferences.getInstance();
        final manager = ConnectionManager(
          prefs,
          credentialStore: _InMemoryCredentialStore(),
          nativePushSupported: false,
        );
        final fake = _FakeLocalRuntimePlatform(
          capabilities: LocalRuntimeCapabilities.unsupported,
        );
        final ctrl = LocalRuntimeController(platform: fake);

        await tester.pumpWidget(
          _wrapApp(
            NgConnectScreen(
              connManager: manager,
              onConnected: (_) {},
              localRuntime: ctrl,
            ),
          ),
        );
        await tester.pumpAndSettle();

        expect(
          find.byKey(const ValueKey('ng-connect-run-local')),
          findsNothing,
        );
      },
    );

    testWidgets(
      'supported device shows Run Hermes on this device, opening setup NEVER downloads until user taps Download',
      (tester) async {
        SharedPreferences.setMockInitialValues({});
        final prefs = await SharedPreferences.getInstance();
        final manager = ConnectionManager(
          prefs,
          credentialStore: _InMemoryCredentialStore(),
          nativePushSupported: false,
        );
        final fake = _FakeLocalRuntimePlatform(capabilities: _supportedCaps());
        final ctrl = LocalRuntimeController(platform: fake);

        await tester.pumpWidget(
          _wrapApp(
            NgConnectScreen(
              connManager: manager,
              onConnected: (_) {},
              localRuntime: ctrl,
            ),
          ),
        );
        await tester.pumpAndSettle();

        final localBtn = find.byKey(const ValueKey('ng-connect-run-local'));
        await tester.scrollUntilVisible(
          localBtn,
          200,
          scrollable: find.byType(Scrollable).first,
        );
        expect(localBtn, findsOneWidget);
        expect(fake.startDownloadCalls, 0);

        // Navigate into shared Local Hermes setup screen (no remote probe!).
        await tester.ensureVisible(localBtn);
        await tester.tap(localBtn);
        await tester.pumpAndSettle();

        expect(
          find.byKey(const ValueKey('ng-local-runtime-list')),
          findsOneWidget,
        );
        // Opening page MUST NOT start any download!
        expect(fake.startDownloadCalls, 0);
        // Shows accurate fork commit & upstream base & RAM warning.
        expect(find.textContaining('ac696a8d'), findsOneWidget);
        expect(find.textContaining('13bed071'), findsOneWidget);

        // Explicit user tap starts download.
        final dlBtn = find.byKey(const ValueKey('ng-local-download-btn'));
        await tester.scrollUntilVisible(
          dlBtn,
          200,
          scrollable: find.byType(Scrollable).last,
        );
        await tester.ensureVisible(dlBtn);
        await tester.pumpAndSettle();
        await tester.tap(dlBtn);
        // A second, accidental tap before it shows starts nothing more.
        await tester.tap(dlBtn, warnIfMissed: false);
        // A running download's bar keeps moving, so nothing "settles" from
        // here on: pump fixed steps instead.
        Future<void> step() async {
          await tester.pump();
          await tester.pump(const Duration(milliseconds: 400));
        }

        await step();
        expect(fake.startDownloadCalls, 1);
        expect(find.text('This model is already downloading'), findsOneWidget);
        expect(
          find.byKey(const ValueKey('ng-local-download-bar')),
          findsOneWidget,
        );
        expect(find.byKey(const ValueKey('ng-local-game')), findsOneWidget);

        // Pause & cancel controls work.
        final pauseBtn = find.byKey(const ValueKey('ng-local-pause-btn'));
        await tester.ensureVisible(pauseBtn);
        await step();
        await tester.tap(pauseBtn);
        await step();
        expect(fake.pauseDownloadCalls, 1);

        final cancelBtn = find.byKey(const ValueKey('ng-local-cancel-dl-btn'));
        await tester.ensureVisible(cancelBtn);
        await step();
        await tester.tap(cancelBtn);
        await step();
        expect(fake.cancelDownloadCalls, 1);
      },
    );

    testWidgets(
      'NgSettingsPage exposes Local Hermes even when a remote account is active, and hides remote Sign in again when local is active',
      (tester) async {
        SharedPreferences.setMockInitialValues({});
        final prefs = await SharedPreferences.getInstance();
        final manager = ConnectionManager(
          prefs,
          credentialStore: _InMemoryCredentialStore(),
          nativePushSupported: false,
        );
        final remoteConn = await manager.saveSingleLoginConnection(
          url: GatewayUrl.parse('https://remote.example.com'),
          signInMethod: 'password',
          label: 'Remote Server',
          username: 'alice',
          password: 'pw',
        );
        final localConn = await manager.saveLocalDeviceConnection(
          port: 41234,
          sessionToken: 'local-tok',
        );
        final fake = _FakeLocalRuntimePlatform(capabilities: _supportedCaps());
        final ctrl = LocalRuntimeController(platform: fake);
        await ctrl.refresh();

        final remoteGw = NextGenGateway(remoteConn);
        addTearDown(remoteGw.dispose);

        await tester.pumpWidget(
          _wrapApp(
            NgScope(
              connManager: manager,
              gateway: remoteGw,
              connections: [remoteConn, localConn],
              switchTo: (_) async {},
              addGateway: () async {},
              signOut: (_) async {},
              reload: () async {},
              signInAgain: () async {},
              localRuntime: ctrl,
              useLocalConnection: (_) async {},
              child: const NgSettingsPage(
                initialCategory: SettingsCategory.connections,
              ),
            ),
          ),
        );
        await tester.pumpAndSettle();

        // Connections category shows Local Hermes even when Remote Server is active!
        final remoteSettingIds = tester
            .widget<SettingsBrowser>(find.byType(SettingsBrowser))
            .items
            .map((item) => item.id)
            .toSet();
        expect(
          remoteSettingIds,
          containsAll(['models', 'ng.models.picker', 'provider.oauth']),
        );
        expect(supportsServerProfileSwitching(remoteConn), isTrue);
        final localRow = find.byKey(const ValueKey('ng-settings-local-hermes'));
        await tester.scrollUntilVisible(
          localRow,
          200,
          scrollable: find.byType(Scrollable).last,
        );
        expect(localRow, findsOneWidget);

        // Now verify local connection hides remote Sign in again and shows on-device status.
        final localGw = NextGenGateway(localConn);
        addTearDown(localGw.dispose);
        await tester.pumpWidget(
          _wrapApp(
            NgScope(
              connManager: manager,
              gateway: localGw,
              connections: [remoteConn, localConn],
              switchTo: (_) async {},
              addGateway: () async {},
              signOut: (_) async {},
              reload: () async {},
              signInAgain: () async {},
              localRuntime: ctrl,
              useLocalConnection: (_) async {},
              child: const NgSettingsPage(
                initialCategory: SettingsCategory.connections,
              ),
            ),
          ),
        );
        await tester.pumpAndSettle();
        expect(find.text('On-device (private loopback)'), findsOneWidget);
        expect(find.text('Sign in again'), findsNothing);
        final localSettingIds = tester
            .widget<SettingsBrowser>(find.byType(SettingsBrowser))
            .items
            .map((item) => item.id)
            .toSet();
        // The full on-device profile is a normal Hermes dashboard on
        // loopback: cloud provider setup and model choice are available.
        expect(
          localSettingIds,
          containsAll(['models', 'ng.models.picker', 'provider.oauth']),
        );
        expect(supportsServerProfileSwitching(localConn), isFalse);
        expect(
          find.byKey(const ValueKey('ng-settings-server-profile')),
          findsNothing,
        );
      },
    );

    testWidgets(
      'NextGenHome startup resuming saved local account waits for real backend readiness instead of blindly dialing stale port, and never falls back to cloud on error',
      (tester) async {
        SharedPreferences.setMockInitialValues({});
        final prefs = await SharedPreferences.getInstance();
        final manager = ConnectionManager(
          prefs,
          credentialStore: _InMemoryCredentialStore(),
          nativePushSupported: false,
        );
        // Persisted stale port from prior app run.
        await manager.saveLocalDeviceConnection(
          port: 39999,
          sessionToken: 'stale-old-token',
        );

        final fake = _FakeLocalRuntimePlatform(
          capabilities: _supportedCaps(),
          initialStatus: const LocalRuntimeStatus(
            supported: true,
            runtimeState: 'stopped',
            modelInstalled: true,
            downloadState: 'ready',
          ),
        );
        final startCompleter = Completer<LocalRuntimeStartResult>();
        fake.pendingStart = startCompleter;

        final createdGateways = <SavedConnection>[];
        final ctrl = LocalRuntimeController(
          platform: fake,
          healthProbe: (port, _) async => port == 44444,
        );

        await tester.pumpWidget(
          _wrapApp(
            NextGenHome(
              connManager: manager,
              localRuntime: ctrl,
              testGatewayFactory: (conn) {
                createdGateways.add(conn);
                return _NoopStartGateway(conn);
              },
            ),
          ),
        );
        await tester.pump();
        await tester.pump();

        // Must NOT have dialed stale port 39999!
        expect(createdGateways, isEmpty);
        expect(
          find.text('Starting Local Hermes on this device'),
          findsOneWidget,
        );

        // Complete startup on new ephemeral port 44444 with rotated token.
        fake.emitStatus(
          const LocalRuntimeStatus(
            supported: true,
            runtimeState: 'running',
            running: true,
            port: 44444,
            nCtx: 2048,
            modelInstalled: true,
            downloadState: 'ready',
          ),
        );
        startCompleter.complete(
          const LocalRuntimeStartResult(
            ok: true,
            port: 44444,
            token: 'fresh-rotated-token',
            modelId: 'qwen3-0.6b-q8_0',
            nCtx: 2048,
            generation: 1,
          ),
        );
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 50));

        // Now gateway is created ONLY for the new verified live port 44444!
        expect(createdGateways.length, 1);
        expect(createdGateways.single.port, 44444);
        expect(createdGateways.single.deploymentToken, 'fresh-rotated-token');
        expect(
          createdGateways.single.id,
          ConnectionManager.localDeviceConnectionId,
        );
      },
    );

    testWidgets(
      'local startup failure shows error and never falls back to remote/cloud account, and switching cancels late local completion',
      (tester) async {
        SharedPreferences.setMockInitialValues({});
        final prefs = await SharedPreferences.getInstance();
        final manager = ConnectionManager(
          prefs,
          credentialStore: _InMemoryCredentialStore(),
          nativePushSupported: false,
        );
        final remoteConn = await manager.saveSingleLoginConnection(
          url: GatewayUrl.parse('https://cloud.example.com'),
          signInMethod: 'token',
          label: 'Cloud Gateway',
          deploymentToken: 'cloud-tok',
        );
        await manager.saveLocalDeviceConnection(
          port: 39998,
          sessionToken: 'stale-tok',
        );

        final fake = _FakeLocalRuntimePlatform(
          capabilities: _supportedCaps(),
          initialStatus: const LocalRuntimeStatus(
            supported: true,
            runtimeState: 'stopped',
            modelInstalled: false,
          ),
        );
        fake.onStartRuntime = () => const LocalRuntimeStartResult(
          ok: false,
          errorCode: 'model_not_installed',
          errorMessage: 'Pinned local model is missing.',
        );

        final createdGateways = <SavedConnection>[];
        final ctrl = LocalRuntimeController(
          platform: fake,
          healthProbe: (_, _) async => false,
        );

        await tester.pumpWidget(
          _wrapApp(
            NextGenHome(
              connManager: manager,
              localRuntime: ctrl,
              testGatewayFactory: (conn) {
                createdGateways.add(conn);
                return _NoopStartGateway(conn);
              },
            ),
          ),
        );
        await tester.pumpAndSettle();

        // Explicit local failure shown; MUST NOT automatically connect to Cloud Gateway!
        expect(
          find.byKey(const ValueKey('ng-local-resume-error')),
          findsOneWidget,
        );
        expect(
          find.textContaining('Pinned local model is missing'),
          findsOneWidget,
        );
        expect(createdGateways, isEmpty);

        // User can explicitly choose to switch to Cloud Gateway.
        await tester.tap(find.text('Cloud Gateway'));
        await tester.pump();
        expect(createdGateways.length, 1);
        expect(createdGateways.single.id, remoteConn.id);
      },
    );
  });
}
