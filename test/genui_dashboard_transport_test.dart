import 'dart:async';
import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:hermes_android/core/services/connection_manager.dart';
import 'package:http/http.dart' as http;

class _Client extends http.BaseClient {
  _Client(this.handler);
  final Future<http.StreamedResponse> Function(http.BaseRequest) handler;

  @override
  Future<http.StreamedResponse> send(http.BaseRequest request) =>
      handler(request);
}

http.StreamedResponse _reply(String body, [int status = 200]) =>
    http.StreamedResponse(Stream.value(utf8.encode(body)), status);

void main() {
  test('reads the fixed plugin route with selected dashboard credentials', () async {
    final requests = <http.BaseRequest>[];
    final dashboard = DashboardClient.fromConnection(
      SavedConnection(
        id: 'fixture',
        label: 'Fixture',
        host: 'api.example',
        port: 8642,
        apiKey: 'api-only-key',
        desktopGatewayUrl: 'https://dashboard.example:9443/prefix',
        gatewayProfile: 'work',
        deploymentToken: 'fixture-token',
        customHeaders: const {'X-Access': 'fixture-access'},
      ),
      httpClient: _Client((request) async {
        requests.add(request);
        return _reply('{"blocks":[{"type":"callout"}],"version":2}');
      }),
    );
    addTearDown(dashboard.close);
    final board = await dashboard.readGenUiBoard('7f3a09bc', check: () {});
    expect(board, {
      'blocks': [
        {'type': 'callout'},
      ],
      'version': 2,
    });
    final request = requests.single;
    expect(request.method, 'GET');
    expect(request.url.toString(),
        'https://dashboard.example:9443/prefix/api/plugins/hermes-genui/blocks/7f3a09bc?profile=work');
    expect(request.followRedirects, isFalse);
    expect(request.headers['x-hermes-session-token'], 'fixture-token');
    expect(request.headers['x-access'], 'fixture-access');
    expect(request.headers['authorization'], isNull);
  });

  test('omits profile for the serving default and accepts an empty board', () async {
    final dashboard = DashboardClient(
      host: 'fixture.test',
      proxied: true,
      httpClient: _Client((request) async {
        expect(request.url.query, isEmpty);
        return _reply('{"blocks":[]}');
      }),
    );
    addTearDown(dashboard.close);
    expect(await dashboard.readGenUiBoard('00000000', check: () {}), {
      'blocks': [],
    });
  });

  test('invalid IDs never authenticate or dispatch', () async {
    final dashboard = DashboardClient(
      host: 'fixture.test',
      httpClient: _Client((_) async => throw StateError('unexpected network')),
    );
    addTearDown(dashboard.close);
    for (final id in [
      '',
      '7f3a09b',
      '7f3a09bcc',
      '7F3A09BC',
      '7f3a09bg',
      '../abcde',
      '7f3a09b\n',
      '7f3a09bc?x',
      '%2f00000',
    ]) {
      await expectLater(
        dashboard.readGenUiBoard(id, check: () {}),
        throwsFormatException,
      );
    }
  });

  test('password authentication is fenced and 401 is not replayed', () async {
    var calls = 0;
    final dashboard = DashboardClient(
      host: 'fixture.test',
      username: 'fixture',
      password: 'fixture-password',
      httpClient: _Client((request) async {
        calls++;
        if (request.url.path == '/auth/password-login') {
          return http.StreamedResponse(
            Stream.value(utf8.encode('{}')),
            200,
            headers: {'set-cookie': 'hermes_session_at=fixture; HttpOnly'},
          );
        }
        expect(request.headers['cookie'], 'hermes_session_at=fixture');
        return _reply('sensitive server error', 401);
      }),
    );
    addTearDown(dashboard.close);
    await expectLater(
      dashboard.readGenUiBoard('7f3a09bc', check: () {}),
      throwsA(isA<DashboardHttpException>().having((e) => e.statusCode, 'status', 401)),
    );
    expect(calls, 2);
  });

  test('stale request is stopped after authentication before dispatch', () async {
    var stale = false;
    var calls = 0;
    final dashboard = DashboardClient(
      host: 'fixture.test',
      username: 'fixture',
      password: 'fixture-password',
      httpClient: _Client((request) async {
        calls++;
        stale = true;
        return http.StreamedResponse(
          Stream.value(utf8.encode('{}')),
          200,
          headers: {'set-cookie': 'hermes_session_at=fixture; HttpOnly'},
        );
      }),
    );
    addTearDown(dashboard.close);
    await expectLater(
      dashboard.readGenUiBoard('7f3a09bc', check: () {
        if (stale) throw StateError('stale');
      }),
      throwsStateError,
    );
    expect(calls, 1);
  });

  test('redirect and empty error body fail without a second request', () async {
    var calls = 0;
    final dashboard = DashboardClient(
      host: 'fixture.test',
      proxied: true,
      httpClient: _Client((request) async {
        calls++;
        return http.StreamedResponse(
          const Stream.empty(),
          302,
          headers: {'location': 'https://other.example/steal'},
        );
      }),
    );
    addTearDown(dashboard.close);
    await expectLater(
      dashboard.readGenUiBoard('7f3a09bc', check: () {}),
      throwsA(isA<DashboardHttpException>().having((e) => e.statusCode, 'status', 302)),
    );
    expect(calls, 1);
  });

  test('rejects declared or streamed oversized bodies and cancels', () async {
    for (final declared in [true, false]) {
      var cancelled = false;
      var chunks = 0;
      Stream<List<int>> body() async* {
        try {
          while (true) {
            chunks++;
            yield List.filled(1024 * 1024, 32);
          }
        } finally {
          cancelled = true;
        }
      }

      final dashboard = DashboardClient(
        host: 'fixture.test',
        proxied: true,
        httpClient: _Client((_) async => http.StreamedResponse(
          body(),
          200,
          contentLength: declared ? genUiBoardResponseLimit + 1 : null,
        )),
      );
      await expectLater(
        dashboard.readGenUiBoard('7f3a09bc', check: () {}),
        throwsFormatException,
      );
      if (!declared) {
        expect(cancelled, isTrue);
        expect(chunks, 3);
      } else {
        expect(chunks, 0);
      }
      dashboard.close();
    }
  });

  test('exact byte budget succeeds; malformed replies are rejected', () async {
    final valid = '{"blocks":[],"padding":"${'x' * (genUiBoardResponseLimit - 26)}"}';
    expect(utf8.encode(valid), hasLength(genUiBoardResponseLimit));
    for (final body in [valid, '{}', '{"blocks":null}', '[]', '{bad']) {
      final dashboard = DashboardClient(
        host: 'fixture.test',
        proxied: true,
        httpClient: _Client((_) async => _reply(body)),
      );
      if (body == valid) {
        expect((await dashboard.readGenUiBoard('7f3a09bc', check: () {}))['blocks'], isEmpty);
      } else {
        await expectLater(
          dashboard.readGenUiBoard('7f3a09bc', check: () {}),
          throwsFormatException,
        );
      }
      dashboard.close();
    }
  });

  test('stale during streaming cancels the response', () async {
    var stale = false;
    var cancelled = false;
    Stream<List<int>> body() async* {
      try {
        yield utf8.encode('{"blocks":');
        stale = true;
        yield utf8.encode('[]}');
      } finally {
        cancelled = true;
      }
    }
    final dashboard = DashboardClient(
      host: 'fixture.test',
      proxied: true,
      httpClient: _Client((_) async => http.StreamedResponse(body(), 200)),
    );
    addTearDown(dashboard.close);
    await expectLater(
      dashboard.readGenUiBoard('7f3a09bc', check: () {
        if (stale) throw StateError('stale');
      }),
      throwsStateError,
    );
    expect(cancelled, isTrue);
  });

  test('explicit markdown read uses the same fixed origin and auth', () async {
    final requests = <http.BaseRequest>[];
    final dashboard = DashboardClient(
      host: 'fixture.test',
      port: 443,
      useHttps: true,
      pathPrefix: '/dashboard',
      gatewayProfile: 'work',
      deploymentToken: 'fixture-token',
      httpClient: _Client((request) async {
        requests.add(request);
        return _reply('{"markdown":"# Board\\nText"}');
      }),
    );
    addTearDown(dashboard.close);
    expect(
      await dashboard.readGenUiBoardMarkdown('7f3a09bc', check: () {}),
      '# Board\nText',
    );
    final request = requests.single;
    expect(request.method, 'GET');
    expect(request.url.toString(),
        'https://fixture.test/dashboard/api/plugins/hermes-genui/blocks/7f3a09bc/markdown?profile=work');
    expect(request.followRedirects, isFalse);
    expect(request.headers['x-hermes-session-token'], 'fixture-token');
  });

  test('markdown rejects invalid IDs and preserves 404 without replay', () async {
    var calls = 0;
    final dashboard = DashboardClient(
      host: 'fixture.test',
      proxied: true,
      httpClient: _Client((_) async {
        calls++;
        return _reply('sensitive error', 404);
      }),
    );
    addTearDown(dashboard.close);
    await expectLater(
      dashboard.readGenUiBoardMarkdown('../badid', check: () {}),
      throwsFormatException,
    );
    expect(calls, 0);
    await expectLater(
      dashboard.readGenUiBoardMarkdown('7f3a09bc', check: () {}),
      throwsA(isA<DashboardHttpException>().having((e) => e.statusCode, 'status', 404)),
    );
    expect(calls, 1);
  });

  test('markdown rejects oversized and malformed responses', () async {
    for (final body in ['{}', '{"markdown":null}', '{"markdown":[]}', '[]', '{bad']) {
      final dashboard = DashboardClient(
        host: 'fixture.test',
        proxied: true,
        httpClient: _Client((_) async => _reply(body)),
      );
      await expectLater(
        dashboard.readGenUiBoardMarkdown('7f3a09bc', check: () {}),
        throwsFormatException,
      );
      dashboard.close();
    }
    final dashboard = DashboardClient(
      host: 'fixture.test',
      proxied: true,
      httpClient: _Client((_) async => http.StreamedResponse(
        Stream.value(List.filled(genUiBoardResponseLimit + 1, 32)),
        200,
      )),
    );
    addTearDown(dashboard.close);
    await expectLater(
      dashboard.readGenUiBoardMarkdown('7f3a09bc', check: () {}),
      throwsFormatException,
    );
  });
}
