import 'dart:io';
import 'dart:ui' as ui;

import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:hermes_android/core/widgets/composer_context_status.dart';

Widget _bars(
  List<(double, Color, String, bool)> rows, {
  Brightness brightness = Brightness.dark,
}) => RepaintBoundary(
  key: const ValueKey('root'),
  child: MaterialApp(
    debugShowCheckedModeBanner: false,
    theme: ThemeData(
      brightness: brightness,
      useMaterial3: true,
      fontFamily: 'Geist',
    ),
    home: Builder(
      builder: (context) {
        final scheme = Theme.of(context).colorScheme;
        return Scaffold(
          body: Center(
            child: SizedBox(
              width: 260,
              child: Column(
                mainAxisSize: MainAxisSize.min,
                children: [
                  for (final (value, color, percent, animate) in rows)
                    Padding(
                      padding: const EdgeInsets.symmetric(vertical: 6),
                      child: ContextUsageBar(
                        value: value,
                        color: color,
                        backgroundColor: scheme.surfaceContainerHighest,
                        label: 'Context',
                        percent: percent,
                        animate: animate,
                      ),
                    ),
                ],
              ),
            ),
          ),
        );
      },
    ),
  ),
);

const _green = Color(0xFF3DDC84);
const _amber = Color(0xFFFFB020);
const _red = Color(0xFFFF5A5A);

void main() {
  setUpAll(() async {
    final loader = FontLoader('Geist');
    for (final weight in ['Regular', 'Medium', 'SemiBold']) {
      loader.addFont(
        Future.value(
          File(
            'assets/fonts/geist/Geist-$weight.ttf',
          ).readAsBytesSync().buffer.asByteData(),
        ),
      );
    }
    await loader.load();
  });

  testWidgets('the bar is the slider height and holds its words', (
    tester,
  ) async {
    await tester.pumpWidget(_bars([(0.34, _green, '~34%', true)]));
    final bar = tester.getRect(find.byType(ContextUsageBar));
    expect(bar.height, ContextUsageBar.trackHeight);
    expect(ContextUsageBar.trackHeight, 24);
    final label = tester.getRect(find.text('Context'));
    final percent = tester.getRect(find.text('~34%'));
    for (final words in [label, percent]) {
      expect(words.top, greaterThanOrEqualTo(bar.top));
      expect(words.bottom, lessThanOrEqualTo(bar.bottom));
    }
    expect(label.left, closeTo(bar.left + 10, 0.1));
    expect(percent.right, closeTo(bar.right - 10, 0.1));
    // One copy of each word: nothing is doubled for the two inks.
    expect(find.text('Context'), findsOneWidget);
    expect(find.text('~34%'), findsOneWidget);
    await tester.pumpWidget(const SizedBox());
  });

  testWidgets('the starfield runs for a known reading and not for an '
      'unknown one', (tester) async {
    await tester.pumpWidget(_bars([(0.34, _green, '~34%', true)]));
    await tester.pump(const Duration(milliseconds: 100));
    expect(tester.hasRunningAnimations, isTrue);

    await tester.pumpWidget(_bars([(0, _green, '—', false)]));
    await tester.pump(const Duration(milliseconds: 100));
    expect(tester.hasRunningAnimations, isFalse);
    await tester.pumpWidget(const SizedBox());
  });

  testWidgets('reduced motion keeps the bar still', (tester) async {
    await tester.pumpWidget(
      MediaQuery(
        data: const MediaQueryData(disableAnimations: true),
        child: _bars([(0.5, _green, '50%', true)]),
      ),
    );
    await tester.pump(const Duration(milliseconds: 100));
    expect(tester.hasRunningAnimations, isFalse);
    await tester.pumpWidget(const SizedBox());
  });

  testWidgets('large text grows the bar instead of clipping', (tester) async {
    await tester.pumpWidget(
      MediaQuery(
        data: const MediaQueryData(textScaler: TextScaler.linear(2)),
        child: _bars([(0.9, _red, '90%', true)]),
      ),
    );
    final bar = tester.getRect(find.byType(ContextUsageBar));
    final label = tester.getRect(find.text('Context'));
    expect(bar.height, greaterThan(ContextUsageBar.trackHeight));
    expect(label.top, greaterThanOrEqualTo(bar.top));
    expect(label.bottom, lessThanOrEqualTo(bar.bottom));
    expect(tester.takeException(), isNull);
    await tester.pumpWidget(const SizedBox());
  });

  testWidgets('preview capture', (tester) async {
    final out = Platform.environment['ARES_WHEEL_PREVIEW'];
    if (out == null || out.isEmpty) return;
    for (final brightness in Brightness.values) {
      await tester.pumpWidget(
        _bars([
          (0, _green, '—', false),
          (0.08, _green, '8%', true),
          (0.34, _green, '~34%', true),
          (0.66, _amber, '66%', true),
          (0.93, _red, '93%', true),
          (1, _red, '100%', true),
        ], brightness: brightness),
      );
      await tester.pump(const Duration(milliseconds: 2300));
      await tester.runAsync(() async {
        final boundary = tester.renderObject<RenderRepaintBoundary>(
          find.byKey(const ValueKey('root')),
        );
        final image = await boundary.toImage(pixelRatio: 3);
        final bytes = await image.toByteData(format: ui.ImageByteFormat.png);
        await File(
          '$out/context-bar-${brightness.name}.png',
        ).writeAsBytes(bytes!.buffer.asUint8List());
      });
    }
    await tester.pumpWidget(const SizedBox());
  });
}
