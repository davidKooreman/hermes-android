// Foreground/Retry recovery of the on-device Local Hermes runtime after
// Android stopped or froze it while Ares was in the background.
//
// The native runtime lifecycle is faked at the MethodChannel platform
// boundary (`LocalRuntimePlatform`); everything above it (controller,
// ConnectionManager, NextGenHome, chat Retry banner) is production code.
import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:hermes_android/core/l10n/l10n.dart';
import 'package:hermes_android/core/services/connection_manager.dart';
import 'package:hermes_android/core/services/hermes_sign_in.dart';
import 'package:hermes_android/core/services/local_runtime_platform.dart';
import 'package:hermes_android/nextgen/data/chat_controller.dart';
import 'package:hermes_android/nextgen/data/local_background_work.dart';
import 'package:hermes_android/nextgen/data/nextgen_gateway.dart';
import 'package:hermes_android/nextgen/nextgen_home.dart';
import 'package:hermes_android/nextgen/nextgen_l10n.dart';
import 'package:hermes_android/nextgen/nextgen_preferences.dart';
import 'package:hermes_android/nextgen/theme/nextgen_theme.dart';
import 'package:shared_preferences/shared_preferences.dart';

class _NoopStartGateway extends NextGenGateway {
  _NoopStartGateway(super.connection);
  int retries = 0;
  @override
  void start() {}
  @override
  void retry() {
    retries++;
    super.retry();
  }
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

/// Platform-channel boundary double for `LocalRuntimeBridge`: native state,
/// rotated loopback endpoints, and Android stopping the worker in background.
class _FakeRuntimePlatform implements LocalRuntimePlatform {
  _FakeRuntimePlatform();

  LocalRuntimeStatus status = const LocalRuntimeStatus(
    supported: true,
    runtimeState: 'stopped',
    modelInstalled: true,
    downloadState: 'ready',
  );
  final statusEvents = StreamController<LocalRuntimeStatus>.broadcast();
  int startRuntimeCalls = 0;
  int stopRuntimeCalls = 0;
  int generation = 0;
  final List<({int port, String token})> endpoints = [];
  LocalRuntimeStartResult Function()? failNextStart;
  Completer<void>? holdStart;

  /// Endpoints whose private loopback readiness probe currently answers.
  final Set<String> healthy = {};

  void emitStatus(LocalRuntimeStatus next) {
    status = next;
    statusEvents.add(next);
  }

  /// Android trimmed/froze `:local_hermes` while Ares was backgrounded.
  void androidStoppedWorker() {
    healthy.clear();
    emitStatus(
      LocalRuntimeStatus(
        supported: true,
        runtimeState: 'stopped',
        modelInstalled: true,
        downloadState: 'ready',
        runtimeErrorCode: 'worker_disconnected',
        generation: ++generation,
      ),
    );
  }

  @override
  Future<LocalRuntimeCapabilities> getCapabilities() async =>
      const LocalRuntimeCapabilities(
        supported: true,
        buildEnabled: true,
        storageSufficient: true,
        memorySufficient: true,
        model: LocalRuntimeModelSpec(
          id: 'qwen3-0.6b-q8_0',
          displayName: 'Qwen3 0.6B (Q8_0)',
          filename: 'Qwen3-0.6B-Q8_0.gguf',
          repository: 'https://huggingface.co/Qwen/Qwen3-0.6B-GGUF',
          revision: 'r',
          expectedBytes: 639446688,
          expectedSha256: 's',
          license: 'Apache-2.0',
          fp16KvBytesAt4096: 469762048,
        ),
      );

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
  Future<LocalRuntimeStartResult> startRuntime({String? modelId}) async {
    startRuntimeCalls++;
    final hold = holdStart;
    if (hold != null) await hold.future;
    final failure = failNextStart;
    if (failure != null) {
      failNextStart = null;
      return failure();
    }
    final port = 41000 + startRuntimeCalls;
    final token = 'rotated-token-$startRuntimeCalls';
    generation++;
    endpoints.add((port: port, token: token));
    healthy.add('$port/$token');
    emitStatus(
      LocalRuntimeStatus(
        supported: true,
        runtimeState: 'running',
        running: true,
        port: port,
        nCtx: 2048,
        modelInstalled: true,
        downloadState: 'ready',
        generation: generation,
      ),
    );
    return LocalRuntimeStartResult(
      ok: true,
      port: port,
      token: token,
      modelId: 'qwen3-0.6b-q8_0',
      nCtx: 2048,
      generation: generation,
    );
  }

