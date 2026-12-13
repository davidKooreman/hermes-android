// Widget tests for desktop Local Hermes UI, Connect screen, and Settings card:
// - Every Hermes section state (checking, notInstalled, installing, failed,
//   installed + update available, running)
// - Local models section (hardware, engine install, server start/stop, active
//   job progress + pause/resume, catalog fit/too-big/download/activate/eject/
//   delete, custom staged model, HF search -> files -> download-browsed, GGUF
//   sideload, 404 unavailable fallback)
// - Connect screen: desktop option, Mac App Store loopback probe (no installer),
//   Android unchanged
// - Settings page: desktop card without Android background toggle; absent on
//   Mac App Store config
import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:hermes_android/core/l10n/l10n.dart';
import 'package:hermes_android/core/services/connection_manager.dart';
import 'package:hermes_android/core/services/desktop_local_runtime/desktop_local_runtime_platform.dart';
import 'package:hermes_android/core/services/desktop_local_runtime/hermes_installer.dart';
import 'package:hermes_android/core/services/desktop_local_runtime/hermes_serve_supervisor.dart';
import 'package:hermes_android/core/services/desktop_local_runtime/local_models_client.dart';
import 'package:hermes_android/core/services/hermes_sign_in.dart';
import 'package:hermes_android/core/services/local_runtime_platform.dart';
import 'package:hermes_android/core/settings/settings_browser.dart';
import 'package:hermes_android/nextgen/data/nextgen_gateway.dart';
import 'package:hermes_android/nextgen/nextgen_preferences.dart';
import 'package:hermes_android/nextgen/theme/nextgen_theme.dart';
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

class _FakeLocalModelsApi implements LocalModelsApi {
  _FakeLocalModelsApi({
    this.throwNotAvailable = false,
    LocalModelsStatus? status,
    LocalHardware? hardware,
    List<LocalCatalogEntry>? catalog,
    List<LocalModelJob>? jobs,
  }) : currentStatus =
           status ??
           const LocalModelsStatus(
             enabled: true,
             runtimeInstalled: true,
             runtimeBackend: 'metal',
             serverRunning: true,
             activeModelId: 'Qwen3-4B-Q4_K_M',
             loadedModels: {'Qwen3-4B-Q4_K_M': 'loaded'},
             models: [
               StagedLocalModel(
                 id: 'Qwen3-4B-Q4_K_M',
                 sizeBytes: 2600000000,
                 sizeLabel: '2.4 GB',
               ),
               StagedLocalModel(
                 id: 'my-sideloaded-model',
                 sizeBytes: 500000000,
                 sizeLabel: '0.5 GB',
               ),
             ],
           ),
       currentHardware =
           hardware ??
           const LocalHardware(
             uma: true,
             vramTotalBytes: 34359738368,
             vramUsableBytes: 25769803776,
             ramTotalBytes: 34359738368,
             ramAvailableBytes: 18000000000,
             vramLabel: '32.0 GB',
             gpuName: 'Apple M3 Pro',
           ),
       currentCatalog =
           catalog ??
           const [
             LocalCatalogEntry(
               id: 'qwen3-4b',
               displayName: 'Qwen3 4B',
               description: 'Fast all-rounder',
               nativeContext: 131072,
               nativeContextLabel: '128K',
               recommended: true,
               downloaded: true,
               downloadedModelId: 'Qwen3-4B-Q4_K_M',
               downloadedQuant: 'Q4_K_M',
               fits: true,
               sizeLabel: '2.4 GB',
               fitSummary: 'runs at its full 128K context',
             ),
             LocalCatalogEntry(
               id: 'qwen3-8b',
               displayName: 'Qwen3 8B',
               description: 'Capable coder',
               nativeContext: 131072,
               nativeContextLabel: '128K',
               downloaded: false,
               fits: true,
               quant: 'Q4_K_M',
               sizeLabel: '4.9 GB',
               fitSummary: 'starts at 64K and grows toward 128K',
             ),
             LocalCatalogEntry(
               id: 'qwen3-72b',
               displayName: 'Qwen3 72B',
               description: 'Huge flagship',
               downloaded: false,
               fits: false,
               sizeLabel: '44.7 GB',
               fitSummary: 'Needs more memory than this machine has',
               fitDetail: 'exceeds GPU + system memory',
             ),
           ],
       currentJobs = jobs ?? const [];

  bool throwNotAvailable;
  LocalModelsStatus currentStatus;
  LocalHardware currentHardware;
  List<LocalCatalogEntry> currentCatalog;
  List<LocalModelJob> currentJobs;
  final calls = <String>[];

  @override
  Future<LocalModelsStatus> status() async {
    if (throwNotAvailable) throw LocalModelsApiException(404, 'Not Found');
    return currentStatus;
  }

  @override
  Future<LocalHardware> hardware() async {
    if (throwNotAvailable) throw LocalModelsApiException(404, 'Not Found');
    return currentHardware;
  }

  @override
  Future<List<LocalCatalogEntry>> catalog() async {
    if (throwNotAvailable) throw LocalModelsApiException(404, 'Not Found');
    return currentCatalog;
  }

  @override
  Future<List<LocalModelJob>> jobs() async {
    if (throwNotAvailable) throw LocalModelsApiException(404, 'Not Found');
    return currentJobs;
  }

