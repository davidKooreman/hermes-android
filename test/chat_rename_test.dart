import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:hermes_android/core/services/connection_manager.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:shared_preferences/shared_preferences.dart';

const _session = Session(
  id: 'listed-tip',
  title: 'Original title',
  model: 'test-model',
  source: 'api_server',
  messageCount: 2,
  isActive: false,
  preview: 'Keep this preview',
  startedAt: 10,
  endedAt: 20,
  lastActive: 19,
  pinned: true,
  lineageRootId: 'root',
  archived: true,
);

ApiClient _client(Future<http.Response> Function(http.Request) handler) =>
    ApiClient(
      baseUrl: 'https://fixture:8642',
      pathPrefix: '/profile/mobile',
      apiKey: 'test-key',
      httpClient: MockClient(handler),
    );

http.Response _saved(String id, String title) => http.Response(
  jsonEncode({
    'object': 'hermes.session',
    'session': {'id': id, 'title': title},
  }),
  200,
  headers: {'content-type': 'application/json'},
);

void main() {
  setUp(() => SharedPreferences.setMockInitialValues({'verbose_mode': false}));

  test('withTitle changes only the title, retaining all session metadata', () {
    final renamed = _session.withTitle('New title');
    expect(renamed.title, 'New title');
    expect(renamed.id, _session.id);
    expect(renamed.model, _session.model);
    expect(renamed.source, _session.source);
    expect(renamed.messageCount, _session.messageCount);
    expect(renamed.isActive, _session.isActive);
    expect(renamed.preview, _session.preview);
    expect(renamed.startedAt, _session.startedAt);
    expect(renamed.endedAt, _session.endedAt);
    expect(renamed.lastActive, _session.lastActive);
    expect(renamed.pinned, _session.pinned);
    expect(renamed.lineageRootId, _session.lineageRootId);
    expect(renamed.archived, _session.archived);
    expect(renamed.isLocalDraft, _session.isLocalDraft);
  });

  test(
    'rename PATCH uses Bearer auth, prefix, encoded ID and title only',
    () async {
      final client = _client((request) async {
        expect(request.method, 'PATCH');
        expect(
          request.url.toString(),
          'https://fixture:8642/profile/mobile/api/sessions/chat%2F%23%20one',
        );
        expect(request.headers['authorization'], 'Bearer test-key');
        expect(jsonDecode(request.body), {'title': 'A new title'});
        return _saved('chat/# one', 'Server-normalised title');
      });
      addTearDown(client.close);
      expect(
        await client.renameSession(
          sessionId: 'chat/# one',
          title: '  A new title  ',
        ),
        'Server-normalised title',
      );
    },
  );

  test('rename rejects blank names before any request', () async {
    var requests = 0;
    final client = _client((_) async {
      requests++;
      return _saved('id', '');
    });
    addTearDown(client.close);
    await expectLater(
      client.renameSession(sessionId: 'id', title: '   '),
      throwsArgumentError,
    );
    expect(requests, 0);
  });

  for (final status in [400, 401, 404, 405, 500]) {
    test('rename surfaces HTTP $status without pretending it saved', () async {
      final client = _client(
        (_) async => http.Response('Rejected title', status),
      );
      addTearDown(client.close);
      await expectLater(
        client.renameSession(sessionId: 'id', title: 'Changed'),
        throwsA(
          predicate((error) => error.toString().contains('HTTP $status')),
        ),
      );
    });
  }

  for (final body in [
    '{}',
    '{"session":{"id":"other","title":"Wrong session"}}',
    '{"session":{"id":"id"}}',
  ]) {
    test('rename rejects an invalid acknowledgement: $body', () async {
      final client = _client((_) async => http.Response(body, 200));
      addTearDown(client.close);
      await expectLater(
        client.renameSession(sessionId: 'id', title: 'Changed'),
        throwsFormatException,
      );
    });
  }
}
