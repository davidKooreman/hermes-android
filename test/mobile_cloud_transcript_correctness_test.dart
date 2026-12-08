import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:hermes_android/nextgen/data/chat_controller.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'support/live_transcript_wire_peer.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  setUp(() {
    SharedPreferences.setMockInitialValues({});
    HttpOverrides.global = null;
  });

  liveTranscriptTestWidgets(
    'legacy cloud tool receipt converges exactly once through refresh and reconnect',
    (tester) async {
      final server = (await tester.runAsync(LiveTranscriptPeer.start))!
        ..legacyPayloadTurnIdentity = true
        ..rows.add({
          'id': 1,
          'role': 'assistant',
          'content': 'Prior saved answer',
          'status': 'completed',
        });
      liveTranscriptFinalizers.add(() async {
        await tester.runAsync(server.close);
      });
      final live = LiveTranscriptChat(tester, server);
      await live.mount();
      await live.send('python demo', 1);

      const args = {'command': "python3 -c 'print(2**10)'"};
      const result = {
        'output': '1024',
        'exit_code': 0,
        'error': null,
        'approval':
            'Command required approval (script execution via -e/-c flag) and was approved by the user.',
      };
      final resultText = jsonEncode(result);
      final finalText = 'Tool result: $resultText';
      server.event('tool.start', {
        'tool_id': 'call_terminal_python',
        'name': 'terminal',
        'context': "python3 -c 'print(2**10)'",
        'args': args,
      });
      server.event('tool.complete', {
        'tool_id': 'call_terminal_python',
        'name': 'terminal',
        'args': args,
        'result': result,
        'summary': '1024',
      });
      server.event('message.delta', {
        'text': '\n\n$finalText',
        'segment': 0,
        'offset': 0,
      });
      server.rows.addAll([
        {'id': 2, 'role': 'user', 'content': server.prompts.single['text']},
        {
          'id': 3,
          'role': 'assistant',
          'content': '',
          'tool_calls': [
            {
              'id': 'call_terminal_python',
              'type': 'function',
              'function': {'name': 'terminal', 'arguments': jsonEncode(args)},
            },
          ],
          'finish_reason': 'tool_calls',
        },
        {
          'id': 4,
          'role': 'tool',
          'tool_call_id': 'call_terminal_python',
          'content': resultText,
        },
        {
          'id': 5,
          'role': 'assistant',
          'content': finalText,
          'finish_reason': 'stop',
        },
      ]);
      // Stock tui_gateway commits SQLite before message.complete; running flips
      // false immediately afterward and this frame has no envelope turn_id.
      server.running = false;
      server.event('message.complete', {
        'text': finalText,
        'status': 'complete',
        'usage': const {},
        'persisted_turn': {
          'row_ids': [2, 3, 4, 5],
          'user_row_id': 2,
          'user_row_ids': [2],
          'final_assistant_row_id': 5,
          'complete': true,
        },
      });

      await widgetUntil(tester, () => !live.chat.running);
      await tester.runAsync(() => _settled(live.chat));
      await tester.pump();
      _expectSingleConvergedTurn(live.chat, finalText);

      final beforeRefresh = _transcriptShape(live.chat);
      await tester.runAsync(live.chat.reloadTranscript);
      await tester.pump();
      live.chat.resync();
      await tester.runAsync(() => _settled(live.chat));
      await tester.pump();
      _expectSingleConvergedTurn(live.chat, finalText);
      expect(_transcriptShape(live.chat), beforeRefresh);

      final readsBeforeReconnect = server.historyReads;
      await tester.runAsync(
        () => Future<void>.delayed(const Duration(milliseconds: 100)),
      );
      await tester.runAsync(() => server.sockets.last.close());
      await widgetUntil(
        tester,
        () =>
            server.sockets.length > 1 &&
            server.historyReads > readsBeforeReconnect,
      );
      await tester.runAsync(() => _settled(live.chat));
      await tester.pump();
      _expectSingleConvergedTurn(live.chat, finalText);
      expect(_transcriptShape(live.chat), beforeRefresh);
      expect(server.prompts, hasLength(1));
    },
    skip:
        'ARES-510: depends on unmerged ng_migration_d2 NgChatController integration (persisted_turn receipt, receivedUnconfirmed, AndroidPromptContext)',
  );

  liveTranscriptTestWidgets(
    'legacy mixed local to cloud tool turn converges with its exact suffix receipt',
    (tester) async {
      final server = (await tester.runAsync(LiveTranscriptPeer.start))!
        ..legacyPayloadTurnIdentity = true;
      liveTranscriptFinalizers.add(() async {
        await tester.runAsync(server.close);
      });
      final live = LiveTranscriptChat(tester, server);
      await live.mount();

      // Real 8f4fe1c4 capture: the local text-only turn has its own complete
      // [1, 2] receipt and preserves the same runtime/stored identities.
      await live.send('local demo', 1);
      const localText = 'qwen3-0.6b-q8_0 text response';
      server.event('message.delta', {'text': localText, 'segment': 0});
      server.rows.addAll([
        {'id': 1, 'role': 'user', 'content': 'local demo'},
        {
          'id': 2,
          'role': 'assistant',
          'content': localText,
          'finish_reason': 'stop',
        },
      ]);
      server.running = false;
      server.event('message.complete', {
        'text': localText,
        'status': 'complete',
        'persisted_turn': {
          'row_ids': [1, 2],
          'user_row_id': 1,
          'user_row_ids': [1],
          'final_assistant_row_id': 2,
          'complete': true,
        },
      });
      await widgetUntil(tester, () => !live.chat.running);
      await tester.runAsync(() => _settled(live.chat, requireTools: false));
      await tester.pump();
      expect(
        live.chat.items.whereType<NgAssistantItem>().where(
          (item) => item.text == localText,
        ),
        hasLength(1),
      );

      // The actual legacy RPC adds only the model-switch pivot and session.info;
      // it does not replace either session identity or replay local stream rows.
      final switched = await tester.runAsync(
        () => live.chat.setModel(provider: 'host-stub', model: 'stub-cloud'),
      );
      expect(switched, isA<NgModelSwitchDone>());
      expect(server.modelSwitches, 1);
      expect(live.chat.runtimeId, 'runtime');
      expect(live.chat.storedId, 'stored');
      expect(server.rows.map((row) => row['id']), [1, 2, 3]);
      expect(server.rows.last['display_kind'], 'model_switch');

      await live.send('cloud demo', 2);
      const args = {'command': "python3 -c 'print(2**10)'"};
      const result = {
        'output': '1024',
        'exit_code': 0,
        'error': null,
        'approval':
            'Command required approval (script execution via -e/-c flag) and was approved by the user.',
      };
      final resultText = jsonEncode(result);
      const finalText = 'Tool result: 1024';
      server.event('tool.start', {
        'tool_id': 'call_terminal_python',
        'name': 'terminal',
        'context': "python3 -c 'print(2**10)'",
        'args': args,
      });
      server.event('tool.complete', {
        'tool_id': 'call_terminal_python',
        'name': 'terminal',
        'args': args,
        'result': result,
        'summary': '1024',
      });
      // The real stream contained four leading newlines; complete was trimmed.
      server.event('message.delta', {
        'text': '\n\n\n\n$finalText',
        'segment': 0,
        'offset': 0,
      });
      server.rows.addAll([
        {'id': 4, 'role': 'user', 'content': 'cloud demo'},
        {
          'id': 5,
          'role': 'assistant',
          'content': '',
          'tool_calls': [
            {
              'id': 'call_terminal_python',
              'type': 'function',
              'function': {'name': 'terminal', 'arguments': jsonEncode(args)},
            },
          ],
          'finish_reason': 'tool_calls',
        },
        {
          'id': 6,
          'role': 'tool',
          'tool_call_id': 'call_terminal_python',
          'content': resultText,
        },
        {
          'id': 7,
          'role': 'assistant',
          'content': finalText,
          'finish_reason': 'stop',
        },
      ]);
      server.running = false;
      // Fixed producer capture: only this cloud turn's committed suffix. No
      // local row is borrowed, invented, or matched by equal prose.
      server.event('message.complete', {
        'text': finalText,
        'status': 'complete',
        'usage': const {},
        'persisted_turn': {
          'row_ids': [4, 5, 6, 7],
          'user_row_id': 4,
          'user_row_ids': [4],
          'final_assistant_row_id': 7,
          'complete': true,
        },
      });

      await widgetUntil(tester, () => !live.chat.running);
      await tester.runAsync(() => _settled(live.chat));
      await tester.pump();
      _expectMixedConverged(live.chat, localText, finalText);

      // Third turn in the same chat: the emulator stub's exact 32-part plain
      // response. Its stream and completion are byte-identical (225 bytes).
      final longParts = <String>[
        'Working slowly: ',
        for (var index = 0; index < 30; index++) 'part$index ',
        'SLOW-DONE',
      ];
      final longText = longParts.join();
      expect(longText.length, 225);
      await live.send('long demo', 3);
      var offset = 0;
      for (final part in longParts) {
        server.event('message.delta', {
          'text': part,
          'segment': 0,
          'offset': offset,
        });
        offset += part.length;
      }
      server.rows.addAll([
        {'id': 8, 'role': 'user', 'content': 'long demo'},
        {
          'id': 9,
          'role': 'assistant',
          'content': longText,
          'finish_reason': 'stop',
        },
      ]);
      server.running = false;
      server.event('message.complete', {
        'text': longText,
        'status': 'complete',
        'usage': const {},
        'persisted_turn': {
          'row_ids': [8, 9],
          'user_row_id': 8,
          'user_row_ids': [8],
          'final_assistant_row_id': 9,
          'complete': true,
        },
      });
      await widgetUntil(tester, () => !live.chat.running);
      await tester.runAsync(() => _settled(live.chat));
      await tester.pump();
      _expectMixedConverged(
        live.chat,
        localText,
        finalText,
        longText: longText,
      );
      final beforeRefresh = _transcriptShape(live.chat);

      await tester.runAsync(live.chat.reloadTranscript);
      await tester.pump();
      live.chat.resync();
      await tester.runAsync(() => _settled(live.chat));
      await tester.pump();
      _expectMixedConverged(
        live.chat,
        localText,
        finalText,
        longText: longText,
      );
      expect(_transcriptShape(live.chat), beforeRefresh);

      final readsBeforeReconnect = server.historyReads;
      await tester.runAsync(
        () => Future<void>.delayed(const Duration(milliseconds: 100)),
      );
      await tester.runAsync(() => server.sockets.last.close());
      await widgetUntil(
        tester,
        () =>
            server.sockets.length > 1 &&
            server.historyReads > readsBeforeReconnect,
      );
      await tester.runAsync(() => _settled(live.chat));
      await tester.pump();
      _expectMixedConverged(
        live.chat,
        localText,
        finalText,
        longText: longText,
      );
      expect(_transcriptShape(live.chat), beforeRefresh);
      expect(server.prompts, hasLength(3));
    },
    skip:
        'ARES-510: depends on unmerged ng_migration_d2 NgChatController integration (persisted_turn receipt, receivedUnconfirmed, AndroidPromptContext)',
  );
}

