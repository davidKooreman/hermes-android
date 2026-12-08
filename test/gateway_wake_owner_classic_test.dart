// `wake.detected` owner routing in Classic, and the one-shot request that
// carries a wake word to the chat that must answer it (Desktop
// app/contrib/wiring.tsx and store/composer.ts at b7ee21c14e). A phrase of
// profile B is answered in a fresh chat on B's saved connection; a fresh
// session is a new chat. The chat that merely heard the phrase never opens a
// microphone or starts a turn.
import 'package:flutter_test/flutter_test.dart';
import 'package:hermes_android/core/services/connection_manager.dart';
import 'package:hermes_android/core/services/wake_voice_request.dart';

SavedConnection _classic(String id, String? profile, {String? host}) =>
    SavedConnection(
      id: id,
      label: 'Voice fixture $id',
      host: host ?? 'voice.fixture',
      port: 8642,
      apiKey: 'synthetic-key',
      gatewayProfile: profile,
    );

void main() {
  setUp(() {
    WakeVoiceRequest.clear();
    WakeVoiceRequest.clock = DateTime.now;
  });

  group('WakeVoiceRequest', () {
    test('is taken once, only by its owner', () {
      WakeVoiceRequest.request(
        connectionId: 'conn-beta',
        profile: 'beta',
        freshSession: false,
      );

      expect(
        WakeVoiceRequest.take(
          connectionId: 'conn-alpha',
          profile: 'alpha',
          isNewChat: true,
        ),
        isFalse,
      );
      expect(
        WakeVoiceRequest.take(
          connectionId: 'conn-beta',
          profile: 'alpha',
          isNewChat: true,
        ),
        isFalse,
      );
      expect(
        WakeVoiceRequest.take(
          connectionId: 'conn-beta',
          profile: 'beta',
          isNewChat: false,
        ),
        isTrue,
      );
      expect(
        WakeVoiceRequest.take(
          connectionId: 'conn-beta',
          profile: 'beta',
          isNewChat: false,
        ),
        isFalse,
      );
    });

    test('a fresh-session request waits for a chat with no session yet', () {
      WakeVoiceRequest.request(
        connectionId: 'conn',
        profile: null,
        freshSession: true,
      );

      expect(
        WakeVoiceRequest.take(
          connectionId: 'conn',
          profile: 'default',
          isNewChat: false,
        ),
        isFalse,
      );
      expect(
        WakeVoiceRequest.pendingFor(connectionId: 'conn', profile: ''),
        isNotNull,
      );
      expect(
        WakeVoiceRequest.take(
          connectionId: 'conn',
          profile: ' ',
          isNewChat: true,
        ),
        isTrue,
      );
    });

    test('expires: a switch that never lands opens no microphone later', () {
      var now = DateTime(2026, 11, 26, 12);
      WakeVoiceRequest.clock = () => now;
      WakeVoiceRequest.request(
        connectionId: 'conn',
        profile: 'beta',
        freshSession: false,
      );

      now = now.add(WakeVoiceRequest.lifetime + const Duration(seconds: 1));

      expect(
        WakeVoiceRequest.take(
          connectionId: 'conn',
          profile: 'beta',
          isNewChat: true,
        ),
        isFalse,
      );
    });

    test('the owner of a profile is a saved connection on the same gateway '
        'only', () {
      final alpha = _classic('conn-alpha', 'alpha');
      final beta = _classic('conn-beta', 'beta');
      final plain = _classic('conn-plain', null);
      final far = _classic('conn-far', 'beta', host: 'elsewhere.fixture');

      expect(
        wakeConnectionForProfile(
          [alpha, far, beta],
          from: alpha,
          profile: ' beta ',
        )?.id,
        'conn-beta',
      );
      expect(
        wakeConnectionForProfile([alpha, far], from: alpha, profile: 'beta'),
        isNull,
      );
      // An unpinned connection is the gateway's `default` profile.
      expect(
        wakeConnectionForProfile(
          [alpha, plain],
          from: alpha,
          profile: 'default',
        )?.id,
        'conn-plain',
      );
      expect(wakeProfileKey(null), 'default');
      expect(wakeProfileKey('  '), 'default');
      expect(wakeProfileKey(' sol '), 'sol');
    });
  });
}
