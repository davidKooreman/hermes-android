// Regression tests for Pantheon stale task refresh across the chat/room Kanban
// dock, BotRoomScreen header badge, RoomTasksPanel popup, KanbanBoardScreen,
// and Kanban events WebSocket liveness. Uses only base public APIs so the exact
// bytes run RED on base 219cd8e4 and GREEN with the fix.
import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:hermes_android/core/screens/bots_screen.dart';
import 'package:hermes_android/core/screens/kanban_board_screen.dart';
import 'package:hermes_android/core/services/chat_kanban_dock.dart';
import 'package:hermes_android/core/services/connection_manager.dart';
import 'package:hermes_android/core/services/connection_mutation_barrier.dart';
import 'package:hermes_android/core/services/remote_workspace.dart';
import 'package:hermes_android/l10n/app_localizations.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'support/bots_review_fixture.dart';
import 'support/fake_kanban_source.dart';
import 'support/kanban_review_fixture.dart';
import 'support/room_contract_fixture.dart';

const _board = 'default';

List<String> _thirteenIds() => [for (var i = 1; i <= 13; i++) 't_pantheon_$i'];

/// Socket double that supports real disconnect/reconnect invalidation through
/// WorkspaceTarget.observeInvalidation and socketEpoch/isConnected.
class _ReconnectableSocket extends BotsReviewSocket {
  _ReconnectableSocket(super.baseUrl, super.gateway);

  bool _connected = true;
  int _epoch = 1;
  final _observers = <void Function()>{};

  @override
  bool get isConnected => _connected;

  @override
  int get socketEpoch => _epoch;

  @override
  void Function() observeWorkspaceBindings(void Function() changed) {
    _observers.add(changed);
    return () => _observers.remove(changed);
  }

  void disconnect() {
    _connected = false;
    _epoch++;
    for (final observer in List.of(_observers)) {
      observer();
    }
  }
}

class _ReconnectHarness {
  _ReconnectHarness({
    required this.gateway,
    required this.httpClient,
    this.connectionId = 'c-bots',
    this.profile = 'work',
  }) {
    dashboard = DashboardClient(
      host: '127.0.0.1',
      port: 9,
      username: 'fixture',
      password: 'fixture-password',
      gatewayProfile: profile,
      httpClient: httpClient,
    );
    activeSocket = _ReconnectableSocket(dashboard.baseUrl, gateway);
    owner = RemoteWorkspaceOwner(
      connectionId: connectionId,
      expectedBaseUrl: dashboard.baseUrl,
      profile: profile,
      dashboard: dashboard,
      connect: () async {
        final pending = connectHold;
        if (pending != null) await pending.future;
        if (offline) {
          throw const WorkspaceException(WorkspaceFailure.unavailable);
        }
        return activeSocket;
      },
      ownsSocket: (ws) =>
          identical(ws, activeSocket) && activeSocket.isConnected,
    );
  }

  final BotsReviewGateway gateway;
  final http.Client httpClient;
  final String connectionId;
  final String profile;
  late final DashboardClient dashboard;
  late final RemoteWorkspaceOwner owner;
  late _ReconnectableSocket activeSocket;
  bool offline = false;
  Completer<void>? connectHold;

  void dropSocket({bool stayOffline = false}) {
    offline = stayOffline;
    activeSocket.disconnect();
  }

  void reconnect() {
    offline = false;
    activeSocket = _ReconnectableSocket(dashboard.baseUrl, gateway);
  }
}

class _ThirteenTasksGateway extends RoomContractGateway {
  _ThirteenTasksGateway(super.fixture, List<String> ids) {
    state['kanban_tasks'] = [
      for (final id in ids) {'board': _board, 'task_id': id},
    ];
  }

  @override
  Future<Map<String, dynamic>> handle(
    String method,
    Map<String, dynamic> params,
  ) async {
    if (method == 'groups.state') {
      if (params['room_id'] != (state['room'] as Map)['room_id']) {
        throw StateError('Unexpected room_id: ${params['room_id']}');
      }
      calls.add(BotsReviewCall(method, Map.of(params)));
      publishedStates.add(cloneRoomJson(state));
      return {'result': cloneRoomJson(state)};
    }
    if (method == 'profiles.list') {
      calls.add(BotsReviewCall(method, Map.of(params)));
      return {
        'result': {
          'profiles': [
            for (final name in ['default', 'reviewer'])
              {'name': name, 'path': '/fixture/$name', 'is_default': false},
          ],
        },
      };
    }
    return super.handle(method, params);
  }
}