Future<void> _settled(NgChatController chat, {bool requireTools = true}) async {
  final deadline = DateTime.now().add(const Duration(seconds: 5));
  while (DateTime.now().isBefore(deadline)) {
    if (chat.items.every((item) => item is! NgAssistantItem || !item.open) &&
        (!requireTools ||
            chat.items.whereType<NgAssistantItem>().any(
              (item) => item.tools.isNotEmpty,
            ))) {
      await Future<void>.delayed(const Duration(milliseconds: 30));
      return;
    }
    await Future<void>.delayed(const Duration(milliseconds: 10));
  }
  fail('Timed out waiting for the settled tool transcript');
}

void _expectSingleConvergedTurn(NgChatController chat, String finalText) {
  expect(
    chat.items.whereType<NgUserItem>().where(
      (item) => item.text == 'python demo',
    ),
    hasLength(1),
  );
  expect(
    chat.items.whereType<NgAssistantItem>().where(
      (item) => item.text == finalText,
    ),
    hasLength(1),
  );
  expect(
    chat.items
        .whereType<NgAssistantItem>()
        .expand((item) => item.tools)
        .where((tool) => tool.id == 'call_terminal_python'),
    hasLength(1),
  );
  expect(chat.error, isNull);
  expect(chat.lastTurnFailed, isFalse);
  expect(chat.lastTurnInterrupted, isFalse);
  expect(
    find.textContaining('outcome could not be confirmed', findRichText: true),
    findsNothing,
  );
}

