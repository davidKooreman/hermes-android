import 'dart:async';
import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:hermes_android/core/screens/chat_screen.dart';
import 'package:hermes_android/core/services/chat_presentation_state.dart';
import 'package:hermes_android/core/services/composer_draft_store.dart';
import 'package:hermes_android/core/services/connection_manager.dart';
import 'package:hermes_android/core/services/gateway_turn_application_controller.dart';
import 'package:hermes_android/l10n/app_localizations.dart';
import 'package:hermes_android/nextgen/data/chat_controller.dart';
import 'package:hermes_android/nextgen/data/nextgen_gateway.dart';
import 'package:hermes_android/nextgen/nextgen_preferences.dart';
import 'package:hermes_android/nextgen/theme/nextgen_theme.dart';
import 'package:hermes_android/nextgen/ui/chat_view.dart';
import 'package:hermes_android/nextgen/ui/nextgen_scope.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'support/pump_chat_updates.dart';

class _Reads {
  final checks = <String>[];
  final rows = [
    {'id': 1, 'role': 'user', 'content': 'first'},
    {'id': 2, 'role': 'assistant', 'content': 'not a prompt'},
    {'id': 3, 'role': 'user', 'content': 'second'},
  ];
  Completer<http.Response>? pending;
  http.Response missing() => http.Response(
    '{"error":{"code":"session_not_found","message":"Gone"}}',
    404,
  );
  Future<http.Response> answer(String path) async {
    if (path.endsWith('/messages')) {
      return http.Response(
        jsonEncode({'data': path.contains('gone') ? rows : []}),
        200,
      );
    }
    if (path.endsWith('/gone')) {
      checks.add(path);
      return pending?.future ?? missing();
    }
    return http.Response('{}', 200);
  }
}

class _Dashboard extends DashboardClient {
  _Dashboard(this.reads)
    : super(
        host: 'fixture.invalid',
        httpClient: MockClient((_) async => http.Response('{}', 200)),
      );
  final _Reads reads;
  @override
  Future<http.Response> apiRequest(
    String method,
    String endpoint, {
    Object? body,
    Map<String, String>? queryParameters,
    Duration timeout = ApiClient.requestTimeout,
    bool retried = false,
    bool Function()? maySend,
  }) {
    expectSync(method, 'GET');
    return reads.answer(endpoint);
  }
}

class _Gateway extends NextGenGateway {
  _Gateway(super.connection, _Reads reads)
    : super(dashboard: _Dashboard(reads));
  @override
  NgConnectionState get state =>
      const NgConnectionState(NgConnectionPhase.connected);
  @override
  Future<Map<String, dynamic>> call(
    String method,
    Map<String, dynamic> params, {
    Duration timeout = const Duration(seconds: 30),
  }) async {
    expectSync(method, isNot('prompt.submit'));
    return {};
  }
}

class _Routes {
  _Routes(this.ng, this.tester);
  final bool ng;
  final WidgetTester tester;
  final conn = SavedConnection(
    id: 'drafts',
    label: 'fixture',
    host: 'fixture.invalid',
    port: 8642,
    apiKey: '',
  );
  final reads = _Reads();
  late final gateway = _Gateway(conn, reads);
  final owner = GatewayTurnApplicationController();
  final chats = <NgChatController>[];
  Finder get field =>
      find.byKey(Key(ng ? 'ng-composer-field' : 'chat-message-composer'));
  String get text => tester.widget<TextField>(field).controller!.text;
  String currentKey = '';
  Future<void> frames() async {
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 350));
    await tester.pump();
  }

  Future<void> open(String id, {bool fresh = false}) async {
    currentKey = id;
    late final Widget home;
    if (ng) {
      final chat = NgChatController(gateway, sessionId: fresh ? null : id);
      if (!fresh) {
        chat.items.addAll([
          NgUserItem('1', 'first'),
          NgAssistantItem('2')..text = 'not a prompt',
          NgUserItem('3', 'second'),
        ]);
      }
      currentKey = chat.draftKey;
      chats.add(chat);
      home = NgScope(
        connManager: ConnectionManager(await SharedPreferences.getInstance()),
        gateway: gateway,
        connections: [conn],
        switchTo: (_) async {},
        addGateway: () async {},
        signOut: (_) async {},
        reload: () async {},
        signInAgain: () async {},
        child: NgChatView(
          key: ObjectKey(chat),
          chat: chat,
          onOpenSidebar: () {},
          onNewChat: () {},
        ),
      );
    } else {
      home = ChatScreen(
        key: ValueKey(id),
        connection: conn,
        turnApplicationController: owner,
        testApiClient: ApiClient(
          baseUrl: conn.baseUrl,
          apiKey: '',
          httpClient: MockClient((req) async {
            expectSync(req.method, 'GET');
            return reads.answer(req.url.path);
          }),
        ),
        session: Session(
          id: id,
          title: id,
          model: 'fixture',
          source: 'test',
          messageCount: 0,
          isActive: true,
          preview: '',
          startedAt: 1,
          isLocalDraft: fresh,
        ),
      );
    }
    await tester.pumpWidget(
      MaterialApp(
        localizationsDelegates: AppLocalizations.localizationsDelegates,
        supportedLocales: AppLocalizations.supportedLocales,
        theme: ng ? nextGenTheme(Brightness.light, NextGenLook.instance) : null,
        home: home,
      ),
    );
    await frames();
  }

  Future<void> pick() async {
    await tester.tap(find.text('Recover a text draft'));
    await frames();
    await tester.tap(find.text('gone').last);
    await frames();
  }

  Future<void> seed() async {
    await open('gone');
    await tester.enterText(field, '  keep me\n');
    await open('fresh', fresh: true);
    expect(text, isEmpty);
  }

  Future<void> close() async {
    await tester.pumpWidget(const SizedBox.shrink());
    await frames();
    for (final chat in chats) {
      chat.dispose();
    }
    if (ng) gateway.dispose();
    await owner.close();
  }
}

