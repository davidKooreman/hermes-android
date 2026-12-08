// Native background-work registration for the on-device Hermes account.
//
// While the user has enabled "Keep working in background for cloud models",
// every running cloud-model turn and every confirmed non-local autonomous job
// on the device account is registered with the native runtime
// (`setBackgroundWork`). The native side holds the `:local_hermes` foreground
// service while at least one unit is registered, and refuses its own
// trim/finish stops meanwhile. On-device-model work never registers.
import 'dart:async';
import 'dart:convert';

import 'package:flutter/foundation.dart';

import '../../core/services/local_runtime_platform.dart';
import 'local_background_controller.dart';
import 'model_capabilities.dart';
import 'nextgen_gateway.dart';

/// Sets one unit of native background work active/inactive; true when the
/// native side accepted it.
typedef LocalBackgroundWorkSetter =
    Future<bool> Function(String workId, {required bool active, String? label});

@immutable
class LocalBackgroundWorkItem {
  const LocalBackgroundWorkItem(this.id, this.label);
  final String id;
  final String label;
}

/// One account's chats as [localCloudWorkItems] needs them.
@immutable
class LocalWorkAccount {
  const LocalWorkAccount({
    required this.connectionId,
    required this.isLocalDevice,
    required this.chats,
  });
  final String connectionId;
  final bool isLocalDevice;
  final Iterable<NgTrackedChat> chats;
}

/// Running chats on the device account whose current model is a cloud model.
/// A chat whose provider is not known yet (no `session.info`) is not claimed.
List<LocalBackgroundWorkItem> localCloudWorkItems(
  Iterable<LocalWorkAccount> accounts, {
  required String? Function(NgTrackedChat chat) providerOf,
}) {
  final items = <LocalBackgroundWorkItem>[];
  final seen = <String>{};
  for (final account in accounts) {
    if (!account.isLocalDevice) continue;
    for (final chat in account.chats) {
      if (!chat.running) continue;
      final provider = providerOf(chat)?.trim();
      if (provider == null || provider.isEmpty) continue;
      if (ngIsOnDeviceProvider(provider)) continue;
      final id =
          'chat:${account.connectionId}:${chat.storedId ?? chat.draftKey}';
      if (!seen.add(id)) continue;
      // Keep conversation titles and tool descriptions out of lock-screen
      // notifications; details remain inside Ares.
      items.add(LocalBackgroundWorkItem(id, 'Hermes is working'));
    }
  }
  return items;
}

/// Reads the authenticated Ares-owned runtime endpoint. The response contains
/// stable job IDs only, never prompts, task descriptions or credentials.
Future<List<LocalBackgroundWorkItem>> readLocalHermesBackgroundWork(
  NextGenGateway gateway,
) async {
  final profile = gateway.profile;
  final response = await gateway.dashboard.apiRequest(
    'GET',
    'local-runtime/background-work',
    queryParameters: profile == null ? null : {'profile': profile},
  );
  if (response.statusCode != 200) {
    throw StateError('background-work HTTP ${response.statusCode}');
  }
  final decoded = jsonDecode(response.body);
  final rows = decoded is Map ? decoded['work'] : null;
  if (rows is! List) throw const FormatException('background-work response');
  final items = <LocalBackgroundWorkItem>[];
  final seen = <String>{};
  for (final row in rows) {
    if (row is! Map) throw const FormatException('background-work row');
    final rawId = row['id'];
    final kind = row['kind'];
    if (rawId is! String ||
        rawId.isEmpty ||
        rawId.length > 512 ||
        kind is! String) {
      throw const FormatException('background-work identity');
    }
    if (!seen.add(rawId)) continue;
    // The server label is deliberately not consumed. Notification copy stays
    // generic even if a compromised endpoint returns private task text.
    items.add(LocalBackgroundWorkItem(rawId, 'Hermes is working'));
  }
  return items;
}

