/// The `manage_catalog` install card: the gateway opens a connection
/// operation (`connection.request`, `tui_gateway/contracts/
/// connectors_operation.py`) with one row per catalog plugin or hub skill,
/// drives it with `connection.update` frames, and the card answers each row
/// with `connection.respond` (approved or skipped). The host installs what
/// is approved into the row's target profile and reports the result on the
/// row. A plugin row that failed after the operation settled can be tried
/// again through the capabilities install (`plugins.manage`, catalog name,
/// that profile), as the Desktop's catalog-install-tool.tsx does.
///
/// Hosted connectors share this operation. The browser handles authorisation;
/// only a gateway snapshot can mark an app connected.
library;

import 'package:flutter/material.dart';

import '../l10n/l10n.dart';
import '../theme/hermes_theme.dart';
import '../widgets/markdown_link_handler.dart';

class CatalogEnvField {
  const CatalogEnvField({
    required this.name,
    required this.required,
    required this.secret,
    this.prompt,
  });

  final String name;
  final bool required;
  final bool secret;
  final String? prompt;
}

class CatalogServerError {
  const CatalogServerError(this.name, this.error);

  final String name;
  final String error;
}

String _appName(String slug) => slug
    .replaceFirst(RegExp(r'_mcp$'), '')
    .split(RegExp('[_-]'))
    .where((word) => word.isNotEmpty)
    .map((word) => word[0].toUpperCase() + word.substring(1))
    .join(' ');

/// One catalog or hosted connector target.
class CatalogRow {
  const CatalogRow({
    required this.name,
    required this.kind,
    required this.state,
    this.action,
    this.connectUrl,
    this.alias,
    this.instructions,
    this.connectionId,
    this.resolved = false,
    this.display,
    this.description,
    this.detail,
    this.tier,
    this.platforms = const [],
    this.repo,
    this.sha,
    this.scanStatus,
    this.scanSummary,
    this.requiresHermes,
    this.targetProfile,
    this.skill,
    this.enabled,
    this.missingEnv = const [],
    this.serverErrors = const [],
    this.requiredEnv = const [],
    this.approvedForce = false,
    this.approvedEnable = true,
    this.approvedRef,
    this.phase,
    this.tools = const [],
  });

  final String name;

  /// `plugin`, `skill`, `mcp` or `connector`.
  final String kind;
  final String? action;
  final String? connectUrl;
  final String? alias;
  final String? instructions;
  final String? connectionId;

  bool get connector => kind == 'connector';
  bool get awaitingConnection => state == 'pending' || state == 'initiated';
  bool get canReconnect => state == 'failed' || state == 'expired';
  bool get done => state == 'connected' || state == 'skipped';

  /// pending, initiated, connected, skipped, failed, expired, not_connected.
  final String state;
  final bool resolved;
  final String? display;
  final String? description;
  final String? detail;
  final String? tier;
  final List<String> platforms;
  final String? repo;
  final String? sha;
  final String? scanStatus;
  final String? scanSummary;
  final String? requiresHermes;
  final String? targetProfile;
  final String? skill;
  final bool? enabled;
  final List<String> missingEnv;
  final List<CatalogServerError> serverErrors;
  final List<CatalogEnvField> requiredEnv;
  final bool approvedForce;
  final bool approvedEnable;
  final String? approvedRef;

  /// The install step while the row is installing (`InstallPhase`:
  /// downloading, python_packages, loading_tools); the card words it.
  final String? phase;

  /// On an installed row: the tools that went live (`_installed_row`).
  final List<String> tools;

  String get title {
    if (connector) return _appName(name);
    return (display?.trim().isNotEmpty ?? false) ? display! : name;
  }

  /// The row waits on the user's Install or Skip.
  bool get waiting => state == 'pending';

  /// The host is installing the row (`initiated`). It offers no Install or
  /// Skip: the host takes initiated -> skipped from the user and then drops
  /// the finished install, so a Skip here would hide a plugin that lands.
  bool get installing => state == 'initiated';

  static String? _string(Object? value) =>
      value is String && value.trim().isNotEmpty ? value.trim() : null;

