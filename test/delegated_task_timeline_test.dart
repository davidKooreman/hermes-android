import 'dart:async';
import 'package:flutter/material.dart';
import 'package:flutter_markdown/flutter_markdown.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:hermes_android/core/controllers/delegated_task_controller.dart';
import 'package:hermes_android/core/models/gateway_insight.dart';
import 'package:hermes_android/core/theme/hermes_theme.dart';
import 'package:hermes_android/core/widgets/delegated_task_timeline.dart';
import 'package:hermes_android/core/widgets/gateway_insight_card.dart';
import 'package:hermes_android/core/widgets/delegated_task_labels.dart';
import 'package:hermes_android/core/services/delegated_task_history.dart';
import 'delegated_task_spec_regression_test.dart' show fixture;
import 'package:hermes_android/l10n/app_localizations.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'support/pump_chat_updates.dart';
import 'delegated_task_history_test.dart' show FakeHistory, rows, task;

Widget app(Widget home) => MaterialApp(
  theme: hermesTheme(Brightness.light),
  localizationsDelegates: AppLocalizations.localizationsDelegates,
  supportedLocales: AppLocalizations.supportedLocales,
  home: home,
);
void main() {
  setUp(() {
    SharedPreferences.setMockInitialValues({'verbose_mode': true});
    mockChatImageRecovery();
  });

  test(
    'every shipped locale resolves task labels and typed failures',
    () async {
      for (final locale in AppLocalizations.supportedLocales) {
        final l10n = await AppLocalizations.delegate.load(locale);
        expect(l10n.task_timeline, isNotEmpty);
        expect(l10n.task_call_details('call', '{}'), contains('call'));
        expect(
          l10n.task_status(l10n.status_running),
          contains(l10n.status_running),
        );
        expect(
          delegatedTaskGoal(
            l10n,
            const GatewaySubagentActivity(
              id: 'r',
              goal: '',
              phase: GatewaySubagentPhase.running,
            ),
          ),
          l10n.task_default_goal,
        );
        for (final problem in TaskHistoryProblem.values) {
          expect(taskHistoryProblemLabel(l10n, problem), isNotEmpty);
        }
      }
    },
  );

  for (final (status, icon, label) in [
    ('failed', Icons.error_outline, 'Failed'),
    ('error', Icons.error_outline, 'Failed'),
    ('interrupted', Icons.pause_circle_outline, 'Interrupted'),
    ('cancelled', Icons.cancel_outlined, 'Cancelled'),
    ('completed', Icons.check_circle_outline, 'Completed'),
  ]) {
    testWidgets(
      '$status has an accessible honest terminal icon and group heading',
      (tester) async {
        final activity = GatewaySubagentActivity.fromGatewayEvent(
          'subagent.complete',
          {'subagent_id': 'r', 'goal': 'Inspect', 'status': status},
        )!;
        await tester.pumpWidget(
          app(Scaffold(body: GatewaySubagentCard(activities: [activity]))),
        );
        final succeeded = status == 'completed';
        expect(
          find.text(
            succeeded
                ? '1 delegated task(s) completed'
                : '1 delegated task(s) finished',
          ),
          findsOneWidget,
        );
        await tester.tap(find.byType(ExpansionTile));
        await tester.pumpAndSettle();
        final row = find.byKey(const ValueKey('delegated-task-r'));
        final leading = tester.widget<ListTile>(row).leading! as Icon;
        expect(leading.icon, icon);
        expect(leading.semanticLabel, label);
        if (!succeeded) {
          expect(find.byIcon(Icons.check_circle_outline), findsNothing);
        }
        if (status == 'failed' || status == 'error') {
          expect(
            leading.color,
            Theme.of(tester.element(row)).colorScheme.error,
          );
        }
      },
    );
  }

  testWidgets(
    'backend commentary-only row renders public prose with one collapsed reasoning carrier',
    (tester) async {
      final projected = (fixture['with_compacted']['messages'] as List)
          .cast<Map<String, dynamic>>()
          .singleWhere((row) => row.containsKey('display_commentary'));
      final history = FakeHistory()..data = [projected];
      final controller = DelegatedTaskController(task: task, history: history);
      await tester.pumpWidget(
        app(Scaffold(body: DelegatedTaskTimeline(controller: controller))),
      );
      await tester.pump();
      expect(
        tester.widget<MarkdownBody>(find.byType(MarkdownBody)).data,
        'Public progress',
      );
      expect(find.widgetWithText(ExpansionTile, 'Reasoning'), findsOneWidget);
      await tester.tap(find.text('Reasoning'));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 300));
      expect(find.text('Exposed reasoning').hitTestable(), findsOneWidget);
      expect(find.text('Public progress\n\nExposed reasoning'), findsNothing);
      await tester.pumpWidget(const SizedBox());
    },
  );

  testWidgets(
    'widget lifecycle pauses polling and disposal fences a pending response',
    (tester) async {
      final history = FakeHistory()..data = rows(1, 2);
      final controller = DelegatedTaskController(task: task, history: history);
      await tester.pumpWidget(
        app(Scaffold(body: DelegatedTaskTimeline(controller: controller))),
      );
      await tester.pump();
      expect(history.offsets, [0]);
      for (final state in [
        AppLifecycleState.inactive,
        AppLifecycleState.hidden,
        AppLifecycleState.paused,
      ]) {
        tester.binding.handleAppLifecycleStateChanged(state);
      }
      await tester.pump(const Duration(seconds: 10));
      expect(history.offsets, [0]);
      history.gate = Completer<List<Map<String, dynamic>>>();
      for (final state in [
        AppLifecycleState.hidden,
        AppLifecycleState.inactive,
        AppLifecycleState.resumed,
      ]) {
        tester.binding.handleAppLifecycleStateChanged(state);
      }
      await tester.pump();
      expect(history.offsets, [0, 0]);
      await tester.pumpWidget(const SizedBox());
      history.gate!.complete(rows(1, 3));
      await tester.pump();
      expect(controller.rows, hasLength(2));
      expect(history.closed, isTrue);
      expect(tester.takeException(), isNull);
    },
  );

  testWidgets(
    'overlay loading/error/retry, rich transcript and stable collapsed details',
    (tester) async {
      final history = FakeHistory()
        ..gate = Completer<List<Map<String, dynamic>>>();
      final controller = DelegatedTaskController(task: task, history: history);
      await tester.pumpWidget(
        app(Scaffold(body: DelegatedTaskTimeline(controller: controller))),
      );
      expect(find.text('Loading task history…'), findsOneWidget);
      history.gate!.completeError(Exception('offline'));
      await tester.pump();
      expect(
        find.textContaining('Could not refresh task history'),
        findsOneWidget,
      );
      history.gate = null;
      history.data = [
        {
          'id': 1,
          'role': 'assistant',
          'content': '**Recorded prose**',
          'reasoning_details': '[{"text":"Exposed thought"}]',
          'tool_calls': [
            {
              'id': 'c',
              'function': {
                'name': 'terminal',
                'arguments': '{"command":"pwd"}',
              },
            },
          ],
        },
        {
          'id': 2,
          'role': 'tool',
          'tool_call_id': 'c',
          'content': 'actual result',
        },
      ];
      await tester.tap(find.text('Retry'));
      await tester.pump();
      expect(find.byType(MarkdownBody), findsOneWidget);
      final reasoning = find.widgetWithText(ExpansionTile, 'Reasoning');
      expect(
        tester.widget<ExpansionTile>(reasoning).initiallyExpanded,
        isFalse,
      );
      await tester.tap(find.text('Reasoning'));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 300));
      expect(find.text('Exposed thought').hitTestable(), findsOneWidget);
      await tester.tap(find.text('Tool call · terminal'));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 300));
      expect(
        find.textContaining('"command":"pwd"').hitTestable(),
        findsOneWidget,
      );
      history.data.first['reasoning'] = 'New sidecar';
      await controller.refresh();
      await tester.pump();
      expect(find.text('Exposed thought').hitTestable(), findsOneWidget);
      final newReasoning = find.byKey(
        const PageStorageKey('reasoning:1:reasoning:0'),
      );
      expect(
        tester.widget<ExpansionTile>(newReasoning).initiallyExpanded,
        isFalse,
      );
      await tester.pumpWidget(const SizedBox());
      expect(history.closed, isTrue);
    },
  );

  testWidgets(
    'empty differs from unavailable metadata and older paging is explicit',
    (tester) async {
      final history = FakeHistory()..data = rows(51, 100);
      final controller = DelegatedTaskController(task: task, history: history);
      await tester.pumpWidget(
        app(Scaffold(body: DelegatedTaskTimeline(controller: controller))),
      );
      await tester.pump();
      expect(history.offsets, [0]);
      expect(find.text('Load older'), findsOneWidget);
      history.data = rows(1, 50);
      await tester.tap(find.text('Load older'));
      await tester.pump();
      expect(history.offsets, [0, 50]);
      expect(controller.rows, hasLength(100));
      await tester.pumpWidget(const SizedBox());

      final empty = DelegatedTaskController(task: task, history: FakeHistory());
      await tester.pumpWidget(
        app(Scaffold(body: DelegatedTaskTimeline(controller: empty))),
      );
      await tester.pump();
      expect(find.textContaining('No recorded messages yet'), findsOneWidget);
      await tester.pumpWidget(const SizedBox());
      final absent = DelegatedTaskController(
        task: const GatewaySubagentActivity(
          id: 'r',
          goal: 'Legacy',
          phase: GatewaySubagentPhase.completed,
        ),
        history: FakeHistory(),
      );
      await tester.pumpWidget(
        app(Scaffold(body: DelegatedTaskTimeline(controller: absent))),
      );
      expect(
        find.textContaining('did not retain its session reference'),
        findsOneWidget,
      );
      expect(find.textContaining('No recorded messages yet'), findsNothing);
      await tester.pumpWidget(const SizedBox());
    },
  );
}
