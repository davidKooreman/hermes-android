// Unit tests for the desktop Local Hermes runtime services:
// - Platform gating (Windows/Linux on, macOS gated by ARES_DESKTOP_LOCAL_RUNTIME)
// - Install command construction per OS (exact argv, no shell interpolation)
// - Process supervisor lifecycle (start, health, stop, kill timeout, crash,
//   early exit, in-flight cancel, token redaction)
// - Installer behavior (seed config, install record, failure tail, cancel)
// - LocalModelsClient REST parsing against fixtures matching local_models.py
// - LocalRuntimeController platform selection (desktop vs Android MethodChannel)
import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:hermes_android/core/services/connection_manager.dart';
import 'package:hermes_android/core/services/desktop_local_runtime/desktop_local_runtime_config.dart';
import 'package:hermes_android/core/services/desktop_local_runtime/desktop_local_runtime_platform.dart';
import 'package:hermes_android/core/services/desktop_local_runtime/hermes_install_paths.dart';
import 'package:hermes_android/core/services/desktop_local_runtime/hermes_installer.dart';
import 'package:hermes_android/core/services/desktop_local_runtime/hermes_serve_supervisor.dart';
import 'package:hermes_android/core/services/desktop_local_runtime/local_models_client.dart';
import 'package:hermes_android/core/services/local_runtime_platform.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:shared_preferences/shared_preferences.dart';

class _FakeProcess implements Process {
  _FakeProcess({this.pid = 4242, this.ignoreSigterm = false});

  @override
  final int pid;
  final bool ignoreSigterm;
  final stdoutController = StreamController<List<int>>();
  final stderrController = StreamController<List<int>>();
  final exitCompleter = Completer<int>();
  final signals = <ProcessSignal>[];

  void emitStdout(String text) => stdoutController.add(utf8.encode(text));
  void emitStderr(String text) => stderrController.add(utf8.encode(text));

  void completeExit(int code) {
    if (!exitCompleter.isCompleted) exitCompleter.complete(code);
    unawaited(stdoutController.close());
    unawaited(stderrController.close());
  }

  @override
  Future<int> get exitCode => exitCompleter.future;

  @override
  Stream<List<int>> get stdout => stdoutController.stream;

  @override
  Stream<List<int>> get stderr => stderrController.stream;

  @override
  IOSink get stdin => throw UnimplementedError();

  @override
  bool kill([ProcessSignal signal = ProcessSignal.sigterm]) {
    signals.add(signal);
    if (signal == ProcessSignal.sigkill || !ignoreSigterm) {
      completeExit(signal == ProcessSignal.sigkill ? -9 : 0);
    }
    return true;
  }
}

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

