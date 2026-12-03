import 'dart:async';
import 'dart:convert';

import 'package:flutter/services.dart';
import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:hermes_android/core/controllers/voice_composer_controller.dart';
import 'package:hermes_android/core/services/android_voice_composer_adapter.dart';
import 'package:hermes_android/core/services/hands_free_voice_platform.dart';
import 'package:hermes_android/core/services/voice_composer_adapter.dart';
import 'package:speech_to_text/speech_recognition_result.dart';
import 'package:speech_to_text/speech_to_text.dart';

import 'support/fake_hands_free_voice.dart';

void main() {
  testWidgets(
    'HF03 Android manual range replacement and Stop final remain draft-only',
    (tester) async {
      final native = FakeHandsFreeVoicePlatform();
      final adapter = AndroidVoiceComposerAdapter(
        platform: native,
        ownerId: 'manual',
      );
      final text = TextEditingController.fromValue(
        const TextEditingValue(
          text: 'prefix suffix',
          selection: TextSelection(baseOffset: 7, extentOffset: 13),
        ),
      );
      final composer = VoiceComposerController(
        textController: text,
        adapter: adapter,
      );
      expect(await composer.start(localeId: 'en_AU'), isTrue);
      native.ready();
      native.emit('speechResult', {'transcript': 'partial', 'isFinal': false});
      expect(text.text, 'prefix partial');
      final stopGate = native.holds['finishRecognition'] = Completer();
      final stop = composer.stop();
      await tester.pump();
      native.emit('speechResult', {
        'transcript': 'genuine final',
        'isFinal': true,
      });
      native.emit('recognitionEnded', {
        'reason': 'final',
        'hadNativeFinal': true,
      });
      stopGate.complete();
      await stop;
      expect(text.text, 'prefix genuine final');
      expect(composer.listening, isFalse);
      expect(
        native.calls
            .where((call) => call.method == 'recognizeOnce')
            .single
            .args,
        allOf(
          containsPair('purpose', 'manual'),
          containsPair('pauseForMs', 8000),
          containsPair('listenForMs', 60000),
          containsPair('noSpeechTimeoutMs', null),
        ),
      );
      expect(composer.paused, isFalse);
      expect(native.count('armWake'), 0);
      composer.dispose();
      text.dispose();
      await tester.pump();
      await native.stream.close();
    },
  );
  testWidgets(
    'HF03 Cancel exact snapshot rejects native late results and joins held start',
    (tester) async {
      final native = FakeHandsFreeVoicePlatform();
      final adapter = AndroidVoiceComposerAdapter(
        platform: native,
        ownerId: 'manual',
      );
      const snapshot = TextEditingValue(
        text: 'keep exact',
        selection: TextSelection(baseOffset: 1, extentOffset: 4),
      );
      final text = TextEditingController.fromValue(snapshot);
      final composer = VoiceComposerController(
        textController: text,
        adapter: adapter,
      );
      final startedGate = native.holds['recognizeOnce'] = Completer();
      final start = composer.start();
      await tester.pump();
      final cancel = composer.cancel();
      native.emit('speechResult', {'transcript': 'late', 'isFinal': true});
      startedGate.complete();
      await start;
      await cancel;
      await adapter.settle();
      expect(text.value, snapshot);
      expect(native.audio, 'none');
      expect(native.count('stop'), 1);
      expect(composer.listening, isFalse);
      composer.dispose();
      text.dispose();
      await tester.pump();
      await native.stream.close();
    },
  );
  testWidgets(
    'HF03 pending permission canceled before grant cannot start Android recognition',
    (tester) async {
      final native = FakeHandsFreeVoicePlatform()..permission = false;
      final permission = native.holds['permission'] = Completer();
      final adapter = AndroidVoiceComposerAdapter(
        platform: native,
        ownerId: 'manual',
      );
      final text = TextEditingController(text: 'manual');
      final composer = VoiceComposerController(
        textController: text,
        adapter: adapter,
      );
      final start = composer.start();
      await tester.pump();
      final cancel = composer.cancel();
      permission.complete();
      expect(await start, isFalse);
      await cancel;
      expect(native.count('recognizeOnce'), 0);
      expect(text.text, 'manual');
      composer.dispose();
      text.dispose();
      await tester.pump();
      await native.stream.close();
    },
  );
  testWidgets(
    'HF03 failed native release prevents another manual acquisition',
    (tester) async {
      final native = FakeHandsFreeVoicePlatform();
      final adapter = AndroidVoiceComposerAdapter(
        platform: native,
        ownerId: 'manual',
      );
      await adapter.initialize(onStatus: (_) {}, onError: (_) {});
      await adapter.listen(
        onResult: ({required transcript, required isFinal}) {},
      );
      final barrier = native.holds['stop'] = Completer();
      final canceled = adapter.cancel();
      barrier.completeError(StateError('stop unconfirmed'));
      await expectLater(canceled, throwsStateError);
      await expectLater(
        adapter.listen(onResult: ({required transcript, required isFinal}) {}),
        throwsStateError,
      );
      // Release the fixture for teardown; production remains admission-fenced.
      native.holds.remove('stop');
      adapter.dispose();
      await tester.pump();
      await native.stream.close();
    },
  );

  testWidgets(
    'Android adapter natural end pauses after speech, rejects stale gen, and continues cleanly',
    (tester) async {
      final native = FakeHandsFreeVoicePlatform();
      final adapter = AndroidVoiceComposerAdapter(
        platform: native,
        ownerId: 'manual',
      );
      final text = TextEditingController.fromValue(
        const TextEditingValue(
          text: 'Draft:',
          selection: TextSelection.collapsed(offset: 6),
        ),
      );
      final composer = VoiceComposerController(
        textController: text,
        adapter: adapter,
      );

      expect(await composer.start(localeId: 'en_AU'), isTrue);
      native.ready();
      native.emit('speechResult', {'transcript': 'first', 'isFinal': false});
      expect(text.text, 'Draft: first');
      native.finalAndEnd('first part.');
      await tester.pump();
      await composer.settle();

      expect(text.text, 'Draft: first part.');
      expect(composer.listening, isFalse);
      expect(composer.paused, isTrue);
      expect(native.count('recognizeOnce'), 1); // Never auto-restarts.

      // Stale event from generation 1 is ignored.
      native.stream.add(
        VoicePlatformEvent.parse({
          'protocolVersion': 1,
          'ownerId': 'manual',
          'generation': 1,
          'seq': 99,
          'operationId': 'manual-1',
          'type': 'speechResult',
          'transcript': 'stale gen 1',
          'isFinal': true,
        }),
      );
      await tester.pump();
      expect(text.text, 'Draft: first part.');

      // Explicit continue acquires generation 2 with 8s pause window.
      expect(await composer.start(localeId: 'en_AU'), isTrue);
      expect(composer.paused, isFalse);
      native.ready();
      native.finalAndEnd('second part.');
      await tester.pump();
      await composer.settle();

      expect(text.text, 'Draft: first part. second part.');
      expect(composer.paused, isTrue);
      expect(native.count('recognizeOnce'), 2);
      final calls = native.calls
          .where((c) => c.method == 'recognizeOnce')
          .toList();
      expect(calls[0].args['generation'], 1);
      expect(calls[0].args['pauseForMs'], 8000);
      expect(calls[1].args['generation'], 2);
      expect(calls[1].args['pauseForMs'], 8000);

      composer.dispose();
      text.dispose();
      await tester.pump();
      await native.stream.close();
    },
  );

  testWidgets(
    'Android adapter no-speech, empty, error, deadline, and native stopped never enter paused',
    (tester) async {
      final native = FakeHandsFreeVoicePlatform();
      final adapter = AndroidVoiceComposerAdapter(
        platform: native,
        ownerId: 'manual',
      );
      final text = TextEditingController(text: 'Keep');
      final composer = VoiceComposerController(
        textController: text,
        adapter: adapter,
      );

      // 1. noSpeech without prior speech
      expect(await composer.start(), isTrue);
      native.ready();
      native.emit('recognitionEnded', {
        'reason': 'noSpeech',
        'hadNativeFinal': false,
      });
      await tester.pump();
      expect(composer.listening, isFalse);
      expect(composer.paused, isFalse);
      expect(composer.status, isNull);
      expect(text.text, 'Keep');

      // 2. empty native final without prior speech
      expect(await composer.start(), isTrue);
      native.ready();
      native.finalAndEnd('');
      await tester.pump();
      await composer.settle();
      expect(composer.listening, isFalse);
      expect(composer.paused, isFalse);
      expect(composer.status, isNull);
      expect(text.text, 'Keep');

      // 3. deadline after partial speech is an error, not a paused continuation
      expect(await composer.start(), isTrue);
      native.ready();
      native.emit('speechResult', {'transcript': 'partial', 'isFinal': false});
      native.emit('recognitionEnded', {
        'reason': 'deadline',
        'hadNativeFinal': false,
      });
      await tester.pump();
      expect(composer.listening, isFalse);
      expect(composer.paused, isFalse);
      expect(composer.status, 'Speech recognition is unavailable');

      // 4. native stopped (e.g. background revocation) after partial is not paused
      expect(await composer.start(), isTrue);
      native.ready();
      native.emit('speechResult', {'transcript': 'more', 'isFinal': false});
      native.emit('stopped', {'reason': 'background'});
      await tester.pump();
      expect(composer.listening, isFalse);
      expect(composer.paused, isFalse);

      // 5. partial + natural empty end retains draft and enters paused
      expect(await composer.start(), isTrue);
      native.ready();
      native.emit('speechResult', {'transcript': 'spoken', 'isFinal': false});
      native.emit('recognitionEnded', {
        'reason': 'empty',
        'hadNativeFinal': false,
      });
      await tester.pump();
      expect(composer.listening, isFalse);
      expect(composer.paused, isTrue);

      composer.dispose();
      text.dispose();
      await tester.pump();
      await native.stream.close();
    },
  );

  testWidgets(
    'SpeechToTextVoiceComposerAdapter passes 8s pauseFor and supports natural pause + continue',
    (tester) async {
      final stt = _FakeSpeechToText();
      final adapter = SpeechToTextVoiceComposerAdapter(speechToText: stt);
      final text = TextEditingController(text: 'Hello');
      final composer = VoiceComposerController(
        textController: text,
        adapter: adapter,
      );
      addTearDown(() {
        composer.dispose();
        text.dispose();
      });

      expect(await composer.start(localeId: 'en_AU'), isTrue);
      expect(stt.lastOptions, isNotNull);
      expect(stt.lastOptions!.pauseFor, const Duration(seconds: 8));
      expect(stt.lastOptions!.listenFor, const Duration(seconds: 60));
      expect(stt.lastOptions!.listenMode, ListenMode.dictation);
      expect(stt.lastOptions!.partialResults, isTrue);
      expect(stt.lastOptions!.localeId, 'en_AU');

      stt.emitResult('world', isFinal: true);
      await tester.pump();
      await composer.settle();
      expect(text.text, 'Hello world');
      expect(composer.listening, isFalse);
      expect(composer.paused, isTrue);
      expect(stt.listenCount, 1);

      expect(await composer.start(localeId: 'en_AU'), isTrue);
      expect(stt.listenCount, 2);
      stt.emitResult('again', isFinal: true);
      await tester.pump();
      await composer.settle();
      expect(text.text, 'Hello world again');
      expect(composer.paused, isTrue);
    },
  );

  group('real SpeechToText 7.5.0 method-channel ordering', () {
    testWidgets(
      'partial -> notListening -> corrected final -> done preserves owned replacement and pauses without reentering stop',
      (tester) async {
        final channel = _MockSpeechToTextChannel()..attach();
        addTearDown(channel.detach);
        final stt = SpeechToText.withMethodChannel();
        final adapter = SpeechToTextVoiceComposerAdapter(speechToText: stt);
        final text = TextEditingController.fromValue(
          const TextEditingValue(
            text: 'Alpha old omega',
            selection: TextSelection(baseOffset: 6, extentOffset: 9),
          ),
        );
        final composer = VoiceComposerController(
          textController: text,
          adapter: adapter,
        );
        addTearDown(() {
          composer.dispose();
          text.dispose();
        });

        expect(await composer.start(localeId: 'en_AU'), isTrue);
        await channel.emitStatus('listening');
        await channel.emitResult('hel lo', isFinal: false);
        expect(text.text, 'Alpha hel lo omega');

        // Swift speechRecognitionTaskFinishedReadingAudio emits notListening
        // before didFinishRecognition delivers the final transcript.
        await channel.emitStatus('notListening');
        await tester.pump();
        expect(composer.listening, isTrue);
        expect(composer.paused, isFalse);
        expect(await composer.start(), isFalse); // Capture cannot reopen yet.

        await channel.emitResult('hello world', isFinal: true);
        await channel.emitStatus('done');
        await tester.pump();
        await composer.settle();

        expect(text.text, 'Alpha hello world omega');
        expect(composer.listening, isFalse);
        expect(composer.paused, isTrue);
        expect(channel.listenCalls, 1);
        expect(channel.stopCalls, 1);

        // Extra stop after natural final must not deadlock or reenter plugin stop.
        await adapter.stop();
        await composer.stop();
        expect(channel.stopCalls, 1);
        await tester.pump(const Duration(seconds: 4));
      },
    );

    testWidgets(
      'no partial -> notListening -> final -> done inserts final transcript cleanly',
      (tester) async {
        final channel = _MockSpeechToTextChannel()..attach();
        addTearDown(channel.detach);
        final stt = SpeechToText.withMethodChannel();
        final adapter = SpeechToTextVoiceComposerAdapter(speechToText: stt);
        final text = TextEditingController.fromValue(
          const TextEditingValue(
            text: 'Draft:',
            selection: TextSelection.collapsed(offset: 6),
          ),
        );
        final composer = VoiceComposerController(
          textController: text,
          adapter: adapter,
        );
        addTearDown(() {
          composer.dispose();
          text.dispose();
        });

        expect(await composer.start(), isTrue);
        await channel.emitStatus('listening');
        await channel.emitStatus('notListening');
        await tester.pump();
        expect(composer.listening, isTrue);
        expect(text.text, 'Draft:');

        await channel.emitResult('only final words', isFinal: true);
        await channel.emitStatus('done');
        await tester.pump();
        await composer.settle();

        expect(text.text, 'Draft: only final words');
        expect(composer.listening, isFalse);
        expect(composer.paused, isTrue);
        expect(channel.listenCalls, 1);
        await tester.pump(const Duration(seconds: 4));
      },
    );

    testWidgets(
      'explicit Stop waits past platform Stop ACK for delayed corrected final and no-partial final',
      (tester) async {
        final channel = _MockSpeechToTextChannel()..attach();
        addTearDown(channel.detach);
        final stt = SpeechToText.withMethodChannel();
        final adapter = SpeechToTextVoiceComposerAdapter(speechToText: stt);
        final text = TextEditingController.fromValue(
          const TextEditingValue(
            text: 'Base',
            selection: TextSelection.collapsed(offset: 4),
          ),
        );
        final composer = VoiceComposerController(
          textController: text,
          adapter: adapter,
        );
        addTearDown(() {
          composer.dispose();
          text.dispose();
        });

        // 1) Partial -> explicit Stop -> platform stop ACK + notListening + done (held by plugin) -> delayed corrected final.
        expect(await composer.start(), isTrue);
        await channel.emitStatus('listening');
        await channel.emitResult('interim', isFinal: false);
        expect(text.text, 'Base interim');

        var stopDone = false;
        final stopFuture = composer.stop().then((_) => stopDone = true);
        await tester.pump();
        // Platform stop ACK already returned, but final has not arrived yet.
        expect(channel.stopCalls, 1);
        expect(stopDone, isFalse);
        expect(composer.listening, isTrue);
        expect(await composer.start(), isFalse);

        // Concurrent Stop must join without reentering plugin stop.
        final secondStop = composer.stop();
        await tester.pump();
        expect(channel.stopCalls, 1);

        await channel.emitStatus('notListening');
        await channel.emitStatus('done'); // Real plugin holds done until final.
        await tester.pump(const Duration(milliseconds: 200));
        expect(stopDone, isFalse);

        await channel.emitResult('corrected final', isFinal: true);
        await stopFuture;
        await secondStop;
        await tester.pump();

        expect(stopDone, isTrue);
        expect(text.text, 'Base corrected final');
        expect(composer.listening, isFalse);
        expect(composer.paused, isFalse);

        // 2) No partial -> explicit Stop -> platform stop ACK -> delayed final.
        expect(await composer.start(), isTrue);
        await channel.emitStatus('listening');
        stopDone = false;
        final stopNoPartial = composer.stop().then((_) => stopDone = true);
        await tester.pump();
        expect(stopDone, isFalse);

        await channel.emitStatus('notListening');
        await channel.emitStatus('done');
        await tester.pump(const Duration(milliseconds: 100));
        await channel.emitResult('late solo final', isFinal: true);
        await stopNoPartial;
        await tester.pump();

        expect(stopDone, isTrue);
        expect(text.text, 'Base corrected final late solo final');
        expect(composer.listening, isFalse);
        expect(composer.paused, isFalse);
        await tester.pump(const Duration(seconds: 4));
      },
    );

    testWidgets(
      'cancellation/generation revocation rejects old result while new turn is active',
      (tester) async {
        final channel = _MockSpeechToTextChannel()..attach();
        addTearDown(channel.detach);
        final stt = SpeechToText.withMethodChannel();
        final adapter = SpeechToTextVoiceComposerAdapter(speechToText: stt);
        final text = TextEditingController.fromValue(
          const TextEditingValue(
            text: 'Keep',
            selection: TextSelection.collapsed(offset: 4),
          ),
        );
        final composer = VoiceComposerController(
          textController: text,
          adapter: adapter,
        );
        addTearDown(() {
          composer.dispose();
          text.dispose();
        });

        // Turn 1 enters pending-final via notListening, then is cancelled.
        expect(await composer.start(), isTrue);
        await channel.emitStatus('listening');
        await channel.emitResult('turn one draft', isFinal: false);
        await channel.emitStatus('notListening');
        await tester.pump();
        expect(text.text, 'Keep turn one draft');

        await composer.cancel();
        expect(text.text, 'Keep');
        expect(composer.listening, isFalse);

        // Late result from cancelled Turn 1 is rejected.
        await channel.emitResult('stale turn one', isFinal: true);
        await tester.pump();
        expect(text.text, 'Keep');

        // Turn 2 starts; stale adapter callback from Turn 1 cannot touch Turn 2.
        expect(await composer.start(), isTrue);
        await channel.emitStatus('listening');
        await channel.emitResult('turn two', isFinal: false);
        expect(text.text, 'Keep turn two');
        await channel.emitResult('turn two final', isFinal: true);
        await channel.emitStatus('done');
        await tester.pump();
        await composer.settle();
        expect(text.text, 'Keep turn two final');
        expect(composer.paused, isTrue);
        await tester.pump(const Duration(seconds: 4));

        // Direct SpeechToTextVoiceComposerAdapter generation isolation:
        // stale Turn 1 plugin result callback firing during active Turn 2 is rejected.
        final retainingStt = _FakeSpeechToText();
        final isolatedAdapter = SpeechToTextVoiceComposerAdapter(
          speechToText: retainingStt,
        );
        final isolatedText = TextEditingController(text: 'Base');
        final isolatedComposer = VoiceComposerController(
          textController: isolatedText,
          adapter: isolatedAdapter,
        );
        addTearDown(() {
          isolatedComposer.dispose();
          isolatedText.dispose();
        });

        expect(await isolatedComposer.start(), isTrue);
        final turn1Callback = retainingStt.callbacks.last;
        turn1Callback(
          SpeechRecognitionResult(
            [SpeechRecognitionWords('gen1 partial', null, 1.0)],
            ResultType.partial.value,
          ),
        );
        retainingStt.emitStatus('notListening');
        await isolatedComposer.cancel();
        expect(isolatedText.text, 'Base');

        expect(await isolatedComposer.start(), isTrue);
        // Fire stale Turn 1 final while Turn 2 is active.
        turn1Callback(
          SpeechRecognitionResult(
            [SpeechRecognitionWords('stale gen1 final', null, 1.0)],
            ResultType.finalResult.value,
          ),
        );
        await tester.pump();
        expect(isolatedComposer.listening, isTrue);
        expect(isolatedText.text, 'Base');

        retainingStt.emitResult('fresh gen2 final', isFinal: true);
        await tester.pump();
        await isolatedComposer.settle();
        expect(isolatedText.text, 'Base fresh gen2 final');
        expect(isolatedComposer.paused, isTrue);
      },
    );

    testWidgets(
      'bounded terminal failure cleanup handles no-result, stalled partial, error, and held plugin stop + cancel/dispose',
      (tester) async {
        final channel = _MockSpeechToTextChannel()..attach();
        addTearDown(channel.detach);
        final stt = SpeechToText.withMethodChannel();
        final adapter = SpeechToTextVoiceComposerAdapter(speechToText: stt);
        final text = TextEditingController.fromValue(
          const TextEditingValue(
            text: 'Manual',
            selection: TextSelection.collapsed(offset: 6),
          ),
        );
        final composer = VoiceComposerController(
          textController: text,
          adapter: adapter,
        );
        addTearDown(() {
          composer.dispose();
          text.dispose();
        });

        // 1) No partial -> notListening -> neither final nor done arrives -> bounded cleanup manufactures nothing.
        expect(await composer.start(), isTrue);
        await channel.emitStatus('listening');
        await channel.emitStatus('notListening');
        await tester.pump(const Duration(milliseconds: 500));
        expect(composer.listening, isTrue);

        await tester.pump(const Duration(seconds: 3));
        expect(composer.listening, isFalse);
        expect(composer.paused, isFalse);
        expect(text.text, 'Manual');
        await channel.emitResult('too late', isFinal: true);
        expect(text.text, 'Manual');

        // 2) Explicit Stop with no partial and doneNoResult resolves immediately.
        expect(await composer.start(), isTrue);
        await channel.emitStatus('listening');
        var stopDone = false;
        final stopNoResult = composer.stop().then((_) => stopDone = true);
        await tester.pump();
        expect(stopDone, isFalse);
        await channel.emitStatus('doneNoResult');
        await stopNoResult;
        await tester.pump();
        expect(stopDone, isTrue);
        expect(text.text, 'Manual');
        expect(composer.listening, isFalse);
        expect(composer.paused, isFalse);

        // 3) Partial -> notListening -> error resolves immediately without waiting for deadline.
        expect(await composer.start(), isTrue);
        await channel.emitStatus('listening');
        await channel.emitResult('partial kept', isFinal: false);
        await channel.emitStatus('notListening');
        await channel.emitError('error_network', permanent: true);
        await tester.pump();
        expect(composer.listening, isFalse);
        expect(composer.paused, isFalse);
        expect(composer.status, 'error_network');
        expect(text.text, 'Manual partial kept');

        // 4) Held plugin stop + cancel does not deadlock and restores snapshot.
        expect(await composer.start(), isTrue);
        await channel.emitStatus('listening');
        await channel.emitResult('discard me', isFinal: false);
        final stopGate = Completer<void>();
        channel.stopGate = stopGate;
        var heldStopCompleted = false;
        final heldStop = composer.stop().then((_) => heldStopCompleted = true);
        await tester.pump();
        expect(heldStopCompleted, isFalse);

        await composer.cancel();
        await heldStop;
        await tester.pump();
        expect(heldStopCompleted, isTrue);
        expect(text.text, 'Manual partial kept');
        expect(composer.listening, isFalse);
        stopGate.complete();
        channel.stopGate = null;

        // 5) Explicit Stop -> platform Stop ACK -> no final and no done -> bounded cleanup completes Stop cleanly.
        expect(await composer.start(), isTrue);
        await channel.emitStatus('listening');
        var stalledStopDone = false;
        final stalledStop = composer.stop().then((_) => stalledStopDone = true);
        await tester.pump();
        expect(stalledStopDone, isFalse);
        await tester.pump(const Duration(seconds: 3));
        await stalledStop;
        expect(stalledStopDone, isTrue);
        expect(composer.listening, isFalse);
        expect(composer.paused, isFalse);
        expect(text.text, 'Manual partial kept');

        // 6) Stalled partial -> notListening -> no final/done -> bounded cleanup keeps partial editable and rejects late final.
        expect(await composer.start(), isTrue);
        await channel.emitStatus('listening');
        await channel.emitResult('stalled draft', isFinal: false);
        await channel.emitStatus('notListening');
        await tester.pump(const Duration(seconds: 3));
        expect(composer.listening, isFalse);
        expect(composer.paused, isFalse);
        expect(text.text, 'Manual partial kept stalled draft');
        await channel.emitResult('too late after stalled partial', isFinal: true);
        expect(text.text, 'Manual partial kept stalled draft');

        // 7) Dispose during held plugin stop unblocks stop cleanly even if plugin stop later rejects.
        final disposeStopGate = Completer<void>();
        channel.stopGate = disposeStopGate;
        final disposeText = TextEditingController(text: 'Temp');
        final disposeStt = SpeechToText.withMethodChannel();
        final disposeAdapter = SpeechToTextVoiceComposerAdapter(
          speechToText: disposeStt,
        );
        final disposeComposer = VoiceComposerController(
          textController: disposeText,
          adapter: disposeAdapter,
        );
        addTearDown(disposeText.dispose);
        expect(await disposeComposer.start(), isTrue);
        await channel.emitStatus('listening');
        var disposedStopCompleted = false;
        final disposedStop = disposeComposer.stop().then(
          (_) => disposedStopCompleted = true,
        );
        await tester.pump();
        expect(disposedStopCompleted, isFalse);

        disposeComposer.dispose();
        await disposedStop;
        expect(disposedStopCompleted, isTrue);
        disposeStopGate.completeError(PlatformException(code: 'late_stop_err'));
        channel.stopGate = null;
        await tester.pump(const Duration(seconds: 4));
      },
    );
  });
}

