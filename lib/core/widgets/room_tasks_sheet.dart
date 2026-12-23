import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter/scheduler.dart';

import '../../nextgen/theme/nextgen_theme.dart';
import '../l10n/l10n.dart';
import '../services/connection_mutation_barrier.dart';
import '../services/remote_workspace.dart';
import 'kanban_dock.dart' show kanbanStatusIcon, kanbanStatusLabel;

/// Draws a room member's face; the room screen supplies its own avatars.
typedef RoomTaskFaceBuilder =
    Widget Function(BuildContext context, RoomMember member, double size);

/// Opens the group's tasks in a popup: a bottom sheet on a phone, a dialog on
/// a wide pane. Opening only reads. Every write is an explicit tap and is
/// re-validated against the live room (membership, authority, the exact
/// attested task link) immediately before it is sent.
Future<void> showRoomTasksSheet(
  BuildContext context, {
  required WorkspaceTarget target,
  required bool Function() current,
  required RoomSummary room,
  required RoomTaskFaceBuilder face,
  Future<WorkspaceTarget> Function()? rebindTarget,
  bool Function(WorkspaceTarget target)? isTargetCurrent,
  bool Function()? canRebind,
  Stream<void>? reconnected,
  Listenable? changes,
  VoidCallback? onChanged,
  void Function(String board, String taskId)? onOpenBoard,
  List<Widget> Function(RoomSummary liveRoom)? actions,
}) {
  Widget panel(BuildContext ctx) => RoomTasksPanel(
    target: target,
    current: current,
    room: room,
    face: face,
    rebindTarget: rebindTarget,
    isTargetCurrent: isTargetCurrent,
    canRebind: canRebind,
    reconnected: reconnected,
    changes: changes,
    onChanged: onChanged,
    actions: actions,
    onOpenBoard: onOpenBoard == null
        ? null
        : (board, taskId) {
            Navigator.of(ctx).pop();
            onOpenBoard(board, taskId);
          },
    onClose: () => Navigator.of(ctx).pop(),
  );
  final size = MediaQuery.sizeOf(context);
  // A short wide window (a phone on its side) gets the sheet: a centred
  // dialog would leave no room above the keyboard.
  if (size.width >= 640 && size.height >= 480) {
    return showDialog<void>(
      context: context,
      builder: (ctx) => Dialog(
        key: const Key('room-tasks-dialog'),
        backgroundColor: NgColors.of(ctx).sheet,
        insetPadding: const EdgeInsets.symmetric(horizontal: 24, vertical: 24),
        clipBehavior: Clip.antiAlias,
        child: ConstrainedBox(
          constraints: const BoxConstraints(maxWidth: 580, maxHeight: 760),
          child: panel(ctx),
        ),
      ),
    );
  }
  return showModalBottomSheet<void>(
    context: context,
    isScrollControlled: true,
    useSafeArea: true,
    backgroundColor: NgColors.of(context).sheet,
    clipBehavior: Clip.antiAlias,
    builder: (ctx) {
      final keyboard = MediaQuery.viewInsetsOf(ctx).bottom;
      return Padding(
        // The resolution field must stay above the keyboard.
        padding: EdgeInsets.only(bottom: keyboard),
        child: FractionallySizedBox(
          key: const Key('room-tasks-sheet'),
          // With the keyboard up every remaining pixel is needed.
          heightFactor: keyboard > 0 ? 1.0 : 0.9,
          child: panel(ctx),
        ),
      );
    },
  );
}

class _TaskEntry {
  _TaskEntry(this.board, this.task, {required this.blockReason});

  factory _TaskEntry.fromDetail(String board, KanbanTaskDetail detail) {
    var reason = (detail.task.blockReason ?? '').trim();
    if (reason.isEmpty) {
      // Older/current Kanban responses can omit task.block_reason while still
      // returning the complete event history. The newest blocked event is the
      // authoritative reason; do not invent one from failures or diagnostics.
      for (final event in detail.events.reversed) {
        if (event.kind != 'blocked') continue;
        final payload = event.payload;
        if (payload is Map && payload['reason'] is String) {
          reason = (payload['reason'] as String).trim();
        }
        if (reason.isNotEmpty) break;
      }
    }
    return _TaskEntry(board, detail.task, blockReason: reason);
  }

  final String board;
  final KanbanTaskCard task;
  final String blockReason;
  String get key => '$board/${task.id}';
}

enum _NoticeTone { ok, warn, bad }

/// The popup's content. Public so tests can pump it without a route.
class RoomTasksPanel extends StatefulWidget {
  const RoomTasksPanel({
    super.key,
    required this.target,
    required this.current,
    required this.room,
    required this.face,
    this.rebindTarget,
    this.isTargetCurrent,
    this.canRebind,
    this.reconnected,
    this.changes,
    this.onChanged,
    this.onOpenBoard,
    this.onClose,
    this.actions,
    this.pollInterval = const Duration(seconds: 15),
  });

  final WorkspaceTarget target;
  final bool Function() current;
  final RoomSummary room;
  final RoomTaskFaceBuilder face;

  /// Rebinds a fresh [WorkspaceTarget] on the exact same owner/connection/room
  /// after a transient socket drop, without crossing account or profile scope.
  final Future<WorkspaceTarget> Function()? rebindTarget;

  /// Checks whether a bound target is still current for this owner/room.
  final bool Function(WorkspaceTarget target)? isTargetCurrent;

  /// Checks whether this panel's owner/account/room may rebind after a socket drop.
  final bool Function()? canRebind;

  /// Gateway reconnect stream for the owning workspace.
  final Stream<void>? reconnected;

  /// Something that ticks when the room's tasks may have changed (the room's
  /// own task dock); the panel then re-reads quietly.
  final Listenable? changes;

  /// Called after a confirmed write so the room's own strips refresh.
  final VoidCallback? onChanged;
  final void Function(String board, String taskId)? onOpenBoard;
  final VoidCallback? onClose;

  /// Extra header controls (the room's create-task menu), built against the
  /// room as this panel last read it so they never act on an old revision.
  final List<Widget> Function(RoomSummary liveRoom)? actions;
  final Duration pollInterval;

  @override
  State<RoomTasksPanel> createState() => _RoomTasksPanelState();
}

