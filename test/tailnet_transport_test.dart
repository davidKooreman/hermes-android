import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:hermes_android/core/models/client_certificate.dart';
import 'package:hermes_android/core/services/tailnet_transport.dart';
import 'package:hermes_android/core/services/tls_client_factory.dart';
import 'package:hermes_android/core/services/ws_client.dart';

final class _RecordingHttpClient extends Fake implements HttpClient {
  String Function(Uri)? proxy;
  Future<ConnectionTask<Socket>> Function(Uri, String?, int?)? connection;

  @override
  Duration idleTimeout = Duration.zero;

  @override
  set findProxy(String Function(Uri)? value) => proxy = value;

  @override
  set connectionFactory(
    Future<ConnectionTask<Socket>> Function(Uri, String?, int?)? value,
  ) => connection = value;

  @override
  void close({bool force = false}) {}
}

final class _Conversation {
  _Conversation(this.socket) {
    subscription = socket.listen(
      (chunk) {
        buffer.add(chunk);
        _notify();
      },
      onError: (_) {
        failed = true;
        _notify();
      },
      onDone: () {
        closed = true;
        _notify();
      },
    );
  }
  final Socket socket;
  late final StreamSubscription<Uint8List> subscription;
  final BytesBuilder buffer = BytesBuilder(copy: false);
  Completer<void>? waiting;
  bool failed = false;
  bool closed = false;

  void _notify() {
    final current = waiting;
    waiting = null;
    if (current != null && !current.isCompleted) current.complete();
  }

  void pause() => subscription.pause();

  Future<Uint8List> read(int count) async {
    while (buffer.length < count) {
      if (failed || closed) throw StateError('socket closed');
      final current = waiting ??= Completer<void>();
      await current.future;
    }
    final bytes = buffer.takeBytes();
    if (bytes.length > count) buffer.add(bytes.sublist(count));
    return Uint8List.fromList(bytes.sublist(0, count));
  }

  Future<List<int>> payload() async {
    final length = (await read(1)).single;
    return read(length);
  }
}

final class _FakeSocksServer {
  _FakeSocksServer({
    this.acceptAuth = true,
    this.reply = 0,
    this.tlsContext,
    this.plainReply = false,
  });
  final bool acceptAuth;
  final int reply;
  final SecurityContext? tlsContext;
  final bool plainReply;
  late final ServerSocket server;
  final List<String> destinations = <String>[];
  final List<String> usernames = <String>[];
  final List<String> passwords = <String>[];
  final List<Socket> sockets = <Socket>[];

  Future<void> start() async {
    server = await ServerSocket.bind(InternetAddress.loopbackIPv4, 0);
    server.listen((socket) async {
      sockets.add(socket);
      final io = _Conversation(socket);
      try {
        final greeting = await io.read(2);
        if (greeting[0] != 5 || greeting[1] != 1) return;
        if ((await io.read(1)).single != 2) return;
        socket.add(<int>[5, 2]);
        await socket.flush();
        if ((await io.read(1)).single != 1) return;
        usernames.add(utf8.decode(await io.payload()));
        passwords.add(utf8.decode(await io.payload()));
        socket.add(<int>[1, acceptAuth ? 0 : 1]);
        await socket.flush();
        if (!acceptAuth) return;
        final request = await io.read(4);
        if (request[0] != 5 || request[1] != 1 || request[3] != 3) return;
        final host = utf8.decode(await io.payload());
        final portBytes = await io.read(2);
        final port = (portBytes[0] << 8) | portBytes[1];
        destinations.add('$host:$port');
        socket.add(<int>[5, reply, 0, 1, 127, 0, 0, 1, 0, 1]);
        await socket.flush();
        if (plainReply) {
          await io.read(4);
          socket.add(ascii.encode('pong'));
          await socket.flush();
        }
        final context = tlsContext;
        if (reply == 0 && context != null) {
          io.pause();
          final secure = await SecureSocket.secureServer(socket, context);
          sockets.add(secure);
          final request = BytesBuilder(copy: false);
          secure.listen((chunk) {
            request.add(chunk);
            final text = utf8.decode(request.toBytes(), allowMalformed: true);
            if (text.contains('\r\n\r\n')) {
              secure.write(
                'HTTP/1.1 200 OK\r\nContent-Length: 6\r\n'
                'Connection: close\r\n\r\nsecure',
              );
              secure.close();
            }
          });
        }
      } catch (_) {
        socket.destroy();
      }
    });
  }

  Future<void> close() async {
    for (final socket in sockets) {
      socket.destroy();
    }
    await server.close();
  }
}

TailnetDialer _dialer(_FakeSocksServer server) => TailnetDialer(
  proxyHost: '127.0.0.1',
  proxyPort: server.server.port,
  proxyUsername: 'ares',
  proxyPassword: 'test-proxy-password',
  allowedHost: 'gateway.tailnet.example',
  allowedPort: 8642,
  timeout: const Duration(seconds: 2),
);