class _MockSpeechToTextChannel {
  static const _channel = MethodChannel('plugin.csdcorp.com/speech_to_text');

  int listenCalls = 0;
  int stopCalls = 0;
  int cancelCalls = 0;
  Completer<void>? stopGate;

  void attach() {
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(_channel, (call) async {
          switch (call.method) {
            case 'has_permission':
              return true;
            case 'initialize':
              return true;
            case 'listen':
              listenCalls += 1;
              return true;
            case 'stop':
              stopCalls += 1;
              final gate = stopGate;
              if (gate != null) await gate.future;
              return true;
            case 'cancel':
              cancelCalls += 1;
              return true;
            default:
              return null;
          }
        });
  }

  void detach() {
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(_channel, null);
  }

  Future<void> emitStatus(String status) => _send('notifyStatus', status);

  Future<void> emitResult(String words, {required bool isFinal}) => _send(
    'textRecognition',
    jsonEncode({
      'alternates': [
        {'recognizedWords': words, 'confidence': 0.95},
      ],
      'finalResult': isFinal,
      'resultType': isFinal
          ? ResultType.finalResult.value
          : ResultType.partial.value,
    }),
  );

  Future<void> emitError(String message, {bool permanent = true}) => _send(
    'notifyError',
    jsonEncode({'errorMsg': message, 'permanent': permanent}),
  );