  static List<String> _strings(Object? value) => value is List
      ? [
          for (final item in value)
            if (item is String && item.trim().isNotEmpty) item.trim(),
        ]
      : const [];

  static CatalogRow? parse(Object? raw) {
    if (raw is! Map) return null;
    final kind = raw['kind'];
    final name = _string(raw['name']);
    if (!const {'plugin', 'skill', 'mcp', 'connector'}.contains(kind) ||
        name == null) {
      return null;
    }
    final scan = raw['scan'];
    final approved = raw['approved'];
    return CatalogRow(
      name: name,
      kind: kind as String,
      action: _string(raw['action']),
      connectUrl: _string(raw['connect_url']),
      alias: _string(raw['alias']),
      instructions: _string(raw['instructions']),
      connectionId: _string(raw['connection_id']),
      state: _string(raw['state']) ?? 'pending',
      resolved: raw['resolved'] == true,
      display: _string(raw['display']),
      description: _string(raw['description']),
      detail: _string(raw['detail']),
      tier: _string(raw['tier']),
      platforms: _strings(raw['platforms']),
      repo: _string(raw['repo']),
      sha: _string(raw['sha']),
      scanStatus: scan is Map ? _string(scan['status']) : null,
      scanSummary: scan is Map ? _string(scan['summary']) : null,
      requiresHermes: _string(raw['requires_hermes']),
      targetProfile: _string(raw['target_profile']),
      skill: _string(raw['skill']),
      enabled: raw['enabled'] is bool ? raw['enabled'] as bool : null,
      missingEnv: _strings(raw['missing_env']),
      serverErrors: [
        if (raw['server_errors'] is List)
          for (final error in raw['server_errors'] as List)
            if (error is Map && _string(error['name']) != null)
              CatalogServerError(
                _string(error['name'])!,
                _string(error['error']) ?? '',
              ),
      ],
      requiredEnv: [
        if (raw['required_env'] is List)
          for (final field in raw['required_env'] as List)
            if (field is Map && _string(field['name']) != null)
              CatalogEnvField(
                name: _string(field['name'])!,
                required: field['required'] == true,
                secret: field['secret'] != false,
                prompt: _string(field['prompt']),
              ),
      ],
      approvedForce: approved is Map && approved['force'] == true,
      approvedEnable: !(approved is Map && approved['enable'] == false),
      approvedRef: approved is Map ? _string(approved['ref']) : null,
      phase: _string(raw['phase']),
      tools: _strings(raw['tools']),
    );
  }
}

/// One open catalog operation, as its newest frame describes it.
class CatalogOperation {
  const CatalogOperation({
    required this.opId,
    required this.seq,
    required this.rows,
    required this.settled,
    this.toolCallId,
    this.suggested,
    this.deadlineAt,
  });

  final String opId;
  final int seq;
  final List<CatalogRow> rows;
  final bool settled;
  final String? toolCallId;
  final List<String>? suggested;
  final double? deadlineAt;

  /// The operation a `connection.request` or `connection.update` payload
  /// describes. A display update may omit the original suggestions.
  static CatalogOperation? parse(
    Map<String, dynamic> payload, {
    CatalogOperation? previous,
  }) {
    final opId = payload['op_id'];
    final seq = payload['seq'];
    final targets = payload['targets'];
    if (opId is! String || opId.isEmpty || seq is! num || targets is! List) {
      return null;
    }
    final rows = [for (final target in targets) ?CatalogRow.parse(target)];
    final display = payload['display'];
    final same = previous?.opId == opId;
    List<String>? suggested;
    if (targets.isEmpty) {
      if (display is Map) {
        suggested = CatalogRow._strings(display['suggested']);
      } else if (same) {
        suggested = previous?.suggested;
      }
    }
    if (rows.isEmpty && suggested == null) return null;
    // A bare connector name without an action is not a connection request.
    if (!same &&
        rows.isNotEmpty &&
        rows.every((row) => row.connector && row.action == null)) {
      return null;
    }
    final deadline = payload['deadline_at'];
    final toolCallId = payload['tool_call_id'];
    return CatalogOperation(
      opId: opId,
      seq: seq.toInt(),
      rows: List.unmodifiable(rows),
      suggested: suggested,
      deadlineAt: deadline is num ? deadline.toDouble() : null,
      settled: payload['settled'] == true || payload['settled_at'] != null,
      toolCallId: toolCallId is String && toolCallId.isNotEmpty
          ? toolCallId
          : null,
    );
  }

