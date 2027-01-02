import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:hermes_android/core/render/catalog_install.dart';
import 'package:hermes_android/core/services/connection_manager.dart';
import 'package:hermes_android/core/services/hermes_sign_in.dart';
import 'package:hermes_android/core/services/ws_client.dart';
import 'package:hermes_android/l10n/app_localizations.dart';
import 'package:hermes_android/nextgen/data/chat_controller.dart';
import 'package:hermes_android/nextgen/data/nextgen_gateway.dart';
import 'package:hermes_android/nextgen/nextgen_preferences.dart';
import 'package:hermes_android/nextgen/theme/nextgen_theme.dart';
import 'package:hermes_android/nextgen/ui/chat_view.dart';
import 'package:hermes_android/nextgen/ui/nextgen_scope.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'support/canonical_replay_fixture.dart';
import 'support/pump_chat_updates.dart';

Future<void> _pumpNg(
  WidgetTester tester,
  NextGenGateway gateway,
  NgChatController chat,
) async {
  final prefs = await SharedPreferences.getInstance();
  await tester.binding.setSurfaceSize(const Size(900, 1400));
  addTearDown(() => tester.binding.setSurfaceSize(null));
  await tester.pumpWidget(
    MaterialApp(
      localizationsDelegates: AppLocalizations.localizationsDelegates,
      supportedLocales: AppLocalizations.supportedLocales,
      theme: nextGenTheme(Brightness.light, NextGenLook.instance),
      home: NgScope(
        connManager: ConnectionManager(prefs),
        gateway: gateway,
        connections: [gateway.connection],
        switchTo: (_) async {},
        addGateway: () async {},
        signOut: (_) async {},
        reload: () async {},
        signInAgain: () async {},
        child: Scaffold(
          body: NgChatView(
            key: ObjectKey(chat),
            chat: chat,
            onOpenSidebar: () {},
            onNewChat: () {},
          ),
        ),
      ),
    ),
  );
  await tester.pump(const Duration(milliseconds: 300));
}

const _owner = {'type': 'session', 'session_id': 'runtime-a'};
const _link = 'https://auth.example.invalid/connect';
const _target = {
  'name': 'canva_mcp',
  'kind': 'connector',
  'action': 'connect',
  'state': 'pending',
};
const _request = <String, dynamic>{
  'op_id': 'bab0e72959d6',
  'seq': 1,
  'deadline_at': 1798598035.97,
  'timeout_seconds': 600,
  'tool_call_id': 'toolu_x',
  'targets': [_target],
};

Map<String, dynamic> _frame(String state, {int seq = 2, String? url}) => {
  'op_id': _request['op_id'],
  'seq': seq,
  'deadline_at': _request['deadline_at'],
  'targets': [
    {..._target, 'state': state, 'connect_url': ?url},
  ],
};

class _Gateway extends NextGenGateway {
  _Gateway() : super(fixtureConnection());

  final calls = <(String, Map<String, dynamic>)>[];
  Completer<Map<String, dynamic>>? retryReply;
  Duration? retryTimeout;
  bool refuse = false;

  @override
  Future<Map<String, dynamic>> call(
    String method,
    Map<String, dynamic> params, {
    Duration timeout = const Duration(seconds: 30),
  }) async {
    if (method == 'connection.respond') {
      calls.add((method, params));
      return {'status': refuse ? 'error' : 'ok', 'settled': false};
    }
    if (method == 'connectors.connect') {
      calls.add((method, params));
      retryTimeout = timeout;
      return retryReply!.future;
    }
    if (method == 'connectors.operation.wake') {
      calls.add((method, params));
      throw StateError('Wake unavailable');
    }
    return {};
  }

  void emit(String type, Map<String, dynamic> payload) =>
      debugEmit(StreamEvent(type: type, data: payload, sessionId: 'runtime-a'));
}