/// Reconciles two independent desired sets (visible cloud turns and the
/// server's autonomous-work ledger) into idempotent native work-ID calls.
///
/// Native calls are serialized and confirmed state is changed only after an
/// accepted reply. A refused call is retried within the same reconciliation;
/// subsequent polls/turn changes retry it again. Native IDs also retain their
/// existing six-hour expiry as a final backstop.
class LocalBackgroundWorkSync {
  LocalBackgroundWorkSync({
    LocalBackgroundWorkSetter? setWork,
    bool Function()? enabled,
  }) : _setWork = setWork ?? methodChannelSetBackgroundWork,
       _enabled =
           enabled ?? (() => LocalCloudBackgroundController.instance.enabled);

  static LocalBackgroundWorkSync instance = LocalBackgroundWorkSync();

  final LocalBackgroundWorkSetter _setWork;
  final bool Function() _enabled;

  Map<String, String> _cloudDesired = {};
  Map<String, String> _serverDesired = {};
  final Map<String, String> _confirmed = {};
  Object? _serverOwner;
  Future<void> _tail = Future.value();

  /// True while at least one native registration is confirmed active.
  bool get hasActiveWork => _confirmed.isNotEmpty;

  /// Completes when every queued native reconciliation has finished.
  Future<void> get idle => _tail;

  static Map<String, String> _byId(Iterable<LocalBackgroundWorkItem> items) => {
    for (final item in items)
      if (item.id.isNotEmpty) item.id: item.label,
  };

  /// Updates only the running-cloud-turn source.
  void sync(Iterable<LocalBackgroundWorkItem> items) {
    _cloudDesired = _byId(items);
    _reconcile();
  }

  /// Changes the account/socket observer authority. Work reported by the old
  /// owner is removed and any later old-owner observation is ignored.
  void beginServerOwner(Object owner) {
    if (identical(_serverOwner, owner)) return;
    _serverOwner = owner;
    _serverDesired = {};
    _reconcile();
  }

  void updateServerWork(Object owner, Iterable<LocalBackgroundWorkItem> items) {
    if (!identical(_serverOwner, owner)) return;
    _serverDesired = _byId(items);
    _reconcile();
  }

  void endServerOwner(Object owner) {
    if (!identical(_serverOwner, owner)) return;
    _serverOwner = null;
    _serverDesired = {};
    _reconcile();
  }

  /// Drops every desired registration on root/runtime-owner disposal. Calls
  /// already in the serialized queue settle before this cleanup runs.
  void clear() {
    _cloudDesired = {};
    _serverDesired = {};
    _serverOwner = null;
    _reconcile();
  }

  Map<String, String> get _desired {
    if (!_enabled()) return const {};
    return {..._cloudDesired, ..._serverDesired};
  }

  void _reconcile() {
    _tail = _tail.then((_) async {
      // Bound one enqueue so an unavailable platform cannot spin forever.
      // Polling supplies later reconciliations while autonomous work is live.
      for (var attempt = 0; attempt < 3; attempt++) {
        final desired = _desired;
        final removed = _confirmed.keys
            .where((id) => !desired.containsKey(id))
            .toList();
        final added = desired.keys
            .where((id) => !_confirmed.containsKey(id))
            .toList();
        if (removed.isEmpty && added.isEmpty) return;
        var progressed = false;
        for (final id in removed) {
          if (await _call(() => _setWork(id, active: false))) {
            _confirmed.remove(id);
            progressed = true;
          }
        }
        for (final id in added) {
          // A newer sync may have revoked this addition while an earlier native
          // call was in flight. Never resurrect a no-longer-desired work ID.
          final label = _desired[id];
          if (label == null) continue;
          if (await _call(() => _setWork(id, active: true, label: label))) {
            _confirmed[id] = label;
            progressed = true;
          }
        }
        if (!progressed) return;
      }
    });
  }

  Future<bool> _call(Future<bool> Function() call) async {
    try {
      return await call();
    } catch (_) {
      return false;
    }
  }
}

