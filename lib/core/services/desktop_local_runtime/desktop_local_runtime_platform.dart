// Desktop implementation of [LocalRuntimePlatform]: Ares manages an official
// Hermes install of its own and runs `hermes serve` on private loopback.
//
// Selected automatically on macOS/Windows/Linux when the desktop runtime is
// enabled (see desktop_local_runtime_config.dart). Android never constructs
// it; the embedded MethodChannel runtime is unchanged.
import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:ui' show AppExitResponse;

import 'package:flutter/foundation.dart';
import 'package:flutter/widgets.dart';
import 'package:http/http.dart' as http;
import 'package:path_provider/path_provider.dart';

import '../../l10n/service_strings.dart';
import '../local_runtime_platform.dart';
import 'ares_local_catalog.dart';
import 'hermes_install_paths.dart';
import 'hermes_installer.dart';
import 'hermes_serve_supervisor.dart';
import 'local_models_client.dart';

/// Health check for the managed Hermes: `/api/status` answers and the
/// session token authorises `/api/config` (which returns 200 even on a fresh
/// HERMES_HOME before any chat has created `state.db`). Never logs the token.
Future<bool> desktopHermesHealthProbe(
  int port,
  String token, {
  http.Client? client,
}) async {
  if (port <= 0 || token.isEmpty) return false;
  final c = client ?? http.Client();
  try {
    final status = await c
        .get(Uri.parse('http://127.0.0.1:$port/api/status'))
        .timeout(const Duration(seconds: 3));
    if (status.statusCode != 200) return false;
    final authed = await c
        .get(
          Uri.parse('http://127.0.0.1:$port/api/config'),
          headers: {'Authorization': 'Bearer $token'},
        )
        .timeout(const Duration(seconds: 10));
    return authed.statusCode == 200;
  } catch (_) {
    return false;
  } finally {
    if (client == null) c.close();
  }
}

enum DesktopHermesInstallPhase {
  checking,
  notInstalled,
  installing,
  installed,
  failed,
}

/// Non-secret snapshot the desktop Local Hermes screen renders.
@immutable
class DesktopLocalHermesSnapshot {
  const DesktopLocalHermesSnapshot({
    required this.phase,
    this.version,
    this.latestVersion,
    this.updating = false,
    this.installExitCode,
    this.installError,
    this.installTail = const [],
    this.serve = HermesServeStatus.stopped,
    this.restartPending = false,
  });

  static const checking = DesktopLocalHermesSnapshot(
    phase: DesktopHermesInstallPhase.checking,
  );

  final DesktopHermesInstallPhase phase;
  final String? version;
  final String? latestVersion;

  /// An install run over an existing install (Update).
  final bool updating;
  final int? installExitCode;
  final String? installError;
  final List<String> installTail;
  final HermesServeStatus serve;

  /// Updated in place while `hermes serve` kept running the previous code:
  /// a restart (a few seconds) puts it on the new version.
  final bool restartPending;

  bool get installed =>
      version != null || phase == DesktopHermesInstallPhase.installed;

  bool get updateAvailable {
    final current = version;
    final latest = latestVersion;
    if (current == null || latest == null) return false;
    return compareHermesVersions(latest, current) > 0;
  }

  DesktopLocalHermesSnapshot copyWith({
    DesktopHermesInstallPhase? phase,
    String? version,
    String? latestVersion,
    bool? updating,
    int? installExitCode,
    String? installError,
    List<String>? installTail,
    HermesServeStatus? serve,
    bool? restartPending,
    bool clearError = false,
  }) => DesktopLocalHermesSnapshot(
    phase: phase ?? this.phase,
    version: version ?? this.version,
    latestVersion: latestVersion ?? this.latestVersion,
    updating: updating ?? this.updating,
    installExitCode: clearError
        ? null
        : installExitCode ?? this.installExitCode,
    installError: clearError ? null : installError ?? this.installError,
    installTail: clearError ? const [] : installTail ?? this.installTail,
    serve: serve ?? this.serve,
    restartPending: restartPending ?? this.restartPending,
  );
}

/// What the desktop Local Hermes screen drives besides the shared
/// [LocalRuntimeController] (start/stop/bind go through the controller).
abstract interface class DesktopLocalHermesService implements Listenable {
  DesktopLocalHermesSnapshot get snapshot;

  /// Installer transcript of the current/last run.
  List<String> get installLog;

