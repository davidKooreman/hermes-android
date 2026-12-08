import 'dart:io';
import 'dart:ui' as ui;

import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:hermes_android/core/bots/pantheon.dart';
import 'package:hermes_android/nextgen/nextgen_preferences.dart';
import 'package:hermes_android/nextgen/theme/nextgen_theme.dart';

Widget _wrap(Widget child, {Brightness brightness = Brightness.dark}) =>
    RepaintBoundary(
      key: const ValueKey('root'),
      child: MaterialApp(
        debugShowCheckedModeBanner: false,
        theme: nextGenTheme(brightness, NextGenLook.instance),
        home: Scaffold(body: Center(child: child)),
      ),
    );

void main() {
  test('there are fourteen gods and every glyph parses', () {
    expect(pantheonGods, hasLength(14));
    expect(pantheonGods.map((g) => g.id).toSet(), hasLength(14));
    for (final god in pantheonGods) {
      for (final mark in god.marks) {
        if (mark.d.isEmpty) continue;
        final bounds = parseSvgPath(mark.d).getBounds();
        // Every stroke (control points included) stays inside the medallion.
        expect(bounds.left, greaterThanOrEqualTo(4), reason: god.id);
        expect(bounds.top, greaterThanOrEqualTo(4), reason: god.id);
        expect(bounds.right, lessThanOrEqualTo(60), reason: god.id);
        expect(bounds.bottom, lessThanOrEqualTo(60), reason: god.id);
      }
    }
  });

  test('the path reader handles relative, smooth and arc commands', () {
    final square = parseSvgPath('M10 10h20v20h-20z').getBounds();
    expect(square, const Rect.fromLTRB(10, 10, 30, 30));
    // An implicit line after a move, and numbers that run together.
    expect(parseSvgPath('M0 0 10 0l0-5').getBounds().top, -5);
    // Half a circle of radius 11 ends 22 to the left.
    final arc = parseSvgPath('M43 34a11 11 0 0 1-22 0').getBounds();
    expect(arc.left, closeTo(21, .01));
    expect(arc.bottom, closeTo(45, .01));
    expect(() => parseSvgPath('M0 0 R 1 1'), returnsNormally);
  });

  test(
    'a title suggests a god, and a name alone always gives the same one',
    () {
      expect(suggestPantheonGod('Research · Gemini 3.1')!.id, 'athena');
      expect(suggestPantheonGod('Release · Mac Mini')!.id, 'hephaestus');
      expect(suggestPantheonGod('Monitoring'), isNotNull);
      expect(suggestPantheonGod(''), isNull);
      expect(defaultPantheonGod('quill', title: 'Writing').id, 'apollo');
      final first = defaultPantheonGod('zzz-unmatched-name');
      expect(defaultPantheonGod('ZZZ-unmatched-name '), same(first));
    },
  );

  test('the stored look round-trips and refuses what it does not know', () {
    const look = PantheonLook(god: 'athena', tone: 'mono');
    expect(look.toMeta(), {'avatar': 'pantheon:athena', 'tone': 'mono'});
    expect(PantheonLook.fromMeta(look.toMeta()), look);
    expect(
      PantheonLook.fromMeta({'avatar': 'pantheon:hestia', 'tone': 'nope'}),
      const PantheonLook(god: 'hestia'),
    );
    expect(PantheonLook.fromMeta({'avatar': 'pantheon:thor'}), isNull);
    expect(PantheonLook.fromMeta({'avatar': 'blob'}), isNull);
    expect(PantheonLook.fromMeta(null), isNull);
    expect(pantheonTones, hasLength(8));
  });

  testWidgets('theme follows the accent, mono inverts, an accent is fixed', (
    tester,
  ) async {
    late ({Color fill, Color ink}) theme, mono, teal;
    await tester.pumpWidget(
      _wrap(
        Builder(
          builder: (context) {
            theme = pantheonColors(context, 'theme');
            mono = pantheonColors(context, 'mono');
            teal = pantheonColors(context, 'teal');
            return const SizedBox();
          },
        ),
      ),
    );
    final c = NgColors.build(Brightness.dark, NgAccent.blue, false, true);
    expect(theme.fill, c.accent);
    expect(mono.fill, c.text);
    expect(mono.ink, c.background);
    expect(
      teal.fill,
      NgColors.build(Brightness.dark, NgAccent.teal, false, true).accent,
    );
  });

  testWidgets(
    'only a working medallion animates, and not under reduced motion',
    (tester) async {
      final god = pantheonGod('ares')!;
      await tester.pumpWidget(_wrap(PantheonMedallion(god: god)));
      await tester.pump(const Duration(milliseconds: 100));
      expect(tester.hasRunningAnimations, isFalse);
      await tester.pumpWidget(
        _wrap(PantheonMedallion(god: god, working: true)),
      );
      await tester.pump(const Duration(milliseconds: 100));
      expect(tester.hasRunningAnimations, isTrue);
      await tester.pumpWidget(
        MediaQuery(
          data: const MediaQueryData(disableAnimations: true),
          child: _wrap(PantheonMedallion(god: god, working: true)),
        ),
      );
      await tester.pump(const Duration(milliseconds: 100));
      expect(tester.hasRunningAnimations, isFalse);
      await tester.pumpWidget(const SizedBox());
    },
  );

  testWidgets('preview capture', (tester) async {
    final out = Platform.environment['ARES_WHEEL_PREVIEW'];
    if (out == null || out.isEmpty) return;
    tester.view.physicalSize = const Size(900, 640);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    for (final brightness in Brightness.values) {
      await tester.pumpWidget(
        _wrap(
          Wrap(
            spacing: 14,
            runSpacing: 14,
            children: [
              for (final god in pantheonGods)
                PantheonMedallion(god: god, size: 110),
              PantheonMedallion(god: pantheonGods[6], size: 110, tone: 'mono'),
              for (final god in pantheonGods.take(6))
                PantheonMedallion(god: god, size: 40),
              PantheonMedallion(
                god: pantheonGods[3],
                size: 110,
                tone: 'orange',
                working: true,
              ),
            ],
          ),
          brightness: brightness,
        ),
      );
      await tester.runAsync(() async {
        final boundary = tester.renderObject<RenderRepaintBoundary>(
          find.byKey(const ValueKey('root')),
        );
        final image = await boundary.toImage(pixelRatio: 2);
        final bytes = await image.toByteData(format: ui.ImageByteFormat.png);
        await File(
          '$out/pantheon-${brightness.name}.png',
        ).writeAsBytes(bytes!.buffer.asUint8List());
      });
    }
    await tester.pumpWidget(const SizedBox());
  });
}
