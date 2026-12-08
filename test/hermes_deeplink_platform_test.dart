// hermes:// links reach the app on every platform (review of 8d733edd,
// blocker 2 / PROBE-3): each runner registers the scheme and implements
// com.hermesagent.ares/deeplink (getInitialLink for a cold launch, onDeepLink
// for a warm one), and the Dart service routes both through the validated
// parser. Native code is compile-checked separately (tool/native_tests).
import 'dart:io';

import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:hermes_android/core/services/hermes_deeplink.dart';

String _read(String path) => File(path).readAsStringSync();

const _channelName = 'com.hermesagent.ares/deeplink';

/// Delivers [link] the way a runner does for a warm launch.
Future<void> _warmLink(String link) async {
  const codec = StandardMethodCodec();
  await TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
      .handlePlatformMessage(
        _channelName,
        codec.encodeMethodCall(MethodCall('onDeepLink', link)),
        (_) {},
      );
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  group('every runner registers hermes:// and implements the channels', () {
    test('Android: VIEW intent filter, built-in route push off, channel', () {
      final manifest = _read('android/app/src/main/AndroidManifest.xml');
      expect(manifest, contains('android:scheme="hermes"'));
      expect(manifest, contains('android.intent.category.BROWSABLE'));
      expect(
        manifest,
        matches(
          RegExp(
            r'flutter_deeplinking_enabled"\s*android:value="false"',
            multiLine: true,
          ),
        ),
      );
      final activity = _read(
        'android/app/src/main/kotlin/com/hermesagent/hermes_android/'
        'MainActivity.kt',
      );
      expect(activity, contains('"$_channelName"'));
      expect(activity, contains('"getInitialLink"'));
      expect(activity, contains('"onDeepLink"'));
      expect(activity, contains('override fun onNewIntent'));
      expect(activity, contains('"com.hermesagent.ares/power"'));
    });

    test('iOS and macOS: CFBundleURLSchemes, shared inbox, both events', () {
      for (final plist in [
        'ios/Runner/Info.plist',
        'macos/Runner/Info.plist',
      ]) {
        final text = _read(plist);
        expect(text, contains('<key>CFBundleURLSchemes</key>'), reason: plist);
        expect(
          RegExp(
            r'<key>CFBundleURLSchemes</key>\s*<array>\s*<string>hermes</string>',
          ).hasMatch(text),
          isTrue,
          reason: plist,
        );
      }
      expect(
        _read('ios/Runner/Info.plist'),
        matches(RegExp(r'<key>FlutterDeepLinkingEnabled</key>\s*<false/>')),
      );
      final shared = _read('apple/AresApple.swift');
      expect(shared, contains('"$_channelName"'));
      expect(shared, contains('"getInitialLink"'));
      expect(shared, contains('"onDeepLink"'));
      final scene = _read('ios/Runner/SceneDelegate.swift');
      expect(scene, contains('connectionOptions.urlContexts')); // cold
      expect(scene, contains('openURLContexts')); // warm
      expect(scene, contains('"com.hermesagent.ares/power"'));
      final appDelegate = _read('macos/Runner/AppDelegate.swift');
      expect(appDelegate, contains('open urls: [URL]'));
      expect(appDelegate, contains('AresProcessRole.isChild'));
    });

    test('Windows: Inno + MSIX protocol, primary-window routing only', () {
      final iss = _read('windows/installer/ares.iss');
      expect(iss, contains(r'Software\Classes\hermes"'));
      expect(iss, contains(r'Software\Classes\hermes\shell\open\command'));
      final msix = RegExp(
        r'protocol_activation:\s*(.+)',
      ).firstMatch(_read('pubspec.yaml'))!.group(1)!;
      expect(msix.split(',').map((p) => p.trim()), contains('hermes'));
      final window = _read('windows/runner/flutter_window.cpp');
      expect(window, contains('"$_channelName"'));
      expect(window, contains('"getInitialLink"'));
      expect(window, contains('"onDeepLink"'));
      final main = _read('windows/runner/main.cpp');
      // The forward goes to the primary window class over the existing
      // single-instance path; no second activator or COM server.
      expect(main, contains('ares::deep_link::kCopyDataId'));
      expect(main, contains('FindWindowW(Win32Window::WindowClassName()'));
      expect(main, isNot(contains('CoRegisterClassObject')));
      expect(
        _read('windows/runner/launch_role.h'),
        contains('LaunchRole::deep_link'),
      );
    });

    test('Linux: desktop file scheme handler, unique primary, channel', () {
      final desktop = _read('linux/packaging/com.hermesagent.ares.desktop');
      expect(desktop, contains('MimeType=x-scheme-handler/hermes;'));
      expect(desktop, contains('Exec=ares %u'));
      expect(
        _read('linux/CMakeLists.txt'),
        contains(r'packaging/${APPLICATION_ID}.desktop'),
      );
      final app = _read('linux/runner/my_application.cc');
      expect(app, contains('"$_channelName"'));
      expect(app, contains('"getInitialLink"'));
      expect(app, contains('"onDeepLink"'));
      expect(app, contains('G_APPLICATION_HANDLES_OPEN'));
      expect(app, contains('->open = my_application_open'));
      expect(
        _read('linux/runner/desktop_os.cc'),
        contains('"com.hermesagent.ares/power"'),
      );
    });
  });

  group('HermesDeepLinkService over a fake runner channel', () {
    late HermesDeepLinkService service;
    String? initial;

    setUp(() {
      initial = null;
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
          .setMockMethodCallHandler(
            HermesDeepLinkService.defaultChannel,
            (call) async => call.method == 'getInitialLink' ? initial : null,
          );
      service = HermesDeepLinkService();
    });

    tearDown(() {
      service.dispose();
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
          .setMockMethodCallHandler(HermesDeepLinkService.defaultChannel, null);
    });

    test('cold: the runner\'s initial link is published once', () async {
      initial = 'hermes://session/s-cold?prefill=From+the+link';
      await service.initialize();
      final link = service.takePendingLink()!;
      expect(link.kind, HermesDeepLinkKind.session);
      expect(link.sessionId, 's-cold');
      expect(link.prefill, 'From the link');
      expect(service.pendingLink.value, isNull);
    });

    test(
      'warm: onDeepLink from the runner is validated and published',
      () async {
        await service.initialize();
        expect(service.pendingLink.value, isNull);
        await _warmLink('hermes://open/chat?prefill=hi');
        expect(service.pendingLink.value?.kind, HermesDeepLinkKind.open);
        expect(service.pendingLink.value?.prefill, 'hi');
        service.takePendingLink();
        // A malformed or foreign link from the runner is dropped.
        await _warmLink('https://evil.example/session/abc');
        await _warmLink('hermes://approve/abc');
        expect(service.pendingLink.value, isNull);
      },
    );
  });
}