void main() {
  test(
    'SOCKS5 authenticates and CONNECTs only the saved host and port',
    () async {
      final proxy = _FakeSocksServer();
      await proxy.start();
      addTearDown(proxy.close);
      final task = await _dialer(proxy).connectionFactory(
        Uri.parse('http://gateway.tailnet.example:8642'),
        null,
        null,
      );
      final socket = await task.socket;
      socket.destroy();
      expect(proxy.usernames, <String>['ares']);
      expect(proxy.passwords, <String>['test-proxy-password']);
      expect(proxy.destinations, <String>['gateway.tailnet.example:8642']);
    },
  );

  test('plain HTTP socket handoff preserves reads and writes', () async {
    final proxy = _FakeSocksServer(plainReply: true);
    await proxy.start();
    addTearDown(proxy.close);
    final task = await _dialer(proxy).connectionFactory(
      Uri.parse('http://gateway.tailnet.example:8642'),
      null,
      null,
    );
    final socket = await task.socket;
    socket.add(ascii.encode('ping'));
    await socket.flush();
    final reply = await socket.first.timeout(const Duration(seconds: 2));
    expect(ascii.decode(reply), 'pong');
    socket.destroy();
  });

  test(
    'allow-list rejects other hosts, ports, and schemes before dialing',
    () async {
      final proxy = _FakeSocksServer();
      await proxy.start();
      addTearDown(proxy.close);
      final dialer = _dialer(proxy);
      final denied = <Uri>[
        Uri.parse('http://other.tailnet.example:8642'),
        Uri.parse('http://gateway.tailnet.example:443'),
        Uri.parse('wss://gateway.tailnet.example:8642'),
      ];
      for (final uri in denied) {
        expect(dialer.allows(uri), isFalse);
        await expectLater(
          dialer.connectionFactory(uri, null, null),
          throwsA(
            isA<TailnetTransportException>().having(
              (error) => error.code,
              'code',
              'destination_not_allowed',
            ),
          ),
        );
      }
      expect(proxy.sockets, isEmpty);
    },
  );

  test(
    'auth failure closes the socket without disclosing credentials',
    () async {
      final proxy = _FakeSocksServer(acceptAuth: false);
      await proxy.start();
      addTearDown(proxy.close);
      final error = await _dialer(proxy)
          .connectionFactory(
            Uri.parse('http://gateway.tailnet.example:8642'),
            null,
            null,
          )
          .then<Object>(
            (_) => StateError('unexpected success'),
            onError: (Object e) => e,
          );
      expect(error, isA<TailnetTransportException>());
      expect(error.toString(), contains('authentication_failed'));
      expect(error.toString(), isNot(contains('test-proxy-password')));
    },
  );

  test('SOCKS reply failures are sanitized', () async {
    final proxy = _FakeSocksServer(reply: 5);
    await proxy.start();
    addTearDown(proxy.close);
    await expectLater(
      _dialer(proxy).connectionFactory(
        Uri.parse('http://gateway.tailnet.example:8642'),
        null,
        null,
      ),
      throwsA(
        isA<TailnetTransportException>().having(
          (error) => error.code,
          'code',
          'proxy_connect_rejected',
        ),
      ),
    );
  });

  test('TLS factory installs DIRECT and preserves its mTLS context', () {
    // No socket is needed: configuration must be present before any request.
    final dialer = TailnetDialer(
      proxyHost: '127.0.0.1',
      proxyPort: 1,
      proxyUsername: 'ares',
      proxyPassword: 'secret',
      allowedHost: 'gateway.tailnet.example',
      allowedPort: 443,
    );
    SecurityContext? seen;
    const identity = ClientCertificateConfig(
      label: 'fixture',
      certificatePemPath: 'test/fixtures/mtls-client-cert.pem',
      privateKeyPemPath: 'test/fixtures/mtls-client-key.pem',
    );
    final client = _RecordingHttpClient();
    TlsClientFactory(
      httpClientBuilder: (context) {
        seen = context;
        return client;
      },
      tailnetDialer: dialer,
    ).createHttpClient(identity);
    expect(seen, isNot(same(SecurityContext.defaultContext)));
    expect(
      client.proxy!(Uri.parse('https://gateway.tailnet.example')),
      'DIRECT',
    );
    expect(client.connection, isNotNull);
  });

  test(
    'HTTPS over SOCKS retains certificate checks and the request host',
    () async {
      final serverContext = SecurityContext()
        ..useCertificateChain('test/fixtures/mtls-server-cert.pem')
        ..usePrivateKey('test/fixtures/mtls-server-key.pem');
      final proxy = _FakeSocksServer(tlsContext: serverContext);
      await proxy.start();
      addTearDown(proxy.close);
      final dialer = TailnetDialer(
        proxyHost: '127.0.0.1',
        proxyPort: proxy.server.port,
        proxyUsername: 'ares',
        proxyPassword: 'proxy-secret',
        allowedHost: '127.0.0.1',
        allowedPort: 443,
      );
      final client = TlsClientFactory(
        trustedCertificatePaths: const <String>[
          'test/fixtures/mtls-ca-cert.pem',
        ],
        includeAndroidUserCas: false,
        tailnetDialer: dialer,
      ).createHttpClient(null);
      addTearDown(client.close);
      final request = await client.getUrl(
        Uri.parse('https://127.0.0.1/status'),
      );
      final response = await request.close().timeout(
        const Duration(seconds: 2),
      );
      expect(response.statusCode, HttpStatus.ok);
      expect(await utf8.decodeStream(response), 'secure');
      expect(proxy.destinations, <String>['127.0.0.1:443']);
    },
  );

  test('ordinary WebSocket upgrades always use the TLS factory', () async {
    final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
    final sockets = <WebSocket>[];
    server.listen((request) async {
      final socket = await WebSocketTransformer.upgrade(request);
      sockets.add(socket);
    });
    addTearDown(() async {
      for (final socket in sockets) {
        await socket.close();
      }
      await server.close(force: true);
    });
    var builds = 0;
    final factory = TlsClientFactory(
      httpClientBuilder: (context) {
        builds++;
        return HttpClient(context: context);
      },
    );
    final client = WsClient(
      'http://127.0.0.1:${server.port}',
      tlsClientFactory: factory,
    );
    addTearDown(client.close);
    await client.connect().timeout(const Duration(seconds: 2));
    expect(builds, 1);
  });
}
