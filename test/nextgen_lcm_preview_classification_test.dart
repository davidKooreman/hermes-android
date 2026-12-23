// 5.5.6: LCM summary envelopes in NextGen history. Complete envelopes with
// trailing blank lines are recognised without rewriting the body; a preview
// cut inside an envelope stays prose until the exact full row validates it;
// the envelope split never overrides public projections, explicit kinds or
// unwitnessed human rows, and a split user tail keeps its durable identity.
// All bodies are synthetic.
import 'dart:async';
import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:hermes_android/core/models/background_report.dart';
import 'package:hermes_android/core/models/legacy_lcm_summary.dart';
import 'package:hermes_android/core/services/connection_manager.dart';
import 'package:hermes_android/nextgen/data/chat_controller.dart';
import 'package:hermes_android/nextgen/data/nextgen_gateway.dart';
import 'package:http/http.dart' as http;

SavedConnection _conn() => SavedConnection(
  id: 'c1',
  label: 'Home',
  host: '10.0.0.5',
  port: 9119,
  apiKey: '',
  desktopGatewayUrl: 'http://10.0.0.5:9119',
  singleLogin: true,
  signInMethod: 'none',
);

class _Dashboard extends DashboardClient {
  _Dashboard(this.handler) : super(host: 'fixture.local');

  final Future<http.Response> Function(String endpoint) handler;
  final endpoints = <String>[];

  @override
  Future<http.Response> apiRequest(
    String method,
    String endpoint, {
    Object? body,
    Map<String, String>? queryParameters,
    Duration timeout = ApiClient.requestTimeout,
    bool retried = false,
    bool Function()? maySend,
  }) async {
    endpoints.add(endpoint);
    return handler(endpoint);
  }
}

http.Response _json(Object body, {int status = 200}) => http.Response(
  jsonEncode(body),
  status,
  headers: {'content-type': 'application/json; charset=utf-8'},
);

const _frame1 =
    '[Session Arc Summary (d1, node 51)]\n'
    'Synthetic arc context for the test.\n'
    '[Expand for details: synthetic-hint-51]';
const _frame2 =
    '[Session Arc Summary (d1, node 52)]\n'
    'Second synthetic frame with more context.\n'
    '[Expand for details: synthetic-hint-52]';
const _full = '$_frame1\n\n---\n\n$_frame2';
// Cut part-way through the second frame's prose, before its footer.
final _preview = _full.substring(0, _full.indexOf('more context')).trimRight();