  @override
  Future<void> stopRuntime() async {
    stopRuntimeCalls++;
    healthy.clear();
    emitStatus(
      LocalRuntimeStatus(
        supported: true,
        runtimeState: 'stopped',
        modelInstalled: true,
        downloadState: 'ready',
        generation: ++generation,
      ),
    );
  }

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

Widget _wrapApp(Widget child) => MaterialApp(
  localizationsDelegates: AppLocalizations.localizationsDelegates,
  supportedLocales: AppLocalizations.supportedLocales,
  theme: nextGenTheme(Brightness.dark, NextGenLook.instance),
  home: child,
);

class _Harness {
  _Harness(this.manager, this.fake, this.ctrl);
  final ConnectionManager manager;
  final _FakeRuntimePlatform fake;
  final LocalRuntimeController ctrl;
  final gateways = <_NoopStartGateway>[];
  int probes = 0;

  _NoopStartGateway get current => gateways.last;
}

Future<_Harness> _pumpLocalHome(
  WidgetTester tester, {
  bool withRemote = false,
  bool selectRemote = false,
}) async {
  SharedPreferences.setMockInitialValues({});
  final prefs = await SharedPreferences.getInstance();
  final manager = ConnectionManager(
    prefs,
    credentialStore: _InMemoryCredentialStore(),
    nativePushSupported: false,
  );
  // A saved local account from the previous runtime start.
  await manager.saveLocalDeviceConnection(port: 40265, sessionToken: 'stale');
  if (withRemote) {
    final remote = await manager.saveSingleLoginConnection(
      url: GatewayUrl.parse('https://cloud.example.com'),
      signInMethod: 'token',
      label: 'Cloud Gateway',
      deploymentToken: 'cloud-tok',
    );
    if (selectRemote) {
      await prefs.setString('nextgen_current_connection', remote.id);
    }
  }
  final fake = _FakeRuntimePlatform();
  late final _Harness h;
  final ctrl = LocalRuntimeController(
    platform: fake,
    healthProbe: (port, token) async {
      h.probes++;
      return fake.healthy.contains('$port/$token');
    },
  );
  h = _Harness(manager, fake, ctrl);
  await tester.pumpWidget(
    _wrapApp(
      NextGenHome(
        connManager: manager,
        localRuntime: ctrl,
        testGatewayFactory: (conn) {
          final gw = _NoopStartGateway(conn);
          h.gateways.add(gw);
          return gw;
        },
      ),
    ),
  );
  for (var i = 0; i < 6; i++) {
    await tester.pump(const Duration(milliseconds: 20));
  }
  return h;
}

Future<void> _settle(WidgetTester tester) async {
  for (var i = 0; i < 8; i++) {
    await tester.pump(const Duration(milliseconds: 20));
  }
}

Future<void> _teardown(WidgetTester tester, _Harness h) async {
  await tester.pumpWidget(const SizedBox.shrink());
  await tester.pump(const Duration(seconds: 31));
  h.ctrl.dispose();
}

Future<SavedConnection> _savedLocal(ConnectionManager manager) async =>
    (await manager.loadConnectionsWithSecrets()).singleWhere(
      (c) => c.isLocalDevice,
    );

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  testWidgets('runtime stop clears registered cloud background work', (
    tester,
  ) async {
    final previous = LocalBackgroundWorkSync.instance;
    final wire = <(String, bool)>[];
    final sync = LocalBackgroundWorkSync(
      setWork: (id, {required active, label}) async {
        wire.add((id, active));
        return true;
      },
      enabled: () => true,
    );
    LocalBackgroundWorkSync.instance = sync;
    addTearDown(() => LocalBackgroundWorkSync.instance = previous);
    final h = await _pumpLocalHome(tester);
    NgChatController(h.current, sessionId: 'cloud-turn')
      ..provider = 'openrouter'
      ..running = true;
    h.current.noteChatActivityChanged();
    await _settle(tester);
    await sync.idle;
    expect(wire, [('chat:${h.current.connection.id}:cloud-turn', true)]);

    h.fake.androidStoppedWorker();
    await _settle(tester);
    await sync.idle;
    expect(wire.last, ('chat:${h.current.connection.id}:cloud-turn', false));
    expect(sync.hasActiveWork, isFalse);
    await _teardown(tester, h);
  });

  testWidgets(
    'foreground return after Android stopped the local runtime restarts it '
    'and rebinds the chat to the new verified endpoint',
    (tester) async {
      final h = await _pumpLocalHome(tester);
      expect(h.fake.startRuntimeCalls, 1);
      expect(h.gateways, hasLength(1));
      expect(h.current.connection.port, 41001);

      tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.paused);
      await tester.pump();
      h.fake.androidStoppedWorker();
      await _settle(tester);
      // Foreground-only: nothing restarts while Ares is in the background.
      expect(h.fake.startRuntimeCalls, 1);

      tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
      await _settle(tester);

      expect(
        h.fake.startRuntimeCalls,
        2,
        reason: 'returning to the foreground must restart the stopped runtime',
      );
      expect(h.gateways, hasLength(2));
      expect(h.current.connection.port, 41002);
      expect(h.current.connection.deploymentToken, 'rotated-token-2');
      expect(
        h.current.connection.id,
        ConnectionManager.localDeviceConnectionId,
      );
      expect(h.gateways.first.isDisposed, isTrue);
      final saved = await tester.runAsync(() => _savedLocal(h.manager));
      expect(saved!.port, 41002);
      await _teardown(tester, h);
    },
  );