  @override
  Future<LocalModelJob> job(String jobId) async =>
      currentJobs.firstWhere((j) => j.jobId == jobId);

  @override
  Future<List<HfModelHit>> search(String query, {int limit = 20}) async {
    calls.add('search:$query');
    return const [
      HfModelHit(repo: 'Qwen/Qwen3-0.6B-GGUF', downloads: 99000, likes: 300),
    ];
  }

  @override
  Future<List<HfFileGroup>> searchFiles(String repo) async {
    calls.add('searchFiles:$repo');
    return const [
      HfFileGroup(
        label: 'Q8_0',
        paths: ['Qwen3-0.6B-Q8_0.gguf'],
        totalBytes: 639446688,
        fit: 'fits-gpu',
      ),
    ];
  }

  @override
  Future<LocalJobStart> installRuntime({String? backend}) async {
    calls.add('installRuntime');
    return const LocalJobStart(jobId: 'rt-1');
  }

  @override
  Future<LocalJobStart> download(String modelId) async {
    calls.add('download:$modelId');
    return LocalJobStart(jobId: 'dl-1', modelId: modelId);
  }

  @override
  Future<bool> pauseDownload(String jobId) async {
    calls.add('pause:$jobId');
    return true;
  }

  @override
  Future<bool> resumeDownload(String jobId) async {
    calls.add('resume:$jobId');
    return true;
  }

  @override
  Future<LocalJobStart> quickstart({String? modelId}) async {
    calls.add('quickstart');
    return const LocalJobStart(jobId: 'qs-1');
  }

  @override
  Future<void> server({required bool start}) async {
    calls.add('server:${start ? 'start' : 'stop'}');
    currentStatus = LocalModelsStatus(
      enabled: currentStatus.enabled,
      runtimeInstalled: currentStatus.runtimeInstalled,
      runtimeBackend: currentStatus.runtimeBackend,
      serverRunning: start,
      activeModelId: currentStatus.activeModelId,
      loadedModels: currentStatus.loadedModels,
      models: currentStatus.models,
    );
  }

  @override
  Future<void> eject(String modelId) async {
    calls.add('eject:$modelId');
  }

  @override
  Future<LocalJobStart> activate(String modelId) async {
    calls.add('activate:$modelId');
    return LocalJobStart(jobId: 'act-1', modelId: modelId);
  }

  @override
  Future<LocalJobStart> downloadBrowsed(String repo, List<String> paths) async {
    calls.add('downloadBrowsed:$repo:${paths.join(',')}');
    return const LocalJobStart(jobId: 'hf-1', modelId: 'Qwen3-0.6B-Q8_0');
  }

  @override
  Future<String?> sideload(String path) async {
    calls.add('sideload:$path');
    return 'imported-model';
  }

  @override
  Future<void> deleteModel(String modelId) async {
    calls.add('delete:$modelId');
  }
}

/// Hermes as it really behaves: each download POST starts a running job.
class _JobMakingApi extends _FakeLocalModelsApi {
  var _next = 0;

  @override
  Future<LocalJobStart> download(String modelId) async {
    calls.add('download:$modelId');
    final id = 'dl-${++_next}';
    currentJobs = [
      ...currentJobs,
      LocalModelJob(
        jobId: id,
        kind: 'model-download',
        target: '$modelId (Q4_K_M)',
        modelId: modelId,
        status: 'running',
        phase: 'downloading',
        detail: 'Downloading $modelId',
        totalBytes: 1000,
        doneBytes: 100,
        percent: 10,
        canPause: true,
      ),
    ];
    return LocalJobStart(jobId: id, modelId: modelId);
  }

  @override
  Future<bool> pauseDownload(String jobId) async {
    calls.add('pause:$jobId');
    currentJobs = [
      for (final j in currentJobs)
        j.jobId == jobId
            ? LocalModelJob(
                jobId: j.jobId,
                kind: j.kind,
                target: j.target,
                modelId: j.modelId,
                status: 'paused',
                phase: j.phase,
                totalBytes: j.totalBytes,
                doneBytes: j.doneBytes,
                canResume: true,
              )
            : j,
    ];
    return true;
  }
}

