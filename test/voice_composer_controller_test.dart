import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:hermes_android/core/controllers/voice_composer_controller.dart';
import 'package:hermes_android/core/services/voice_composer_adapter.dart';

import 'support/fake_voice_composer_adapter.dart';

void main() {
  testWidgets(
    'successive partials replace one selected range and final remains editable',
    (tester) async {
      final editor = TextEditingController.fromValue(
        const TextEditingValue(
          text: 'Alpha old omega',
          selection: TextSelection(baseOffset: 6, extentOffset: 9),
        ),
      );
      final adapter = FakeVoiceComposerAdapter();
      final controller = VoiceComposerController(
        textController: editor,
        adapter: adapter,
      );
      addTearDown(controller.dispose);
      addTearDown(editor.dispose);

      expect(await controller.start(), isTrue);
      adapter.emitPartial('new');
      expect(editor.text, 'Alpha new omega');
      adapter.emitPartial('new words');
      expect(editor.text, 'Alpha new words omega');
      adapter.emitFinal('new words final');
      await tester.pump();

      expect(editor.text, 'Alpha new words final omega');
      expect(editor.selection, const TextSelection.collapsed(offset: 21));
      expect(controller.listening, isFalse);
      expect(adapter.stopCount, 1);

      editor.text = '${editor.text}!';
      expect(editor.text, 'Alpha new words final omega!');
    },
  );

  testWidgets('uses a valid cursor and falls back to the end', (tester) async {
    final cursorEditor = TextEditingController.fromValue(
      const TextEditingValue(
        text: 'abcd',
        selection: TextSelection.collapsed(offset: 2),
      ),
    );
    final cursorAdapter = FakeVoiceComposerAdapter();
    final cursorController = VoiceComposerController(
      textController: cursorEditor,
      adapter: cursorAdapter,
    );
    addTearDown(cursorController.dispose);
    addTearDown(cursorEditor.dispose);

    await cursorController.start();
    cursorAdapter.emitPartial('XX');
    expect(cursorEditor.text, 'ab XX cd');
    await cursorController.cancel();

    final fallbackEditor = TextEditingController.fromValue(
      const TextEditingValue(
        text: 'prefix',
        selection: TextSelection.collapsed(offset: -1),
      ),
    );
    final fallbackAdapter = FakeVoiceComposerAdapter();
    final fallbackController = VoiceComposerController(
      textController: fallbackEditor,
      adapter: fallbackAdapter,
    );
    addTearDown(fallbackController.dispose);
    addTearDown(fallbackEditor.dispose);

    await fallbackController.start();
    fallbackAdapter.emitPartial(' dictated');
    expect(fallbackEditor.text, 'prefix dictated');
    expect(fallbackEditor.selection, const TextSelection.collapsed(offset: 15));
    await fallbackController.cancel();
  });

  testWidgets('Stop accepts a final-only callback from adapter.stop', (
    tester,
  ) async {
    final editor = TextEditingController.fromValue(
      const TextEditingValue(
        text: 'Draft: ',
        selection: TextSelection.collapsed(offset: 7),
      ),
    );
    final adapter = FakeVoiceComposerAdapter(
      finalTranscriptOnStop: 'final from stop',
    );
    final controller = VoiceComposerController(
      textController: editor,
      adapter: adapter,
    );
    addTearDown(controller.dispose);
    addTearDown(editor.dispose);

    await controller.start();
    await tester.pump(const Duration(seconds: 2));
    expect(controller.elapsed, const Duration(seconds: 2));
    await controller.stop();

    expect(editor.text, 'Draft: final from stop');
    expect(adapter.stopCount, 1);
    expect(controller.listening, isFalse);
    expect(controller.elapsed, Duration.zero);
  });

  testWidgets('Cancel restores exact value and ignores every late callback', (
    tester,
  ) async {
    const snapshot = TextEditingValue(
      text: 'keep this text',
      selection: TextSelection(baseOffset: 5, extentOffset: 9),
      composing: TextRange(start: 0, end: 4),
    );
    final editor = TextEditingController.fromValue(snapshot);
    final adapter = FakeVoiceComposerAdapter();
    final controller = VoiceComposerController(
      textController: editor,
      adapter: adapter,
    );
    addTearDown(controller.dispose);
    addTearDown(editor.dispose);

    await controller.start();
    adapter.emitPartial('changed');
    expect(editor.value, isNot(snapshot));
    await controller.cancel();
    expect(editor.value, snapshot);
    expect(adapter.cancelCount, 1);
    expect(controller.elapsed, Duration.zero);

    adapter.emitPartial('late partial');
    adapter.emitFinal('late final');
    adapter.emitStatus('done');
    adapter.emitError('late error');
    await tester.pump();

    expect(editor.value, snapshot);
    expect(controller.listening, isFalse);
  });

  testWidgets('error and done reset elapsed and reject late results', (
    tester,
  ) async {
    final editor = TextEditingController(text: 'base');
    final adapter = FakeVoiceComposerAdapter();
    final controller = VoiceComposerController(
      textController: editor,
      adapter: adapter,
    );
    addTearDown(controller.dispose);
    addTearDown(editor.dispose);

    await controller.start();
    await tester.pump(const Duration(seconds: 2));
    adapter.emitError('recognizer failed');
    expect(controller.listening, isFalse);
    expect(controller.elapsed, Duration.zero);
    expect(controller.status, 'recognizer failed');
    adapter.emitFinal('must not appear');
    expect(editor.text, 'base');

    editor.selection = const TextSelection.collapsed(offset: 4);
    await controller.start();
    adapter.emitPartial(' kept');
    adapter.emitStatus('done');
    expect(controller.listening, isFalse);
    expect(controller.elapsed, Duration.zero);
    adapter.emitFinal('late replacement');
    expect(editor.text, 'base kept');
  });

  testWidgets('dispose cancels an active timer and platform adapter', (
    tester,
  ) async {
    final editor = TextEditingController(text: 'draft');
    final adapter = FakeVoiceComposerAdapter();
    final controller = VoiceComposerController(
      textController: editor,
      adapter: adapter,
    );
    addTearDown(editor.dispose);

    await controller.start();
    await tester.pump(const Duration(seconds: 1));
    expect(controller.elapsed, const Duration(seconds: 1));
    controller.dispose();

    expect(controller.elapsed, Duration.zero);
    expect(adapter.disposeCount, 1);
    await tester.pump(const Duration(seconds: 3));
  });

  testWidgets(
    'natural final pauses after speech and explicit continue preserves draft without duplication',
    (tester) async {
      final editor = TextEditingController.fromValue(
        const TextEditingValue(
          text: 'Manual draft.',
          selection: TextSelection.collapsed(offset: 13),
        ),
      );
      final adapter = FakeVoiceComposerAdapter();
      final controller = VoiceComposerController(
        textController: editor,
        adapter: adapter,
      );
      addTearDown(controller.dispose);
      addTearDown(editor.dispose);

      expect(await controller.start(), isTrue);
      adapter.emitPartial('First');
      adapter.emitFinal('First sentence.');
      await tester.pump();

      expect(editor.text, 'Manual draft. First sentence.');
      expect(controller.listening, isFalse);
      expect(controller.paused, isTrue);
      expect(adapter.listenCount, 1); // No automatic restart.

      // Explicit tap to continue appends cleanly after prior draft + dictation.
      expect(await controller.start(), isTrue);
      expect(controller.paused, isFalse);
      expect(adapter.listenCount, 2);
      adapter.emitPartial('Second');
      adapter.emitFinal('Second sentence.');
      await tester.pump();

      expect(editor.text, 'Manual draft. First sentence. Second sentence.');
      expect(controller.listening, isFalse);
      expect(controller.paused, isTrue);
      expect(adapter.listenCount, 2);

      // Canceling a subsequent continuation preserves earlier manual + dictated draft.
      expect(await controller.start(), isTrue);
      adapter.emitPartial('discard this');
      expect(
        editor.text,
        'Manual draft. First sentence. Second sentence. discard this',
      );
      await controller.cancel();

      expect(editor.text, 'Manual draft. First sentence. Second sentence.');
      expect(controller.listening, isFalse);
      expect(controller.paused, isFalse);
    },
  );

  testWidgets(
    'explicit Stop never enters paused state while natural done after partial pauses',
    (tester) async {
      final editor = TextEditingController(text: 'Base');
      final adapter = FakeVoiceComposerAdapter(
        finalTranscriptOnStop: 'stopped final',
      );
      final controller = VoiceComposerController(
        textController: editor,
        adapter: adapter,
      );
      addTearDown(controller.dispose);
      addTearDown(editor.dispose);

      await controller.start();
      adapter.emitPartial('interim');
      await controller.stop();

      expect(editor.text, 'Base stopped final');
      expect(controller.listening, isFalse);
      expect(controller.paused, isFalse);

      await controller.start();
      adapter.emitPartial('continued');
      adapter.emitStatus('done');
      await tester.pump();

      expect(editor.text, 'Base stopped final continued');
      expect(controller.listening, isFalse);
      expect(controller.paused, isTrue);

      controller.clearPaused();
      expect(controller.paused, isFalse);
    },
  );

  testWidgets(
    'empty and no-speech endings do not enter paused state or claim dictation',
    (tester) async {
      final editor = TextEditingController(text: 'Untouched');
      final adapter = FakeVoiceComposerAdapter();
      final controller = VoiceComposerController(
        textController: editor,
        adapter: adapter,
      );
      addTearDown(controller.dispose);
      addTearDown(editor.dispose);

      // No speech before done.
      await controller.start();
      adapter.emitStatus('done');
      await tester.pump();
      expect(editor.text, 'Untouched');
      expect(controller.listening, isFalse);
      expect(controller.paused, isFalse);
      expect(controller.status, isNull);

      // Whitespace-only partial + empty final.
      await controller.start();
      adapter.emitPartial('   ');
      adapter.emitFinal('   ');
      await tester.pump();
      expect(editor.text, 'Untouched');
      expect(controller.listening, isFalse);
      expect(controller.paused, isFalse);
      expect(controller.status, isNull);

      // External revocation ('stopped') after partial does not show paused.
      await controller.start();
      adapter.emitPartial('heard');
      adapter.emitStatus('stopped');
      await tester.pump();
      expect(controller.listening, isFalse);
      expect(controller.paused, isFalse);
    },
  );

  testWidgets(
    'stale callbacks after pause or from an older generation are ignored',
    (tester) async {
      final editor = TextEditingController(text: 'Start');
      final adapter = _RetainingResultAdapter();
      final controller = VoiceComposerController(
        textController: editor,
        adapter: adapter,
      );
      addTearDown(controller.dispose);
      addTearDown(editor.dispose);

      await controller.start();
      final gen1Callback = adapter.callbacks.last;
      gen1Callback(transcript: 'first', isFinal: true);
      await tester.pump();
      expect(editor.text, 'Start first');
      expect(controller.paused, isTrue);

      // Stale callbacks while paused cannot re-open listening or clobber paused.
      adapter.emitStatus('listening');
      adapter.emitStatus('done');
      adapter.emitError('late error');
      gen1Callback(transcript: 'stale partial', isFinal: false);
      expect(controller.listening, isFalse);
      expect(controller.paused, isTrue);
      expect(editor.text, 'Start first');

      // Generation-1 result firing during generation-2 is rejected.
      await controller.start();
      gen1Callback(transcript: 'from gen 1', isFinal: true);
      expect(controller.listening, isTrue);
      expect(editor.text, 'Start first');

      adapter.callbacks.last(transcript: 'from gen 2', isFinal: true);
      await tester.pump();
      expect(editor.text, 'Start first from gen 2');
      expect(controller.paused, isTrue);
    },
  );

  testWidgets(
    'notListening keeps owned replacement open until corrected final or bounded cleanup',
    (tester) async {
      final editor = TextEditingController.fromValue(
        const TextEditingValue(
          text: 'Before old after',
          selection: TextSelection(baseOffset: 7, extentOffset: 10),
        ),
      );
      final adapter = FakeVoiceComposerAdapter();
      final controller = VoiceComposerController(
        textController: editor,
        adapter: adapter,
      );
      addTearDown(controller.dispose);
      addTearDown(editor.dispose);

      expect(await controller.start(), isTrue);
      adapter.emitPartial('interim');
      expect(editor.text, 'Before interim after');

      // notListening stops capture without discarding owned range or reopening start.
      adapter.emitStatus('notListening');
      await tester.pump();
      expect(controller.listening, isTrue);
      expect(controller.paused, isFalse);
      expect(await controller.start(), isFalse);
      // Stale listening status after notListening cannot reopen capture.
      adapter.emitStatus('listening');
      adapter.emitFinal('corrected');
      await tester.pump();

      expect(editor.text, 'Before corrected after');
      expect(controller.listening, isFalse);
      expect(controller.paused, isTrue);

      // Stalled notListening after partial cleans up at bounded deadline without auto-sending or manufacturing speech.
      editor.selection = TextSelection.collapsed(offset: editor.text.length);
      expect(await controller.start(), isTrue);
      adapter.emitPartial('partial kept');
      adapter.emitStatus('notListening');
      await tester.pump(const Duration(seconds: 4));

      expect(controller.listening, isFalse);
      expect(controller.paused, isFalse);
      expect(editor.text, 'Before corrected after partial kept');
      adapter.emitFinal('late after deadline');
      expect(editor.text, 'Before corrected after partial kept');
    },
  );

  testWidgets(
    'old held stop cannot clobber a newer turn after cancel and stop revokes pending start without clobbering newer draft',
    (tester) async {
      final editor = TextEditingController(text: 'Initial');
      final initGate = Completer<bool>();
      final stopGate = Completer<void>();
      final adapter = _GatedAdapter(initGate: initGate, stopGate: stopGate);
      final controller = VoiceComposerController(
        textController: editor,
        adapter: adapter,
      );
      addTearDown(controller.dispose);
      addTearDown(editor.dispose);

      // 1) stop() during pending initialize revokes start without restoring stale snapshot over newer draft.
      final pendingStart = controller.start();
      await tester.pump();
      expect(controller.starting, isTrue);
      expect(controller.listening, isFalse);

      editor.text = 'User typed newer draft';
      final revokedStop = controller.stop();
      initGate.complete(true);
      expect(await pendingStart, isFalse);
      await revokedStop;
      expect(adapter.listenCount, 0);
      expect(editor.text, 'User typed newer draft');
      expect(controller.listening, isFalse);

      // 2) Cancel during held stop isolates generation so resolving old stop cannot clobber Turn 2.
      adapter.initGate = null;
      expect(await controller.start(), isTrue);
      adapter.emitPartial('turn 1');
      final heldStop = controller.stop();
      await tester.pump();
      await controller.cancel();
      expect(editor.text, 'User typed newer draft');

      // Start Turn 2 while Turn 1's adapter.stop is still held.
      adapter.stopGate = null;
      expect(await controller.start(), isTrue);
      expect(controller.listening, isTrue);

      // Release Turn 1's held stop: Turn 2 must stay active and accept its final.
      stopGate.complete();
      await heldStop;
      await tester.pump();
      expect(controller.listening, isTrue);

      adapter.emitFinal('turn 2');
      await tester.pump();
      expect(editor.text, 'User typed newer draft turn 2');
      expect(controller.paused, isTrue);
    },
  );
}

class _GatedAdapter extends FakeVoiceComposerAdapter {
  Completer<bool>? initGate;
  Completer<void>? stopGate;

  _GatedAdapter({this.initGate, this.stopGate});

  @override
  Future<bool> initialize({
    required VoiceStatusCallback onStatus,
    required VoiceErrorCallback onError,
  }) async {
    await super.initialize(onStatus: onStatus, onError: onError);
    final gate = initGate;
    if (gate != null) return gate.future;
    return true;
  }

  @override
  Future<void> stop() async {
    stopCount += 1;
    final gate = stopGate;
    if (gate != null) {
      await gate.future;
      return;
    }
    emitStatus('done');
  }
}

class _RetainingResultAdapter extends FakeVoiceComposerAdapter {
  final callbacks =
      <void Function({required String transcript, required bool isFinal})>[];

  @override
  Future<void> listen({
    required void Function({required String transcript, required bool isFinal})
    onResult,
    String? localeId,
  }) {
    callbacks.add(onResult);
    return super.listen(onResult: onResult, localeId: localeId);
  }
}
