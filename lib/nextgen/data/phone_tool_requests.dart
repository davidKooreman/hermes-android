import 'dart:async';
import 'dart:convert';

import 'package:flutter/widgets.dart';

import '../../core/services/phone_use_platform.dart';
import '../../l10n/app_localizations.dart';
import '../nextgen_l10n.dart';
import 'nextgen_gateway.dart';

/// Answers `client.tool` server requests for the `phone` toolset — from the
/// on-device runtime or a remote Hermes, identically.
///
/// Only the chat that owns the request's session hands it here
/// (`ChatController._onServerRequest` already checked `draftOwnerCurrent` and
/// the session id). The broker then re-checks, after every await:
/// - [PhoneToolOwner.isCurrent]: that chat still owns the session/account, and
/// - [PhoneToolOwner.isOpen]: the exact raw request is still open on its
///   socket (not cancelled, answered elsewhere, or replaced A→B→A).
///
/// Outcomes always settle the request, never hang it: executed result, or a
/// refusal JSON for disabled/denied/approval timeout/app backgrounded. A
/// request nobody owns is left to the server's own deadline (`request.cancel`).
/// State-changing calls ask the user unless that category is "allow without
/// asking"; a REPLAYED state-changing request always asks (its first delivery
/// may already have acted). The Kotlin engine enforces safety again on its own.
class PhoneToolRequestBroker with WidgetsBindingObserver {
  PhoneToolRequestBroker({
    PhoneUsePlatform? platform,
    this.approvalTimeout = const Duration(seconds: 120),
    bool observeLifecycle = true,
  }) : _platformOverride = platform,
       _observeLifecycle = observeLifecycle; // ignore: prefer_initializing_formals

  static PhoneToolRequestBroker instance = PhoneToolRequestBroker();

  static const toolset = 'phone';

  final PhoneUsePlatform? _platformOverride;
  final bool _observeLifecycle;
  final Duration approvalTimeout;
  final Map<String, _Pending> _pending = {};
  bool _observing = false;

  PhoneUsePlatform get _platform =>
      _platformOverride ?? PhoneUsePlatform.instance;

  /// Approvals waiting on the user, by request id (for tests/diagnostics).
  @visibleForTesting
  Iterable<String> get pendingIds => _pending.keys;

  static bool handles(NgServerRequest req) => req.method == 'client.tool';

  /// Takes one owned `client.tool` request. Completes when it is settled or
  /// handed to the owner's approval card.
  Future<void> accept(NgServerRequest req, PhoneToolOwner owner) async {
    final p = req.params;
    final wire = p['tool']?.toString() ?? '';
    if (p['toolset']?.toString() != toolset || !PhoneTools.isKnown(wire)) {
      req.raw.fail(-32601, 'Ares does not execute this client tool');
      owner.settled(req.id);
      return;
    }
    final existing = _pending[req.id];
    if (existing != null) {
      // Redelivered (a chat re-attached after resume): show the same card to
      // the new owner; the original deadline keeps running.
      if (identical(existing.req.raw, req.raw)) {
        existing.owner = owner;
        owner.present(existing.call);
      }
      return;
    }
    final rawArgs = p['args'];
    final args = <String, Object?>{
      if (rawArgs is Map)
        for (final e in rawArgs.entries) e.key.toString(): e.value,
    };
    final timeoutMs = (args.remove('_timeout_ms') as num?)?.toInt() ?? 15000;
    final call = PhoneToolCall(
      requestId: req.id,
      wire: wire,
      args: args,
      timeout: Duration(milliseconds: timeoutMs.clamp(1000, 30000)),
    );

    final status = await _platform.status();
    if (!_live(req, owner)) return;
    final refusal = _precheck(status, wire);
    if (refusal != null) {
      _answer(req, owner, refusal);
      return;
    }
    final mustAsk =
        status.settings.requiresApproval(wire) ||
        (req.raw.replayed && PhoneTools.stateChanging.contains(wire));
    if (!mustAsk) {
      await _execute(req, owner, call);
      return;
    }
    final pending = _Pending(req, owner, call);
    _pending[req.id] = pending;
    pending.timer = Timer(approvalTimeout, () {
      if (_pending.remove(req.id) != pending) return;
      pending.owner.withdraw(req.id);
      _answer(req, pending.owner, _refusal('approval_timeout', 'Nobody approved the phone action in Ares in time.'));
    });
    _startObserving();
    if (!owner.present(call)) {
      // The owner could not show it (view gone): deny now, never leave it waiting.
      _drop(req.id);
      _answer(req, owner, _refusal('user_denied', 'Ares could not show the approval for this phone action.'));
    }
  }

