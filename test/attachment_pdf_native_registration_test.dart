import 'dart:io';

import 'package:flutter/foundation.dart' show TargetPlatform;
import 'package:flutter_test/flutter_test.dart';
import 'package:hermes_android/core/services/attachment_pdf_service.dart';

/// Source contract behind `attachmentPdfPreviewSupported`: every platform the
/// dialog lets through has a renderer that its runner actually installs, and
/// the one it holds back (Linux) has none. A mocked channel in a widget test
/// cannot show this; only the runner sources can.
void main() {
  String read(String path) => File(path).readAsStringSync();
  const channel = 'com.hermesagent.hermes_android/attachment_pdf';

  test('Android installs the attachment_pdf channel', () {
    expect(
      attachmentPdfPreviewSupported(
        platform: TargetPlatform.android,
        isWeb: false,
      ),
      isTrue,
    );
    const dir = 'android/app/src/main/kotlin/com/hermesagent/hermes_android';
    expect(read('$dir/attachment_pdf_preview.kt'), contains('"$channel"'));
    expect(
      read('$dir/MainActivity.kt'),
      contains('AttachmentPdfPreview(this, flutterEngine.dartExecutor'),
    );
  });

  test('iOS and macOS runners install the shared Apple PDF channel', () {
    for (final platform in [TargetPlatform.iOS, TargetPlatform.macOS]) {
      expect(
        attachmentPdfPreviewSupported(platform: platform, isWeb: false),
        isTrue,
      );
    }
    final apple = read('apple/AresApple.swift');
    expect(apple, contains('name: "$channel"'));
    expect(apple, contains('import PDFKit'));
    expect(
      read('ios/Runner/SceneDelegate.swift'),
      contains('AresAppleChannels(messenger:'),
    );
    expect(
      read('macos/Runner/AppDelegate.swift'),
      contains('AresAppleChannels(messenger:'),
    );
    for (final project in [
      'ios/Runner.xcodeproj/project.pbxproj',
      'macos/Runner.xcodeproj/project.pbxproj',
    ]) {
      expect(read(project), contains('AresApple.swift in Sources'));
    }
  });

  test('Windows registers the in-process pdfx renderer', () {
    expect(
      attachmentPdfPreviewSupported(
        platform: TargetPlatform.windows,
        isWeb: false,
      ),
      isTrue,
    );
    expect(
      read('windows/flutter/generated_plugin_registrant.cc'),
      contains('PdfxPluginRegisterWithRegistrar('),
    );
    expect(read('windows/flutter/generated_plugins.cmake'), contains('pdfx'));
  });

  test('Linux has no PDF renderer and stays gated', () {
    expect(
      attachmentPdfPreviewSupported(
        platform: TargetPlatform.linux,
        isWeb: false,
      ),
      isFalse,
    );
    expect(
      read('linux/flutter/generated_plugins.cmake'),
      isNot(contains('pdfx')),
    );
    final runner = Directory('linux/runner')
        .listSync(recursive: true)
        .whereType<File>()
        .map((file) => file.readAsStringSync())
        .join('\n');
    expect(runner, isNot(contains('attachment_pdf')));
  });
}
