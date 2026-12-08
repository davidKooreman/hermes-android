import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:hermes_android/core/services/connection_manager.dart';
import 'package:hermes_android/core/services/notification_prefs.dart';
import 'package:hermes_android/core/services/ws_client.dart';
import 'package:hermes_android/l10n/app_localizations.dart';
import 'package:hermes_android/nextgen/nextgen_preferences.dart';
import 'package:hermes_android/nextgen/theme/nextgen_theme.dart';
import 'package:hermes_android/nextgen/ui/nextgen_scope.dart';
import 'package:hermes_android/nextgen/ui/parallel_chat_pane.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'support/parallel_workspace_fixture.dart';
import 'support/presence_socket.dart';

/// The workspace gateway with a socket whose gateway accepts presence.
class _PresenceGateway extends ParallelFixtureGateway {
  _PresenceGateway(super.f);
  final presence = PresenceSocket(capable: true);
  @override
  WsClient? get socket => presence;
}

void main() {
  setUp(() {
    notificationPrefs.value = NotificationPrefs.defaults;
  });
  tearDown(() {
    notificationPrefs.value = NotificationPrefs.defaults;
  });

  testWidgets(
    'NextGen parallel panes on one gateway socket claim only the newest input pane',
    (tester) async {
      SharedPreferences.setMockInitialValues({});
      await NotificationPrefsStore.setShareWindowActivity(true);
      tester.view.devicePixelRatio = 1;
      tester.view.physicalSize = const Size(1500, 920);
      addTearDown(tester.view.reset);
      tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
      final manager = ConnectionManager(await SharedPreferences.getInstance());
      final fixture = ParallelFixture(dashboard: true, profile: 'pane-test');
      final g = _PresenceGateway(fixture);
      addTearDown(g.dispose);
      final rows = (await g.api.getSessionsPage()).sessions;
      await tester.pumpWidget(
        MaterialApp(
          theme: nextGenTheme(Brightness.dark, NextGenLook.instance),
          localizationsDelegates: AppLocalizations.localizationsDelegates,
          supportedLocales: AppLocalizations.supportedLocales,
          home: NgScope(
            connManager: manager,
            gateway: g,
            connections: [fixture.connection],
            switchTo: (_) async {},
            addGateway: () async {},
            signOut: (_) async {},
            reload: () async {},
            signInAgain: () async {},
            child: Row(
              children: [
                for (final row in rows)
                  Expanded(
                    child: NgParallelChatPane(
                      gateway: g,
                      session: row,
                      close: () {},
                    ),
                  ),
              ],
            ),
          ),
        ),
      );
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 50));
      expect(g.resumes, unorderedEquals(['alpha', 'beta']));
      Finder pane(String id) => find.byWidgetPredicate(
        (w) => w is NgParallelChatPane && w.session.id == id,
      );
      await tester.tap(pane('beta'));
      await tester.pump();
      await waitRealSeconds(tester, 3);
      await tester.tap(pane('alpha'));
      await tester.pump();
      await waitRealSeconds(tester, 61);
      expectNewestPaneOnly(
        g.presence,
        older: 'runtime-beta',
        newer: 'runtime-alpha',
      );
      await tester.pumpWidget(const SizedBox());
      await tester.pump();
      expect(g.presence.reports.last['sessions'], isEmpty);
    },
  );

  testWidgets('NextGen composer typing claims the pane without a pointer', (
    tester,
  ) async {
    SharedPreferences.setMockInitialValues({});
    await NotificationPrefsStore.setShareWindowActivity(true);
    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
    final manager = ConnectionManager(await SharedPreferences.getInstance());
    final fixture = ParallelFixture(dashboard: true, profile: 'pane-test');
    final g = _PresenceGateway(fixture);
    addTearDown(g.dispose);
    final rows = (await g.api.getSessionsPage()).sessions;
    await tester.pumpWidget(
      MaterialApp(
        theme: nextGenTheme(Brightness.dark, NextGenLook.instance),
        localizationsDelegates: AppLocalizations.localizationsDelegates,
        supportedLocales: AppLocalizations.supportedLocales,
        home: NgScope(
          connManager: manager,
          gateway: g,
          connections: [fixture.connection],
          switchTo: (_) async {},
          addGateway: () async {},
          signOut: (_) async {},
          reload: () async {},
          signInAgain: () async {},
          child: NgParallelChatPane(
            gateway: g,
            session: rows.first,
            close: () {},
          ),
        ),
      ),
    );
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 50));
    expect(g.presence.reports, isEmpty);
    await tester.showKeyboard(find.byKey(const ValueKey('ng-composer-field')));
    await tester.pump();
    final claims = g.presence.reports.length;
    expect(claims, 1, reason: 'focusing the composer is input');
    tester.testTextInput.enterText('typed on a phone');
    await tester.pump();
    expect(g.presence.reports.single['sessions'], ['runtime-${rows.first.id}']);
    await tester.pumpWidget(const SizedBox());
  });

  // Review re-check of 5eedcb09: input at t=0, nothing for 63 s, input
  // again. The claim at t=45 still named the same session, so the fresh
  // input waited for the next 45 s refresh (t=90) while the gateway had aged
  // the t=0 input out at t=60. a8108fc9 and Desktop claim it at once.
  testWidgets(
    'NextGen: input after an idle spell is claimed at once, not at the next refresh',
    (tester) async {
      SharedPreferences.setMockInitialValues({});
      await NotificationPrefsStore.setShareWindowActivity(true);
      tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
      final manager = ConnectionManager(await SharedPreferences.getInstance());
      final fixture = ParallelFixture(dashboard: true, profile: 'pane-test');
      final g = _PresenceGateway(fixture);
      addTearDown(g.dispose);
      final rows = (await g.api.getSessionsPage()).sessions;
      await tester.pumpWidget(
        MaterialApp(
          theme: nextGenTheme(Brightness.dark, NextGenLook.instance),
          localizationsDelegates: AppLocalizations.localizationsDelegates,
          supportedLocales: AppLocalizations.supportedLocales,
          home: NgScope(
            connManager: manager,
            gateway: g,
            connections: [fixture.connection],
            switchTo: (_) async {},
            addGateway: () async {},
            signOut: (_) async {},
            reload: () async {},
            signInAgain: () async {},
            child: NgParallelChatPane(
              gateway: g,
              session: rows.first,
              close: () {},
            ),
          ),
        ),
      );
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 50));
      final session = 'runtime-${rows.first.id}';
      final pane = find.byType(NgParallelChatPane);
      await tester.tap(pane);
      await tester.pump();
      expect(g.presence.reports.single['sessions'], [session]);
      await waitRealSeconds(tester, 63);
      final since = g.presence.clock.elapsed;
      await tester.tap(pane);
      await tester.pump();
      await tester.runAsync(
        () => Future<void>.delayed(const Duration(milliseconds: 300)),
      );
      await tester.pump();
      expectClaimedAtOnce(g.presence, since: since, session: session);
      await tester.pumpWidget(const SizedBox());
      await tester.pump();
      expect(g.presence.reports.last['sessions'], isEmpty);
    },
  );
}