  Future<void> _send(String method, Object? arguments) async {
    final data = const StandardMethodCodec().encodeMethodCall(
      MethodCall(method, arguments),
    );
    await TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .handlePlatformMessage(_channel.name, data, (_) {});
  }
}

class _FakeSpeechToText implements SpeechToText {
  SpeechListenOptions? lastOptions;
  SpeechStatusListener? _onStatus;
  SpeechResultListener? _onResult;
  final callbacks = <SpeechResultListener>[];
  int listenCount = 0;
  int stopCount = 0;
  int cancelCount = 0;

  @override
  Future<bool> get hasPermission async => true;

  @override
  Future<bool> initialize({
    SpeechErrorListener? onError,
    SpeechStatusListener? onStatus,
    debugLogging = false,
    Duration finalTimeout = SpeechToText.defaultFinalTimeout,
    List<SpeechConfigOption>? options,
  }) async {
    _onStatus = onStatus;
    return true;
  }

  @override
  Future<dynamic> listen({
    SpeechResultListener? onResult,
    Duration? listenFor,
    Duration? pauseFor,
    String? localeId,
    SpeechSoundLevelChange? onSoundLevelChange,
    dynamic cancelOnError = false,
    dynamic partialResults = true,
    dynamic onDevice = false,
    ListenMode listenMode = ListenMode.confirmation,
    dynamic sampleRate = 0,
    SpeechListenOptions? listenOptions,
  }) async {
    listenCount += 1;
    lastOptions = listenOptions;
    _onResult = onResult;
    if (onResult != null) callbacks.add(onResult);
    _onStatus?.call('listening');
  }

  @override
  Future<void> stop() async {
    stopCount += 1;
    _onStatus?.call('done');
  }

  @override
  Future<void> cancel() async {
    cancelCount += 1;
    _onStatus?.call('notListening');
  }

  void emitStatus(String status) {
    _onStatus?.call(status);
  }

  void emitResult(String words, {required bool isFinal}) {
    _onResult?.call(
      SpeechRecognitionResult(
        [SpeechRecognitionWords(words, null, 1.0)],
        isFinal ? ResultType.finalResult.value : ResultType.partial.value,
      ),
    );
  }

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}
