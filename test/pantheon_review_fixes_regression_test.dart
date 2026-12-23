// Regression tests for the 5 independent-review bugs + popup mutation carryover
// hardening. Every test here is designed to fail RED on 80cbc5b6 and pass GREEN
// after the review-fix pass.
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
import 'package:hermes_android/core/services/ws_client.dart';
import 'package:hermes_android/core/widgets/room_tasks_sheet.dart';
import 'package:hermes_android/l10n/app_localizations.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'support/bots_review_fixture.dart';
import 'support/fake_kanban_source.dart';
import 'support/kanban_review_fixture.dart';
import 'support/room_contract_fixture.dart';

const _board = 'default';

/// Socket double supporting real invalidation notifications via
/// `observeWorkspaceBindings` and `socketEpoch`/`isConnected`.
class _LiveTestSocket extends BotsReviewSocket {
  _LiveTestSocket(super.baseUrl, super.gateway);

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

  void disconnect({bool swallowObserverErrors = false}) {
    _connected = false;
    _epoch++;
    for (final observer in List.of(_observers)) {
      if (swallowObserverErrors) {
        try {
          observer();
        } catch (_) {
          // Matches WsClient._notifyWorkspaceBindings swallow behavior.
        }
      } else {
        observer();
      }
    }
  }
}

/// Bare Fake implementing WsClient WITHOUT observeWorkspaceBindings.
class _BareSocketNoBindingHook extends Fake implements WsClient {
  _BareSocketNoBindingHook(this.baseUrl);
  @override
  final String baseUrl;
  @override
  int get socketEpoch => 1;
  @override
  bool get isConnected => true;
  @override
  Future<Map<String, dynamic>> waitForGatewayReady({
    Duration timeout = const Duration(seconds: 15),
  }) async => {};
}

