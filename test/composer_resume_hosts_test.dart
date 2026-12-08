// A pushed chat route (`resumableChatRoute`) opens a resumed pick in its
// place so the routes under it stay intact and the replacement is reported.
import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:hermes_android/core/models/session.dart';
import 'package:hermes_android/core/theme/hermes_theme.dart';
import 'package:hermes_android/core/widgets/resumable_chat_route.dart';
import 'package:hermes_android/l10n/app_localizations.dart';

Session _row(String id) => Session(
  id: id,
  title: 'Chat $id',
  model: 'm',
  source: 'api_server',
  messageCount: 1,
  isActive: false,
  preview: '',
  startedAt: 1,
);

void main() {
  testWidgets('a pushed chat route opens the pick in its place: the host '
      'under it stays and the new route is reported', (tester) async {
    final replaced = <String>[];
    Widget build(Session session, Future<void> Function(Session) open) =>
        Scaffold(
          body: Column(
            children: [
              Text('CHAT:${session.id}'),
              TextButton(
                onPressed: () => open(_row('other')),
                child: const Text('Pick other'),
              ),
            ],
          ),
        );
    final navigator = GlobalKey<NavigatorState>();
    await tester.pumpWidget(
      MaterialApp(
        navigatorKey: navigator,
        theme: hermesTheme(Brightness.light),
        localizationsDelegates: AppLocalizations.localizationsDelegates,
        supportedLocales: AppLocalizations.supportedLocales,
        home: const Scaffold(body: Text('HOST-SHELL')),
      ),
    );
    unawaited(
      navigator.currentState!.push(
        resumableChatRoute(
          _row('first'),
          build,
          onReplaced: (route, session, closed) => replaced.add(session.id),
        ),
      ),
    );
    await tester.pumpAndSettle();
    expect(find.text('CHAT:first'), findsOneWidget);

    await tester.tap(find.text('Pick other'));
    await tester.pumpAndSettle();

    expect(find.text('CHAT:other'), findsOneWidget);
    expect(find.text('CHAT:first'), findsNothing);
    expect(replaced, ['other']);
    // The picked chat took the first one's place: Back is the host.
    navigator.currentState!.pop();
    await tester.pumpAndSettle();
    expect(find.text('CHAT:other'), findsNothing);
    expect(find.text('HOST-SHELL'), findsOneWidget);
  });
}
