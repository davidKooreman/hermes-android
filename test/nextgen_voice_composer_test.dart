import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:hermes_android/core/controllers/hands_free_conversation_controller.dart'
    show HandsFreeSpeechOutcome;
import 'package:hermes_android/core/models/attachment_draft.dart';
import 'package:hermes_android/core/services/android_voice_composer_adapter.dart';
import 'package:hermes_android/core/services/connection_manager.dart';
import 'package:hermes_android/core/services/hands_free_speech.dart';
import 'package:hermes_android/core/services/remote_workspace.dart';
import 'package:hermes_android/core/services/voice_composer_adapter.dart';
import 'package:hermes_android/core/services/ws_client.dart';
import 'package:hermes_android/core/widgets/voice_composer_controls.dart';
import 'package:hermes_android/l10n/app_localizations.dart';
import 'package:hermes_android/nextgen/data/chat_controller.dart';
import 'package:hermes_android/nextgen/data/nextgen_gateway.dart';
import 'package:hermes_android/nextgen/data/read_aloud.dart';
import 'package:hermes_android/nextgen/nextgen_preferences.dart';
import 'package:hermes_android/nextgen/theme/nextgen_theme.dart';
import 'package:hermes_android/nextgen/ui/chat_view.dart';
import 'package:hermes_android/nextgen/ui/nextgen_scope.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'support/fake_hands_free_voice.dart';
import 'support/fake_voice_composer_adapter.dart';

class _RecordingChatController extends NgChatController {
  _RecordingChatController(super.gateway, {super.sessionId});

  final submitted = <String>[];

  @override
  Future<bool> send(
    String text, {
    List<AttachmentDraft> attachments = const [],
    String? composerImageText,
    String? submissionId,
    String? display,
    bool hidden = false,
    WorkspaceTarget? fleetTarget,
    Map<String, Object> promptParams = const {},
  }) async {
    submitted.add(text);
    return true;
  }
}

class _StubGateway extends NextGenGateway {
  _StubGateway(super.connection);

  @override
  Future<Map<String, dynamic>> call(
    String method,
    Map<String, dynamic> params, {
    Duration timeout = const Duration(seconds: 30),
  }) async => <String, dynamic>{};

  @override
  Future<WsClient> connected({
    Duration timeout = const Duration(seconds: 20),
  }) async => throw StateError('not connected');

  @override
  Stream<StreamEvent> get events => const Stream.empty();
}

Future<_RecordingChatController> _pumpNextGen(
  WidgetTester tester, {
  required VoiceComposerAdapter voice,
  double textScale = 1,
  List<Map<String, dynamic>> history = const [],
  NgReadAloud Function()? readAloudFactory,
}) async {
  SharedPreferences.setMockInitialValues({});
  final prefs = await SharedPreferences.getInstance();
  final conn = SavedConnection(
    id: 'ng-voice-test',
    label: 'Test',
    host: '127.0.0.1',
    port: 8642,
    apiKey: 'test-key',
  );
  final gateway = _StubGateway(conn);
  final chat = _RecordingChatController(gateway, sessionId: 's1');
  if (history.isNotEmpty) {
    chat.debugApplyHistory(history);
  }
  addTearDown(() {
    chat.dispose();
    gateway.dispose();
  });

  await tester.pumpWidget(
    MaterialApp(
      locale: const Locale('en'),
      localizationsDelegates: AppLocalizations.localizationsDelegates,
      supportedLocales: AppLocalizations.supportedLocales,
      theme: nextGenTheme(Brightness.light, NextGenLook.instance),
      builder: (context, child) => MediaQuery(
        data: MediaQuery.of(
          context,
        ).copyWith(textScaler: TextScaler.linear(textScale)),
        child: child!,
      ),
      home: NgScope(
        connManager: ConnectionManager(prefs),
        gateway: gateway,
        connections: [conn],
        switchTo: (_) async {},
        addGateway: () async {},
        signOut: (_) async {},
        reload: () async {},
        signInAgain: () async {},
        child: Scaffold(
          body: NgChatView(
            chat: chat,
            onOpenSidebar: () {},
            onNewChat: () {},
            voiceComposerAdapter: voice,
            readAloudFactory: readAloudFactory,
          ),
        ),
      ),
    ),
  );
  await tester.pump(const Duration(milliseconds: 250));
  return chat;
}

