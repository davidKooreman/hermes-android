// An agent's chat (Agents menu) shows the agent: its avatar and name in the
// bar instead of the chat title, and a large avatar and name greeting an
// empty chat instead of the Ares brand.
import 'dart:io';
import 'dart:ui' as ui;

import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:hermes_android/core/bots/agent_activity.dart';
import 'package:hermes_android/core/bots/pantheon.dart';
import 'package:hermes_android/core/services/connection_manager.dart';
import 'package:hermes_android/l10n/app_localizations.dart';
import 'package:hermes_android/nextgen/data/chat_controller.dart';
import 'package:hermes_android/nextgen/data/nextgen_gateway.dart';
import 'package:hermes_android/nextgen/nextgen_preferences.dart';
import 'package:hermes_android/nextgen/theme/nextgen_theme.dart';
import 'package:hermes_android/nextgen/ui/chat_view.dart';
import 'package:hermes_android/nextgen/ui/nextgen_scope.dart';
import 'package:shared_preferences/shared_preferences.dart';

void main() {
  setUp(() => SharedPreferences.setMockInitialValues({}));

  Future<void> pump(WidgetTester tester, NgChatAgent? agent) async {
    tester.view.physicalSize = const Size(420, 820);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    final prefs = await SharedPreferences.getInstance();
    final connection = SavedConnection(
      id: 'c1',
      label: 'Home',
      host: '127.0.0.1',
      port: 9,
      apiKey: '',
      desktopGatewayUrl: 'http://127.0.0.1:9',
      singleLogin: true,
      signInMethod: 'none',
    );
    final gateway = NextGenGateway(connection);
    final chat = NgChatController(
      gateway,
      sessionId: 'stored',
      title: 'Bot Chat',
    )..runtimeId = 'stored';
    chat.debugApplyHistory(const []);
    addTearDown(() {
      chat.dispose();
      gateway.dispose();
    });
    await tester.pumpWidget(
      RepaintBoundary(
        key: const ValueKey('shot'),
        child: MaterialApp(
          theme: nextGenTheme(Brightness.dark, NextGenLook.instance),
          localizationsDelegates: AppLocalizations.localizationsDelegates,
          supportedLocales: AppLocalizations.supportedLocales,
          home: NgScope(
            connManager: ConnectionManager(prefs),
            gateway: gateway,
            connections: [connection],
            switchTo: (_) async {},
            addGateway: () async {},
            signOut: (_) async {},
            reload: () async {},
            signInAgain: () async {},
            child: NgChatView(chat: chat, agent: agent),
          ),
        ),
      ),
    );
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 300));
  }

  NgChatAgent athena() => NgChatAgent(
    name: 'ResearchBot',
    subtitle: 'Reads papers · gpt-5',
    showBack: true,
    face: (size) => PantheonMedallion(
      god: pantheonGod('athena') ?? pantheonGods.first,
      tone: 'theme',
      size: size,
    ),
  );

  testWidgets('the bar and an empty chat show the agent', (tester) async {
    await pump(tester, athena());
    final bar = find.byKey(const ValueKey('ng-agent-chat-title'));
    expect(bar, findsOneWidget);
    expect(
      find.descendant(of: bar, matching: find.byType(PantheonMedallion)),
      findsOneWidget,
    );
    expect(
      find.descendant(of: bar, matching: find.text('ResearchBot')),
      findsOneWidget,
    );
    expect(find.text('Bot Chat'), findsNothing);

    final intro = find.byKey(const ValueKey('ng-agent-chat-intro'));
    expect(intro, findsOneWidget);
    expect(
      find.descendant(of: intro, matching: find.byType(PantheonMedallion)),
      findsOneWidget,
    );
    expect(
      find.descendant(of: intro, matching: find.text('ResearchBot')),
      findsOneWidget,
    );
    expect(find.text('Reads papers · gpt-5'), findsOneWidget);
    expect(find.byKey(const ValueKey('ng-agent-chat-back')), findsOneWidget);

    final dir = Platform.environment['ARES_AGENT_CHAT_PREVIEW'];
    if (dir != null) {
      await tester.runAsync(() async {
        final boundary = tester.renderObject<RenderRepaintBoundary>(
          find.byKey(const ValueKey('shot')),
        );
        final image = await boundary.toImage();
        final png = await image.toByteData(format: ui.ImageByteFormat.png);
        File('$dir/agent-chat.png').writeAsBytesSync(png!.buffer.asUint8List());
      });
    }
  });

  testWidgets('the bar shows the agent\'s live status and halo', (
    tester,
  ) async {
    var activity = AgentActivity.working;
    final board = ValueNotifier(activity);
    addTearDown(board.dispose);
    await pump(
      tester,
      NgChatAgent(
        name: 'ResearchBot',
        showBack: true,
        face: (size) => ValueListenableBuilder(
          valueListenable: board,
          builder: (_, a, _) => PantheonMedallion(
            god: pantheonGod('athena') ?? pantheonGods.first,
            size: size,
            activity: a,
          ),
        ),
        status: (_) => ValueListenableBuilder(
          valueListenable: board,
          builder: (_, a, _) => AgentActivityLabel(activity: a),
        ),
      ),
    );
    final bar = find.byKey(const ValueKey('ng-agent-chat-title'));
    expect(
      find.descendant(
        of: bar,
        matching: find.byKey(const ValueKey('agent-status-working')),
      ),
      findsOneWidget,
    );
    expect(
      find.descendant(
        of: bar,
        matching: find.byKey(const ValueKey('agent-halo-working')),
      ),
      findsOneWidget,
    );
    expect(
      find.descendant(of: bar, matching: find.text('Working')),
      findsOneWidget,
    );
    final dir = Platform.environment['ARES_AGENT_CHAT_PREVIEW'];
    if (dir != null) {
      await tester.pump(const Duration(milliseconds: 500));
      await tester.runAsync(() async {
        final boundary = tester.renderObject<RenderRepaintBoundary>(
          find.byKey(const ValueKey('shot')),
        );
        final image = await boundary.toImage();
        final png = await image.toByteData(format: ui.ImageByteFormat.png);
        File(
          '$dir/agent-chat-working.png',
        ).writeAsBytesSync(png!.buffer.asUint8List());
      });
    }
    for (final next in [AgentActivity.waiting, AgentActivity.error]) {
      activity = next;
      board.value = activity;
      await tester.pump();
      expect(find.byKey(ValueKey('agent-status-${next.name}')), findsOneWidget);
    }
    board.value = AgentActivity.idle;
    await tester.pump();
    expect(find.textContaining('agent-status-'), findsNothing);
    expect(find.text('Working'), findsNothing);
    await tester.pumpWidget(const SizedBox());
  });

  testWidgets('an ordinary chat keeps its title and no agent intro', (
    tester,
  ) async {
    await pump(tester, null);
    expect(find.byKey(const ValueKey('ng-agent-chat-title')), findsNothing);
    expect(find.byKey(const ValueKey('ng-agent-chat-intro')), findsNothing);
    expect(find.text('Bot Chat'), findsOneWidget);
  });
}
