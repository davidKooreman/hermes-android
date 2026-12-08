// The independent review's rewind probe (review of 172cfd30, P3 NextGen), kept
// as a permanent regression: after a confirmed edit the archived turns leave at
// once (Desktop's applyRewindOptimistic).
//
// Fixture rows: two user turns so the first would truncate later turns.
import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:hermes_android/core/services/connection_manager.dart';
import 'package:hermes_android/core/services/remote_workspace.dart';
import 'package:hermes_android/core/services/ws_client.dart';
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

import 'support/fake_history_owner.dart';
import 'support/pump_chat_updates.dart';

const _storedId = 'stored-1';
const _runtimeId = 'rt-confirm';

/// Two user turns + two replies so editing the first archives the second.
List<Map<String, dynamic>> _historyRowsNextGen() => [
  {'id': 7, 'role': 'user', 'content': 'Keep this', 'timestamp': 1000.0},
  {'id': 8, 'role': 'assistant', 'content': 'Noted', 'timestamp': 1001.0},
  {'id': 9, 'role': 'user', 'content': 'Another question', 'timestamp': 1002.0},
  {
    'id': 10,
    'role': 'assistant',
    'content': 'Another answer',
    'timestamp': 1003.0,
  },
];

List<Map<String, dynamic>> _historyRpcRowsBase() => [
  {'row_id': 7, 'role': 'user', 'text': 'Keep this'},
  {'row_id': 8, 'role': 'assistant', 'text': 'Noted'},
  {'row_id': 9, 'role': 'user', 'text': 'Another question'},
  {'row_id': 10, 'role': 'assistant', 'text': 'Another answer'},
];

/// Records every prompt.submit and answers canned RPCs for the NextGen path.
class _NextGenBranchGateway extends NextGenGateway {
  _NextGenBranchGateway(
    RemoteWorkspaceOwner owner,
    SavedConnection connection,
    DashboardClient dashboard,
  ) : _owner = owner,
      super(connection, dashboard: dashboard) {
    _socket = WsClient(connection.desktopGatewayUrl!);
  }

  final RemoteWorkspaceOwner _owner;
  late final WsClient _socket;

  final calls = <({String method, Map<String, dynamic> params})>[];

  @override
  RemoteWorkspaceOwner get workspace => _owner;

  @override
  WsClient? get socket => _socket;

  @override
  NgConnectionState get state =>
      const NgConnectionState(NgConnectionPhase.connected);

  @override
  Future<WsClient> connected({
    Duration timeout = const Duration(seconds: 20),
  }) async => _socket;

  @override
  Future<Map<String, dynamic>> call(
    String method,
    Map<String, dynamic> params, {
    Duration timeout = const Duration(seconds: 30),
  }) async {
    calls.add((method: method, params: Map<String, dynamic>.from(params)));
    switch (method) {
      case 'prompt.submit':
        return {'status': 'started'};
      case 'session.interrupt':
        return {'status': 'interrupted'};
      case 'session.resume':
        return {'session_id': _runtimeId};
      case 'session.history':
        return {'messages': _historyRpcRowsBase()};
    }
    return const <String, dynamic>{};
  }
}

Future<void> _settle(WidgetTester tester, [int rounds = 30]) async {
  for (var i = 0; i < rounds; i++) {
    await tester.pump(const Duration(milliseconds: 50));
    await tester.runAsync(() => Future<void>.delayed(Duration.zero));
  }
}

Future<void> _typeEditedProbe(WidgetTester tester) async {
  await tester.enterText(
    find.byKey(const Key('edit-turn-field')),
    'Edited probe',
  );
  await _settle(tester);
}

Widget _nextGenApp({
  required _NextGenBranchGateway gateway,
  required NgChatController chat,
  required ConnectionManager connManager,
}) => MaterialApp(
  localizationsDelegates: AppLocalizations.localizationsDelegates,
  supportedLocales: AppLocalizations.supportedLocales,
  theme: nextGenTheme(Brightness.dark, NextGenLook.instance),
  home: NgScope(
    connManager: connManager,
    gateway: gateway,
    connections: [gateway.connection],
    switchTo: (_) async {},
    addGateway: () async {},
    signOut: (_) async {},
    reload: () async {},
    signInAgain: () async {},
    child: NgChatView(chat: chat, onOpenSidebar: () {}, onNewChat: () {}),
  ),
);

Future<void> _openNextGenEditFlow(WidgetTester tester) async {
  // NextGen's chat ListView uses reverse: true, so the earliest stored user
  // turn ('Keep this') is the last 'ng-user-edit' button in widget order.
  await tester.tap(find.byKey(const Key('ng-user-edit')).last);
  await _settle(tester);
  await _typeEditedProbe(tester);
  await tester.tap(find.byKey(const Key('edit-turn-send')));
  await _settle(tester);
}

void main() {
  setUp(() {
    SharedPreferences.setMockInitialValues({});
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(SystemChannels.textInput, (_) async => null);
    mockChatImageRecovery();
  });

  tearDown(() {
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(SystemChannels.textInput, null);
  });

  testWidgets('P3 NextGen: after a confirmed edit of turn 1 the archived '
      'turn 2 is gone; wire params dumped', (tester) async {
    await tester.binding.setSurfaceSize(const Size(800, 1400));
    addTearDown(() => tester.binding.setSurfaceSize(null));
    final backend = FakeHistoryBackend(profile: 'field-work');
    addTearDown(backend.close);
    var rows = _historyRowsNextGen();
    final httpClient = MockClient((req) async {
      if (req.url.path.contains('/messages')) {
        return http.Response(
          jsonEncode({'messages': rows}),
          200,
          headers: {'content-type': 'application/json'},
        );
      }
      return http.Response('{}', 200);
    });
    final gateway = _NextGenBranchGateway(
      backend.owner,
      backend.connection,
      DashboardClient(host: '10.0.0.5', proxied: true, httpClient: httpClient),
    );
    final chat = NgChatController(gateway, sessionId: _storedId)
      ..runtimeId = _runtimeId;
    final connManager = ConnectionManager(
      (await SharedPreferences.getInstance()),
    );
    addTearDown(() {
      chat.dispose();
      gateway.dispose();
    });
    await tester.pumpWidget(
      _nextGenApp(gateway: gateway, chat: chat, connManager: connManager),
    );
    await chat.open();
    await _settle(tester);
    await _openNextGenEditFlow(tester);
    await tester.tap(find.byKey(const Key('restore-turn-confirm')));
    await _settle(tester, 60);
    final submit = gateway.calls
        .where((c) => c.method == 'prompt.submit')
        .single
        .params;
    expect(submit['text'], 'Edited probe');
    expect(submit['truncate_before_row_id'], 7);
    expect(submit['confirm_deep_truncate'], isTrue);
    expect(submit.containsKey('truncate_before_user_ordinal'), isFalse);
    final staleQ = find.text('Another question');
    final staleA = find.text('Another answer');
    expect(staleQ, findsNothing);
    expect(staleA, findsNothing);
    await tester.pumpWidget(const SizedBox.shrink());
  });
}