  /// Recent `hermes serve` output (token-redacted).
  List<String> get serverLog;

  /// The managed Hermes's local-models API; null unless it is running.
  LocalModelsApi? get localModels;

  Future<void> refreshInstall({bool lookUpLatestHermes = false});
  Future<HermesInstallResult> install();
  Future<void> cancelInstall();
}

/// Localised text for a supervisor failure.
String describeHermesServeError(HermesServeStatus status) {
  final l = serviceStrings;
  return switch (status.errorCode) {
    'exited' => l.ng_desktop_local_error_exited('${status.exitCode ?? '?'}'),
    'crashed' => l.ng_desktop_local_error_crashed('${status.exitCode ?? '?'}'),
    'health_timeout' => l.ng_desktop_local_error_health_timeout,
    'spawn_failed' => l.ng_desktop_local_error_spawn_failed,
    _ => l.ng_desktop_local_error_spawn_failed,
  };
}

typedef LatestHermesVersionLookup = Future<String?> Function();

/// The installer's `stable` channel: the latest published GitHub release.
Future<String?> fetchLatestHermesRelease({http.Client? client}) async {
  final c = client ?? http.Client();
  try {
    final res = await c
        .get(
          Uri.parse(hermesLatestReleaseApiUrl),
          headers: {'Accept': 'application/vnd.github+json'},
        )
        .timeout(const Duration(seconds: 15));
    if (res.statusCode != 200) return null;
    final body = jsonDecode(res.body);
    if (body is! Map) return null;
    final tag = body['tag_name'];
    return tag is String ? parseHermesVersion(tag) : null;
  } catch (_) {
    return null;
  } finally {
    if (client == null) c.close();
  }
}

HermesHostOs? currentHermesHostOs() {
  if (kIsWeb) return null;
  if (Platform.isMacOS) return HermesHostOs.macos;
  if (Platform.isWindows) return HermesHostOs.windows;
  if (Platform.isLinux) return HermesHostOs.linux;
  return null;
}

/// `<application support>/local-hermes` for this app.
Future<DesktopHermesPaths> defaultDesktopHermesPaths() async {
  final os = currentHermesHostOs();
  if (os == null) throw UnsupportedError('Not a desktop host');
  final support = await getApplicationSupportDirectory();
  return DesktopHermesPaths(
    root: '${support.path}${Platform.pathSeparator}local-hermes',
    os: os,
  );
}