NgChatController _chat(NextGenGateway gateway) =>
    NgChatController(gateway, sessionId: 's1');

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  group('LegacyLcmSummary recognition copy', () {
    test('trailing blank lines, CRLF and footer spaces still match', () {
      for (final text in [
        '$_full\n',
        '$_full\n\n',
        '$_full\r\n',
        '${_full.replaceAll('\n', '\r\n')}\r\n\r\n',
        '$_full  \n  ',
        _full.replaceFirst('synthetic-hint-51]', 'synthetic-hint-51]  '),
      ]) {
        expect(LegacyLcmSummary.matches(text), isTrue, reason: text);
        expect(LegacyLcmSummary.splitEnvelope(text), isNull);
        final row = {'role': 'assistant', 'content': text};
        // The original body is kept byte for byte.
        expect(BackgroundReport.fromMessage(row)!.body, same(text));
      }
    });

    test('human tails, quotes and fences stay prose', () {
      for (final text in [
        '$_full\nWhat does this mean?',
        '$_full\n\n---\n\nPlease continue.',
        '> ${_full.replaceAll('\n', '\n> ')}',
        '```\n$_full\n```',
        'Look:\n$_full',
      ]) {
        expect(LegacyLcmSummary.matches(text), isFalse, reason: text);
      }
    });

    test('a preview cut inside a frame is never classified', () {
      expect(LegacyLcmSummary.matches(_preview), isFalse);
      expect(LegacyLcmSummary.splitEnvelope(_preview), isNull);
      for (final role in ['user', 'assistant']) {
        expect(
          BackgroundReport.fromMessage({'role': role, 'content': _preview}),
          isNull,
        );
      }
    });
  });

  group('envelope split admission', () {
    test('shared predicate keeps BackgroundReport precedence', () {
      const witness = {'absorbed_message_uids': '["human-1"]'};
      expect(ngMaySplitLcmEnvelope({'role': 'assistant'}), isTrue);
      expect(ngMaySplitLcmEnvelope({'role': 'agent'}), isTrue);
      expect(ngMaySplitLcmEnvelope({'role': 'user'}), isFalse);
      expect(ngMaySplitLcmEnvelope({'role': 'user', ...witness}), isTrue);
      for (final veto in <Map<String, dynamic>>[
        {'display_content': null},
        {'display_content': 'Public text'},
        {'display_kind': 'steer'},
        {'display_kind': 'unknown'},
        {'display_kind': 'hidden'},
        {
          'display_metadata': {'model_only': true},
        },
      ]) {
        for (final role in ['assistant', 'user']) {
          expect(
            ngMaySplitLcmEnvelope({'role': role, ...witness, ...veto}),
            isFalse,
            reason: '$role $veto',
          );
        }
      }
      expect(ngMaySplitLcmEnvelope({'role': 'tool'}), isFalse);
      expect(
        BackgroundReport.admitsUnannotatedRecognition({'role': 'user'}),
        isTrue,
      );
      expect(
        BackgroundReport.admitsUnannotatedRecognition({
          'role': 'user',
          ...witness,
        }),
        isFalse,
      );
    });

    test('unwitnessed human row quoting an envelope stays one bubble', () {
      final gateway = NextGenGateway(_conn());
      final chat = _chat(gateway);
      addTearDown(gateway.dispose);
      addTearDown(chat.dispose);
      final text = '$_frame1\n\nCan you explain this summary?';
      chat.debugApplyHistory([
        {'id': 7, 'role': 'user', 'content': text},
      ]);
      expect(chat.items.whereType<NgSystemItem>(), isEmpty);
      expect(chat.items.whereType<NgUserItem>().single.text, text);
    });

    test('public projection is never split', () {
      final gateway = NextGenGateway(_conn());
      final chat = _chat(gateway);
      addTearDown(gateway.dispose);
      addTearDown(chat.dispose);
      chat.debugApplyHistory([
        {
          'id': 8,
          'role': 'assistant',
          'content': '$_frame1\n\nPrivate tail',
          'display_content': '$_frame1\n\nPublic tail',
        },
      ]);
      expect(chat.items.whereType<NgSystemItem>(), isEmpty);
    });

    test('merged user tail keeps row id and submission id', () {
      final gateway = NextGenGateway(_conn());
      final chat = _chat(gateway);
      addTearDown(gateway.dispose);
      addTearDown(chat.dispose);
      chat.debugApplyHistory([
        {
          'id': 9,
          'role': 'user',
          'content': '$_frame1\n\nThe human follow-up.',
          'absorbed_message_uids': '["human-1"]',
          'display_metadata': {'submission_id': 'sub-9'},
        },
      ]);
      final card = chat.items.whereType<NgSystemItem>().single;
      expect(card.kind, NgSystemKind.summary);
      expect(card.expanded, isFalse);
      final tail = chat.items.whereType<NgUserItem>().single;
      expect(tail.text, 'The human follow-up.');
      expect(tail.rowId, 9);
      expect(tail.submissionId, 'sub-9');
      expect(chat.items.indexOf(card), lessThan(chat.items.indexOf(tail)));
    });

    test('merged assistant tail still splits', () {
      final gateway = NextGenGateway(_conn());
      final chat = _chat(gateway);
      addTearDown(gateway.dispose);
      addTearDown(chat.dispose);
      chat.debugApplyHistory([
        {'role': 'assistant', 'content': '$_frame1\n\nThe real answer.'},
      ]);
      expect(chat.items.whereType<NgSystemItem>(), hasLength(1));
      expect(
        chat.items.whereType<NgAssistantItem>().single.text,
        'The real answer.',
      );
    });
  });

  group('automatic flagged-preview validation', () {
    Map<String, dynamic> row(int id, {String role = 'user'}) => {
      'id': id,
      'role': role,
      'content': _preview,
      'content_truncated': true,
    };

    testWidgets(
      'exact 20000-character flagged preview becomes a card without Show all and survives refresh',
      (tester) async {
        final full =
            '$_frame1\n\n---\n\n[Session Arc Summary (d1, node 52)]\n${'x' * 23000}\n[Expand for details: synthetic]';
        final preview = full.substring(0, 20000);
        final dash = _Dashboard(
          (_) async => _json({
            'session_id': 's1',
            'message': {'id': 40, 'role': 'user', 'content': full},
          }),
        );
        final gateway = NextGenGateway(_conn(), dashboard: dash);
        final chat = _chat(gateway);
        addTearDown(gateway.dispose);
        addTearDown(chat.dispose);
        final rows = [
          {
            'id': 40,
            'role': 'user',
            'content': preview,
            'content_truncated': true,
          },
        ];
        chat.debugApplyHistory(rows, resolveLcmPreviews: true);
        expect(chat.items.whereType<NgUserItem>(), hasLength(1));
        for (var i = 0; i < 4; i++) {
          await tester.pump();
        }
        final card = chat.items.whereType<NgSystemItem>().single;
        expect(card.kind, NgSystemKind.summary);
        expect(card.body, full);
        expect(card.expanded, isFalse);
        expect(chat.items.whereType<NgUserItem>(), isEmpty);
        card.expanded = true;
        chat.debugApplyHistory(rows, resolveLcmPreviews: true);
        for (var i = 0; i < 4; i++) {
          await tester.pump();
        }
        expect(chat.items.single, same(card));
        expect(card.expanded, isTrue);
        expect(dash.endpoints, ['sessions/s1/messages/40']);
      },
    );

    testWidgets(
      'at most two reads per page and concurrently; a refreshed history rejects held results',
      (tester) async {
        final holds = {
          for (var i = 40; i < 44; i++) i: Completer<http.Response>(),
        };
        final dash = _Dashboard(
          (endpoint) => holds[int.parse(endpoint.split('/').last)]!.future,
        );
        final gateway = NextGenGateway(_conn(), dashboard: dash);
        final chat = _chat(gateway);
        addTearDown(() {
          for (final h in holds.values) {
            if (!h.isCompleted) h.complete(_json({}, status: 404));
          }
          chat.dispose();
          gateway.dispose();
        });
        final rows = [for (var i = 40; i < 44; i++) row(i)];
        chat.debugApplyHistory(rows, resolveLcmPreviews: true);
        await tester.pump();
        expect(dash.endpoints, hasLength(2));
        chat.debugApplyHistory(rows, resolveLcmPreviews: true);
        await tester.pump();
        expect(dash.endpoints, hasLength(2));
        for (var i = 40; i < 42; i++) {
          holds[i]!.complete(
            _json({
              'session_id': 's1',
              'message': {'id': i, 'role': 'user', 'content': _full},
            }),
          );
        }
        for (var i = 0; i < 4; i++) {
          await tester.pump();
        }
        expect(chat.items.whereType<NgSystemItem>(), isEmpty);
        expect(chat.items.whereType<NgUserItem>(), hasLength(4));
        chat.debugApplyHistory(rows, resolveLcmPreviews: true);
        for (var i = 0; i < 4; i++) {
          await tester.pump();
        }
        expect(dash.endpoints, hasLength(4));
        expect(chat.items.whereType<NgSystemItem>(), hasLength(2));
      },
    );

    testWidgets(
      'human tail full result stays original preview and manual Show all remains available',
      (tester) async {
        final dash = _Dashboard(
          (_) async => _json({
            'session_id': 's1',
            'message': {
              'id': 40,
              'role': 'user',
              'content': '$_full\nThis is my actual question.',
            },
          }),
        );
        final gateway = NextGenGateway(_conn(), dashboard: dash);
        final chat = _chat(gateway);
        addTearDown(chat.dispose);
        addTearDown(gateway.dispose);
        chat.debugApplyHistory([row(40)], resolveLcmPreviews: true);
        for (var i = 0; i < 4; i++) {
          await tester.pump();
        }
        final human = chat.items.whereType<NgUserItem>().single;
        expect(human.text, _preview);
        expect(human.truncated, isTrue);
        expect(human.loadingFull, isFalse);
        expect(chat.items.whereType<NgSystemItem>(), isEmpty);
        expect(await chat.fetchFullUserMessage(human), isTrue);
        expect(human.text, endsWith('This is my actual question.'));
      },
    );

    testWidgets(
      'unflagged, projected and explicitly human rows never trigger auto reads',
      (tester) async {
        final dash = _Dashboard((_) async => _json({}, status: 500));
        final gateway = NextGenGateway(_conn(), dashboard: dash);
        final chat = _chat(gateway);
        addTearDown(chat.dispose);
        addTearDown(gateway.dispose);
        chat.debugApplyHistory([
          {...row(40), 'content_truncated': false},
          {...row(41), 'display_content': _preview},
          {...row(42), 'display_kind': 'steer'},
        ], resolveLcmPreviews: true);
        for (var i = 0; i < 4; i++) {
          await tester.pump();
        }
        expect(dash.endpoints, isEmpty);
        expect(chat.items.whereType<NgSystemItem>(), isEmpty);
        expect(chat.items.whereType<NgUserItem>(), hasLength(3));
      },
    );

    for (final status in [404, 500]) {
      testWidgets(
        'auto read HTTP $status keeps the preview and does not retry on refresh',
        (tester) async {
          final dash = _Dashboard(
            (_) async => _json({'detail': 'fixture'}, status: status),
          );
          final gateway = NextGenGateway(_conn(), dashboard: dash);
          final chat = _chat(gateway);
          addTearDown(chat.dispose);
          addTearDown(gateway.dispose);
          chat.debugApplyHistory([row(40)], resolveLcmPreviews: true);
          for (var i = 0; i < 4; i++) {
            await tester.pump();
          }
          expect(chat.items.whereType<NgUserItem>().single.text, _preview);
          expect(
            chat.items.whereType<NgUserItem>().single.loadingFull,
            isFalse,
          );
          chat.debugApplyHistory([row(40)], resolveLcmPreviews: true);
          for (var i = 0; i < 4; i++) {
            await tester.pump();
          }
          expect(dash.endpoints, hasLength(1));
          expect(chat.items.whereType<NgSystemItem>(), isEmpty);
        },
      );
    }

    testWidgets(
      'assistant aggregation never requests or replaces a full summary row',
      (tester) async {
        final dash = _Dashboard(
          (_) async => _json({
            'session_id': 's1',
            'message': {'id': 40, 'role': 'assistant', 'content': _full},
          }),
        );
        final gateway = NextGenGateway(_conn(), dashboard: dash);
        final chat = _chat(gateway);
        addTearDown(chat.dispose);
        addTearDown(gateway.dispose);
        chat.debugApplyHistory([
          row(40, role: 'assistant'),
          {
            'id': 41,
            'role': 'assistant',
            'content': 'A real subsequent reply.',
          },
        ], resolveLcmPreviews: true);
        for (var i = 0; i < 4; i++) {
          await tester.pump();
        }
        expect(dash.endpoints, isEmpty);
        expect(
          chat.items.whereType<NgAssistantItem>().single.text,
          contains('A real subsequent reply.'),
        );
        expect(chat.items.whereType<NgSystemItem>(), isEmpty);
      },
    );

    testWidgets(
      'disposing during a held preview validation discards its result',
      (tester) async {
        final hold = Completer<http.Response>();
        final dash = _Dashboard((_) => hold.future);
        final gateway = NextGenGateway(_conn(), dashboard: dash);
        final chat = _chat(gateway);
        addTearDown(gateway.dispose);
        chat.debugApplyHistory([row(40)], resolveLcmPreviews: true);
        await tester.pump();
        expect(dash.endpoints, hasLength(1));
        chat.dispose();
        hold.complete(
          _json({
            'session_id': 's1',
            'message': {'id': 40, 'role': 'user', 'content': _full},
          }),
        );
        for (var i = 0; i < 4; i++) {
          await tester.pump();
        }
        expect(chat.items.whereType<NgSystemItem>(), isEmpty);
        expect(tester.takeException(), isNull);
      },
    );

    testWidgets(
      'original public presentation wins if full row omits its metadata',
      (tester) async {
        final dash = _Dashboard(
          (_) async => _json({
            'session_id': 's1',
            'message': {'id': 40, 'role': 'user', 'content': _full},
          }),
        );
        final gateway = NextGenGateway(_conn(), dashboard: dash);
        final chat = _chat(gateway);
        addTearDown(chat.dispose);
        addTearDown(gateway.dispose);
        chat.debugApplyHistory([
          {...row(40), 'display_kind': 'steer'},
        ]);
        final human = chat.items.whereType<NgUserItem>().single;
        await chat.fetchFullUserMessage(human);
        expect(chat.items.single, same(human));
        expect(chat.items.whereType<NgSystemItem>(), isEmpty);
      },
    );
  });

  group('full-row validation on Show all', () {
    Future<(NgChatController, _Dashboard)> open(
      Map<String, dynamic>? fullRow, {
      String role = 'user',
      int status = 200,
      String sessionId = 's1',
    }) async {
      final dash = _Dashboard((endpoint) async {
        if (endpoint == 'sessions/s1/messages/40' && fullRow != null) {
          return _json({
            'session_id': sessionId,
            'message': fullRow,
          }, status: status);
        }
        return _json({'detail': 'Not Found'}, status: 404);
      });
      final gateway = NextGenGateway(_conn(), dashboard: dash);
      final chat = _chat(gateway);
      addTearDown(gateway.dispose);
      addTearDown(chat.dispose);
      chat.debugApplyHistory([
        {'id': 39, 'role': 'user', 'content': 'Earlier prompt'},
        {
          'id': 40,
          'role': role,
          'content': _preview,
          'content_truncated': true,
        },
        {'id': 41, 'role': 'user', 'content': 'Later prompt'},
      ]);
      return (chat, dash);
    }

    test(
      'a validated full summary becomes a collapsed card in place',
      () async {
        final (chat, _) = await open({
          'id': 40,
          'role': 'user',
          'content': _full,
        });
        final before = chat.items.whereType<NgUserItem>().toList();
        expect(before.map((u) => u.text), contains(_preview));
        final preview = before.firstWhere((u) => u.rowId == 40);
        final index = chat.items.indexOf(preview);
        expect(await chat.fetchFullUserMessage(preview), isTrue);
        final card = chat.items[index];
        expect(card, isA<NgSystemItem>());
        card as NgSystemItem;
        expect(card.kind, NgSystemKind.summary);
        expect(card.expanded, isFalse);
        expect(card.body, _full);
        expect(chat.items.whereType<NgUserItem>().map((u) => u.text).toList(), [
          'Earlier prompt',
          'Later prompt',
        ]);
      },
    );

    test('assistant single-row preview is reclassified too', () async {
      final (chat, _) = await open({
        'id': 40,
        'role': 'assistant',
        'content': _full,
      }, role: 'assistant');
      final reply = chat.items.whereType<NgAssistantItem>().single;
      expect(await chat.fetchFullAssistantMessage(reply), isTrue);
      expect(chat.items.whereType<NgAssistantItem>(), isEmpty);
      expect(chat.items.whereType<NgSystemItem>().single.body, _full);
    });

    for (final entry in <String, Map<String, dynamic>>{
      'human tail': {
        'id': 40,
        'role': 'user',
        'content': '$_full\nAnd my question.',
      },
      'public projection': {
        'id': 40,
        'role': 'user',
        'content': _full,
        'display_content': 'Public human text',
      },
      'explicit kind': {
        'id': 40,
        'role': 'user',
        'content': _full,
        'display_kind': 'steer',
      },
      'merge witness': {
        'id': 40,
        'role': 'user',
        'content': _full,
        '_merged_turn_prefix': _frame1,
      },
      'other row id': {'id': 41, 'role': 'user', 'content': _full},
      'missing row id': {'role': 'user', 'content': _full},
      'changed role': {'id': 40, 'role': 'assistant', 'content': _full},
    }.entries) {
      test('stays a bubble on ${entry.key}', () async {
        final (chat, _) = await open(entry.value);
        final preview = chat.items.whereType<NgUserItem>().firstWhere(
          (u) => u.rowId == 40,
        );
        await chat.fetchFullUserMessage(preview);
        expect(chat.items.whereType<NgSystemItem>(), isEmpty);
        expect(chat.items, contains(same(preview)));
      });
    }

    test(
      'stays a bubble when the server answers for another session',
      () async {
        final (chat, _) = await open({
          'id': 40,
          'role': 'user',
          'content': _full,
        }, sessionId: 'other');
        final preview = chat.items.whereType<NgUserItem>().firstWhere(
          (u) => u.rowId == 40,
        );
        await chat.fetchFullUserMessage(preview);
        expect(chat.items.whereType<NgSystemItem>(), isEmpty);
      },
    );

    test('404 and errors keep the preview and Show all', () async {
      final (chat, _) = await open(null);
      final preview = chat.items.whereType<NgUserItem>().firstWhere(
        (u) => u.rowId == 40,
      );
      expect(await chat.fetchFullUserMessage(preview), isFalse);
      expect(preview.text, _preview);
      expect(preview.truncated, isTrue);
      expect(chat.items.whereType<NgSystemItem>(), isEmpty);
    });

    test('a response after the item left the list changes nothing', () async {
      final (chat, _) = await open({
        'id': 40,
        'role': 'user',
        'content': _full,
      });
      final preview = chat.items.whereType<NgUserItem>().firstWhere(
        (u) => u.rowId == 40,
      );
      final pending = chat.fetchFullUserMessage(preview);
      // History refreshed while the read was in flight.
      chat.debugApplyHistory([
        {'id': 41, 'role': 'user', 'content': 'Later prompt'},
      ]);
      await pending;
      expect(chat.items.whereType<NgSystemItem>(), isEmpty);
      expect(chat.items, isNot(contains(same(preview))));
    });
  });
}
