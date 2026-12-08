import 'dart:io';
import 'dart:typed_data';

import 'package:file_picker/file_picker.dart';
import 'package:file_picker/src/platform/file_picker_platform_interface.dart';
import 'package:file_picker/src/platform/file_picker_method_channel.dart';
import 'package:flutter/foundation.dart'
    show TargetPlatform, debugDefaultTargetPlatformOverride;
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:hermes_android/core/services/attachment_video_service.dart';
import 'package:hermes_android/core/services/remote_files_client.dart';
import 'package:hermes_android/core/utils/media_tags.dart';
import 'package:hermes_android/core/widgets/attachment_preview_dialog.dart';
import 'package:hermes_android/core/widgets/attachment_video_preview.dart';
import 'package:hermes_android/core/widgets/media_artifact_card.dart';
import 'package:hermes_android/l10n/app_localizations.dart';

class _Files extends Fake implements RemoteFilesDataSource {
  _Files(this.bytes);
  final List<int> bytes;
  final paths = <String>[];
  @override
  Future<RemoteFileDownload> download(String path) async {
    paths.add(path);
    return RemoteFileDownload(filename: 'ignored-server-name', bytes: bytes);
  }
}

class _Picker extends FilePickerPlatform {
  final names = <String?>[];
  final payloads = <Uint8List?>[];
  @override
  Future<String?> saveFile({
    String? dialogTitle,
    String? fileName,
    String? initialDirectory,
    FileType type = FileType.any,
    List<String>? allowedExtensions,
    Uint8List? bytes,
    bool lockParentWindow = false,
  }) async {
    names.add(fileName);
    payloads.add(bytes);
    return 'content://saved/file';
  }
}

Widget _host(
  RemoteFilesDataSource Function() factory, {
  String path = '/gateway/report.mp4',
}) => MaterialApp(
  localizationsDelegates: AppLocalizations.localizationsDelegates,
  supportedLocales: AppLocalizations.supportedLocales,
  theme: ThemeData(colorScheme: ColorScheme.fromSeed(seedColor: Colors.purple)),
  home: Scaffold(
    body: Center(
      child: SizedBox(
        width: 500,
        child: MediaArtifactCard(
          key: const ValueKey('same-card-state'),
          ref: MediaTagRef(path: path),
          filesClient: factory,
          sourceIdentity: null,
        ),
      ),
    ),
  ),
);

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  late _Picker picker;

  setUp(() {
    picker = _Picker();
    FilePickerPlatform.instance = picker;
  });

  tearDown(() {
    FilePickerPlatform.instance = MethodChannelFilePicker();
    debugDefaultTargetPlatformOverride = null;
  });

  test('video preview gating names exactly the platforms with a player', () {
    expect(
      {
        for (final platform in TargetPlatform.values)
          platform: attachmentVideoPreviewSupported(
            platform: platform,
            isWeb: false,
          ),
      },
      {
        TargetPlatform.android: true,
        TargetPlatform.iOS: true,
        TargetPlatform.macOS: true,
        TargetPlatform.windows: true,
        // video_player has no Linux implementation and video_player_win is
        // registered only by the Windows runner; Linux is deferred out.
        TargetPlatform.linux: false,
        TargetPlatform.fuchsia: false,
      },
    );
    for (final platform in TargetPlatform.values) {
      expect(
        attachmentVideoPreviewSupported(platform: platform, isWeb: true),
        isFalse,
        reason: '$platform',
      );
    }
  });

  test('the injectable platform parameter overrides the host default', () {
    // The test host defaults to Android (supported); the explicit platform
    // argument must win over defaultTargetPlatform in both directions.
    expect(attachmentVideoPreviewSupported(), isTrue);
    expect(
      attachmentVideoPreviewSupported(platform: TargetPlatform.linux),
      isFalse,
    );
    debugDefaultTargetPlatformOverride = TargetPlatform.linux;
    addTearDown(() => debugDefaultTargetPlatformOverride = null);
    expect(attachmentVideoPreviewSupported(), isFalse);
    expect(
      attachmentVideoPreviewSupported(platform: TargetPlatform.windows),
      isTrue,
    );
    expect(attachmentVideoPreviewSupported(isWeb: true), isFalse);
  });

  testWidgets(
    'on Linux a video attachment keeps save/share instead of a player',
    (tester) async {
      debugDefaultTargetPlatformOverride = TargetPlatform.linux;
      final original = Uint8List.fromList([0, 0, 0, 24]);
      final files = _Files(original);
      await tester.pumpWidget(_host(() => files));
      expect(attachmentIsVideo('mp4'), isTrue);
      expect(attachmentVideoPreviewSupported(), isFalse);

      await tester.tap(find.text('report.mp4'));
      await tester.pumpAndSettle();
      expect(find.byType(AttachmentPreviewDialog), findsOneWidget);
      expect(find.byType(AttachmentVideoPreview), findsNothing);
      expect(
        find.textContaining('No inline preview is available'),
        findsOneWidget,
      );

      expect(find.byKey(const Key('attachment-preview-save')), findsOneWidget);
      expect(find.byKey(const Key('attachment-preview-share')), findsOneWidget);
      await tester.tap(find.byKey(const Key('attachment-preview-save')));
      await tester.pump();
      expect(picker.names, ['report.mp4']);
      expect(picker.payloads.single, orderedEquals(original));

      await tester.tap(find.byKey(const Key('attachment-preview-close')));
      await tester.pumpAndSettle();
      await tester.pumpWidget(const SizedBox.shrink());
      await tester.pump();
    },
    variant: TargetPlatformVariant.only(TargetPlatform.linux),
  );

  test('generated plugin registrants match the gated platforms', () {
    String read(String path) => File(path).readAsStringSync();
    // The Windows runner registers the video player the dialog relies on.
    expect(
      read('windows/flutter/generated_plugins.cmake'),
      contains('video_player_win'),
    );
    // The Linux runner registers none; that absence is what the gate mirrors.
    expect(
      read('linux/flutter/generated_plugins.cmake'),
      isNot(contains('video_player')),
    );
  });
}
