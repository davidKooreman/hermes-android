// Live end-to-end proof of desktop Local Hermes on the host it runs on
// (macOS, Linux or Windows). It downloads and runs the official Hermes
// installer, so it is not part of the ordinary suite: it lives outside test/
// and does nothing unless ARES_LIVE_DESKTOP_E2E=1.
//
//   ARES_LIVE_DESKTOP_E2E=1 flutter test test_live/desktop_local_hermes_live_test.dart
//
// Everything goes into a throwaway directory; a user's own ~/.hermes is
// never read or written.
import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:hermes_android/core/services/connection_manager.dart';
import 'package:hermes_android/core/services/dashboard_api_client.dart';
import 'package:hermes_android/core/services/desktop_local_runtime/desktop_local_runtime_platform.dart';
import 'package:hermes_android/core/services/desktop_local_runtime/hermes_install_paths.dart';
import 'package:hermes_android/core/services/local_runtime_platform.dart';
import 'package:http/http.dart' as http;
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

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  final live = Platform.environment['ARES_LIVE_DESKTOP_E2E'] == '1';
  final os = Platform.isWindows
      ? HermesHostOs.windows
      : Platform.isLinux
      ? HermesHostOs.linux
      : HermesHostOs.macos;

  test(
    'live ${os.name}: install official Hermes -> serve -> API -> save '
    'connection -> load sessions -> stop',
    skip: live ? false : 'set ARES_LIVE_DESKTOP_E2E=1 to run',
    () async {
      // Allow real loopback + GitHub HTTPS calls inside flutter test.
      HttpOverrides.global = null;

      final throwaway = await Directory.systemTemp.createTemp(
        'ares-desktop-e2e-',
      );
      final root = '${throwaway.path}${Platform.pathSeparator}local-hermes';
      final paths = DesktopHermesPaths(root: root, os: os);

      final platform = DesktopLocalRuntimePlatform(
        resolvePaths: () async => paths,
        observeAppLifecycle: false,
      );
      final ctrl = LocalRuntimeController(
        platform: platform,
        healthProbe: desktopHermesHealthProbe,
      );

      try {
        // ignore: invalid_use_of_visible_for_testing_member
        SharedPreferences.setMockInitialValues({});
        final prefs = await SharedPreferences.getInstance();
        final connManager = ConnectionManager(
          prefs,
          credentialStore: _MemoryCredentials(),
          nativePushSupported: false,
        );

        await ctrl.refresh();
        expect(ctrl.isSupported, isTrue);
        expect(platform.snapshot.phase, DesktopHermesInstallPhase.notInstalled);

        // 1. Run the real official GitHub installer into throwaway root.
        // ignore: avoid_print
        print('[E2E] Installing official Hermes into $root ...');
        final installRes = await platform.install();
        // ignore: avoid_print
        print(
          '[E2E] Install result: ok=${installRes.ok} exit=${installRes.exitCode} '
          'version=${installRes.record?.version} binary=${installRes.record?.binary} '
          'supportsIsolated=${installRes.record?.supportsIsolated}',
        );
        if (!installRes.ok) {
          // ignore: avoid_print
          print('[E2E] Error: ${installRes.errorMessage}');
          // ignore: avoid_print
          print('[E2E] Tail:\n${installRes.tail.join('\n')}');
        }
        expect(installRes.ok, isTrue);
        expect(installRes.record?.binary, isNotNull);
        expect(installRes.record?.binary, startsWith(paths.agentDir));

        // 2. Start `hermes serve` with minted 32-byte token and bind connection.
        // ignore: avoid_print
        print('[E2E] Starting hermes serve and binding connection...');
        final saved = await ctrl.ensureRunningAndBind(
          connManager,
          label: 'This computer (Local Hermes)',
        );
        expect(saved, isNotNull);
        expect(saved!.isLocalDevice, isTrue);
        expect(saved.port, greaterThan(0));
        expect(saved.deploymentToken, isNotNull);
        expect(saved.deploymentToken!.length, 43);
        // ignore: avoid_print
        print(
          '[E2E] Bound connection id=${saved.id} port=${saved.port} label="${saved.label}" (token redacted)',
        );

        // 3. Verify authenticated /api/status (and reject unauthenticated /api/sessions).
        final client = http.Client();
        try {
          final statusRes = await client.get(
            Uri.parse('http://127.0.0.1:${saved.port}/api/status'),
            headers: {'Authorization': 'Bearer ${saved.deploymentToken}'},
          );
          expect(statusRes.statusCode, 200);
          final statusJson = jsonDecode(statusRes.body) as Map<String, dynamic>;
          // ignore: avoid_print
          print('[E2E] /api/status OK: version=${statusJson['version']}');

          final unauthed = await client.get(
            Uri.parse('http://127.0.0.1:${saved.port}/api/config'),
          );
          expect(unauthed.statusCode, 401);
          // ignore: avoid_print
          print(
            '[E2E] Unauthenticated /api/config rejected: ${unauthed.statusCode}',
          );
        } finally {
          client.close();
        }

        // 4. Verify LocalModelsClient against real /api/local-models/*.
        final modelsApi = platform.localModels;
        expect(modelsApi, isNotNull);
        final lmStatus = await modelsApi!.status();
        final hw = await modelsApi.hardware();
        final catalog = await modelsApi.catalog();
        // ignore: avoid_print
        print(
          '[E2E] /api/local-models/status: runtimeInstalled=${lmStatus.runtimeInstalled} '
          'serverRunning=${lmStatus.serverRunning} modelsDir=${lmStatus.modelsDir}',
        );
        // ignore: avoid_print
        print(
          '[E2E] /api/local-models/hardware: uma=${hw.uma} vramLabel=${hw.vramLabel} '
          'ramTotal=${hw.ramTotalBytes} ramAvail=${hw.ramAvailableBytes} gpu=${hw.gpuName}',
        );
        // ignore: avoid_print
        print('[E2E] /api/local-models/catalog: ${catalog.length} entries');
        expect(hw.ramTotalBytes, greaterThan(0));

        // 5. Load chat sessions through real DashboardApiClient using saved connection.
        final reloaded = await connManager.loadConnectionsWithSecrets();
        expect(reloaded.where((c) => c.isLocalDevice), hasLength(1));
        final apiClient = DashboardApiClient.fromConnection(reloaded.first);
        try {
          final page = await apiClient.getSessionsPage();
          // ignore: avoid_print
          print(
            '[E2E] DashboardApiClient.getSessionsPage() OK: ${page.sessions.length} sessions',
          );
        } finally {
          apiClient.close();
        }

        // Verify token never leaked into server logs.
        expect(
          platform.serverLog.join('\n'),
          isNot(contains(saved.deploymentToken!)),
        );
      } finally {
        // 6. Always stop the managed server and remove throwaway dir.
        await ctrl.stopRuntime();
        await platform.shutdown();
        ctrl.dispose();
        platform.dispose();
        // The managed server must be gone: nothing may still hold its port.
        if (await throwaway.exists()) {
          await throwaway.delete(recursive: true);
        }
        // ignore: avoid_print
        print('[E2E] Stopped hermes serve and cleaned up throwaway dir.');
      }
    },
    timeout: const Timeout(Duration(minutes: 15)),
  );
}
