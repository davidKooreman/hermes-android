import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:flutter/services.dart'
    show MethodCall, MissingPluginException, PlatformException;
import 'package:flutter_test/flutter_test.dart';
import 'package:hermes_android/core/models/client_certificate.dart';
import 'package:hermes_android/core/services/android_user_ca_store.dart';
import 'package:hermes_android/core/services/connection_manager.dart';
import 'package:hermes_android/core/services/tls_client_factory.dart';
import 'package:hermes_android/core/services/ws_client.dart';

import 'support/mtls_fixture.dart';

Future<HttpServer> _startPrivateCaServer(
  FutureOr<void> Function(HttpRequest request) handler,
) async {
  final context = SecurityContext()
    ..useCertificateChain('test/fixtures/mtls-server-cert.pem')
    ..usePrivateKey('test/fixtures/mtls-server-key.pem');
  final server = await HttpServer.bindSecure(
    InternetAddress.loopbackIPv4,
    0,
    context,
  );
  server.listen((request) async {
    await handler(request);
  });
  return server;
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  final messenger =
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
  const channel = AndroidUserCaStore.defaultChannel;

  late Uint8List mtlsCaPem;
  late Uint8List otherCaPem;

  setUpAll(() {
    mtlsCaPem = File('test/fixtures/mtls-ca-cert.pem').readAsBytesSync();
    otherCaPem = File('test/fixtures/ca-cert.pem').readAsBytesSync();
  });

  setUp(() {
    AndroidUserCaStore.reset();
    messenger.setMockMethodCallHandler(channel, null);
  });

  tearDown(() {
    AndroidUserCaStore.reset();
    messenger.setMockMethodCallHandler(channel, null);
  });

  void mockUserCaChannel(Future<Object?> Function(MethodCall call) handler) {
    messenger.setMockMethodCallHandler(channel, handler);
  }

  test('Android user CA loaded via MethodChannel enables dart:io HTTPS and WSS '
      'in TlsClientFactory and revokes cleanly on empty reload', () async {
    final sockets = <WebSocket>[];
    final server = await _startPrivateCaServer((request) async {
      if (WebSocketTransformer.isUpgradeRequest(request)) {
        final socket = await WebSocketTransformer.upgrade(request);
        sockets.add(socket);
        socket.listen((raw) {
          final msg = jsonDecode(raw as String) as Map<String, dynamic>;
          if (msg['id'] != null) {
            socket.add(
              jsonEncode({
                'jsonrpc': '2.0',
                'id': msg['id'],
                'result': {'ok': true},
              }),
            );
          }
        });
        return;
      }
      request.response.statusCode = HttpStatus.ok;
      request.response.write('ok');
      await request.response.close();
    });
    addTearDown(() async {
      for (final socket in sockets) {
        await socket.close();
      }
      await server.close(force: true);
    });

    final origin = 'https://127.0.0.1:${server.port}';

    await withPlatformTrust(() async {
      // Without the Android user CA loaded, platform trust rejects the server.
      final untrustedClient = const TlsClientFactory().createRestClient(null);
      addTearDown(untrustedClient.close);
      await expectLater(
        untrustedClient.get(Uri.parse('$origin/health')),
        throwsA(
          predicate((e) => e.toString().contains('CERTIFICATE_VERIFY_FAILED')),
        ),
      );

      // Load two user CAs (matching CA first, unrelated CA second) to verify
      // setTrustedCertificatesBytes is additive and preserves prior anchors.
      mockUserCaChannel((call) async {
        expect(call.method, AndroidUserCaStore.methodGetCertificates);
        return <Object?>[mtlsCaPem, otherCaPem];
      });
      final loaded = await AndroidUserCaStore.load(isAndroid: () => true);
      expect(loaded, hasLength(2));

      final trustedClient = const TlsClientFactory().createRestClient(null);
      addTearDown(trustedClient.close);
      final response = await trustedClient.get(Uri.parse('$origin/health'));
      expect(response.statusCode, HttpStatus.ok);
      expect(response.body, 'ok');

      // Plain WSS (no mTLS, no custom headers, no ticket subprotocol) must
      // also honor the Android user CA loaded in TlsClientFactory.
      final ws = WsClient(
        origin,
        heartbeatInterval: Duration.zero,
        heartbeatDeadline: Duration.zero,
      );
      addTearDown(ws.close);
      await ws.connect().timeout(const Duration(seconds: 5));
      expect(ws.isConnected, isTrue);
      expect((await ws.send('fixture.ping', {}))['result'], {'ok': true});

      // Removing the user CA in Android Settings and reloading revokes trust.
      mockUserCaChannel((_) async => <Object?>[]);
      expect(await AndroidUserCaStore.load(isAndroid: () => true), isEmpty);
      expect(const TlsClientFactory().securityContextFor(null), isNull);

      final revokedClient = const TlsClientFactory().createRestClient(null);
      addTearDown(revokedClient.close);
      await expectLater(
        revokedClient.get(Uri.parse('$origin/health')),
        throwsA(
          predicate((e) => e.toString().contains('CERTIFICATE_VERIFY_FAILED')),
        ),
      );
    });
  });

  test(
    'Android user CA trust preserves strict hostname verification and rejects '
    'servers signed by untrusted CAs',
    () async {
      var requestsReceived = 0;
      final server = await _startPrivateCaServer((request) async {
        requestsReceived++;
        request.response.statusCode = HttpStatus.ok;
        await request.response.close();
      });
      addTearDown(() => server.close(force: true));

      await withPlatformTrust(() async {
        // Unrelated user CA does not trust mtls-server-cert.pem.
        mockUserCaChannel((_) async => <Object?>[otherCaPem]);
        await AndroidUserCaStore.load(isAndroid: () => true);

        final wrongCaClient = const TlsClientFactory().createRestClient(null);
        addTearDown(wrongCaClient.close);
        await expectLater(
          wrongCaClient.get(Uri.parse('https://127.0.0.1:${server.port}/')),
          throwsA(
            predicate(
              (e) => e.toString().contains('CERTIFICATE_VERIFY_FAILED'),
            ),
          ),
        );
        expect(requestsReceived, 0);

        // Matching user CA still enforces SAN/hostname matching (SAN is
        // IP:127.0.0.1, NOT localhost).
        mockUserCaChannel((_) async => <Object?>[mtlsCaPem]);
        await AndroidUserCaStore.load(isAndroid: () => true);

        final hostnameMismatchClient = const TlsClientFactory()
            .createRestClient(null);
        addTearDown(hostnameMismatchClient.close);
        await expectLater(
          hostnameMismatchClient.get(
            Uri.parse('https://localhost:${server.port}/'),
          ),
          throwsA(
            predicate(
              (e) => e.toString().contains('CERTIFICATE_VERIFY_FAILED'),
            ),
          ),
        );
        expect(requestsReceived, 0);
      });
    },
  );

  test(
    'Android user CA composes with explicit mTLS and broken mTLS still throws',
    () async {
      final fixture = MutualTlsFixture();
      await fixture.start((request) async {
        fixture.json(request, {'authenticated': true});
        await request.response.close();
      });
      addTearDown(fixture.close);

      mockUserCaChannel((_) async => <Object?>[mtlsCaPem]);
      await AndroidUserCaStore.load(isAndroid: () => true);

      await withPlatformTrust(() async {
        // Explicit mTLS client trusts the Android user CA AND presents its
        // client certificate.
        final mtlsClient = const TlsClientFactory().createRestClient(
          loopbackIdentity,
        );
        addTearDown(mtlsClient.close);
        final authed = await mtlsClient.get(Uri.parse(fixture.origin));
        expect(authed.statusCode, HttpStatus.ok);
        expect(jsonDecode(authed.body), {'authenticated': true});
        expect(fixture.requests, hasLength(1));
        expect(fixture.anonymousRequests, 0);

        // Without mTLS config, server cert verifies via user CA, then server
        // rejects missing client cert with 403.
        final anonClient = const TlsClientFactory().createRestClient(null);
        addTearDown(anonClient.close);
        final anon = await anonClient.get(Uri.parse(fixture.origin));
        expect(anon.statusCode, HttpStatus.forbidden);
        expect(fixture.anonymousRequests, 1);

        // Broken client certificate must still fail closed.
        const broken = ClientCertificateConfig(
          label: 'broken',
          certificatePemPath: 'test/fixtures/mtls-client-cert.pem',
          privateKeyPemPath: 'test/fixtures/does-not-exist.pem',
        );
        expect(
          () => const TlsClientFactory().createRestClient(broken),
          throwsA(isA<TlsClientConfigurationException>()),
        );
      });
    },
  );

  test('split API and Dashboard/WSS origins both honor Android user CA without '
      'mixing credentials', () async {
    final apiPaths = <String>[];
    final dashboardPaths = <String>[];
    final wsSockets = <WebSocket>[];

    final apiServer = await _startPrivateCaServer((request) async {
      apiPaths.add(request.uri.path);
      expect(request.headers.value('authorization'), 'Bearer split-api-key');
      request.response.headers.contentType = ContentType.json;
      request.response.write(jsonEncode({'data': [], 'has_more': false}));
      await request.response.close();
    });
    addTearDown(() => apiServer.close(force: true));

    final dashboardServer = await _startPrivateCaServer((request) async {
      dashboardPaths.add(request.uri.path);
      expect(request.headers.value('authorization'), isNull);
      if (WebSocketTransformer.isUpgradeRequest(request)) {
        final socket = await WebSocketTransformer.upgrade(request);
        wsSockets.add(socket);
        socket.listen((raw) {
          final msg = jsonDecode(raw as String) as Map<String, dynamic>;
          if (msg['id'] != null) {
            socket.add(
              jsonEncode({
                'jsonrpc': '2.0',
                'id': msg['id'],
                'result': {'origin': 'dashboard'},
              }),
            );
          }
        });
        return;
      }
      request.response.headers.contentType = ContentType.json;
      request.response.write(jsonEncode({'provider': 'openai'}));
      await request.response.close();
    });
    addTearDown(() async {
      for (final socket in wsSockets) {
        await socket.close();
      }
      await dashboardServer.close(force: true);
    });

    mockUserCaChannel((_) async => <Object?>[mtlsCaPem]);
    await AndroidUserCaStore.load(isAndroid: () => true);

    await withPlatformTrust(() async {
      final api = ApiClient(
        baseUrl: 'https://127.0.0.1:${apiServer.port}',
        apiKey: 'split-api-key',
        pathPrefix: '/api-prefix',
      );
      addTearDown(api.close);
      expect(await api.getSessions(), isEmpty);

      final dashboard = DashboardClient(
        host: '127.0.0.1',
        port: dashboardServer.port,
        useHttps: true,
        pathPrefix: '/dash-prefix',
        proxied: true,
      );
      addTearDown(dashboard.close);
      expect(await dashboard.getModelInfo(), {'provider': 'openai'});

      final ws = WsClient(
        'https://127.0.0.1:${dashboardServer.port}/dash-prefix',
        heartbeatInterval: Duration.zero,
        heartbeatDeadline: Duration.zero,
      );
      addTearDown(ws.close);
      await ws.connect().timeout(const Duration(seconds: 5));
      expect((await ws.send('ping', {}))['result'], {'origin': 'dashboard'});
    });

    expect(apiPaths, ['/api-prefix/api/sessions']);
    expect(dashboardPaths, [
      '/dash-prefix/api/model/info',
      '/dash-prefix/api/ws',
    ]);
  });

  test('non-Android platforms never invoke the channel and preserve default '
      'SecurityContext', () async {
    var channelCalls = 0;
    mockUserCaChannel((_) async {
      channelCalls++;
      return <Object?>[mtlsCaPem];
    });

    final loaded = await AndroidUserCaStore.load(isAndroid: () => false);
    expect(loaded, isEmpty);
    expect(channelCalls, 0);
    expect(AndroidUserCaStore.trustedCertificates, isEmpty);

    final seenContexts = <SecurityContext>[];
    final factory = TlsClientFactory(
      httpClientBuilder: (context) {
        seenContexts.add(context);
        return HttpClient();
      },
    );
    expect(factory.hasCustomTrustAnchors, isFalse);
    expect(factory.securityContextFor(null), isNull);
    final client = factory.createHttpClient(null);
    addTearDown(client.close);
    expect(seenContexts.single, same(SecurityContext.defaultContext));
  });

  test('channel errors, timeouts, wrong types, and malformed certificates '
      'degrade safely without losing valid anchors or mTLS', () async {
    // MissingPluginException
    mockUserCaChannel((_) async => throw MissingPluginException('missing'));
    expect(await AndroidUserCaStore.load(isAndroid: () => true), isEmpty);

    // PlatformException
    mockUserCaChannel(
      (_) async => throw PlatformException(code: 'user_ca_unavailable'),
    );
    expect(await AndroidUserCaStore.load(isAndroid: () => true), isEmpty);

    // Wrong return type
    mockUserCaChannel((_) async => 'not-a-list');
    expect(await AndroidUserCaStore.load(isAndroid: () => true), isEmpty);

    // Timeout
    mockUserCaChannel((_) => Completer<Object?>().future);
    expect(
      await AndroidUserCaStore.load(
        isAndroid: () => true,
        timeout: const Duration(milliseconds: 20),
      ),
      isEmpty,
    );

    // Mixed malformed, multi-block smuggled, non-cert PEM, oversized, and
    // duplicate entries alongside one valid CA certificate.
    final mtlsText = ascii.decode(mtlsCaPem);
    final smuggledMultiBlock = Uint8List.fromList(
      ascii.encode('$mtlsText\n$mtlsText'),
    );
    final privateKeyPem = Uint8List.fromList(
      ascii.encode(
        '-----BEGIN PRIVATE KEY-----\nMIIB\n-----END PRIVATE KEY-----\n',
      ),
    );
    final badBase64Pem = Uint8List.fromList(
      ascii.encode(
        '-----BEGIN CERTIFICATE-----\n***not-base64***\n-----END CERTIFICATE-----\n',
      ),
    );
    // Starts with ASN.1 SEQUENCE (0x30) in base64 ("MA==" -> [0x30]), but not
    // a valid X.509 certificate.
    final invalidX509Pem = Uint8List.fromList(
      ascii.encode(
        '-----BEGIN CERTIFICATE-----\nMA==\n-----END CERTIFICATE-----\n',
      ),
    );
    final oversized = Uint8List(
      AndroidUserCaStore.maxSingleCertificateBytes + 1,
    );

    mockUserCaChannel(
      (_) async => <Object?>[
        null,
        42,
        Uint8List(0),
        Uint8List.fromList(<int>[0x00, 0xFF, 0x01]),
        Uint8List.fromList(utf8.encode('not a certificate')),
        privateKeyPem,
        smuggledMultiBlock,
        badBase64Pem,
        invalidX509Pem,
        oversized,
        mtlsCaPem,
        Uint8List.fromList(mtlsCaPem), // duplicate
      ],
    );

    final loaded = await AndroidUserCaStore.load(isAndroid: () => true);
    expect(loaded, hasLength(1));

    // Verify the surviving valid CA still works on a real TLS handshake.
    final server = await _startPrivateCaServer((request) async {
      request.response.statusCode = HttpStatus.ok;
      await request.response.close();
    });
    addTearDown(() => server.close(force: true));

    await withPlatformTrust(() async {
      final client = const TlsClientFactory().createRestClient(null);
      addTearDown(client.close);
      final res = await client.get(
        Uri.parse('https://127.0.0.1:${server.port}/'),
      );
      expect(res.statusCode, HttpStatus.ok);
    });

    // Direct TlsClientFactory with only malformed trustedCertificateBytes
    // falls back to default context when config == null and still loads
    // valid mTLS when config != null.
    AndroidUserCaStore.reset();
    final malformedFactory = TlsClientFactory(
      trustedCertificateBytes: <Uint8List>[invalidX509Pem, badBase64Pem],
    );
    expect(malformedFactory.securityContextFor(null), isNull);
    expect(malformedFactory.securityContextFor(loopbackIdentity), isNotNull);
  });

  test(
    'security contract: no badCertificateCallback and Android wiring is intact',
    () async {
      final tlsFactorySource = await File(
        'lib/core/services/tls_client_factory.dart',
      ).readAsString();
      final storeSource = await File(
        'lib/core/services/android_user_ca_store.dart',
      ).readAsString();
      final kotlinStoreSource = await File(
        'android/app/src/main/kotlin/com/hermesagent/hermes_android/AndroidUserCaStore.kt',
      ).readAsString();
      final mainActivitySource = await File(
        'android/app/src/main/kotlin/com/hermesagent/hermes_android/MainActivity.kt',
      ).readAsString();

      String nonCommentLines(String source) => source
          .split('\n')
          .where((line) => !line.trimLeft().startsWith('//'))
          .join('\n');

      expect(
        nonCommentLines(tlsFactorySource),
        isNot(contains('badCertificateCallback')),
      );
      expect(
        nonCommentLines(storeSource),
        isNot(contains('badCertificateCallback')),
      );
      expect(tlsFactorySource, contains('setTrustedCertificatesBytes'));
      expect(tlsFactorySource, contains('withTrustedRoots: true'));
      expect(
        kotlinStoreSource,
        contains('KeyStore.getInstance("AndroidCAStore")'),
      );
      expect(kotlinStoreSource, contains('USER_ALIAS_PREFIX = "user:"'));
      expect(mainActivitySource, contains('AndroidUserCaStore('));
    },
  );
}
