import 'dart:io';
import 'dart:math' as math;
import 'dart:ui' as ui;

import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:hermes_android/core/desktop/desktop_os.dart';
import 'package:hermes_android/core/l10n/l10n.dart';
import 'package:hermes_android/l10n/app_localizations.dart'
    show lookupAppLocalizations;
import 'package:hermes_android/core/services/desktop_local_runtime/hermes_install_progress.dart';
import 'package:hermes_android/nextgen/nextgen_preferences.dart';
import 'package:hermes_android/nextgen/theme/nextgen_theme.dart';
import 'package:hermes_android/nextgen/ui/install_progress_bar.dart';
import 'package:hermes_android/nextgen/ui/skate_game.dart';

Widget _wrap(Widget child, {Brightness brightness = Brightness.dark}) =>
    RepaintBoundary(
      key: const ValueKey('root'),
      child: MaterialApp(
        debugShowCheckedModeBanner: false,
        localizationsDelegates: AppLocalizations.localizationsDelegates,
        supportedLocales: AppLocalizations.supportedLocales,
        theme: nextGenTheme(brightness, NextGenLook.instance),
        home: Scaffold(
          body: Center(child: SizedBox(width: 420, child: child)),
        ),
      ),
    );

/// Plays the way a careful player would: jump when something is close.
bool _botSurvives(int seed, {double seconds = 90}) {
  final model = SkateGameModel(random: math.Random(seed))..press();
  const dt = 1 / 60;
  for (var t = 0.0; t < seconds; t += dt) {
    final near = model.obstacles.any((o) {
      final gap = o.x - (SkateGameModel.skaterX + SkateGameModel.skaterWidth);
      return gap > -2 && gap < model.speed * 0.12;
    });
    if (near) model.press();
    if (model.step(dt)) return false;
  }
  return true;
}

Future<void> _loadFonts() async {
  for (final (family, dir, prefix) in [
    ('Geist', 'geist', 'Geist-'),
    ('GeistMono', 'geist', 'GeistMono-'),
  ]) {
    final loader = FontLoader(family);
    for (final file in Directory('assets/fonts/$dir').listSync()) {
      if (file.path.endsWith('.ttf') && file.path.contains(prefix)) {
        loader.addFont(
          Future.value(File(file.path).readAsBytesSync().buffer.asByteData()),
        );
      }
    }
    await loader.load();
  }
}