void main() {
  setUp(mockChatImageRecovery);
  setUp(() => SharedPreferences.setMockInitialValues({'verbose_mode': false}));
  for (final ng in [false, true]) {
    final shell = ng ? 'NextGen' : 'Classic';
    testWidgets('$shell: a saved chat keeps its own draft across a switch', (
      tester,
    ) async {
      final r = _Routes(ng, tester);
      await r.open('a');
      await tester.enterText(r.field, 'for a');
      // No wait: the leaving composer saves on its way out.
      await r.open('b');
      expect(r.text, isEmpty);
      await tester.enterText(r.field, 'for b');
      await r.open('a');
      expect(r.text, 'for a');
      await r.open('b');
      expect(r.text, 'for b');
      await r.close();
    });
    testWidgets(
      '$shell: text typed in a new chat is there in the next new chat',
      (tester) async {
        final r = _Routes(ng, tester);
        await r.open('n1', fresh: true);
        final first = r.currentKey;
        await tester.enterText(r.field, 'half a thought\nsecond line ');
        await r.open('a');
        expect(r.text, isEmpty, reason: 'a saved chat never takes it');
        await r.open('n2', fresh: true);
        expect(r.text, 'half a thought\nsecond line ');
        expect(r.currentKey, isNot(first));
        expect(
          await ComposerDraftStore.read(
            connectionId: 'drafts',
            sessionId: r.currentKey,
          ),
          'half a thought\nsecond line ',
        );
        expect(
          await ComposerDraftStore.read(
            connectionId: 'drafts',
            sessionId: first,
          ),
          isNull,
          reason: 'moved, not copied',
        );
        expect(find.text('Recover a text draft'), findsNothing);
        // And again: it keeps following the user until it is sent or cleared.
        await r.open('a');
        await r.open('n3', fresh: true);
        expect(r.text, 'half a thought\nsecond line ');
        await r.close();
      },
    );
    testWidgets('$shell: a cleared new-chat draft does not come back', (
      tester,
    ) async {
      final r = _Routes(ng, tester);
      await r.open('n1', fresh: true);
      await tester.enterText(r.field, 'never mind');
      await r.frames();
      await tester.enterText(r.field, '');
      await r.open('a');
      await r.open('n2', fresh: true);
      expect(r.text, isEmpty);
      await r.close();
    });
    testWidgets('$shell: a new-chat draft survives an app restart', (
      tester,
    ) async {
      final first = _Routes(ng, tester);
      await first.open('n1', fresh: true);
      await tester.enterText(first.field, 'before restart');
      await first.close();
      final prefs = await SharedPreferences.getInstance();
      SharedPreferences.setMockInitialValues({
        for (final key in prefs.getKeys()) key: prefs.get(key)!,
      });
      final second = _Routes(ng, tester);
      await second.open('n2', fresh: true);
      expect(second.text, 'before restart');
      await second.close();
    });
    testWidgets('$shell: a saved chat draft is not moved into a new chat', (
      tester,
    ) async {
      final r = _Routes(ng, tester);
      await r.open('a');
      await tester.enterText(r.field, 'stays in a');
      await r.open('n1', fresh: true);
      expect(r.text, isEmpty);
      await r.open('a');
      expect(r.text, 'stays in a');
      await r.close();
    });
  }

  SavedConnection account(String host, String profile) => SavedConnection(
    id: 'same',
    label: 'test',
    host: host,
    port: 443,
    apiKey: 'key',
    gatewayProfile: profile,
  );

  test('a new-chat draft is not taken while its composer is open', () async {
    final registry = ChatPresentationRegistry.forConnection(
      account('host-a', 'work'),
    );
    final one = ComposerDraftStore.newLocalKey();
    final two = ComposerDraftStore.newLocalKey();
    final source = registry.chatFor(one).openWriter(deviceLocal: true);
    source.draftHandle.newChat = true;
    source.edit('still on screen');
    await source.flush();
    final target = registry.chatFor(two).openWriter(deviceLocal: true);
    target.draftHandle.newChat = true;
    expect(await target.read(), isEmpty);
    expect(
      await ComposerDraftStore.newChatDraftFor(target.draftHandle),
      isNull,
    );
    await source.close();
    final carried = await ComposerDraftStore.newChatDraftFor(
      target.draftHandle,
    );
    expect(carried?.text, 'still on screen');
    expect(carried?.source, one);
    await target.close();
    registry.close();
  });

  test('another account or profile never receives a new-chat draft', () async {
    final a = ChatPresentationRegistry.forConnection(account('host-a', 'work'));
    final source = a
        .chatFor(ComposerDraftStore.newLocalKey())
        .openWriter(deviceLocal: true);
    source.draftHandle.newChat = true;
    source.edit('for work only');
    await source.close();
    for (final other in [
      account('host-b', 'work'),
      account('host-a', 'home'),
    ]) {
      final b = ChatPresentationRegistry.forConnection(other);
      final target = b
          .chatFor(ComposerDraftStore.newLocalKey())
          .openWriter(deviceLocal: true);
      target.draftHandle.newChat = true;
      expect(await target.read(), isEmpty);
      expect(
        await ComposerDraftStore.newChatDraftFor(target.draftHandle),
        isNull,
      );
      await target.close();
      b.close();
    }
    final again = a
        .chatFor(ComposerDraftStore.newLocalKey())
        .openWriter(deviceLocal: true);
    again.draftHandle.newChat = true;
    expect(await again.read(), isEmpty);
    expect(
      (await ComposerDraftStore.newChatDraftFor(again.draftHandle))?.text,
      'for work only',
    );
    await again.close();
    a.close();
  });

  test('a chat that was sent keeps its draft to itself', () async {
    final registry = ChatPresentationRegistry.forConnection(
      account('host-a', 'work'),
    );
    Future<ComposerDraftWriter> fresh() async {
      final writer = registry
          .chatFor(ComposerDraftStore.newLocalKey())
          .openWriter(deviceLocal: true);
      writer.draftHandle.newChat = true;
      expect(await writer.read(), isEmpty);
      return writer;
    }

    // Sent through a gateway that gives the chat a stored ID.
    final local = ComposerDraftStore.newLocalKey();
    final sent = registry.chatFor(local).openWriter(deviceLocal: true);
    sent.draftHandle.newChat = true;
    sent.edit('first message');
    await sent.flush();
    registry.bind(local, 'stored-1');
    sent.draftHandle.newChat = false;
    sent.edit('a follow-up being typed');
    await sent.close();
    var next = await fresh();
    expect(await ComposerDraftStore.newChatDraftFor(next.draftHandle), isNull);
    await next.close();

    // Sent where the client's own ID is the chat's ID (no alias).
    final rest = registry.chatFor('mob-1').openWriter();
    rest.draftHandle.newChat = true;
    rest.edit('first message');
    await rest.flush();
    rest.draftHandle.newChat = false;
    rest.edit('');
    await rest.flush();
    rest.edit('a follow-up being typed');
    await rest.close();
    next = await fresh();
    expect(await ComposerDraftStore.newChatDraftFor(next.draftHandle), isNull);
    expect(
      await ComposerDraftStore.read(connectionId: 'same', sessionId: 'mob-1'),
      'a follow-up being typed',
    );
    await next.close();
    registry.close();
  });
}
