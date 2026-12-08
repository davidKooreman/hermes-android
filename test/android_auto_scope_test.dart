import 'dart:io';

import 'package:flutter_test/flutter_test.dart';

void main() {
  test(
    'Auto milestone does not introduce TV, boot, overlay or new-chat authority',
    () {
      final manifest = File(
        'android/app/src/main/AndroidManifest.xml',
      ).readAsStringSync();
      for (final unsupported in [
        'LEANBACK_LAUNCHER',
        'BootReceiver',
        'SYSTEM_ALERT_WINDOW',
        'SCHEDULE_EXACT_ALARM',
        'BIND_VOICE_INTERACTION',
        'HermesForegroundService',
        'HermesCarAppService',
      ]) {
        expect(manifest, isNot(contains(unsupported)), reason: unsupported);
      }
      // Phone use (5.1, opt-in, Play-declared) is the ONLY accessibility
      // service, and the parked Automotive build strips it.
      expect('BIND_ACCESSIBILITY_SERVICE'.allMatches(manifest), hasLength(1));
      expect(
        RegExp(
          r'<service\s+android:name="com\.hermesagent\.ares\.phoneuse\.'
          r'PhoneAccessibilityService"[^>]*'
          r'android:permission="android\.permission\.BIND_ACCESSIBILITY_SERVICE"',
        ).hasMatch(manifest),
        isTrue,
      );
      expect(
        File('android/app/src/parked/AndroidManifest.xml').readAsStringSync(),
        contains(
          '<service android:name="com.hermesagent.ares.phoneuse.'
          'PhoneAccessibilityService" tools:node="remove" />',
        ),
      );
      final main = File('lib/main.dart').readAsStringSync();
      expect(main, isNot(contains('_sendVoiceReplyHeadless')));
      expect(main, isNot(contains("setLanguage('nl-NL')")));
      expect(main, isNot(contains('pendingNextGenVoiceReply')));
      expect(
        File('lib/nextgen/ui/main_page.dart').readAsStringSync(),
        isNot(contains('pendingNextGenVoiceReply')),
      );
    },
  );
}
