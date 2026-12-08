// Typed client for the managed Hermes's local-models dashboard API
// (`hermes_cli/web_routers/local_models.py`). Loopback only, Bearer
// authenticated with the per-start session token. Field names mirror the
// router's JSON exactly; nothing here invents fields.
import 'dart:async';
import 'dart:convert';

import 'package:flutter/foundation.dart';
import 'package:http/http.dart' as http;

int _int(Object? v, [int fallback = 0]) => v is num
    ? v.toInt()
    : (v is String ? int.tryParse(v) ?? fallback : fallback);
int? _intOrNull(Object? v) => v is num ? v.toInt() : null;
double? _doubleOrNull(Object? v) => v is num ? v.toDouble() : null;
String? _str(Object? v) => v is String ? v : null;
bool _bool(Object? v) => v == true;
Map<String, Object?> _map(Object? v) => v is Map
    ? v.map((k, value) => MapEntry('$k', value))
    : const <String, Object?>{};
List<Map<String, Object?>> _maps(Object? v) =>
    v is List ? v.whereType<Map>().map(_map).toList(growable: false) : const [];

/// One staged GGUF (`status.models[]`).
@immutable
class StagedLocalModel {
  const StagedLocalModel({
    required this.id,
    required this.sizeBytes,
    required this.sizeLabel,
  });

  final String id;
  final int sizeBytes;
  final String sizeLabel;

  factory StagedLocalModel.fromJson(Map<String, Object?> j) => StagedLocalModel(
    id: _str(j['id']) ?? '',
    sizeBytes: _int(j['size_bytes']),
    sizeLabel: _str(j['size_label']) ?? '',
  );
}

/// `GET /api/local-models/status`.
@immutable
class LocalModelsStatus {
  const LocalModelsStatus({
    this.enabled = false,
    this.tag,
    this.configuredTag,
    this.updateAvailable = false,
    this.runtimeInstalled = false,
    this.runtimeBackend,
    this.serverRunning = false,
    this.serverBaseUrl,
    this.activeModelId,
    this.loadedModels = const {},
    this.loading = const {},
    this.models = const [],
    this.modelsDir = '',
  });

  final bool enabled;
  final String? tag;
  final String? configuredTag;
  final bool updateAvailable;
  final bool runtimeInstalled;
  final String? runtimeBackend;
  final bool serverRunning;
  final String? serverBaseUrl;
  final String? activeModelId;

  /// Resident models: id → `loaded` | `ready` | `loading`.
  final Map<String, String> loadedModels;

  /// Live load progress: id → `{stage, value, percent}`.
  final Map<String, Map<String, Object?>> loading;
  final List<StagedLocalModel> models;
  final String modelsDir;

  factory LocalModelsStatus.fromJson(Map<String, Object?> j) =>
      LocalModelsStatus(
        enabled: _bool(j['enabled']),
        tag: _str(j['tag']),
        configuredTag: _str(j['configured_tag']),
        updateAvailable: _bool(j['update_available']),
        runtimeInstalled: _bool(j['runtime_installed']),
        runtimeBackend: _str(j['runtime_backend']),
        serverRunning: _bool(j['server_running']),
        serverBaseUrl: _str(j['server_base_url']),
        activeModelId: _str(j['active_model_id']),
        loadedModels: _map(
          j['loaded_models'],
        ).map((k, v) => MapEntry(k, '${v ?? ''}')),
        loading: _map(j['loading']).map((k, v) => MapEntry(k, _map(v))),
        models: _maps(
          j['models'],
        ).map(StagedLocalModel.fromJson).toList(growable: false),
        modelsDir: _str(j['models_dir']) ?? '',
      );
}

/// `GET /api/local-models/hardware`.
@immutable
class LocalHardware {
  const LocalHardware({
    this.uma = false,
    this.vramTotalBytes = 0,
    this.vramUsableBytes = 0,
    this.ramTotalBytes = 0,
    this.ramAvailableBytes = 0,
    this.vramLabel = '',
    this.gpuName,
    this.gpuUtilPercent,
    this.vramUsedBytes,
  });

