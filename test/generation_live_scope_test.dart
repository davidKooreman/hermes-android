// Numeric protocol fixtures only, not inference. Real producer/WS is covered by loopback.
import 'dart:async';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:hermes_android/core/services/connection_manager.dart';
import 'package:hermes_android/core/services/connection_mutation_barrier.dart';
import 'package:hermes_android/core/services/ws_client.dart';
import 'package:hermes_android/core/widgets/generation_speed.dart';
import 'package:hermes_android/nextgen/data/chat_controller.dart';
import 'package:hermes_android/nextgen/data/nextgen_gateway.dart';
import 'package:hermes_android/nextgen/ui/generation_speed_scope.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'generation_live_test.dart' show frame;

class _Socket implements WsClient {
  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
  @override
  void close() {}
  bool connected = true;
  @override
  bool get isConnected => connected;
}

class _Gateway extends NextGenGateway {
  _Gateway()
    : super(
        SavedConnection(
          id: 'numeric-scope',
          label: 'fixture',
          host: 'localhost',
          port: 9119,
          apiKey: '',
          dashboardProxied: true,
        ),
      );
  final peer = _Socket();
  final reads = <Completer<Map<String, dynamic>>>[];
  @override
  WsClient get socket => peer;
  @override
  Future<Map<String, dynamic>> call(
    String method,
    Map<String, dynamic> params, {
    Duration timeout = const Duration(seconds: 30),
  }) {
    expect(method, 'session.stats');
    expect(params['generation_live'], isTrue);
    final response = Completer<Map<String, dynamic>>();
    reads.add(response);
    return response.future;
  }
}

Widget app(NgChatController chat) => MaterialApp(
  home: NgGenerationSpeedBoundary(
    chat: chat,
    child: Builder(
      builder: (context) =>
          GenerationSpeedLabel(speed: GenerationSpeedScope.of(context)),
    ),
  ),
);

void main() {
  setUp(() => SharedPreferences.setMockInitialValues({}));
  testWidgets(
    'binding-read crossing terminal cannot revive; outage/account/ABA fences live',
    (tester) async {
      final gateway = _Gateway()
        ..readyFrame = {
          'generation_speed_stats': true,
          'generation_speed_live': true,
        };
      final a = NgChatController(gateway, sessionId: 'stored-a')
        ..runtimeId = 'runtime-a';
      final b = NgChatController(gateway, sessionId: 'stored-b')
        ..runtimeId = 'runtime-b';
      Future<void> deliver(
        Map<String, dynamic> value, {
        String sid = 'runtime-a',
      }) async {
        gateway.debugEmit(
          StreamEvent(
            type: 'session.usage',
            sessionId: sid,
            data: {
              'usage': {'generation_speed': value},
            },
          ),
        );
        await tester.idle();
        await tester.pump();
      }

      await tester.pumpWidget(app(a));
      await deliver(frame());
      await deliver(frame(sequence: 2, closed: true));
      expect(find.text('Current 8.5 tok/s'), findsNothing);
      // The stats read captured an active call before the terminal frame above.
      gateway.reads.last.complete({'generation_speed': frame()});
      await tester.idle();
      await tester.pump();
      expect(find.text('Current 8.5 tok/s'), findsNothing);
      await deliver(frame(generation: 11));
      expect(find.text('Current 8.5 tok/s'), findsOneWidget);
      gateway.peer.connected = false;
      gateway.notifyListeners();
      await tester.pump();
      await deliver(frame(generation: 12));
      expect(find.text('Current 8.5 tok/s'), findsNothing);
      gateway.peer.connected = true;
      gateway.notifyListeners();
      await tester.pump();
      gateway.reads.last.complete({
        'generation_speed': frame(generation: 13, closed: true),
      });
      await tester.idle();
      await tester.pump();
      await deliver(
        frame(generation: 11),
      ); // reconnect replay, older than binding watermark
      expect(find.text('Current 8.5 tok/s'), findsNothing);
      await deliver(frame(generation: 14));
      expect(find.text('Current 8.5 tok/s'), findsOneWidget);
      final lease = ConnectionMutationBarrier.begin([gateway.connection.id]);
      await tester.pump();
      await deliver(frame(generation: 15));
      expect(find.text('Current 8.5 tok/s'), findsNothing);
      lease.release();
      await tester.pump();
      await tester.pumpWidget(app(b));
      await tester.pumpWidget(app(a));
      final stale = gateway.reads[gateway.reads.length - 2];
      stale.complete({'generation_speed': frame(generation: 20)});
      await tester.idle();
      await tester.pump();
      expect(find.text('Current 8.5 tok/s'), findsNothing);
      gateway.reads.last.complete({
        'generation_speed': frame(generation: 21, closed: true),
      });
      await tester.idle();
      await tester.pump();
      gateway.bindRuntime('alias-a', 'stored-a');
      await deliver(frame(generation: 22), sid: 'alias-a');
      // Alias rebinding creates a new owner scope: its own live read must finish.
      if (!gateway.reads.last.isCompleted) {
        gateway.reads.last.complete({
          'generation_speed': frame(generation: 22),
        });
        await tester.idle();
        await tester.pump();
      }
      expect(find.text('Current 8.5 tok/s'), findsOneWidget);
      gateway.bindRuntime('runtime-a', 'stored-b');
      await deliver(frame(generation: 99));
      expect(find.text('Current 8.5 tok/s'), findsOneWidget);
      await tester.pumpWidget(const SizedBox.shrink());
      for (final read in gateway.reads) {
        if (!read.isCompleted) {
          read.complete({'generation_speed': frame(generation: 99)});
        }
      }
      await tester.idle();
      await tester.pump();
      expect(tester.takeException(), isNull);
      a.dispose();
      b.dispose();
      gateway.peer.close();
      gateway.dispose();
    },
  );
}