  /// [current] advanced by a frame: a frame of the same operation moves the
  /// card only when its seq is newer. Only a `connection.request` ([opens])
  /// starts another operation; an update for one this chat never saw opens
  /// nothing.
  static CatalogOperation? merge(
    CatalogOperation? current,
    Map<String, dynamic> payload, {
    required bool opens,
  }) {
    final next = parse(payload, previous: current);
    if (next == null) return current;
    if (current == null || current.opId != next.opId) {
      return opens ? next : current;
    }
    if (next.seq <= current.seq) return current;
    return CatalogOperation(
      opId: next.opId,
      seq: next.seq,
      rows: next.rows,
      settled: next.settled,
      suggested: next.suggested,
      deadlineAt: next.deadlineAt ?? current.deadlineAt,
      toolCallId: next.toolCallId ?? current.toolCallId,
    );
  }

  /// Continue: end the operation now with whatever is unresolved
  /// (Desktop's continueConnectionRequest; the host settles it with
  /// `SettleReason.continue_`).
  static const Map<String, dynamic> continueAnswer = {'settled_by': 'continue'};

  /// Whether a row still needs something from the user or the host.
  bool get unresolved =>
      suggested != null ||
      rows.any((row) => row.connector ? !row.done : !row.resolved);

  /// The card's answer for one row (`ConnectionAnswer`).
  static Map<String, dynamic> answer(
    CatalogRow row, {
    required bool approve,
    Map<String, String>? env,
  }) => {
    'targets': [
      {
        'name': row.name,
        'status': approve ? 'approved' : 'skipped',
        if (approve && env != null && env.isNotEmpty) 'env': env,
      },
    ],
  };
}

/// What a post-settlement Try again reported.
class CatalogRetryResult {
  const CatalogRetryResult({required this.ok, this.message});

  final bool ok;
  final String? message;
}

typedef CatalogRespond = Future<bool> Function(Map<String, dynamic> answer);
typedef CatalogRetry = Future<CatalogRetryResult> Function(CatalogRow row);

/// The catalog install card for one chat, drawn above the composer.
class CatalogInstallCard extends StatefulWidget {
  const CatalogInstallCard({
    super.key,
    required this.operation,
    required this.respond,
    this.openLink = launchExternalWebLink,
    this.reconnect,
    this.wake,
    this.retry,
    this.onDismiss,
  });

  final CatalogOperation operation;
  final CatalogRespond respond;
  final Future<bool> Function(Uri) openLink;
  final Future<bool> Function(CatalogRow)? reconnect;
  final Future<void> Function()? wake;

  /// Installs a failed plugin row again after the operation settled.
  final CatalogRetry? retry;

  /// Hides a settled card.
  final VoidCallback? onDismiss;

  @override
  State<CatalogInstallCard> createState() => _CatalogInstallCardState();
}