  /// Unified memory (Apple silicon): GPU and system share one pool.
  final bool uma;
  final int vramTotalBytes;
  final int vramUsableBytes;
  final int ramTotalBytes;
  final int ramAvailableBytes;
  final String vramLabel;
  final String? gpuName;
  final double? gpuUtilPercent;
  final int? vramUsedBytes;

  factory LocalHardware.fromJson(Map<String, Object?> j) => LocalHardware(
    uma: _bool(j['uma']),
    vramTotalBytes: _int(j['vram_total_bytes']),
    vramUsableBytes: _int(j['vram_usable_bytes']),
    ramTotalBytes: _int(j['ram_total_bytes']),
    ramAvailableBytes: _int(j['ram_available_bytes']),
    vramLabel: _str(j['vram_label']) ?? '',
    gpuName: _str(j['gpu_name']),
    gpuUtilPercent: _doubleOrNull(j['gpu_util_percent']),
    vramUsedBytes: _intOrNull(j['vram_used_bytes']),
  );
}

/// One `GET /api/local-models/catalog` row, priced for this machine.
@immutable
class LocalCatalogEntry {
  const LocalCatalogEntry({
    required this.id,
    required this.displayName,
    this.description = '',
    this.nativeContext = 0,
    this.nativeContextLabel = '',
    this.recommended = false,
    this.recommendedReason,
    this.downloaded = false,
    this.downloadedModelId,
    this.downloadedQuant,
    this.mtp = false,
    this.vision = false,
    this.needsEngine = false,
    this.minEngine,
    this.fits = false,
    this.sizeBytes = 0,
    this.sizeLabel = '',
    this.fitSummary = '',
    this.fitDetail,
    this.modelId,
    this.quant,
    this.quantValidated,
    this.variantCount,
    this.quantReason,
    this.startWindow,
    this.startWindowLabel,
    this.spilled,
  });

  final String id;
  final String displayName;
  final String description;
  final int nativeContext;
  final String nativeContextLabel;
  final bool recommended;
  final String? recommendedReason;
  final bool downloaded;
  final String? downloadedModelId;
  final String? downloadedQuant;
  final bool mtp;
  final bool vision;
  final bool needsEngine;
  final String? minEngine;

  /// False: even the most compact build exceeds GPU + system memory.
  final bool fits;
  final int sizeBytes;
  final String sizeLabel;
  final String fitSummary;
  final String? fitDetail;

  /// The variant this machine would download (only when [fits]).
  final String? modelId;
  final String? quant;
  final bool? quantValidated;
  final int? variantCount;
  final String? quantReason;
  final int? startWindow;
  final String? startWindowLabel;
  final bool? spilled;

  factory LocalCatalogEntry.fromJson(Map<String, Object?> j) =>
      LocalCatalogEntry(
        id: _str(j['id']) ?? '',
        displayName: _str(j['display_name']) ?? _str(j['id']) ?? '',
        description: _str(j['description']) ?? '',
        nativeContext: _int(j['native_context']),
        nativeContextLabel: _str(j['native_context_label']) ?? '',
        recommended: _bool(j['recommended']),
        recommendedReason: _str(j['recommended_reason']),
        downloaded: _bool(j['downloaded']),
        downloadedModelId: _str(j['downloaded_model_id']),
        downloadedQuant: _str(j['downloaded_quant']),
        mtp: _bool(j['mtp']),
        vision: _bool(j['vision']),
        needsEngine: _bool(j['needs_engine']),
        minEngine: _str(j['min_engine']),
        fits: _bool(j['fits']),
        sizeBytes: _int(j['size_bytes']),
        sizeLabel: _str(j['size_label']) ?? '',
        fitSummary: _str(j['fit_summary']) ?? '',
        fitDetail: _str(j['fit_detail']),
        modelId: _str(j['model_id']),
        quant: _str(j['quant']),
        quantValidated: j['quant_validated'] is bool
            ? j['quant_validated'] as bool
            : null,
        variantCount: _intOrNull(j['variant_count']),
        quantReason: _str(j['quant_reason']),
        startWindow: _intOrNull(j['start_window']),
        startWindowLabel: _str(j['start_window_label']),
        spilled: j['spilled'] is bool ? j['spilled'] as bool : null,
      );
}

