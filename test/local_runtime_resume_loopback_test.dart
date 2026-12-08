// Real private-loopback coverage for Local Hermes resume recovery: the
// readiness probe uses the production HTTP probe with the account credential,
// and the chat socket is a real WebSocket to a loopback protocol peer. Only
// the native runtime lifecycle (MethodChannel) is faked.
import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:hermes_android/core/services/connection_manager.dart';
import 'package:hermes_android/core/services/local_runtime_platform.dart';
import 'package:hermes_android/nextgen/data/chat_controller.dart';
import 'package:hermes_android/nextgen/data/nextgen_gateway.dart';
import 'package:path_provider_platform_interface/path_provider_platform_interface.dart';
import 'package:shared_preferences/shared_preferences.dart';

class _Paths extends PathProviderPlatform {
  _Paths(this.root);
  final Directory root;
  @override
  Future<String?> getApplicationSupportPath() async => root.path;
  @override
  Future<String?> getTemporaryPath() async => root.path;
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

/// A private-loopback Hermes protocol peer standing in for one runtime start.
class _RuntimePeer {
  _RuntimePeer(this.server, this.token);
  final HttpServer server;
  final String token;
  final sockets = <WebSocket>[];
  final prompts = <Map<String, dynamic>>[];
  int readyHits = 0;
  int tickets = 0;
  int upgrades = 0;
  bool running = false;
  bool dead = false;

  int get port => server.port;

  static Future<_RuntimePeer> start(String token) async {
    final peer = _RuntimePeer(
      await HttpServer.bind(InternetAddress.loopbackIPv4, 0),
      token,
    );
    peer.server.listen(peer._http);
    return peer;
  }

  Future<void> _http(HttpRequest request) async {
    final path = request.uri.path;
    if (path == '/api/local-runtime/ready') {
      readyHits++;
      final ok = request.headers.value('X-Hermes-Session-Token') == token;
      request.response.statusCode = ok ? 200 : 401;
      request.response.headers.contentType = ContentType.json;
      request.response.write(
        jsonEncode(ok ? {'status': 'ok', 'model_ready': true} : {}),
      );
      await request.response.close();
    } else if (path.endsWith('/auth/ws-ticket')) {
      tickets++;
      request.response.headers.contentType = ContentType.json;
      request.response.write('{"ticket":"fixture"}');
      await request.response.close();
    } else if (path.endsWith('/messages')) {
      request.response.headers.contentType = ContentType.json;
      request.response.write(jsonEncode({'data': []}));
      await request.response.close();
    } else if (path == '/api/ws') {
      upgrades++;
      final ws = await WebSocketTransformer.upgrade(request);
      sockets.add(ws);
      ws.add(
        jsonEncode({
          'jsonrpc': '2.0',
          'method': 'event',
          'params': {
            'type': 'gateway.ready',
            'payload': {'replay_epoch': 'local-$port'},
          },
        }),
      );
      ws.listen((raw) => _rpc(ws, raw as String));
    } else {
      request.response.statusCode = 404;
      await request.response.close();
    }
  }

  void _rpc(WebSocket ws, String raw) {
    if (dead) return;
    final frame = jsonDecode(raw) as Map<String, dynamic>;
    final params = Map<String, dynamic>.from(frame['params'] as Map? ?? {});
    Map<String, dynamic> result;
    switch (frame['method']) {
      case 'gateway.ping':
        result = {'pong': true};
      case 'client.capabilities':
        result = {'client_activity': false};
      case 'session.resume':
        result = {
          'session_id': 'runtime',
          'stored_session_id': 'stored',
          'running': running,
          'status': running ? 'running' : 'idle',
        };
      case 'prompt.submit':
        prompts.add(params);
        running = true;
        result = {
          'submission_id': params['submission_id'],
          'session_id': 'runtime',
          'status': 'queued',
        };
      default:
        result = {'ok': true};
    }
    if (ws.readyState == WebSocket.open) {
      ws.add(
        jsonEncode({'jsonrpc': '2.0', 'id': frame['id'], 'result': result}),
      );
    }
  }

