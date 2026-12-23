import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:crypto/crypto.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:hermes_android/core/services/connection_manager.dart';
import 'package:hermes_android/core/services/desktop_gateway_client.dart';
import 'package:hermes_android/core/services/remote_workspace.dart';

void main() {
  test(
    'live /api/plugins/kanban/events upgrade uses a single-use ticket without bearer tokens in URL',
    () async {
      Uri? seenWsUri;
      final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
      addTearDown(() => server.close(force: true));

      server.listen((req) async {
        if (req.uri.path == '/auth/password-login') {
          req.response.headers.set('set-cookie', 'hermes_session_at=cookie-1');
          req.response.write(jsonEncode({'ok': true}));
          await req.response.close();
          return;
        }
        if (req.uri.path == '/api/auth/ws-ticket') {
          req.response.write(
            jsonEncode({'ticket': 'one-use-kanban-ticket', 'ttl_seconds': 30}),
          );
          await req.response.close();
          return;
        }
        if (req.uri.path == '/api/ws') {
          final ws = await WebSocketTransformer.upgrade(
            req,
            protocolSelector: (_) => 'hermes-gateway-v1',
          );
          ws.add(
            jsonEncode({
              'jsonrpc': '2.0',
              'method': 'event',
              'params': {
                'type': 'gateway.ready',
                'payload': {
                  'replay_epoch': 'fixture',
                  'session_authority': true,
                },
              },
            }),
          );
          ws.listen((raw) {
            final frame = jsonDecode(raw as String) as Map<String, dynamic>;
            ws.add(
              jsonEncode({
                'jsonrpc': '2.0',
                'id': frame['id'],
                'result': <String, dynamic>{},
              }),
            );
          });
          return;
        }
        if (req.uri.path == '/api/plugins/kanban/events') {
          seenWsUri = req.uri;
          final ws = await WebSocketTransformer.upgrade(req);
          ws.add(
            jsonEncode({
              'cursor': 42,
              'events': [
                {
                  'id': 42,
                  'task_id': 't_live_1',
                  'kind': 'completed',
                  'created_at': 1700000000,
                },
              ],
            }),
          );
          return;
        }
        req.response.statusCode = 404;
        await req.response.close();
      });

      final conn = SavedConnection(
        id: 'c-live-kanban',
        label: 'Loopback Kanban',
        host: '127.0.0.1',
        port: server.port,
        apiKey: 'secret-api-key-never-in-url',
        dashboardUsername: 'admin',
        dashboardPassword: 'secret-password',
        dashboardPortOverride: server.port,
        desktopGatewayUrl: 'http://127.0.0.1:${server.port}',
        gatewayProfile: 'work',
      );
      final gateway = DesktopGatewayClient.fromConnection(conn);
      gateway.setReconnectAllowed(false);
      addTearDown(gateway.close);

      final pane = gateway.workspace.pane();
      addTearDown(pane.close);
      final target = await pane.bind(gateway.workspace.route());

      final received = Completer<KanbanEventsFrame>();
      final sub = await target.watchKanbanEvents(
        board: 'ops-board',
        since: 40,
        onFrame: (frame) {
          if (!received.isCompleted) received.complete(frame);
        },
      );
      expect(sub, isNotNull);
      addTearDown(() => sub!.cancel());

      final frame = await received.future.timeout(const Duration(seconds: 5));
      expect(frame.cursor, 42);
      expect(frame.events.single.kind, 'completed');
      expect(seenWsUri, isNotNull);
      expect(seenWsUri!.queryParameters['ticket'], 'one-use-kanban-ticket');
      expect(seenWsUri!.queryParameters['board'], 'ops-board');
      expect(seenWsUri!.queryParameters['since'], '40');
      expect(seenWsUri!.queryParameters['profile'], 'work');
      expect(seenWsUri!.queryParameters.containsKey('token'), isFalse);
      expect('$seenWsUri', isNot(contains('secret')));
    },
  );

  test(
    'half-open /api/plugins/kanban/events socket triggers ping timeout and invokes onClosed',
    () async {
      // Raw TCP server that completes the WebSocket 101 upgrade handshake and
      // then goes silent (never sending Pong frames), simulating a half-open
      // NAT/TCP connection.
      final rawServer = await ServerSocket.bind(
        InternetAddress.loopbackIPv4,
        0,
      );
      addTearDown(() => rawServer.close());
      final openSockets = <Socket>[];
      addTearDown(() async {
        for (final s in openSockets) {
          s.destroy();
        }
      });

      rawServer.listen((socket) {
        openSockets.add(socket);
        final buffer = StringBuffer();
        var upgraded = false;
        var responded = false;
        socket.listen((chunk) {
          // Half-open: drop all subsequent WS frames. Also ignore any data
          // arriving after we responded and closed the socket: on Windows a
          // closed socket can still deliver a data event, and re-processing the
          // buffered request would write to a closed sink ("Bad state:
          // StreamSink is closed").
          if (upgraded || responded) return;
          buffer.write(utf8.decode(chunk, allowMalformed: true));
          final raw = buffer.toString();
          if (!raw.contains('\r\n\r\n')) return;
          final firstLine = raw.split('\r\n').first;
          final path = firstLine.split(' ')[1];
          if (path.startsWith('/auth/password-login')) {
            const body = '{"ok":true}';
            responded = true;
            socket.write(
              'HTTP/1.1 200 OK\r\n'
              'Content-Type: application/json\r\n'
              'Set-Cookie: hermes_session_at=cookie-halfopen\r\n'
              'Content-Length: ${body.length}\r\n'
              'Connection: close\r\n\r\n'
              '$body',
            );
            unawaited(socket.close());
            return;
          }
          if (path.startsWith('/api/auth/ws-ticket')) {
            const body = '{"ticket":"halfopen-ticket","ttl_seconds":30}';
            responded = true;
            socket.write(
              'HTTP/1.1 200 OK\r\n'
              'Content-Type: application/json\r\n'
              'Content-Length: ${body.length}\r\n'
              'Connection: close\r\n\r\n'
              '$body',
            );
            unawaited(socket.close());
            return;
          }
          if (path.startsWith('/api/ws')) {
            final keyMatch = RegExp(
              r'Sec-WebSocket-Key:\s*([^\r\n]+)',
              caseSensitive: false,
            ).firstMatch(raw);
            final accept = base64Encode(
              sha1
                  .convert(
                    utf8.encode(
                      '${keyMatch!.group(1)!.trim()}258EAFA5-E914-47DA-95CA-C5AB0DC85B11',
                    ),
                  )
                  .bytes,
            );
            upgraded = true;
            socket.write(
              'HTTP/1.1 101 Switching Protocols\r\n'
              'Upgrade: websocket\r\n'
              'Connection: Upgrade\r\n'
              'Sec-WebSocket-Accept: $accept\r\n'
              'Sec-WebSocket-Protocol: hermes-gateway-v1\r\n\r\n',
            );
            // Send gateway.ready text frame.
            final payload = utf8.encode(
              jsonEncode({
                'jsonrpc': '2.0',
                'method': 'event',
                'params': {
                  'type': 'gateway.ready',
                  'payload': {
                    'replay_epoch': 'halfopen',
                    'session_authority': true,
                  },
                },
              }),
            );
            final header = <int>[0x81];
            if (payload.length < 126) {
              header.add(payload.length);
            } else {
              header.addAll([
                126,
                (payload.length >> 8) & 0xff,
                payload.length & 0xff,
              ]);
            }
            socket.add([...header, ...payload]);
            return;
          }
          if (path.startsWith('/api/plugins/kanban/events')) {
            final keyMatch = RegExp(
              r'Sec-WebSocket-Key:\s*([^\r\n]+)',
              caseSensitive: false,
            ).firstMatch(raw);
            final accept = base64Encode(
              sha1
                  .convert(
                    utf8.encode(
                      '${keyMatch!.group(1)!.trim()}258EAFA5-E914-47DA-95CA-C5AB0DC85B11',
                    ),
                  )
                  .bytes,
            );
            upgraded = true;
            socket.write(
              'HTTP/1.1 101 Switching Protocols\r\n'
              'Upgrade: websocket\r\n'
              'Connection: Upgrade\r\n'
              'Sec-WebSocket-Accept: $accept\r\n\r\n',
            );
            // Stay silently open without answering Ping frames.
            return;
          }
        }, onError: (_) {});
      });

      final conn = SavedConnection(
        id: 'c-halfopen-kanban',
        label: 'Half-open Kanban',
        host: '127.0.0.1',
        port: rawServer.port,
        apiKey: 'secret-key',
        dashboardUsername: 'admin',
        dashboardPassword: 'secret-password',
        dashboardPortOverride: rawServer.port,
        desktopGatewayUrl: 'http://127.0.0.1:${rawServer.port}',
        gatewayProfile: 'work',
      );
      final gateway = DesktopGatewayClient.fromConnection(conn);
      gateway.setReconnectAllowed(false);
      addTearDown(gateway.close);

      final pane = gateway.workspace.pane();
      addTearDown(pane.close);
      final target = await pane.bind(gateway.workspace.route());

      final closed = Completer<void>();
      final sub = await target.watchKanbanEvents(
        board: 'ops-board',
        since: 0,
        pingInterval: const Duration(milliseconds: 150),
        onFrame: (_) {},
        onClosed: () {
          if (!closed.isCompleted) closed.complete();
        },
      );
      expect(sub, isNotNull);
      addTearDown(() => sub!.cancel());

      await closed.future.timeout(const Duration(seconds: 5));
    },
  );
}