class _RoomTasksPanelState extends State<RoomTasksPanel>
    with WidgetsBindingObserver {
  List<_TaskEntry> _entries = const [];
  List<KanbanProfileEntry> _profiles = const [];
  List<RoomMember> _members = const [];
  final _notes = <String, TextEditingController>{};
  final _notices = <String, ({String text, _NoticeTone tone})>{};

  /// A note the server already holds for a task: a retry after a failed
  /// unblock must not post the same note twice.
  final _savedNotes = <String, String>{};

  /// A note whose post was sent but never confirmed. The next attempt looks
  /// for it on the task before posting, so a lost reply cannot duplicate it.
  final _pendingNotes = <String, ({String text, int baseline})>{};
  late WorkspaceTarget _target;
  RoomSummary? _liveRoom;
  Listenable? _listening;
  StreamSubscription<void>? _reconnectedSub;
  final Set<String> _deletedKeys = {};
  bool _loading = true;
  bool _refreshing = false;
  bool _inFlight = false;
  bool _queuedRefresh = false;
  bool _failed = false;
  bool _unsupported = false;
  bool _revoked = false;
  bool _staleData = false;
  int _unreadableCount = 0;
  int _freshCount = 0;
  int _expectedCount = 0;
  bool _showDone = false;
  String? _busyKey;
  int? _busyEpoch;
  int _generation = 0;
  int _epoch = 0;
  bool _initialized = false;
  bool _recoveryQueued = false;
  Timer? _poll;
  void Function()? _detach;

  void _deferUi(VoidCallback fn) {
    if (!mounted) return;
    final phase = WidgetsBinding.instance.schedulerPhase;
    if (phase == SchedulerPhase.persistentCallbacks ||
        phase == SchedulerPhase.midFrameMicrotasks) {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted) fn();
      });
    } else {
      scheduleMicrotask(() {
        if (mounted) fn();
      });
    }
  }

  bool get _canRebind =>
      mounted &&
      widget.rebindTarget != null &&
      (widget.canRebind?.call() ?? true);

  bool get _targetUsable =>
      mounted &&
      !_revoked &&
      (widget.isTargetCurrent?.call(_target) ?? widget.current()) &&
      _target.isCurrent;

  bool get _canRefresh => mounted && (_targetUsable || _canRebind);

  void _check([int? epoch, WorkspaceTarget? expectedTarget]) {
    if (!_targetUsable ||
        (expectedTarget != null && !identical(expectedTarget, _target)) ||
        (epoch != null && epoch != _epoch)) {
      throw const WorkspaceException(WorkspaceFailure.stale);
    }
  }

  void _watchTarget(WorkspaceTarget target) {
    _detach?.call();
    _detach = target.observeInvalidation(() {
      if (!identical(target, _target)) return;
      // SYNC immediate mutation fence: invalidate any in-flight write admitted
      // on the dropped socket so it cannot proceed across a reconnect without
      // an explicit user retry, even while UI recovery is deferred.
      _epoch++;
      _revoked = true;
      final triggerRecovery = _initialized;
      if (!mounted || _recoveryQueued) return;
      _recoveryQueued = true;
      _deferUi(() {
        _recoveryQueued = false;
        if (!mounted || !identical(target, _target)) return;
        final releaseStaleBusy = _busyEpoch != null && _busyEpoch != _epoch;
        setState(() {
          if (_entries.isNotEmpty) _staleData = true;
          if (releaseStaleBusy) {
            _busyKey = null;
            _busyEpoch = null;
          }
        });
        if (triggerRecovery && _canRebind && _busyKey == null) {
          if (_inFlight) {
            _queuedRefresh = true;
          } else {
            unawaited(_load(silent: _entries.isNotEmpty));
          }
        }
      });
    });
  }

  void _listenReconnected() {
    unawaited(_reconnectedSub?.cancel());
    _reconnectedSub = widget.reconnected?.listen((_) {
      if (!mounted || _busyKey != null || _unsupported || !_canRefresh) {
        return;
      }
      if (WidgetsBinding.instance.lifecycleState != null &&
          WidgetsBinding.instance.lifecycleState != AppLifecycleState.resumed) {
        return;
      }
      unawaited(_load(silent: _entries.isNotEmpty));
    });
  }

  Future<WorkspaceTarget> _ensureTarget() async {
    if (_targetUsable) return _target;
    if (!_canRebind) {
      throw const WorkspaceException(WorkspaceFailure.stale);
    }
    final rebound = await widget.rebindTarget!();
    if (!mounted || !_canRebind) {
      throw const WorkspaceException(WorkspaceFailure.stale);
    }
    if (!identical(rebound.route.issuer, widget.target.route.issuer) ||
        rebound.route.connectionId != widget.target.route.connectionId ||
        rebound.route.profile != widget.target.route.profile) {
      throw const WorkspaceException(WorkspaceFailure.mismatch);
    }
    if ((widget.isTargetCurrent?.call(rebound) ?? true) == false ||
        !rebound.isCurrent) {
      throw const WorkspaceException(WorkspaceFailure.stale);
    }
    _target = rebound;
    _revoked = false;
    _watchTarget(rebound);
    _listen();
    return rebound;
  }

  void _onAccountChanged() {
    if (!mounted) return;
    if (_canRefresh) return;
    // SYNC immediate revocation fences before deferring UI rebuild.
    _epoch++;
    _generation++;
    _inFlight = false;
    _queuedRefresh = false;
    _revoked = true;
    _deferUi(() {
      if (!mounted) return;
      setState(() {
        if (_busyEpoch != null && _busyEpoch != _epoch) {
          _busyKey = null;
          _busyEpoch = null;
        }
      });
    });
  }

  @override
  void initState() {
    super.initState();
    _target = widget.target;
    WidgetsBinding.instance.addObserver(this);
    ConnectionMutationBarrier.addListener(_onAccountChanged);
    _watchTarget(_target);
    _listen();
    _listenReconnected();
    if (widget.pollInterval > Duration.zero) {
      _poll = Timer.periodic(widget.pollInterval, (_) => _onChanges());
    }
    _initialized = true;
    unawaited(_load());
  }

  @override
  void didUpdateWidget(RoomTasksPanel old) {
    super.didUpdateWidget(old);
    if (!identical(old.changes, widget.changes)) _listen();
    if (!identical(old.reconnected, widget.reconnected)) _listenReconnected();
  }

  /// The room disposes its task dock when the account or room changes, and
  /// by then this panel is no longer current: never attach to it after that.
  void _listen() {
    _listening?.removeListener(_onChanges);
    _listening = null;
    final changes = widget.changes;
    if (changes == null || !_canRefresh) return;
    changes.addListener(_onChanges);
    _listening = changes;
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    // A write admitted before the app left the foreground is not sent after
    // it returns; the user taps again against freshly read state.
    if (state != AppLifecycleState.resumed) {
      _epoch++;
      return;
    }
    scheduleMicrotask(() {
      if (!mounted || _busyKey != null || _unsupported || !_canRefresh) return;
      unawaited(_load(silent: _entries.isNotEmpty));
    });
  }

  @override
  void dispose() {
    _generation++;
    _epoch++;
    _poll?.cancel();
    _detach?.call();
    unawaited(_reconnectedSub?.cancel());
    _listening?.removeListener(_onChanges);
    ConnectionMutationBarrier.removeListener(_onAccountChanged);
    WidgetsBinding.instance.removeObserver(this);
    for (final c in _notes.values) {
      c.dispose();
    }
    super.dispose();
  }

  void _onChanges() {
    if (!mounted || _loading || _unsupported || !_canRefresh) {
      return;
    }
    if (WidgetsBinding.instance.lifecycleState != null &&
        WidgetsBinding.instance.lifecycleState != AppLifecycleState.resumed) {
      return;
    }
    // The write's own completion re-reads.
    if (_busyKey != null) return;
    if (_inFlight) {
      _queuedRefresh = true;
      return;
    }
    unawaited(_load(silent: _entries.isNotEmpty));
  }

  Future<RoomReadResult> _readRoom(WorkspaceTarget target) async {
    _check(null, target);
    final caps = await target.roomCapabilities(roomId: widget.room.roomId);
    _check(null, target);
    if (!caps.supports('groups.state') ||
        !caps.features.contains(RoomObservationFeatures.kanban)) {
      throw const WorkspaceException(WorkspaceFailure.unsupported);
    }
    final state = await target.roomState(widget.room.roomId);
    _check(null, target);
    if (state.room.disbanded ||
        state.room.roomId != widget.room.roomId ||
        state.room.authorityEpoch != widget.room.authorityEpoch ||
        state.room.authorityGatewayId != widget.room.authorityGatewayId ||
        caps.authorityGatewayId != widget.room.authorityGatewayId) {
      throw const WorkspaceException(WorkspaceFailure.stale);
    }
    if (state.kanbanReferences.status ==
        RoomKanbanReferenceStatus.unsupported) {
      throw const WorkspaceException(WorkspaceFailure.unsupported);
    }
    if (state.kanbanReferences.status != RoomKanbanReferenceStatus.ready) {
      throw const WorkspaceException(WorkspaceFailure.invalid);
    }
    return state;
  }

  /// Agents a task may go to: this server's own profiles that are local
  /// members of this room. Peers cannot be assigned through the local board.
  Future<List<KanbanProfileEntry>> _readProfiles(
    WorkspaceTarget target,
    RoomReadResult state,
  ) async {
    _check(null, target);
    final roster = await target.botRoster(includeSessions: false);
    _check(null, target);
    final profiles = await target.kanbanProfiles();
    _check(null, target);
    final names = roster.profiles.map((p) => p.name).toSet();
    return profiles
        .where(
          (p) =>
              names.contains(p.name) &&
              state.room.members.any(
                (m) =>
                    !m.isPeer &&
                    (m.target == null || m.target?['kind'] == 'local') &&
                    m.profile == p.name &&
                    (m.target?['profile'] == null ||
                        m.target?['profile'] == p.name),
              ),
        )
        .toList();
  }

  /// Reads every task the room links. A card that cannot be read right now
  /// keeps the copy in [keep] (what is on screen) instead of vanishing, and
  /// counts unreadable cards so partial reads are surfaced explicitly.
  Future<({List<_TaskEntry> entries, int unreadable, int fresh})> _readTasks(
    WorkspaceTarget target,
    RoomReadResult state, {
    Map<String, _TaskEntry> keep = const {},
  }) async {
    final entries = <_TaskEntry>[];
    var unreadable = 0;
    var fresh = 0;
    for (final ref in state.kanbanReferences.cards) {
      _check(null, target);
      final key = '${ref.board}/${ref.taskId}';
      final KanbanTaskDetail detail;
      try {
        detail = await target.kanbanTaskDetail(
          taskId: ref.taskId,
          board: ref.board,
        );
      } on WorkspaceException catch (e) {
        if (e.reason == WorkspaceFailure.stale ||
            e.reason == WorkspaceFailure.mismatch) {
          rethrow;
        }
        _check(null, target);
        if (e.reason == WorkspaceFailure.unsupported) {
          if (_deletedKeys.contains(key)) continue;
          // Missing/404 on the board while still linked by the room: do not
          // resurrect deleted data, but report the incomplete read.
          unreadable++;
          continue;
        }
        unreadable++;
        final kept = keep[key];
        if (kept != null) entries.add(kept);
        continue;
      } catch (_) {
        _check(null, target);
        // One unreadable card must not hide every other task.
        unreadable++;
        final kept = keep[key];
        if (kept != null) entries.add(kept);
        continue;
      }
      _check(null, target);
      if (detail.task.id != ref.taskId) {
        throw const WorkspaceException(WorkspaceFailure.invalid);
      }
      if (detail.task.archived) continue;
      fresh++;
      entries.add(_TaskEntry.fromDetail(ref.board, detail));
    }
    // Nothing readable at all is a failure, not an empty room.
    if (entries.isEmpty && unreadable > 0) {
      throw const WorkspaceException(WorkspaceFailure.unavailable);
    }
    return (entries: entries, unreadable: unreadable, fresh: fresh);
  }

  Set<String> _localProfiles(List<RoomMember> members) => {
    for (final m in members)
      if (!m.isPeer) m.profile,
  };

  static bool _sameSet(Set<String> a, Set<String> b) =>
      a.length == b.length && a.containsAll(b);

  Future<void> _load({bool silent = false}) async {
    // A write re-reads when it finishes; a read racing it would paint the
    // state from before the write. Coalesce overlapping silent refreshes so a
    // dock notification mid-read cannot abort a 13-card refresh loop.
    if (silent && _busyKey != null) return;
    if (silent && _inFlight) {
      _queuedRefresh = true;
      return;
    }
    final generation = ++_generation;
    _inFlight = true;
    _queuedRefresh = false;
    try {
      if (!silent && mounted && (_entries.isNotEmpty || !_loading || _failed)) {
        setState(() {
          if (_entries.isEmpty) {
            _loading = true;
          } else {
            _refreshing = true;
          }
          _failed = false;
        });
      }
      final target = await _ensureTarget();
      final state = await _readRoom(target);
      final membersChanged = !_sameSet(
        _localProfiles(state.room.members),
        _localProfiles(_members),
      );
      final profiles = silent && _profiles.isNotEmpty && !membersChanged
          ? _profiles
          : await _readProfiles(target, state);
      final read = await _readTasks(
        target,
        state,
        keep: {for (final e in _entries) e.key: e},
      );
      if (!mounted || generation != _generation) return;
      _check(null, target);
      final entries = read.entries;
      // Typed answers and retry state go only when the room drops the link or
      // the card is confirmed gone, never because one read failed.
      final live = entries.map((e) => e.key).toSet();
      final dropped = <TextEditingController>[];
      for (final key in _notes.keys.where((k) => !live.contains(k)).toList()) {
        dropped.add(_notes.remove(key)!);
        _notices.remove(key);
        _savedNotes.remove(key);
        _pendingNotes.remove(key);
      }
      final linkedKeys = {
        for (final ref in state.kanbanReferences.cards)
          '${ref.board}/${ref.taskId}',
      };
      _deletedKeys.removeWhere((k) => !linkedKeys.contains(k));
      setState(() {
        _entries = entries;
        _profiles = profiles;
        _members = state.room.members;
        _liveRoom = state.room;
        _loading = false;
        _refreshing = false;
        _failed = false;
        _unsupported = false;
        _unreadableCount = read.unreadable;
        _freshCount = read.fresh;
        _expectedCount = read.fresh + read.unreadable;
        _staleData = read.unreadable > 0;
      });
      if (dropped.isNotEmpty) {
        // Their fields are still mounted until the next frame.
        WidgetsBinding.instance.addPostFrameCallback((_) {
          for (final c in dropped) {
            c.dispose();
          }
        });
      }
    } on WorkspaceException catch (e) {
      if (!mounted || generation != _generation) return;
      if (e.reason == WorkspaceFailure.unsupported) {
        setState(() {
          _loading = false;
          _refreshing = false;
          _unsupported = true;
          _failed = false;
          _staleData = false;
          _unreadableCount = 0;
        });
        return;
      }
      final permanentlyRevoked =
          (e.reason == WorkspaceFailure.stale ||
              e.reason == WorkspaceFailure.mismatch) &&
          !e.socketGone &&
          !_canRebind;
      if (_entries.isNotEmpty) {
        // Keep known cards and typed drafts, but surface stale status clearly.
        setState(() {
          _loading = false;
          _refreshing = false;
          _staleData = true;
          if (permanentlyRevoked) _revoked = true;
        });
        return;
      }
      if (silent) return;
      setState(() {
        _loading = false;
        _refreshing = false;
        _unsupported = false;
        _failed = true;
        if (permanentlyRevoked) _revoked = true;
      });
    } catch (_) {
      if (!mounted || generation != _generation) return;
      if (_entries.isNotEmpty) {
        setState(() {
          _loading = false;
          _refreshing = false;
          _staleData = true;
        });
        return;
      }
      if (silent) return;
      setState(() {
        _loading = false;
        _refreshing = false;
        _failed = true;
      });
    } finally {
      if (generation == _generation) {
        _inFlight = false;
        if (_queuedRefresh &&
            mounted &&
            _busyKey == null &&
            !_unsupported &&
            _canRefresh) {
          _queuedRefresh = false;
          unawaited(_load(silent: _entries.isNotEmpty));
        }
      }
    }
  }

  TextEditingController _note(String key) =>
      _notes.putIfAbsent(key, TextEditingController.new);

  RoomMember? _memberFor(String? assignee) {
    if (assignee == null || assignee.isEmpty) return null;
    final matches = _members
        .where((m) => !m.isPeer && m.profile == assignee)
        .toList();
    return matches.length == 1 ? matches.single : null;
  }

  String _nameFor(String? assignee) =>
      _memberFor(assignee)?.title ?? (assignee ?? '');

  void _setNotice(String key, String text, _NoticeTone tone) {
    if (!mounted) return;
    setState(() => _notices[key] = (text: text, tone: tone));
  }

  /// The last look before a write: still current, still in the foreground
  /// since the tap, and the room still links this exact task.
  Future<RoomReadResult> _admit(
    _TaskEntry entry,
    int epoch,
    WorkspaceTarget target,
  ) async {
    _check(epoch, target);
    final state = await _readRoom(target);
    _check(epoch, target);
    if (!state.kanbanReferences.cards.any(
      (r) => r.board == entry.board && r.taskId == entry.task.id,
    )) {
      throw const WorkspaceException(WorkspaceFailure.denied);
    }
    return state;
  }

  Future<KanbanTaskDetail> _detail(_TaskEntry entry, WorkspaceTarget target) =>
      target.kanbanTaskDetail(taskId: entry.task.id, board: entry.board);

  void _clearSubmittedNote(
    String key,
    TextEditingController controller,
    String submittedText,
  ) {
    if (!mounted) return;
    final current = _notes[key];
    if (identical(current, controller) &&
        current!.text.trim() == submittedText) {
      current.clear();
    }
  }

  /// Runs one write for one task. The live room and the exact task are read
  /// again first; a task this room no longer links is refused. [body] calls
  /// `wrote()` once anything was sent, so an unexplained failure after that
  /// point never claims nothing changed.
  Future<void> _act(
    _TaskEntry entry,
    Future<void> Function(
      WorkspaceTarget target,
      RoomReadResult state,
      KanbanTaskDetail fresh,
      int epoch,
      void Function() wrote,
    )
    body,
  ) async {
    if (_busyKey != null || !_targetUsable) return;
    final target = _target;
    final epoch = _epoch;
    final l = context.sharedL10n;
    var wrote = false;
    // Retire any read already in flight: it predates this write.
    _generation++;
    _inFlight = false;
    _queuedRefresh = false;
    setState(() {
      _busyKey = entry.key;
      _busyEpoch = epoch;
      _notices.remove(entry.key);
    });
    try {
      final state = await _admit(entry, epoch, target);
      final fresh = await _detail(entry, target);
      _check(epoch, target);
      if (fresh.task.id != entry.task.id || fresh.task.archived) {
        throw const WorkspaceException(WorkspaceFailure.stale);
      }
      await body(target, state, fresh, epoch, () => wrote = true);
    } on _Handled {
      // The action already explained itself.
    } catch (_) {
      if (mounted && epoch == _epoch && identical(target, _target)) {
        _setNotice(
          entry.key,
          wrote ? l.group_task_unverified : l.room_tasks_action_failed,
          _NoticeTone.bad,
        );
      }
    } finally {
      if (wrote && _canRefresh) widget.onChanged?.call();
      if (mounted) {
        if (_busyEpoch == epoch && _busyKey == entry.key) {
          setState(() {
            _busyKey = null;
            _busyEpoch = null;
          });
        }
        if (_canRefresh) {
          unawaited(_load(silent: true));
        }
      }
    }
  }

  Future<void> _delete(_TaskEntry entry) async {
    await _act(entry, (target, state, fresh, epoch, wrote) async {
      final l = context.sharedL10n;
      final confirmed = await showDialog<bool>(
        context: context,
        builder: (ctx) => AlertDialog(
          key: const Key('room-task-delete-confirm'),
          title: Text(l.ng_delete),
          content: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              if (fresh.task.title.isNotEmpty) Text(fresh.task.title),
              Text(l.ng_board_delete_body(entry.board)),
              if (fresh.task.status == 'running')
                Text(l.room_tasks_delete_running),
            ],
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.pop(ctx, false),
              child: Text(l.cancel),
            ),
            FilledButton(
              key: const Key('room-task-delete-confirm-go'),
              onPressed: () => Navigator.pop(ctx, true),
              child: Text(l.ng_delete),
            ),
          ],
        ),
      );
      if (confirmed != true) return;
      _check(epoch, target);
      wrote();
      await target.kanbanDeleteTask(taskId: entry.task.id, board: entry.board);
      _check(epoch, target);
      _deletedKeys.add(entry.key);
      if (!mounted) return;
      setState(() {
        _entries = _entries.where((e) => e.key != entry.key).toList();
      });
    });
  }

  Future<bool> _confirmReassignRunning() async {
    final l = context.sharedL10n;
    final go = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        key: const Key('room-task-reassign-confirm'),
        title: Text(l.room_tasks_reassign),
        content: Text(l.room_tasks_reassign_running),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(ctx, false),
            child: Text(l.cancel),
          ),
          FilledButton(
            key: const Key('room-task-reassign-confirm-go'),
            onPressed: () => Navigator.pop(ctx, true),
            child: Text(l.room_tasks_reassign),
          ),
        ],
      ),
    );
    return go == true;
  }

  Future<void> _assign(_TaskEntry entry, String profile) async {
    final l = context.sharedL10n;
    await _act(entry, (target, state, fresh, epoch, wrote) async {
      if (fresh.task.assignee == profile) {
        _setNotice(
          entry.key,
          l.room_tasks_assigned_ok(_nameFor(profile)),
          _NoticeTone.ok,
        );
        return;
      }
      // Asked against the task as it is now, not as it was when listed:
      // reassigning stops whoever is working on it.
      if (fresh.task.status == 'running') {
        if (!mounted || !await _confirmReassignRunning()) {
          throw const _Handled();
        }
      }
      final latest = await _admit(entry, epoch, target);
      final profiles = await _readProfiles(target, latest);
      _check(epoch, target);
      if (!profiles.any((p) => p.name == profile)) {
        throw const WorkspaceException(WorkspaceFailure.denied);
      }
      // Reading the agents took round trips; look at the room once more.
      final last = await _admit(entry, epoch, target);
      if (!last.room.members.any((m) => !m.isPeer && m.profile == profile)) {
        throw const WorkspaceException(WorkspaceFailure.denied);
      }
      wrote();
      await target.kanbanReassignTask(
        taskId: entry.task.id,
        board: entry.board,
        profile: profile,
        reclaimFirst: true,
      );
      _check(epoch, target);
      final confirmed = await _detail(entry, target);
      _check(epoch, target);
      if (confirmed.task.id != entry.task.id ||
          confirmed.task.assignee != profile) {
        _setNotice(entry.key, l.group_task_unverified, _NoticeTone.bad);
        throw const _Handled();
      }
      _setNotice(
        entry.key,
        l.room_tasks_assigned_ok(_nameFor(profile)),
        _NoticeTone.ok,
      );
    });
  }

  /// Sends the typed resolution to the task (the assigned agent reads the
  /// task's notes when it resumes) and, when asked, unblocks it.
  Future<void> _resolve(_TaskEntry entry, {required bool unblock}) async {
    final l = context.sharedL10n;
    final key = entry.key;
    final note = _note(key);
    final text = note.text.trim();
    if (text.isEmpty && !unblock) return;
    await _act(entry, (target, state, fresh, epoch, wrote) async {
      if (unblock && fresh.task.status != 'blocked') {
        // Someone else already moved it; nothing to send twice.
        _setNotice(key, l.room_tasks_no_longer_blocked, _NoticeTone.warn);
        throw const _Handled();
      }
      // Counted, not just looked for: the same words may have been sent as
      // an answer before.
      int copies(KanbanTaskDetail d) => d.comments
          .where((c) => c.author == 'ares' && c.body.trim() == text)
          .length;
      // An earlier attempt may have reached the server without an answer.
      final pending = _pendingNotes[key];
      if (text.isNotEmpty &&
          pending != null &&
          pending.text == text &&
          copies(fresh) > pending.baseline) {
        _savedNotes[key] = text;
        _pendingNotes.remove(key);
      }
      if (text.isNotEmpty && _savedNotes[key] != text) {
        final baseline = _pendingNotes[key]?.text == text
            ? _pendingNotes[key]!.baseline
            : copies(fresh);
        _pendingNotes[key] = (text: text, baseline: baseline);
        wrote();
        try {
          await target.kanbanAddComment(
            taskId: entry.task.id,
            board: entry.board,
            body: text,
          );
        } catch (_) {
          _check(epoch, target);
          // A lost reply is not a refusal: look before posting again. If
          // this read fails too, the note stays pending for the next try.
          final detail = await _detail(entry, target);
          _check(epoch, target);
          if (copies(detail) <= baseline) {
            _pendingNotes.remove(key);
            _setNotice(key, l.room_tasks_action_failed, _NoticeTone.bad);
            throw const _Handled();
          }
        }
        _check(epoch, target);
        _savedNotes[key] = text;
        _pendingNotes.remove(key);
      }
      final who = _nameFor(fresh.task.assignee);
      if (!unblock) {
        _check(epoch, target);
        _clearSubmittedNote(key, note, text);
        _savedNotes.remove(key);
        _setNotice(
          key,
          who.isEmpty
              ? l.room_tasks_sent_only_unassigned
              : l.room_tasks_sent_only(who),
          _NoticeTone.ok,
        );
        return;
      }
      Never notUnblocked() {
        _setNotice(
          key,
          text.isEmpty
              ? l.room_tasks_action_failed
              : l.room_tasks_sent_not_unblocked,
          _NoticeTone.bad,
        );
        throw const _Handled();
      }

      // The note took a round trip: the app may have left the foreground or
      // the room may have dropped the task since the first look.
      try {
        await _admit(entry, epoch, target);
      } catch (_) {
        if (epoch != _epoch || !identical(target, _target) || !_targetUsable) {
          rethrow;
        }
        notUnblocked();
      }
      wrote();
      try {
        await target.kanbanPatchTask(
          taskId: entry.task.id,
          board: entry.board,
          status: 'ready',
        );
      } catch (_) {
        _check(epoch, target);
        final KanbanTaskDetail check;
        try {
          check = await _detail(entry, target);
        } catch (_) {
          _check(epoch, target);
          _setNotice(key, l.group_task_unverified, _NoticeTone.bad);
          throw const _Handled();
        }
        _check(epoch, target);
        if (check.task.status == 'blocked') notUnblocked();
      }
      _check(epoch, target);
      final confirmed = await _detail(entry, target);
      _check(epoch, target);
      if (confirmed.task.status == 'blocked') notUnblocked();
      _clearSubmittedNote(key, note, text);
      _savedNotes.remove(key);
      _setNotice(
        key,
        text.isEmpty
            ? l.room_tasks_unblocked
            : (who.isEmpty
                  ? l.room_tasks_sent_unblocked_unassigned
                  : l.room_tasks_sent_unblocked(who)),
        _NoticeTone.ok,
      );
    });
  }

  @override
  Widget build(BuildContext context) {
    final l = context.sharedL10n;
    final c = NgColors.of(context);
    final blocked = _entries.where((e) => e.task.status == 'blocked').toList();
    final done = _entries.where((e) => e.task.status == 'done').toList();
    final open = _entries
        .where((e) => e.task.status != 'blocked' && e.task.status != 'done')
        .toList();
    final unassigned = open
        .where((e) => (e.task.assignee ?? '').isEmpty)
        .toList();
    final assigned = open
        .where((e) => (e.task.assignee ?? '').isNotEmpty)
        .toList();
    final usable = _targetUsable;
    final canRefresh = _canRefresh;

    Widget body;
    if (_loading) {
      body = const Center(
        child: Padding(
          padding: EdgeInsets.all(32),
          child: CircularProgressIndicator(),
        ),
      );
    } else if (_unsupported) {
      body = _message(
        'room-tasks-unsupported',
        l.ng_group_workspace_kanban_unavailable,
        c,
      );
    } else if (_failed) {
      body = _message(
        'room-tasks-failed',
        l.ng_room_tasks_failed,
        c,
        retry: canRefresh ? () => unawaited(_load()) : null,
      );
    } else if (_entries.isEmpty) {
      body = _message('room-tasks-empty', l.ng_room_tasks_empty, c);
    } else {
      body = ListView(
        key: const Key('room-tasks-list'),
        padding: const EdgeInsets.fromLTRB(12, 4, 12, 16),
        children: [
          if (!usable && !canRefresh)
            Padding(
              padding: const EdgeInsets.only(bottom: 8),
              child: Text(
                l.group_task_failed,
                key: const Key('room-tasks-stale'),
                style: NgType.bodySmall.copyWith(color: c.danger),
              ),
            )
          else if (_unreadableCount > 0)
            _warningBanner(
              key: const Key('room-tasks-partial-warning'),
              text: '${l.ng_room_tasks_failed} ($_freshCount/$_expectedCount)',
              c: c,
              retry: canRefresh && !_refreshing && _busyKey == null
                  ? () => unawaited(_load())
                  : null,
            )
          else if (_staleData || !usable)
            _warningBanner(
              key: const Key('room-tasks-stale-warning'),
              text: l.ng_kanban_block_unreachable,
              c: c,
              retry: canRefresh && !_refreshing && _busyKey == null
                  ? () => unawaited(_load())
                  : null,
            ),
          if (blocked.isNotEmpty) ...[
            _sectionHeader(
              l.ng_kanban_status_blocked,
              blocked.length,
              c.danger,
              icon: Icons.error_outline,
            ),
            for (final e in blocked) _taskCard(e, usable),
          ],
          if (unassigned.isNotEmpty) ...[
            _sectionHeader(
              l.ng_board_unassigned,
              unassigned.length,
              c.warning,
              icon: Icons.person_add_alt_1_outlined,
            ),
            for (final e in unassigned) _taskCard(e, usable),
          ],
          if (assigned.isNotEmpty) ...[
            _sectionHeader(
              l.room_tasks_section_open,
              assigned.length,
              c.text2,
              icon: Icons.pending_actions_outlined,
            ),
            for (final e in assigned) _taskCard(e, usable),
          ],
          if (done.isNotEmpty) ...[
            InkWell(
              key: const Key('room-tasks-done-toggle'),
              borderRadius: BorderRadius.circular(NgRadii.sm),
              onTap: () => setState(() => _showDone = !_showDone),
              child: Row(
                children: [
                  Expanded(
                    child: _sectionHeader(
                      l.ng_kanban_status_done,
                      done.length,
                      c.success,
                      icon: Icons.check_circle_outline,
                    ),
                  ),
                  Icon(
                    _showDone ? Icons.expand_less : Icons.expand_more,
                    size: 20,
                    color: c.text3,
                  ),
                  const SizedBox(width: 6),
                ],
              ),
            ),
            if (_showDone)
              for (final e in done) _taskCard(e, usable),
          ],
        ],
      );
    }

    final summary = [
      if (blocked.isNotEmpty) l.ng_room_tasks_blocked(blocked.length),
      if (open.isNotEmpty) l.ng_board_active('${open.length}'),
    ].join(' · ');

    return Material(
      color: c.sheet,
      child: LayoutBuilder(
        builder: (context, constraints) => constraints.maxHeight < 220
            // Too short for a header and a field: the list gets it all.
            ? body
            : Column(
                mainAxisSize: MainAxisSize.max,
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  Padding(
                    padding: const EdgeInsetsDirectional.fromSTEB(16, 10, 4, 4),
                    child: Row(
                      children: [
                        Expanded(
                          child: Column(
                            crossAxisAlignment: CrossAxisAlignment.start,
                            children: [
                              Text(
                                l.room_tasks_title,
                                key: const Key('room-tasks-title'),
                                maxLines: 1,
                                overflow: TextOverflow.ellipsis,
                                style: NgType.title.copyWith(color: c.text),
                              ),
                              if (summary.isNotEmpty && !_loading)
                                Text(
                                  summary,
                                  key: const Key('room-tasks-summary'),
                                  maxLines: 1,
                                  overflow: TextOverflow.ellipsis,
                                  style: NgType.caption.copyWith(
                                    color: blocked.isNotEmpty
                                        ? c.danger
                                        : c.text3,
                                    fontWeight: FontWeight.w600,
                                  ),
                                ),
                            ],
                          ),
                        ),
                        ...?widget.actions?.call(_liveRoom ?? widget.room),
                        IconButton(
                          key: const Key('room-tasks-refresh'),
                          tooltip: l.refresh,
                          icon: const Icon(Icons.refresh),
                          onPressed:
                              _loading ||
                                  _refreshing ||
                                  _busyKey != null ||
                                  !canRefresh
                              ? null
                              : () => unawaited(_load()),
                        ),
                        if (widget.onClose != null)
                          IconButton(
                            key: const Key('room-tasks-close'),
                            tooltip: l.group_task_close,
                            icon: const Icon(Icons.close),
                            onPressed: widget.onClose,
                          ),
                      ],
                    ),
                  ),
                  Divider(height: 1, thickness: 1, color: c.stroke),
                  Expanded(child: body),
                ],
              ),
      ),
    );
  }

  Widget _warningBanner({
    required Key key,
    required String text,
    required NgColors c,
    VoidCallback? retry,
  }) => Padding(
    padding: const EdgeInsets.only(bottom: 8),
    child: Container(
      key: key,
      decoration: BoxDecoration(
        color: c.warningSoft,
        borderRadius: BorderRadius.circular(NgRadii.sm),
        border: Border.all(color: c.warning.withValues(alpha: 0.45)),
      ),
      padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 8),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Padding(
            padding: const EdgeInsets.only(top: 1),
            child: Icon(
              Icons.warning_amber_rounded,
              size: 16,
              color: c.warning,
            ),
          ),
          const SizedBox(width: 8),
          Expanded(
            child: Text(text, style: NgType.bodySmall.copyWith(color: c.text)),
          ),
          if (retry != null) ...[
            const SizedBox(width: 6),
            TextButton(
              onPressed: retry,
              style: TextButton.styleFrom(
                visualDensity: VisualDensity.compact,
                padding: const EdgeInsets.symmetric(horizontal: 8),
              ),
              child: Text(context.sharedL10n.retry),
            ),
          ],
        ],
      ),
    ),
  );

  Widget _message(String key, String text, NgColors c, {VoidCallback? retry}) =>
      Center(
        child: SingleChildScrollView(
          padding: const EdgeInsets.all(24),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              Text(
                text,
                key: Key(key),
                textAlign: TextAlign.center,
                style: NgType.body.copyWith(color: c.text2),
              ),
              if (retry != null) ...[
                const SizedBox(height: 12),
                OutlinedButton(
                  key: const Key('room-tasks-retry'),
                  onPressed: retry,
                  child: Text(context.sharedL10n.retry),
                ),
              ],
            ],
          ),
        ),
      );

  Widget _sectionHeader(
    String label,
    int count,
    Color color, {
    required IconData icon,
  }) => Padding(
    padding: const EdgeInsets.fromLTRB(4, 12, 4, 6),
    child: Row(
      children: [
        Icon(icon, size: 16, color: color),
        const SizedBox(width: 6),
        Flexible(
          child: Text(
            '$label · $count',
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
            style: NgType.label.copyWith(
              color: color,
              fontWeight: FontWeight.w700,
            ),
          ),
        ),
      ],
    ),
  );

  Widget _taskCard(_TaskEntry entry, bool usable) {
    final l = context.sharedL10n;
    final c = NgColors.of(context);
    final task = entry.task;
    final key = entry.key;
    final blocked = task.status == 'blocked';
    final done = task.status == 'done';
    final assignee = task.assignee ?? '';
    final member = _memberFor(assignee);
    final busy = _busyKey == key;
    final enabled = usable && _busyKey == null;
    final notice = _notices[key];
    final statusColor = switch (task.status) {
      'blocked' => c.danger,
      'done' => c.success,
      'running' => c.accentText,
      'review' || 'scheduled' => c.warning,
      _ => c.text3,
    };
    final others = done
        ? const <KanbanProfileEntry>[]
        : _profiles.where((p) => p.name != assignee).toList();
    final canOpenBoard = widget.onOpenBoard != null;

    return Padding(
      padding: const EdgeInsets.only(bottom: 8),
      child: Container(
        key: ValueKey('room-task-card-$key'),
        decoration: BoxDecoration(
          color: blocked ? c.dangerSoft : c.surface,
          borderRadius: BorderRadius.circular(NgRadii.md),
          border: Border.all(
            color: blocked ? c.danger : c.stroke,
            width: blocked ? 1.5 : 1,
          ),
        ),
        padding: const EdgeInsetsDirectional.fromSTEB(10, 10, 6, 10),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Row(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Padding(
                  padding: const EdgeInsets.only(top: 2),
                  child: member != null
                      ? widget.face(context, member, 30)
                      : CircleAvatar(
                          radius: 15,
                          backgroundColor: c.surface2,
                          child: Icon(
                            assignee.isEmpty
                                ? Icons.person_add_alt_1_outlined
                                : Icons.person_outline,
                            size: 17,
                            color: c.text3,
                          ),
                        ),
                ),
                const SizedBox(width: 10),
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(
                        task.title.isEmpty ? task.id : task.title,
                        maxLines: 3,
                        overflow: TextOverflow.ellipsis,
                        style: NgType.label.copyWith(
                          color: done ? c.text2 : c.text,
                        ),
                      ),
                      const SizedBox(height: 3),
                      Wrap(
                        spacing: 6,
                        runSpacing: 2,
                        crossAxisAlignment: WrapCrossAlignment.center,
                        children: [
                          Row(
                            mainAxisSize: MainAxisSize.min,
                            children: [
                              Icon(
                                blocked
                                    ? Icons.error_outline
                                    : kanbanStatusIcon(task.status),
                                size: 13,
                                color: statusColor,
                              ),
                              const SizedBox(width: 4),
                              Flexible(
                                child: Text(
                                  kanbanStatusLabel(l, task.status),
                                  key: ValueKey('room-task-status-$key'),
                                  style: NgType.caption.copyWith(
                                    color: statusColor,
                                    fontWeight: FontWeight.w700,
                                  ),
                                ),
                              ),
                            ],
                          ),
                          Text(
                            '·',
                            style: NgType.caption.copyWith(color: c.text3),
                          ),
                          Text(
                            assignee.isEmpty
                                ? l.ng_board_unassigned
                                : l.room_tasks_assigned_to(_nameFor(assignee)),
                            key: ValueKey('room-task-assignee-$key'),
                            style: NgType.caption.copyWith(
                              color: assignee.isEmpty ? c.warning : c.text2,
                              fontWeight: assignee.isEmpty
                                  ? FontWeight.w700
                                  : FontWeight.w500,
                            ),
                          ),
                        ],
                      ),
                    ],
                  ),
                ),
                if (busy)
                  const Padding(
                    padding: EdgeInsets.all(12),
                    child: SizedBox(
                      width: 18,
                      height: 18,
                      child: CircularProgressIndicator(strokeWidth: 2),
                    ),
                  )
                else
                  PopupMenuButton<String>(
                    key: ValueKey('room-task-menu-$key'),
                    tooltip: others.isEmpty
                        ? l.group_task_open_board
                        : (assignee.isEmpty
                              ? l.room_tasks_assign
                              : l.room_tasks_reassign),
                    enabled: enabled,
                    icon: Icon(
                      assignee.isEmpty
                          ? Icons.person_add_alt_1
                          : Icons.more_vert,
                      color: assignee.isEmpty && enabled ? c.accentText : null,
                    ),
                    onSelected: (value) {
                      if (value == _openBoardValue) {
                        widget.onOpenBoard?.call(entry.board, task.id);
                      } else if (value == _deleteValue) {
                        unawaited(_delete(entry));
                      } else {
                        unawaited(_assign(entry, value));
                      }
                    },
                    itemBuilder: (_) => [
                      if (!done) ...[
                        PopupMenuItem<String>(
                          enabled: false,
                          height: 32,
                          child: Text(
                            others.isEmpty
                                ? l.room_tasks_no_agents
                                : (assignee.isEmpty
                                      ? l.room_tasks_assign
                                      : l.room_tasks_reassign),
                            style: NgType.caption.copyWith(color: c.text3),
                          ),
                        ),
                        for (final p in others)
                          PopupMenuItem<String>(
                            key: ValueKey('room-task-assign-$key-${p.name}'),
                            value: p.name,
                            child: Row(
                              children: [
                                if (_memberFor(p.name) case final m?) ...[
                                  widget.face(context, m, 24),
                                  const SizedBox(width: 8),
                                ],
                                Flexible(
                                  child: Text(
                                    _nameFor(p.name),
                                    overflow: TextOverflow.ellipsis,
                                  ),
                                ),
                              ],
                            ),
                          ),
                      ],
                      if (canOpenBoard) ...[
                        if (!done) const PopupMenuDivider(),
                        PopupMenuItem<String>(
                          key: ValueKey('room-task-open-board-$key'),
                          value: _openBoardValue,
                          child: Text(l.group_task_open_board),
                        ),
                      ],
                      if (!done || canOpenBoard) const PopupMenuDivider(),
                      PopupMenuItem<String>(
                        key: ValueKey('room-task-delete-$key'),
                        value: _deleteValue,
                        child: Text(
                          l.ng_delete,
                          style: TextStyle(color: c.danger),
                        ),
                      ),
                    ],
                  ),
              ],
            ),
            if (blocked) ..._blockedControls(entry, enabled),
            if (notice != null)
              Padding(
                padding: const EdgeInsetsDirectional.fromSTEB(0, 8, 4, 0),
                child: Text(
                  notice.text,
                  key: ValueKey('room-task-notice-$key'),
                  style: NgType.caption.copyWith(
                    color: switch (notice.tone) {
                      _NoticeTone.ok => c.success,
                      _NoticeTone.warn => c.warning,
                      _NoticeTone.bad => c.danger,
                    },
                    fontWeight: FontWeight.w600,
                  ),
                ),
              ),
          ],
        ),
      ),
    );
  }

  static const _openBoardValue = '\u0000open-board';
  static const _deleteValue = '\u0000delete';

  List<Widget> _blockedControls(_TaskEntry entry, bool enabled) {
    final l = context.sharedL10n;
    final c = NgColors.of(context);
    final key = entry.key;
    final reason = entry.blockReason;
    final assignee = entry.task.assignee ?? '';
    final note = _note(key);
    return [
      const SizedBox(height: 8),
      Padding(
        padding: const EdgeInsetsDirectional.only(end: 4),
        child: Container(
          width: double.infinity,
          padding: const EdgeInsets.all(8),
          decoration: BoxDecoration(
            color: c.surface,
            borderRadius: BorderRadius.circular(NgRadii.sm),
            border: Border.all(color: c.danger.withValues(alpha: 0.35)),
          ),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(
                l.room_tasks_block_reason,
                style: NgType.caption.copyWith(
                  color: c.danger,
                  fontWeight: FontWeight.w700,
                ),
              ),
              const SizedBox(height: 2),
              SelectableText(
                reason.isEmpty ? l.room_tasks_no_reason : reason,
                key: ValueKey('room-task-reason-$key'),
                style: NgType.bodySmall.copyWith(
                  color: reason.isEmpty ? c.text3 : c.text,
                ),
              ),
            ],
          ),
        ),
      ),
      const SizedBox(height: 8),
      Padding(
        padding: const EdgeInsetsDirectional.only(end: 4),
        child: TextField(
          key: ValueKey('room-task-note-$key'),
          controller: note,
          enabled: enabled,
          minLines: 1,
          maxLines: 5,
          textCapitalization: TextCapitalization.sentences,
          onChanged: (_) => setState(() {}),
          decoration: InputDecoration(
            isDense: true,
            filled: true,
            fillColor: c.input,
            border: OutlineInputBorder(
              borderRadius: BorderRadius.circular(NgRadii.sm),
            ),
            hintText: assignee.isEmpty
                ? l.room_tasks_note_hint
                : l.room_tasks_note_hint_for(_nameFor(assignee)),
            helperText: assignee.isEmpty
                ? l.room_tasks_blocked_unassigned
                : l.room_tasks_note_explain,
            helperMaxLines: 4,
          ),
        ),
      ),
      const SizedBox(height: 6),
      Padding(
        padding: const EdgeInsetsDirectional.only(end: 4),
        child: Wrap(
          alignment: WrapAlignment.end,
          spacing: 8,
          runSpacing: 4,
          children: [
            if (note.text.trim().isNotEmpty)
              TextButton(
                key: ValueKey('room-task-send-only-$key'),
                onPressed: enabled
                    ? () => unawaited(_resolve(entry, unblock: false))
                    : null,
                child: Text(l.room_tasks_send_only),
              ),
            FilledButton(
              key: ValueKey('room-task-resolve-$key'),
              style: FilledButton.styleFrom(
                backgroundColor: c.danger,
                foregroundColor: c.onAccent,
              ),
              onPressed: enabled
                  ? () => unawaited(_resolve(entry, unblock: true))
                  : null,
              child: Text(
                note.text.trim().isEmpty
                    ? l.room_tasks_unblock
                    : l.room_tasks_send_unblock,
              ),
            ),
          ],
        ),
      ),
    ];
  }
}

class _Handled implements Exception {
  const _Handled();
}
