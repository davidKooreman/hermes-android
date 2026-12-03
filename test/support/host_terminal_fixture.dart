import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:hermes_android/core/models/connection.dart';

import 'strict_authority_gateway.dart';

/// Loopback dashboard with password login, the `/api/ws` gateway socket and
/// a fake `/api/host-terminal` endpoint. Loopback HTTP is a secure origin for
/// the host terminal, so the real transport runs end to end. One instance per
/// test; no saved account, secret or production endpoint is involved.
class HostTerminalFixture {
  HostTerminalFixture._(this.server);
  final HttpServer server;

  /// Every host-terminal upgrade, in order (opens and closes).
  final terminalUris = <Uri>[];

  /// Raw bytes the client typed into any open host shell.
  final terminalInput = <String>[];
  final sockets = <WebSocket>[];
  final row = <String, dynamic>{
    'id': 'stored',
    'profile': 'work',
    'cwd': '/srv/repo',
    'git_metadata_generation': 1,
  };
  String backend = 'local';

  /// When set, the open greeting reports this cwd instead of the requested
  /// one (or the gateway default).
  String? reportCwd;
  final _tickets = <String>{};
  int _sequence = 0;

  static const terminalId =
      'ttttttttttttttttttttttttttttttttttttttttttt'; // 43 characters.

  Iterable<Uri> get opens =>
      terminalUris.where((u) => u.queryParameters['action'] != 'close');
  Iterable<Uri> get closes =>
      terminalUris.where((u) => u.queryParameters['action'] == 'close');

  String get origin => '127.0.0.1:${server.port}';

  SavedConnection get connection => SavedConnection(
    id: 'host-terminal-fixture',
    label: 'fixture',
    host: '127.0.0.1',
    port: server.port,
    apiKey: 'never-an-api-key',
    dashboardUsername: 'fixture',
    dashboardPassword: 'fixture-password',
    gatewayProfile: 'work',
    dashboardPortOverride: server.port,
    dashboardPrefix: '/prefix',
    desktopGatewayUrl: 'http://127.0.0.1:${server.port}/prefix',
  );

  static Future<HostTerminalFixture> start() async {
    final fixture = HostTerminalFixture._(
      await HttpServer.bind(InternetAddress.loopbackIPv4, 0),
    );
    fixture.server.listen(fixture._handle);
    return fixture;
  }

  Future<void> _handle(HttpRequest req) async {
    final path = req.uri.path;
    final res = req.response;
    Object? body;
    if (path == '/prefix/api/host-terminal') {
      terminalUris.add(req.uri);
      final ws = await WebSocketTransformer.upgrade(
        req,
        protocolSelector: (_) => 'hermes-gateway-v1',
      );
      sockets.add(ws);
      if (req.uri.queryParameters['action'] == 'close') {
        ws.add(
          '\x00HERMES_TERMINAL_META:${jsonEncode({'terminalId': terminalId, 'closed': true})}',
        );
        await ws.close(1000);
        return;
      }
      ws.add(
        '\x00HERMES_TERMINAL_META:${jsonEncode({'terminalId': terminalId, 'reconnected': req.uri.queryParameters.containsKey('attach'), 'cwd': reportCwd ?? req.uri.queryParameters['cwd'] ?? '/gateway-default', 'shell': 'fixture-shell'})}',
      );
      ws.listen((raw) {
        if (raw is List<int>) terminalInput.add(utf8.decode(raw));
      }, onError: (Object _) {});
      return;
    }
    if (path == '/prefix/auth/password-login' &&
        req.method == 'POST' &&
        (jsonDecode(await utf8.decoder.bind(req).join()) as Map)['password'] ==
            'fixture-password') {
      res.cookies.add(Cookie('hermes_session_at', 'fixture-cookie'));
      body = {'ok': true};
    } else if (path == '/prefix/api/ws' &&
        !req.uri.hasQuery &&
        req.headers
                .value('sec-websocket-protocol')
                ?.split(',')
                .any((s) => _tickets.remove(s.trim())) ==
            true) {
      final ws = await WebSocketTransformer.upgrade(
        req,
        protocolSelector: (_) => 'hermes-gateway-v1',
      );
      sockets.add(ws);
      ws.add(
        jsonEncode({
          'jsonrpc': '2.0',
          'method': 'event',
          'params': {
            'type': 'gateway.ready',
            'payload': {'replay_epoch': 'fixture', 'session_authority': true},
          },
        }),
      );
      ws.listen((raw) {
        final frame = jsonDecode(raw as String) as Map<String, dynamic>;
        // The client may hang up before a late reply; drop that reply.
        try {
          ws.add(
            strictAuthorityFrame(frame) ??
                jsonEncode({
                  'jsonrpc': '2.0',
                  'id': frame['id'],
                  'result': <String, dynamic>{},
                }),
          );
        } on StateError {
          return;
        }
      }, onError: (Object _) {});
      return;
    } else if (req.headers.value('cookie') !=
            'hermes_session_at=fixture-cookie' ||
        req.headers.value('authorization') != null) {
      res.statusCode = 401;
    } else if (path == '/prefix/api/auth/ws-ticket' && req.method == 'POST') {
      final ticket = 'fixture-ticket-${++_sequence}';
      _tickets.add('hermes-gateway-ticket.$ticket');
      body = {'ticket': ticket};
    } else if (path == '/prefix/api/webapp/socket-ticket' &&
        req.method == 'POST' &&
        req.uri.queryParameters['socket'] == 'host-terminal') {
      body = {'ticket': 'fixture-terminal-ticket', 'ttl_seconds': 30};
    } else if (req.method != 'GET' ||
        req.uri.queryParameters['profile'] != 'work') {
      res.statusCode = 400;
    } else {
      switch (path) {
        case '/prefix/api/sessions/stored':
          body = row;
        case '/prefix/api/tools/terminal/backends':
          body = {'active': backend, 'backends': []};
        default:
          res.statusCode = 404;
      }
    }
    res.headers.contentType = ContentType.json;
    res.write(jsonEncode(body));
    await res.close();
  }

  Future<void> close() async {
    for (final ws in sockets) {
      await ws.close();
    }
    await server.close(force: true);
  }
}
