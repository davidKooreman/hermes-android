// Golden-free captures of first-run setup (NextGen default and Classic) on
// phone and desktop, light and dark. PNGs are written only when
// HERMES_WORKSPACE_PREVIEW_DIR is set; otherwise this just renders each
// variant and checks it lays out without errors. No gateway is contacted.
import 'dart:io';
import 'dart:ui' as ui;

import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:hermes_android/core/services/connection_manager.dart';
import 'package:hermes_android/core/services/hermes_sign_in.dart';
import 'package:hermes_android/main.dart';
import 'package:hermes_android/nextgen/nextgen_preferences.dart';
import 'package:hermes_android/nextgen/ui/brand.dart';
import 'package:shared_preferences/shared_preferences.dart';

const _captureKey = ValueKey('setup-capture');
const _captureFont = 'Roboto';

// The test engine draws spans without a family in a block font; give only
// those a real one so the capture is readable.
InlineSpan _readableSpan(InlineSpan span) {
  if (span is! TextSpan) return span;
  return TextSpan(
    text: span.text,
    style: (span.style ?? const TextStyle()).copyWith(
      fontFamily: span.style?.fontFamily ?? _captureFont,
    ),
    children: span.children?.map(_readableSpan).toList(),
    recognizer: span.recognizer,
    semanticsLabel: span.semanticsLabel,
    locale: span.locale,
    spellOut: span.spellOut,
  );
}

Future<void> _loadFonts() async {
  final root =
      Platform.environment['FLUTTER_ROOT'] ?? '/opt/homebrew/share/flutter';
  for (final font in {
    'Roboto': '$root/bin/cache/artifacts/material_fonts/Roboto-Regular.ttf',
    'MaterialIcons':
        '$root/bin/cache/artifacts/material_fonts/MaterialIcons-Regular.otf',
    'Geist': 'assets/fonts/geist/Geist-Regular.ttf',
    'Cinzel': 'assets/fonts/Cinzel-Variable.ttf',
  }.entries) {
    final file = File(font.value);
    if (await file.exists()) {
      await (FontLoader(font.key)..addFont(
            Future.value(ByteData.sublistView(await file.readAsBytes())),
          ))
          .load();
    }
  }
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  tearDown(() => nextGenEnabled.value = false);

  for (final classic in [false, true]) {
    for (final brightness in Brightness.values) {
      for (final (size, scale, label) in [
        (const Size(393, 852), 1.0, 'phone'),
        (const Size(320, 568), 2.0, 'small-phone-2x-text'),
        (const Size(1280, 860), 1.0, 'desktop'),
      ]) {
        final name =
            '${classic ? 'classic' : 'nextgen'}-${brightness.name}-$label';
        testWidgets('setup capture $name', (tester) async {
          tester.platformDispatcher.textScaleFactorTestValue = scale;
          addTearDown(tester.platformDispatcher.clearTextScaleFactorTestValue);
          // Real shadows and no debug banner for the capture; restored
          // before the binding checks its debug invariants.
          debugDisableShadows = false;
          WidgetsApp.debugAllowBannerOverride = false;
          try {
            await _capture(tester, classic, brightness, size, name);
          } finally {
            await tester.pumpWidget(const SizedBox.shrink());
            debugDisableShadows = true;
            WidgetsApp.debugAllowBannerOverride = true;
          }
        });
      }
    }
  }
}

Future<void> _capture(
  WidgetTester tester,
  bool classic,
  Brightness brightness,
  Size size,
  String name,
) async {
  tester.view.physicalSize = size;
  tester.view.devicePixelRatio = 1;
  addTearDown(tester.view.reset);
  // A fresh install for NextGen; a saved Classic choice otherwise.
  SharedPreferences.setMockInitialValues({
    if (classic) NextGenPreferences.enabledKey: false,
    NextGenPreferences.themeModeKey: brightness.name,
    'theme_mode': brightness.name,
  });
  HermesSignInVault.resetForTesting(MemorySignInSecretStore());
  final prefs = await SharedPreferences.getInstance();
  NextGenPreferences.load(prefs);
  expect(nextGenEnabled.value, !classic);
  await tester.runAsync(_loadFonts);
  await tester.pumpWidget(
    RepaintBoundary(
      key: _captureKey,
      child: HermesApp(connManager: ConnectionManager(prefs)),
    ),
  );
  await tester.pumpAndSettle();
  final header = find.byKey(const ValueKey('setup-brand-header'));
  expect(header, findsOneWidget);
  // Decode the mark before capturing.
  final context = tester.element(find.byType(NgBrandLogo));
  await tester.runAsync(
    () => precacheImage(const AssetImage(ngBrandMarkAsset), context),
  );
  await tester.pumpAndSettle();
  expect(tester.takeException(), isNull);

  final directory = Platform.environment['HERMES_WORKSPACE_PREVIEW_DIR'];
  if (directory == null) return;
  for (final paragraph
      in tester.allRenderObjects.whereType<RenderParagraph>()) {
    paragraph.text = _readableSpan(paragraph.text);
  }
  await tester.pump();
  expect(tester.takeException(), isNull);
  final boundary = tester.renderObject<RenderRepaintBoundary>(
    find.byKey(_captureKey),
  );
  await tester.runAsync(() async {
    await Directory(directory).create(recursive: true);
    final image = await boundary.toImage(pixelRatio: 1);
    final data = await image.toByteData(format: ui.ImageByteFormat.png);
    await File(
      '$directory/setup-$name.png',
    ).writeAsBytes(data!.buffer.asUint8List());
    image.dispose();
  });
}