class _FakeDesktopPlatform extends ChangeNotifier
    implements LocalRuntimePlatform, DesktopLocalHermesService {
  _FakeDesktopPlatform({
    required DesktopLocalHermesSnapshot initialSnapshot,
    this.modelsApi,
    List<String>? installLog,
    List<String>? serverLog,
  }) : _snapshot = initialSnapshot,
       _installLog = List.of(installLog ?? const []),
       _serverLog = List.of(serverLog ?? const []);

  DesktopLocalHermesSnapshot _snapshot;
  final _FakeLocalModelsApi? modelsApi;
  final List<String> _installLog;
  final List<String> _serverLog;
  final _events = StreamController<LocalRuntimeStatus>.broadcast();
  int installCalls = 0;
  int cancelCalls = 0;
  int startCalls = 0;
  int stopCalls = 0;

  @override
  DesktopLocalHermesSnapshot get snapshot => _snapshot;
  @override
  List<String> get installLog => List.unmodifiable(_installLog);
  @override
  List<String> get serverLog => List.unmodifiable(_serverLog);
  @override
  LocalModelsApi? get localModels => _snapshot.serve.running ? modelsApi : null;

  void updateSnapshot(DesktopLocalHermesSnapshot next) {
    _snapshot = next;
    notifyListeners();
    _events.add(_statusNow());
  }

  LocalRuntimeStatus _statusNow() => LocalRuntimeStatus(
    supported: true,
    runtimeState: _snapshot.serve.running ? 'running' : 'stopped',
    running: _snapshot.serve.running,
    port: _snapshot.serve.running ? _snapshot.serve.port : 0,
    modelInstalled: _snapshot.installed,
    localModelLoaded: true,
    generation: _snapshot.serve.generation,
  );

  @override
  Future<void> refreshInstall({bool lookUpLatestHermes = false}) async {}

  @override
  Future<HermesInstallResult> install() async {
    installCalls++;
    return const HermesInstallResult(ok: true, exitCode: 0);
  }

  @override
  Future<void> cancelInstall() async {
    cancelCalls++;
  }

  @override
  Future<LocalRuntimeCapabilities> getCapabilities() async =>
      const LocalRuntimeCapabilities(
        supported: true,
        buildEnabled: true,
        desktopHost: true,
        basicChatTextOnly: false,
        singlePinnedModelOnly: false,
        storageSufficient: true,
        memorySufficient: true,
      );

  @override
  Future<LocalRuntimeStatus> getStatus() async => _statusNow();

  @override
  Stream<LocalRuntimeStatus> statusStream() => _events.stream;

  @override
  Future<LocalRuntimeStartResult> startRuntime({String? modelId}) async {
    startCalls++;
    updateSnapshot(
      _snapshot.copyWith(
        serve: const HermesServeStatus(
          state: HermesServeState.running,
          port: 43210,
          generation: 1,
        ),
      ),
    );
    return const LocalRuntimeStartResult(
      ok: true,
      port: 43210,
      token: 'desk-tok',
      generation: 1,
    );
  }

  @override
  Future<void> stopRuntime() async {
    stopCalls++;
    updateSnapshot(_snapshot.copyWith(serve: HermesServeStatus.stopped));
  }

  @override
  Future<Map<String, Object?>> selectModel({String? modelId}) async => const {};
  @override
  Future<Map<String, Object?>> startDownload({String? modelId}) async =>
      const {};
  @override
  Future<LocalRuntimeStatus> pauseDownload() async => _statusNow();
  @override
  Future<LocalRuntimeStatus> cancelDownload() async => _statusNow();
  @override
  Future<bool> deleteModel({String? modelId}) async => true;

  @override
  void dispose() {
    unawaited(_events.close());
    super.dispose();
  }
}

class _UnsupportedPlatform implements LocalRuntimePlatform {
  @override
  Future<LocalRuntimeCapabilities> getCapabilities() async =>
      LocalRuntimeCapabilities.unsupported;
  @override
  Future<LocalRuntimeStatus> getStatus() async => LocalRuntimeStatus.initial;
  @override
  Stream<LocalRuntimeStatus> statusStream() => const Stream.empty();
  @override
  Future<Map<String, Object?>> selectModel({String? modelId}) async => const {};
  @override
  Future<Map<String, Object?>> startDownload({String? modelId}) async =>
      const {};
  @override
  Future<LocalRuntimeStatus> pauseDownload() async =>
      LocalRuntimeStatus.initial;
  @override
  Future<LocalRuntimeStatus> cancelDownload() async =>
      LocalRuntimeStatus.initial;
  @override
  Future<bool> deleteModel({String? modelId}) async => false;
  @override
  Future<LocalRuntimeStartResult> startRuntime({String? modelId}) async =>
      const LocalRuntimeStartResult(ok: false);
  @override
  Future<void> stopRuntime() async {}
}

Widget _wrap(Widget child) => MaterialApp(
  localizationsDelegates: AppLocalizations.localizationsDelegates,
  supportedLocales: AppLocalizations.supportedLocales,
  theme: nextGenTheme(Brightness.dark, NextGenLook.instance),
  home: child,
);

Future<ConnectionManager> _connManager() async {
  SharedPreferences.setMockInitialValues({});
  return ConnectionManager(
    await SharedPreferences.getInstance(),
    credentialStore: _MemoryCredentials(),
    nativePushSupported: false,
  );
}

class _IdleGateway extends NextGenGateway {
  _IdleGateway(super.connection);
  @override
  void start() {}
}

