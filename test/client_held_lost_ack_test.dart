import 'dart:async';
import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:hermes_android/core/models/gateway_turn_contract.dart';
import 'package:hermes_android/core/screens/chat_screen.dart';
import 'package:hermes_android/core/services/composer_draft_store.dart';
import 'package:hermes_android/core/services/connection_manager.dart';
import 'package:hermes_android/core/services/gateway_turn_coordinator.dart';
import 'package:hermes_android/core/services/gateway_turn_recovery.dart';
import 'package:hermes_android/core/services/ws_client.dart';
import 'package:hermes_android/l10n/app_localizations.dart';
import 'package:http/http.dart' as http;
import 'package:shared_preferences/shared_preferences.dart';

import 'support/fake_voice_composer_adapter.dart';
import 'support/inert_turn_application_session.dart';

/// Classic, recovery-v2 companion transport: a held prompt is drained at turn
/// end, its `prompt.submit` goes out, and the socket drops before the gateway
/// acknowledges it. The row must not be resendable by Resume or empty Enter
/// until recovery says, for that exact client_turn_id, whether it ran.
const _ids = [
  '123e4567-e89b-42d3-a456-426614174001',
  '123e4567-e89b-42d3-a456-426614174002',
  '123e4567-e89b-42d3-a456-426614174003',
];

GatewayTurnRecoveryState _accepted(int n) =>
    GatewayTurnRecoveryState.initial(
      clientTurnId: _ids[n],
    ).markSubmissionStarted().applyAck(
      GatewayTurnAck(
        clientTurnId: _ids[n],
        turnId: 'turn-$n',
        status: GatewayRecoveryTurnStatus.accepted,
        lastSeq: 0,
        created: true,
      ),
    );

GatewayTurnRecoveryState _completed(int n) {
  final page = GatewayTurnReconcilePage.fromWire(
    {
      'automatic_resubmit': false,
      'mode': 'snapshot',
      'earliest_seq': 1,
      'last_seq': 4,
      'next_after_seq': 4,
      'has_more': false,
      'snapshot': {
        'turn_id': 'turn-$n',
        'client_turn_id': _ids[n],
        'status': 'completed',
        'last_seq': 4,
        'assistant': {
          'message_id': 'msg-$n',
          'text': 'reply $n',
          'complete': true,
        },
        'attachment_manifest_digest':
            'bbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbb',
        'final_message_ref': 7 + n,
      },
    },
    expectedAfterSeq: 0,
    expectedTurnId: 'turn-$n',
    expectedClientTurnId: _ids[n],
  )!;
  return _accepted(n).applyReconcilePage(page);
}

/// What the coordinator reports once prompt.submit may have been written:
/// the durable write-ahead, still ack-uncertain, with no server turn id.
GatewayTurnRecoveryState _uncertain(int n) => GatewayTurnRecoveryState.initial(
  clientTurnId: _ids[n],
).markSubmissionStarted();

enum _Verdict { accepted, unknown, none }

class _Turns extends InertTurnApplicationSession {
  _Turns(this.verdict);

  final _Verdict verdict;
  final submitted = <String>[];
  final submitObservers = <GatewayTurnStateCallback>[];
  GatewayTurnStateCallback? recoveryObserver;
  int recoveriesAfterDrop = 0;
  bool dropped = false;

  @override
  Future<GatewayTurnRecoveryState> submit({
    required String localSessionId,
    required String text,
    List<GatewayTurnAttachmentReceipt> attachments = const [],
    GatewayTurnStateCallback? onState,
  }) async {
    submitted.add(text);
    final n = submitted.length - 1;
    if (n == 1) {
      // The held drain: written, then the socket closes before the ACK.
      dropped = true;
      onState?.call(_uncertain(1));
      throw JsonRpcError(
        'prompt.submit',
        'socket closed',
        reason: 'connection_closed',
      );
    }
    if (onState != null) submitObservers.add(onState);
    final state = _accepted(n);
    onState?.call(state);
    return state;
  }

  @override
  Future<List<GatewayTurnRecoveryState>> recoverPending(
    String localSessionId, {
    GatewayTurnStateCallback? onState,
  }) async {
    if (!dropped) return const <GatewayTurnRecoveryState>[];
    recoveriesAfterDrop++;
    recoveryObserver = onState;
    switch (verdict) {
      case _Verdict.accepted:
        final state = _completed(1);
        onState?.call(state);
        return [state];
      case _Verdict.unknown:
        onState?.call(
          _uncertain(1).failReconcile(GatewayTurnRecoveryFailure.turnUnknown),
        );
        throw const GatewayTurnCoordinatorException(
          GatewayTurnCoordinatorFailure.turnUnknown,
        );
      case _Verdict.none:
        throw const GatewayTurnCoordinatorException(
          GatewayTurnCoordinatorFailure.transportUnavailable,
        );
    }
  }
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  setUp(() {
    SharedPreferences.setMockInitialValues({});
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(
          const MethodChannel('plugins.flutter.io/image_picker'),
          (_) async => null,
        );
  });

