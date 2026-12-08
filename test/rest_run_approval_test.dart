import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:hermes_android/core/models/gateway_approval.dart';
import 'package:hermes_android/core/services/connection_manager.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';

http.Response _json(Object value, [int status = 200]) =>
    http.Response(jsonEncode(value), status);

Map<String, Object> _prompt(String id, Object generation) => {
  'kind': 'approval',
  'prompt_id': id,
  'execution_generation': generation,
};

void main() {
  test('canonical event preserves exact prompt and typed generation', () {
    final prompt = GatewayApprovalRequest.fromEventData({
      ..._prompt(' prompt:exact ', 7),
      'request_id': 'wrong',
      'server_request_id': 'also-wrong',
      'run_id': 'run',
    });
    expect(prompt.requestId, ' prompt:exact ');
    expect(prompt.executionGeneration, 7);
    expect(prompt.canonicalControl, isTrue);
  });

  for (final malformedId in <Object?>[
    null,
    7,
    true,
    <String>[],
    <String, Object>{},
  ]) {
    test('malformed canonical prompt ID $malformedId fails closed', () async {
      final prompt = GatewayApprovalRequest.fromEventData({
        'prompt_id': malformedId,
        'request_id': 'unrelated-legacy-id',
        'execution_generation': 7,
      });
      expect(prompt.requestId, isNull);
      expect(prompt.canonicalControl, isTrue);
      var requests = 0;
      final client = ApiClient(
        baseUrl: 'https://fixture.invalid',
        apiKey: 'fixture',
        httpClient: MockClient((_) async {
          requests++;
          return _json({});
        }),
      );
      await expectLater(
        client.respondToRunApproval(
          runId: 'run',
          choice: 'once',
          requestId: prompt.requestId,
          executionGeneration: prompt.executionGeneration,
          canonicalControl: prompt.canonicalControl,
        ),
        throwsStateError,
      );
      expect(requests, 0);
      client.close();
    });
  }

  for (final choice in ['once', 'session', 'always', 'deny']) {
    test(
      'captured canonical generation sends exactly one $choice response',
      () async {
        final requests = <http.Request>[];
        final client = ApiClient(
          baseUrl: 'https://fixture.invalid',
          apiKey: 'fixture',
          pathPrefix: '/p/selected',
          httpClient: MockClient((r) async {
            requests.add(r);
            return _json({
              'run_id': 'run',
              'prompt_id': ' prompt ',
              'status': 'resolved',
            });
          }),
        );
        await client.respondToRunApproval(
          runId: 'run',
          choice: choice,
          requestId: ' prompt ',
          executionGeneration: 7,
        );
        expect(requests, hasLength(1));
        expect(requests.single.url.path, '/p/selected/v1/runs/run/approval');
        expect(requests.single.headers['authorization'], 'Bearer fixture');
        expect(jsonDecode(requests.single.body), {
          'request_id': ' prompt ',
          'execution_generation': 7,
          'choice': choice,
        });
        client.close();
      },
    );
  }

  test(
    'lookup selects only exact approval, not first prompt or clarify',
    () async {
      final methods = <String>[];
      final client = ApiClient(
        baseUrl: 'http://fixture.invalid',
        apiKey: 'fixture',
        httpClient: MockClient((r) async {
          methods.add(r.method);
          if (r.method == 'GET') {
            return _json({
              'execution_generation': 9,
              'pending_controls': [
                _prompt('other', 9),
                {..._prompt('wanted', 9), 'kind': 'clarify'},
                _prompt('wanted', 9),
              ],
            });
          }
          expect(jsonDecode(r.body), {
            'request_id': 'wanted',
            'execution_generation': 9,
            'choice': 'once',
          });
          return _json({
            'run_id': 'run',
            'prompt_id': 'wanted',
            'status': 'resolved',
          });
        }),
      );
      await client.respondToRunApproval(
        runId: 'run',
        requestId: 'wanted',
        choice: 'once',
      );
      expect(methods, ['GET', 'POST']);
      client.close();
    },
  );

  for (final scenario in [
    'missing',
    'identityless',
    'duplicate',
    'malformed',
    'mismatch',
    'revoked',
    'read-failure',
  ]) {
    test('$scenario lookup fails closed without POST', () async {
      var current = true;
      var posts = 0;
      final client = ApiClient(
        baseUrl: 'http://fixture.invalid',
        apiKey: 'fixture',
        httpClient: MockClient((r) async {
          if (r.method == 'POST') posts++;
          if (scenario == 'revoked') current = false;
          if (scenario == 'read-failure') return _json({}, 503);
          return _json({
            'execution_generation': 9,
            'pending_controls': [
              if (scenario != 'missing')
                _prompt(
                  'wanted',
                  scenario == 'malformed'
                      ? '9'
                      : scenario == 'mismatch'
                      ? 8
                      : 9,
                ),
              if (scenario == 'duplicate') _prompt('wanted', 9),
            ],
          });
        }),
      );
      await expectLater(
        client.respondToRunApproval(
          runId: 'run',
          choice: 'once',
          requestId: scenario == 'identityless' ? null : 'wanted',
          isCurrent: () => current,
        ),
        throwsA(anything),
      );
      expect(posts, 0);
      client.close();
    });
  }

  for (final failure in [
    'stale_generation',
    'approval_not_pending',
    'invalid_params',
    'lost-ack',
    'bad-ack',
  ]) {
    test('$failure never refreshes generation or resends', () async {
      final requests = <http.Request>[];
      final client = ApiClient(
        baseUrl: 'http://fixture.invalid',
        apiKey: 'fixture',
        httpClient: MockClient((r) async {
          requests.add(r);
          if (failure == 'lost-ack') {
            throw http.ClientException('connection lost');
          }
          if (failure == 'bad-ack') {
            return _json({
              'run_id': 'run',
              'prompt_id': 'successor',
              'status': 'resolved',
            });
          }
          return _json({
            'error': {'code': failure},
          }, failure == 'invalid_params' ? 400 : 409);
        }),
      );
      await expectLater(
        client.respondToRunApproval(
          runId: 'run',
          requestId: 'wanted',
          choice: 'once',
          executionGeneration: 7,
        ),
        throwsA(
          failure == 'stale_generation' || failure == 'approval_not_pending'
              ? isA<StateError>().having(
                  (e) => e.message,
                  'message',
                  'This approval is no longer pending.',
                )
              : anything,
        ),
      );
      expect(requests, hasLength(1));
      expect(jsonDecode(requests.single.body)['execution_generation'], 7);
      client.close();
    });
  }

  for (final id in <String?>['legacy-prompt', null]) {
    test('legacy projection retains original body for $id', () async {
      final requests = <http.Request>[];
      final client = ApiClient(
        baseUrl: 'http://fixture.invalid',
        apiKey: 'fixture',
        httpClient: MockClient((r) async {
          requests.add(r);
          return r.method == 'GET'
              ? _json({
                  'object': 'hermes.run',
                  'status': 'waiting_for_approval',
                })
              : _json({'object': 'hermes.run.approval_response'});
        }),
      );
      await client.respondToRunApproval(
        runId: 'run',
        requestId: id,
        choice: 'deny',
      );
      expect(requests.map((r) => r.method), ['GET', 'POST']);
      expect(jsonDecode(requests.last.body), {
        'choice': 'deny',
        'request_id': ?id,
      });
      client.close();
    });
  }

  test('malformed event generation cannot downgrade to legacy', () async {
    var requests = 0;
    final client = ApiClient(
      baseUrl: 'http://fixture.invalid',
      apiKey: 'fixture',
      httpClient: MockClient((_) async {
        requests++;
        return _json({});
      }),
    );
    await expectLater(
      client.respondToRunApproval(
        runId: 'run',
        requestId: 'wanted',
        choice: 'once',
        executionGeneration: '7',
      ),
      throwsFormatException,
    );
    expect(requests, 0);
    client.close();
  });
}