/// A long-running job (`_job_view`): download, runtime install, quickstart,
/// activate.
@immutable
class LocalModelJob {
  const LocalModelJob({
    required this.jobId,
    this.kind = '',
    this.target = '',
    this.modelId,
    this.status = 'running',
    this.phase = 'starting',
    this.detail = '',
    this.totalBytes,
    this.doneBytes = 0,
    this.startedAt = 0,
    this.error,
    this.pauseRequested = false,
    this.canPause = false,
    this.canResume = false,
    this.percent,
    this.bytesPerSec,
    this.etaSeconds,
  });

  final String jobId;

  /// `model-download` | `runtime-install` | `quickstart` | `model-activate`.
  final String kind;
  final String target;
  final String? modelId;

  /// `running` | `paused` | `done` | `error`.
  final String status;
  final String phase;
  final String detail;
  final int? totalBytes;
  final int doneBytes;
  final double startedAt;
  final String? error;
  final bool pauseRequested;
  final bool canPause;
  final bool canResume;
  final int? percent;
  final double? bytesPerSec;
  final int? etaSeconds;

  bool get isActive => status == 'running' || status == 'paused';
  bool get isPaused => status == 'paused';
  bool get isDone => status == 'done';
  bool get isError => status == 'error';

  double? get fraction {
    final total = totalBytes;
    if (total == null || total <= 0) return null;
    return (doneBytes / total).clamp(0.0, 1.0);
  }

  factory LocalModelJob.fromJson(Map<String, Object?> j) => LocalModelJob(
    jobId: _str(j['job_id']) ?? '',
    kind: _str(j['kind']) ?? '',
    target: _str(j['target']) ?? '',
    modelId: _str(j['model_id']),
    status: _str(j['status']) ?? 'running',
    phase: _str(j['phase']) ?? '',
    detail: _str(j['detail']) ?? '',
    totalBytes: _intOrNull(j['total_bytes']),
    doneBytes: _int(j['done_bytes']),
    startedAt: _doubleOrNull(j['started_at']) ?? 0,
    error: _str(j['error']),
    pauseRequested: _bool(j['pause_requested']),
    canPause: _bool(j['can_pause']),
    canResume: _bool(j['can_resume']),
    percent: _intOrNull(j['percent']),
    bytesPerSec: _doubleOrNull(j['bytes_per_sec']),
    etaSeconds: _intOrNull(j['eta_seconds']),
  );
}

/// Reply of a job-starting POST (`download`, `download-browsed`,
/// `runtime/install`, `quickstart`, `activate`).
@immutable
class LocalJobStart {
  const LocalJobStart({
    this.jobId,
    this.modelId,
    this.alreadyDownloaded = false,
    this.raw = const {},
  });

  /// Null when nothing had to run (`already_downloaded`).
  final String? jobId;
  final String? modelId;
  final bool alreadyDownloaded;
  final Map<String, Object?> raw;

  factory LocalJobStart.fromJson(Map<String, Object?> j) => LocalJobStart(
    jobId: _str(j['job_id']),
    modelId: _str(j['model_id']),
    alreadyDownloaded: _bool(j['already_downloaded']),
    raw: j,
  );
}

/// `GET /api/local-models/search` hit (`HFModelHit`).
@immutable
class HfModelHit {
  const HfModelHit({
    required this.repo,
    this.downloads = 0,
    this.likes = 0,
    this.updated = '',
    this.gated = false,
  });