  /// The user's decision from the approval card. False when the request is no
  /// longer waiting here (timed out, cancelled, decided, owner changed).
  Future<bool> decide(String requestId, {required bool allow}) async {
    final pending = _pending[requestId];
    if (pending == null) return false;
    if (!_live(pending.req, pending.owner)) {
      _drop(requestId);
      return false;
    }
    _drop(requestId);
    if (!allow) {
      _answer(pending.req, pending.owner, _refusal('user_denied', 'The user denied this phone action in Ares.'));
      return true;
    }
    await _execute(pending.req, pending.owner, pending.call);
    return true;
  }

  /// App backgrounded: nobody can see a card, so every waiting approval is
  /// denied now (the agent gets an answer instead of a hang).
  void denyAllPending(String reason) {
    for (final id in List.of(_pending.keys)) {
      final p = _pending.remove(id);
      if (p == null) continue;
      p.timer?.cancel();
      p.owner.withdraw(id);
      _answer(p.req, p.owner, _refusal('app_backgrounded', reason));
    }
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state == AppLifecycleState.paused || state == AppLifecycleState.hidden || state == AppLifecycleState.detached) {
      denyAllPending('Ares went to the background before the phone action was approved.');
    }
  }

  void dispose() {
    for (final p in _pending.values) {
      p.timer?.cancel();
    }
    _pending.clear();
    if (_observing) WidgetsBinding.instance.removeObserver(this);
    _observing = false;
  }

  // ── internals ──────────────────────────────────────────────────────────

  void _startObserving() {
    if (_observing || !_observeLifecycle) return;
    WidgetsBinding.instance.addObserver(this);
    _observing = true;
  }

  void _drop(String id) => _pending.remove(id)?.timer?.cancel();

  bool _live(NgServerRequest req, PhoneToolOwner owner) =>
      owner.isCurrent() && owner.isOpen(req);

  Map<String, Object?>? _precheck(PhoneUseStatus status, String wire) {
    if (!status.supported) {
      return _refusal('phone_use_unsupported', 'Phone use is not available on this device or Ares build.');
    }
    if (!status.settings.masterEnabled) {
      return _refusal('phone_use_disabled', 'Phone use is turned off in Ares → Settings → Phone use.');
    }
    final category = PhoneTools.categoryOf[wire];
    if (category != null && !status.supportedCategories.contains(category)) {
      return _refusal(
        'phone_unavailable',
        "The '$category' phone-use category is not available on this platform.",
      );
    }
    if (category != null && !status.settings.enabled.contains(category)) {
      return _refusal('category_disabled', "The '$category' phone-use category is turned off in Ares settings.");
    }
    return null;
  }

  Future<void> _execute(NgServerRequest req, PhoneToolOwner owner, PhoneToolCall call) async {
    // Never START an action for a chat/request that is no longer current.
    if (!_live(req, owner)) return;
    final result = await _platform.execute(call.wire, call.args, timeout: call.timeout);
    // An action that ran is reported even if the view went away meanwhile,
    // but only on the request's own socket and only while it is still open.
    if (!owner.isOpen(req)) return;
    _answer(req, owner, result);
  }

  void _answer(NgServerRequest req, PhoneToolOwner owner, Map<String, Object?> result) {
    // A cancelled/answered/replaced request is never answered late.
    if (!owner.isOpen(req)) return;
    if (req.raw.respond({'value': jsonEncode(result)})) owner.settled(req.id);
  }

  static Map<String, Object?> _refusal(String code, String message) => {
    'ok': false,
    'error': code,
    'message': message,
  };

  /// One-line, user-facing description for the approval card.
  static String describe(
    String wire,
    Map<String, Object?> a, {
    AppLocalizations? l10n,
  }) {
    final l = l10n ?? ngL;
    String q(Object? v, [int max = 80]) {
      final s = (v ?? '').toString().replaceAll(RegExp(r'\s+'), ' ').trim();
      return s.length <= max ? s : '${s.substring(0, max)}…';
    }

    return switch (wire) {
      'tap' =>
        a['element_id'] != null
            ? (a['long_press'] == true
                  ? l.ng_phone_use_desc_long_press_element(
                      q(a['element_id'], 20),
                    )
                  : l.ng_phone_use_desc_tap_element(q(a['element_id'], 20)))
            : (a['long_press'] == true
                  ? l.ng_phone_use_desc_long_press_at('${a['x']}', '${a['y']}')
                  : l.ng_phone_use_desc_tap_at('${a['x']}', '${a['y']}')),
      'type' => l.ng_phone_use_desc_type(
        (a['text'] ?? '').toString().length,
        q(a['text']),
      ),
      'swipe' => l.ng_phone_use_desc_swipe(
        '${a['x1']}',
        '${a['y1']}',
        '${a['x2']}',
        '${a['y2']}',
      ),
      'scroll' => l.ng_phone_use_desc_scroll(q(a['direction'], 10)),
      'navigate' => l.ng_phone_use_desc_navigate(q(a['action'], 20)),
      'open_app' => l.ng_phone_use_desc_open_app(q(a['app'], 60)),
      'open_url' => l.ng_phone_use_desc_open_url(q(a['url'], 120)),
      'calendar_create' => l.ng_phone_use_desc_calendar_create(
        q(a['title'], 60),
      ),
      'sms_draft' => l.ng_phone_use_desc_sms_draft(q(a['to'], 60)),
      'call_draft' => l.ng_phone_use_desc_call_draft(q(a['number'], 40)),
      'alarm' => switch (a['kind']) {
        'timer' => l.ng_phone_use_desc_timer('${a['seconds']}'),
        'show' => l.ng_phone_use_desc_show_alarms,
        _ => l.ng_phone_use_desc_set_alarm(
          '${a['hour']}:${(a['minute'] ?? 0).toString().padLeft(2, '0')}',
        ),
      },
      'clipboard_write' => l.ng_phone_use_desc_clipboard_write(
        (a['text'] ?? '').toString().length,
      ),
      _ => l.ng_phone_use_desc_generic('phone_$wire'),
    };
  }
}

/// A phone tool call waiting for (or past) approval.
@immutable
class PhoneToolCall {
  const PhoneToolCall({
    required this.requestId,
    required this.wire,
    required this.args,
    required this.timeout,
  });

  final String requestId;
  final String wire;
  final Map<String, Object?> args;
  final Duration timeout;

  String get description => PhoneToolRequestBroker.describe(wire, args);
}

/// The owning chat's side of one request.
class PhoneToolOwner {
  PhoneToolOwner({
    required this.isCurrent,
    required this.isOpen,
    required this.present,
    required this.withdraw,
    required this.settled,
  });

  /// The chat still owns the session on the same account/connection.
  final bool Function() isCurrent;

  /// The exact raw request is still open on its socket.
  final bool Function(NgServerRequest request) isOpen;

  /// Show the approval card; false when it cannot be shown.
  final bool Function(PhoneToolCall call) present;

  /// Remove the card for request id (timeout/background/cancel).
  final void Function(String requestId) withdraw;

  /// The request was answered: forget it gateway-wide.
  final void Function(String requestId) settled;
}

class _Pending {
  _Pending(this.req, this.owner, this.call);
  final NgServerRequest req;
  PhoneToolOwner owner;
  final PhoneToolCall call;
  Timer? timer;
}
