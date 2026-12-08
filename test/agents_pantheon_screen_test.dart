import 'dart:io';
import 'dart:ui' as ui;

import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:hermes_android/core/bots/pantheon.dart';
import 'package:hermes_android/core/screens/bot_profile_forms.dart';
import 'package:hermes_android/nextgen/nextgen_preferences.dart';
import 'package:hermes_android/nextgen/theme/nextgen_theme.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'support/bots_review_fixture.dart';

final _theme = nextGenTheme(Brightness.dark, NextGenLook.instance);

Future<void> _openPicker(WidgetTester tester) async {
  await botsShown(tester, find.byKey(const Key('bots-row-researchbot')));
  await tester.longPress(find.byKey(const Key('bots-row-researchbot')));
  await botsShown(tester, find.byKey(const Key('bots-change-avatar')));
  // Let the sheet finish sliding in before tapping inside it.
  await botsStep(tester, 6);
  await tester.ensureVisible(find.byKey(const Key('bots-change-avatar')));
  await botsStep(tester, 2);
  await tester.tap(find.byKey(const Key('bots-change-avatar')));
  await botsShown(tester, find.byKey(const ValueKey('pantheon-save')));
  await botsStep(tester, 6);
}

void main() {
  setUp(() => SharedPreferences.setMockInitialValues({}));

  testWidgets('preview capture', (tester) async {
    final out = Platform.environment['ARES_WHEEL_PREVIEW'];
    if (out == null || out.isEmpty) return;
    await tester.runAsync(() async {
      final loader = FontLoader('Geist');
      for (final file in Directory('assets/fonts/geist').listSync()) {
        if (file.path.contains('Geist-') && file.path.endsWith('.ttf')) {
          loader.addFont(
            Future.value(File(file.path).readAsBytesSync().buffer.asByteData()),
          );
        }
      }
      await loader.load();
    });
    tester.view.physicalSize = const Size(420, 860);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    final gateway = BotsReviewGateway();
    final owner = botsReviewOwner(gateway);
    addTearDown(owner.close);
    Future<void> shot(String name) async {
      await tester.runAsync(() async {
        final boundary = tester.renderObject<RenderRepaintBoundary>(
          find.byKey(const ValueKey('shot')),
        );
        final image = await boundary.toImage(pixelRatio: 2);
        final bytes = await image.toByteData(format: ui.ImageByteFormat.png);
        await File('$out/$name.png').writeAsBytes(bytes!.buffer.asUint8List());
      });
    }

    await tester.pumpWidget(
      RepaintBoundary(
        key: const ValueKey('shot'),
        child: botsReviewApp(owner, theme: _theme),
      ),
    );
    await botsShown(tester, find.text('WorkBot'));
    await botsStep(tester);
    await shot('agents-roster');
    await _openPicker(tester);
    await shot('agents-picker');
    await tester.pumpWidget(const SizedBox());
  });

  testWidgets('every agent has a god until a picture says otherwise', (
    tester,
  ) async {
    final gateway = BotsReviewGateway();
    final owner = botsReviewOwner(gateway);
    addTearDown(owner.close);
    await tester.pumpWidget(botsReviewApp(owner, theme: _theme));
    await botsShown(tester, find.text('WorkBot'));
    // The tab is called Agents, and the roster draws medallions, not blobs.
    expect(find.text('Agents'), findsWidgets);
    expect(find.byType(PantheonMedallion), findsWidgets);
    final face = tester.widget<PantheonMedallion>(
      find.byKey(const Key('bots-face-researchbot')),
    );
    expect(face.god, isIn(pantheonGods));
    expect(face.tone, pantheonToneTheme);
    // WorkBot has a picture someone uploaded, and that still wins.
    await botsStep(tester);
    expect(
      tester.widget(find.byKey(const Key('bots-face-workbot'))),
      isA<BotFace>(),
    );
    await tester.pumpWidget(const SizedBox());
  });

  testWidgets('a pick is stored on the profile with its published picture', (
    tester,
  ) async {
    final gateway = BotsReviewGateway();
    final owner = botsReviewOwner(gateway);
    addTearDown(owner.close);
    await tester.pumpWidget(botsReviewApp(owner, theme: _theme));
    await _openPicker(tester);

    await tester.ensureVisible(
      find.byKey(const ValueKey('pantheon-god-hestia')),
    );
    await tester.pump();
    await tester.tap(find.byKey(const ValueKey('pantheon-god-hestia')));
    await tester.pump();
    await tester.ensureVisible(
      find.byKey(const ValueKey('pantheon-tone-mono')),
    );
    await tester.tap(find.byKey(const ValueKey('pantheon-tone-mono')));
    await tester.pump();
    expect(
      tester
          .widget<PantheonMedallion>(
            find.byKey(const ValueKey('pantheon-preview')),
          )
          .god
          .id,
      'hestia',
    );
    await tester.tap(find.byKey(const ValueKey('pantheon-save')));
    await botsStep(tester, 16);

    final asset = gateway.named('profiles.set_asset').single.params;
    expect(asset['name'], 'researchbot');
    expect(asset['asset'], 'avatar');
    final written = gateway
        .named('profiles.configure')
        .map((c) => c.params['ui_meta'])
        .whereType<Map>()
        .where((m) => m.containsKey('ares'))
        .single;
    // Only Ares's own key is sent: Desktop's record is not rewritten.
    expect(written.keys, ['ares']);
    final ares = written['ares'] as Map;
    expect(ares['avatar'], 'pantheon:hestia');
    expect(ares['tone'], 'mono');
    expect(ares['asset_sha'], matches(RegExp(r'^[0-9a-f]{64}$')));

    // The roster now shows the god, not the picture Ares just published.
    final face = tester.widget<PantheonMedallion>(
      find.byKey(const Key('bots-face-researchbot')),
    );
    expect(face.god.id, 'hestia');
    expect(face.tone, 'mono');
    await tester.pumpWidget(const SizedBox());
  });

  testWidgets('without the picture option only the pick is written', (
    tester,
  ) async {
    final gateway = BotsReviewGateway();
    final owner = botsReviewOwner(gateway);
    addTearDown(owner.close);
    await tester.pumpWidget(botsReviewApp(owner, theme: _theme));
    await _openPicker(tester);
    await tester.tap(find.byKey(const ValueKey('pantheon-god-athena')));
    await tester.pump();
    await tester.ensureVisible(find.byKey(const ValueKey('pantheon-publish')));
    await tester.tap(find.byKey(const ValueKey('pantheon-publish')));
    await tester.pump();
    await tester.tap(find.byKey(const ValueKey('pantheon-save')));
    await botsStep(tester, 16);

    expect(gateway.named('profiles.set_asset'), isEmpty);
    final ares =
        gateway
                .named('profiles.configure')
                .map((c) => c.params['ui_meta'])
                .whereType<Map>()
                .where((m) => m.containsKey('ares'))
                .single['ares']
            as Map;
    expect(ares, {'avatar': 'pantheon:athena', 'tone': 'theme'});
    await tester.pumpWidget(const SizedBox());
  });
}