void main() {
  group('Desktop Local Hermes screen states', () {
    testWidgets('not installed -> install button invokes installer', (
      tester,
    ) async {
      final cm = await _connManager();
      final platform = _FakeDesktopPlatform(
        initialSnapshot: const DesktopLocalHermesSnapshot(
          phase: DesktopHermesInstallPhase.notInstalled,
        ),
      );
      final ctrl = LocalRuntimeController(
        platform: platform,
        healthProbe: (_, _) async => true,
      );
      addTearDown(ctrl.dispose);

      await tester.pumpWidget(
        _wrap(
          NgLocalRuntimeScreen(
            connManager: cm,
            controller: ctrl,
            onConnected: (_) {},
          ),
        ),
      );
      await tester.pumpAndSettle();

      expect(
        find.byKey(const ValueKey('ng-desktop-install-btn')),
        findsOneWidget,
      );
      expect(
        find.byKey(const ValueKey('ng-desktop-models-stopped-hint')),
        findsOneWidget,
      );
      await tester.tap(find.byKey(const ValueKey('ng-desktop-install-btn')));
      await tester.pump();
      expect(platform.installCalls, 1);
    });

    testWidgets('installing shows live log line, cancel, and log sheet', (
      tester,
    ) async {
      final cm = await _connManager();
      final platform = _FakeDesktopPlatform(
        initialSnapshot: const DesktopLocalHermesSnapshot(
          phase: DesktopHermesInstallPhase.installing,
        ),
        installLog: ['Downloading install.sh', 'Installing dependencies...'],
      );
      final ctrl = LocalRuntimeController(
        platform: platform,
        healthProbe: (_, _) async => true,
      );
      addTearDown(ctrl.dispose);

      await tester.pumpWidget(
        _wrap(
          NgLocalRuntimeScreen(
            connManager: cm,
            controller: ctrl,
            onConnected: (_) {},
          ),
        ),
      );
      await tester.pump();
      await tester.pump();

      expect(find.text('Installing dependencies...'), findsOneWidget);
      // The bar names the step and shows a percentage; the game waits below.
      final bar = find.byKey(const ValueKey('ng-desktop-install-bar'));
      expect(
        find.descendant(of: bar, matching: find.text('Installing Hermes…')),
        findsOneWidget,
      );
      expect(
        find.descendant(of: bar, matching: find.textContaining('%')),
        findsOneWidget,
      );
      expect(find.byType(LinearProgressIndicator), findsNothing);
      expect(
        find.byKey(const ValueKey('ng-desktop-install-game')),
        findsOneWidget,
      );
      await tester.tap(
        find.byKey(const ValueKey('ng-desktop-cancel-install-btn')),
      );
      expect(platform.cancelCalls, 1);

      await tester.tap(find.byKey(const ValueKey('ng-desktop-view-log-btn')));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 300));
      expect(find.text('Local Hermes logs'), findsOneWidget);
    });

    testWidgets('failed install shows exit code, tail, and retry', (
      tester,
    ) async {
      final cm = await _connManager();
      final platform = _FakeDesktopPlatform(
        initialSnapshot: const DesktopLocalHermesSnapshot(
          phase: DesktopHermesInstallPhase.failed,
          installExitCode: 2,
          installError: 'The Hermes installer failed (exit code 2).',
          installTail: ['fatal: git missing'],
        ),
      );
      final ctrl = LocalRuntimeController(
        platform: platform,
        healthProbe: (_, _) async => true,
      );
      addTearDown(ctrl.dispose);

      await tester.pumpWidget(
        _wrap(
          NgLocalRuntimeScreen(
            connManager: cm,
            controller: ctrl,
            onConnected: (_) {},
          ),
        ),
      );
      await tester.pumpAndSettle();

      expect(find.text('Installation failed (exit code 2)'), findsOneWidget);
      expect(find.textContaining('fatal: git missing'), findsOneWidget);
      await tester.tap(
        find.byKey(const ValueKey('ng-desktop-retry-install-btn')),
      );
      expect(platform.installCalls, 1);
    });

    testWidgets('an update staged under a running server offers Restart to '
        'update, which restarts and refreshes the local account in place', (
      tester,
    ) async {
      final cm = await _connManager();
      await cm.saveLocalDeviceConnection(
        port: 1111,
        sessionToken: 'old-token',
        label: 'This computer (Local Hermes)',
      );
      final platform = _FakeDesktopPlatform(
        initialSnapshot: const DesktopLocalHermesSnapshot(
          phase: DesktopHermesInstallPhase.installed,
          version: '1.0.0',
          latestVersion: '1.0.0',
          restartPending: true,
          serve: HermesServeStatus(
            state: HermesServeState.running,
            port: 1111,
            generation: 1,
          ),
        ),
      );
      final ctrl = LocalRuntimeController(
        platform: platform,
        healthProbe: (_, _) async => true,
      );
      addTearDown(ctrl.dispose);
      SavedConnection? connected;
      await tester.pumpWidget(
        _wrap(
          NgLocalRuntimeScreen(
            connManager: cm,
            controller: ctrl,
            onConnected: (saved) => connected = saved,
          ),
        ),
      );
      await tester.pumpAndSettle();

      expect(
        find.text(
          'Hermes 1.0.0 is ready. Restart to finish updating; it takes a few '
          'seconds.',
        ),
        findsOneWidget,
      );
      // The update-available pill gives way to the restart.
      expect(find.textContaining('Update available'), findsNothing);
      final restart = find.byKey(
        const ValueKey('ng-desktop-restart-update-btn'),
      );
      await tester.ensureVisible(restart);
      await tester.tap(restart);
      await tester.pumpAndSettle();

      expect(platform.stopCalls, 1);
      expect(platform.startCalls, 1);
      // The saved account follows the new port and token; the screen does
      // not switch the user to it.
      final local = cm.getConnections().singleWhere((c) => c.isLocalDevice);
      expect(local.port, 43210);
      expect(connected, isNull);
    });

    testWidgets('installed shows update badge and Use this computer binds', (
      tester,
    ) async {
      final cm = await _connManager();
      final platform = _FakeDesktopPlatform(
        initialSnapshot: const DesktopLocalHermesSnapshot(
          phase: DesktopHermesInstallPhase.installed,
          version: '0.18.0',
          latestVersion: '0.19.0',
        ),
      );
      final ctrl = LocalRuntimeController(
        platform: platform,
        healthProbe: (_, _) async => true,
      );
      addTearDown(ctrl.dispose);

      SavedConnection? connected;
      await tester.pumpWidget(
        _wrap(
          NgLocalRuntimeScreen(
            connManager: cm,
            controller: ctrl,
            onConnected: (saved) => connected = saved,
          ),
        ),
      );
      await tester.pumpAndSettle();

      expect(find.text('Installed (v0.18.0)'), findsOneWidget);
      expect(find.text('Update available (v0.19.0)'), findsOneWidget);

      await tester.tap(
        find.byKey(const ValueKey('ng-desktop-use-computer-btn')),
      );
      await tester.pumpAndSettle();

      expect(connected, isNotNull);
      expect(connected!.isLocalDevice, isTrue);
      expect(connected!.label, 'This computer (Local Hermes)');
      expect(connected!.port, 43210);
    });

    testWidgets(
      'running renders hardware, jobs, catalog, HF search, and sideload',
      (tester) async {
        tester.view.physicalSize = const Size(1000, 1400);
        tester.view.devicePixelRatio = 1.0;
        addTearDown(tester.view.resetPhysicalSize);

        final cm = await _connManager();
        final api = _FakeLocalModelsApi(
          jobs: const [
            LocalModelJob(
              jobId: 'job-1',
              kind: 'model-download',
              target: 'Qwen3 8B (Q4_K_M)',
              status: 'running',
              phase: 'downloading',
              detail: 'Downloading Qwen3 8B',
              totalBytes: 1000,
              doneBytes: 400,
              percent: 40,
              canPause: true,
            ),
          ],
        );
        final platform = _FakeDesktopPlatform(
          initialSnapshot: const DesktopLocalHermesSnapshot(
            phase: DesktopHermesInstallPhase.installed,
            version: '0.19.0',
            serve: HermesServeStatus(
              state: HermesServeState.running,
              port: 43210,
              generation: 1,
            ),
          ),
          modelsApi: api,
        );
        final ctrl = LocalRuntimeController(
          platform: platform,
          healthProbe: (_, _) async => true,
        );
        addTearDown(ctrl.dispose);

        await tester.pumpWidget(
          _wrap(
            NgLocalRuntimeScreen(
              connManager: cm,
              controller: ctrl,
              onConnected: (_) {},
              pickDesktopGguf: () async => '/Users/test/custom.gguf',
            ),
          ),
        );
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 50));

        // Hardware + server toggle
        expect(find.text('Apple M3 Pro'), findsOneWidget);
        expect(find.text('Unified memory: 32.0 GB'), findsOneWidget);
        await tester.tap(
          find.byKey(const ValueKey('ng-desktop-model-server-stop-btn')),
        );
        await tester.pump();
        expect(api.calls, contains('server:stop'));

        // Active job pause
        await tester.tap(
          find.byKey(const ValueKey('ng-desktop-job-pause-job-1')),
        );
        await tester.pump();
        expect(api.calls, contains('pause:job-1'));

        // Catalog: fits vs too-big + download + eject
        // The download's bar carries its percentage, and the game waits
        // under it while the download runs.
        expect(
          find.descendant(
            of: find.byKey(const ValueKey('ng-desktop-job-bar-job-1')),
            matching: find.text('40%'),
          ),
          findsOneWidget,
        );
        expect(
          find.byKey(const ValueKey('ng-desktop-jobs-game')),
          findsOneWidget,
        );
        await tester.scrollUntilVisible(
          find.text('Qwen3 72B'),
          200,
          scrollable: find.byType(Scrollable).first,
        );
        expect(find.text('Qwen3 4B'), findsOneWidget);
        expect(find.text('Qwen3 72B'), findsOneWidget);
        expect(find.text('Too large'), findsOneWidget);
        await tester.scrollUntilVisible(
          find.byKey(const ValueKey('ng-desktop-download-qwen3-8b')),
          200,
          scrollable: find.byType(Scrollable).first,
        );
        await tester.tap(
          find.byKey(const ValueKey('ng-desktop-download-qwen3-8b')),
        );
        await tester.pump();
        expect(api.calls, contains('download:qwen3-8b'));

        // Phone models: the four the phone app offers, fetched through
        // Hermes's Hugging Face download.
        await tester.scrollUntilVisible(
          find.byKey(
            const ValueKey('ng-desktop-phone-download-qwen3-0.6b-q8_0'),
          ),
          200,
          scrollable: find.byType(Scrollable).first,
        );
        expect(find.text('Qwen3 0.6B (Q8_0)'), findsOneWidget);
        await tester.tap(
          find.byKey(
            const ValueKey('ng-desktop-phone-download-qwen3-0.6b-q8_0'),
          ),
        );
        await tester.pump();
        expect(
          api.calls,
          contains('downloadBrowsed:Qwen/Qwen3-0.6B-GGUF:Qwen3-0.6B-Q8_0.gguf'),
        );
        // A download scrolls back up to the downloads; let it finish.
        for (var i = 0; i < 12; i++) {
          await tester.pump(const Duration(milliseconds: 80));
        }

        api.calls.clear();

        // HF search -> repo files sheet -> download-browsed
        await tester.scrollUntilVisible(
          find.byKey(const ValueKey('ng-desktop-hf-input')),
          200,
          scrollable: find.byType(Scrollable).first,
        );
        await tester.enterText(
          find.descendant(
            of: find.byKey(const ValueKey('ng-desktop-hf-input')),
            matching: find.byType(TextField),
          ),
          'qwen3',
        );
        await tester.tap(
          find.byKey(const ValueKey('ng-desktop-hf-search-btn')),
        );
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 50));
        expect(find.text('Qwen/Qwen3-0.6B-GGUF'), findsOneWidget);

        await tester.tap(
          find.byKey(const ValueKey('ng-desktop-hf-hit-Qwen/Qwen3-0.6B-GGUF')),
        );
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 300));
        expect(find.text('Q8_0'), findsOneWidget);
        await tester.tap(
          find.byKey(const ValueKey('ng-desktop-hf-download-Q8_0')),
        );
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 300));
        expect(
          api.calls,
          contains('downloadBrowsed:Qwen/Qwen3-0.6B-GGUF:Qwen3-0.6B-Q8_0.gguf'),
        );

        // Sideload local GGUF
        await tester.scrollUntilVisible(
          find.byKey(const ValueKey('ng-desktop-sideload-btn')),
          200,
          scrollable: find.byType(Scrollable).first,
        );
        await tester.tap(find.byKey(const ValueKey('ng-desktop-sideload-btn')));
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 50));
        expect(api.calls, contains('sideload:/Users/test/custom.gguf'));
      },
    );

    testWidgets('a download scrolls to its progress, a second press says it '
        'is already downloading, and Cancel stops it', (tester) async {
      tester.view.physicalSize = const Size(1000, 900);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.resetPhysicalSize);

      final cm = await _connManager();
      final api = _JobMakingApi();
      final platform = _FakeDesktopPlatform(
        initialSnapshot: const DesktopLocalHermesSnapshot(
          phase: DesktopHermesInstallPhase.installed,
          version: '0.19.0',
          serve: HermesServeStatus(
            state: HermesServeState.running,
            port: 43210,
            generation: 1,
          ),
        ),
        modelsApi: api,
      );
      final ctrl = LocalRuntimeController(
        platform: platform,
        healthProbe: (_, _) async => true,
      );
      addTearDown(ctrl.dispose);
      await tester.pumpWidget(
        _wrap(
          NgLocalRuntimeScreen(
            connManager: cm,
            controller: ctrl,
            onConnected: (_) {},
          ),
        ),
      );
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 50));

      final button = find.byKey(const ValueKey('ng-desktop-download-qwen3-8b'));
      await tester.scrollUntilVisible(
        button,
        300,
        scrollable: find.byType(Scrollable).first,
      );
      await tester.tap(button);
      await tester.pump();
      for (var i = 0; i < 12; i++) {
        await tester.pump(const Duration(milliseconds: 80));
      }
      expect(api.calls.where((c) => c == 'download:qwen3-8b'), hasLength(1));

      // The list scrolled up so the new download's card is on screen.
      final card = find.byKey(const ValueKey('ng-desktop-job-dl-1'));
      expect(card, findsOneWidget);
      final top = tester.getTopLeft(card).dy;
      expect(top, greaterThanOrEqualTo(0));
      expect(top, lessThan(900));

      // Pressing Download again does not start a second download.
      await tester.scrollUntilVisible(
        button,
        300,
        scrollable: find.byType(Scrollable).first,
      );
      await tester.tap(button);
      await tester.pump();
      expect(find.text('This model is already downloading'), findsOneWidget);
      for (var i = 0; i < 12; i++) {
        await tester.pump(const Duration(milliseconds: 80));
      }
      expect(api.calls.where((c) => c == 'download:qwen3-8b'), hasLength(1));
      expect(tester.getTopLeft(card).dy, lessThan(900));

      // Cancel stops it (Hermes pauses it) and the card goes, once the
      // message has gone from over the button.
      for (var i = 0; i < 10; i++) {
        await tester.pump(const Duration(milliseconds: 600));
      }
      await tester.tap(
        find.byKey(const ValueKey('ng-desktop-job-cancel-dl-1')),
      );
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 50));
      expect(api.calls, contains('pause:dl-1'));
      expect(card, findsNothing);

      // After cancelling, the model can be downloaded again.
      await tester.pump(const Duration(seconds: 4));
      await tester.scrollUntilVisible(
        button,
        300,
        scrollable: find.byType(Scrollable).first,
      );
      await tester.tap(button);
      await tester.pump();
      for (var i = 0; i < 12; i++) {
        await tester.pump(const Duration(milliseconds: 80));
      }
      expect(api.calls.where((c) => c == 'download:qwen3-8b'), hasLength(2));
      expect(find.byKey(const ValueKey('ng-desktop-job-dl-2')), findsOneWidget);
    });

    testWidgets('404 Not Found shows local models unavailable card', (
      tester,
    ) async {
      final cm = await _connManager();
      final platform = _FakeDesktopPlatform(
        initialSnapshot: const DesktopLocalHermesSnapshot(
          phase: DesktopHermesInstallPhase.installed,
          version: '0.12.0',
          serve: HermesServeStatus(
            state: HermesServeState.running,
            port: 43210,
            generation: 1,
          ),
        ),
        modelsApi: _FakeLocalModelsApi(throwNotAvailable: true),
      );
      final ctrl = LocalRuntimeController(
        platform: platform,
        healthProbe: (_, _) async => true,
      );
      addTearDown(ctrl.dispose);

      await tester.pumpWidget(
        _wrap(
          NgLocalRuntimeScreen(
            connManager: cm,
            controller: ctrl,
            onConnected: (_) {},
          ),
        ),
      );
      await tester.pumpAndSettle();
      expect(
        find.byKey(const ValueKey('ng-desktop-models-unavailable')),
        findsOneWidget,
      );
    });
  });

  group('Connect screen & Settings entry points', () {
    testWidgets('Connect screen shows desktop option with computer wording', (
      tester,
    ) async {
      final cm = await _connManager();
      final platform = _FakeDesktopPlatform(
        initialSnapshot: const DesktopLocalHermesSnapshot(
          phase: DesktopHermesInstallPhase.notInstalled,
        ),
      );
      final ctrl = LocalRuntimeController(
        platform: platform,
        healthProbe: (_, _) async => true,
      );
      addTearDown(ctrl.dispose);

      await tester.pumpWidget(
        _wrap(
          NgConnectScreen(
            connManager: cm,
            localRuntime: ctrl,
            onConnected: (_) {},
          ),
        ),
      );
      await tester.pumpAndSettle();

      expect(
        find.byKey(const ValueKey('ng-connect-run-local')),
        findsOneWidget,
      );
      expect(find.text('Run Hermes on this computer'), findsOneWidget);
      expect(find.byIcon(Icons.computer_rounded), findsOneWidget);
      expect(find.byIcon(Icons.phone_android_rounded), findsNothing);
    });

    testWidgets(
      'Mac App Store config hides desktop installer and probes localhost:9119',
      (tester) async {
        final cm = await _connManager();
        final ctrl = LocalRuntimeController(platform: _UnsupportedPlatform());
        addTearDown(ctrl.dispose);

        GatewayUrl? probedUrl;
        var reachable = false;

        await tester.pumpWidget(
          _wrap(
            NgConnectScreen(
              connManager: cm,
              localRuntime: ctrl,
              macLoopbackConnect: true,
              probeMacLoopback: (url) async {
                probedUrl = url;
                if (reachable) {
                  return ProbeReachable(
                    url,
                    const GatewayStatus(authRequired: false, version: '0.19.0'),
                  );
                }
                return ProbeUnreachable(url, 'Connection refused');
              },
              onConnected: (_) {},
            ),
          ),
        );
        await tester.pumpAndSettle();

        expect(
          find.byKey(const ValueKey('ng-connect-run-local')),
          findsNothing,
        );
        expect(
          find.byKey(const ValueKey('ng-connect-mac-loopback')),
          findsOneWidget,
        );
        expect(find.text('Connect to Hermes on this Mac'), findsOneWidget);

        // First tap: unreachable -> shows helpful notice.
        await tester.tap(find.byKey(const ValueKey('ng-connect-mac-loopback')));
        await tester.pumpAndSettle();
        expect(probedUrl?.toString(), 'http://127.0.0.1:9119');
        expect(
          find.byKey(const ValueKey('ng-connect-mac-loopback-error')),
          findsOneWidget,
        );

        // Second tap: reachable -> pre-fills address field.
        reachable = true;
        await tester.tap(find.byKey(const ValueKey('ng-connect-mac-loopback')));
        await tester.pumpAndSettle();
        expect(find.text('http://127.0.0.1:9119'), findsOneWidget);
        expect(
          find.byKey(const ValueKey('ng-connect-mac-loopback-error')),
          findsNothing,
        );
      },
    );

    testWidgets(
      'Settings card visible on desktop without Android background switch, absent on Mac App Store',
      (tester) async {
        final cm = await _connManager();
        final conn = SavedConnection(
          id: 'remote-1',
          label: 'Remote',
          host: 'example.com',
          port: 443,
          apiKey: '',
          useHttps: true,
          singleLogin: true,
        );
        final gw = _IdleGateway(conn);
        addTearDown(gw.dispose);

        final desktopPlatform = _FakeDesktopPlatform(
          initialSnapshot: const DesktopLocalHermesSnapshot(
            phase: DesktopHermesInstallPhase.installed,
            version: '0.19.0',
          ),
        );
        final desktopCtrl = LocalRuntimeController(
          platform: desktopPlatform,
          healthProbe: (_, _) async => true,
        );
        addTearDown(desktopCtrl.dispose);

        await tester.pumpWidget(
          _wrap(
            NgScope(
              gateway: gw,
              connections: [conn],
              connManager: cm,
              switchTo: (_) async {},
              addGateway: () async {},
              signOut: (_) async {},
              reload: () async {},
              signInAgain: () async {},
              useLocalConnection: (_) async {},
              localRuntime: desktopCtrl,
              child: const NgSettingsPage(
                initialCategory: SettingsCategory.connections,
              ),
            ),
          ),
        );
        await tester.pumpAndSettle();

        await tester.scrollUntilVisible(
          find.byKey(const ValueKey('ng-settings-local-hermes')),
          200,
          scrollable: find.byType(Scrollable).last,
        );
        expect(
          find.byKey(const ValueKey('ng-settings-local-hermes')),
          findsOneWidget,
        );
        expect(find.byIcon(Icons.computer_rounded), findsWidgets);
        // Android foreground-service background switch must NOT appear on desktop.
        expect(
          find.byKey(const ValueKey('ng-settings-local-background')),
          findsNothing,
        );

        // Now verify Mac App Store config (unsupported): card is absent.
        final masCtrl = LocalRuntimeController(
          platform: _UnsupportedPlatform(),
        );
        addTearDown(masCtrl.dispose);
        await tester.pumpWidget(
          _wrap(
            NgScope(
              gateway: gw,
              connections: [conn],
              connManager: cm,
              switchTo: (_) async {},
              addGateway: () async {},
              signOut: (_) async {},
              reload: () async {},
              signInAgain: () async {},
              useLocalConnection: (_) async {},
              localRuntime: masCtrl,
              child: const NgSettingsPage(
                initialCategory: SettingsCategory.connections,
              ),
            ),
          ),
        );
        await tester.pumpAndSettle();
        expect(
          find.byKey(const ValueKey('ng-settings-local-hermes')),
          findsNothing,
        );
      },
    );
    testWidgets(
      'catalogue models wait for the engine that loads them, with a count',
      (tester) async {
        tester.view.physicalSize = const Size(1000, 1400);
        tester.view.devicePixelRatio = 1.0;
        addTearDown(tester.view.resetPhysicalSize);

        final cm = await _connManager();
        final api = _FakeLocalModelsApi(
          status: const LocalModelsStatus(enabled: true, serverRunning: true),
          catalog: const [
            LocalCatalogEntry(
              id: 'aeon-gemma-4-12b',
              displayName: 'AEON Gemma 4 12B Abliterated',
              fits: true,
              sizeLabel: '7.5 GB',
            ),
            LocalCatalogEntry(
              id: 'inkling-2-mini-uncensored',
              displayName: 'Inkling 2 Mini Uncensored',
              fits: true,
              sizeLabel: '14.9 GB',
            ),
            LocalCatalogEntry(
              id: 'deepseek-v4.1-flash-1017',
              displayName: 'DeepSeek V4.1 Flash',
              needsEngine: true,
              minEngine: 'b12969',
              sizeLabel: '223.8 GB',
            ),
            LocalCatalogEntry(
              id: 'gemma-4-e2b-qat',
              displayName: 'Gemma 4 E2B (QAT + MTP)',
              fits: true,
              vision: true,
              sizeLabel: '3.0 GB',
            ),
          ],
        );
        final platform = _FakeDesktopPlatform(
          initialSnapshot: const DesktopLocalHermesSnapshot(
            phase: DesktopHermesInstallPhase.installed,
            version: '1.0.0',
            serve: HermesServeStatus(
              state: HermesServeState.running,
              port: 43210,
              generation: 1,
            ),
          ),
          modelsApi: api,
        );
        final ctrl = LocalRuntimeController(
          platform: platform,
          healthProbe: (_, _) async => true,
        );
        addTearDown(ctrl.dispose);

        Future<void> show() async {
          await tester.pumpWidget(const SizedBox());
          await tester.pumpWidget(
            _wrap(
              NgLocalRuntimeScreen(
                connManager: cm,
                controller: ctrl,
                onConnected: (_) {},
              ),
            ),
          );
          await tester.pump();
          await tester.pump(const Duration(milliseconds: 50));
          await tester.scrollUntilVisible(
            find.byKey(const ValueKey('ng-desktop-catalog-engine-hint')),
            200,
            scrollable: find.byType(Scrollable).first,
          );
        }

        // No engine yet: every catalogue model waits.
        await show();
        expect(find.text('AEON Gemma 4 12B Abliterated'), findsNothing);
        expect(find.text('DeepSeek V4.1 Flash'), findsNothing);
        expect(
          find.text(
            '4 more models appear once the latest Hermes and its model '
            'engine are installed.',
          ),
          findsOneWidget,
        );

        // Engine installed: only the model this engine is too old for waits.
        api.currentStatus = const LocalModelsStatus(
          enabled: true,
          runtimeInstalled: true,
          runtimeBackend: 'metal',
          serverRunning: true,
        );
        await show();
        expect(find.text('AEON Gemma 4 12B Abliterated'), findsOneWidget);
        expect(find.text('Inkling 2 Mini Uncensored'), findsOneWidget);
        expect(find.text('DeepSeek V4.1 Flash'), findsNothing);
        expect(
          find.text(
            '1 more model appears once the latest Hermes and its model '
            'engine are installed.',
          ),
          findsOneWidget,
        );
        // Gemma 4 E2B is a small model: its catalogue row (drafter and
        // vision) sits under Small models, once, and not in the catalogue.
        await tester.scrollUntilVisible(
          find.byKey(const ValueKey('ng-desktop-catalog-gemma-4-e2b-qat')),
          200,
          scrollable: find.byType(Scrollable).first,
        );
        expect(find.text('Gemma 4 E2B (QAT + MTP)'), findsOneWidget);
        expect(
          find.byKey(const ValueKey('ng-desktop-phone-gemma-4-e2b-qat-mtp')),
          findsNothing,
        );
        final smallLabel = tester.getTopLeft(find.text('SMALL MODELS')).dy;
        final gemmaRow = tester
            .getTopLeft(
              find.byKey(const ValueKey('ng-desktop-catalog-gemma-4-e2b-qat')),
            )
            .dy;
        expect(gemmaRow, greaterThan(smallLabel));
      },
    );
  });
}
