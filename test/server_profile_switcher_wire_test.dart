import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:hermes_android/core/services/connection_manager.dart';
import 'package:hermes_android/core/services/dashboard_api_client.dart';
import 'package:hermes_android/core/services/desktop_gateway_client.dart';
import 'package:hermes_android/core/services/hermes_sign_in.dart';
import 'package:hermes_android/core/services/server_profile_switcher.dart';
import 'package:hermes_android/core/services/ws_client.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'support/mtls_fixture.dart';

// Separate from widget tests: their binding overrides HttpClient with HTTP 400.

class _MemoryCredentialStore implements CredentialStore {
  final Map<String, String> _values = <String, String>{};

  @override
  String? readCached(String key) => _values[key];

  @override
  Future<String?> read(String key) async => _values[key];

  @override
  Future<void> write(String key, String value) async {
    _values[key] = value;
  }

  @override
  Future<void> delete(String key) async {
    _values.remove(key);
  }
}

void main() {
  setUp(() {
    HttpOverrides.global = null;
  });

  test(
    'authenticated loopback discovery, in-place profile switch, subsequent reads, and WS chat profile routing',
    () async {
      final seenHttp = <String>[];
      final seenRpc = <Map<String, dynamic>>[];
      var postActiveCalls = 0;

      final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
      addTearDown(() => server.close(force: true));

      server.listen((request) async {
        final path = request.uri.path;
        final query = request.uri.queryParameters;
        seenHttp.add(
          '${request.method} $path${request.uri.hasQuery ? '?${request.uri.query}' : ''}',
        );

        if (request.method == 'POST' && path == '/dash/api/profiles/active') {
          postActiveCalls++;
          request.response.statusCode = 500;
          await request.response.close();
          return;
        }

        if (path == '/dash/api/ws') {
          expect(request.headers.value('x-custom-wire'), 'keep-me');
          final ws = await WebSocketTransformer.upgrade(request);
          ws.add(
            jsonEncode({
              'jsonrpc': '2.0',
              'method': 'event',
              'params': {'type': 'gateway.ready', 'session_authority': false},
            }),
          );
          ws.listen((raw) {
            final msg = jsonDecode(raw as String) as Map<String, dynamic>;
            seenRpc.add(msg);
            final id = msg['id'];
            final method = msg['method'];
            if (method == 'session.create') {
              final profile = (msg['params'] as Map?)?['profile'];
              ws.add(
                jsonEncode({
                  'jsonrpc': '2.0',
                  'id': id,
                  'result': {
                    'session_id': 'rt-${profile ?? 'default'}',
                    'stored_session_id': 'st-${profile ?? 'default'}',
                  },
                }),
              );
            } else if (method == 'prompt') {
              ws.add(
                jsonEncode({
                  'jsonrpc': '2.0',
                  'id': id,
                  'result': {'ok': true},
                }),
              );
            }
          });
          return;
        }

        // Every authenticated dashboard HTTP call must carry deployment token
        // and custom header.
        expect(
          request.headers.value('x-hermes-session-token'),
          'deploy-secret-token',
        );
        expect(request.headers.value('x-custom-wire'), 'keep-me');

        request.response.headers.contentType = ContentType.json;
        if (request.method == 'GET' && path == '/dash/api/profiles') {
          request.response.write(
            jsonEncode({
              'profiles': [
                {
                  'name': 'default',
                  'display_name': 'Personal',
                  'is_default': true,
                  'model': 'gpt-5',
                  'description': 'Primary profile',
                },
                {
                  'name': 'work',
                  'is_default': false,
                  'model': 'claude-opus',
                  'description': 'Work agent',
                },
              ],
            }),
          );
        } else if (request.method == 'GET' &&
            path == '/dash/api/profiles/active') {
          request.response.write(
            jsonEncode({'active': 'default', 'current': 'default'}),
          );
        } else if (request.method == 'GET' && path == '/dash/api/sessions') {
          final p = query['profile'] ?? 'default';
          request.response.write(
            jsonEncode({
              'sessions': [
                {
                  'id': 'sess-$p',
                  'title': 'Chat in $p',
                  'model': 'model-$p',
                  'source': 'web',
                  'message_count': 2,
                  'started_at': 1700000000,
                },
              ],
              'total': 1,
            }),
          );
        } else if (request.method == 'GET' &&
            path.startsWith('/dash/api/sessions/') &&
            path.endsWith('/messages')) {
          final p = query['profile'] ?? 'default';
          request.response.write(
            jsonEncode({
              'messages': [
                {'role': 'assistant', 'content': 'hello from $p'},
              ],
            }),
          );
        } else if (request.method == 'GET' && path == '/dash/api/model/info') {
          final p = query['profile'] ?? 'default';
          request.response.write(
            jsonEncode({'provider': 'openai', 'model': 'model-$p'}),
          );
        } else {
          request.response.statusCode = 404;
          request.response.write(jsonEncode({'detail': 'Not Found'}));
        }
        await request.response.close();
      });

      SharedPreferences.setMockInitialValues({});
      final prefs = await SharedPreferences.getInstance();
      final credStore = _MemoryCredentialStore();
      final manager = ConnectionManager(
        prefs,
        credentialStore: credStore,
        nativePushSupported: false,
      );

      final origin = 'http://127.0.0.1:${server.port}/dash';
      final initial = await manager.saveSingleLoginConnection(
        url: GatewayUrl.parse(origin),
        signInMethod: 'token',
        label: 'Home Server',
        deploymentToken: 'deploy-secret-token',
        customHeaders: const {'X-Custom-Wire': 'keep-me'},
      );
      expect(initial.gatewayProfile, isNull);
      expect(supportsServerProfileSwitching(initial), isTrue);

      // 1. Discover profiles via authenticated production DashboardClient.
      final discoveryClient = DashboardClient.fromConnection(initial);
      try {
        final dir = await fetchServerProfiles(discoveryClient);
        expect(dir.profiles.map((p) => p.name).toList(), ['default', 'work']);
        expect(dir.profiles.first.title, 'Personal (default)');
        expect(dir.serverCurrentProfile, 'default');
      } finally {
        discoveryClient.close();
      }
      expect(postActiveCalls, 0);

      // 2. Switch profile on the SAME saved connection (no duplicates, secrets preserved).
      final switched = await manager.setGatewayProfile(
        initial.id,
        'work',
        current: initial,
      );
      expect(switched, isNotNull);
      expect(switched!.id, initial.id);
      expect(switched.gatewayProfile, 'work');
      expect(switched.desktopGatewayUrl, initial.desktopGatewayUrl);
      expect(switched.dashboardPrefix, initial.dashboardPrefix);
      expect(switched.deploymentToken, 'deploy-secret-token');
      expect(switched.customHeaders, {'X-Custom-Wire': 'keep-me'});

      // Reload from persistence with cold manager to verify relaunch persistence.
      final coldManager = ConnectionManager(
        prefs,
        credentialStore: credStore,
        nativePushSupported: false,
      );
      final persistedList = await coldManager.loadConnectionsWithSecrets();
      expect(persistedList, hasLength(1));
      expect(persistedList.single.id, initial.id);
      expect(persistedList.single.gatewayProfile, 'work');
      expect(persistedList.single.deploymentToken, 'deploy-secret-token');
      expect(persistedList.single.customHeaders, {'X-Custom-Wire': 'keep-me'});

      // 3. Subsequent DashboardApiClient reads send ?profile=work.
      final workApi = DashboardApiClient.fromConnection(persistedList.single);
      try {
        final page = await workApi.getSessionsPage();
        expect(page.sessions.single.id, 'sess-work');
        final msgs = await workApi.getMessages('sess-work');
        expect(msgs.single['content'], 'hello from work');
        final modelInfo = await workApi.getModelInfo();
        expect(modelInfo['model'], 'model-work');
      } finally {
        workApi.close();
      }

      // 4. Outgoing WebSocket chat sends profile: "work".
      final wsClient = WsClient(
        DesktopGatewayClient.normalizedGatewayBaseUrl(persistedList.single),
        token: persistedList.single.deploymentToken,
        profile: persistedList.single.gatewayProfile,
        customHeaders: persistedList.single.customHeaders,
      );
      try {
        await wsClient.connect();
        await wsClient.waitForGatewayReady();
        final created = await wsClient.send('session.create', {
          'source': 'mobile',
        });
        expect((created['result'] as Map)['session_id'], 'rt-work');
        await wsClient.send('prompt', {
          'session_id': 'rt-work',
          'text': 'hi work',
        });
      } finally {
        wsClient.close();
      }
      final createCall = seenRpc.firstWhere(
        (m) => m['method'] == 'session.create',
      );
      expect((createCall['params'] as Map)['profile'], 'work');
      final promptCall = seenRpc.firstWhere((m) => m['method'] == 'prompt');
      expect((promptCall['params'] as Map)['profile'], 'work');

      // 5. Switch back to Server default (null): omits profile query param.
      final backToDefault = await manager.setGatewayProfile(
        initial.id,
        null,
        current: persistedList.single,
      );
      expect(backToDefault!.gatewayProfile, isNull);
      final defaultApi = DashboardApiClient.fromConnection(backToDefault);
      try {
        final page = await defaultApi.getSessionsPage();
        expect(page.sessions.single.id, 'sess-default');
      } finally {
        defaultApi.close();
      }
      expect(
        seenHttp.where((entry) => entry.startsWith('GET /dash/api/sessions?')),
        containsAll([contains('profile=work'), isNot(contains('profile='))]),
      );
      expect(postActiveCalls, 0);
    },
  );

  test(
    'profile discovery preserves real mTLS identity, prefix, and fails closed on unsupported/malformed/auth responses',
    () async {
      var mode = 'ok';
      final fixture = MutualTlsFixture();
      await fixture.start((request) async {
        expect(request.uri.path, startsWith('/mtls-dash/'));
        if (request.uri.path == '/mtls-dash/api/profiles') {
          switch (mode) {
            case 'ok':
              fixture.json(request, {
                'profiles': [
                  {'name': 'alpha'},
                  {'name': 'beta'},
                ],
              });
            case 'unsupported':
              request.response.statusCode = 404;
              fixture.json(request, {'detail': 'Not Found'});
            case 'auth':
              request.response.statusCode = 403;
              fixture.json(request, {'detail': 'Forbidden'});
            case 'malformed-shape':
              fixture.json(request, {'profiles': 'not-a-list'});
            case 'malformed-name':
              fixture.json(request, {
                'profiles': [
                  {'name': '../escape'},
                ],
              });
            case 'malformed-empty':
              fixture.json(request, {'profiles': []});
            case 'network':
              request.response.statusCode = 502;
              fixture.json(request, {'detail': 'Bad Gateway'});
          }
        } else if (request.uri.path == '/mtls-dash/api/profiles/active') {
          // Even when /api/profiles/active fails, discovery must still succeed.
          request.response.statusCode = 500;
          fixture.json(request, {'detail': 'transient active failure'});
        } else {
          request.response.statusCode = 404;
        }
        await request.response.close();
      });
      addTearDown(fixture.close);

      await withLoopbackTrust(() async {
        final conn = SavedConnection(
          id: 'mtls-conn',
          label: 'mTLS Gateway',
          host: 'wrong.invalid',
          port: 8642,
          apiKey: '',
          useHttps: true,
          singleLogin: true,
          signInMethod: 'none',
          desktopGatewayUrl: '${fixture.origin}/mtls-dash',
          dashboardPrefix: '/mtls-dash',
          dashboardProxied: true,
          clientCertificate: loopbackIdentity,
        );
        final client = DashboardClient.fromConnection(conn);
        try {
          mode = 'ok';
          final ok = await fetchServerProfiles(client);
          expect(ok.profiles.map((p) => p.name).toList(), ['alpha', 'beta']);
          expect(ok.serverCurrentProfile, isNull);

          mode = 'unsupported';
          await expectLater(
            fetchServerProfiles(client),
            throwsA(
              isA<ServerProfileLoadException>().having(
                (e) => e.kind,
                'kind',
                ServerProfileLoadFailureKind.unsupported,
              ),
            ),
          );

          mode = 'auth';
          await expectLater(
            fetchServerProfiles(client),
            throwsA(
              isA<ServerProfileLoadException>().having(
                (e) => e.kind,
                'kind',
                ServerProfileLoadFailureKind.auth,
              ),
            ),
          );

          for (final bad in [
            'malformed-shape',
            'malformed-name',
            'malformed-empty',
          ]) {
            mode = bad;
            await expectLater(
              fetchServerProfiles(client),
              throwsA(
                isA<ServerProfileLoadException>().having(
                  (e) => e.kind,
                  'kind',
                  ServerProfileLoadFailureKind.malformed,
                ),
              ),
            );
          }

          mode = 'network';
          await expectLater(
            fetchServerProfiles(client),
            throwsA(
              isA<ServerProfileLoadException>().having(
                (e) => e.kind,
                'kind',
                ServerProfileLoadFailureKind.network,
              ),
            ),
          );
        } finally {
          client.close();
        }
      });

      expect(fixture.anonymousRequests, 0);
    },
  );
}