  final String repo;
  final int downloads;
  final int likes;
  final String updated;
  final bool gated;

  factory HfModelHit.fromJson(Map<String, Object?> j) => HfModelHit(
    repo: _str(j['repo']) ?? '',
    downloads: _int(j['downloads']),
    likes: _int(j['likes']),
    updated: _str(j['updated']) ?? '',
    gated: _bool(j['gated']),
  );
}

/// `GET /api/local-models/search/files` group (`HFFileGroup`).
@immutable
class HfFileGroup {
  const HfFileGroup({
    required this.label,
    required this.paths,
    this.totalBytes = 0,
    this.fit = 'unknown',
  });

  final String label;

  /// Repo-relative; every part of a split GGUF, in order.
  final List<String> paths;
  final int totalBytes;

  /// `fits-gpu` | `needs-ram` | `too-big` | `unknown`.
  final String fit;

  factory HfFileGroup.fromJson(Map<String, Object?> j) => HfFileGroup(
    label: _str(j['label']) ?? '',
    paths: j['paths'] is List
        ? (j['paths'] as List).whereType<String>().toList(growable: false)
        : const [],
    totalBytes: _int(j['total_bytes']),
    fit: _str(j['fit']) ?? 'unknown',
  );
}

class LocalModelsApiException implements Exception {
  LocalModelsApiException(this.statusCode, this.detail);

  final int statusCode;
  final String detail;

  /// The managed Hermes predates the local-models router.
  bool get notAvailable => statusCode == 404 && detail == 'Not Found';

  @override
  String toString() => detail.isEmpty ? 'HTTP $statusCode' : detail;
}

/// The local-models surface the UI drives. [LocalModelsClient] talks to the
/// managed Hermes; tests substitute a fake.
abstract interface class LocalModelsApi {
  Future<LocalModelsStatus> status();
  Future<LocalHardware> hardware();
  Future<List<LocalCatalogEntry>> catalog();
  Future<List<LocalModelJob>> jobs();
  Future<LocalModelJob> job(String jobId);
  Future<List<HfModelHit>> search(String query, {int limit = 20});
  Future<List<HfFileGroup>> searchFiles(String repo);
  Future<LocalJobStart> installRuntime({String? backend});
  Future<LocalJobStart> download(String modelId);
  Future<bool> pauseDownload(String jobId);
  Future<bool> resumeDownload(String jobId);
  Future<LocalJobStart> quickstart({String? modelId});
  Future<void> server({required bool start});
  Future<void> eject(String modelId);
  Future<LocalJobStart> activate(String modelId);
  Future<LocalJobStart> downloadBrowsed(String repo, List<String> paths);
  Future<String?> sideload(String path);
  Future<void> deleteModel(String modelId);
}

class LocalModelsClient implements LocalModelsApi {
  LocalModelsClient({
    required this.port,
    required this._token,
    http.Client? client,
    this.timeout = const Duration(seconds: 30),
  }) : _client = client ?? http.Client(),
       _ownsClient = client == null;

  final int port;
  final String _token;
  final http.Client _client;
  final bool _ownsClient;
  final Duration timeout;

  Uri _uri(String path, [Map<String, String>? query]) => Uri(
    scheme: 'http',
    host: '127.0.0.1',
    port: port,
    path: '/api/local-models/$path',
    queryParameters: query,
  );

  Map<String, String> get _headers => {
    'Authorization': 'Bearer $_token',
    'Accept': 'application/json',
  };

  Future<Map<String, Object?>> _decode(http.Response res) async {
    Object? body;
    try {
      body = res.body.isEmpty ? null : jsonDecode(res.body);
    } catch (_) {
      body = null;
    }
    if (res.statusCode < 200 || res.statusCode >= 300) {
      final detail = body is Map ? body['detail'] : null;
      throw LocalModelsApiException(
        res.statusCode,
        detail is String ? detail : (detail == null ? '' : jsonEncode(detail)),
      );
    }
    return _map(body);
  }

