import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:hermes_android/core/services/chat_pins.dart';
import 'package:hermes_android/core/services/connection_manager.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';

const _now = 1750000000.0;

Session _session(
  String id,
  String title, {
  double activity = _now,
  bool pinned = false,
  String? root,
}) => Session(
  id: id,
  title: title,
  model: 'test',
  source: 'gateway',
  messageCount: 1,
  isActive: false,
  preview: '',
  startedAt: activity,
  lastActive: activity,
  pinned: pinned,
  lineageRootId: root,
);

http.Response _json(Object body, [int status = 200]) => http.Response(
  jsonEncode(body),
  status,
  headers: const {'content-type': 'application/json'},
);

ApiClient _api(Future<http.Response> Function(http.Request) handler) {
  final client = MockClient(handler);
  addTearDown(client.close);
  return ApiClient(
    baseUrl: 'https://gateway.example',
    apiKey: 'test-key',
    httpClient: client,
  );
}

void main() {
  group('ApiClient.setSessionPinned', () {
    for (final pinned in [true, false]) {
      test(
        'PATCHes only `pinned`=$pinned and verifies the read-back',
        () async {
          final requests = <String>[];
          final api = _api((request) async {
            requests.add(
              '${request.method} ${request.url.path} ${request.body}',
            );
            return _json({
              'session': {'id': 'chat/1', 'pinned': pinned},
            });
          });
          expect(
            await api.setSessionPinned(sessionId: 'chat/1', pinned: pinned),
            pinned,
          );
          expect(requests, [
            'PATCH /api/sessions/chat%2F1 ${jsonEncode({'pinned': pinned})}',
            'GET /api/sessions/chat%2F1 ',
          ]);
        },
      );
    }

    test('a mismatched acknowledgement or read-back is not success', () async {
      for (final mismatch in ['patch', 'read']) {
        final api = _api((request) async {
          final stale = (mismatch == 'patch') == (request.method == 'PATCH');
          return _json({
            'session': {'id': 'chat', 'pinned': !stale},
          });
        });
        await expectLater(
          api.setSessionPinned(sessionId: 'chat', pinned: true),
          throwsFormatException,
          reason: mismatch,
        );
      }
      final wrongId = _api(
        (_) async => _json({
          'session': {'id': 'other', 'pinned': true},
        }),
      );
      await expectLater(
        wrongId.setSessionPinned(sessionId: 'chat', pinned: true),
        throwsFormatException,
      );
    });

    test('maps the gateway error codes', () async {
      final old = _api(
        (_) async => _json({
          'error': {'code': 'unsupported_session_field'},
        }, 400),
      );
      await expectLater(
        old.setSessionPinned(sessionId: 'chat', pinned: true),
        throwsA(isA<SyncedPinsUnsupportedException>()),
      );
      final gone = _api(
        (_) async => _json({
          'error': {'code': 'session_not_found'},
        }, 404),
      );
      await expectLater(
        gone.setSessionPinned(sessionId: 'chat', pinned: true),
        throwsA(isA<SessionNotFoundException>()),
      );
      final bare = _api((_) async => http.Response('Not Found', 404));
      await expectLater(
        bare.setSessionPinned(sessionId: 'chat', pinned: true),
        throwsA(isNot(isA<SessionNotFoundException>())),
      );
    });

    test('archiving a pinned chat clears its pin in the same PATCH', () async {
      final bodies = <String>[];
      final api = _api((request) async {
        if (request.method == 'PATCH') bodies.add(request.body);
        return _json({
          'session': {'id': 'chat', 'archived': true, 'pinned': false},
        });
      });
      expect(
        await api.setSessionArchived(
          sessionId: 'chat',
          archived: true,
          clearPin: true,
        ),
        isTrue,
      );
      expect(
        await api.setSessionArchived(sessionId: 'chat', archived: true),
        isTrue,
      );
      expect(bodies, [
        jsonEncode({'archived': true, 'pinned': false}),
        jsonEncode({'archived': true}),
      ]);
    });
  });

  test('archiving clears a pin the caller did not know about', () async {
    final row = <String, dynamic>{
      'id': 'chat',
      'archived': false,
      'pinned': true,
    };
    final requests = <String>[];
    final api = _api((request) async {
      requests.add('${request.method} ${request.body}'.trim());
      if (request.method == 'PATCH') {
        row.addAll(jsonDecode(request.body) as Map<String, dynamic>);
      }
      return _json({'session': row});
    });
    // The caller's row was stale (pinned on Desktop since it was read).
    expect(
      await api.setSessionArchived(sessionId: 'chat', archived: true),
      isTrue,
    );
    expect(row, {'id': 'chat', 'archived': true, 'pinned': false});
    expect(requests, [
      'PATCH {"archived":true}',
      'PATCH {"pinned":false}',
      'GET',
      'GET',
    ]);

    // A gateway without synced pins never receives the field.
    final old = <String, dynamic>{'id': 'chat', 'archived': false};
    final oldBodies = <String>[];
    final oldApi = _api((request) async {
      if (request.method == 'PATCH') {
        oldBodies.add(request.body);
        old.addAll(jsonDecode(request.body) as Map<String, dynamic>);
      }
      return _json({'session': old});
    });
    expect(
      await oldApi.setSessionArchived(sessionId: 'chat', archived: true),
      isTrue,
    );
    expect(oldBodies, [
      jsonEncode({'archived': true}),
    ]);
  });

  test('only payloads that report pinned make the pin state known', () {
    final base = <String, dynamic>{
      'id': 'chat',
      'title': 'Chat',
      'started_at': _now,
    };
    final unknown = Session.fromJson(base);
    expect(unknown.pinKnown, isFalse);
    expect(Session.fromJson({...base, 'pinned': false}).pinKnown, isTrue);
    expect(unknown.withTitle('Renamed').pinKnown, isFalse);
    expect(unknown.withArchived(true).pinKnown, isFalse);
    expect(unknown.withPinned(false).pinKnown, isTrue);
    expect(ConfirmedChatPins().apply(unknown, 0).pinKnown, isFalse);
    final pins = ConfirmedChatPins()..record(unknown, false, 1);
    expect(pins.apply(unknown, 0).pinKnown, isTrue);
  });

  group('ConfirmedChatPins', () {
    test('overrides only reads that began before the confirmed write', () {
      final pins = ConfirmedChatPins();
      final row = _session('tip', 'Chat', root: 'root');
      pins.record(_session('root', 'Chat'), true, 2);
      expect(pins.apply(row, 1).pinned, isTrue, reason: 'stale read');
      expect(pins.apply(row, 2).pinned, isFalse, reason: 'fresh read wins');
      pins.record(row, false, 3);
      expect(pins.apply(row.withPinned(true), 1).pinned, isFalse);
      expect(pins.apply(_session('other', 'Other'), 0).pinned, isFalse);
    });

    test('orders pinned chats first without reordering each group', () {
      expect(
        orderPinnedChatsFirst([
          _session('a', 'a'),
          _session('b', 'b', pinned: true),
          _session('c', 'c'),
          _session('d', 'd', pinned: true),
        ]).map((row) => row.id),
        ['b', 'd', 'a', 'c'],
      );
    });
  });
}
