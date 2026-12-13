// Clarify options used to be single-line chips that cut long wording off, so
// only the first few words could be read. Each option is now a full-width row
// whose text wraps onto as many lines as it needs.
import 'dart:io';
import 'dart:ui' as ui;

import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter/services.dart' show FontLoader;
import 'package:flutter_test/flutter_test.dart';
import 'package:hermes_android/core/services/connection_manager.dart';
import 'package:hermes_android/core/services/ws_client.dart';
import 'package:hermes_android/l10n/app_localizations.dart';
import 'package:hermes_android/nextgen/data/chat_controller.dart';
import 'package:hermes_android/nextgen/data/nextgen_gateway.dart';
import 'package:hermes_android/nextgen/nextgen_preferences.dart';
import 'package:hermes_android/nextgen/theme/nextgen_theme.dart';
import 'package:hermes_android/nextgen/ui/chat_view.dart';
import 'package:hermes_android/nextgen/ui/nextgen_scope.dart';
import 'package:shared_preferences/shared_preferences.dart';

const _long =
    'App website pages AND app-store and Microsoft Store icons for every app, '
    'including the favicons on the store-links and portfolio sites';

void main() {
  setUp(() async {
    SharedPreferences.setMockInitialValues({});
    if ((Platform.environment['ARES_SHOT_DIR'] ?? '').isEmpty) return;
    final fonts = FontLoader('Geist');
    for (final weight in ['Regular', 'Medium', 'SemiBold']) {
      fonts.addFont(
        Future.value(
          File(
            'assets/fonts/geist/Geist-$weight.ttf',
          ).readAsBytesSync().buffer.asByteData(),
        ),
      );
    }
    await fonts.load();
  });

  Future<({NgChatController chat, List<Map<String, dynamic>> answers})> pump(
    WidgetTester tester, {
    bool multiSelect = false,
    double textScale = 1,
  }) async {
    tester.view.physicalSize = const Size(360, 780);
    tester.view.devicePixelRatio = 1;
    tester.platformDispatcher.textScaleFactorTestValue = textScale;
    addTearDown(tester.view.reset);
    addTearDown(tester.platformDispatcher.clearTextScaleFactorTestValue);
    final prefs = await SharedPreferences.getInstance();
    final connection = SavedConnection(
      id: 'c1',
      label: 'Home',
      host: '127.0.0.1',
      port: 9,
      apiKey: 'k',
      desktopGatewayUrl: 'http://127.0.0.1:9',
      singleLogin: true,
      signInMethod: 'none',
    );
    final gateway = NextGenGateway(connection);
    final chat = NgChatController(gateway, sessionId: 'stored', title: 'Chat')
      ..runtimeId = 'stored';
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
            child: NgChatView(chat: chat),
          ),
        ),
      ),
    );
    await tester.pump(const Duration(milliseconds: 300));
    final answers = <Map<String, dynamic>>[];
    gateway.debugRequest(
      GatewayServerRequest.synthetic(
        id: 'srq-1',
        method: 'clarify',
        params: {
          'session_id': 'stored',
          'questions': [
            {
              'qid': 'q1',
              'question': 'What should the favicon check cover?',
              'choices': ['Only the app pages', _long, 'Everything'],
              'multi_select': multiSelect,
            },
          ],
        },
        respond: (result) {
          answers.add(result);
          return true;
        },
      ),
    );
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 300));
    return (chat: chat, answers: answers);
  }

  testWidgets('a long option shows all its words, wrapped', (tester) async {
    final o = await pump(tester);
    expect(o.chat.request?.kind, NgRequestKind.clarify);
    final text = find.text(_long);
    expect(text, findsOneWidget);
    final paragraph = tester.renderObject<RenderParagraph>(text);
    expect(paragraph.didExceedMaxLines, isFalse);
    // Several lines, all of them laid out (nothing cut off).
    final short = tester.getSize(find.text('Only the app pages')).height;
    expect(tester.getSize(text).height, greaterThan(short * 2));
    // The row grows with its text.
    final row = find.byKey(const ValueKey('clarify-choice-0-1'));
    expect(
      tester.getSize(row).height,
      greaterThan(tester.getSize(text).height),
    );
    // Skip and Answer stay in sight below the options, without scrolling.
    for (final key in ['clarify-skip', 'clarify-answer']) {
      final rect = tester.getRect(find.byKey(ValueKey(key)));
      expect(rect.bottom, lessThanOrEqualTo(780), reason: key);
      expect(rect.top, greaterThan(0), reason: key);
    }
    expect(tester.takeException(), isNull);
    await _maybeShoot(tester, 'clarify_wrap');
  });

  testWidgets('at large text the options still fit and wrap', (tester) async {
    await pump(tester, textScale: 1.6);
    final answer = tester.getRect(find.byKey(const ValueKey('clarify-answer')));
    expect(answer.bottom, lessThanOrEqualTo(780));
    final paragraph = tester.renderObject<RenderParagraph>(find.text(_long));
    expect(paragraph.didExceedMaxLines, isFalse);
    expect(tester.takeException(), isNull);
  });

  testWidgets('tapping a wrapped option picks it and Answer sends it', (
    tester,
  ) async {
    final o = await pump(tester);
    await tester.ensureVisible(
      find.byKey(const ValueKey('clarify-choice-0-1')),
    );
    await tester.tap(find.byKey(const ValueKey('clarify-choice-0-1')));
    await tester.pump();
    // One answer only: picking another replaces it.
    await tester.tap(find.byKey(const ValueKey('clarify-choice-0-2')));
    await tester.pump();
    await tester.tap(find.byKey(const ValueKey('clarify-answer')));
    await tester.pump();
    expect(o.answers.single, {
      'answers': {'q1': 'Everything'},
    });
  });

  testWidgets('several answers can be picked when the question allows it', (
    tester,
  ) async {
    final o = await pump(tester, multiSelect: true);
    for (final j in [0, 1]) {
      await tester.ensureVisible(find.byKey(ValueKey('clarify-choice-0-$j')));
      await tester.tap(find.byKey(ValueKey('clarify-choice-0-$j')));
      await tester.pump();
    }
    await tester.tap(find.byKey(const ValueKey('clarify-answer')));
    await tester.pump();
    final sent = (o.answers.single['answers'] as Map)['q1'] as String;
    expect(sent, contains('Only the app pages'));
    expect(sent, contains('every app'));
  });
}

Future<void> _maybeShoot(WidgetTester tester, String name) async {
  final dir = Platform.environment['ARES_SHOT_DIR'];
  if (dir == null || dir.isEmpty) return;
  await tester.runAsync(() async {
    final boundary =
        tester.renderObject(find.byKey(const ValueKey('shot')))
            as RenderRepaintBoundary;
    final image = await boundary.toImage(pixelRatio: 2);
    final bytes = await image.toByteData(format: ui.ImageByteFormat.png);
    await File('$dir/$name.png').writeAsBytes(bytes!.buffer.asUint8List());
  });
}
