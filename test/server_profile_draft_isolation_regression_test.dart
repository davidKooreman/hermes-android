import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:hermes_android/core/services/chat_presentation_state.dart';
import 'package:hermes_android/core/services/composer_draft_store.dart';
import 'package:hermes_android/core/services/connection_manager.dart';
import 'package:hermes_android/l10n/app_localizations.dart';
import 'package:hermes_android/nextgen/data/nextgen_gateway.dart';
import 'package:hermes_android/nextgen/nextgen_preferences.dart';
import 'package:hermes_android/nextgen/theme/nextgen_theme.dart';
import 'package:hermes_android/nextgen/ui/nextgen_scope.dart';
import 'package:hermes_android/nextgen/ui/sessions_sidebar.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:shared_preferences/shared_preferences.dart';

class _MemCredStore implements CredentialStore {
  final Map<String, String> _map = {};

  @override
  String? readCached(String key) => _map[key];

  @override
  Future<String?> read(String key) async => _map[key];

  @override
  Future<void> write(String key, String value) async => _map[key] = value;

  @override
  Future<void> delete(String key) async => _map.remove(key);
}

SavedConnection _conn(String? profile, {String id = 'same-server'}) =>
    SavedConnection(
      id: id,
      label: 'Server',
      host: 'example.test',
      port: 443,
      apiKey: '',
      useHttps: true,
      singleLogin: true,
      signInMethod: 'token',
      desktopGatewayUrl: 'https://example.test/dash',
      dashboardPrefix: '/dash',
      deploymentToken: 'tok-1',
      gatewayProfile: profile,
    );

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  setUp(() {
    SharedPreferences.setMockInitialValues({});
  });

  test(
    'ordinary drafts isolate edits, clears, and switch-back across work, home, and Server default',
    () async {
      final work = ChatPresentationRegistry.forConnection(_conn('work'));
      final home = ChatPresentationRegistry.forConnection(_conn('home'));
      final def = ChatPresentationRegistry.forConnection(_conn(null));

      final w1 = work.chatFor('shared-session').openWriter();
      w1.edit('work v1');
      await w1.close();

      final h1 = home.chatFor('shared-session').openWriter();
      expect(await h1.read(), isEmpty);
      h1.edit('home v1');
      await h1.close();

      final d1 = def.chatFor('shared-session').openWriter();
      expect(await d1.read(), isEmpty);
      d1.edit('default v1');
      await d1.close();

      // Clear home draft; work and default must remain intact.
      final hClear = home.chatFor('shared-session').openWriter();
      expect(await hClear.read(), 'home v1');
      hClear.edit('');
      await hClear.close();

      final wBack = work.chatFor('shared-session').openWriter();
      expect(await wBack.read(), 'work v1');
      await wBack.close();

      final dBack = def.chatFor('shared-session').openWriter();
      expect(await dBack.read(), 'default v1');
      await dBack.close();

      final hBack = home.chatFor('shared-session').openWriter();
      expect(await hBack.read(), isEmpty);
      await hBack.close();

      work.close();
      home.close();
      def.close();
    },
  );

  test(
    'aliases and held prompts are isolated for identical local/stored IDs across profiles',
    () async {
      final work = ChatPresentationRegistry.forConnection(_conn('work'));
      final home = ChatPresentationRegistry.forConnection(_conn('home'));

      final wLocal = work.chatFor('local-1').openWriter();
      wLocal.edit('work unsent draft');
      await wLocal.close();
      await ComposerDraftStore.saveHeldPrompts(
        connectionId: wLocal.draftHandle.connectionId,
        sessionId: 'local-1',
        texts: const ['work held prompt'],
      );
      work.bind('local-1', 'shared-stored');
      // Let bind flush through the serialized queue.
      await work.chatFor('shared-stored').openWriter().close();

      final hLocal = home.chatFor('local-1').openWriter();
      expect(await hLocal.read(), isEmpty);
      hLocal.edit('home unsent draft');
      await hLocal.close();
      await ComposerDraftStore.saveHeldPrompts(
        connectionId: hLocal.draftHandle.connectionId,
        sessionId: 'local-1',
        texts: const ['home held prompt'],
      );
      home.bind('local-1', 'shared-stored');
      await home.chatFor('shared-stored').openWriter().close();

      final wStored = work.chatFor('shared-stored').openWriter();
      expect(await wStored.read(), 'work unsent draft');
      expect(
        await ComposerDraftStore.readHeldPrompts(
          connectionId: wStored.draftHandle.connectionId,
          sessionId: 'shared-stored',
        ),
        ['work held prompt'],
      );
      await wStored.close();

      final hStored = home.chatFor('shared-stored').openWriter();
      expect(await hStored.read(), 'home unsent draft');
      expect(
        await ComposerDraftStore.readHeldPrompts(
          connectionId: hStored.draftHandle.connectionId,
          sessionId: 'shared-stored',
        ),
        ['home held prompt'],
      );
      await hStored.close();

      work.close();
      home.close();
    },
  );

  test(
    'one-owner migration moves pre-upgrade legacy drafts/aliases/held prompts only to the saved pre-switch profile',
    () async {
      final prefs = await SharedPreferences.getInstance();
      // Seed a pre-upgrade install: drafts, aliases, and held prompts were
      // saved under raw connection.id while saved_connections already had
      // gateway_profile: 'work' (before post-login switching existed).
      final workSaved = _conn('work', id: 'legacy-conn');
      await ComposerDraftStore.save(
        connectionId: workSaved.id,
        sessionId: 'shared-session',
        text: 'pre-upgrade work draft',
      );
      await ComposerDraftStore.save(
        connectionId: workSaved.id,
        sessionId: 'legacy-local',
        text: 'pre-upgrade local draft',
      );
      await ComposerDraftStore.bind(
        connectionId: workSaved.id,
        localSessionId: 'legacy-local',
        storedSessionId: 'legacy-stored',
      );
      await ComposerDraftStore.saveHeldPrompts(
        connectionId: workSaved.id,
        sessionId: 'shared-session',
        texts: const ['pre-upgrade work held'],
      );
      await prefs.setStringList('saved_connections', [
        jsonEncode(workSaved.toMap()),
      ]);
      final manager = ConnectionManager(
        prefs,
        credentialStore: _MemCredStore(),
        nativePushSupported: false,
      );

      // User upgrades and immediately switches work -> home before opening chat.
      final homeSaved = (await manager.setGatewayProfile(
        workSaved.id,
        'home',
        current: workSaved,
      ))!;

      // Home must NOT inherit work's legacy drafts or held prompts.
      final homeReg = ChatPresentationRegistry.forConnection(homeSaved);
      final homeWriter = homeReg.chatFor('shared-session').openWriter();
      expect(await homeWriter.read(), isEmpty);
      expect(
        await ComposerDraftStore.readHeldPrompts(
          connectionId: homeWriter.draftHandle.connectionId,
          sessionId: 'shared-session',
        ),
        isEmpty,
      );
      await homeWriter.close();
      homeReg.close();

      // Server default (null) must ALSO NOT inherit work's legacy drafts!
      final defaultSaved = (await manager.setGatewayProfile(
        workSaved.id,
        null,
        current: homeSaved,
      ))!;
      final defReg = ChatPresentationRegistry.forConnection(defaultSaved);
      final defWriter = defReg.chatFor('shared-session').openWriter();
      expect(await defWriter.read(), isEmpty);
      expect(
        await ComposerDraftStore.readHeldPrompts(
          connectionId: defWriter.draftHandle.connectionId,
          sessionId: 'shared-session',
        ),
        isEmpty,
      );
      await defWriter.close();
      defReg.close();

      // Returning to work preserves all pre-upgrade data.
      final backWork = (await manager.setGatewayProfile(
        workSaved.id,
        'work',
        current: defaultSaved,
      ))!;
      final workReg = ChatPresentationRegistry.forConnection(backWork);
      final workWriter = workReg.chatFor('shared-session').openWriter();
      expect(await workWriter.read(), 'pre-upgrade work draft');
      expect(
        await ComposerDraftStore.readHeldPrompts(
          connectionId: workWriter.draftHandle.connectionId,
          sessionId: 'shared-session',
        ),
        ['pre-upgrade work held'],
      );
      await workWriter.close();
      final workAlias = workReg.chatFor('legacy-stored').openWriter();
      expect(await workAlias.read(), 'pre-upgrade local draft');
      await workAlias.close();
      workReg.close();
    },
  );

  testWidgets(
    'production consumers: NextGenGateway draftPresentation isolates profiles and sidebar delete only clears active profile',
    (tester) async {
      final workConn = _conn('work');
      final homeConn = _conn('home');
      var deleted = false;
      final workGw = NextGenGateway(
        workConn,
        dashboard: DashboardClient.fromConnection(
          workConn,
          httpClient: MockClient((req) async {
            if (req.method == 'DELETE') {
              deleted = true;
              return http.Response(
                jsonEncode({'ok': true}),
                200,
                headers: {'content-type': 'application/json'},
              );
            }
            return http.Response('{}', 200);
          }),
        ),
      );
      final homeGw = NextGenGateway(
        homeConn,
        dashboard: DashboardClient.fromConnection(
          homeConn,
          httpClient: MockClient((_) async => http.Response('{}', 200)),
        ),
      );
      addTearDown(() {
        workGw.dispose();
        homeGw.dispose();
      });

      final w = workGw.draftPresentation.chatFor('shared-session').openWriter();
      w.edit('work nextgen draft');
      await w.close();
      await ComposerDraftStore.saveHeldPrompts(
        connectionId: w.draftHandle.connectionId,
        sessionId: 'shared-session',
        texts: const ['work held'],
      );

      final h = homeGw.draftPresentation.chatFor('shared-session').openWriter();
      expect(await h.read(), isEmpty);
      h.edit('home nextgen draft');
      await h.close();
      await ComposerDraftStore.saveHeldPrompts(
        connectionId: h.draftHandle.connectionId,
        sessionId: 'shared-session',
        texts: const ['home held'],
      );

      // Delete shared-session in NextGen sidebar scoped to 'work'.
      final prefs = await SharedPreferences.getInstance();
      NgScope scope(Widget child) => NgScope(
        connManager: ConnectionManager(prefs),
        gateway: workGw,
        connections: [workConn],
        switchTo: (_) async {},
        addGateway: () async {},
        signOut: (_) async {},
        reload: () async {},
        signInAgain: () async {},
        child: child,
      );
      final model = NgSessionsModel(scope(const SizedBox()))
        ..sessions = [
          const Session(
            id: 'shared-session',
            title: 'Shared',
            model: 'hermes',
            source: 'mobile',
            messageCount: 1,
            isActive: false,
            preview: '',
            startedAt: 1700000000,
          ),
        ];
      await tester.pumpWidget(
        MaterialApp(
          theme: nextGenTheme(Brightness.dark, NextGenLook.instance),
          localizationsDelegates: AppLocalizations.localizationsDelegates,
          supportedLocales: AppLocalizations.supportedLocales,
          home: scope(
            Scaffold(
              body: NgSessionsSidebar(
                model: model,
                currentSessionId: null,
                onOpen: (_) {},
                onNewChat: () {},
                onDestination: (_) {},
              ),
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();

      expect(find.text('Shared'), findsOneWidget);
      await tester.longPress(find.text('Shared'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Delete').last);
      await tester.pumpAndSettle();
      await tester.tap(find.text('Delete').last);
      await tester.pumpAndSettle();
      expect(deleted, isTrue);

      // Work's draft was cleared by deleting the session in work.
      final wAfter = workGw.draftPresentation
          .chatFor('shared-session')
          .openWriter();
      expect(await wAfter.read(), isEmpty);
      await wAfter.close();

      // Home's draft and held prompt MUST survive work's deletion.
      final hAfter = homeGw.draftPresentation
          .chatFor('shared-session')
          .openWriter();
      expect(await hAfter.read(), 'home nextgen draft');
      expect(
        await ComposerDraftStore.readHeldPrompts(
          connectionId: hAfter.draftHandle.connectionId,
          sessionId: 'shared-session',
        ),
        ['home held'],
      );
      await hAfter.close();

      // removeConnection drops ALL profiles' drafts and held prompts.
      await ComposerDraftStore.removeConnection(workConn.id);
      final hRemoved = homeGw.draftPresentation
          .chatFor('shared-session')
          .openWriter();
      expect(await hRemoved.read(), isEmpty);
      expect(
        await ComposerDraftStore.readHeldPrompts(
          connectionId: hRemoved.draftHandle.connectionId,
          sessionId: 'shared-session',
        ),
        isEmpty,
      );
      await hRemoved.close();
    },
  );
}