void main() {
  testWidgets(
    'NextGen natural pause shows continuation, explicit tap appends draft, explicit Send submits once',
    (tester) async {
      final native = FakeHandsFreeVoicePlatform();
      final adapter = AndroidVoiceComposerAdapter(
        platform: native,
        ownerId: 'ng-manual',
      );
      final chat = await _pumpNextGen(tester, voice: adapter);
      final field = tester.widget<TextField>(
        find.byKey(const ValueKey('ng-composer-field')),
      );

      await tester.enterText(
        find.byKey(const ValueKey('ng-composer-field')),
        'Prefix.',
      );
      await tester.pump();

      await tester.tap(find.byTooltip('Dictate'));
      await tester.pump();
      native.ready();
      native.finalAndEnd('Part one.');
      await tester.pump();

      expect(field.controller!.text, 'Prefix. Part one.');
      expect(
        find.byKey(VoiceComposerPausedIndicator.indicatorKey),
        findsOneWidget,
      );
      expect(
        find.text('Dictation paused — tap to continue'),
        findsOneWidget,
      );
      expect(native.count('recognizeOnce'), 1);
      expect(
        native.calls
            .where((c) => c.method == 'recognizeOnce')
            .single
            .args['pauseForMs'],
        8000,
      );
      expect(chat.submitted, isEmpty);

      await tester.tap(find.byKey(VoiceComposerPausedIndicator.continueKey));
      await tester.pump();
      native.ready();
      native.finalAndEnd('Part two.');
      await tester.pump();

      expect(field.controller!.text, 'Prefix. Part one. Part two.');
      expect(native.count('recognizeOnce'), 2);
      expect(chat.submitted, isEmpty);

      await tester.tap(find.byTooltip('Send'));
      await tester.pump();
      expect(chat.submitted, ['Prefix. Part one. Part two.']);
      expect(
        find.byKey(VoiceComposerPausedIndicator.indicatorKey),
        findsNothing,
      );
      await native.stream.close();
    },
  );

  testWidgets(
    'NextGen explicit Stop, Cancel, empty/no-speech, and background lifecycle never show stale paused UI',
    (tester) async {
      final voice = FakeVoiceComposerAdapter(
        finalTranscriptOnStop: 'final on stop',
      );
      final chat = await _pumpNextGen(tester, voice: voice);
      final field = tester.widget<TextField>(
        find.byKey(const ValueKey('ng-composer-field')),
      );

      // Explicit Stop keeps final transcript and does not enter paused state.
      await tester.enterText(
        find.byKey(const ValueKey('ng-composer-field')),
        'Start',
      );
      await tester.tap(find.byTooltip('Dictate'));
      await tester.pump();
      expect(find.byKey(VoiceComposerIndicator.indicatorKey), findsOneWidget);
      await tester.tap(find.byKey(VoiceComposerIndicator.stopKey));
      await tester.pump();
      expect(field.controller!.text, 'Start final on stop');
      expect(
        find.byKey(VoiceComposerPausedIndicator.indicatorKey),
        findsNothing,
      );

      // Explicit Cancel restores draft and does not enter paused state.
      await tester.tap(find.byTooltip('Dictate'));
      await tester.pump();
      voice.emitPartial('revert me');
      await tester.pump();
      expect(field.controller!.text, 'Start final on stop revert me');
      await tester.tap(find.byKey(VoiceComposerIndicator.cancelKey));
      await tester.pump();
      expect(field.controller!.text, 'Start final on stop');
      expect(
        find.byKey(VoiceComposerPausedIndicator.indicatorKey),
        findsNothing,
      );

      // Empty / no-speech natural end does not show paused indicator.
      await tester.tap(find.byTooltip('Dictate'));
      await tester.pump();
      voice.emitStatus('done');
      await tester.pump();
      expect(
        find.byKey(VoiceComposerPausedIndicator.indicatorKey),
        findsNothing,
      );

      // Background clears paused state and never auto-restarts on resume.
      await tester.tap(find.byTooltip('Dictate'));
      await tester.pump();
      voice.emitFinal('more');
      await tester.pump();
      expect(
        find.byKey(VoiceComposerPausedIndicator.indicatorKey),
        findsOneWidget,
      );
      final listensBeforeBackground = voice.listenCount;
      tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.inactive);
      tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.hidden);
      tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.paused);
      await tester.pump();
      expect(
        find.byKey(VoiceComposerPausedIndicator.indicatorKey),
        findsNothing,
      );
      tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.hidden);
      tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.inactive);
      tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
      await tester.pump();
      expect(voice.listenCount, listensBeforeBackground);
      expect(chat.submitted, isEmpty);
    },
  );

  testWidgets(
    'NextGen continuation UI and controls stay accessible at narrow width and 2x text scale',
    (tester) async {
      tester.view.physicalSize = const Size(320, 700);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);
      final voice = FakeVoiceComposerAdapter();
      final semantics = tester.ensureSemantics();

      await _pumpNextGen(tester, voice: voice, textScale: 2);

      await tester.tap(find.byTooltip('Dictate'));
      await tester.pump();
      expect(find.byKey(VoiceComposerIndicator.indicatorKey), findsOneWidget);
      expect(find.bySemanticsLabel('Stop voice input'), findsOneWidget);
      expect(find.bySemanticsLabel('Cancel voice input'), findsOneWidget);
      expect(tester.takeException(), isNull);

      voice.emitFinal('Narrow dictation');
      await tester.pump();
      expect(
        find.bySemanticsLabel('Dictation paused — tap to continue'),
        findsOneWidget,
      );
      expect(find.bySemanticsLabel('Dismiss'), findsOneWidget);
      expect(find.byTooltip('Dictate'), findsOneWidget);
      expect(find.byTooltip('Attach'), findsOneWidget);
      expect(find.byTooltip('Send'), findsOneWidget);
      expect(tester.takeException(), isNull);

      await tester.tap(
        find.bySemanticsLabel('Dictation paused — tap to continue'),
      );
      await tester.pump();
      expect(voice.listenCount, 2);
      expect(tester.takeException(), isNull);

      await tester.tap(find.byKey(VoiceComposerIndicator.cancelKey));
      await tester.pump();
      expect(tester.takeException(), isNull);
      semantics.dispose();
    },
  );

  testWidgets(
    'NextGen read-aloud revokes pending Dictate initialize/permission without mic acquisition and preserves active Stop semantics',
    (tester) async {
      const ttsChannel = MethodChannel('flutter_tts');
      final messenger =
          TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
      messenger.setMockMethodCallHandler(ttsChannel, (call) async {
        return switch (call.method) {
          'getMaxSpeechInputLength' => 4000,
          _ => 1,
        };
      });
      addTearDown(() => messenger.setMockMethodCallHandler(ttsChannel, null));

      final initGate = Completer<bool>();
      final voice = _HeldInitializeVoiceAdapter(initGate: initGate);
      final speaker = _GatedReplySpeaker();
      final readAloud = NgReadAloud(speaker: speaker);

      await _pumpNextGen(
        tester,
        voice: voice,
        history: const [
          {'role': 'user', 'content': 'Hi'},
          {'role': 'assistant', 'content': 'Read this reply aloud.'},
        ],
        readAloudFactory: () => readAloud,
      );
      final field = tester.widget<TextField>(
        find.byKey(const ValueKey('ng-composer-field')),
      );

      // 1) Hold initialize/permission, start Dictate, edit draft, start read-aloud, release initialize.
      await tester.enterText(
        find.byKey(const ValueKey('ng-composer-field')),
        'Initial draft',
      );
      await tester.pump();

      await tester.tap(find.byTooltip('Dictate'));
      await tester.pump();
      expect(voice.initializeCount, 1);
      expect(voice.listenCount, 0);

      // Newer draft typed while permission/initialize is pending must never be overwritten.
      await tester.enterText(
        find.byKey(const ValueKey('ng-composer-field')),
        'Newer manual draft',
      );
      await tester.pump();

      // Start read-aloud (readingKey notification fires _onReadAloud).
      await tester.tap(find.byTooltip('Read aloud'));
      await tester.pump();
      await tester.pump();
      expect(readAloud.readingKey, isNotNull);
      expect(speaker.spoken, ['Read this reply aloud.']);

      // Release delayed initialize: must NOT acquire mic or call listen.
      initGate.complete(true);
      await tester.pump();
      await tester.pump();

      expect(voice.listenCount, 0);
      expect(readAloud.readingKey, isNotNull);
      expect(find.byKey(VoiceComposerIndicator.indicatorKey), findsNothing);
      expect(field.controller!.text, 'Newer manual draft');

      // Stop read-aloud before verifying active dictation Stop semantics.
      await tester.tap(find.byTooltip('Stop'));
      await tester.pump();
      await tester.pump();
      expect(readAloud.readingKey, isNull);

      // 2) Active dictation session interrupted by read-aloud preserves Stop semantics (keeps dictated draft).
      voice.initGate = null;
      voice.finalTranscriptOnStop = 'kept on stop';
      await tester.tap(find.byTooltip('Dictate'));
      await tester.pump();
      expect(voice.listenCount, 1);
      expect(find.byKey(VoiceComposerIndicator.indicatorKey), findsOneWidget);

      voice.emitPartial('interim words');
      await tester.pump();
      expect(field.controller!.text, 'Newer manual draft interim words');

      final cancelsBefore = voice.cancelCount;
      await tester.tap(find.byTooltip('Read aloud'));
      await tester.pump();
      await tester.pump();

      expect(readAloud.readingKey, isNotNull);
      expect(voice.stopCount, 1);
      expect(voice.cancelCount, cancelsBefore);
      expect(field.controller!.text, 'Newer manual draft kept on stop');
      expect(find.byKey(VoiceComposerIndicator.indicatorKey), findsNothing);
      expect(
        find.byKey(VoiceComposerPausedIndicator.indicatorKey),
        findsNothing,
      );

      // Cleanly unmount so NgChatView disposes its owned readAloud controller.
      await tester.pumpWidget(const SizedBox());
    },
  );
}

class _HeldInitializeVoiceAdapter extends FakeVoiceComposerAdapter {
  Completer<bool>? initGate;

  _HeldInitializeVoiceAdapter({this.initGate});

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
}

class _GatedReplySpeaker implements VoiceReplySpeaker {
  final spoken = <String>[];
  Completer<HandsFreeSpeechOutcome>? gate;

  @override
  Future<bool> prepare() async => true;

  @override
  Future<HandsFreeSpeechOutcome> speak(
    String text, {
    required bool Function() isCurrent,
  }) {
    spoken.add(text);
    if (!isCurrent()) return Future.value(HandsFreeSpeechOutcome.canceled);
    final c = gate = Completer<HandsFreeSpeechOutcome>();
    return c.future;
  }

  @override
  Future<void> stop() async {
    final c = gate;
    gate = null;
    if (c != null && !c.isCompleted) {
      c.complete(HandsFreeSpeechOutcome.canceled);
    }
  }
}