class _CatalogInstallCardState extends State<CatalogInstallCard>
    with WidgetsBindingObserver {
  final _opened = <String>{};
  final _busy = <String>{};
  bool _hasLaunched = false;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state == AppLifecycleState.resumed &&
        _hasLaunched &&
        !widget.operation.settled) {
      widget.wake?.call();
    }
  }

  /// The seq each row's answer was sent at; its buttons stay held until a
  /// newer frame of the operation arrives, so a second tap cannot answer
  /// twice.
  final _sentAt = <String, int>{};
  final _retried = <String, CatalogRetryResult>{};
  final _retrying = <String>{};
  final _env = <String, TextEditingController>{};
  String? _error;

  /// The seq Continue was sent at; held until a newer frame.
  int? _continuedAt;

  @override
  void didUpdateWidget(CatalogInstallCard oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (widget.operation.seq > oldWidget.operation.seq &&
        widget.operation.rows.any((row) => row.connector)) {
      _error = null;
    }
    if (oldWidget.operation.opId != widget.operation.opId) {
      _opened.clear();
      _hasLaunched = false;
      _busy.clear();
      _sentAt.clear();
      _retried.clear();
      _retrying.clear();
      _continuedAt = null;
      _error = null;
    }
  }

  Future<void> _continue([
    Map<String, dynamic> answer = CatalogOperation.continueAnswer,
  ]) async {
    final id = widget.operation.opId;
    final seq = widget.operation.seq;
    setState(() {
      _continuedAt = seq;
      _error = null;
    });
    var sent = false;
    try {
      sent = await widget.respond(answer);
    } catch (_) {
      sent = false;
    }
    if (!mounted ||
        sent ||
        widget.operation.opId != id ||
        _continuedAt != seq) {
      return;
    }
    setState(() {
      _continuedAt = null;
      _error = context.sharedL10n.catalog_send_failed;
    });
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    for (final controller in _env.values) {
      controller.dispose();
    }
    super.dispose();
  }

  TextEditingController _field(CatalogRow row, CatalogEnvField field) => _env
      .putIfAbsent('${row.name}\u0000${field.name}', TextEditingController.new);

  Future<void> _answer(CatalogRow row, {required bool approve}) async {
    final seq = widget.operation.seq;
    final env = <String, String>{
      for (final field in row.requiredEnv)
        if (_field(row, field).text.trim().isNotEmpty)
          field.name: _field(row, field).text.trim(),
    };
    setState(() {
      _sentAt[row.name] = seq;
      _error = null;
    });
    var sent = false;
    try {
      sent = await widget.respond(
        CatalogOperation.answer(row, approve: approve, env: env),
      );
    } catch (_) {
      sent = false;
    }
    if (!mounted) return;
    if (!sent) {
      setState(() {
        _sentAt.remove(row.name);
        _error = context.sharedL10n.catalog_send_failed;
      });
    }
  }

  Future<void> _retry(CatalogRow row) async {
    final retry = widget.retry;
    if (retry == null) return;
    setState(() => _retrying.add(row.name));
    CatalogRetryResult result;
    try {
      result = await retry(row);
    } catch (error) {
      result = CatalogRetryResult(ok: false, message: '$error');
    }
    if (!mounted) return;
    setState(() {
      _retrying.remove(row.name);
      _retried[row.name] = result;
    });
  }

  String _state(CatalogRow row, {required bool settled}) {
    final l = context.sharedL10n;
    return switch (row.state) {
      'connected' =>
        row.enabled == false ? l.catalog_installed_off : l.catalog_installed,
      'skipped' => l.catalog_skipped,
      'failed' || 'expired' || 'not_connected' => l.catalog_not_installed,
      // A settled operation installs nothing more.
      _ when settled => l.catalog_not_installed,
      'initiated' => l.catalog_installing,
      _ => l.catalog_waiting,
    };
  }

  /// The host's scan verdict in the app language (Desktop's
  /// catalogInstall.scan); a verdict this build does not know is shown as
  /// the host wrote it.
  String _scanStatus(String status) {
    final l = context.sharedL10n;
    return switch (status) {
      'passed' => l.catalog_scan_passed,
      'warnings' => l.catalog_scan_warnings,
      'failed' => l.catalog_scan_failed,
      _ => status,
    };
  }

  /// A platform as people write it (Desktop's platformName).
  static String _platformName(String platform) =>
      switch (platform.toLowerCase()) {
        'darwin' || 'macos' => 'macOS',
        'linux' => 'Linux',
        'windows' => 'Windows',
        _ => platform,
      };

  /// The host's install step, worded; null for a step this build does not
  /// know.
  String? _phase(CatalogRow row) {
    final l = context.sharedL10n;
    return switch (row.phase) {
      'downloading' => l.catalog_phase_downloading,
      'python_packages' => l.catalog_phase_python_packages,
      'loading_tools' => l.catalog_phase_loading_tools,
      _ => null,
    };
  }

  Future<void> _connect(CatalogRow row) async {
    final op = widget.operation;
    if (op.settled || _busy.contains(row.name)) return;
    setState(() {
      _busy.add(row.name);
      _error = null;
    });
    var ok = false;
    try {
      if (row.canReconnect) {
        ok = await widget.reconnect!(row);
      } else {
        final raw = row.connectUrl!;
        final uri = Uri.tryParse(raw);
        if (uri != null &&
            uri.scheme == 'https' &&
            uri.host.isNotEmpty &&
            uri.userInfo.isEmpty &&
            !RegExp(r'[\s\x00-\x1f\x7f\\]').hasMatch(raw)) {
          ok = await widget.openLink(uri);
        }
      }
    } catch (_) {
      // Launcher and gateway errors can contain the authorisation URL.
    }
    if (!mounted || widget.operation.opId != op.opId) return;
    setState(() {
      _busy.remove(row.name);
      if (ok && !row.canReconnect) {
        _hasLaunched = true;
        _opened.add(row.name);
      }
      if (ok && row.canReconnect) _opened.remove(row.name);
      if (!ok && widget.operation.seq == op.seq) {
        final l = context.sharedL10n;
        _error = row.canReconnect
            ? l.connector_card_retry_failed
            : l.connector_card_link_failed;
      }
    });
  }

  Widget _spinner(String label) => SizedBox.square(
    dimension: 16,
    child: CircularProgressIndicator(
      value: MediaQuery.disableAnimationsOf(context) ? 0.75 : null,
      strokeWidth: 2,
      semanticsLabel: label,
    ),
  );

  Widget _connectorRow(CatalogRow row) {
    final l = context.sharedL10n;
    final text = Theme.of(context).textTheme;
    final op = widget.operation;
    final waiting =
        !op.settled && row.awaitingConnection && _opened.contains(row.name);
    final busy = _busy.contains(row.name);
    final held = busy || (_continuedAt ?? -1) >= op.seq;
    final connected = row.state == 'connected';
    return Padding(
      key: Key('connector-row-${row.name}'),
      padding: const EdgeInsets.symmetric(vertical: 6),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(row.title, style: text.titleSmall),
          if (row.detail != null) Text(row.detail!, style: text.bodySmall),
          if (row.instructions != null)
            Text(row.instructions!, style: text.bodySmall),
          const SizedBox(height: 4),
          if (waiting)
            Wrap(
              spacing: 6,
              crossAxisAlignment: WrapCrossAlignment.center,
              children: [
                ExcludeSemantics(child: _spinner(l.connector_card_waiting)),
                Text(l.connector_card_waiting, style: text.labelLarge),
              ],
            )
          else if (op.settled || !row.awaitingConnection)
            Text(
              switch (row.state) {
                'connected' => l.connector_card_connected,
                'skipped' => l.connector_card_skipped,
                _ => l.connector_card_not_connected,
              },
              style: connected
                  ? text.labelLarge?.copyWith(
                      color: HermesTokens.of(context).success,
                    )
                  : text.labelLarge,
            ),
          if (connected && row.alias != null)
            Text(
              l.connector_card_connected_as(row.alias!),
              style: text.bodySmall,
            ),
          if (!op.settled && row.awaitingConnection)
            FilledButton(
              style: FilledButton.styleFrom(minimumSize: const Size(64, 44)),
              onPressed: held || row.connectUrl == null
                  ? null
                  : () => _connect(row),
              child: Text(
                l.connector_card_connect,
                semanticsLabel: '${l.connector_card_connect}: ${row.title}',
              ),
            )
          else if (!op.settled && row.canReconnect)
            TextButton(
              style: TextButton.styleFrom(minimumSize: const Size(64, 44)),
              onPressed: held || widget.reconnect == null
                  ? null
                  : () => _connect(row),
              child: busy
                  ? _spinner(l.connector_card_retry)
                  : Text(
                      l.connector_card_retry,
                      semanticsLabel: '${l.connector_card_retry}: ${row.title}',
                    ),
            ),
        ],
      ),
    );
  }

  Widget _row(CatalogRow row) {
    final l = context.sharedL10n;
    final theme = Theme.of(context);
    final operation = widget.operation;
    final held =
        (_sentAt[row.name] ?? -1) >= operation.seq ||
        _retrying.contains(row.name);
    final retried = _retried[row.name];
    final canAnswer = !operation.settled && row.waiting;
    final installing = !operation.settled && row.installing;
    final phase = installing ? _phase(row) : null;
    final failed = row.state == 'failed' && retried?.ok != true;
    final small = theme.textTheme.bodySmall;
    return Padding(
      key: Key('catalog-row-${row.name}'),
      padding: const EdgeInsets.symmetric(vertical: 6),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Wrap(
            spacing: 6,
            runSpacing: 4,
            crossAxisAlignment: WrapCrossAlignment.center,
            children: [
              Text(row.title, style: theme.textTheme.titleSmall),
              Chip(
                visualDensity: VisualDensity.compact,
                label: Text(switch (row.kind) {
                  'plugin' => l.catalog_kind_plugin,
                  'skill' => l.catalog_kind_skill,
                  _ => l.catalog_kind_mcp,
                }),
              ),
              if (row.tier != null)
                Chip(
                  visualDensity: VisualDensity.compact,
                  label: Text(switch (row.tier) {
                    'official' => l.catalog_tier_official,
                    'verified' => l.catalog_tier_verified,
                    _ => l.catalog_tier_community,
                  }),
                ),
              for (final platform in row.platforms)
                Chip(
                  visualDensity: VisualDensity.compact,
                  label: Text(_platformName(platform)),
                ),
            ],
          ),
          if (row.description != null) Text(row.description!),
          if (row.repo != null)
            Text(
              row.sha == null
                  ? row.repo!
                  : l.catalog_source(
                      row.repo!,
                      row.sha!.length > 7 ? row.sha!.substring(0, 7) : row.sha!,
                    ),
              style: small,
            ),
          if (row.scanStatus != null)
            Text(
              l.catalog_scan(
                _scanStatus(row.scanStatus!),
                row.scanSummary ?? '',
              ),
              key: Key('catalog-scan-${row.name}'),
              style: small,
            ),
          if (row.requiresHermes != null)
            Text(l.catalog_requires_hermes(row.requiresHermes!), style: small),
          if (canAnswer)
            for (final field in row.requiredEnv)
              TextField(
                key: Key('catalog-env-${row.name}-${field.name}'),
                controller: _field(row, field),
                obscureText: field.secret,
                enabled: !held,
                decoration: InputDecoration(
                  labelText: field.prompt ?? field.name,
                  isDense: true,
                ),
              ),
          const SizedBox(height: 4),
          Text(
            retried?.ok == true
                ? l.catalog_installed
                : _state(row, settled: operation.settled),
            key: Key('catalog-state-${row.name}'),
            style: theme.textTheme.labelLarge,
          ),
          if (installing) ...[
            const SizedBox(height: 4),
            LinearProgressIndicator(
              key: Key('catalog-progress-${row.name}'),
              minHeight: 2,
              semanticsLabel: l.catalog_installing,
            ),
            if (phase != null)
              Text(phase, key: Key('catalog-phase-${row.name}'), style: small),
          ],
          if (row.detail != null && retried == null)
            Text(row.detail!, key: Key('catalog-detail-${row.name}')),
          if (retried?.message != null)
            Text(retried!.message!, key: Key('catalog-retry-${row.name}')),
          if (row.state == 'connected' && row.tools.isNotEmpty)
            Text(
              l.catalog_tool_count(row.tools.length),
              key: Key('catalog-tools-${row.name}'),
              style: small,
            ),
          if (row.skill != null) Text(l.catalog_skill_ready(row.skill!)),
          if (row.missingEnv.isNotEmpty)
            Text(l.catalog_missing_env(row.missingEnv.join(', '))),
          for (final error in row.serverErrors)
            Text(l.catalog_server_error(error.name, error.error)),
          if (canAnswer)
            Wrap(
              spacing: 8,
              children: [
                FilledButton(
                  key: Key('catalog-install-${row.name}'),
                  onPressed: held ? null : () => _answer(row, approve: true),
                  child: Text(l.catalog_install),
                ),
                TextButton(
                  key: Key('catalog-skip-${row.name}'),
                  onPressed: held ? null : () => _answer(row, approve: false),
                  child: Text(l.ng_skip),
                ),
              ],
            )
          else if (failed &&
              (!operation.settled ||
                  (row.kind == 'plugin' && widget.retry != null)))
            TextButton(
              key: Key('catalog-retry-button-${row.name}'),
              onPressed: held
                  ? null
                  : operation.settled
                  ? () => _retry(row)
                  : () => _answer(row, approve: true),
              child: Text(l.ng_try_again),
            ),
        ],
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final l = context.sharedL10n;
    final operation = widget.operation;
    final connectors = operation.rows.where((row) => row.connector);
    final display = operation.suggested;
    final hasApps = display != null || connectors.isNotEmpty;
    final remaining = connectors.where((row) => !row.done);
    final skip = [
      for (final row in remaining)
        if (row.awaitingConnection || row.canReconnect)
          {'name': row.name, 'status': 'skipped'},
    ];
    final profile = operation.rows
        .map((row) => row.targetProfile)
        .whereType<String>()
        .firstOrNull;
    // Above the composer the card may not take the whole pane: on a phone
    // it scrolls within at most two fifths of the screen.
    return Card(
      key: Key('catalog-card-${operation.opId}'),
      margin: const EdgeInsets.fromLTRB(12, 6, 12, 6),
      child: ConstrainedBox(
        constraints: BoxConstraints(
          maxHeight: MediaQuery.sizeOf(context).height * 0.4,
        ),
        child: SingleChildScrollView(
          padding: const EdgeInsets.all(12),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            mainAxisSize: MainAxisSize.min,
            children: [
              if (connectors.isNotEmpty)
                Text(
                  l.connector_card_title,
                  style: Theme.of(context).textTheme.titleMedium,
                ),
              if (display != null) ...[
                Text(l.connector_card_display),
                for (final slug in display)
                  Text(
                    _appName(slug),
                    style: Theme.of(context).textTheme.titleSmall,
                  ),
              ],
              for (final row in operation.rows)
                if (row.connector) _connectorRow(row) else _row(row),
              if (!operation.settled &&
                  (display != null || remaining.isNotEmpty))
                Align(
                  alignment: AlignmentDirectional.centerStart,
                  child: TextButton(
                    style: TextButton.styleFrom(
                      minimumSize: const Size(64, 44),
                    ),
                    onPressed:
                        (_continuedAt ?? -1) >= operation.seq ||
                            _busy.isNotEmpty
                        ? null
                        : () => _continue(
                            skip.isEmpty
                                ? CatalogOperation.continueAnswer
                                : {'targets': skip},
                          ),
                    child: Text(
                      display != null
                          ? l.connector_card_continue
                          : connectors.any((row) => row.done)
                          ? l.connector_card_skip_rest
                          : l.connector_card_not_now,
                    ),
                  ),
                )
              else if (!operation.settled && operation.unresolved)
                Align(
                  alignment: AlignmentDirectional.centerStart,
                  child: TextButton(
                    key: const Key('catalog-continue'),
                    onPressed: (_continuedAt ?? -1) >= operation.seq
                        ? null
                        : () => _continue(),
                    child: Text(l.ng_continue),
                  ),
                ),
              if (profile != null)
                Text(
                  l.catalog_target_profile(profile),
                  key: const Key('catalog-target-profile'),
                  style: Theme.of(context).textTheme.bodySmall,
                ),
              if (_error != null && !(operation.settled && hasApps))
                Text(
                  _error!,
                  style: TextStyle(color: Theme.of(context).colorScheme.error),
                ),
              if (operation.settled && widget.onDismiss != null)
                Align(
                  alignment: AlignmentDirectional.centerEnd,
                  child: TextButton(
                    key: const Key('catalog-dismiss'),
                    style: hasApps
                        ? TextButton.styleFrom(minimumSize: const Size(64, 44))
                        : null,
                    onPressed: widget.onDismiss,
                    child: Text(l.ng_dismiss),
                  ),
                ),
            ],
          ),
        ),
      ),
    );
  }
}
