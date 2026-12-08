import 'dart:io';
import 'dart:ui' as ui;

import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:hermes_android/core/screens/bots_roster_widgets.dart';
import 'package:hermes_android/core/screens/bots_screen.dart';
import 'package:hermes_android/core/services/connection_manager.dart';
import 'package:hermes_android/l10n/app_localizations.dart';
import 'package:hermes_android/nextgen/nextgen_preferences.dart';
import 'package:hermes_android/nextgen/theme/nextgen_theme.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'support/bots_review_fixture.dart';

final _theme = nextGenTheme(Brightness.dark, NextGenLook.instance);

/// The Agents screen at [size], its chats stopped at the gateway seam.
Future<BotsReviewGateway> _pump(
  WidgetTester tester,
  Size size, {
  List<BotChatPage>? opened,
}) async {
  tester.view.physicalSize = size;
  tester.view.devicePixelRatio = 1;
  addTearDown(tester.view.reset);
  final gateway = BotsReviewGateway();
  final owner = botsReviewOwner(gateway);
  addTearDown(owner.close);
  await tester.pumpWidget(
    RepaintBoundary(
      key: const ValueKey('shot'),
      child: MaterialApp(
        debugShowCheckedModeBanner: false,
        theme: _theme,
        localizationsDelegates: AppLocalizations.localizationsDelegates,
        supportedLocales: AppLocalizations.supportedLocales,
        home: BotsScreen(
          owner: owner,
          route: owner.route(),
          connection: botsReviewConnection,
          openBotChat: opened == null
              ? null
              : (context, page) async => opened.add(page),
          chatGatewayFactory: (SavedConnection connection) =>
              throw StateError('fixture stops here'),
        ),
      ),
    ),
  );
  await botsShown(tester, find.text('WorkBot'));
  await botsStep(tester, 4);
  return gateway;
}

Future<void> _shot(WidgetTester tester, String name) async {
  final out = Platform.environment['ARES_WHEEL_PREVIEW'];
  if (out == null) return;
  await tester.runAsync(() async {
    final boundary = tester.renderObject<RenderRepaintBoundary>(
      find.byKey(const ValueKey('shot')),
    );
    final image = await boundary.toImage(pixelRatio: 2);
    final bytes = await image.toByteData(format: ui.ImageByteFormat.png);
    await File('$out/$name.png').writeAsBytes(bytes!.buffer.asUint8List());
  });
}