class _ThirteenTasksHttp {
  _ThirteenTasksHttp(
    this.fixture,
    this.ids, {
    int initialBlocked = 1,
    this.includeUnlinkedBlocked = false,
  }) {
    _rebuildBoard(blockedCount: initialBlocked);
  }

  final RoomContractFixture fixture;
  final List<String> ids;
  final Map<String, Map<String, dynamic>> details = {};
  final List<http.Request> requests = [];

  /// When non-null, task detail reads for these IDs return HTTP 503.
  final Set<String> failingTaskIds = {};

  /// When true, board and detail GETs return HTTP 503.
  bool failAllReads = false;

  /// Optional unlinked task on the board to verify causal room isolation.
  bool includeUnlinkedBlocked = false;

  late Map<String, dynamic> board;

  void setBlockedCount(int count) => _rebuildBoard(blockedCount: count);

  void _rebuildBoard({required int blockedCount}) {
    final nextBoard = fixture.board;
    final columns = nextBoard['columns'] as List;
    for (final col in columns) {
      (col['tasks'] as List).clear();
    }
    final template = fixture.cards.first;
    for (var i = 0; i < ids.length; i++) {
      final id = ids[i];
      final blocked = i < blockedCount;
      final status = blocked ? 'blocked' : 'todo';
      final card = cloneRoomJson(template)
        ..['id'] = id
        ..['title'] = 'Task ${i + 1}'
        ..['status'] = status
        ..['assignee'] = 'default'
        ..['block_reason'] = blocked ? 'Need input ${i + 1}' : null;
      (columns.firstWhere((c) => c['name'] == status)['tasks'] as List).add(
        card,
      );

      final detail = fixture.detail;
      (detail['task'] as Map).addAll(<String, dynamic>{
        'id': id,
        'title': 'Task ${i + 1}',
        'status': status,
        'assignee': 'default',
        'block_reason': blocked ? 'Need input ${i + 1}' : null,
      });
      detail['comments'] = <dynamic>[];
      details[id] = detail;
    }
    if (includeUnlinkedBlocked) {
      final unlinked = cloneRoomJson(template)
        ..['id'] = 't_foreign_blocked'
        ..['title'] = 'Unlinked board card'
        ..['status'] = 'blocked'
        ..['assignee'] = 'default';
      (columns.firstWhere((c) => c['name'] == 'blocked')['tasks'] as List).add(
        unlinked,
      );
    }
    nextBoard['latest_event_id'] = (nextBoard['latest_event_id'] as int) + 1;
    board = nextBoard;
  }

  late final http.Client client = MockClient((request) async {
    requests.add(request);
    final path = request.url.path;
    http.Response reply(Object value, [int status = 200]) =>
        http.Response(jsonEncode(value), status);
    if (path == '/auth/password-login') {
      return http.Response(
        '{"ok":true}',
        200,
        headers: {'set-cookie': 'hermes_session_at=fixture-cookie'},
      );
    }
    if (path.endsWith('/profiles')) {
      return reply({
        'profiles': [
          {'name': 'default'},
          {'name': 'reviewer'},
        ],
      });
    }
    if (path.endsWith('/boards')) return reply(fixture.data['boards']);
    if (path.endsWith('/board')) {
      if (failAllReads) return reply({'detail': 'unavailable'}, 503);
      return reply(board);
    }
    final match = RegExp(r'/tasks/([A-Za-z0-9_]+)$').firstMatch(path);
    if (match != null && request.method == 'GET') {
      final id = match.group(1)!;
      if (failAllReads || failingTaskIds.contains(id)) {
        return reply({'detail': 'temporarily unavailable'}, 503);
      }
      final detail = details[id];
      if (detail == null) return reply({}, 404);
      return reply(detail);
    }
    return reply({}, 404);
  });
}

