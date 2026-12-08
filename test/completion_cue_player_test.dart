import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:hermes_android/core/services/completion_cue_player.dart';
import 'package:hermes_android/core/services/completion_tones.dart';
import 'package:hermes_android/core/services/gateway_turn_application_controller.dart';
import 'package:hermes_android/core/services/notification_prefs.dart';
import 'package:hermes_android/core/services/ws_client.dart';
import 'package:hermes_android/nextgen/data/chat_controller.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'normal_gateway_alias_handoff_wire_test.dart'
    show BindingServer, send, until;
import 'support/parallel_workspace_fixture.dart';

class _Recorder implements CompletionCueOutput {
  final played = <Uint8List>[];
  @override
  Future<void> play(Uint8List wav) async => played.add(wav);
}

void _choose(WindowsCompletionSound sound, {bool mute = false}) {
  notificationPrefs.value = NotificationPrefs.defaults.copyWith(
    completionSound: sound,
    muteAppSounds: mute,
  );
}

void main() {
  late _Recorder cue;
  setUp(() {
    SharedPreferences.setMockInitialValues({});
    notificationPrefs.value = NotificationPrefs.defaults;
    cue = _Recorder();
    CompletionCuePlayer.instance.debugOutput = cue;
  });
  tearDown(() {
    notificationPrefs.value = NotificationPrefs.defaults;
    CompletionCuePlayer.instance.debugOutput = null;
  });

  testWidgets('the in-app cue follows the sound choice, Silent and the mute', (
    tester,
  ) async {
    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
    final player = CompletionCuePlayer.instance;
    for (final (sound, tone) in [
      (WindowsCompletionSound.system, CompletionTone.chime),
      (WindowsCompletionSound.mail, CompletionTone.mail),
      (WindowsCompletionSound.reminder, CompletionTone.reminder),
    ]) {
      _choose(sound);
      player.turnFinished('c|${sound.name}');
      expect(cue.played.last, completionToneWav(tone), reason: sound.name);
    }
    expect(cue.played, hasLength(3));
    _choose(WindowsCompletionSound.silent);
    player.turnFinished('c|silent');
    _choose(WindowsCompletionSound.mail, mute: true);
    player.turnFinished('c|muted');
    expect(cue.played, hasLength(3), reason: 'Silent and the mute play none');
    // One chat's turn end reported twice plays once; another chat plays.
    _choose(WindowsCompletionSound.mail);
    player.turnFinished('c|twice');
    player.turnFinished('c|twice');
    player.turnFinished('other|twice');
    expect(cue.played, hasLength(5));
    // Out of sight the completion notification plays instead.
    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.paused);
    player.turnFinished('c|background');
    expect(cue.played, hasLength(5));
    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
  });

  testWidgets('NextGen plays the cue for a live reply, not a stopped or failed '
      'one', (tester) async {
    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
    _choose(WindowsCompletionSound.reminder);
    final g = ParallelFixtureGateway(
      ParallelFixture(dashboard: true, profile: 'pane-test'),
    );
    addTearDown(g.dispose);
    final chat = NgChatController(g, sessionId: 'alpha');
    addTearDown(chat.dispose);
    await chat.open();
    void emit(String type, [Map<String, dynamic> data = const {}]) =>
        g.debugEmit(
          StreamEvent(type: type, sessionId: 'runtime-alpha', data: data),
        );
    for (final status in ['interrupted', 'error']) {
      emit('message.start');
      emit('message.complete', {'text': 'Partial', 'status': status});
      await tester.pump();
    }
    expect(cue.played, isEmpty);
    // A completion replayed while nothing was running is not a live reply.
    emit('message.complete', {'text': 'Old'});
    await tester.pump();
    expect(cue.played, isEmpty);
    emit('message.start');
    emit('message.delta', {'text': 'Done'});
    emit('message.complete', {'text': 'Done'});
    emit('turn.end');
    await tester.pump();
    expect(cue.played, [completionToneWav(CompletionTone.reminder)]);
  });

  group('Classic application session', () {
    HttpOverrides? previous;
    setUp(() {
      previous = HttpOverrides.current;
      HttpOverrides.global = null;
    });
    tearDown(() => HttpOverrides.global = previous);

    for (final background in [false, true]) {
      test('a settled reply plays the cue in front=${!background}', () async {
        TestWidgetsFlutterBinding.ensureInitialized()
            .handleAppLifecycleStateChanged(AppLifecycleState.resumed);
        _choose(WindowsCompletionSound.system);
        final server = await BindingServer.start();
        final controller = GatewayTurnApplicationController();
        addTearDown(() async {
          await controller.close();
          await server.close();
        });
        final session = controller.normalSessionFor(server.connection);
        await session.ready;
        if (background) session.setLifecycle(background: true);
        final local = session.chatFor('local', title: 'Cue');
        final ensuring = session.client!.ensureSession('local');
        ensuring.ignore();
        await server.createEntered.future;
        server.releaseCreate();
        await ensuring;
        final sent = send(local, 'Explicit send');
        await server.untilPrompts(1);
        server.finish('Answer');
        await sent;
        await until(() => !local.snapshot.hasActiveTurn);
        await until(() => background || cue.played.isNotEmpty);
        expect(
          cue.played,
          background ? isEmpty : [completionToneWav(CompletionTone.chime)],
        );
      });
    }
  });

  test('the mute persists and silences the cue', () async {
    await NotificationPrefsStore.setMuteAppSounds(true);
    expect(notificationPrefs.value.muteAppSounds, isTrue);
    expect(
      NotificationPrefs.fromJson(
        notificationPrefs.value.toJson(),
      ).muteAppSounds,
      isTrue,
    );
    expect(CompletionCuePlayer.tone, isNull);
  });
}