class _OwnerRig {
  _OwnerRig({
    required this.gateway,
    required this.httpClient,
    this.connectionId = 'c-bots',
    this.profile = 'work',
    this.port = 9,
    this.emitReconnectedOnInitialConnect = false,
  }) {
    dashboard = DashboardClient(
      host: '127.0.0.1',
      port: port,
      username: 'fixture',
      password: 'fixture-password',
      gatewayProfile: profile,
      httpClient: httpClient,
    );
    activeSocket = _LiveTestSocket(dashboard.baseUrl, gateway);
    owner = RemoteWorkspaceOwner(
      connectionId: connectionId,
      expectedBaseUrl: dashboard.baseUrl,
      profile: profile,
      dashboard: dashboard,
      reconnected: _reconnected.stream,
      connect: () async {
        connectCalls++;
        final hold = connectHold;
        if (hold != null) await hold.future;
        if (offline) {
          throw const WorkspaceException(WorkspaceFailure.unavailable);
        }
        if (emitReconnectedOnInitialConnect && !_initialConnectEmitted) {
          _initialConnectEmitted = true;
          if (!_reconnected.isClosed) _reconnected.add(null);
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
  final int port;
  final bool emitReconnectedOnInitialConnect;
  final _reconnected = StreamController<void>.broadcast();
  late final DashboardClient dashboard;
  late final RemoteWorkspaceOwner owner;
  late _LiveTestSocket activeSocket;
  bool offline = false;
  Completer<void>? connectHold;
  int connectCalls = 0;
  bool _initialConnectEmitted = false;

  void dropSocket({
    bool stayOffline = false,
    bool swallowObserverErrors = false,
  }) {
    offline = stayOffline;
    activeSocket.disconnect(swallowObserverErrors: swallowObserverErrors);
  }

  void reconnect({bool fireEvent = true}) {
    offline = false;
    activeSocket = _LiveTestSocket(dashboard.baseUrl, gateway);
    if (fireEvent && !_reconnected.isClosed) {
      _reconnected.add(null);
    }
  }

  Future<void> close() async {
    await owner.close();
    await _reconnected.close();
  }
}

class _RoomTasksGateway extends RoomContractGateway {
  _RoomTasksGateway(super.fixture, List<String> ids) {
    state['kanban_tasks'] = [
      for (final id in ids) {'board': _board, 'task_id': id},
    ];
  }

  Completer<void>? holdRoomState;

  @override
  Future<Map<String, dynamic>> handle(
    String method,
    Map<String, dynamic> params,
  ) async {
    if (method == 'groups.state') {
      final hold = holdRoomState;
      if (hold != null) {
        holdRoomState = null;
        await hold.future;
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

class _MutableRoomKanbanHttp {
  _MutableRoomKanbanHttp(this.fixture) {
    _addCard(
      id: 't_blocked_1',
      title: 'Blocked task 1',
      status: 'blocked',
      assignee: 'default',
      blockReason: 'Waiting on spec',
    );
    _addCard(
      id: 't_open_2',
      title: 'Open task 2',
      status: 'todo',
      assignee: null,
    );
  }

  final RoomContractFixture fixture;
  final Map<String, Map<String, dynamic>> details = {};
  final List<http.Request> requests = [];
  Completer<void>? holdNextComment;
  int _createdSeq = 0;

  void _addCard({
    required String id,
    required String title,
    required String status,
    required String? assignee,
    String? blockReason,
    String body = '',
  }) {
    final detail = fixture.detail;
    (detail['task'] as Map).addAll(<String, dynamic>{
      'id': id,
      'title': title,
      'body': body,
      'status': status,
      'assignee': assignee,
      'block_reason': blockReason,
      'archived': false,
    });
    detail['comments'] = <dynamic>[];
    details[id] = detail;
  }

  Map<String, dynamic> _boardJson() {
    final nextBoard = fixture.board;
    final columns = nextBoard['columns'] as List;
    for (final col in columns) {
      (col['tasks'] as List).clear();
    }
    for (final detail in details.values) {
      final task = cloneRoomJson(detail['task'] as Map);
      final status = task['status'] as String;
      final col = columns.firstWhere(
        (c) => c['name'] == status,
        orElse: () => columns.first,
      );
      (col['tasks'] as List).add(task);
    }
    nextBoard['latest_event_id'] = (nextBoard['latest_event_id'] as int) + 1;
    return nextBoard;
  }

  List<http.Request> writesTo(String suffix) => [
    for (final r in requests)
      if (r.method != 'GET' && r.url.path.endsWith(suffix)) r,
  ];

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
    if (path.endsWith('/board')) return reply(_boardJson());

    // Create task: POST /api/plugins/kanban/tasks
    if (request.method == 'POST' && path.endsWith('/tasks')) {
      final body = jsonDecode(request.body) as Map<String, dynamic>;
      final id = 't_created_${++_createdSeq}';
      _addCard(
        id: id,
        title: (body['title'] as String?) ?? '',
        body: (body['body'] as String?) ?? '',
        status: 'todo',
        assignee: body['assignee'] as String?,
      );
      return reply({'task': details[id]!['task']});
    }

    final match = RegExp(
      r'/tasks/([A-Za-z0-9_]+)(/comments|/reassign)?$',
    ).firstMatch(path);
    if (match != null) {
      final id = match.group(1)!;
      final verb = match.group(2);
      final detail = details[id];
      if (detail == null) return reply({}, 404);
      final task = detail['task'] as Map<String, dynamic>;
      if (request.method == 'GET' && verb == null) {
        return reply(detail);
      }
      if (request.method == 'DELETE' && verb == null) {
        details.remove(id);
        return reply({'ok': true});
      }
      if (request.method == 'POST' && verb == '/comments') {
        final hold = holdNextComment;
        if (hold != null) {
          holdNextComment = null;
          await hold.future;
        }
        final body = jsonDecode(request.body) as Map<String, dynamic>;
        (detail['comments'] as List).add({
          'id': (detail['comments'] as List).length + 1,
          'author': 'ares',
          'body': body['body'],
          'created_at': '2026-12-21T00:00:00Z',
        });
        return reply({'ok': true});
      }
      if (request.method == 'PATCH' && verb == null) {
        final body = jsonDecode(request.body) as Map<String, dynamic>;
        if (body['status'] != null) task['status'] = body['status'];
        return reply({'task': task});
      }
      if (request.method == 'POST' && verb == '/reassign') {
        final body = jsonDecode(request.body) as Map<String, dynamic>;
        task['assignee'] = body['profile'];
        return reply({'task': task});
      }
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

void main() {
  setUp(() => SharedPreferences.setMockInitialValues({}));

  group('Bug 1 (HIGH): shared sheetPane in BotRoomScreen._openRoomTasks', () {
    testWidgets(
      'actual popup -> reconnect -> open + Create dialog -> 15s poll while typing -> submit once with rebound target; Assign/Resolve/Delete remain usable post-reconnect',
      (tester) async {
        tester.view.physicalSize = const Size(1280, 900);
        tester.view.devicePixelRatio = 1.0;
        addTearDown(tester.view.reset);

        final fixture = RoomContractFixture();
        final gateway = _RoomTasksGateway(fixture, ['t_blocked_1', 't_open_2']);
        final httpApi = _MutableRoomKanbanHttp(fixture);
        final rig = _OwnerRig(gateway: gateway, httpClient: httpApi.client);
        addTearDown(rig.close);

        await tester.pumpWidget(_roomApp(rig.owner, gateway));
        await botsShown(tester, find.byKey(const Key('room-tasks-open')));
        await botsStep(tester, 8);

        // Open the room tasks popup on Socket 1.
        await tester.tap(find.byKey(const Key('room-tasks-open')));
        await botsShown(
          tester,
          find.byKey(const ValueKey('room-task-card-default/t_blocked_1')),
        );

        // Drop Socket 1 and reconnect to Socket 2; popup rebinds.
        rig.dropSocket(stayOffline: true);
        await botsStep(tester, 4);
        rig.reconnect(fireEvent: true);
        await botsStep(tester, 10);
        expect(find.byKey(const Key('room-tasks-stale-warning')), findsNothing);

        // Open '+' (GroupTaskActions) -> Create task dialog post-reconnect.
        await tester.tap(find.byKey(const Key('group-task-actions')));
        await botsStep(tester, 4);
        await tester.tap(find.text('Create task'));
        await botsShown(tester, find.byKey(const Key('group-task-dialog')));
        await botsShown(tester, find.byKey(const Key('group-task-title')));

        // Type title and pick assignee.
        await tester.enterText(
          find.byKey(const Key('group-task-title')),
          'Post-reconnect created task',
        );
        await tester.pump();
        await tester.tap(find.byKey(const Key('group-task-assignee')));
        await botsStep(tester, 4);
        await tester.tap(find.text('reviewer').last);
        await botsStep(tester, 4);

        // Advance past popup's 15s poll while Create dialog is still open!
        await tester.pump(const Duration(seconds: 16));
        await botsStep(tester, 6);

        // Submit must STILL be enabled (dialog target was not killed by poll)
        // and must create exactly once.
        final submitBtn = tester.widget<FilledButton>(
          find.byKey(const Key('group-task-submit')),
        );
        expect(
          submitBtn.onPressed,
          isNotNull,
          reason:
              '15s popup poll must not kill the open Create dialog target pane',
        );
        await tester.tap(find.byKey(const Key('group-task-submit')));
        await botsStep(tester, 10);

        expect(
          httpApi.writesTo('/tasks'),
          hasLength(1),
          reason: 'Create task must submit exactly once on the rebound target',
        );
        expect(find.textContaining('default / t_created_1'), findsOneWidget);

        // Close Create dialog back to RoomTasksPanel.
        await tester.tap(
          find.descendant(
            of: find.byKey(const Key('group-task-dialog')),
            matching: find.text('Close'),
          ),
        );
        await botsStep(tester, 6);

        // Resolve blocked task post-reconnect.
        await tester.enterText(
          find.byKey(const ValueKey('room-task-note-default/t_blocked_1')),
          'Resolved after reconnect',
        );
        await tester.pump();
        await tester.tap(
          find.byKey(const ValueKey('room-task-resolve-default/t_blocked_1')),
        );
        await botsStep(tester, 10);
        expect(httpApi.writesTo('/tasks/t_blocked_1/comments'), hasLength(1));
        expect(httpApi.writesTo('/tasks/t_blocked_1'), hasLength(1));

        // Assign open task post-reconnect.
        await tester.tap(
          find.byKey(const ValueKey('room-task-menu-default/t_open_2')),
        );
        await botsStep(tester, 4);
        await tester.tap(
          find.byKey(
            const ValueKey('room-task-assign-default/t_open_2-reviewer'),
          ),
        );
        await botsStep(tester, 10);
        expect(httpApi.writesTo('/tasks/t_open_2/reassign'), hasLength(1));

        // Delete open task post-reconnect.
        await tester.tap(
          find.byKey(const ValueKey('room-task-menu-default/t_open_2')),
        );
        await botsStep(tester, 4);
        await tester.tap(
          find.byKey(const ValueKey('room-task-delete-default/t_open_2')),
        );
        await botsShown(
          tester,
          find.byKey(const Key('room-task-delete-confirm-go')),
        );
        await tester.tap(find.byKey(const Key('room-task-delete-confirm-go')));
        await botsStep(tester, 10);
        expect(
          httpApi.requests.where(
            (r) => r.method == 'DELETE' && r.url.path.endsWith('/t_open_2'),
          ),
          hasLength(1),
        );
      },
    );
  });

  group('Bug 2 (HIGH): missed archive/delete events in ChatKanbanDockController', () {
    List<int> watchedSince(FakeKanbanSource source, String board) => [
      for (final r in source.requests)
        if (r.startsWith('watch:$board@'))
          int.parse(r.substring('watch:$board@'.length)),
    ];

    testWidgets(
      'dropped stream + empty-concerned poll retains older cursor so redial replays archive/delete events',
      (tester) async {
        final source = FakeKanbanSource()..latestEventId = 100;
        source.put(_board, {
          'id': 't_a',
          'title': 'Card A',
          'status': 'running',
          'session_id': 's1',
        });
        source.put(_board, {
          'id': 't_b',
          'title': 'Card B',
          'status': 'running',
          'session_id': 's1',
        });
        source.put(_board, {
          'id': 't_c',
          'title': 'Card C',
          'status': 'running',
          'session_id': 's1',
        });

        final dock = ChatKanbanDockController(
          connectionId: 'conn-1',
          profile: 'work',
          openSource: () => source,
          pollInterval: const Duration(seconds: 5),
        );
        addTearDown(dock.dispose);
        dock.setChat(primaryId: 's1');
        dock.attach();
        await tester.pump();
        await tester.pump();

        expect(dock.cards.map((c) => c.id), containsAll(['t_a', 't_b', 't_c']));
        expect(watchedSince(source, _board), [100]);

        // Push backoff to 8s (> 5s pollInterval) so empty-concerned poll runs
        // before redial fires.
        for (var i = 0; i < 4; i++) {
          await source.drop(_board);
          await tester.pump();
          if (i < 3) {
            await tester.pump(Duration(seconds: 1 << i));
            await tester.pump();
          }
        }

        // Archive t_b at event 101 and delete t_c at event 102.
        source.put(_board, {
          'id': 't_b',
          'title': 'Card B',
          'status': 'archived',
          'archived': true,
          'session_id': 's1',
        });
        source.remove(_board, 't_c');
        source.latestEventId = 102;

        // 5s unfollowed poll runs with concerned: {} -> snapshot has latestEventId 102.
        await tester.pump(const Duration(seconds: 5));
        await tester.pump();

        // Wait remaining time for 8s redial.
        await tester.pump(const Duration(seconds: 4));
        await tester.pump();

        expect(
          watchedSince(source, _board).last,
          100,
          reason:
              'empty-concerned poll must not advance cursor to 102 without checking absent cards',
        );

        // Server replays events 101 and 102 since cursor 100.
        source.latestEventId = 100;
        source.emit(_board, const [
          {'id': 101, 'task_id': 't_b', 'kind': 'archived'},
          {'id': 102, 'task_id': 't_c', 'kind': 'deleted'},
        ]);
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 350));
        await tester.pump();

        final byId = {for (final c in dock.cards) c.id: c};
        expect(byId['t_b']?.archived, isTrue);
        expect(
          byId.containsKey('t_c'),
          isFalse,
          reason: 'replayed delete event must remove t_c',
        );
      },
    );

    testWidgets(
      'partial frame read and >8 absent full read do not advance cursor past unchecked absent cards',
      (tester) async {
        final source = FakeKanbanSource()..latestEventId = 200;
        for (var i = 1; i <= 10; i++) {
          source.put(_board, {
            'id': 't_$i',
            'title': 'Card $i',
            'status': 'running',
            'session_id': 's2',
          });
        }
        source.put(_board, {
          'id': 't_open',
          'title': 'Always open',
          'status': 'running',
          'session_id': 's2',
        });

        final dock = ChatKanbanDockController(
          connectionId: 'conn-2',
          profile: 'work',
          openSource: () => source,
          pollInterval: const Duration(seconds: 15),
        );
        addTearDown(dock.dispose);
        dock.setChat(primaryId: 's2');
        dock.attach();
        await tester.pump();
        await tester.pump();
        expect(watchedSince(source, _board), [200]);

        // Part A: partial frame read for t_open while t_10 was deleted at 202.
        source.remove(_board, 't_10');
        // Emit event 201 (cursor becomes 201), then bump server snapshot to
        // 202 before the debounced frame read fetches snapshot.
        source.emit(_board, const [
          {'id': 201, 'task_id': 't_open', 'kind': 'updated'},
        ]);
        source.latestEventId = 202;
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 350));
        await tester.pump();

        // Drop stream before event 202 arrives; redial after 1s must dial 201, NOT 202.
        await source.drop(_board);
        await tester.pump(const Duration(seconds: 2));
        await tester.pump();
        expect(
          watchedSince(source, _board).last,
          201,
          reason:
              'partial concerned read must not advance cursor past unchecked t_10',
        );

        // Part B: >8 absent cards on full refresh() while stream is dropped.
        await source.drop(_board);
        await tester.pump();
        // Delete t_1..t_9 as well (now 10 absent cards total > _maxCardReads=8).
        for (var i = 1; i <= 9; i++) {
          source.remove(_board, 't_$i');
        }
        source.latestEventId = 210;

        // Full refresh checks only 8 of the 10 absent cards.
        await dock.refresh();
        await tester.pump();

        // Wait for redial (2s backoff on 2nd drop).
        await tester.pump(const Duration(seconds: 3));
        await tester.pump();

        expect(
          watchedSince(source, _board).last,
          201,
          reason:
              'full read with >8 absent cards must retain older cursor 201 for replay',
        );

        // Server replays delete events for the remaining unchecked absent cards.
        source.latestEventId = 208;
        source.emit(_board, const [
          {'id': 209, 'task_id': 't_9', 'kind': 'deleted'},
          {'id': 210, 'task_id': 't_10', 'kind': 'deleted'},
        ]);
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 350));
        await tester.pump();

        expect(dock.cards.map((c) => c.id), [
          't_open',
        ], reason: 'all 10 deleted cards must be removed once replayed');
      },
    );

    testWidgets(
      'cursor advances monotonically and never regresses on older snapshot after onClosed race',
      (tester) async {
        final source = FakeKanbanSource()..latestEventId = 100;
        source.put(_board, {
          'id': 't_a',
          'title': 'Card A',
          'status': 'running',
          'session_id': 's3',
        });

        final dock = ChatKanbanDockController(
          connectionId: 'conn-3',
          profile: 'work',
          openSource: () => source,
          pollInterval: const Duration(seconds: 15),
        );
        addTearDown(dock.dispose);
        dock.setChat(primaryId: 's3');
        dock.attach();
        await tester.pump();
        await tester.pump();

        // Frame advances cursor to 150, then stream closes.
        source.latestEventId = 149;
        source.emit(_board, const [
          {'id': 150, 'task_id': 't_a', 'kind': 'updated'},
        ]);
        await tester.pump();
        await source.drop(_board);
        await tester.pump();

        // A lagged snapshot reports 140 during full refresh while unsubscribed.
        source.latestEventId = 140;
        await dock.refresh();
        await tester.pump();

        // Redial must keep monotonic max 150, never regress to 140.
        await tester.pump(const Duration(seconds: 2));
        await tester.pump();
        expect(
          watchedSince(source, _board).last,
          150,
          reason:
              'snapshot with older latestEventId must not regress cursor backwards',
        );
      },
    );
  });

  group(
    'Bug 3 (HIGH): synchronous setState / reentrant reload from observer/lifecycle',
    () {
      testWidgets(
        'KanbanBoardScreen Navigator pop during failed initial load does not throw FlutterError or stick _reloading',
        (tester) async {
          tester.view.physicalSize = const Size(1280, 900);
          tester.view.devicePixelRatio = 1.0;
          addTearDown(tester.view.reset);

          final api = KanbanReviewApi();
          var failBoard = true;
          final client = MockClient((request) async {
            if (request.url.path == '/api/auth/ws-ticket') {
              return http.Response('{}', 404);
            }
            if (failBoard &&
                request.url.path.endsWith('/plugins/kanban/board')) {
              return http.Response(jsonEncode({'detail': 'offline'}), 503);
            }
            final copy = http.Request(request.method, request.url)
              ..headers.addAll(request.headers)
              ..bodyBytes = request.bodyBytes;
            return http.Response.fromStream(await api.client.send(copy));
          });
          final rig = _OwnerRig(
            gateway: BotsReviewGateway(),
            httpClient: client,
            connectionId: kanbanReviewConnection.id,
            profile: 'work',
          );
          addTearDown(rig.close);

          final navKey = GlobalKey<NavigatorState>();
          await tester.pumpWidget(
            MaterialApp(
              navigatorKey: navKey,
              localizationsDelegates: AppLocalizations.localizationsDelegates,
              supportedLocales: AppLocalizations.supportedLocales,
              home: KanbanBoardScreen(
                owner: rig.owner,
                route: rig.owner.route(),
                connection: kanbanReviewConnection,
                enableLivePolling: true,
              ),
            ),
          );
          await kanbanStep(tester, 8);
          // Initial load failed, _snapshot is null.
          expect(find.byKey(const Key('kanban-card-t_ready_0')), findsNothing);

          // Push a covering route (route becomes hidden).
          navKey.currentState!.push(
            MaterialPageRoute<void>(
              builder: (_) => const Scaffold(body: Text('Cover')),
            ),
          );
          await kanbanStep(tester, 4);

          // Hold initial load on owner A, then switch to owner B while A is held
          // and pop back: didChangeDependencies + owner switch must not throw
          // FlutterError or leave _reloading stuck true.
          failBoard = false;
          navKey.currentState!.pop();
          await tester.pump();
          expect(
            tester.takeException(),
            isNull,
            reason:
                'didChangeDependencies -> _resumeVisibility must not throw during build',
          );

          await kanbanShown(
            tester,
            find.byKey(const Key('kanban-card-t_ready_0')),
          );

          // Now trigger synchronous invalidation while widget tree is building
          // AND snapshot is null (re-mounting with failing initial load): on
          // 80cbc5b6, _reload sets _reloading=true and calls setState before try,
          // throwing FlutterError during build and leaving _reloading stuck true!
          failBoard = true;
          final holdFirst = Completer<void>();
          var firstBindCalls = 0;
          final client2 = MockClient((request) async {
            if (request.url.path == '/api/auth/ws-ticket') {
              return http.Response('{}', 404);
            }
            if (request.url.path.endsWith('/plugins/kanban/board')) {
              firstBindCalls++;
              if (failBoard) {
                return http.Response(jsonEncode({'detail': 'offline'}), 503);
              }
            }
            final copy = http.Request(request.method, request.url)
              ..headers.addAll(request.headers)
              ..bodyBytes = request.bodyBytes;
            return http.Response.fromStream(await api.client.send(copy));
          });
          final rig2 = _OwnerRig(
            gateway: BotsReviewGateway(),
            httpClient: client2,
            connectionId: kanbanReviewConnection.id,
            profile: 'work',
          );
          addTearDown(rig2.close);

          VoidCallback? duringBuild;
          final tick = ValueNotifier<int>(0);
          addTearDown(tick.dispose);

          await tester.pumpWidget(
            MaterialApp(
              localizationsDelegates: AppLocalizations.localizationsDelegates,
              supportedLocales: AppLocalizations.supportedLocales,
              home: Column(
                children: [
                  ValueListenableBuilder<int>(
                    valueListenable: tick,
                    builder: (_, _, _) {
                      final fn = duringBuild;
                      duringBuild = null;
                      fn?.call();
                      return const SizedBox.shrink();
                    },
                  ),
                  Expanded(
                    child: KanbanBoardScreen(
                      owner: rig2.owner,
                      route: rig2.owner.route(),
                      connection: kanbanReviewConnection,
                      enableLivePolling: true,
                    ),
                  ),
                ],
              ),
            ),
          );
          await kanbanStep(tester, 8);
          expect(find.byKey(const Key('kanban-card-t_ready_0')), findsNothing);
          expect(firstBindCalls, greaterThanOrEqualTo(1));

          // Drop socket synchronously during sibling build while _snapshot == null
          // (so _reload runs with silent: false -> setState before try on 80cbc5b6!).
          failBoard = false;
          duringBuild = () {
            rig2.dropSocket(stayOffline: false, swallowObserverErrors: true);
            rig2.reconnect(fireEvent: false);
          };
          tick.value++;
          await tester.pump();
          expect(tester.takeException(), isNull);

          // Board MUST recover (not stuck with _reloading == true forever!).
          await kanbanShown(
            tester,
            find.byKey(const Key('kanban-card-t_ready_0')),
          );
          holdFirst.complete();
        },
      );

      testWidgets(
        'KanbanBoardScreen synchronous socket drop & account mutation during sibling build do not throw FlutterError and recover cleanly',
        (tester) async {
          tester.view.physicalSize = const Size(1280, 900);
          tester.view.devicePixelRatio = 1.0;
          addTearDown(tester.view.reset);

          final api = KanbanReviewApi();
          final client = MockClient((request) async {
            if (request.url.path == '/api/auth/ws-ticket') {
              return http.Response('{}', 404);
            }
            final copy = http.Request(request.method, request.url)
              ..headers.addAll(request.headers)
              ..bodyBytes = request.bodyBytes;
            return http.Response.fromStream(await api.client.send(copy));
          });
          final rig = _OwnerRig(
            gateway: BotsReviewGateway(),
            httpClient: client,
            connectionId: kanbanReviewConnection.id,
            profile: 'work',
          );
          addTearDown(rig.close);

          VoidCallback? runDuringSiblingBuild;
          final trigger = ValueNotifier<int>(0);
          addTearDown(trigger.dispose);

          await tester.pumpWidget(
            MaterialApp(
              localizationsDelegates: AppLocalizations.localizationsDelegates,
              supportedLocales: AppLocalizations.supportedLocales,
              home: Column(
                children: [
                  ValueListenableBuilder<int>(
                    valueListenable: trigger,
                    builder: (_, _, _) {
                      final action = runDuringSiblingBuild;
                      runDuringSiblingBuild = null;
                      action?.call();
                      return const SizedBox.shrink();
                    },
                  ),
                  Expanded(
                    child: KanbanBoardScreen(
                      owner: rig.owner,
                      route: rig.owner.route(),
                      connection: kanbanReviewConnection,
                      enableLivePolling: true,
                    ),
                  ),
                ],
              ),
            ),
          );
          await kanbanShown(
            tester,
            find.byKey(const Key('kanban-card-t_ready_0')),
          );

          // Trigger synchronous socket drop + reconnect INSIDE sibling build!
          final boardsBefore = api.count('GET', '/plugins/kanban/board');
          runDuringSiblingBuild = () {
            rig.dropSocket(stayOffline: false, swallowObserverErrors: false);
            rig.reconnect(fireEvent: false);
          };
          trigger.value++;
          await tester.pump();
          expect(
            tester.takeException(),
            isNull,
            reason:
                'synchronous socket invalidation during sibling build must not throw FlutterError',
          );
          await kanbanStep(tester, 8);
          expect(
            api.count('GET', '/plugins/kanban/board'),
            greaterThan(boardsBefore),
            reason:
                'deferred recovery must still reload board after socket drop',
          );

          // Trigger synchronous ConnectionMutationBarrier revocation INSIDE sibling build!
          runDuringSiblingBuild = () {
            final barrier = ConnectionMutationBarrier.begin([
              kanbanReviewConnection.id,
            ]);
            barrier.release();
          };
          trigger.value++;
          await tester.pump();
          expect(
            tester.takeException(),
            isNull,
            reason:
                'synchronous account revocation during sibling build must not throw FlutterError',
          );
          await kanbanStep(tester, 6);
          expect(find.byKey(const Key('kanban-card-t_ready_0')), findsNothing);
        },
      );

      testWidgets(
        'RoomTasksPanel synchronous socket invalidation and account revocation during sibling build never throw FlutterError, keep mutation fence immediate, and recover',
        (tester) async {
          final fixture = RoomContractFixture();
          final gateway = _RoomTasksGateway(fixture, ['t_blocked_1']);
          final httpApi = _MutableRoomKanbanHttp(fixture);
          final rig = _OwnerRig(gateway: gateway, httpClient: httpApi.client);
          addTearDown(rig.close);

          final initialPane = rig.owner.pane();
          addTearDown(initialPane.close);
          final initialTarget = await initialPane.bind(rig.owner.route());
          WorkspacePane? rebindPane;
          addTearDown(() => rebindPane?.close());
          var rebindCount = 0;

          VoidCallback? runDuringSiblingBuild;
          final trigger = ValueNotifier<int>(0);
          addTearDown(trigger.dispose);

          await tester.pumpWidget(
            MaterialApp(
              localizationsDelegates: AppLocalizations.localizationsDelegates,
              supportedLocales: AppLocalizations.supportedLocales,
              home: Scaffold(
                body: Column(
                  children: [
                    ValueListenableBuilder<int>(
                      valueListenable: trigger,
                      builder: (_, _, _) {
                        final action = runDuringSiblingBuild;
                        runDuringSiblingBuild = null;
                        action?.call();
                        return const SizedBox.shrink();
                      },
                    ),
                    Expanded(
                      child: RoomTasksPanel(
                        target: initialTarget,
                        current: () => initialTarget.isCurrent,
                        canRebind: () => rig.owner.isCurrent,
                        isTargetCurrent: (t) =>
                            rig.owner.isCurrent && t.isCurrent,
                        rebindTarget: () async {
                          rebindCount++;
                          rebindPane?.close();
                          final pane = rebindPane = rig.owner.pane();
                          return pane.bind(rig.owner.route());
                        },
                        room: RoomSummary.fromJson(
                          gateway.state['room'] as Map,
                        ),
                        face: (_, _, size) =>
                            SizedBox(width: size, height: size),
                      ),
                    ),
                  ],
                ),
              ),
            ),
          );
          await botsShown(
            tester,
            find.byKey(const ValueKey('room-task-note-default/t_blocked_1')),
          );

          // Start a write whose pre-write roomState check is held.
          final holdAdmit = Completer<void>();
          gateway.holdRoomState = holdAdmit;
          await tester.enterText(
            find.byKey(const ValueKey('room-task-note-default/t_blocked_1')),
            'Must not send across drop',
          );
          await tester.pump();
          await tester.tap(
            find.byKey(
              const ValueKey('room-task-send-only-default/t_blocked_1'),
            ),
          );
          await tester.pump();

          // Synchronously drop socket during sibling build (using WsClient-like
          // swallow so a FlutterError would silently abort recovery on 80cbc5b6!).
          runDuringSiblingBuild = () {
            rig.dropSocket(stayOffline: false, swallowObserverErrors: true);
            rig.reconnect(fireEvent: false);
          };
          trigger.value++;
          await tester.pump();
          expect(tester.takeException(), isNull);

          // Release held admit: immediate sync mutation fence must block write!
          holdAdmit.complete();
          await botsStep(tester, 10);

          expect(
            httpApi.writesTo('/tasks/t_blocked_1/comments'),
            isEmpty,
            reason:
                'sync epoch/revocation fence must block in-flight write despite deferred UI rebuild',
          );
          expect(
            rebindCount,
            greaterThanOrEqualTo(1),
            reason:
                'deferred recovery must not be aborted by a swallowed setState FlutterError',
          );

          // Now trigger synchronous ConnectionMutationBarrier revocation during sibling build!
          runDuringSiblingBuild = () {
            final barrier = ConnectionMutationBarrier.begin([
              botsReviewConnection.id,
            ]);
            barrier.release();
          };
          trigger.value++;
          await tester.pump();
          expect(
            tester.takeException(),
            isNull,
            reason:
                'RoomTasksPanel _onAccountChanged during sibling build must not throw FlutterError',
          );
          await botsStep(tester, 6);
          expect(find.byKey(const Key('room-tasks-stale')), findsOneWidget);
        },
      );
    },
  );

  group('Bug 4 (MEDIUM): mandatory observeWorkspaceBindings guard', () {
    test(
      'WorkspaceTarget.observeInvalidation throws UnimplementedError when WsClient double omits observeWorkspaceBindings',
      () async {
        final dashboard = DashboardClient(
          host: '127.0.0.1',
          port: 9,
          username: 'fixture',
          password: 'fixture-password',
          gatewayProfile: 'work',
          httpClient: MockClient((_) async => http.Response('{}', 200)),
        );
        final socket = _BareSocketNoBindingHook(dashboard.baseUrl);
        final owner = RemoteWorkspaceOwner(
          connectionId: 'c-guard',
          expectedBaseUrl: dashboard.baseUrl,
          profile: 'work',
          dashboard: dashboard,
          connect: () async => socket,
          ownsSocket: (ws) => identical(ws, socket),
        );
        addTearDown(owner.close);
        final pane = owner.pane();
        addTearDown(pane.close);
        final target = await pane.bind(owner.route());

        expect(
          () => target.observeInvalidation(() {}),
          throwsUnimplementedError,
          reason:
              'observeWorkspaceBindings is a mandatory revocation hook and must not be swallowed in production',
        );
      },
    );
  });

  group('Bug 5 (MEDIUM): KanbanBoardScreen singleflight + event 11 loss', () {
    testWidgets(
      'event 11 arriving while metadata future is held during rebind reload is not lost',
      (tester) async {
        tester.view.physicalSize = const Size(2800, 900);
        tester.view.devicePixelRatio = 1.0;
        addTearDown(tester.view.reset);

        final events = await KanbanEventsServer.start(tester);
        addTearDown(() => events.close(tester));

        var cardStatus = 'ready';
        var latestEventId = 10;
        Completer<void>? holdProfiles;
        Completer<void>? profilesReached;
        WebSocket? firstSocket;

        events.onSocket = (socket, uri, index) async {
          if (index == 0) {
            firstSocket = socket;
          } else {
            final since =
                int.tryParse(uri.queryParameters['since'] ?? '0') ?? 0;
            if (since < 11 && latestEventId >= 11) {
              socket.add(
                kanbanEventsFrame([
                  {'id': 11, 'task_id': 't_ready_0', 'kind': 'completed'},
                ], 11),
              );
            }
          }
        };

        final client = MockClient((request) async {
          final path = request.url.path;
          if (path == '/auth/password-login') {
            return http.Response(
              '{"ok":true}',
              200,
              headers: {'set-cookie': 'hermes_session_at=fixture-cookie'},
            );
          }
          if (path == '/api/auth/ws-ticket') {
            return http.Response(
              jsonEncode({'ticket': 't-ev11', 'ttl_seconds': 30}),
              200,
            );
          }
          if (path.endsWith('/plugins/kanban/boards')) {
            return http.Response(
              jsonEncode({
                'current': 'default',
                'boards': [
                  {'slug': 'default', 'name': 'Default', 'is_current': true},
                ],
              }),
              200,
            );
          }
          if (path.endsWith('/plugins/kanban/board')) {
            return http.Response(
              jsonEncode({
                'columns': [
                  for (final col in kanbanWorkflowColumns)
                    {
                      'name': col,
                      'tasks': col == cardStatus
                          ? [
                              {
                                'id': 't_ready_0',
                                'title': 'Tracked card',
                                'status': cardStatus,
                                'assignee': 'work',
                                'priority': 1,
                              },
                            ]
                          : const [],
                    },
                ],
                'tenants': const <String>[],
                'assignees': const ['work'],
                'latest_event_id': latestEventId,
                'now': 1700000000,
              }),
              200,
            );
          }
          if (path.endsWith('/plugins/kanban/profiles')) {
            final reached = profilesReached;
            if (reached != null && !reached.isCompleted) {
              reached.complete();
            }
            final hold = holdProfiles;
            if (hold != null) {
              holdProfiles = null;
              await hold.future;
            }
            return http.Response(
              jsonEncode({
                'profiles': [
                  {'name': 'work', 'is_default': true},
                ],
              }),
              200,
            );
          }
          if (path.endsWith('/plugins/kanban/projects')) {
            return http.Response(jsonEncode({'projects': const []}), 200);
          }
          if (path.endsWith('/plugins/kanban/orchestration')) {
            return http.Response(jsonEncode({'auto_decompose': false}), 200);
          }
          return http.Response('{}', 200);
        });

        final rig = _OwnerRig(
          gateway: BotsReviewGateway(),
          httpClient: client,
          connectionId: kanbanReviewConnection.id,
          profile: 'work',
          port: events.port,
        );
        addTearDown(rig.close);

        await tester.pumpWidget(kanbanReviewApp(rig.owner, live: true));
        await kanbanShown(
          tester,
          find.byKey(const Key('kanban-card-t_ready_0')),
        );
        await kanbanLive(tester, const Duration(milliseconds: 500));
        expect(firstSocket, isNotNull);

        // Start manual reload (rebindEvents: true) and hold profiles AFTER
        // snapshot 10 has definitely been read.
        final profilesGate = Completer<void>();
        final reachedProfiles = Completer<void>();
        holdProfiles = profilesGate;
        profilesReached = reachedProfiles;
        addTearDown(() {
          if (!profilesGate.isCompleted) profilesGate.complete();
        });
        await tester.tap(find.byKey(const Key('kanban-refresh-button')));
        for (var i = 0; i < 40 && !reachedProfiles.isCompleted; i++) {
          await tester.runAsync(
            () => Future<void>.delayed(const Duration(milliseconds: 10)),
          );
          await tester.pump(const Duration(milliseconds: 10));
        }
        expect(reachedProfiles.isCompleted, isTrue);

        // Snapshot 10 ('ready') is already in flight; now transition card to
        // 'done' at event 11 and push event 11 on the old socket while profiles
        // is still held (delivering within < 400ms debounce).
        cardStatus = 'done';
        latestEventId = 11;
        firstSocket!.add(
          kanbanEventsFrame([
            {'id': 11, 'task_id': 't_ready_0', 'kind': 'completed'},
          ], 11),
        );
        await kanbanLive(
          tester,
          const Duration(milliseconds: 100),
          step: const Duration(milliseconds: 50),
        );

        // Release profiles.
        profilesGate.complete();
        await kanbanLive(tester, const Duration(seconds: 2));

        // Card must now appear in the 'done' column, NOT stuck in 'ready'.
        try {
          expect(
            find.descendant(
              of: find.byKey(const Key('kanban-column-done')),
              matching: find.byKey(const Key('kanban-card-t_ready_0')),
            ),
            findsOneWidget,
            reason:
                'event 11 during held metadata future must not be lost on rebind',
          );
        } finally {
          await tester.pumpWidget(const SizedBox());
          await kanbanLive(tester, const Duration(seconds: 6));
        }
      },
    );

    testWidgets(
      'singleflight coalesces overlapping reconnect + poll + manual refresh without duplicate bursts and suppresses spurious initial-connect burst',
      (tester) async {
        tester.view.physicalSize = const Size(1280, 900);
        tester.view.devicePixelRatio = 1.0;
        addTearDown(tester.view.reset);

        var boardsCalls = 0;
        var showUpdatedCard = false;
        Completer<void>? holdBoards;
        final baseApi = KanbanReviewApi();

        final client = MockClient((request) async {
          if (request.url.path == '/api/auth/ws-ticket') {
            return http.Response('{}', 404);
          }
          if (request.url.path.endsWith('/plugins/kanban/boards')) {
            boardsCalls++;
            final hold = holdBoards;
            if (hold != null) {
              holdBoards = null;
              await hold.future;
            }
          }
          if (request.url.path.endsWith('/plugins/kanban/board') &&
              showUpdatedCard) {
            return http.Response(
              jsonEncode({
                'columns': [
                  for (final col in kanbanWorkflowColumns)
                    {
                      'name': col,
                      'tasks': col == 'ready'
                          ? [
                              {
                                'id': 't_after_coalesced',
                                'title': 'Coalesced fresh card',
                                'status': 'ready',
                                'assignee': 'work',
                              },
                            ]
                          : const [],
                    },
                ],
                'tenants': const <String>[],
                'assignees': const ['work'],
                'latest_event_id': 30,
                'now': 1700000000,
              }),
              200,
            );
          }
          final copy = http.Request(request.method, request.url)
            ..headers.addAll(request.headers)
            ..bodyBytes = request.bodyBytes;
          return http.Response.fromStream(await baseApi.client.send(copy));
        });

        final rig = _OwnerRig(
          gateway: BotsReviewGateway(),
          httpClient: client,
          connectionId: kanbanReviewConnection.id,
          profile: 'work',
          emitReconnectedOnInitialConnect: true,
        );
        addTearDown(rig.close);

        await tester.pumpWidget(kanbanReviewApp(rig.owner, live: true));
        await kanbanShown(
          tester,
          find.byKey(const Key('kanban-card-t_ready_0')),
        );
        await kanbanStep(tester, 4);

        // Initial connect emitting reconnected while initial bind was pending
        // must NOT cause a duplicate 5-request burst.
        expect(
          boardsCalls,
          1,
          reason:
              'initial connect emitting reconnected while initial bind is pending must not trigger a duplicate burst',
        );

        // Hold next reload and overlap reconnect + 15s poll + explicit manual refresh!
        final boardsGate = Completer<void>();
        holdBoards = boardsGate;
        addTearDown(() {
          if (!boardsGate.isCompleted) boardsGate.complete();
        });
        rig.reconnect(fireEvent: true);
        await tester.pump();
        await tester.pump(const Duration(seconds: 16));
        await tester.tap(find.byKey(const Key('kanban-refresh-button')));
        await tester.pump();

        // While the first reload is held, NO concurrent second GET /boards starts.
        expect(
          boardsCalls,
          2,
          reason:
              'singleflight must not start concurrent duplicate reload bursts while a reload is in flight',
        );

        // Update server before releasing; coalesced trailing refresh MUST run
        // so explicit manual refresh is never discarded.
        showUpdatedCard = true;
        boardsGate.complete();
        await kanbanShown(
          tester,
          find.byKey(const Key('kanban-card-t_after_coalesced')),
        );
        expect(
          boardsCalls,
          3,
          reason:
              'overlapping reconnect + poll + manual refresh must coalesce into exactly one trailing reload',
        );
      },
    );
  });

  group(
    'Carryover hardening: RoomTasksPanel held mutation + reconnect + new draft',
    () {
      testWidgets(
        'held comment write followed by reconnect and new draft sends once and old completion does not clear new draft',
        (tester) async {
          final fixture = RoomContractFixture();
          final gateway = _RoomTasksGateway(fixture, ['t_blocked_1']);
          final httpApi = _MutableRoomKanbanHttp(fixture);
          final rig = _OwnerRig(gateway: gateway, httpClient: httpApi.client);
          addTearDown(rig.close);

          await tester.pumpWidget(_roomApp(rig.owner, gateway));
          await botsShown(tester, find.byKey(const Key('room-tasks-open')));
          await botsStep(tester, 8);
          await tester.tap(find.byKey(const Key('room-tasks-open')));
          await botsShown(
            tester,
            find.byKey(const ValueKey('room-task-note-default/t_blocked_1')),
          );

          final noteFinder = find.byKey(
            const ValueKey('room-task-note-default/t_blocked_1'),
          );
          await tester.enterText(noteFinder, 'Old draft before reconnect');
          await tester.pump();

          // Hold POST /comments in flight.
          final holdComment = Completer<void>();
          httpApi.holdNextComment = holdComment;
          addTearDown(() {
            if (!holdComment.isCompleted) holdComment.complete();
          });
          await tester.tap(
            find.byKey(
              const ValueKey('room-task-send-only-default/t_blocked_1'),
            ),
          );
          await botsStep(tester, 4);
          expect(httpApi.writesTo('/tasks/t_blocked_1/comments'), hasLength(1));

          // Drop socket and reconnect while old comment request is still held.
          rig.dropSocket(stayOffline: true);
          await botsStep(tester, 4);
          rig.reconnect(fireEvent: true);
          await botsStep(tester, 10);

          // User edits the draft note after reconnect (field is usable again).
          await tester.enterText(noteFinder, 'New draft after reconnect');
          await tester.pump();
          expect(
            tester.widget<TextField>(noteFinder).controller!.text,
            'New draft after reconnect',
          );

          // Old held comment HTTP call finally completes with 200 OK!
          holdComment.complete();
          await botsStep(tester, 10);

          expect(
            httpApi.writesTo('/tasks/t_blocked_1/comments'),
            hasLength(1),
            reason: 'must never auto-retry remote unknown writes',
          );
          expect(
            tester.widget<TextField>(noteFinder).controller!.text,
            'New draft after reconnect',
            reason:
                'stale completion from old epoch/target must not clear the user new draft',
          );
          expect(
            find.byKey(const ValueKey('room-task-notice-default/t_blocked_1')),
            findsNothing,
            reason:
                'stale completion from old epoch/target must not paint an ok notice',
          );
        },
      );
    },
  );
}