Widget _roomApp(RemoteWorkspaceOwner owner, RoomContractGateway gateway) =>
    MaterialApp(
      localizationsDelegates: AppLocalizations.localizationsDelegates,
      supportedLocales: AppLocalizations.supportedLocales,
      home: BotRoomScreen(
        owner: owner,
        route: owner.route(),
        connection: botsReviewConnection,
        room: RoomSummary.fromJson(gateway.state['room'] as Map),
      ),
    );

/// Fake source that can throw a socket-gone stale exception on demand.
class _SocketGoneKanbanSource extends FakeKanbanSource {
  bool throwSocketGone = false;

  @override
  Future<KanbanBoardSnapshot> snapshot(String board) async {
    if (throwSocketGone) {
      requests.add('board:$board');
      throw const WorkspaceException(WorkspaceFailure.stale, socketGone: true);
    }
    return super.snapshot(board);
  }
}

Future<void> _pauseAndResume(WidgetTester tester) async {
  for (final state in const [
    AppLifecycleState.inactive,
    AppLifecycleState.hidden,
    AppLifecycleState.paused,
    AppLifecycleState.hidden,
    AppLifecycleState.inactive,
    AppLifecycleState.resumed,
  ]) {
    tester.binding.handleAppLifecycleStateChanged(state);
    await tester.pump();
  }
}