  /// Android stopped/froze the worker: sockets drop, the port refuses.
  Future<void> kill() async {
    if (dead) return;
    dead = true;
    for (final ws in sockets) {
      await ws.close();
    }
    await server.close(force: true);
  }
}

/// MethodChannel boundary double: hands out the endpoints of real peers.
class _PeerPlatform implements LocalRuntimePlatform {
  final queue = <_RuntimePeer>[];
  int generation = 0;
  int startRuntimeCalls = 0;
  LocalRuntimeStatus status = const LocalRuntimeStatus(
    supported: true,
    runtimeState: 'stopped',
    modelInstalled: true,
    downloadState: 'ready',
  );
  final events = StreamController<LocalRuntimeStatus>.broadcast();

  void emit(LocalRuntimeStatus next) {
    status = next;
    events.add(next);
  }

  void androidStoppedWorker() => emit(
    LocalRuntimeStatus(
      supported: true,
      runtimeState: 'stopped',
      modelInstalled: true,
      downloadState: 'ready',
      generation: ++generation,
    ),
  );

  @override
  Future<LocalRuntimeCapabilities> getCapabilities() async =>
      const LocalRuntimeCapabilities(supported: true, buildEnabled: true);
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
    startRuntimeCalls++;
    final peer = queue.removeAt(0);
    emit(
      LocalRuntimeStatus(
        supported: true,
        runtimeState: 'running',
        running: true,
        port: peer.port,
        modelInstalled: true,
        downloadState: 'ready',
        generation: ++generation,
      ),
    );
    return LocalRuntimeStartResult(
      ok: true,
      port: peer.port,
      token: peer.token,
      generation: generation,
    );
  }

