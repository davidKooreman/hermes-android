import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:hermes_android/core/services/client_held_queue.dart';
import 'package:hermes_android/core/services/composer_draft_store.dart';
import 'package:shared_preferences/shared_preferences.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  group('ClientHeldQueue uncertain delivery', () {
    ClientHeldQueue queueOf(List<String> texts) {
      final queue = ClientHeldQueue();
      for (final text in texts) {
        queue.enqueue(text);
      }
      return queue;
    }

    test('an uncertain row is never taken by a drain or Resume', () {
      final queue = queueOf(['a', 'b']);
      expect(queue.markUncertain('held-0', 'turn-a'), isTrue);
      expect(queue.peekAuto()?.text, 'b');
      expect(queue.firstSendable?.text, 'b');
      expect(queue.takeHead(manual: true)?.text, 'b');
      expect(queue.entries.single.deliveryUncertain, isTrue);
      expect(queue.hasSendable, isFalse);
      expect(queue.peekAuto(), isNull);
      expect(queue.takeHead(manual: true), isNull);
    });

    test('an accepted verdict drops the row; turn_unknown releases it', () {
      final queue = queueOf(['a', 'b'])
        ..markUncertain('held-0', 'turn-a')
        ..markUncertain('held-1', 'turn-b')
        ..park();
      expect(queue.resolveUncertain('other', accepted: true), isFalse);
      expect(queue.resolveUncertain('turn-a', accepted: true), isTrue);
      expect(queue.entries.map((e) => e.text), ['b']);
      expect(queue.parked, isTrue);
      expect(queue.resolveUncertain('turn-b', accepted: false), isTrue);
      expect(queue.entries.single.deliveryUncertain, isFalse);
      expect(queue.parked, isTrue, reason: 'still waits for Resume');
      expect(queue.resolveUncertain('turn-a', accepted: true), isFalse);
      expect(queue.resolveUncertain('turn-b', accepted: true), isFalse);
    });

    test('an edit keeps the hold; an explicit clear lifts it', () {
      final queue = queueOf(['a'])..markUncertain('held-0', 'turn-a');
      expect(queue.edit('held-0', 'a, edited'), isTrue);
      expect(queue.entries.single.uncertainTurnId, 'turn-a');
      expect(queue.clearUncertain('held-0'), isTrue);
      expect(queue.entries.single.deliveryUncertain, isFalse);
      expect(queue.clearUncertain('held-0'), isFalse);
    });

    test('restoreParked keeps index-aligned uncertain ids', () {
      final queue = ClientHeldQueue()
        ..restoreParked(['a', ' ', 'b'], uncertainTurnIds: [null, 'x', 't']);
      expect(queue.entries.map((e) => e.text), ['a', 'b']);
      expect(queue.entries.map((e) => e.uncertainTurnId), [null, 't']);
      expect(queue.parked, isTrue);
    });
  });

  group('ComposerDraftStore held prompts', () {
    setUp(() => SharedPreferences.setMockInitialValues({}));

    test('round-trips uncertain ids beside the texts', () async {
      await ComposerDraftStore.saveHeldPrompts(
        connectionId: 'c',
        sessionId: 's',
        texts: const ['a', 'b'],
        uncertainTurnIds: const [null, 'turn-b'],
      );
      final entries = await ComposerDraftStore.readHeldPromptEntries(
        connectionId: 'c',
        sessionId: 's',
      );
      expect(entries.map((e) => e.text), ['a', 'b']);
      expect(entries.map((e) => e.uncertainTurnId), [null, 'turn-b']);
      expect(
        await ComposerDraftStore.readHeldPrompts(
          connectionId: 'c',
          sessionId: 's',
        ),
        ['a', 'b'],
      );
    });

    test('plain-text rows written before this change still restore', () async {
      await ComposerDraftStore.saveHeldPrompts(
        connectionId: 'c',
        sessionId: 's',
        texts: const ['a'],
      );
      final prefs = await SharedPreferences.getInstance();
      final key = prefs.getKeys().singleWhere(
        (key) => prefs.getString(key)?.contains('"a"') ?? false,
      );
      expect(jsonDecode(prefs.getString(key)!), ['a']);
      final entries = await ComposerDraftStore.readHeldPromptEntries(
        connectionId: 'c',
        sessionId: 's',
      );
      expect(entries.single.text, 'a');
      expect(entries.single.uncertainTurnId, isNull);
    });
  });
}