void _expectMixedConverged(
  NgChatController chat,
  String localText,
  String finalText, {
  String? longText,
}) {
  final users = chat.items.whereType<NgUserItem>().toList();
  expect(users.where((item) => item.text == 'local demo'), hasLength(1));
  expect(users.where((item) => item.text == 'cloud demo'), hasLength(1));
  if (longText != null) {
    expect(users.where((item) => item.text == 'long demo'), hasLength(1));
  }
  expect(users, hasLength(longText == null ? 2 : 3));
  final assistants = chat.items.whereType<NgAssistantItem>().toList();
  expect(assistants.where((item) => item.text == localText), hasLength(1));
  expect(assistants.where((item) => item.text == finalText), hasLength(1));
  if (longText != null) {
    expect(assistants.where((item) => item.text == longText), hasLength(1));
  }
  expect(
    assistants
        .expand((item) => item.tools)
        .where((tool) => tool.id == 'call_terminal_python'),
    hasLength(1),
  );
  expect(chat.error, isNull);
  expect(chat.lastTurnFailed, isFalse);
  expect(chat.lastTurnInterrupted, isFalse);
  expect(
    find.textContaining('outcome could not be confirmed', findRichText: true),
    findsNothing,
  );
}

List<String> _transcriptShape(NgChatController chat) => [
  for (final item in chat.items)
    switch (item) {
      NgUserItem() => 'user:${item.text}',
      NgAssistantItem() =>
        'assistant:${item.text}:${item.tools.map((tool) => '${tool.id}:${tool.output}').join(',')}',
      _ => item.runtimeType.toString(),
    },
];
