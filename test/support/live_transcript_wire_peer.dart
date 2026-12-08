// Owned transcript parity peer. No gateway overrides or synthetic onSent.
import 'dart:convert';
import 'dart:io';

import 'package:hermes_android/core/services/connection_manager.dart';
import 'strict_authority_gateway.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:hermes_android/l10n/app_localizations.dart';
import 'package:hermes_android/nextgen/data/chat_controller.dart';
import 'package:hermes_android/nextgen/data/nextgen_gateway.dart';
import 'package:hermes_android/nextgen/nextgen_preferences.dart';
import 'package:hermes_android/nextgen/theme/nextgen_theme.dart';
import 'package:hermes_android/nextgen/ui/chat_view.dart';
import 'package:hermes_android/nextgen/ui/nextgen_scope.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'fake_voice_composer_adapter.dart';

Future<Widget> ngMigrationD2App(NextGenGateway gateway, Widget child) async {
  final prefs = await SharedPreferences.getInstance();
  return MaterialApp(
    localizationsDelegates: AppLocalizations.localizationsDelegates,
    supportedLocales: AppLocalizations.supportedLocales,
    theme: nextGenTheme(Brightness.light, NextGenLook.instance),
    home: NgScope(
      connManager: ConnectionManager(prefs),
      gateway: gateway,
      connections: [gateway.connection],
      switchTo: (_) async {},
      addGateway: () async {},
      signOut: (_) async {},
      reload: () async {},
      signInAgain: () async {},
      child: Scaffold(body: child),
    ),
  );
}

Future<void> wirePump(WidgetTester tester) async {
  await tester.runAsync(
    () => Future<void>.delayed(const Duration(milliseconds: 20)),
  );
  await tester.pump(const Duration(milliseconds: 50));
}

Finder wireComposer() => find.byKey(const ValueKey('ng-composer-field'));

Future<void> widgetUntil(
  WidgetTester tester,
  bool Function() predicate, {
  Duration timeout = const Duration(seconds: 5),
}) async {
  final deadline = DateTime.now().add(timeout);
  while (DateTime.now().isBefore(deadline)) {
    await tester.pump(const Duration(milliseconds: 20));
    if (predicate()) return;
    await tester.runAsync(
      () => Future<void>.delayed(const Duration(milliseconds: 10)),
    );
  }
  await tester.pump();
  if (!predicate()) {
    fail('Timed out waiting for widget condition');
  }
}

final liveTranscriptFinalizers = <Future<void> Function()>[];

void liveTranscriptTestWidgets(
  String description,
  WidgetTesterCallback body, {
  Timeout? timeout,
  Object? skip,
}) {
  testWidgets(
    description,
    (tester) async {
      try {
        await body(tester);
      } finally {
        for (final close in liveTranscriptFinalizers.reversed.toList()) {
          await close();
        }
        liveTranscriptFinalizers.clear();
      }
    },
    timeout: timeout,
    skip: skip is bool ? skip : skip != null,
  );
}

class LiveTranscriptChat {
  LiveTranscriptChat(this.tester, this.server, {String? sessionId = 'stored'}) {
    gateway = NextGenGateway(server.connection);
    liveTranscriptFinalizers.add(close);
    chat = NgChatController(
      gateway,
      sessionId: sessionId,
      title: 'Wire review',
    );
  }
  final WidgetTester tester;
  final LiveTranscriptPeer server;
  late final NextGenGateway gateway;
  late final NgChatController chat;
  bool _closed = false;

  Future<void> mount() async {
    await tester.runAsync(chat.open);
    await tester.pumpWidget(
      await ngMigrationD2App(
        gateway,
        NgChatView(
          chat: chat,
          voiceComposerAdapter: FakeVoiceComposerAdapter(),
        ),
      ),
    );
    await wirePump(tester);
    if (chat.storedId != null) {
      expect(
        chat.runtimeId,
        'runtime',
        reason: 'open error=${chat.error} history=${chat.historyError}',
      );
    }
  }

  Future<void> send(String prompt, int count) async {
    await tester.enterText(wireComposer(), prompt);
    await tester.pump();
    await tester.tap(find.byTooltip('Send').hitTestable());
    await widgetUntil(tester, () => server.prompts.length == count);
    expect(server.prompts.last['text'], prompt);
    expect(server.prompts.last['session_id'], 'runtime');
  }

  Future<void> close() async {
    if (_closed) return;
    _closed = true;
    await tester.pumpWidget(const SizedBox.shrink());
    chat.dispose();
    gateway.dispose();
    await wirePump(tester);
  }
}

class LiveTranscriptPeer {
  LiveTranscriptPeer._(this.server);
  final HttpServer server;
  final sockets = <WebSocket>[];
  final frames = <Map<String, dynamic>>[];
  final refusals = <Map<String, dynamic>>[];
  final tickets = <String>{};
  final prompts = <Map<String, dynamic>>[];
  final rows = <Map<String, dynamic>>[];
  Future<Map<String, dynamic>> Function(String, Map<String, dynamic>)? rpc;
  List<Map<String, dynamic>> Function()? readRows;
  bool Function()? failHistory;
  bool running = false;
  bool autoStart = true;
  bool legacyPayloadTurnIdentity = false;
  bool _closed = false;
  int historyReads = 0;
  int creates = 1;
  int modelSwitches = 0;
  String model = 'qwen3-0.6b-q8_0';
  String provider = 'ares-local';
  String runtime = 'runtime';
  String stored = 'stored';
  String get turn => 'wire-turn-${prompts.length}';