  Future<Map<String, Object?>> _get(
    String path, [
    Map<String, String>? query,
  ]) async => _decode(
    await _client.get(_uri(path, query), headers: _headers).timeout(timeout),
  );

  Future<Map<String, Object?>> _post(
    String path,
    Map<String, Object?> body,
  ) async => _decode(
    await _client
        .post(
          _uri(path),
          headers: {..._headers, 'Content-Type': 'application/json'},
          body: jsonEncode(body),
        )
        .timeout(timeout),
  );

  @override
  Future<LocalModelsStatus> status() async =>
      LocalModelsStatus.fromJson(await _get('status'));

  @override
  Future<LocalHardware> hardware() async =>
      LocalHardware.fromJson(await _get('hardware'));

  @override
  Future<List<LocalCatalogEntry>> catalog() async => _maps(
    (await _get('catalog'))['models'],
  ).map(LocalCatalogEntry.fromJson).toList(growable: false);

  @override
  Future<List<LocalModelJob>> jobs() async => _maps(
    (await _get('jobs'))['jobs'],
  ).map(LocalModelJob.fromJson).toList(growable: false);

  @override
  Future<LocalModelJob> job(String jobId) async =>
      LocalModelJob.fromJson(await _get('jobs/${Uri.encodeComponent(jobId)}'));

  @override
  Future<List<HfModelHit>> search(String query, {int limit = 20}) async {
    if (query.trim().isEmpty) return const [];
    return _maps(
      (await _get('search', {'q': query, 'limit': '$limit'}))['hits'],
    ).map(HfModelHit.fromJson).toList(growable: false);
  }

  @override
  Future<List<HfFileGroup>> searchFiles(String repo) async => _maps(
    (await _get('search/files', {'repo': repo}))['files'],
  ).map(HfFileGroup.fromJson).toList(growable: false);

  @override
  Future<LocalJobStart> installRuntime({String? backend}) async =>
      LocalJobStart.fromJson(
        await _post('runtime/install', {'backend': backend}),
      );

  @override
  Future<LocalJobStart> download(String modelId) async =>
      LocalJobStart.fromJson(await _post('download', {'model_id': modelId}));

  @override
  Future<bool> pauseDownload(String jobId) async =>
      _bool((await _post('download/pause', {'job_id': jobId}))['paused']);

  @override
  Future<bool> resumeDownload(String jobId) async =>
      _bool((await _post('download/resume', {'job_id': jobId}))['resumed']);

  @override
  Future<LocalJobStart> quickstart({String? modelId}) async =>
      LocalJobStart.fromJson(await _post('quickstart', {'model_id': modelId}));

  @override
  Future<void> server({required bool start}) async {
    await _post('server', {'action': start ? 'start' : 'stop'});
  }

  @override
  Future<void> eject(String modelId) async {
    await _post('eject', {'model_id': modelId});
  }

  @override
  Future<LocalJobStart> activate(String modelId) async =>
      LocalJobStart.fromJson(await _post('activate', {'model_id': modelId}));

  @override
  Future<LocalJobStart> downloadBrowsed(
    String repo,
    List<String> paths,
  ) async => LocalJobStart.fromJson(
    await _post('download-browsed', {'repo': repo, 'paths': paths}),
  );

  @override
  Future<String?> sideload(String path) async =>
      _str((await _post('sideload', {'path': path}))['model_id']);

  @override
  Future<void> deleteModel(String modelId) async {
    await _decode(
      await _client
          .delete(
            _uri('models/${Uri.encodeComponent(modelId)}'),
            headers: _headers,
          )
          .timeout(timeout),
    );
  }

  void close() {
    if (_ownsClient) _client.close();
  }
}