void main() {
  // The app's own font, so widths are the real ones (the test font is far
  // wider, and would hide the tab names).
  setUpAll(() async {
    final loader = FontLoader('Geist');
    for (final file in Directory(
      'assets/fonts/geist',
    ).listSync().whereType<File>()) {
      if (file.path.contains('Geist-') && file.path.endsWith('.ttf')) {
        loader.addFont(
          Future.value(file.readAsBytesSync().buffer.asByteData()),
        );
      }
    }
    await loader.load();
    // For the preview captures only: the icon font, from the Flutter SDK.
    final icons = Platform.environment['ARES_PREVIEW_ICONS'];
    if (icons != null && File(icons).existsSync()) {
      final material = FontLoader('MaterialIcons')
        ..addFont(
          Future.value(File(icons).readAsBytesSync().buffer.asByteData()),
        );
      await material.load();
    }
  });
  setUp(() => SharedPreferences.setMockInitialValues({}));

  testWidgets('on a phone: a header, the pill switcher, rooms above the '
      'agents, flat rows; a tap opens the chat', (tester) async {
    final opened = <BotChatPage>[];
    await _pump(tester, const Size(412, 880), opened: opened);
    expect(find.byType(AppBar), findsNothing);
    expect(find.byType(AgentsHeader), findsOneWidget);
    expect(
      find.text('2 agents · ${botsReviewConnection.label}'),
      findsOneWidget,
    );
    // Every tab is named: nothing is an unlabelled icon at this size.
    final tabs = find.byKey(const Key('bots-tabs'));
    for (final tab in ['Agents', 'Rooms', 'Routines', 'Screen']) {
      expect(find.descendant(of: tabs, matching: find.text(tab)), findsOne);
    }
    // The room is listed above the agents, under its own heading.
    expect(find.text('ROOMS'), findsOneWidget);
    final room = find.byKey(const Key('bots-roster-room-room-ops'));
    expect(room, findsOneWidget);
    expect(
      tester.getTopLeft(room).dy,
      lessThan(tester.getTopLeft(find.byKey(const Key('bots-row-workbot'))).dy),
    );
    // Rows are flat: no card behind an agent that is not selected.
    expect(find.byType(Card), findsNothing);
    expect(find.byType(AgentRow), findsNWidgets(3));
    await _shot(tester, 'agents-phone');

    await tester.tap(find.text('WorkBot'));
    await botsStep(tester, 4);
    expect(opened.single.profile, 'workbot');
    expect(opened.single.name, 'WorkBot');
    expect(opened.single.embedded, isFalse);
    // A long press is the way to the details.
    await tester.longPress(find.text('WorkBot'));
    await botsStep(tester, 4);
    expect(find.byKey(const Key('bots-change-avatar')), findsOneWidget);
    expect(find.text('Open Bot Chat'), findsOneWidget);
    await _shot(tester, 'agents-phone-details');
    await tester.pumpWidget(const SizedBox());
  });

  testWidgets('on a wide screen: the roster, the chosen agent\'s chat and '
      'its overview side by side', (tester) async {
    await _pump(tester, const Size(1400, 900));
    // Nothing is chosen, and nothing was opened, until the user picks.
    expect(find.byKey(const Key('bots-pane-empty')), findsOneWidget);
    expect(find.text('Choose an agent to open its chat.'), findsOneWidget);
    expect(find.byKey(const Key('bots-overview')), findsNothing);
    expect(find.byType(BotChatPage), findsNothing);

    await tester.tap(find.text('WorkBot'));
    await botsStep(tester, 6);
    final chat = tester.widget<BotChatPage>(find.byType(BotChatPage));
    expect(chat.embedded, isTrue);
    expect(chat.profile, 'workbot');
    // The chat has the agent's own header, not a page bar.
    expect(find.byType(BotChatHeader), findsOneWidget);
    expect(find.byType(AppBar), findsNothing);
    expect(find.textContaining('fixture stops here'), findsOneWidget);
    // The row is marked, and the overview lists the agent's routines.
    final row = tester.widget<AgentRow>(
      find.descendant(
        of: find.byKey(const Key('bots-row-workbot')),
        matching: find.byType(AgentRow),
      ),
    );
    expect(row.selected, isTrue);
    final overview = find.byKey(const Key('bots-overview'));
    expect(overview, findsOneWidget);
    expect(
      find.descendant(of: overview, matching: find.text('Stand-up')),
      findsOneWidget,
    );
    expect(
      find.descendant(of: overview, matching: find.byType(Switch)),
      findsOneWidget,
    );
    // Left to right: roster, chat, overview.
    final list = tester.getRect(find.byKey(const Key('bots-row-workbot')));
    final pane = tester.getRect(find.byType(BotChatPage));
    final side = tester.getRect(overview);
    expect(list.right, lessThanOrEqualTo(pane.left));
    expect(pane.right, lessThanOrEqualTo(side.left));
    await _shot(tester, 'agents-wide');

    // Another tab takes the place of the chat; the roster stays.
    await tester.tap(
      find.descendant(
        of: find.byKey(const Key('bots-tabs')),
        matching: find.text('Routines'),
      ),
    );
    await botsStep(tester, 6);
    expect(find.byType(BotChatPage), findsNothing);
    expect(find.byKey(const Key('bots-row-workbot')), findsOneWidget);
    await tester.pumpWidget(const SizedBox());
  });

  testWidgets('between the two: the roster and the chat, without the '
      'overview', (tester) async {
    await _pump(tester, const Size(1100, 800));
    await tester.tap(find.text('ResearchBot'));
    await botsStep(tester, 6);
    expect(find.byType(BotChatPage), findsOneWidget);
    expect(find.byKey(const Key('bots-overview')), findsNothing);
    await tester.pumpWidget(const SizedBox());
  });
}