void main() {
  setUp(() => SkateGameModel.best = 0);

  group('rules', () {
    test('nothing moves until the first press', () {
      final model = SkateGameModel(random: math.Random(1));
      expect(model.step(1), isFalse);
      expect(model.distance, 0);
      expect(model.phase, SkatePhase.idle);
      model.press();
      expect(model.phase, SkatePhase.running);
      model.step(0.016);
      expect(model.distance, greaterThan(0));
    });

    test('a press jumps once and lands again', () {
      final model = SkateGameModel(random: math.Random(1))..press();
      model.press();
      model.step(0.05);
      expect(model.airborne, isTrue);
      final lift = model.lift;
      model.press(); // no double jump
      model.step(0.05);
      expect(model.lift, greaterThan(lift));
      for (var i = 0; i < 40; i++) {
        model.step(0.05);
      }
      expect(model.airborne, isFalse);
    });

    test('riding into an obstacle wipes out and records the best', () {
      final model = SkateGameModel(random: math.Random(2))..press();
      var crashed = false;
      for (var i = 0; i < 2000 && !crashed; i++) {
        crashed = model.step(1 / 60);
      }
      expect(crashed, isTrue);
      expect(model.phase, SkatePhase.crashed);
      expect(SkateGameModel.best, model.score);
      final distance = model.distance;
      expect(model.step(1), isFalse);
      expect(model.distance, distance);
      model.press();
      expect(model.phase, SkatePhase.running);
      expect(model.obstacles, isEmpty);
      expect(model.distance, 0);
    });

    test('every obstacle can be cleared at every speed', () {
      for (var seed = 0; seed < 25; seed++) {
        expect(_botSurvives(seed), isTrue, reason: 'seed $seed');
      }
    });

    test('obstacle sprites are rectangular', () {
      for (final rows in skateObstacleSprites.values) {
        expect(rows.map((r) => r.length).toSet(), hasLength(1));
      }
    });
  });

  group('install progress', () {
    const windowsRun = [
      'Downloading https://raw.githubusercontent.com/NousResearch/hermes-agent/main/scripts/install.ps1',
      'Running the official Hermes installer',
      '-> installing git 2.56.1+1 (win32-x64)',
      '[OK] prerequisites ok (git)',
      '-> Installing the latest stable release (v0.23.6)',
      '-> Cloning https://github.com/NousResearch/hermes-agent.git (main)',
      '[OK] Hermes Agent cloned',
      '-> downloading uv 0.13.5 (win32-x64)',
      '-> Downloading Python 3.14',
      '[OK] bootstrap Python ready; PM prepares the dependency environment',
      '  node:  25.4%  8.0 MiB / 31.5 MiB',
      '  node: 100.0%  31.5 MiB / 31.5 MiB',
      '[OK] dependencies installed',
      '[OK] app products and hermes command ready',
      '[OK] config prepared in C:\\x',
      '[OK] Hermes Agent install complete. Run: hermes',
    ];

    test('only moves forward and stops short of 100 %', () {
      var last = -1.0;
      for (var i = 0; i <= windowsRun.length; i++) {
        final value = hermesInstallProgress(windowsRun.take(i));
        expect(value, greaterThanOrEqualTo(last), reason: 'line $i');
        expect(value, lessThan(1));
        last = value;
      }
      expect(hermesInstallProgress(const []), 0);
      expect(hermesInstallProgress(windowsRun.take(4)), closeTo(0.06, 0.001));
      expect(hermesInstallProgress(windowsRun.take(13)), closeTo(0.86, 0.001));
      expect(hermesInstallProgress(windowsRun), 0.99);
    });

    test('a long stage creeps towards the next step but never past it', () {
      final lines = [
        '[OK] bootstrap Python ready',
        for (var i = 0; i < 500; i++) 'Installing package $i',
      ];
      final value = hermesInstallProgress(lines);
      expect(value, greaterThan(0.6));
      expect(value, lessThan(0.86));
    });

    testWidgets('the bar shows its label and a whole percentage', (
      tester,
    ) async {
      await tester.pumpWidget(
        _wrap(const NgInstallBar(label: 'Installing Hermes…', fraction: 0.427)),
      );
      expect(find.text('Installing Hermes…'), findsOneWidget);
      expect(find.text('42%'), findsOneWidget);
      await tester.pumpWidget(
        _wrap(const NgInstallBar(label: 'Starting…', fraction: null)),
      );
      expect(find.text('Starting…'), findsOneWidget);
      expect(find.textContaining('%'), findsNothing);
      await tester.pumpWidget(const SizedBox());
    });
  });

  group('widget', () {
    testWidgets('waits for a tap, then plays, and Space jumps', (tester) async {
      await tester.pumpWidget(_wrap(SkateGame(random: math.Random(3))));
      expect(find.text('Tap to skate while you wait'), findsOneWidget);
      await tester.pump(const Duration(milliseconds: 200));
      expect(tester.hasRunningAnimations, isFalse);

      await tester.tap(find.byKey(const ValueKey('ng-skate-game')));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 100));
      expect(find.byKey(const ValueKey('ng-skate-message')), findsNothing);
      expect(tester.hasRunningAnimations, isTrue);

      final state = tester.state<SkateGameState>(find.byType(SkateGame));
      await tester.sendKeyEvent(LogicalKeyboardKey.space);
      await tester.pump(const Duration(milliseconds: 50));
      expect(state.model.airborne, isTrue);

      // Left alone it wipes out, stops its loop and offers another go.
      for (
        var i = 0;
        i < 1200 && state.model.phase == SkatePhase.running;
        i++
      ) {
        await tester.pump(const Duration(milliseconds: 16));
      }
      expect(state.model.phase, SkatePhase.crashed);
      expect(find.text('Wiped out. Tap to go again'), findsOneWidget);
      await tester.pump(const Duration(milliseconds: 100));
      expect(tester.hasRunningAnimations, isFalse);
      await tester.pumpWidget(const SizedBox());
    });

    testWidgets('a computer is told to click, a phone to tap', (tester) async {
      debugDefaultTargetPlatformOverride = TargetPlatform.windows;
      await tester.pumpWidget(_wrap(const SkateGame()));
      expect(
        find.text('Click or press Space to skate while you wait'),
        findsOneWidget,
      );
      expect(find.textContaining('Tap'), findsNothing);
      await tester.pumpWidget(const SizedBox());
      debugDefaultTargetPlatformOverride = null;
    });

    test('text names the machine: a Mac is a Mac, the rest are a PC', () {
      final en = lookupAppLocalizations(const Locale('en'));
      debugDefaultTargetPlatformOverride = TargetPlatform.macOS;
      expect(desktopDeviceName, 'Mac');
      debugDefaultTargetPlatformOverride = TargetPlatform.linux;
      expect(desktopDeviceName, 'PC');
      debugDefaultTargetPlatformOverride = null;
      expect(
        en.ng_this_gateway_and_its_saved_sign_desktop('PC'),
        'This gateway and its saved sign-in are removed from this PC, in '
        'both interfaces. Your chats stay on the gateway.',
      );
      // Every language has the desktop wording, with the name in it and no
      // word for a phone left behind.
      for (final locale in AppLocalizations.supportedLocales) {
        final l = lookupAppLocalizations(locale);
        for (final text in [
          l.ng_stored_encrypted_on_this_phone_and_desktop('Mac'),
          l.ng_turn_on_tailscale_on_this_phone_desktop('Mac'),
          l.ng_check_that_tailscale_is_on_on_desktop('Mac'),
          l.projects_root_description_desktop('Mac'),
          l.attachment_preview_too_large_desktop('Mac'),
        ]) {
          expect(text, contains('Mac'), reason: '$locale');
        }
      }
    });

    testWidgets('the floating window waits for a tap and closes from its '
        'button', (tester) async {
      await tester.pumpWidget(
        _wrap(
          Builder(
            builder: (context) => TextButton(
              onPressed: () => showSkateWindow(context),
              child: const Text('open'),
            ),
          ),
        ),
      );
      await tester.tap(find.text('open'));
      await tester.pumpAndSettle();
      expect(find.byKey(const ValueKey('ng-skate-window')), findsOneWidget);
      expect(find.text('Skate'), findsOneWidget);
      // Opened for its own sake: no "while you wait", and nothing runs yet.
      expect(find.text('Tap to play'), findsOneWidget);
      expect(tester.hasRunningAnimations, isFalse);
      // The window stands off the screen behind it with a shadow.
      expect(
        tester
            .widget<Material>(find.byKey(const ValueKey('ng-skate-window')))
            .elevation,
        greaterThan(8),
      );
      await tester.tap(find.byKey(const ValueKey('ng-skate-window-game')));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 100));
      expect(tester.hasRunningAnimations, isTrue);
      await tester.tap(find.byKey(const ValueKey('ng-skate-close')));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 400));
      expect(find.byKey(const ValueKey('ng-skate-window')), findsNothing);
      expect(tester.hasRunningAnimations, isFalse);
      await tester.pumpWidget(const SizedBox());
    });

    testWidgets('from a menu the menu closes and the window glows in the '
        'theme colour over the screen behind it', (tester) async {
      await tester.pumpWidget(
        _wrap(
          Builder(
            builder: (context) => TextButton(
              onPressed: () => Navigator.of(context).push(
                MaterialPageRoute<void>(
                  builder: (menu) => Scaffold(
                    body: TextButton(
                      onPressed: () => openSkateFromMenu(menu),
                      child: const Text('menu item'),
                    ),
                  ),
                ),
              ),
              child: const Text('the chat'),
            ),
          ),
        ),
      );
      await tester.tap(find.text('the chat'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('menu item'));
      await tester.pumpAndSettle();
      // The menu is gone; the window sits over the chat.
      expect(find.text('menu item'), findsNothing);
      expect(find.text('the chat'), findsOneWidget);
      expect(find.byKey(const ValueKey('ng-skate-window')), findsOneWidget);
      final glow = tester.widget<DecoratedBox>(
        find.byKey(const ValueKey('ng-skate-glow')),
      );
      final shadows = (glow.decoration as BoxDecoration).boxShadow!;
      final accent = NgColors.build(
        Brightness.dark,
        NextGenLook.instance.accent,
        false,
        true,
      ).accent;
      expect(shadows, isNotEmpty);
      for (final shadow in shadows) {
        expect(shadow.color.withValues(alpha: 1), accent);
      }
      await tester.tap(find.byKey(const ValueKey('ng-skate-close')));
      await tester.pumpAndSettle();
      expect(find.byKey(const ValueKey('ng-skate-window')), findsNothing);
      expect(find.text('the chat'), findsOneWidget);
      await tester.pumpWidget(const SizedBox());
    });

    testWidgets('on a phone the window sits near the bottom; on a wide '
        'screen it is centred', (tester) async {
      addTearDown(tester.view.reset);
      tester.view.devicePixelRatio = 1;
      for (final (size, bottom) in [
        (const Size(390, 844), true),
        (const Size(1280, 800), false),
      ]) {
        tester.view.physicalSize = size;
        await tester.pumpWidget(
          _wrap(
            Builder(
              builder: (context) => TextButton(
                onPressed: () => showSkateWindow(context),
                child: const Text('open'),
              ),
            ),
          ),
        );
        await tester.tap(find.text('open'));
        await tester.pumpAndSettle();
        final box = tester.getRect(
          find.byKey(const ValueKey('ng-skate-window')),
        );
        final below = size.height - box.bottom, above = box.top;
        if (bottom) {
          expect(below, lessThan(60));
          expect(above, greaterThan(below * 4));
        } else {
          expect((above - below).abs(), lessThan(2));
        }
        await tester.tap(find.byKey(const ValueKey('ng-skate-close')));
        await tester.pumpAndSettle();
        await tester.pumpWidget(const SizedBox());
      }
    });

    testWidgets('a game nobody played is disposed cleanly', (tester) async {
      await tester.pumpWidget(_wrap(const SkateGame()));
      await tester.pumpWidget(const SizedBox());
      expect(tester.takeException(), isNull);
    });

    testWidgets('preview capture', (tester) async {
      final out = Platform.environment['ARES_WHEEL_PREVIEW'];
      if (out == null || out.isEmpty) return;
      await tester.runAsync(_loadFonts);
      tester.view.physicalSize = const Size(800, 900);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.reset);
      for (final brightness in Brightness.values) {
        await tester.pumpWidget(
          _wrap(
            Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                const NgInstallBar(label: 'Installing Hermes…', fraction: 0.42),
                const SizedBox(height: 10),
                SkateGame(key: const ValueKey('idle'), random: math.Random(5)),
                const SizedBox(height: 10),
                SkateGame(key: const ValueKey('run'), random: math.Random(5)),
                const SizedBox(height: 10),
                SkateGame(key: const ValueKey('air'), random: math.Random(5)),
                const SizedBox(height: 10),
                SkateGame(key: const ValueKey('down'), random: math.Random(5)),
              ],
            ),
            brightness: brightness,
          ),
        );
        SkateGameState game(String key) =>
            tester.state<SkateGameState>(find.byKey(ValueKey(key)));
        // Drive the models directly so each strip holds one moment.
        final run = game('run').model..press();
        for (var i = 0; i < 150; i++) {
          final near = run.obstacles.any((o) => o.x < 40 && o.x > 24);
          if (near) run.press();
          run.step(1 / 60);
        }
        final air = game('air').model..press();
        for (var i = 0; i < 118; i++) {
          air.step(1 / 60);
        }
        air.press();
        for (var i = 0; i < 12; i++) {
          air.step(1 / 60);
        }
        final down = game('down').model..press();
        while (!down.step(1 / 60)) {}
        for (final key in ['run', 'air', 'down']) {
          // ignore: invalid_use_of_protected_member
          game(key).setState(() {});
        }
        await tester.pump();
        await tester.runAsync(() async {
          final boundary = tester.renderObject<RenderRepaintBoundary>(
            find.byKey(const ValueKey('root')),
          );
          final image = await boundary.toImage(pixelRatio: 3);
          final bytes = await image.toByteData(format: ui.ImageByteFormat.png);
          await File(
            '$out/skate-${brightness.name}.png',
          ).writeAsBytes(bytes!.buffer.asUint8List());
        });
      }
      await tester.pumpWidget(const SizedBox());
    });
  });
}