  testWidgets(
    'chat Retry restarts a stopped local runtime instead of redialing its '
    'dead port, and shows Starting Local Hermes while it does',
    (tester) async {
      final h = await _pumpLocalHome(tester);
      await tester.tap(find.byKey(const ValueKey('ng-brand-new-chat')));
      await _settle(tester);
      // Runtime died while the app stayed visible (e.g. worker crash) — the
      // chat shows its connection banner with Retry.
      h.fake.androidStoppedWorker();
      await _settle(tester);
      h.fake.holdStart = Completer<void>();
      final retry = find.text(ngL.ng_retry);
      expect(retry, findsOneWidget);
      await tester.tap(retry);
      await _settle(tester);

      expect(
        h.fake.startRuntimeCalls,
        2,
        reason: 'Retry must restart the runtime, not only redial port 41001',
      );
      expect(find.textContaining(ngL.ng_local_starting), findsWidgets);
      expect(h.gateways, hasLength(1), reason: 'transcript view kept mounted');

      h.fake.holdStart!.complete();
      h.fake.holdStart = null;
      await _settle(tester);
      expect(h.gateways, hasLength(2));
      expect(h.current.connection.port, 41002);
      await _teardown(tester, h);
    },
  );

  testWidgets(
    'a failed restart is visible on the chat banner and the next Retry '
    'restarts again',
    (tester) async {
      final h = await _pumpLocalHome(tester);
      await tester.tap(find.byKey(const ValueKey('ng-brand-new-chat')));
      await _settle(tester);
      h.fake.androidStoppedWorker();
      await _settle(tester);
      h.fake.failNextStart = () => const LocalRuntimeStartResult(
        ok: false,
        errorCode: 'model_not_installed',
        errorMessage: 'Pinned local model is missing.',
      );
      await tester.tap(find.text(ngL.ng_retry));
      await _settle(tester);
      expect(h.fake.startRuntimeCalls, 2);
      expect(find.textContaining('Pinned local model is missing.'), findsOne);
      expect(h.gateways, hasLength(1));

      await tester.tap(find.text(ngL.ng_retry));
      await _settle(tester);
      expect(h.fake.startRuntimeCalls, 3);
      expect(h.gateways, hasLength(2));
      expect(h.current.connection.port, 41003);
      await _teardown(tester, h);
    },
  );

  testWidgets(
    'foreground return with a healthy local runtime neither restarts it nor '
    'replaces the chat gateway',
    (tester) async {
      final h = await _pumpLocalHome(tester);
      tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.paused);
      await tester.pump();
      tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
      await _settle(tester);
      expect(h.fake.startRuntimeCalls, 1);
      expect(h.fake.stopRuntimeCalls, 0);
      expect(h.gateways, hasLength(1));
      expect(h.gateways.single.isDisposed, isFalse);
      await _teardown(tester, h);
    },
  );

  testWidgets(
    'chat Retry against a healthy local runtime only reconnects the socket',
    (tester) async {
      final h = await _pumpLocalHome(tester);
      await tester.tap(find.byKey(const ValueKey('ng-brand-new-chat')));
      await _settle(tester);
      final before = h.current.retries;
      await tester.tap(find.text(ngL.ng_retry));
      await _settle(tester);
      expect(h.fake.startRuntimeCalls, 1);
      expect(h.gateways, hasLength(1));
      expect(h.current.retries, greaterThan(before));
      await _teardown(tester, h);
    },
  );

  testWidgets(
    'backgrounding again before the health check finishes never starts the '
    'runtime in the background',
    (tester) async {
      final h = await _pumpLocalHome(tester);
      tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.paused);
      await tester.pump();
      h.fake.androidStoppedWorker();
      await _settle(tester);
      tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
      tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.paused);
      await _settle(tester);
      expect(h.fake.startRuntimeCalls, 1);
      expect(h.gateways, hasLength(1));
      tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
      await _settle(tester);
      expect(h.fake.startRuntimeCalls, 2);
      expect(h.current.connection.port, 41002);
      await _teardown(tester, h);
    },
  );

  testWidgets(
    'remote gateway foreground return never touches the local runtime',
    (tester) async {
      final h = await _pumpLocalHome(
        tester,
        withRemote: true,
        selectRemote: true,
      );
      expect(h.fake.startRuntimeCalls, 0);
      expect(h.current.connection.isLocalDevice, isFalse);
      tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.paused);
      await tester.pump();
      tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
      await _settle(tester);
      expect(h.fake.startRuntimeCalls, 0);
      expect(h.probes, 0);
      expect(h.gateways, hasLength(1));
      await _teardown(tester, h);
    },
  );
}