class DesktopLocalRuntimePlatform extends ChangeNotifier
    with WidgetsBindingObserver
    implements LocalRuntimePlatform, DesktopLocalHermesService {
  DesktopLocalRuntimePlatform({
    required this._resolvePaths,
    HermesInstaller Function(DesktopHermesPaths paths)? installerFactory,
    HermesServeSupervisor Function(HermesHostOs os)? supervisorFactory,
    LocalModelsApi Function(int port, String token)? modelsFactory,
    LatestHermesVersionLookup? latestVersion,
    HermesProcessRunner? runProcess,
    AresLocalCatalog? localCatalog,
    this.observeAppLifecycle = true,
  }) : _localCatalog = localCatalog ?? AresLocalCatalog(),
       _installerFactory = installerFactory ?? _defaultInstaller,
       _supervisorFactory = supervisorFactory ?? _defaultSupervisor,
       _modelsFactory = modelsFactory ?? _defaultModels,
       _latestVersion = latestVersion ?? fetchLatestHermesRelease,
       _run = runProcess ?? defaultHermesProcessRunner;

  /// The app-wide instance for this desktop host.
  static DesktopLocalRuntimePlatform get shared => _shared ??=
      DesktopLocalRuntimePlatform(resolvePaths: defaultDesktopHermesPaths);
  static DesktopLocalRuntimePlatform? _shared;

  static HermesInstaller _defaultInstaller(DesktopHermesPaths paths) =>
      HermesInstaller(paths: paths);
  static HermesServeSupervisor _defaultSupervisor(HermesHostOs os) =>
      HermesServeSupervisor(os: os, healthCheck: desktopHermesHealthProbe);
  static LocalModelsApi _defaultModels(int port, String token) =>
      LocalModelsClient(port: port, token: token);

  final Future<DesktopHermesPaths> Function() _resolvePaths;
  final HermesInstaller Function(DesktopHermesPaths) _installerFactory;
  final HermesServeSupervisor Function(HermesHostOs) _supervisorFactory;
  final LocalModelsApi Function(int, String) _modelsFactory;
  final LatestHermesVersionLookup _latestVersion;
  final HermesProcessRunner _run;
  final AresLocalCatalog _localCatalog;

  /// Registers for app-exit so `hermes serve` stops when Ares quits.
  final bool observeAppLifecycle;

  DesktopHermesPaths? _paths;
  HermesInstaller? _installer;
  HermesServeSupervisor? _supervisor;
  HermesInstallRecord? _record;
  Future<void>? _loading;
  bool _observing = false;
  DesktopLocalHermesSnapshot _snapshot = DesktopLocalHermesSnapshot.checking;
  final List<String> _installLog = <String>[];
  final StreamController<LocalRuntimeStatus> _statusEvents =
      StreamController<LocalRuntimeStatus>.broadcast();
  LocalModelsApi? _models;
  int? _modelsGeneration;
  Future<HermesInstallResult>? _installFlight;

  DesktopHermesPaths? get paths => _paths;

  @override
  DesktopLocalHermesSnapshot get snapshot => _snapshot;

  @override
  List<String> get installLog => List.unmodifiable(_installLog);

  @override
  List<String> get serverLog => _supervisor?.logLines ?? const [];

  @override
  LocalModelsApi? get localModels {
    final endpoint = _supervisor?.endpoint;
    if (endpoint == null) {
      _closeModels();
      return null;
    }
    if (_models == null || _modelsGeneration != endpoint.generation) {
      _closeModels();
      _models = _modelsFactory(endpoint.port, endpoint.token);
      _modelsGeneration = endpoint.generation;
    }
    return _models;
  }

  void _closeModels() {
    final models = _models;
    if (models is LocalModelsClient) models.close();
    _models = null;
    _modelsGeneration = null;
  }

  void _emit() {
    notifyListeners();
    if (!_statusEvents.isClosed) _statusEvents.add(_currentStatus());
  }

  void _setSnapshot(DesktopLocalHermesSnapshot next) {
    _snapshot = next;
    _syncLifecycleObserver(next.serve);
    _emit();
  }

  Future<void> _ensureLoaded() async {
    final loading = _loading;
    if (loading != null) return loading;
    final next = _load();
    _loading = next;
    try {
      await next;
    } catch (_) {
      if (identical(_loading, next)) _loading = null;
      rethrow;
    }
  }

  Future<void> _load() async {
    final paths = await _resolvePaths();
    _paths = paths;
    _installer = _installerFactory(paths);
    final supervisor = _supervisorFactory(paths.os);
    supervisor.addListener(_onSupervisor);
    _supervisor = supervisor;
    await _cleanupStaleServe(paths);
    await _reloadRecord();
  }

  Future<void> _reloadRecord() async {
    final installer = _installer;
    if (installer == null) return;
    final record = await installer.readRecord();
    _record = record;
    if (_snapshot.phase == DesktopHermesInstallPhase.installing) return;
    _setSnapshot(
      DesktopLocalHermesSnapshot(
        phase: record == null
            ? DesktopHermesInstallPhase.notInstalled
            : DesktopHermesInstallPhase.installed,
        version: record?.version,
        latestVersion: _snapshot.latestVersion,
        serve: _supervisor?.status ?? HermesServeStatus.stopped,
      ),
    );
  }

  void _onSupervisor() {
    final status = _supervisor?.status ?? HermesServeStatus.stopped;
    if (!status.running) _closeModels();
    _syncLifecycleObserver(status);
    _setSnapshot(
      _snapshot.copyWith(
        serve: status,
        // A server that stopped picks up the new code when it starts.
        restartPending: status.running ? null : false,
      ),
    );
  }

  void _syncLifecycleObserver(HermesServeStatus status) {
    if (!observeAppLifecycle) return;
    final active =
        status.state == HermesServeState.running ||
        status.state == HermesServeState.starting ||
        _snapshot.phase == DesktopHermesInstallPhase.installing;
    if (active && !_observing) {
      WidgetsBinding.instance.addObserver(this);
      _observing = true;
    } else if (!active && _observing) {
      WidgetsBinding.instance.removeObserver(this);
      _observing = false;
    }
  }

  @override
  Future<void> refreshInstall({bool lookUpLatestHermes = false}) async {
    await _ensureLoaded();
    await _reloadRecord();
    if (lookUpLatestHermes && _record != null) {
      final latest = await _latestVersion();
      if (latest != null) {
        _setSnapshot(_snapshot.copyWith(latestVersion: latest));
      }
    }
  }

  @override
  Future<HermesInstallResult> install() {
    final flight = _installFlight;
    if (flight != null) return flight;
    final next = _performInstall();
    _installFlight = next;
    return next.whenComplete(() {
      if (identical(_installFlight, next)) _installFlight = null;
    });
  }

  Future<HermesInstallResult> _performInstall() async {
    await _ensureLoaded();
    final installer = _installer!;
    final existing = _record;
    if (existing != null) {
      final fast = await _performFastUpdate(installer, existing);
      if (fast != null) return fast;
    }
    final updating = _record != null;
    // The installer replaces the venv the running server uses.
    if (_supervisor?.status.state != HermesServeState.stopped) {
      await _supervisor?.stop();
    }
    // After a failed `hermes update` keep its transcript above the
    // installer's, so the log shows why the slow path ran.
    if (existing == null) _installLog.clear();
    // The installer stashes local changes in its checkout: hand it a clean
    // one. startRuntime puts Ares's catalogue back.
    try {
      await _localCatalog.remove(_paths!);
    } catch (_) {}
    _setSnapshot(
      _snapshot.copyWith(
        phase: DesktopHermesInstallPhase.installing,
        updating: updating,
        clearError: true,
      ),
    );
    final result = await installer.install(
      onLine: (line) {
        _installLog.add(line);
        if (_installLog.length > 2000) _installLog.removeAt(0);
        notifyListeners();
      },
    );
    if (result.ok) {
      _record = result.record;
      _setSnapshot(
        DesktopLocalHermesSnapshot(
          phase: DesktopHermesInstallPhase.installed,
          version: result.record?.version,
          latestVersion: _snapshot.latestVersion,
          serve: _supervisor?.status ?? HermesServeStatus.stopped,
        ),
      );
    } else {
      final record = await installer.readRecord();
      _record = record;
      _setSnapshot(
        DesktopLocalHermesSnapshot(
          phase: result.cancelled
              ? (record == null
                    ? DesktopHermesInstallPhase.notInstalled
                    : DesktopHermesInstallPhase.installed)
              : DesktopHermesInstallPhase.failed,
          version: record?.version,
          latestVersion: _snapshot.latestVersion,
          installExitCode: result.exitCode,
          installError: result.cancelled ? null : result.errorMessage,
          installTail: result.tail,
          serve: _supervisor?.status ?? HermesServeStatus.stopped,
        ),
      );
    }
    return result;
  }

  /// Hermes 1.0's own update: stages the new release and dependencies while
  /// the running server keeps answering, so the only downtime is the
  /// restart afterwards (about 4 s, against minutes for a reinstall with the
  /// server stopped). Returns null to fall back to the full installer when
  /// `hermes update` fails; Hermes rolls a failed update back first.
  Future<HermesInstallResult?> _performFastUpdate(
    HermesInstaller installer,
    HermesInstallRecord record,
  ) async {
    // On Windows the running server holds the venv's native files open.
    if (_paths!.os == HermesHostOs.windows &&
        _supervisor?.status.state != HermesServeState.stopped) {
      await _supervisor?.stop();
    }
    _installLog.clear();
    // Hand Hermes a clean checkout; startRuntime puts the catalogue back.
    try {
      await _localCatalog.remove(_paths!);
    } catch (_) {}
    _setSnapshot(
      _snapshot.copyWith(
        phase: DesktopHermesInstallPhase.installing,
        updating: true,
        clearError: true,
      ),
    );
    void onLine(String line) {
      _installLog.add(line);
      if (_installLog.length > 2000) _installLog.removeAt(0);
      notifyListeners();
    }

    final result = await installer.update(
      binary: record.binary,
      onLine: onLine,
    );
    if (!result.ok && !result.cancelled) {
      onLine('Falling back to the full Hermes installer.');
      _setSnapshot(
        _snapshot.copyWith(phase: DesktopHermesInstallPhase.installed),
      );
      return null;
    }
    final next = result.ok ? result.record : await installer.readRecord();
    _record = next ?? record;
    final serve = _supervisor?.status ?? HermesServeStatus.stopped;
    _setSnapshot(
      DesktopLocalHermesSnapshot(
        phase: DesktopHermesInstallPhase.installed,
        version: _record?.version,
        latestVersion: _snapshot.latestVersion,
        serve: serve,
        restartPending: result.ok && serve.running,
      ),
    );
    return result;
  }

  @override
  Future<void> cancelInstall() async => _installer?.cancel();

  // ── LocalRuntimePlatform ────────────────────────────────────────────────

  @override
  Future<LocalRuntimeCapabilities> getCapabilities() async {
    try {
      await _ensureLoaded();
    } catch (_) {
      return LocalRuntimeCapabilities.unsupported;
    }
    return const LocalRuntimeCapabilities(
      supported: true,
      buildEnabled: true,
      desktopHost: true,
      basicChatTextOnly: false,
      singlePinnedModelOnly: false,
      storageSufficient: true,
      memorySufficient: true,
    );
  }

  LocalRuntimeStatus _currentStatus() {
    final serve = _supervisor?.status ?? HermesServeStatus.stopped;
    return LocalRuntimeStatus(
      supported: _paths != null,
      runtimeState: switch (serve.state) {
        HermesServeState.stopped => 'stopped',
        HermesServeState.starting => 'starting',
        HermesServeState.running => 'running',
        HermesServeState.stopping => 'stopping',
        HermesServeState.error => 'error',
      },
      running: serve.running,
      port: serve.running ? serve.port : 0,
      runtimeErrorCode: serve.errorCode,
      runtimeErrorMessage: serve.state == HermesServeState.error
          ? describeHermesServeError(serve)
          : null,
      modelId: '',
      modelInstalled: _record != null,
      localModelLoaded: true,
      generation: serve.generation,
    );
  }

  @override
  Future<LocalRuntimeStatus> getStatus() async {
    try {
      await _ensureLoaded();
    } catch (_) {
      return LocalRuntimeStatus.initial;
    }
    return _currentStatus();
  }

  @override
  Stream<LocalRuntimeStatus> statusStream() => _statusEvents.stream;

  @override
  Future<LocalRuntimeStartResult> startRuntime({String? modelId}) async {
    try {
      await _ensureLoaded();
    } catch (e) {
      return LocalRuntimeStartResult(
        ok: false,
        errorCode: 'unsupported',
        errorMessage: '$e',
      );
    }
    final record = _record ?? await _installer!.readRecord();
    _record = record;
    if (record == null) {
      return LocalRuntimeStartResult(
        ok: false,
        errorCode: 'not_installed',
        errorMessage: serviceStrings.ng_desktop_local_error_not_installed,
      );
    }
    final paths = _paths!;
    await Directory(paths.homeDir).create(recursive: true);
    final environment = _installer!.childEnvironment();
    // Ares's model list, with drafters and settings; Hermes's own when the
    // installed Hermes no longer has what the patch hooks.
    try {
      if (await _localCatalog.apply(paths) == AresCatalogPatchState.applied) {
        environment[AresLocalCatalog.environmentKey] =
            AresLocalCatalog.catalogFile(paths);
      }
    } catch (_) {}
    try {
      final endpoint = await _supervisor!.start(
        executable: paths.binaryCommand(record.binary, const []).executable,
        arguments: (port) => paths
            .binaryCommand(
              record.binary,
              paths.serveArguments(port, isolated: record.supportsIsolated),
            )
            .arguments,
        environment: environment,
        workingDirectory: paths.homeDir,
      );
      await _writePid(paths, _supervisor!.pid);
      return LocalRuntimeStartResult(
        ok: true,
        port: endpoint.port,
        token: endpoint.token,
        generation: endpoint.generation,
      );
    } on HermesServeStartException catch (e) {
      if (e.code == 'cancelled') {
        return const LocalRuntimeStartResult(ok: false, cancelled: true);
      }
      return LocalRuntimeStartResult(
        ok: false,
        errorCode: e.code,
        errorMessage: describeHermesServeError(_supervisor!.status),
      );
    }
  }

  @override
  Future<void> stopRuntime() async {
    await _ensureLoaded();
    await _supervisor?.stop();
    final paths = _paths;
    if (paths != null) await _writePid(paths, null);
  }

  @override
  Future<Map<String, Object?>> selectModel({String? modelId}) async {
    final api = localModels;
    if (api == null || modelId == null) {
      return {'ok': false, 'errorCode': 'not_running'};
    }
    try {
      final job = await api.activate(modelId);
      return {'ok': true, 'jobId': job.jobId};
    } catch (e) {
      return {'ok': false, 'errorCode': 'api_error', 'error': '$e'};
    }
  }

  @override
  Future<Map<String, Object?>> startDownload({String? modelId}) async {
    final api = localModels;
    if (api == null || modelId == null) {
      return {'ok': false, 'errorCode': 'not_running'};
    }
    try {
      final job = await api.download(modelId);
      return {'ok': true, 'jobId': job.jobId};
    } catch (e) {
      return {'ok': false, 'errorCode': 'api_error', 'error': '$e'};
    }
  }

  Future<LocalRuntimeStatus> _pauseActiveDownloads() async {
    final api = localModels;
    if (api != null) {
      try {
        for (final job in await api.jobs()) {
          if (job.canPause) await api.pauseDownload(job.jobId);
        }
      } catch (_) {}
    }
    return _currentStatus();
  }

  @override
  Future<LocalRuntimeStatus> pauseDownload() => _pauseActiveDownloads();

  /// The router has no cancel: a paused download keeps its verified ranges.
  @override
  Future<LocalRuntimeStatus> cancelDownload() => _pauseActiveDownloads();

  @override
  Future<bool> deleteModel({String? modelId}) async {
    final api = localModels;
    if (api == null || modelId == null) return false;
    try {
      await api.deleteModel(modelId);
      return true;
    } catch (_) {
      return false;
    }
  }

  // ── process hygiene ─────────────────────────────────────────────────────

  Future<void> _writePid(DesktopHermesPaths paths, int? pid) async {
    try {
      final file = File(paths.pidFile);
      if (pid == null) {
        if (await file.exists()) await file.delete();
        return;
      }
      await file.parent.create(recursive: true);
      await file.writeAsString('$pid', flush: true);
    } catch (_) {}
  }

  /// A `hermes serve` left behind by a crashed Ares is stopped on the next
  /// launch, but only when its command line proves it is ours (it runs from
  /// the Ares-owned agent directory). Never touches a user's own Hermes.
  Future<void> _cleanupStaleServe(DesktopHermesPaths paths) async {
    final file = File(paths.pidFile);
    try {
      if (!await file.exists()) return;
      final pid = int.tryParse((await file.readAsString()).trim());
      await file.delete();
      if (pid == null || pid <= 0 || pid == pidOfThisProcess) return;
      final command = await _commandLineOf(pid, paths.os);
      if (command == null ||
          !command.contains(paths.agentDir) ||
          !command.contains('serve')) {
        return;
      }
      if (paths.os == HermesHostOs.windows) {
        await _run('taskkill', ['/PID', '$pid', '/T', '/F']);
      } else {
        Process.killPid(pid, ProcessSignal.sigterm);
      }
    } catch (_) {}
  }

  @visibleForTesting
  static int pidOfThisProcess = pid;

  Future<String?> _commandLineOf(int pid, HermesHostOs os) async {
    try {
      final ProcessResult res;
      if (os == HermesHostOs.windows) {
        res = await _run(
          'powershell.exe',
          [
            '-NoProfile',
            '-NonInteractive',
            '-WindowStyle',
            'Hidden',
            '-Command',
            r'(Get-CimInstance Win32_Process -Filter "ProcessId=$env:ARES_PID").CommandLine',
          ],
          environment: {...Platform.environment, 'ARES_PID': '$pid'},
        );
      } else {
        res = await _run('ps', ['-p', '$pid', '-o', 'command=']);
      }
      if (res.exitCode != 0) return null;
      final out = '${res.stdout}'.trim();
      return out.isEmpty ? null : out;
    } catch (_) {
      return null;
    }
  }

  @override
  Future<AppExitResponse> didRequestAppExit() async {
    await shutdown();
    return AppExitResponse.exit;
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state == AppLifecycleState.detached) _supervisor?.killNow();
  }

  /// Stops the managed server and any running installer (app quit).
  Future<void> shutdown() async {
    await _installer?.cancel();
    await _supervisor?.stop().timeout(
      const Duration(seconds: 15),
      onTimeout: () => _supervisor?.killNow(),
    );
    final paths = _paths;
    if (paths != null) await _writePid(paths, null);
  }

  @override
  void dispose() {
    if (_observing) WidgetsBinding.instance.removeObserver(this);
    _supervisor?.removeListener(_onSupervisor);
    _closeModels();
    unawaited(_statusEvents.close());
    super.dispose();
  }
}
