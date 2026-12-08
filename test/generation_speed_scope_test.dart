import 'dart:async';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:hermes_android/core/services/connection_manager.dart';
import 'package:hermes_android/core/services/ws_client.dart';
import 'package:hermes_android/core/widgets/generation_speed.dart';
import 'package:hermes_android/nextgen/data/chat_controller.dart';
import 'package:hermes_android/nextgen/data/nextgen_gateway.dart';
import 'package:hermes_android/nextgen/ui/generation_speed_scope.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'generation_speed_test.dart' show snapshot;

class _Gateway extends NextGenGateway {
  _Gateway(String id)
    : super(
        SavedConnection(
          id: id,
          label: id,
          host: 'localhost',
          port: 9119,
          apiKey: '',
          dashboardProxied: true,
        ),
      );
  final reads = <Completer<Map<String, dynamic>>>[];
  @override
  Future<Map<String, dynamic>> call(
    String method,
    Map<String, dynamic> params, {
    Duration timeout = const Duration(seconds: 30),
  }) {
    final read = Completer<Map<String, dynamic>>();
    reads.add(read);
    return read.future;
  }
}

Widget _app(NgChatController chat) => MaterialApp(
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
    'A B A visit rejects old stats and uses authoritative alias mapping',
    (tester) async {
      final gateway = _Gateway('account-one')
        ..readyFrame = {'generation_speed_stats': true};
      final a = NgChatController(gateway, sessionId: 'stored-a')
        ..runtimeId = 'runtime-a';
      final b = NgChatController(gateway, sessionId: 'stored-b')
        ..runtimeId = 'runtime-b';
      await tester.pumpWidget(_app(a));
      expect(gateway.reads, hasLength(1));
      await tester.pumpWidget(_app(b));
      await tester.pumpWidget(_app(a));
      gateway.reads.first.complete({'generation_speed': snapshot()});
      await tester.idle();
      await tester.pump();
      expect(find.text('Last 30.0 tok/s'), findsNothing);
      gateway.bindRuntime('alias-a', 'stored-a');
      gateway.debugEmit(
        StreamEvent(
          type: 'session.usage',
          sessionId: 'alias-a',
          data: {
            'usage': {'generation_speed': snapshot()},
          },
        ),
      );
      await tester.idle();
      await tester.pump();
      expect(find.text('Last 30.0 tok/s'), findsOneWidget);
      // The old runtime string now belongs to another stored owner.
      gateway.bindRuntime('runtime-a', 'stored-b');
      final other = snapshot(revision: 3);
      (other['latest'] as Map)['output_tokens'] = 990;
      gateway.debugEmit(
        StreamEvent(
          type: 'session.usage',
          sessionId: 'runtime-a',
          data: {
            'usage': {'generation_speed': other},
          },
        ),
      );
      await tester.idle();
      await tester.pump();
      expect(find.text('Last 30.0 tok/s'), findsOneWidget);
      await tester.pumpWidget(const SizedBox.shrink());
      for (final read in gateway.reads) {
        if (!read.isCompleted) read.complete({'generation_speed': other});
      }
      await tester.idle();
      await tester.pump();
      expect(tester.takeException(), isNull);
      a.dispose();
      b.dispose();
      gateway.dispose();
    },
  );
}