  @override
  Future<void> stopRuntime() async => androidStoppedWorker();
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

Future<void> _until(bool Function() done, {int ms = 4000}) async {
  for (var i = 0; i < ms ~/ 10 && !done(); i++) {
    await Future<void>.delayed(const Duration(milliseconds: 10));
  }
  expect(done(), isTrue);
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  late Directory root;
  late PathProviderPlatform oldPaths;
  late HttpOverrides? oldHttp;
  late ConnectionManager manager;
  late _PeerPlatform platform;
  late LocalRuntimeController ctrl;

  setUp(() async {
    SharedPreferences.setMockInitialValues({});
    oldHttp = HttpOverrides.current;
    HttpOverrides.global = null;
    root = await Directory.systemTemp.createTemp('local-resume-');
    oldPaths = PathProviderPlatform.instance;
    PathProviderPlatform.instance = _Paths(root);
    manager = ConnectionManager(
      await SharedPreferences.getInstance(),
      credentialStore: _InMemoryCredentialStore(),
      nativePushSupported: false,
    );
    platform = _PeerPlatform();
    // Production private-loopback readiness probe, not a fake.
    ctrl = LocalRuntimeController(platform: platform);
  });
  tearDown(() async {
    ctrl.dispose();
    HttpOverrides.global = oldHttp;
    PathProviderPlatform.instance = oldPaths;
    await root.delete(recursive: true);
  });

  test('verifyLiveEndpoint probes private loopback with the account credential '
      'and reports a stopped or dead runtime as unhealthy', () async {
    final peer = await _RuntimePeer.start('token-a');
    addTearDown(peer.kill);
    platform.queue.add(peer);
    final bound = await ctrl.ensureRunningAndBind(manager);
    expect(bound, isNotNull);
    expect(bound!.port, peer.port);
    final hitsAfterStart = peer.readyHits;
    expect(hitsAfterStart, 1, reason: 'start verified real readiness');

    expect(await ctrl.verifyLiveEndpoint(bound), isTrue);
    expect(peer.readyHits, hitsAfterStart + 1);
    // The credential matters at the real endpoint.
    expect(await defaultLocalHealthProbe(peer.port, 'wrong'), isFalse);

    // Frozen/dead worker while native state still claims running.
    await peer.kill();
    expect(await ctrl.verifyLiveEndpoint(bound), isFalse);

    // Android reported the worker stopped: unhealthy without probing.
    final peer2 = await _RuntimePeer.start('token-b');
    addTearDown(peer2.kill);
    platform.queue.add(peer2);
    final rebound = await ctrl.ensureRunningAndBind(manager);
    expect(rebound!.port, peer2.port);
    final hits = peer2.readyHits;
    platform.androidStoppedWorker();
    expect(await ctrl.verifyLiveEndpoint(rebound), isFalse);
    expect(peer2.readyHits, hits);
    // A different saved credential never matches the live runtime.
    expect(await ctrl.verifyLiveEndpoint(bound), isFalse);
  });

  test('recovery hold parks the real socket loop (no redial) and release '
      'reconnects over real loopback WS without sending anything', () async {
    final peer = await _RuntimePeer.start('token-a');
    addTearDown(peer.kill);
    platform.queue.add(peer);
    final bound = (await ctrl.ensureRunningAndBind(manager))!;
    final gateway = NextGenGateway(bound)..start();
    addTearDown(gateway.dispose);
    await _until(() => gateway.state.isConnected);
    expect(peer.upgrades, 1);
    final tickets = peer.tickets;

    gateway.beginLocalRuntimeRecovery('Starting Local Hermes…');
    expect(gateway.localRuntimeRecovering, isTrue);
    expect(gateway.state.phase, NgConnectionPhase.connecting);
    expect(gateway.state.reason, 'Starting Local Hermes…');
    gateway.retry();
    gateway.start();
    await Future<void>.delayed(const Duration(milliseconds: 400));
    expect(gateway.state.isConnected, isFalse);
    expect(peer.tickets, tickets, reason: 'held loop must not redial');
    expect(peer.upgrades, 1);

    gateway.endLocalRuntimeRecovery();
    await _until(() => gateway.state.isConnected);
    expect(peer.upgrades, 2);
    expect(peer.prompts, isEmpty);

    // A failed restart surfaces as a terminal state with Retry available.
    gateway.beginLocalRuntimeRecovery('Starting Local Hermes…');
    gateway.endLocalRuntimeRecovery(failure: 'Model missing');
    expect(gateway.state.phase, NgConnectionPhase.failed);
    expect(gateway.state.reason, 'Model missing');
  });

  test('a turn interrupted by the frozen runtime is not resent when the chat '
      'is rebound to the restarted runtime', () async {
    final a = await _RuntimePeer.start('token-a');
    final b = await _RuntimePeer.start('token-b');
    addTearDown(a.kill);
    addTearDown(b.kill);
    platform.queue
      ..add(a)
      ..add(b);
    final first = (await ctrl.ensureRunningAndBind(manager))!;
    final gwA = NextGenGateway(first)..start();
    final chatA = NgChatController(gwA, sessionId: 'stored');
    await chatA.open();
    expect(await chatA.send('Write about the sea'), isTrue);
    expect(a.prompts, hasLength(1));
    expect(chatA.running, isTrue);

    // Background: Android stops and freezes the worker mid-turn.
    platform.androidStoppedWorker();
    await a.kill();
    await _until(() => !gwA.state.isConnected);
    expect(await ctrl.verifyLiveEndpoint(first), isFalse);

    // Foreground recovery: restart through the controller and rebind.
    final second = (await ctrl.ensureRunningAndBind(manager))!;
    expect(second.port, b.port);
    expect(second.deploymentToken, 'token-b');
    expect(
      (await manager.loadConnectionsWithSecrets())
          .singleWhere((c) => c.isLocalDevice)
          .port,
      b.port,
    );
    chatA.dispose();
    gwA.dispose();
    final gwB = NextGenGateway(second)..start();
    addTearDown(gwB.dispose);
    final chatB = NgChatController(gwB, sessionId: 'stored');
    addTearDown(chatB.dispose);
    await chatB.open();
    await _until(() => gwB.state.isConnected);
    gwB.retry();
    await Future<void>.delayed(const Duration(milliseconds: 500));
    expect(b.upgrades, greaterThanOrEqualTo(1));
    expect(b.prompts, isEmpty, reason: 'uncertain turn is never resent');
    expect(a.prompts, hasLength(1));
  });
}