  final heldBar = find.byKey(const ValueKey('client-held-queue'));
  Finder inBar(String text) =>
      find.descendant(of: heldBar, matching: find.text(text));

  /// Runs a turn, queues 'later', finishes the turn so the drain sends it,
  /// and drops the socket during that send.
  Future<void> dropDuringDrain(WidgetTester tester, _Turns turns) async {
    await _pumpClassic(tester, turns);
    await tester.enterText(
      find.byKey(const Key('chat-message-composer')),
      'Original task',
    );
    await tester.tap(find.byKey(const Key('chat-send-message')));
    await _pump(tester);
    await tester.enterText(
      find.byKey(const Key('chat-message-composer')),
      'later',
    );
    await tester.tap(find.byKey(const Key('chat-queue-held')));
    await _pump(tester);
    expect(find.text('1 queued'), findsOneWidget);
    for (final observer in List.of(turns.submitObservers)) {
      observer(_completed(0));
    }
    await _pump(tester);
    expect(turns.submitted, ['Original task', 'later']);
    expect(turns.recoveriesAfterDrop, 1);
  }

  Future<void> pressEmptyEnter(WidgetTester tester) async {
    await tester.tap(find.byKey(const Key('chat-send-message')));
    await _pump(tester);
  }

  testWidgets('recovery finds the turn: the row is dropped, never resent', (
    tester,
  ) async {
    final turns = _Turns(_Verdict.accepted);
    await dropDuringDrain(tester, turns);

    expect(heldBar, findsNothing);
    expect(find.textContaining('not sent'), findsNothing);
    expect(find.textContaining('reply 1'), findsOneWidget);
    await pressEmptyEnter(tester);
    expect(turns.submitted, ['Original task', 'later']);
    expect(
      await ComposerDraftStore.readHeldPromptEntries(
        connectionId: _connection.id,
        sessionId: _session.id,
      ),
      isEmpty,
    );
  });

  testWidgets('turn_unknown: the row stays and an explicit Resume sends it', (
    tester,
  ) async {
    final turns = _Turns(_Verdict.unknown);
    await dropDuringDrain(tester, turns);

    expect(inBar('later'), findsOneWidget);
    expect(find.text('1 queued \u2014 paused'), findsOneWidget);
    expect(find.textContaining('not sent'), findsOneWidget);
    expect(
      find.byKey(const ValueKey('client-held-queue-uncertain-held-0')),
      findsNothing,
    );
    // It provably never reached Hermes, so the user's Resume is the retry.
    await tester.tap(find.text('Resume'));
    await _pump(tester);
    expect(turns.submitted, ['Original task', 'later', 'later']);
  });

  testWidgets(
    'no verdict yet: Resume, empty Enter and a cancelled row send never '
    'resend; a later verdict settles the row',
    (tester) async {
      final turns = _Turns(_Verdict.none);
      await dropDuringDrain(tester, turns);

      expect(inBar('later'), findsOneWidget);
      expect(find.text('1 queued \u2014 paused'), findsOneWidget);
      expect(
        find.byKey(const ValueKey('client-held-queue-uncertain-held-0')),
        findsOneWidget,
      );
      expect(find.textContaining('not sent'), findsNothing);
      final stored = await ComposerDraftStore.readHeldPromptEntries(
        connectionId: _connection.id,
        sessionId: _session.id,
      );
      expect(stored.single.text, 'later');
      expect(stored.single.uncertainTurnId, _ids[1]);

      await tester.tap(find.text('Resume'));
      await _pump(tester);
      await pressEmptyEnter(tester);
      expect(turns.submitted, ['Original task', 'later']);

      await tester.tap(
        find.byTooltip('Checking whether this prompt was received'),
      );
      await _pump(tester);
      expect(find.textContaining('could run it twice'), findsOneWidget);
      await tester.tap(find.text('Cancel'));
      await _pump(tester);
      expect(turns.submitted, ['Original task', 'later']);
      expect(inBar('later'), findsOneWidget);

      // A later recovery pass reports that the turn did run.
      turns.recoveryObserver!(_completed(1));
      await _pump(tester);
      expect(heldBar, findsNothing);
      await pressEmptyEnter(tester);
      expect(turns.submitted, ['Original task', 'later']);
      expect(
        await ComposerDraftStore.readHeldPromptEntries(
          connectionId: _connection.id,
          sessionId: _session.id,
        ),
        isEmpty,
      );
    },
  );