void main() {
  test('a failed install names the missing libatomic library even when '
      'that line has scrolled out of the tail', () {
    final lines = [
      "x node: staged entry failed verification: node: error while loading "
          "shared libraries: libatomic.so.1: cannot open shared object file",
      for (var i = 0; i < 40; i++) '  python: $i%',
      'x pm install failed',
    ];
    final message = HermesInstaller.describeInstallFailure(1, lines);
    expect(message, contains('exit code 1'));
    expect(message, contains('libatomic1'));
    expect(
      HermesInstaller.describeInstallFailure(2, ['x pm install failed']),
      'The Hermes installer failed (exit code 2).',
    );
  });

  test('a failed install explains the Windows folder-link refusal', () {
    final message = HermesInstaller.describeInstallFailure(1, [
      'error: Failed to create Python minor version link directory',
      '  cause: The path cannot be traversed because it contains an '
          'untrusted mount point. (os error 448)',
      '[X] bootstrap Python installation failed',
    ]);
    expect(message, contains('exit code 1'));
    expect(message, contains('open it again from the Start menu'));
  });

  group('desktop_local_runtime_config', () {
    test('defaults: Windows/Linux on, macOS/Android/iOS/Web off', () {
      expect(
        desktopLocalRuntimeEnabledFor(TargetPlatform.windows, define: ''),
        isTrue,
      );
      expect(
        desktopLocalRuntimeEnabledFor(TargetPlatform.linux, define: ''),
        isTrue,
      );
      expect(
        desktopLocalRuntimeEnabledFor(TargetPlatform.macOS, define: ''),
        isFalse,
      );
      expect(
        desktopLocalRuntimeEnabledFor(TargetPlatform.android, define: 'true'),
        isFalse,
      );
      expect(
        desktopLocalRuntimeEnabledFor(TargetPlatform.iOS, define: 'true'),
        isFalse,
      );
      expect(
        desktopLocalRuntimeEnabledFor(
          TargetPlatform.windows,
          define: 'true',
          isWeb: true,
        ),
        isFalse,
      );
    });

    test('ARES_DESKTOP_LOCAL_RUNTIME overrides macOS on and Win/Linux off', () {
      expect(
        desktopLocalRuntimeEnabledFor(TargetPlatform.macOS, define: 'true'),
        isTrue,
      );
      expect(
        desktopLocalRuntimeEnabledFor(TargetPlatform.macOS, define: 'false'),
        isFalse,
      );
      expect(
        desktopLocalRuntimeEnabledFor(TargetPlatform.windows, define: 'false'),
        isFalse,
      );
      expect(
        desktopLocalRuntimeEnabledFor(TargetPlatform.linux, define: 'false'),
        isFalse,
      );
    });

    test('macLoopbackConnectOfferedFor is true only for sandboxed macOS', () {
      expect(
        macLoopbackConnectOfferedFor(TargetPlatform.macOS, define: ''),
        isTrue,
      );
      expect(
        macLoopbackConnectOfferedFor(TargetPlatform.macOS, define: 'false'),
        isTrue,
      );
      expect(
        macLoopbackConnectOfferedFor(TargetPlatform.macOS, define: 'true'),
        isFalse,
      );
      expect(
        macLoopbackConnectOfferedFor(TargetPlatform.windows, define: 'false'),
        isFalse,
      );
      expect(
        macLoopbackConnectOfferedFor(TargetPlatform.android, define: ''),
        isFalse,
      );
    });
  });

  group('DesktopHermesPaths & install argv', () {
    test('macOS/Linux build exact bash argv with no shell interpolation', () {
      const root =
          "/Users/Sam O'Connor/Library/Application Support/Ares;rm -rf /local-hermes/";
      final paths = DesktopHermesPaths(root: root, os: HermesHostOs.macos);
      final script = '/tmp/ares dir/hermes-install.sh';
      final cmd = paths.installCommand(script);

      expect(cmd.executable, '/bin/bash');
      expect(cmd.arguments, [
        script,
        '--non-interactive',
        '--skip-browser',
        '--skip-computer-use',
        '--channel',
        'stable',
        '--dir',
        '${paths.root}/agent',
        '--hermes-home',
        '${paths.root}/home',
        // Hermes 1.0's install.sh can register a login service; Ares runs
        // this private copy itself, so the opt-out is saved.
        '--no-gateway-service',
      ]);
      expect(paths.updateArguments, [
        'update',
        '--yes',
        '--keep-stash',
        '--no-gateway-restart',
        '--channel',
        'stable',
      ]);
      expect(paths.binaryCandidates, [
        '${paths.root}/agent/.hermes/bin/hermes',
        '${paths.root}/agent/venv/bin/hermes',
      ]);
      expect(paths.baseEnvironment()['HERMES_HOME'], '${paths.root}/home');
      expect(
        paths.baseEnvironment()['HERMES_INSTALL_DIR'],
        '${paths.root}/agent',
      );
    });

    test('Windows builds hidden PowerShell argv with no interpolation', () {
      final root = r'C:\Users\First Last\AppData\Roaming\Ares\local-hermes\';
      final paths = DesktopHermesPaths(root: root, os: HermesHostOs.windows);
      final script = r'C:\Temp\a b\hermes-install.ps1';
      final cmd = paths.installCommand(script);

      expect(cmd.executable, 'powershell.exe');
      expect(cmd.arguments, [
        '-NoProfile',
        '-NonInteractive',
        '-WindowStyle',
        'Hidden',
        '-ExecutionPolicy',
        'Bypass',
        '-File',
        script,
        '-NonInteractive',
        '-SkipBrowser',
        '-SkipComputerUse',
        '-Channel',
        'stable',
        '-InstallDir',
        r'C:\Users\First Last\AppData\Roaming\Ares\local-hermes\agent',
        '-HermesHome',
        r'C:\Users\First Last\AppData\Roaming\Ares\local-hermes\home',
        '-NoGatewayService',
      ]);
      expect(
        paths.binaryCommand(r'C:\a b\hermes.exe', ['serve']).executable,
        r'C:\a b\hermes.exe',
      );
      final cmdFallback = paths.binaryCommand(r'C:\a b\hermes.cmd', [
        'serve',
        '--port',
        '9999',
      ]);
      expect(cmdFallback.executable, 'cmd.exe');
      expect(cmdFallback.arguments, [
        '/d',
        '/c',
        r'C:\a b\hermes.cmd',
        'serve',
        '--port',
        '9999',
      ]);
    });

    test('version parsing and comparison', () {
      expect(parseHermesVersion('Hermes Agent v0.18.2 (abc123)'), '0.18.2');
      expect(parseHermesVersion('v1.2.0-rc1'), '1.2.0-rc1');
      expect(parseHermesVersion('no version'), isNull);
      expect(compareHermesVersions('0.18.2', '0.18.1'), greaterThan(0));
      expect(compareHermesVersions('0.18.2', '0.18.2'), 0);
      expect(compareHermesVersions('0.18.1', '0.19.0'), lessThan(0));
    });
  });

  group('HermesServeSupervisor', () {
    test(
      'mints 32-byte token, passes via env only, and redacts logs',
      () async {
        final token = mintHermesSessionToken();
        expect(token.length, 43);
        expect(RegExp(r'^[A-Za-z0-9_-]+$').hasMatch(token), isTrue);

        final fakeProc = _FakeProcess();
        late List<String> capturedArgs;
        late Map<String, String> capturedEnv;
        var probes = 0;

        final supervisor = HermesServeSupervisor(
          os: HermesHostOs.macos,
          pickPort: () async => 41111,
          mintToken: () => 'secret-token-xyz-123',
          healthInterval: const Duration(milliseconds: 5),
          startProcess: (exe, args, {environment, workingDirectory}) async {
            capturedArgs = args;
            capturedEnv = environment ?? {};
            return fakeProc;
          },
          healthCheck: (port, t) async {
            probes++;
            expect(port, 41111);
            expect(t, 'secret-token-xyz-123');
            return probes >= 2;
          },
        );

        final endpoint = await supervisor.start(
          executable: '/app/hermes',
          arguments: (port) => [
            'serve',
            '--host',
            '127.0.0.1',
            '--port',
            '$port',
          ],
          environment: {'HERMES_HOME': '/app/home'},
        );

        expect(endpoint.port, 41111);
        expect(endpoint.token, 'secret-token-xyz-123');
        expect(endpoint.toString(), isNot(contains('secret-token-xyz-123')));
        expect(capturedArgs.join(' '), isNot(contains('secret-token-xyz-123')));
        expect(
          capturedEnv['HERMES_DASHBOARD_SESSION_TOKEN'],
          'secret-token-xyz-123',
        );
        expect(supervisor.status.state, HermesServeState.running);

        // Child output containing the secret must be redacted.
        fakeProc.emitStdout('token=secret-token-xyz-123 started\n');
        await Future<void>.delayed(const Duration(milliseconds: 20));
        expect(supervisor.logLines.join('\n'), contains('<redacted>'));
        expect(
          supervisor.logLines.join('\n'),
          isNot(contains('secret-token-xyz-123')),
        );

        // Graceful stop sends SIGTERM and clears endpoint/token.
        await supervisor.stop();
        expect(fakeProc.signals, [ProcessSignal.sigterm]);
        expect(supervisor.status.state, HermesServeState.stopped);
        expect(supervisor.endpoint, isNull);
      },
    );

    test('escalates to SIGKILL when process ignores SIGTERM', () async {
      final fakeProc = _FakeProcess(ignoreSigterm: true);
      final supervisor = HermesServeSupervisor(
        os: HermesHostOs.linux,
        pickPort: () async => 41112,
        mintToken: () => 'tok',
        stopTimeout: const Duration(milliseconds: 30),
        healthInterval: const Duration(milliseconds: 5),
        startProcess: (exe, args, {environment, workingDirectory}) async =>
            fakeProc,
        healthCheck: (_, _) async => true,
      );

      await supervisor.start(
        executable: '/app/hermes',
        arguments: (p) => ['serve', '--port', '$p'],
        environment: const {},
      );
      await supervisor.stop();
      expect(fakeProc.signals, [ProcessSignal.sigterm, ProcessSignal.sigkill]);
      expect(supervisor.status.state, HermesServeState.stopped);
    });

    test('Windows stop calls taskkill /T then /T /F on timeout', () async {
      final fakeProc = _FakeProcess(pid: 777, ignoreSigterm: true);
      final taskkills = <List<String>>[];
      final supervisor = HermesServeSupervisor(
        os: HermesHostOs.windows,
        pickPort: () async => 41113,
        mintToken: () => 'tok',
        stopTimeout: const Duration(milliseconds: 25),
        healthInterval: const Duration(milliseconds: 5),
        startProcess: (exe, args, {environment, workingDirectory}) async =>
            fakeProc,
        runProcess: (exe, args, {environment, workingDirectory}) async {
          if (exe == 'taskkill') {
            taskkills.add(args);
            if (args.contains('/F')) fakeProc.completeExit(1);
          }
          return ProcessResult(0, 0, '', '');
        },
        healthCheck: (_, _) async => true,
      );

      await supervisor.start(
        executable: r'C:\hermes.exe',
        arguments: (p) => ['serve', '--port', '$p'],
        environment: const {},
      );
      await supervisor.stop();
      expect(taskkills, [
        ['/PID', '777', '/T'],
        ['/PID', '777', '/T', '/F'],
      ]);
    });

    test('reports health_timeout and terminates hung child', () async {
      final fakeProc = _FakeProcess();
      final supervisor = HermesServeSupervisor(
        os: HermesHostOs.macos,
        pickPort: () async => 41114,
        mintToken: () => 'tok',
        startTimeout: const Duration(milliseconds: 40),
        healthInterval: const Duration(milliseconds: 10),
        startProcess: (exe, args, {environment, workingDirectory}) async =>
            fakeProc,
        healthCheck: (_, _) async => false,
      );

      await expectLater(
        supervisor.start(
          executable: '/app/hermes',
          arguments: (p) => ['serve', '--port', '$p'],
          environment: const {},
        ),
        throwsA(
          isA<HermesServeStartException>().having(
            (e) => e.code,
            'code',
            'health_timeout',
          ),
        ),
      );
      expect(fakeProc.signals, contains(ProcessSignal.sigterm));
      expect(supervisor.status.state, HermesServeState.error);
      expect(supervisor.status.errorCode, 'health_timeout');
    });

    test(
      'reports exited on startup failure and crashed when running',
      () async {
        final earlyProc = _FakeProcess();
        final supervisor = HermesServeSupervisor(
          os: HermesHostOs.macos,
          pickPort: () async => 41115,
          mintToken: () => 'tok',
          healthInterval: const Duration(milliseconds: 5),
          startProcess: (exe, args, {environment, workingDirectory}) async {
            earlyProc.emitStderr('boom on boot\n');
            earlyProc.completeExit(2);
            return earlyProc;
          },
          healthCheck: (_, _) async => false,
        );

        await expectLater(
          supervisor.start(
            executable: '/app/hermes',
            arguments: (p) => ['serve', '--port', '$p'],
            environment: const {},
          ),
          throwsA(
            isA<HermesServeStartException>()
                .having((e) => e.code, 'code', 'exited')
                .having((e) => e.exitCode, 'exitCode', 2),
          ),
        );
        expect(supervisor.status.errorCode, 'exited');

        final liveProc = _FakeProcess();
        final sup2 = HermesServeSupervisor(
          os: HermesHostOs.macos,
          pickPort: () async => 41116,
          mintToken: () => 'tok',
          healthInterval: const Duration(milliseconds: 5),
          startProcess: (exe, args, {environment, workingDirectory}) async =>
              liveProc,
          healthCheck: (_, _) async => true,
        );
        await sup2.start(
          executable: '/app/hermes',
          arguments: (p) => ['serve', '--port', '$p'],
          environment: const {},
        );
        liveProc.completeExit(137);
        await Future<void>.delayed(const Duration(milliseconds: 20));
        expect(sup2.status.state, HermesServeState.error);
        expect(sup2.status.errorCode, 'crashed');
        expect(sup2.status.exitCode, 137);
        expect(sup2.endpoint, isNull);
      },
    );

    test('stop during in-flight spawn kills the spawned process', () async {
      final spawnGate = Completer<_FakeProcess>();
      final lateProc = _FakeProcess();
      final supervisor = HermesServeSupervisor(
        os: HermesHostOs.macos,
        pickPort: () async => 41117,
        mintToken: () => 'tok',
        startProcess: (exe, args, {environment, workingDirectory}) =>
            spawnGate.future,
        healthCheck: (_, _) async => true,
      );

      final startFuture = supervisor.start(
        executable: '/app/hermes',
        arguments: (p) => ['serve', '--port', '$p'],
        environment: const {},
      );
      await Future<void>.delayed(const Duration(milliseconds: 10));
      await supervisor.stop();
      spawnGate.complete(lateProc);

      await expectLater(
        startFuture,
        throwsA(
          isA<HermesServeStartException>().having(
            (e) => e.code,
            'code',
            'cancelled',
          ),
        ),
      );
      expect(lateProc.signals, contains(ProcessSignal.sigterm));
    });
  });

  group('HermesInstaller', () {
    test(
      'seeds config without clobbering, runs installer, records metadata',
      () async {
        final temp = await Directory.systemTemp.createTemp('ares-inst-test-');
        addTearDown(() => temp.delete(recursive: true));
        final paths = DesktopHermesPaths(
          root: '${temp.path}/local-hermes',
          os: HermesHostOs.macos,
        );
        final fakeProc = _FakeProcess();
        late Map<String, String> seenEnv;

        final installer = HermesInstaller(
          paths: paths,
          parentEnvironment: {
            'PATH': '/usr/bin',
            'HERMES_HOME': '/user/real/.hermes',
            'HERMES_DASHBOARD_SESSION_TOKEN': 'leaked-parent-token',
          },
          download: (url, target) async {
            expect(url.toString(), hermesInstallShUrl);
            await target.writeAsString('#!/bin/bash\necho ok\n');
          },
          startProcess: (exe, args, {environment, workingDirectory}) async {
            seenEnv = environment ?? {};
            // Create the binary where install.sh leaves it.
            final bin = File(paths.binaryCandidates.first);
            await bin.parent.create(recursive: true);
            await bin.writeAsString('#!/bin/sh\n');
            fakeProc.emitStdout('Cloning repository...\nAll done!\n');
            fakeProc.completeExit(0);
            return fakeProc;
          },
          runProcess: (exe, args, {environment, workingDirectory}) async {
            if (args.contains('--version')) {
              return ProcessResult(0, 0, 'Hermes Agent v0.19.0\n', '');
            }
            if (args.contains('--help')) {
              return ProcessResult(
                0,
                0,
                '  --isolated  dedicated server\n',
                '',
              );
            }
            return ProcessResult(0, 0, '', '');
          },
        );

        final streamed = <String>[];
        final result = await installer.install(onLine: streamed.add);

        expect(result.ok, isTrue);
        expect(result.record?.version, '0.19.0');
        expect(result.record?.supportsIsolated, isTrue);
        expect(seenEnv['HERMES_HOME'], paths.homeDir);
        expect(seenEnv['HERMES_INSTALL_DIR'], paths.agentDir);
        expect(seenEnv.containsKey('HERMES_DASHBOARD_SESSION_TOKEN'), isFalse);
        expect(
          File(paths.homeConfigFile).readAsStringSync(),
          contains('expose_on_path: false'),
        );
        expect(streamed, contains('Cloning repository...'));
        expect((await installer.readRecord())?.version, '0.19.0');
      },
    );

    test('surfaces exit code and last log lines on failure', () async {
      final temp = await Directory.systemTemp.createTemp('ares-inst-fail-');
      addTearDown(() => temp.delete(recursive: true));
      final paths = DesktopHermesPaths(
        root: '${temp.path}/local-hermes',
        os: HermesHostOs.linux,
      );
      final fakeProc = _FakeProcess();
      final installer = HermesInstaller(
        paths: paths,
        download: (_, target) => target.writeAsString('#!/bin/bash\n'),
        startProcess: (_, _, {environment, workingDirectory}) async {
          fakeProc.emitStderr('fatal: network unreachable\n');
          fakeProc.completeExit(128);
          return fakeProc;
        },
      );

      final res = await installer.install(onLine: (_) {});
      expect(res.ok, isFalse);
      expect(res.exitCode, 128);
      expect(res.tail.join('\n'), contains('fatal: network unreachable'));
    });
  });

  group('LocalModelsClient (fixtures matching local_models.py)', () {
    test('parses every GET, POST, and DELETE route with Bearer auth', () async {
      final requests = <http.Request>[];
      final mockClient = MockClient((req) async {
        requests.add(req);
        expect(req.headers['Authorization'], 'Bearer test-session-token');
        final path = req.url.path;
        if (req.method == 'GET' && path == '/api/local-models/status') {
          return http.Response(
            jsonEncode({
              'enabled': true,
              'tag': 'b5000',
              'configured_tag': 'b5000',
              'update_available': false,
              'runtime_installed': true,
              'runtime_backend': 'metal',
              'server_running': true,
              'server_base_url': 'http://127.0.0.1:8080/v1',
              'active_model_id': 'Qwen3-4B-Q4_K_M',
              'loaded_models': {'Qwen3-4B-Q4_K_M': 'loaded'},
              'loading': {
                'Qwen3-4B-Q4_K_M': {'stage': 'weights', 'percent': 100},
              },
              'models': [
                {
                  'id': 'Qwen3-4B-Q4_K_M',
                  'size_bytes': 2600000000,
                  'size_label': '2.4 GB',
                },
              ],
              'models_dir': '/home/models',
            }),
            200,
          );
        }
        if (req.method == 'GET' && path == '/api/local-models/hardware') {
          return http.Response(
            jsonEncode({
              'uma': true,
              'vram_total_bytes': 34359738368,
              'vram_usable_bytes': 25769803776,
              'ram_total_bytes': 34359738368,
              'ram_available_bytes': 19327352832,
              'vram_label': '32.0 GB',
              'gpu_name': 'Apple M3 Max',
              'gpu_util_percent': 12.5,
              'vram_used_bytes': 4294967296,
            }),
            200,
          );
        }
        if (req.method == 'GET' && path == '/api/local-models/catalog') {
          return http.Response(
            jsonEncode({
              'models': [
                {
                  'id': 'qwen3-4b',
                  'display_name': 'Qwen3 4B',
                  'description': 'Fast general model',
                  'native_context': 131072,
                  'native_context_label': '128K',
                  'recommended': true,
                  'recommended_reason': 'Best fit for this GPU',
                  'downloaded': true,
                  'downloaded_model_id': 'Qwen3-4B-Q4_K_M',
                  'downloaded_quant': 'Q4_K_M',
                  'mtp': false,
                  'vision': true,
                  'needs_engine': false,
                  'min_engine': null,
                  'fits': true,
                  'model_id': 'Qwen3-4B-Q4_K_M',
                  'quant': 'Q4_K_M',
                  'quant_validated': true,
                  'size_bytes': 2600000000,
                  'size_label': '2.4 GB',
                  'variant_count': 3,
                  'quant_reason': 'Recommended build (Q4_K_M)',
                  'start_window': 65536,
                  'start_window_label': '64K',
                  'spilled': false,
                  'fit_summary': 'starts at 64K and grows toward 128K',
                },
                {
                  'id': 'qwen3-72b',
                  'display_name': 'Qwen3 72B',
                  'description': 'Flagship model',
                  'native_context': 131072,
                  'native_context_label': '128K',
                  'recommended': false,
                  'downloaded': false,
                  'fits': false,
                  'size_bytes': 48000000000,
                  'size_label': '44.7 GB',
                  'fit_summary': 'Needs more memory than this machine has',
                  'fit_detail': 'even Q3_K_M exceeds GPU + system memory',
                },
              ],
            }),
            200,
          );
        }
        if (req.method == 'GET' && path == '/api/local-models/jobs') {
          return http.Response(
            jsonEncode({
              'jobs': [
                {
                  'job_id': 'abc123def456',
                  'kind': 'model-download',
                  'target': 'Qwen3 4B (Q4_K_M)',
                  'model_id': 'qwen3-4b',
                  'status': 'running',
                  'phase': 'downloading',
                  'detail': 'Downloading Qwen3 4B',
                  'total_bytes': 1000,
                  'done_bytes': 500,
                  'started_at': 1700000000.0,
                  'error': null,
                  'pause_requested': false,
                  'can_pause': true,
                  'can_resume': false,
                  'percent': 50,
                  'bytes_per_sec': 10485760.0,
                  'eta_seconds': 12,
                },
              ],
            }),
            200,
          );
        }
        if (req.method == 'GET' &&
            path == '/api/local-models/jobs/abc123def456') {
          return http.Response(
            jsonEncode({
              'job_id': 'abc123def456',
              'kind': 'model-download',
              'status': 'paused',
              'can_pause': false,
              'can_resume': true,
              'done_bytes': 500,
              'total_bytes': 1000,
            }),
            200,
          );
        }
        if (req.method == 'GET' && path == '/api/local-models/search') {
          expect(req.url.queryParameters['q'], 'qwen3');
          expect(req.url.queryParameters['limit'], '10');
          return http.Response(
            jsonEncode({
              'hits': [
                {
                  'repo': 'Qwen/Qwen3-0.6B-GGUF',
                  'downloads': 50000,
                  'likes': 420,
                  'updated': '2026-01-01',
                  'gated': false,
                },
              ],
            }),
            200,
          );
        }
        if (req.method == 'GET' && path == '/api/local-models/search/files') {
          expect(req.url.queryParameters['repo'], 'Qwen/Qwen3-0.6B-GGUF');
          return http.Response(
            jsonEncode({
              'files': [
                {
                  'label': 'Q8_0',
                  'paths': ['Qwen3-0.6B-Q8_0.gguf'],
                  'total_bytes': 639446688,
                  'fit': 'fits-gpu',
                },
              ],
            }),
            200,
          );
        }
        if (req.method == 'POST' &&
            path == '/api/local-models/runtime/install') {
          return http.Response(
            jsonEncode({'job_id': 'j-rt', 'backend': 'metal', 'tag': 'b5000'}),
            200,
          );
        }
        if (req.method == 'POST' && path == '/api/local-models/download') {
          return http.Response(
            jsonEncode({'job_id': 'j-dl', 'model_id': 'Qwen3-4B-Q4_K_M'}),
            200,
          );
        }
        if (req.method == 'POST' &&
            path == '/api/local-models/download/pause') {
          return http.Response(jsonEncode({'ok': true, 'paused': true}), 200);
        }
        if (req.method == 'POST' &&
            path == '/api/local-models/download/resume') {
          return http.Response(jsonEncode({'ok': true, 'resumed': true}), 200);
        }
        if (req.method == 'POST' && path == '/api/local-models/quickstart') {
          return http.Response(
            jsonEncode({'job_id': 'j-qs', 'model_id': 'qwen3-4b'}),
            200,
          );
        }
        if (req.method == 'POST' && path == '/api/local-models/server') {
          return http.Response(jsonEncode({'ok': true, 'action': 'stop'}), 200);
        }
        if (req.method == 'POST' && path == '/api/local-models/eject') {
          return http.Response(jsonEncode({'ok': true}), 200);
        }
        if (req.method == 'POST' && path == '/api/local-models/activate') {
          return http.Response(jsonEncode({'job_id': 'j-act'}), 200);
        }
        if (req.method == 'POST' &&
            path == '/api/local-models/download-browsed') {
          return http.Response(
            jsonEncode({'job_id': 'j-hf', 'model_id': 'Qwen3-0.6B-Q8_0'}),
            200,
          );
        }
        if (req.method == 'POST' && path == '/api/local-models/sideload') {
          return http.Response(
            jsonEncode({'ok': true, 'model_id': 'custom-model'}),
            200,
          );
        }
        if (req.method == 'DELETE' &&
            path == '/api/local-models/models/Qwen3-4B-Q4_K_M') {
          return http.Response(jsonEncode({'ok': true}), 200);
        }
        return http.Response(jsonEncode({'detail': 'Not Found'}), 404);
      });

      final api = LocalModelsClient(
        port: 9119,
        token: 'test-session-token',
        client: mockClient,
      );

      final st = await api.status();
      expect(st.enabled, isTrue);
      expect(st.runtimeBackend, 'metal');
      expect(st.activeModelId, 'Qwen3-4B-Q4_K_M');
      expect(st.loadedModels['Qwen3-4B-Q4_K_M'], 'loaded');
      expect(st.models.single.sizeLabel, '2.4 GB');

      final hw = await api.hardware();
      expect(hw.uma, isTrue);
      expect(hw.gpuName, 'Apple M3 Max');
      expect(hw.vramLabel, '32.0 GB');

      final cat = await api.catalog();
      expect(cat, hasLength(2));
      expect(cat[0].fits, isTrue);
      expect(cat[0].recommended, isTrue);
      expect(cat[0].vision, isTrue);
      expect(cat[1].fits, isFalse);
      expect(cat[1].fitDetail, contains('exceeds'));

      final jobs = await api.jobs();
      expect(jobs.single.fraction, 0.5);
      expect(jobs.single.canPause, isTrue);

      final paused = await api.job('abc123def456');
      expect(paused.isPaused, isTrue);
      expect(paused.canResume, isTrue);

      final hits = await api.search('qwen3', limit: 10);
      expect(hits.single.repo, 'Qwen/Qwen3-0.6B-GGUF');
      final files = await api.searchFiles('Qwen/Qwen3-0.6B-GGUF');
      expect(files.single.fit, 'fits-gpu');

      expect((await api.installRuntime(backend: 'metal')).jobId, 'j-rt');
      expect((await api.download('qwen3-4b')).jobId, 'j-dl');
      expect(await api.pauseDownload('j-dl'), isTrue);
      expect(await api.resumeDownload('j-dl'), isTrue);
      expect((await api.quickstart()).jobId, 'j-qs');
      await api.server(start: false);
      await api.eject('Qwen3-4B-Q4_K_M');
      expect((await api.activate('Qwen3-4B-Q4_K_M')).jobId, 'j-act');
      expect(
        (await api.downloadBrowsed('Qwen/Qwen3-0.6B-GGUF', [
          'Qwen3-0.6B-Q8_0.gguf',
        ])).jobId,
        'j-hf',
      );
      expect(await api.sideload('/tmp/custom-model.gguf'), 'custom-model');
      await api.deleteModel('Qwen3-4B-Q4_K_M');

      expect(requests.length, 18);
    });

    test(
      'maps 404 Not Found to LocalModelsApiException.notAvailable',
      () async {
        final api = LocalModelsClient(
          port: 9119,
          token: 'tok',
          client: MockClient(
            (_) async =>
                http.Response(jsonEncode({'detail': 'Not Found'}), 404),
          ),
        );
        await expectLater(
          api.status(),
          throwsA(
            isA<LocalModelsApiException>().having(
              (e) => e.notAvailable,
              'notAvailable',
              isTrue,
            ),
          ),
        );
      },
    );
  });

  group('Controller platform selection & DesktopLocalRuntimePlatform', () {
    test(
      'desktopHermesHealthProbe checks /api/status and Bearer /api/config',
      () async {
        final seen = <String>[];
        final ok = await desktopHermesHealthProbe(
          41234,
          'probe-secret-tok',
          client: MockClient((req) async {
            seen.add('${req.method} ${req.url.path}');
            if (req.url.path == '/api/status') return http.Response('{}', 200);
            if (req.url.path == '/api/config') {
              expect(req.headers['Authorization'], 'Bearer probe-secret-tok');
              return http.Response('{}', 200);
            }
            return http.Response('unexpected', 500);
          }),
        );
        expect(ok, isTrue);
        expect(seen, ['GET /api/status', 'GET /api/config']);

        final badAuth = await desktopHermesHealthProbe(
          41234,
          'wrong-tok',
          client: MockClient((req) async {
            if (req.url.path == '/api/status') return http.Response('{}', 200);
            return http.Response('{"detail":"Unauthorized"}', 401);
          }),
        );
        expect(badAuth, isFalse);
      },
    );

    test(
      'selects MethodChannel on Android and DesktopLocalRuntimePlatform on Windows/Linux',
      () {
        debugDefaultTargetPlatformOverride = TargetPlatform.android;
        addTearDown(() => debugDefaultTargetPlatformOverride = null);
        final androidCtrl = LocalRuntimeController();
        expect(androidCtrl.platform, isA<MethodChannelLocalRuntimePlatform>());
        expect(androidCtrl.desktopService, isNull);
        androidCtrl.dispose();

        debugDefaultTargetPlatformOverride = TargetPlatform.windows;
        final winCtrl = LocalRuntimeController();
        expect(winCtrl.platform, isA<DesktopLocalRuntimePlatform>());
        expect(winCtrl.desktopService, isNotNull);
        winCtrl.dispose();

        debugDefaultTargetPlatformOverride = TargetPlatform.linux;
        final linuxCtrl = LocalRuntimeController();
        expect(linuxCtrl.platform, isA<DesktopLocalRuntimePlatform>());
        linuxCtrl.dispose();
      },
    );

    test(
      'DesktopLocalRuntimePlatform installs, starts, binds connection, stops',
      () async {
        SharedPreferences.setMockInitialValues({});
        final prefs = await SharedPreferences.getInstance();
        final creds = _MemoryCredentials();
        final connManager = ConnectionManager(
          prefs,
          credentialStore: creds,
          nativePushSupported: false,
        );

        final temp = await Directory.systemTemp.createTemp('ares-desk-plat-');
        addTearDown(() => temp.delete(recursive: true));
        final paths = DesktopHermesPaths(
          root: '${temp.path}/local-hermes',
          os: HermesHostOs.macos,
        );
        final fakeServe = _FakeProcess(pid: 8888);

        final platform = DesktopLocalRuntimePlatform(
          resolvePaths: () async => paths,
          observeAppLifecycle: false,
          latestVersion: () async => '0.20.0',
          installerFactory: (p) => HermesInstaller(
            paths: p,
            download: (_, target) => target.writeAsString('#!/bin/bash\n'),
            startProcess: (_, _, {environment, workingDirectory}) async {
              final bin = File(p.binaryCandidates.first);
              await bin.parent.create(recursive: true);
              await bin.writeAsString('#!/bin/sh\n');
              final proc = _FakeProcess();
              proc.completeExit(0);
              return proc;
            },
            runProcess: (_, args, {environment, workingDirectory}) async {
              if (args.contains('--version')) {
                return ProcessResult(0, 0, 'Hermes Agent v0.19.0\n', '');
              }
              return ProcessResult(0, 0, '--isolated', '');
            },
          ),
          supervisorFactory: (os) => HermesServeSupervisor(
            os: os,
            pickPort: () async => 42222,
            mintToken: () => 'desktop-secret-token',
            healthInterval: const Duration(milliseconds: 5),
            startProcess: (_, _, {environment, workingDirectory}) async =>
                fakeServe,
            healthCheck: (_, _) async => true,
          ),
        );
        addTearDown(platform.dispose);

        final ctrl = LocalRuntimeController(
          platform: platform,
          healthProbe: (port, token) async =>
              port == 42222 && token == 'desktop-secret-token',
        );
        addTearDown(ctrl.dispose);

        await ctrl.refresh();
        expect(ctrl.isSupported, isTrue);
        expect(ctrl.capabilities.desktopHost, isTrue);
        expect(platform.snapshot.phase, DesktopHermesInstallPhase.notInstalled);

        final installRes = await platform.install();
        expect(installRes.ok, isTrue);
        await platform.refreshInstall(lookUpLatestHermes: true);
        expect(platform.snapshot.version, '0.19.0');
        expect(platform.snapshot.updateAvailable, isTrue);

        final saved = await ctrl.ensureRunningAndBind(
          connManager,
          label: 'This computer (Local Hermes)',
        );
        expect(saved, isNotNull);
        expect(saved!.isLocalDevice, isTrue);
        expect(saved.port, 42222);
        expect(saved.deploymentToken, 'desktop-secret-token');
        expect(platform.localModels, isNotNull);
        expect(File(paths.pidFile).readAsStringSync().trim(), '8888');

        await ctrl.stopRuntime();
        expect(ctrl.isRunning, isFalse);
        expect(platform.localModels, isNull);
        expect(File(paths.pidFile).existsSync(), isFalse);
      },
    );
  });

  group('fast in-place update (hermes update)', () {
    /// A platform whose installer fakes both the official installer and
    /// `hermes update`; [updateExit] is the latter's exit code.
    Future<
      ({
        DesktopLocalRuntimePlatform platform,
        LocalRuntimeController ctrl,
        ConnectionManager connManager,
        _FakeProcess serve,
        List<List<String>> runs,
        DesktopHermesPaths paths,
      })
    >
    harness({required int updateExit}) async {
      SharedPreferences.setMockInitialValues({});
      final prefs = await SharedPreferences.getInstance();
      final connManager = ConnectionManager(
        prefs,
        credentialStore: _MemoryCredentials(),
        nativePushSupported: false,
      );
      final temp = await Directory.systemTemp.createTemp('ares-fast-upd-');
      addTearDown(() => temp.delete(recursive: true));
      final paths = DesktopHermesPaths(
        root: '${temp.path}/local-hermes',
        os: HermesHostOs.macos,
      );
      final serve = _FakeProcess(pid: 9191);
      final runs = <List<String>>[];
      var version = '0.23.6';
      final platform = DesktopLocalRuntimePlatform(
        resolvePaths: () async => paths,
        observeAppLifecycle: false,
        latestVersion: () async => '1.0.0',
        installerFactory: (p) => HermesInstaller(
          paths: p,
          download: (_, target) => target.writeAsString('#!/bin/bash\n'),
          startProcess: (exe, args, {environment, workingDirectory}) async {
            runs.add([exe, ...args]);
            expect(environment?['HERMES_HOME'], p.homeDir);
            final proc = _FakeProcess();
            if (args.isNotEmpty && args.first == 'update') {
              if (updateExit == 0) version = '1.0.0';
              proc.emitStdout('✓ Update complete!\n');
              proc.completeExit(updateExit);
              return proc;
            }
            final bin = File(p.binaryCandidates.first);
            await bin.parent.create(recursive: true);
            await bin.writeAsString('#!/bin/sh\n');
            version = runs.length == 1 ? '0.23.6' : '1.0.0';
            proc.completeExit(0);
            return proc;
          },
          runProcess: (_, args, {environment, workingDirectory}) async {
            if (args.contains('--version')) {
              return ProcessResult(0, 0, 'Hermes Agent v$version\n', '');
            }
            return ProcessResult(0, 0, '--isolated', '');
          },
        ),
        supervisorFactory: (os) => HermesServeSupervisor(
          os: os,
          pickPort: () async => 43333,
          mintToken: () => 'fast-update-token',
          healthInterval: const Duration(milliseconds: 5),
          startProcess: (_, _, {environment, workingDirectory}) async => serve,
          healthCheck: (_, _) async => true,
        ),
      );
      addTearDown(platform.dispose);
      final ctrl = LocalRuntimeController(
        platform: platform,
        healthProbe: (port, token) async => true,
      );
      addTearDown(ctrl.dispose);
      await ctrl.refresh();
      expect((await platform.install()).ok, isTrue);
      await ctrl.ensureRunningAndBind(connManager, label: 'This computer');
      expect(ctrl.isRunning, isTrue);
      return (
        platform: platform,
        ctrl: ctrl,
        connManager: connManager,
        serve: serve,
        runs: runs,
        paths: paths,
      );
    }

    test('updates with hermes update while the server keeps running, then '
        'asks for a restart', () async {
      final h = await harness(updateExit: 0);
      final res = await h.platform.install();
      expect(res.ok, isTrue);
      // The second run was `hermes update`, not the installer script.
      expect(h.runs, hasLength(2));
      expect(h.runs.last.first, h.paths.binaryCandidates.first);
      expect(h.runs.last.sublist(1), h.paths.updateArguments);
      // The server was never stopped and still answers on the old code.
      expect(h.serve.signals, isEmpty);
      expect(h.ctrl.isRunning, isTrue);
      expect(h.platform.snapshot.version, '1.0.0');
      expect(h.platform.snapshot.restartPending, isTrue);
      expect(h.platform.installLog, contains('✓ Update complete!'));
      // A restart (stop, start) clears it.
      await h.ctrl.stopRuntime();
      expect(h.platform.snapshot.restartPending, isFalse);
    });

    test('a failed hermes update falls back to the full installer', () async {
      final h = await harness(updateExit: 1);
      final res = await h.platform.install();
      expect(res.ok, isTrue);
      // update, then the installer script with the server stopped.
      expect(h.runs, hasLength(3));
      expect(h.runs[1].sublist(1), h.paths.updateArguments);
      expect(h.runs[2].first, '/bin/bash');
      expect(h.serve.signals, isNotEmpty);
      expect(h.platform.snapshot.version, '1.0.0');
      expect(h.platform.snapshot.restartPending, isFalse);
      expect(
        h.platform.installLog,
        contains('Falling back to the full Hermes installer.'),
      );
    });

    test('updating a stopped server needs no restart', () async {
      final h = await harness(updateExit: 0);
      await h.ctrl.stopRuntime();
      final res = await h.platform.install();
      expect(res.ok, isTrue);
      expect(h.platform.snapshot.version, '1.0.0');
      expect(h.platform.snapshot.restartPending, isFalse);
    });
  });
}