typedef LocalBackgroundWorkReader =
    Future<List<LocalBackgroundWorkItem>> Function();

/// Everything the monitor must capture about one exact account/gateway owner.
/// [socket] is read at every attempt and compared again after the await.
@immutable
class LocalBackgroundWorkBinding {
  const LocalBackgroundWorkBinding({
    required this.owner,
    required this.scope,
    required this.socket,
    required this.isValid,
    required this.read,
  });

  final Object owner;
  final String scope;
  final Object? Function() socket;
  final bool Function() isValid;
  final LocalBackgroundWorkReader read;
}

/// Polls the server-side ledger without overlapping reads. Results are fenced
/// by binding generation, exact owner and exact socket; errors publish an empty
/// autonomous set rather than leaving the last observation stuck true.
class LocalBackgroundWorkMonitor {
  LocalBackgroundWorkMonitor({
    LocalBackgroundWorkSync? sync,
    this.pollInterval = const Duration(seconds: 2),
  }) : _sync = sync ?? LocalBackgroundWorkSync.instance;

  final LocalBackgroundWorkSync _sync;
  final Duration pollInterval;

  LocalBackgroundWorkBinding? _binding;
  Timer? _timer;
  Future<void>? _inFlight;
  int _generation = 0;
  bool _disposed = false;

  void bind(LocalBackgroundWorkBinding? binding) {
    if (_disposed) return;
    final previous = _binding;
    final changed =
        !identical(previous?.owner, binding?.owner) ||
        previous?.scope != binding?.scope;
    _binding = binding;
    if (binding == null) {
      _generation++;
      _timer?.cancel();
      _timer = null;
      _sync.endServerOwner(this);
      return;
    }
    if (changed) {
      _generation++;
      // The monitor token stays the same across accounts. End it explicitly
      // so beginServerOwner cannot treat A→B as an unchanged observer and
      // retain A's jobs while B's first read is still in flight.
      _sync.endServerOwner(this);
      _sync.beginServerOwner(this);
      _timer?.cancel();
      _timer = Timer.periodic(pollInterval, (_) => unawaited(refresh()));
    }
    unawaited(refresh());
  }

  Future<void> refresh() {
    if (_disposed) return Future.value();
    final current = _inFlight;
    if (current != null) return current;
    late final Future<void> next;
    next = _read().whenComplete(() {
      if (identical(_inFlight, next)) _inFlight = null;
    });
    _inFlight = next;
    return next;
  }

  Future<void> _read() async {
    final binding = _binding;
    if (binding == null) return;
    final generation = _generation;
    final socket = binding.socket();
    if (socket == null || !binding.isValid()) {
      _publish(generation, binding, const []);
      return;
    }
    try {
      final items = await binding.read();
      if (generation != _generation ||
          _disposed ||
          !identical(_binding?.owner, binding.owner) ||
          !identical(socket, binding.socket()) ||
          !binding.isValid()) {
        return;
      }
      _publish(generation, binding, items);
    } catch (_) {
      if (generation == _generation &&
          identical(socket, binding.socket()) &&
          binding.isValid()) {
        _publish(generation, binding, const []);
      }
    }
  }

  void _publish(
    int generation,
    LocalBackgroundWorkBinding binding,
    Iterable<LocalBackgroundWorkItem> items,
  ) {
    if (generation != _generation ||
        _disposed ||
        !identical(_binding?.owner, binding.owner)) {
      return;
    }
    final seen = <String>{};
    _sync.updateServerWork(this, [
      for (final item in items)
        if (item.id.isNotEmpty && seen.add(item.id))
          LocalBackgroundWorkItem(
            'server:${binding.scope}:${item.id}',
            'Hermes is working',
          ),
    ]);
  }

  void dispose() {
    if (_disposed) return;
    _disposed = true;
    _generation++;
    _timer?.cancel();
    _timer = null;
    _binding = null;
    _sync.endServerOwner(this);
  }
}