  testWidgets(
    'a confirmed row send is the only way to resend an unresolved row',
    (tester) async {
      final turns = _Turns(_Verdict.none);
      await dropDuringDrain(tester, turns);

      await tester.tap(
        find.byTooltip('Checking whether this prompt was received'),
      );
      await _pump(tester);
      await tester.tap(find.byKey(const Key('client-held-resend-uncertain')));
      await _pump(tester);
      // The hold is lifted by the user's explicit choice. The uncertain turn
      // still owns the composer, so the row is admitted once it settles.
      expect(
        find.byKey(const ValueKey('client-held-queue-uncertain-held-0')),
        findsNothing,
      );
      expect(inBar('later'), findsOneWidget);
      turns.recoveryObserver!(_completed(1));
      await _pump(tester);
      expect(turns.submitted, ['Original task', 'later', 'later']);
    },
  );

  testWidgets('a reopened chat drops a row the opening recovery found', (
    tester,
  ) async {
    await ComposerDraftStore.saveHeldPrompts(
      connectionId: _connection.id,
      sessionId: _session.id,
      texts: const ['later', 'next'],
      uncertainTurnIds: [_ids[1], null],
    );
    // The journal still holds the lost-ACK turn; opening recovery finds it.
    final turns = _Turns(_Verdict.accepted)..dropped = true;
    await _pumpClassic(tester, turns);
    await _pump(tester);

    expect(turns.recoveriesAfterDrop, greaterThanOrEqualTo(1));
    expect(inBar('later'), findsNothing);
    expect(inBar('next'), findsOneWidget);
    expect(turns.submitted, isEmpty, reason: 'restored rows stay parked');
    final stored = await ComposerDraftStore.readHeldPromptEntries(
      connectionId: _connection.id,
      sessionId: _session.id,
    );
    expect(stored.map((e) => e.text), ['next']);
  });

  testWidgets('a reopened chat keeps an unresolved row blocked', (
    tester,
  ) async {
    await ComposerDraftStore.saveHeldPrompts(
      connectionId: _connection.id,
      sessionId: _session.id,
      texts: const ['later'],
      uncertainTurnIds: [_ids[1]],
    );
    final turns = _Turns(_Verdict.none);
    await _pumpClassic(tester, turns);

    expect(inBar('later'), findsOneWidget);
    expect(
      find.byKey(const ValueKey('client-held-queue-uncertain-held-0')),
      findsOneWidget,
    );
    await tester.tap(find.text('Resume'));
    await _pump(tester);
    await pressEmptyEnter(tester);
    expect(turns.submitted, isEmpty);
  });
}

final _connection = SavedConnection(
  id: 'held-queue-lost-ack-probe',
  label: 'Fixture',
  host: 'fixture.invalid',
  port: 8642,
  apiKey: 'fixture',
);

const _session = Session(
  id: 'stored-chat',
  title: 'Chat',
  model: 'fixture',
  source: 'test',
  messageCount: 0,
  isActive: true,
  preview: '',
  startedAt: 1,
);

Future<void> _pumpClassic(WidgetTester tester, _Turns turns) async {
  await tester.pumpWidget(
    MaterialApp(
      localizationsDelegates: AppLocalizations.localizationsDelegates,
      supportedLocales: AppLocalizations.supportedLocales,
      home: ChatScreen(
        connection: _connection,
        session: _session,
        testTurnApplicationSession: turns,
        testVoiceComposerAdapter: FakeVoiceComposerAdapter(),
        testApiClient: ApiClient(
          baseUrl: 'http://fixture.invalid',
          apiKey: 'fixture',
          httpClient: _Json(),
        ),
      ),
    ),
  );
  await _pump(tester);
}

Future<void> _pump(WidgetTester tester) async {
  for (var i = 0; i < 8; i++) {
    await tester.pump();
    await tester.runAsync(() => Future<void>.delayed(Duration.zero));
  }
}

class _Json extends http.BaseClient {
  @override
  Future<http.StreamedResponse> send(http.BaseRequest request) async =>
      http.StreamedResponse(
        Stream.value(utf8.encode(jsonEncode({'data': []}))),
        200,
        headers: {'content-type': 'application/json'},
      );
}
