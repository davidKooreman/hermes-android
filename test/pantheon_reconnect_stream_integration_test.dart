// Candidate-specific integration tests verifying the real `reconnected:` stream
// on RemoteWorkspaceOwner: both explicit StreamController<void> delivery to all
// three consumers (BotRoomScreen, open RoomTasksPanel popup, KanbanBoardScreen)
// without 15s polling or app pause/resume, AND real loopback DesktopGatewayClient
// and NextGenGateway WebSocket reconnects publishing a fresh socket before
// firing `owner.reconnected`.
import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:hermes_android/core/screens/bots_screen.dart';
import 'package:hermes_android/core/screens/kanban_board_screen.dart';
import 'package:hermes_android/core/services/connection_manager.dart';
import 'package:hermes_android/core/services/desktop_gateway_client.dart';
import 'package:hermes_android/core/services/remote_workspace.dart';
import 'package:hermes_android/l10n/app_localizations.dart';
import 'package:hermes_android/nextgen/data/nextgen_gateway.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'support/bots_review_fixture.dart';
import 'support/kanban_review_fixture.dart';
import 'support/room_contract_fixture.dart';

const _board = 'default';

List<String> _thirteenIds() => [for (var i = 1; i <= 13; i++) 't_stream_$i'];

class _StreamSocket extends BotsReviewSocket {
  _StreamSocket(super.baseUrl, super.gateway);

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

class _StreamOwnerHarness {
  _StreamOwnerHarness({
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
    activeSocket = _StreamSocket(dashboard.baseUrl, gateway);
    owner = RemoteWorkspaceOwner(
      connectionId: connectionId,
      expectedBaseUrl: dashboard.baseUrl,
      profile: profile,
      dashboard: dashboard,
      reconnected: reconnectedController.stream,
      connect: () async {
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
  final reconnectedController = StreamController<void>.broadcast();
  late final DashboardClient dashboard;
  late final RemoteWorkspaceOwner owner;
  late _StreamSocket activeSocket;
  bool offline = false;

  void dropSocket({bool stayOffline = true}) {
    offline = stayOffline;
    activeSocket.disconnect();
  }

  void reconnectAndEmit() {
    offline = false;
    activeSocket = _StreamSocket(dashboard.baseUrl, gateway);
    reconnectedController.add(null);
  }

  Future<void> close() async {
    await owner.close();
    await reconnectedController.close();
  }
}

class _StreamRoomGateway extends RoomContractGateway {
  _StreamRoomGateway(super.fixture, List<String> ids) {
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

class _StreamRoomHttp {
  _StreamRoomHttp(this.fixture, this.ids, {int initialBlocked = 1}) {
    setBlockedCount(initialBlocked);
  }

  final RoomContractFixture fixture;
  final List<String> ids;
  final Map<String, Map<String, dynamic>> details = {};
  bool failAllReads = false;
  late Map<String, dynamic> board;

  void setBlockedCount(int count) {
    final nextBoard = fixture.board;
    final columns = nextBoard['columns'] as List;
    for (final col in columns) {
      (col['tasks'] as List).clear();
    }
    final template = fixture.cards.first;
    for (var i = 0; i < ids.length; i++) {
      final id = ids[i];
      final blocked = i < count;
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
    nextBoard['latest_event_id'] = (nextBoard['latest_event_id'] as int) + 1;
    board = nextBoard;
  }

  late final http.Client client = MockClient((request) async {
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
      if (failAllReads) return reply({'detail': 'offline'}, 503);
      return reply(board);
    }
    final match = RegExp(r'/tasks/([A-Za-z0-9_]+)$').firstMatch(path);
    if (match != null && request.method == 'GET') {
      if (failAllReads) return reply({'detail': 'offline'}, 503);
      final detail = details[match.group(1)!];
      if (detail == null) return reply({}, 404);
      return reply(detail);
    }
    return reply({}, 404);
  });
}

/// Real loopback HTTP + WebSocket gateway server supporting DesktopGatewayClient
/// and NextGenGateway reconnection with `gateway.ready` greeting and Kanban REST.
class _LoopbackGatewayServer {
  _LoopbackGatewayServer._(this.server);

  final HttpServer server;
  final List<WebSocket> sockets = [];
  String cardId = 't_before_drop';
  String cardTitle = 'Before drop';
  int latestEventId = 5;

  int get port => server.port;

  static Future<_LoopbackGatewayServer> start() async {
    final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
    final host = _LoopbackGatewayServer._(server);
    server.listen(host._handle);
    return host;
  }

  Future<void> _handle(HttpRequest req) async {
    final path = req.uri.path;
    if (path == '/auth/password-login') {
      req.response.headers.set('set-cookie', 'hermes_session_at=loopback-ck');
      req.response.headers.contentType = ContentType.json;
      req.response.write(jsonEncode({'ok': true}));
      await req.response.close();
      return;
    }
    if (path == '/api/auth/ws-ticket') {
      req.response.headers.contentType = ContentType.json;
      req.response.write(
        jsonEncode({'ticket': 'tk-${sockets.length + 1}', 'ttl_seconds': 30}),
      );
      await req.response.close();
      return;
    }
    if (path == '/api/ws') {
      final ws = await WebSocketTransformer.upgrade(
        req,
        protocolSelector: (protocols) =>
            protocols.isNotEmpty ? protocols.first : null,
      );
      sockets.add(ws);
      ws.add(
        jsonEncode({
          'jsonrpc': '2.0',
          'method': 'event',
          'params': {
            'type': 'gateway.ready',
            'payload': {'protocol_version': 1, 'session_authority': true},
          },
        }),
      );
      ws.listen((raw) {
        try {
          final decoded = jsonDecode(raw as String);
          if (decoded is! Map) return;
          final id = decoded['id'];
          final method = decoded['method'];
          if (id == null) return;
          if (method == 'client.hello') {
            ws.add(
              jsonEncode({
                'id': id,
                'result': {
                  'protocol_version': 1,
                  'capabilities': const <String>[],
                },
              }),
            );
            return;
          }
          if (method == 'gateway.capabilities' ||
              method == 'client.capabilities') {
            ws.add(
              jsonEncode({
                'id': id,
                'result': {'capabilities': const <String>[]},
              }),
            );
            return;
          }
          if (method == 'runtime.describe') {
            ws.add(
              jsonEncode({
                'id': id,
                'result': {'runtime': 'loopback'},
              }),
            );
            return;
          }
          ws.add(jsonEncode({'id': id, 'result': const <String, dynamic>{}}));
        } catch (_) {}
      }, onError: (_) {});
      return;
    }
    if (path.endsWith('/plugins/kanban/boards')) {
      req.response.headers.contentType = ContentType.json;
      req.response.write(
        jsonEncode({
          'current': 'default',
          'boards': [
            {'slug': 'default', 'name': 'Default', 'is_current': true},
          ],
        }),
      );
      await req.response.close();
      return;
    }
    if (path.endsWith('/plugins/kanban/board')) {
      req.response.headers.contentType = ContentType.json;
      req.response.write(
        jsonEncode({
          'columns': [
            for (final col in kanbanWorkflowColumns)
              {
                'name': col,
                'tasks': col == 'ready'
                    ? [
                        {
                          'id': cardId,
                          'title': cardTitle,
                          'status': 'ready',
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
      );
      await req.response.close();
      return;
    }
    if (path.endsWith('/plugins/kanban/profiles')) {
      req.response.headers.contentType = ContentType.json;
      req.response.write(
        jsonEncode({
          'profiles': [
            {'name': 'work', 'is_default': true},
          ],
        }),
      );
      await req.response.close();
      return;
    }
    if (path.endsWith('/plugins/kanban/projects')) {
      req.response.headers.contentType = ContentType.json;
      req.response.write(jsonEncode({'projects': const []}));
      await req.response.close();
      return;
    }
    if (path.endsWith('/plugins/kanban/orchestration')) {
      req.response.headers.contentType = ContentType.json;
      req.response.write(jsonEncode({'auto_decompose': false}));
      await req.response.close();
      return;
    }
    req.response.statusCode = 404;
    await req.response.close();
  }

  Future<void> close() async {
    for (final ws in List.of(sockets)) {
      try {
        await ws.close();
      } catch (_) {}
    }
    await server.close(force: true);
  }
}

void main() {
  setUp(() => SharedPreferences.setMockInitialValues({}));

  group('Real reconnected: StreamController feeding consumers immediately', () {
    testWidgets(
      'BotRoomScreen badge and open RoomTasksPanel popup both recover directly from owner.reconnected without 15s poll or lifecycle resume',
      (tester) async {
        final fixture = RoomContractFixture();
        final ids = _thirteenIds();
        final gateway = _StreamRoomGateway(fixture, ids);
        final httpFixture = _StreamRoomHttp(fixture, ids, initialBlocked: 1);
        final harness = _StreamOwnerHarness(
          gateway: gateway,
          httpClient: httpFixture.client,
        );
        addTearDown(harness.close);

        await tester.pumpWidget(
          MaterialApp(
            localizationsDelegates: AppLocalizations.localizationsDelegates,
            supportedLocales: AppLocalizations.supportedLocales,
            home: BotRoomScreen(
              owner: harness.owner,
              route: harness.owner.route(),
              connection: botsReviewConnection,
              room: RoomSummary.fromJson(gateway.state['room'] as Map),
            ),
          ),
        );
        await botsShown(tester, find.byKey(const Key('room-tasks-open')));
        await botsStep(tester, 8);

        // Open the tasks popup while 1 card is blocked.
        await tester.tap(find.byKey(const Key('room-tasks-open')));
        await botsShown(
          tester,
          find.descendant(
            of: find.byKey(const Key('room-tasks-summary')),
            matching: find.text('1 blocked · 12 active'),
            matchRoot: true,
          ),
        );

        // Drop socket and stay offline so popup's initial target invalidates
        // and its immediate rebind attempt fails (stays stale/unreachable).
        httpFixture.failAllReads = true;
        harness.dropSocket(stayOffline: true);
        await botsStep(tester, 6);
        expect(
          find.byKey(const Key('room-tasks-stale-warning')),
          findsOneWidget,
        );

        // Update board to 13 blocked and emit owner.reconnected directly:
        // NO 15s poll timer advance and NO app pause/resume!
        httpFixture
          ..failAllReads = false
          ..setBlockedCount(13);
        harness.reconnectAndEmit();
        await botsShown(
          tester,
          find.descendant(
            of: find.byKey(const Key('room-tasks-summary')),
            matching: find.text('13 blocked'),
            matchRoot: true,
          ),
        );
        expect(find.byKey(const Key('room-tasks-stale-warning')), findsNothing);

        // Close popup and verify BotRoomScreen's header badge also recovered to 13!
        await tester.tap(find.byKey(const Key('room-tasks-close')));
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
      },
    );

    testWidgets(
      'KanbanBoardScreen recovers directly from owner.reconnected without 15s poll or lifecycle resume',
      (tester) async {
        tester.view.physicalSize = const Size(1280, 900);
        tester.view.devicePixelRatio = 1.0;
        addTearDown(tester.view.reset);

        var showReconnectedCard = false;
        var failBoard = false;
        final baseApi = KanbanReviewApi();
        final client = MockClient((request) async {
          if (request.url.path == '/api/auth/ws-ticket') {
            return http.Response('{}', 404);
          }
          if (request.url.path.endsWith('/plugins/kanban/board')) {
            if (failBoard) {
              return http.Response(jsonEncode({'detail': 'offline'}), 503);
            }
            if (showReconnectedCard) {
              return http.Response(
                jsonEncode({
                  'columns': [
                    for (final col in kanbanWorkflowColumns)
                      {
                        'name': col,
                        'tasks': col == 'ready'
                            ? [
                                {
                                  'id': 't_from_reconnected_stream',
                                  'title': 'Recovered via reconnected stream',
                                  'status': 'ready',
                                  'assignee': 'work',
                                },
                              ]
                            : const [],
                      },
                  ],
                  'tenants': const <String>[],
                  'assignees': const ['work'],
                  'latest_event_id': 40,
                  'now': 1700000000,
                }),
                200,
              );
            }
          }
          final copy = http.Request(request.method, request.url)
            ..headers.addAll(request.headers)
            ..bodyBytes = request.bodyBytes;
          return http.Response.fromStream(await baseApi.client.send(copy));
        });

        final harness = _StreamOwnerHarness(
          gateway: BotsReviewGateway(),
          httpClient: client,
          connectionId: kanbanReviewConnection.id,
          profile: 'work',
        );
        addTearDown(harness.close);

        await tester.pumpWidget(kanbanReviewApp(harness.owner, live: false));
        await kanbanShown(
          tester,
          find.byKey(const Key('kanban-card-t_ready_0')),
        );

        // Drop socket while offline -> recovery fails and shows error banner.
        failBoard = true;
        harness.dropSocket(stayOffline: true);
        await kanbanStep(tester, 6);
        expect(
          find.byKey(const Key('kanban-refresh-error-banner')),
          findsOneWidget,
        );

        // Reconnect and fire owner.reconnected (note enableLivePolling is FALSE
        // so there is NO 15s poll timer at all — ONLY owner.reconnected!).
        failBoard = false;
        showReconnectedCard = true;
        harness.reconnectAndEmit();
        await kanbanShown(
          tester,
          find.byKey(const Key('kanban-card-t_from_reconnected_stream')),
        );
        expect(
          find.byKey(const Key('kanban-refresh-error-banner')),
          findsNothing,
        );
      },
    );
  });

  group(
    'Real loopback DesktopGatewayClient and NextGenGateway reconnect streams',
    () {
      testWidgets(
        'DesktopGatewayClient loopback reconnect publishes fresh socket and drives KanbanBoardScreen via owner.reconnected',
        (tester) async {
          tester.view.physicalSize = const Size(1280, 900);
          tester.view.devicePixelRatio = 1.0;
          addTearDown(tester.view.reset);

          final savedOverrides = HttpOverrides.current;
          HttpOverrides.global = null;
          addTearDown(() => HttpOverrides.global = savedOverrides);

          final server = await tester.runAsync(_LoopbackGatewayServer.start);
          addTearDown(() => tester.runAsync(server!.close));

          final connection = SavedConnection(
            id: 'c-loopback-desktop',
            label: 'Loopback Desktop',
            host: '127.0.0.1',
            port: server!.port,
            apiKey: 'fixture-key',
            dashboardPortOverride: server.port,
            dashboardProxied: true,
            dashboardUsername: 'fixture',
            dashboardPassword: 'fixture-password',
            desktopGatewayUrl: 'http://127.0.0.1:${server.port}',
            gatewayProfile: 'work',
          );
          final client = DesktopGatewayClient.fromConnection(connection);
          addTearDown(() async {
            await tester.runAsync(() async {
              client.close();
            });
          });

          var reconnectEvents = 0;
          final sub = client.workspace.reconnected.listen((_) {
            reconnectEvents++;
          });
          addTearDown(sub.cancel);

          await tester.pumpWidget(
            MaterialApp(
              localizationsDelegates: AppLocalizations.localizationsDelegates,
              supportedLocales: AppLocalizations.supportedLocales,
              home: KanbanBoardScreen(
                owner: client.workspace,
                route: client.workspace.route(),
                connection: connection,
                enableLivePolling: false,
              ),
            ),
          );

          await kanbanShown(
            tester,
            find.byKey(const Key('kanban-card-t_before_drop')),
          );
          expect(server.sockets, hasLength(1));
          expect(reconnectEvents, greaterThanOrEqualTo(1));

          // Server updates card and drops WebSocket #1. DesktopGatewayClient
          // reconnects WebSocket #2 automatically and emits owner.reconnected!
          final eventsBeforeDrop = reconnectEvents;
          server
            ..cardId = 't_after_real_reconnect'
            ..cardTitle = 'After real DesktopGatewayClient reconnect'
            ..latestEventId = 9;
          await tester.runAsync(() => server.sockets.first.close());

          // Wait (real time) for automatic reconnect + board recovery without
          // polling (enableLivePolling is false!).
          for (
            var i = 0;
            i < 60 &&
                find
                    .byKey(const Key('kanban-card-t_after_real_reconnect'))
                    .evaluate()
                    .isEmpty;
            i++
          ) {
            await tester.runAsync(
              () => Future<void>.delayed(const Duration(milliseconds: 100)),
            );
            await tester.pump(const Duration(milliseconds: 50));
          }

          expect(server.sockets.length, greaterThanOrEqualTo(2));
          expect(reconnectEvents, greaterThan(eventsBeforeDrop));
          expect(
            find.byKey(const Key('kanban-card-t_after_real_reconnect')),
            findsOneWidget,
          );

          await tester.pumpWidget(const SizedBox.shrink());
          await tester.pump();
        },
      );

      test(
        'NextGenGateway loopback reconnect fires workspaceOwner.reconnected after publishing fresh socket',
        () async {
          final savedOverrides = HttpOverrides.current;
          HttpOverrides.global = null;
          addTearDown(() => HttpOverrides.global = savedOverrides);

          final server = await _LoopbackGatewayServer.start();
          addTearDown(server.close);

          final connection = SavedConnection(
            id: 'c-loopback-ng',
            label: 'Loopback NextGen',
            host: '127.0.0.1',
            port: server.port,
            apiKey: 'fixture-key',
            dashboardPortOverride: server.port,
            dashboardProxied: true,
            dashboardUsername: 'fixture',
            dashboardPassword: 'fixture-password',
            desktopGatewayUrl: 'http://127.0.0.1:${server.port}',
            gatewayProfile: 'work',
          );
          final gw = NextGenGateway(connection, desktopLocalTokenWs: false);
          addTearDown(gw.dispose);

          final firstReconnected = Completer<void>();
          final secondReconnected = Completer<void>();
          var count = 0;
          final sub = gw.workspace.reconnected.listen((_) {
            count++;
            if (count == 1 && !firstReconnected.isCompleted) {
              firstReconnected.complete();
            } else if (count >= 2 && !secondReconnected.isCompleted) {
              secondReconnected.complete();
            }
          });
          addTearDown(sub.cancel);

          gw.start();
          await firstReconnected.future.timeout(const Duration(seconds: 10));
          expect(server.sockets, hasLength(1));

          final pane1 = gw.workspace.pane();
          addTearDown(pane1.close);
          final target1 = await pane1.bind(gw.workspace.route());
          expect(target1.isCurrent, isTrue);

          // Drop WebSocket #1: NextGenGateway reconnects WebSocket #2 and emits
          // workspace.reconnected AFTER publishing the fresh _ws.
          await server.sockets.first.close();
          await secondReconnected.future.timeout(const Duration(seconds: 10));

          expect(server.sockets.length, greaterThanOrEqualTo(2));
          expect(target1.isCurrent, isFalse);

          final pane2 = gw.workspace.pane();
          addTearDown(pane2.close);
          final target2 = await pane2.bind(gw.workspace.route());
          expect(target2.isCurrent, isTrue);
        },
      );
    },
  );
}