void main() {
  setUp(() => SharedPreferences.setMockInitialValues({}));

  group('dock stale socket and unchanged linked IDs recovery (1 -> 13)', () {
    testWidgets(
      'stale socket maps to unreachable, retries linked cards, and replaceLinkedCards with unchanged IDs recovers 1 -> 13',
      (tester) async {
        final ids = _thirteenIds();
        final source = _SocketGoneKanbanSource()..streams = false;
        for (var i = 0; i < ids.length; i++) {
          source.put(_board, {
            'id': ids[i],
            'title': 'Card ${i + 1}',
            'status': i == 0 ? 'blocked' : 'done',
            'assignee': 'default',
          });
        }

        final dock = ChatKanbanDockController(
          connectionId: 'conn-pantheon',
          profile: 'work',
          onlyLinkedCards: true,
          openSource: () => source,
          pollInterval: const Duration(seconds: 5),
        );
        addTearDown(dock.dispose);
        dock.attach();
        dock.replaceLinkedCards([
          for (final id in ids)
            ChatKanbanSeed(board: _board, taskId: id, linked: true),
        ]);
        await tester.pump();
        await tester.pump();

        expect(
          dock.cards.where((c) => c.status == 'blocked').length,
          1,
          reason: 'initial load sees 1 blocked card',
        );

        // Simulate dropped socket during a poll/refresh.
        source.throwSocketGone = true;
        await dock.refresh();
        await tester.pump();

        expect(
          dock.block,
          ChatKanbanBlock.unreachable,
          reason:
              'a dropped socket must be treated as unreachable, not permanent stale',
        );
        expect(
          dock.debugWatching,
          isTrue,
          reason: 'unreachable linked-card dock must keep a retry timer armed',
        );

        // Server updates all 13 cards to blocked while task IDs are unchanged.
        source.throwSocketGone = false;
        for (var i = 0; i < ids.length; i++) {
          source.put(_board, {
            'id': ids[i],
            'title': 'Card ${i + 1}',
            'status': 'blocked',
            'assignee': 'default',
          });
        }

        // Unchanged task IDs from groups.state must recover after failure.
        dock.replaceLinkedCards([
          for (final id in ids)
            ChatKanbanSeed(board: _board, taskId: id, linked: true),
        ]);
        await tester.pump();
        await tester.pump();

        expect(dock.block, isNull);
        expect(dock.cards.where((c) => c.status == 'blocked').length, 13);

        // Even after a non-socketGone stale block, unchanged IDs still trigger
        // a recovery read when groups.state delivers the same room links.
        source.failure = WorkspaceFailure.stale;
        await dock.refresh();
        await tester.pump();
        expect(dock.block, ChatKanbanBlock.stale);

        source.failure = null;
        source.put(_board, {
          'id': ids.first,
          'title': 'Card 1',
          'status': 'running',
          'assignee': 'default',
        });
        dock.replaceLinkedCards([
          for (final id in ids)
            ChatKanbanSeed(board: _board, taskId: id, linked: true),
        ]);
        await tester.pump();
        await tester.pump();

        expect(dock.block, isNull);
        expect(dock.cards.where((c) => c.status == 'blocked').length, 12);
        expect(dock.cards.where((c) => c.status == 'running').length, 1);

        dock.detach();
        expect(dock.debugWatching, isFalse);
      },
    );
  });

  group('BotRoomScreen badge recovery without remount', () {
    testWidgets(
      'actual BotRoomScreen badge shows warning on stale/unreachable dock and recovers 1 -> 13 after socket reconnect without remount, preserving causal room isolation',
      (tester) async {
        final fixture = RoomContractFixture();
        final ids = _thirteenIds();
        final gateway = _ThirteenTasksGateway(fixture, ids);
        final httpFixture = _ThirteenTasksHttp(
          fixture,
          ids,
          initialBlocked: 1,
          includeUnlinkedBlocked: true,
        );
        final harness = _ReconnectHarness(
          gateway: gateway,
          httpClient: httpFixture.client,
        );
        addTearDown(harness.owner.close);

        await tester.pumpWidget(_roomApp(harness.owner, gateway));
        await botsShown(tester, find.byKey(const Key('room-tasks-open')));
        await botsStep(tester, 10);

        Badge readBadge() =>
            tester.widget<Badge>(find.byKey(const Key('room-tasks-badge')));

        // Initial healthy state: only the 1 linked blocked card is counted
        // (never the unlinked board card).
        await botsShown(
          tester,
          find.byWidgetPredicate(
            (w) =>
                w.key == const Key('room-tasks-badge') &&
                w is Badge &&
                w.isLabelVisible,
          ),
        );
        expect(readBadge().isLabelVisible, isTrue);
        expect((readBadge().label as Text).data, '1');

        // Socket drops and stays offline briefly; next room/dock tick fails.
        harness.dropSocket(stayOffline: true);
        httpFixture.failAllReads = true;
        await tester.pump(const Duration(seconds: 16));
        await botsStep(tester, 8);

        // Badge must warn instead of silently showing stale "1".
        expect(readBadge().isLabelVisible, isTrue);
        expect(
          (readBadge().label as Text).data,
          '!',
          reason: 'stale/unreachable dock must warn on the header badge',
        );

        // Reconnect without remounting BotRoomScreen; board now has all 13
        // linked cards blocked (+ 1 unlinked blocked card that must be ignored).
        httpFixture
          ..failAllReads = false
          ..setBlockedCount(13);
        harness.reconnect();
        await tester.pump(const Duration(seconds: 4));
        await botsShown(
          tester,
          find.byWidgetPredicate(
            (w) =>
                w.key == const Key('room-tasks-badge') &&
                w is Badge &&
                w.isLabelVisible &&
                w.label is Text &&
                (w.label! as Text).data == '13',
          ),
        );

        expect(readBadge().isLabelVisible, isTrue);
        expect(
          (readBadge().label as Text).data,
          '13',
          reason:
              'badge must recover 1 -> 13 without remounting and exclude unlinked cards',
        );
      },
    );
  });

  group('RoomTasksPanel partial reads, stale errors, resume and reconnect', () {
    testWidgets(
      'partial initial read (1 of 13) shows explicit warning rather than presenting incomplete list as full',
      (tester) async {
        final fixture = RoomContractFixture();
        final ids = _thirteenIds();
        final gateway = _ThirteenTasksGateway(fixture, ids);
        final httpFixture = _ThirteenTasksHttp(fixture, ids, initialBlocked: 13)
          ..failingTaskIds.addAll(ids.skip(1));
        final harness = _ReconnectHarness(
          gateway: gateway,
          httpClient: httpFixture.client,
        );
        addTearDown(harness.owner.close);

        await tester.pumpWidget(_roomApp(harness.owner, gateway));
        await botsShown(tester, find.byKey(const Key('room-tasks-open')));
        await botsStep(tester, 8);
        await tester.tap(find.byKey(const Key('room-tasks-open')));
        await botsShown(
          tester,
          find.byKey(ValueKey('room-task-card-$_board/${ids.first}')),
        );
        expect(
          find.byKey(const Key('room-tasks-partial-warning')),
          findsOneWidget,
          reason: '1-of-13 partial read must display a warning banner',
        );
        expect(find.textContaining('1/13'), findsOneWidget);

        // Recover: clearing failures and tapping Refresh loads all 13 cleanly.
        httpFixture.failingTaskIds.clear();
        await tester.tap(find.byKey(const Key('room-tasks-refresh')));
        await botsShown(
          tester,
          find.descendant(
            of: find.byKey(const Key('room-tasks-summary')),
            matching: find.text('13 blocked'),
            matchRoot: true,
          ),
        );

        expect(
          find.byKey(const Key('room-tasks-partial-warning')),
          findsNothing,
        );
        expect(
          tester.widget<Text>(find.byKey(const Key('room-tasks-summary'))).data,
          '13 blocked',
        );
      },
    );

    testWidgets(
      'partial refresh retains prior known cards and user typed note while showing warning; silent refresh error also surfaces warning',
      (tester) async {
        final fixture = RoomContractFixture();
        final ids = _thirteenIds();
        final gateway = _ThirteenTasksGateway(fixture, ids);
        final httpFixture = _ThirteenTasksHttp(fixture, ids, initialBlocked: 2);
        final harness = _ReconnectHarness(
          gateway: gateway,
          httpClient: httpFixture.client,
        );
        addTearDown(harness.owner.close);

        await tester.pumpWidget(_roomApp(harness.owner, gateway));
        await botsShown(tester, find.byKey(const Key('room-tasks-open')));
        await botsStep(tester, 8);
        await tester.tap(find.byKey(const Key('room-tasks-open')));
        await botsShown(
          tester,
          find.byKey(ValueKey('room-task-note-$_board/${ids.first}')),
        );

        final noteField = find.byKey(
          ValueKey('room-task-note-$_board/${ids.first}'),
        );
        await tester.enterText(noteField, 'Keep this draft answer');
        await tester.pump();

        // Next refresh fails for 12 of 13 cards: prior cards & typed note stay.
        httpFixture.failingTaskIds.addAll(ids.skip(1));
        await tester.tap(find.byKey(const Key('room-tasks-refresh')));
        await botsShown(
          tester,
          find.byKey(const Key('room-tasks-partial-warning')),
        );

        expect(
          find.byKey(const Key('room-tasks-partial-warning')),
          findsOneWidget,
        );
        expect(
          tester.widget<TextField>(noteField).controller!.text,
          'Keep this draft answer',
        );
        expect(
          find.byKey(ValueKey('room-task-card-$_board/${ids[1]}')),
          findsOneWidget,
          reason: 'prior known second blocked card must not vanish on 503',
        );

        // Silent poll error with all reads failing keeps cards + note + warning.
        httpFixture
          ..failingTaskIds.clear()
          ..failAllReads = true;
        await tester.pump(const Duration(seconds: 16));
        await botsShown(tester, find.textContaining('0/13'));

        expect(
          find.byKey(const Key('room-tasks-partial-warning')),
          findsOneWidget,
        );
        expect(
          tester.widget<TextField>(noteField).controller!.text,
          'Keep this draft answer',
        );
      },
    );

    testWidgets(
      'open task popup recovers across socket reconnect and app resume, preserves typed note, and still revokes on account change',
      (tester) async {
        final fixture = RoomContractFixture();
        final ids = _thirteenIds();
        final gateway = _ThirteenTasksGateway(fixture, ids);
        final httpFixture = _ThirteenTasksHttp(fixture, ids, initialBlocked: 1);
        final harness = _ReconnectHarness(
          gateway: gateway,
          httpClient: httpFixture.client,
        );
        addTearDown(harness.owner.close);
        addTearDown(
          () => tester.binding.handleAppLifecycleStateChanged(
            AppLifecycleState.resumed,
          ),
        );

        await tester.pumpWidget(_roomApp(harness.owner, gateway));
        await botsShown(tester, find.byKey(const Key('room-tasks-open')));
        await botsStep(tester, 8);
        await tester.tap(find.byKey(const Key('room-tasks-open')));
        await botsShown(
          tester,
          find.byKey(ValueKey('room-task-note-$_board/${ids.first}')),
        );

        final noteField = find.byKey(
          ValueKey('room-task-note-$_board/${ids.first}'),
        );
        await tester.enterText(noteField, 'Draft survives reconnect');
        await tester.pump();
        expect(
          tester.widget<Text>(find.byKey(const Key('room-tasks-summary'))).data,
          '1 blocked · 12 active',
        );

        // Drop the socket that the popup's initial WorkspaceTarget pinned to,
        // update the board to 13 blocked, reconnect, and resume the app.
        harness.dropSocket(stayOffline: true);
        await botsStep(tester, 6);

        // Refresh button remains enabled because the same owner/room can rebind.
        final refreshDuringDrop = tester.widget<IconButton>(
          find.byKey(const Key('room-tasks-refresh')),
        );
        expect(refreshDuringDrop.onPressed, isNotNull);

        httpFixture.setBlockedCount(13);
        harness.reconnect();
        await _pauseAndResume(tester);
        await botsShown(
          tester,
          find.descendant(
            of: find.byKey(const Key('room-tasks-summary')),
            matching: find.text('13 blocked'),
            matchRoot: true,
          ),
        );

        expect(
          tester.widget<Text>(find.byKey(const Key('room-tasks-summary'))).data,
          '13 blocked',
          reason: 'open popup must rebind and refresh on reconnect/resume',
        );
        expect(
          tester.widget<TextField>(noteField).controller!.text,
          'Draft survives reconnect',
        );
        expect(find.byKey(const Key('room-tasks-stale-warning')), findsNothing);

        // Account mutation permanently revokes the popup (cannot cross account).
        final barrier = ConnectionMutationBarrier.begin([
          botsReviewConnection.id,
        ]);
        barrier.release();
        await botsStep(tester, 8);

        expect(find.byKey(const Key('room-tasks-stale')), findsOneWidget);
        final refreshAfterAccountChange = tester.widget<IconButton>(
          find.byKey(const Key('room-tasks-refresh')),
        );
        expect(refreshAfterAccountChange.onPressed, isNull);
      },
    );
  });

  group('KanbanBoardScreen reconnect, lifecycle, errors and isolation', () {
    testWidgets(
      'existing snapshot errors remain visible without clearing cards and Retry recovers',
      (tester) async {
        tester.view.physicalSize = const Size(1280, 900);
        tester.view.devicePixelRatio = 1.0;
        addTearDown(tester.view.reset);

        final api = KanbanReviewApi();
        var failBoard = false;
        final client = MockClient((request) async {
          if (failBoard && request.url.path.endsWith('/plugins/kanban/board')) {
            return http.Response(jsonEncode({'detail': 'db busy'}), 503);
          }
          final copy = http.Request(request.method, request.url)
            ..headers.addAll(request.headers)
            ..bodyBytes = request.bodyBytes;
          return http.Response.fromStream(await api.client.send(copy));
        });
        final owner = kanbanReviewOwner(client);
        addTearDown(owner.close);

        await tester.pumpWidget(kanbanReviewApp(owner));
        await kanbanShown(
          tester,
          find.byKey(const Key('kanban-card-t_ready_0')),
        );

        failBoard = true;
        await tester.tap(find.byKey(const Key('kanban-refresh-button')));
        await kanbanStep(tester);

        // Good cards stay visible AND error banner is surfaced.
        expect(find.byKey(const Key('kanban-card-t_ready_0')), findsOneWidget);
        expect(
          find.byKey(const Key('kanban-refresh-error-banner')),
          findsOneWidget,
        );

        failBoard = false;
        await tester.tap(find.byKey(const Key('kanban-refresh-error-retry')));
        await kanbanStep(tester);

        expect(
          find.byKey(const Key('kanban-refresh-error-banner')),
          findsNothing,
        );
        expect(find.byKey(const Key('kanban-card-t_ready_0')), findsOneWidget);
      },
    );

    testWidgets(
      'board reconnects after socket drop, refreshes on foreground resume, pauses polling on hidden route, ignores late old-profile responses, and disposes cleanly',
      (tester) async {
        tester.view.physicalSize = const Size(1280, 900);
        tester.view.devicePixelRatio = 1.0;
        addTearDown(tester.view.reset);
        addTearDown(
          () => tester.binding.handleAppLifecycleStateChanged(
            AppLifecycleState.resumed,
          ),
        );

        var extraCard = false;
        var boardReads = 0;
        final baseApi = KanbanReviewApi();
        Future<http.Response> forward(http.Request request) async {
          final copy = http.Request(request.method, request.url)
            ..headers.addAll(request.headers)
            ..bodyBytes = request.bodyBytes;
          return http.Response.fromStream(await baseApi.client.send(copy));
        }

        final clientA = MockClient((request) async {
          if (request.url.path == '/api/auth/ws-ticket') {
            return http.Response('{}', 404);
          }
          if (request.url.path.endsWith('/plugins/kanban/board')) {
            boardReads++;
            final res = await forward(request);
            if (!extraCard) return res;
            final decoded = jsonDecode(res.body) as Map<String, dynamic>;
            final ready = (decoded['columns'] as List).firstWhere(
              (c) => c['name'] == 'ready',
            );
            (ready['tasks'] as List).add({
              'id': 't_reconnected_1',
              'title': 'Arrived after reconnect',
              'status': 'ready',
              'assignee': 'work',
              'priority': 1,
            });
            decoded['latest_event_id'] = 20;
            return http.Response(jsonEncode(decoded), 200);
          }
          return forward(request);
        });
        final harnessA = _ReconnectHarness(
          gateway: BotsReviewGateway(),
          httpClient: clientA,
          connectionId: kanbanReviewConnection.id,
          profile: 'work',
        );
        addTearDown(harnessA.owner.close);

        final navKey = GlobalKey<NavigatorState>();
        Widget buildApp(RemoteWorkspaceOwner owner) => MaterialApp(
          navigatorKey: navKey,
          localizationsDelegates: AppLocalizations.localizationsDelegates,
          supportedLocales: AppLocalizations.supportedLocales,
          home: KanbanBoardScreen(
            owner: owner,
            route: owner.route(),
            connection: kanbanReviewConnection,
            enableLivePolling: true,
          ),
        );

        await tester.pumpWidget(buildApp(harnessA.owner));
        await kanbanShown(
          tester,
          find.byKey(const Key('kanban-card-t_ready_0')),
        );
        await kanbanStep(tester);

        // Drop old socket, add new card on server, reconnect socket -> board
        // rebinds current target and recovers.
        harnessA.dropSocket(stayOffline: true);
        await kanbanStep(tester);
        extraCard = true;
        harnessA.reconnect();
        await tester.pump(const Duration(seconds: 16));
        await kanbanStep(tester);

        expect(
          find.byKey(const Key('kanban-card-t_reconnected_1')),
          findsOneWidget,
          reason: 'polling/reconnect must rebind after old socket invalidation',
        );

        // Foreground lifecycle resume triggers a refresh.
        final readsBeforeResume = boardReads;
        await _pauseAndResume(tester);
        await kanbanStep(tester);
        expect(boardReads, greaterThan(readsBeforeResume));

        // Pushing another route over KanbanBoardScreen stops polling (no leak).
        navKey.currentState!.push(
          MaterialPageRoute<void>(
            builder: (_) => const Scaffold(body: Text('Covering route')),
          ),
        );
        await kanbanStep(tester);
        final readsWhileCovered = boardReads;
        await tester.pump(const Duration(seconds: 45));
        await kanbanStep(tester);
        expect(
          boardReads,
          readsWhileCovered,
          reason: 'hidden board route must not leak polling timers',
        );

        // Pop back to board, hold a board response on owner A, then switch
        // widget to owner B (different profile): late owner A reply is ignored.
        navKey.currentState!.pop();
        await kanbanStep(tester);

        final holdOld = Completer<void>();
        final clientOldSlow = MockClient((request) async {
          if (request.url.path == '/api/auth/ws-ticket') {
            return http.Response('{}', 404);
          }
          if (request.url.path.endsWith('/plugins/kanban/board')) {
            await holdOld.future;
          }
          return forward(request);
        });
        final harnessOld = _ReconnectHarness(
          gateway: BotsReviewGateway(),
          httpClient: clientOldSlow,
          connectionId: 'c-old',
          profile: 'work',
        );
        addTearDown(harnessOld.owner.close);

        final clientNew = MockClient((request) async {
          if (request.url.path == '/api/auth/ws-ticket') {
            return http.Response('{}', 404);
          }
          if (request.url.path.endsWith('/plugins/kanban/board')) {
            return http.Response(
              jsonEncode({
                'columns': [
                  for (final col in kanbanWorkflowColumns)
                    {
                      'name': col,
                      'tasks': col == 'ready'
                          ? [
                              {
                                'id': 't_profile_b_only',
                                'title': 'Profile B card',
                                'status': 'ready',
                                'assignee': 'reviewer',
                              },
                            ]
                          : const [],
                    },
                ],
                'tenants': const [],
                'assignees': const ['reviewer'],
                'latest_event_id': 3,
                'now': 1700000000,
              }),
              200,
            );
          }
          return forward(request);
        });
        final harnessNew = _ReconnectHarness(
          gateway: BotsReviewGateway(),
          httpClient: clientNew,
          connectionId: 'c-new',
          profile: 'reviewer',
        );
        addTearDown(harnessNew.owner.close);

        await tester.pumpWidget(buildApp(harnessOld.owner));
        await kanbanStep(tester, 3);
        // Switch while old connection's board read is still in flight.
        await tester.pumpWidget(buildApp(harnessNew.owner));
        await kanbanShown(
          tester,
          find.byKey(const Key('kanban-card-t_profile_b_only')),
        );
        holdOld.complete();
        await kanbanStep(tester);

        expect(
          find.byKey(const Key('kanban-card-t_profile_b_only')),
          findsOneWidget,
        );
        expect(
          find.byKey(const Key('kanban-card-t_ready_0')),
          findsNothing,
          reason: 'late old connection/profile response must be ignored',
        );

        // Disposing the screen cancels timers/streams cleanly.
        final readsBeforeDispose = boardReads;
        await tester.pumpWidget(const SizedBox.shrink());
        await tester.pump(const Duration(seconds: 45));
        expect(boardReads, readsBeforeDispose);
      },
    );
  });

  group('kanban events WebSocket liveness', () {
    test(
      'openKanbanEventsSocket enables a bounded pingInterval and cleans up on close',
      () async {
        final savedOverrides = HttpOverrides.current;
        HttpOverrides.global = null;
        addTearDown(() => HttpOverrides.global = savedOverrides);
        final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
        addTearDown(() => server.close(force: true));

        server.listen((req) async {
          if (req.uri.path == '/auth/password-login') {
            req.response.headers.set(
              'set-cookie',
              'hermes_session_at=cookie-ping',
            );
            req.response.write(jsonEncode({'ok': true}));
            await req.response.close();
            return;
          }
          if (req.uri.path == '/api/auth/ws-ticket') {
            req.response.write(
              jsonEncode({'ticket': 'ping-ticket-1', 'ttl_seconds': 30}),
            );
            await req.response.close();
            return;
          }
          if (req.uri.path == '/api/plugins/kanban/events') {
            final ws = await WebSocketTransformer.upgrade(req);
            ws.listen((_) {}, cancelOnError: true);
            return;
          }
          req.response.statusCode = 404;
          await req.response.close();
        });

        final dashboard = DashboardClient(
          host: '127.0.0.1',
          port: server.port,
          username: 'admin',
          password: 'secret-password',
          gatewayProfile: 'work',
        );
        addTearDown(dashboard.close);

        final socket = await dashboard.openKanbanEventsSocket(
          board: 'ops-board',
          since: 0,
          check: () {},
        );
        addTearDown(() => socket.close(WebSocketStatus.normalClosure));

        expect(
          socket.pingInterval,
          isNotNull,
          reason:
              'events WebSocket must configure pingInterval so half-open sockets do not suppress fallback polling',
        );
        expect(
          socket.pingInterval!,
          lessThanOrEqualTo(const Duration(seconds: 30)),
        );
        expect(socket.pingInterval!, greaterThan(Duration.zero));
        await socket.close(WebSocketStatus.normalClosure);
      },
    );
  });
}