  SavedConnection get connection => SavedConnection(
    id: 'live-transcript-wire',
    label: 'Transcript peer',
    host: '127.0.0.1',
    port: server.port,
    apiKey: 'fixture',
    dashboardPortOverride: server.port,
    desktopGatewayUrl: 'http://127.0.0.1:${server.port}',
    singleLogin: true,
    signInMethod: 'none',
    dashboardProxied: true,
  );

  static Future<LiveTranscriptPeer> start() async {
    final peer = LiveTranscriptPeer._(
      await HttpServer.bind(InternetAddress.loopbackIPv4, 0),
    );
    peer.server.listen(peer._http);
    return peer;
  }

  Future<void> _http(HttpRequest request) async {
    final response = request.response;
    response.headers.contentType = ContentType.json;
    if (request.uri.path == '/api/auth/ws-ticket') {
      final ticket = 'transcript-${tickets.length}-${sockets.length}';
      tickets.add('hermes-gateway-ticket.$ticket');
      response.write(jsonEncode({'ticket': ticket}));
    } else if (request.uri.path == '/api/ws' &&
        !request.uri.hasQuery &&
        (request.headers.value('sec-websocket-protocol') ?? '')
            .split(',')
            .any((p) => tickets.remove(p.trim()))) {
      final socket = await WebSocketTransformer.upgrade(
        request,
        protocolSelector: (_) => 'hermes-gateway-v1',
      );
      sockets.add(socket);
      socket.add(
        jsonEncode({
          'jsonrpc': '2.0',
          'method': 'event',
          'params': {
            'type': 'gateway.ready',
            'payload': {
              if (!legacyPayloadTurnIdentity) 'session_authority': true,
              'replay_epoch': 'transcript',
            },
          },
        }),
      );
      socket.listen(
        (raw) =>
            _rpc(socket, jsonDecode(raw as String) as Map<String, dynamic>),
      );
      return;
    } else if (request.uri.path.endsWith('/messages')) {
      historyReads++;
      response.statusCode = failHistory?.call() == true ? 500 : 200;
      final data = readRows?.call() ?? rows;
      response.write(jsonEncode({'messages': data, 'data': data}));
    } else {
      response.statusCode = 404;
      response.write('{}');
    }
    await response.close();
  }

  Future<void> _rpc(WebSocket socket, Map<String, dynamic> frame) async {
    if (_closed) return;
    frames.add(frame);
    final refusal = legacyPayloadTurnIdentity
        ? null
        : strictAuthorityFrame(frame);
    if (refusal != null) {
      refusals.add(frame);
      socket.add(refusal);
      return;
    }
    final method = frame['method'] as String;
    final params = Map<String, dynamic>.from(frame['params'] as Map? ?? {});
    if (method == 'prompt.submit') {
      prompts.add(params);
      running = true;
      if (autoStart) event('message.start', {});
    }
    if (method == 'config.set' && params['key'] == 'model') {
      modelSwitches++;
      model = params['value'].toString().split(' ').first;
      provider = 'custom:host-stub';
      rows.add({
        'id': rows.length + 1,
        'role': 'user',
        'content':
            '[System: The active model for this chat has changed to $model via provider $provider. From this point forward, use this runtime metadata when answering questions about what model/provider is active.]',
        'display_kind': 'model_switch',
      });
      event('session.info', {
        'model': model,
        'provider': provider,
        'stored_session_id': stored,
        'running': running,
      });
    }
    try {
      final result = rpc != null
          ? await rpc!(method, params)
          : switch (method) {
              'gateway.ping' => {'pong': true},
              'client.capabilities' => {'client_activity': false},
              'config.get' => {'config': <String, dynamic>{}},
              'session.resume' => {
                'session_id': runtime,
                'stored_session_id': stored,
                'running': running,
                'status': running ? 'running' : 'idle',
              },
              'prompt.submit' => {
                'submission_id': params['submission_id'],
                'session_id': params['session_id'],
                'status': 'queued',
              },
              'config.set' => {
                'key': params['key'],
                'value': model,
                'warning': '',
                'confirm_required': false,
                'confirm_message': '',
                'scope': 'session',
              },
              _ => throw StateError('Unexpected transcript RPC $method'),
            };
      _reply(socket, frame, 'result', result);
    } catch (error) {
      _reply(socket, frame, 'error', {
        'code': -32000,
        'message': error.toString(),
      });
    }
  }

  void _reply(WebSocket socket, Map frame, String kind, Object value) {
    if (!_closed && socket.readyState == WebSocket.open) {
      try {
        socket.add(
          jsonEncode({'jsonrpc': '2.0', 'id': frame['id'], kind: value}),
        );
      } on StateError {
        // The peer closed between the readyState check and this write. A real
        // transport can lose that response; it must not crash the fixture.
      }
    }
  }

  void event(
    String type,
    Map<String, dynamic> payload, {
    String? turnId,
    bool global = false,
  }) {
    if (type == 'turn.end' || type == 'turn.error') running = false;
    final wireTurn = turnId ?? turn;
    sockets.last.add(
      jsonEncode({
        'jsonrpc': '2.0',
        'method': 'event',
        'params': {
          'type': type,
          'session_id': runtime,
          if (!legacyPayloadTurnIdentity && (!global || turnId != null))
            'turn_id': wireTurn,
          'payload': {
            ...payload,
            if (legacyPayloadTurnIdentity &&
                const {
                  'message.start',
                  'message.delta',
                  'message.interim',
                }.contains(type))
              'turn_id': wireTurn,
          },
        },
      }),
    );
  }

  Future<void> close() async {
    if (_closed) return;
    _closed = true;
    for (final socket in sockets) {
      await socket.close();
    }
    await server.close(force: true);
  }
}