Future<void> _tap(WidgetTester tester, String label) async {
  final finder = find.descendant(
    of: find.byType(CatalogInstallCard),
    matching: find.text(label),
  );
  await Scrollable.ensureVisible(tester.element(finder), alignment: 0.5);
  await tester.pump();
  await tester.tap(finder);
  await tester.pump();
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  late _Gateway gateway;
  late NgChatController chat;
  late List<Uri> opened;

  setUp(mockChatImageRecovery);
  setUp(() {
    SharedPreferences.setMockInitialValues({'verbose_mode': false});
    HermesSignInVault.resetForTesting(MemorySignInSecretStore());
    opened = [];
  });

  // Subscribe in the widget test's zone so pump drains gateway events.
  void startChat() {
    gateway = _Gateway();
    addTearDown(gateway.dispose);
    chat = NgChatController(gateway, sessionId: 'stored-a')
      ..runtimeId = 'runtime-a'
      ..debugApplyHistory([
        {'role': 'user', 'content': 'Connect my apps'},
      ]);
    addTearDown(chat.dispose);
  }

  Future<void> pumpCard(
    WidgetTester tester,
    CatalogOperation op, {
    double scale = 1,
  }) async {
    chat.catalog = op;
    await tester.pumpWidget(
      MaterialApp(
        localizationsDelegates: AppLocalizations.localizationsDelegates,
        supportedLocales: AppLocalizations.supportedLocales,
        theme: nextGenTheme(Brightness.light, NextGenLook.instance),
        home: Scaffold(
          body: Builder(
            builder: (context) => MediaQuery(
              data: MediaQuery.of(context).copyWith(
                textScaler: TextScaler.linear(scale),
                disableAnimations: true,
              ),
              child: CatalogInstallCard(
                operation: op,
                respond: (answer) => chat.respondCatalog(op, answer),
                reconnect: (row) => chat.reconnectConnector(op, row),
                wake: () => chat.wakeConnection(op),
                openLink: (uri) async {
                  opened.add(uri);
                  return true;
                },
              ),
            ),
          ),
        ),
      ),
    );
    await tester.pump();
  }

  testWidgets('the request waits for a link and ignores stale frames', (
    tester,
  ) async {
    startChat();
    final first = CatalogOperation.merge(null, _request, opens: true)!;
    expect(first.opId, 'bab0e72959d6');
    expect(first.deadlineAt, 1798598035.97);
    expect(first.rows.single.kind, 'connector');
    expect(first.rows.single.action, 'connect');
    expect(first.rows.single.title, 'Canva');
    await pumpCard(tester, first);
    expect(
      tester.widget<FilledButton>(find.byType(FilledButton)).onPressed,
      isNull,
    );
    final next = CatalogOperation.merge(
      first,
      _frame('initiated', url: _link),
      opens: false,
    )!;
    expect(next.toolCallId, 'toolu_x');
    expect(next.rows.single.connectUrl, _link);
    expect(CatalogOperation.merge(next, _request, opens: true), same(next));
    await pumpCard(tester, next);
    expect(
      tester.widget<FilledButton>(find.byType(FilledButton)).onPressed,
      isNotNull,
    );
  });

  testWidgets('Connect opens HTTPS, waits and wakes once per return', (
    tester,
  ) async {
    startChat();
    void resume() {
      tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.inactive);
      tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
    }

    await pumpCard(
      tester,
      CatalogOperation.parse(_frame('pending', url: _link))!,
    );
    resume();
    expect(gateway.calls, isEmpty);
    await _tap(tester, 'Connect');
    expect(opened, [Uri.parse(_link)]);
    expect(find.text('Waiting for your browser…'), findsOneWidget);
    expect(find.text('Connected'), findsNothing);
    final spinner = tester.widget<CircularProgressIndicator>(
      find.byType(CircularProgressIndicator),
    );
    expect(spinner.value, isNotNull, reason: 'Reduced motion');
    resume();
    await tester.pump();
    expect(gateway.calls.single.$1, 'connectors.operation.wake');
    expect(gateway.calls.single.$2, {
      'owner': _owner,
      'op_id': _request['op_id'],
    });
    resume();
    await tester.pump();
    expect(gateway.calls, hasLength(2));
    await pumpCard(
      tester,
      CatalogOperation.parse({
        ..._frame('connected', seq: 3),
        'settled': true,
      })!,
    );
    resume();
    expect(gateway.calls, hasLength(2));
  });

  testWidgets('unsafe or hostless links never reach the opener', (
    tester,
  ) async {
    startChat();
    for (final unsafe in [
      'http://example.invalid',
      'https:///missing',
      'file:///tmp/x',
    ]) {
      await pumpCard(
        tester,
        CatalogOperation.parse(_frame('initiated', url: unsafe))!,
      );
      await _tap(tester, 'Connect');
      expect(find.text('This link cannot be opened.'), findsOneWidget);
      expect(find.textContaining(unsafe), findsNothing);
      expect(opened, isEmpty);
    }
  });

  testWidgets('NextGen request renders the card and skips on the runtime', (
    tester,
  ) async {
    startChat();
    await _pumpNg(tester, gateway, chat);
    gateway.emit('connection.request', _request);
    await tester.pump();
    await tester.pump();
    expect(find.text('Connect apps'), findsOneWidget);
    expect(find.text('Canva'), findsOneWidget);
    gateway.emit('connection.update', _frame('initiated', url: _link));
    await tester.pump();
    await tester.pump();
    expect(chat.catalog!.rows.single.connectUrl, _link);
    await _tap(tester, 'Not now');
    expect(gateway.calls.single.$1, 'connection.respond');
    expect(gateway.calls.single.$2, {
      'owner': _owner,
      'op_id': _request['op_id'],
      'result': {
        'targets': [
          {'name': 'canva_mcp', 'status': 'skipped'},
        ],
      },
    });
    await tester.pumpWidget(const SizedBox());
  });

  testWidgets('retry is session-owned, busy and recoverable after failure', (
    tester,
  ) async {
    startChat();
    final op = CatalogOperation.parse(_frame('failed'))!;
    await pumpCard(tester, op);
    expect(find.text('Not connected'), findsOneWidget);
    gateway.retryReply = Completer<Map<String, dynamic>>();
    await _tap(tester, 'Try again');
    expect(find.byType(CircularProgressIndicator), findsOneWidget);
    expect(gateway.calls.single.$1, 'connectors.connect');
    expect(gateway.calls.single.$2, {
      'connectors': ['canva_mcp'],
      'owner': _owner,
      'reconnect': true,
    });
    expect(gateway.retryTimeout, const Duration(seconds: 45));
    gateway.retryReply!.completeError(StateError('Unavailable'));
    await tester.pump();
    await tester.pump();
    expect(find.text('Could not start a new link. Try again.'), findsOneWidget);
    gateway.retryReply = Completer<Map<String, dynamic>>();
    await _tap(tester, 'Try again');
    gateway.retryReply!.complete(_frame('initiated', seq: 3, url: _link));
    await tester.pump();
    await pumpCard(tester, chat.catalog!);
    expect(find.text('Connect'), findsOneWidget);
    expect(find.text('Connected'), findsNothing);
  });

  testWidgets('settled rows are static even when the link expired', (
    tester,
  ) async {
    startChat();
    final op = CatalogOperation.parse({
      ..._request,
      'settled': true,
      'targets': [
        {..._target, 'state': 'connected', 'alias': 'Studio'},
        {..._target, 'name': 'gmail', 'state': 'expired'},
        {..._target, 'name': 'calendar', 'state': 'skipped'},
      ],
    })!;
    await pumpCard(tester, op);
    expect(find.text('Connected'), findsOneWidget);
    expect(find.text('Connected as Studio'), findsOneWidget);
    expect(find.text('Not connected'), findsOneWidget);
    expect(find.text('Skipped'), findsOneWidget);
    expect(find.byType(FilledButton), findsNothing);
    expect(find.byType(TextButton), findsNothing);
    expect(await chat.reconnectConnector(op, op.rows[1]), isFalse);
    expect(gateway.calls, isEmpty);
  });

  testWidgets(
    'display suggestions continue and settle without a display echo',
    (tester) async {
      startChat();
      final op = CatalogOperation.parse({
        ..._request,
        'targets': [],
        'display': {
          'suggested': ['google_calendar', 'canva_mcp'],
        },
      })!;
      await pumpCard(tester, op);
      expect(
        find.textContaining('Hermes wants you to choose apps'),
        findsOneWidget,
      );
      expect(find.text('Google Calendar'), findsOneWidget);
      expect(find.text('Canva'), findsOneWidget);
      await _tap(tester, 'Continue');
      expect(gateway.calls.single.$1, 'connection.respond');
      expect(gateway.calls.single.$2, {
        'owner': _owner,
        'op_id': op.opId,
        'result': {'settled_by': 'continue'},
      });
      final settled = CatalogOperation.merge(op, {
        'op_id': op.opId,
        'seq': 2,
        'targets': [],
        'settled': true,
      }, opens: false)!;
      await pumpCard(tester, settled);
      expect(find.text('Continue'), findsNothing);
    },
  );

  testWidgets('mixed targets keep catalog actions and skip only open apps', (
    tester,
  ) async {
    startChat();
    final op = CatalogOperation.parse({
      ..._request,
      'targets': [
        {'name': 'blender', 'kind': 'plugin', 'state': 'pending'},
        _target,
        {..._target, 'name': 'gmail', 'state': 'connected'},
        {..._target, 'name': 'video-app', 'state': 'expired'},
        {..._target, 'name': 'calendar', 'state': 'not_connected'},
      ],
    })!;
    await pumpCard(tester, op);
    expect(find.byKey(const Key('catalog-install-blender')), findsOneWidget);
    expect(find.text('Video App'), findsOneWidget);
    gateway.refuse = true;
    await _tap(tester, 'Skip the rest');
    expect(find.text('Your choice was not sent. Try again.'), findsOneWidget);
    gateway.refuse = false;
    await _tap(tester, 'Skip the rest');
    expect(gateway.calls, hasLength(2));
    expect(gateway.calls.last.$2['result'], {
      'targets': [
        {'name': 'canva_mcp', 'status': 'skipped'},
        {'name': 'video-app', 'status': 'skipped'},
      ],
    });
  });

  testWidgets('Not now falls back to Continue with no skippable rows', (
    tester,
  ) async {
    startChat();
    await pumpCard(tester, CatalogOperation.parse(_frame('not_connected'))!);
    await _tap(tester, 'Not now');
    expect(gateway.calls.single.$2['result'], {'settled_by': 'continue'});
  });

  testWidgets('a reopened NextGen chat restores pending_connection', (
    tester,
  ) async {
    final socket = WsClient('http://127.0.0.1:9119');
    addTearDown(socket.close);
    final resumed = FixtureGateway(
      readyFrame: fixtureMap(['legacy', 'ready_frame']),
      liveSocket: socket,
      handlers: {
        'session.resume': (_) => {
          'session_id': 'runtime-restored',
          'pending_connection': _request,
        },
      },
    );
    addTearDown(resumed.dispose);
    final reopened = NgChatController(resumed, sessionId: 'stored-b');
    addTearDown(reopened.dispose);
    await reopened.open();
    expect(reopened.runtimeId, 'runtime-restored');
    expect(reopened.catalog!.rows.single.title, 'Canva');
    await _pumpNg(tester, resumed, reopened);
    expect(find.text('Connect apps'), findsOneWidget);
    await tester.pumpWidget(const SizedBox());
  });

  testWidgets('320 by 640 at double text size fits the waiting cue', (
    tester,
  ) async {
    startChat();
    await tester.binding.setSurfaceSize(const Size(320, 640));
    addTearDown(() => tester.binding.setSurfaceSize(null));
    final op = CatalogOperation.parse({
      ..._request,
      'targets': [
        {
          ..._target,
          'connect_url': _link,
          'detail': 'Choose an account',
          'instructions': 'Return here when you have finished.',
        },
      ],
    })!;
    await pumpCard(tester, op, scale: 2);
    expect(find.text('Choose an account'), findsOneWidget);
    expect(find.text('Return here when you have finished.'), findsOneWidget);
    expect(
      tester.getSize(find.byType(FilledButton)).height,
      greaterThanOrEqualTo(44),
    );
    expect(
      tester.getSize(find.byType(TextButton)).height,
      greaterThanOrEqualTo(44),
    );
    await _tap(tester, 'Connect');
    expect(find.text('Waiting for your browser…'), findsOneWidget);
    expect(tester.takeException(), isNull);
  });
}
