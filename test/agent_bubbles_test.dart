import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:hermes_android/core/bubbles/agent_bubbles_controller.dart';
import 'package:hermes_android/core/bubbles/agent_bubbles_platform.dart';
import 'package:hermes_android/core/bubbles/agent_bubbles_prefs.dart';
import 'package:hermes_android/core/bubbles/agent_bubbles_protocol.dart';
import 'package:hermes_android/core/bubbles/agent_bubbles_settings_card.dart';
import 'package:hermes_android/core/bubbles/agent_bubbles_window.dart';
import 'package:hermes_android/nextgen/nextgen_preferences.dart';
import 'package:hermes_android/nextgen/theme/nextgen_theme.dart';
import 'package:shared_preferences/shared_preferences.dart';

class _FakeBubblesPlatform extends AgentBubblesPlatform {
  List<BubbleAgent>? lastShown;
  int dismissCount = 0;

  @override
  Future<void> showBubbles(
    List<BubbleAgent> agents, {
    BubbleAppearance appearance = const BubbleAppearance(),
  }) async {
    lastShown = List.of(agents);
  }

  @override
  Future<void> dismissBubbles() async {
    dismissCount++;
    lastShown = null;
  }
}

void main() {
  setUp(() {
    SharedPreferences.setMockInitialValues({});
    debugSupportsAgentBubblesOverride = true;
    AgentBubblesPrefs.instance.resetForTest();
  });

  tearDown(() {
    debugSupportsAgentBubblesOverride = null;
    AgentBubblesPrefs.instance.resetForTest();
  });

  group('AgentBubblesPrefs', () {
    test('persists enabled state and pinned agents up to cap', () async {
      final prefs = AgentBubblesPrefs();
      await prefs.load();
      expect(prefs.enabled, isFalse);
      expect(prefs.pinnedAgents, isEmpty);

      await prefs.setEnabled(true);
      expect(prefs.enabled, isTrue);

      for (var i = 0; i < maxPinnedAgentBubbles; i++) {
        expect(await prefs.setPinned('agent-$i', true), isTrue);
      }
      expect(prefs.pinnedAgents, hasLength(maxPinnedAgentBubbles));
      expect(await prefs.setPinned('agent-overflow', true), isFalse);

      expect(await prefs.setPinned('agent-0', false), isTrue);
      expect(prefs.isPinned('agent-0'), isFalse);

      // Reload from SharedPreferences to verify persistence.
      final reloaded = AgentBubblesPrefs();
      await reloaded.load();
      expect(reloaded.enabled, isTrue);
      expect(reloaded.pinnedAgents, hasLength(maxPinnedAgentBubbles - 1));
      expect(reloaded.isPinned('agent-1'), isTrue);
    });

    test('stays disabled when platform does not support bubbles (iOS)', () async {
      debugSupportsAgentBubblesOverride = false;
      final prefs = AgentBubblesPrefs();
      await prefs.load();
      await prefs.setEnabled(true);
      expect(prefs.enabled, isFalse);
    });
  });

  group('AgentBubblesSettingsCard', () {
    testWidgets('hides completely on unsupported platforms (iOS)', (
      tester,
    ) async {
      debugSupportsAgentBubblesOverride = false;
      final prefs = AgentBubblesPrefs();
      await prefs.load();
      await tester.pumpWidget(
        MaterialApp(
          theme: nextGenTheme(Brightness.dark, NextGenLook.instance),
          home: Scaffold(body: AgentBubblesSettingsCard(prefs: prefs)),
        ),
      );
      expect(find.byKey(const ValueKey('ng-agent-bubbles-card')), findsNothing);
    });

    testWidgets('toggles enabled and unpins agents', (tester) async {
      final prefs = AgentBubblesPrefs();
      await prefs.load();
      await prefs.setPinned('researchbot', true);

      await tester.pumpWidget(
        MaterialApp(
          theme: nextGenTheme(Brightness.dark, NextGenLook.instance),
          home: Scaffold(body: AgentBubblesSettingsCard(prefs: prefs)),
        ),
      );
      await tester.pumpAndSettle();

      expect(
        find.byKey(const ValueKey('ng-agent-bubbles-card')),
        findsOneWidget,
      );
      await tester.tap(find.byKey(const ValueKey('ng-agent-bubbles-toggle')));
      await tester.pumpAndSettle();
      expect(prefs.enabled, isTrue);
      expect(
        find.byKey(const ValueKey('ng-bubble-pin-researchbot')),
        findsOneWidget,
      );
    });
  });

  group('AgentBubblesSurface', () {
    testWidgets('clicking a bubble pops up mini chat and sends messages', (
      tester,
    ) async {
      String? selected;
      String? sentAgent;
      String? sentText;
      String? openedMain;

      final agents = [
        const BubbleAgent(
          name: 'researchbot',
          title: 'ResearchBot',
          god: 'athena',
          tone: 'theme',
          messages: [
            BubbleMessage(role: 'assistant', text: 'Ready to help.'),
          ],
        ),
      ];

      await tester.pumpWidget(
        StatefulBuilder(
          builder: (context, setState) => MaterialApp(
            theme: nextGenTheme(Brightness.dark, NextGenLook.instance),
            home: AgentBubblesSurface(
              agents: agents,
              selectedAgent: selected,
              onToggleAgent: (name) => setState(
                () => selected = selected == name ? null : name,
              ),
              onCollapse: () => setState(() => selected = null),
              onSend: (agent, text) {
                sentAgent = agent;
                sentText = text;
              },
              onOpenInMain: (agent) => openedMain = agent,
              onDismiss: () {},
            ),
          ),
        ),
      );

      // Collapsed initially: bubble head visible, popup hidden.
      expect(
        find.byKey(const Key('agent-bubble-head-researchbot')),
        findsOneWidget,
      );
      expect(
        find.byKey(const Key('agent-bubble-popup-researchbot')),
        findsNothing,
      );

      // Tap bubble -> popup mini-chat opens.
      await tester.tap(find.byKey(const Key('agent-bubble-head-researchbot')));
      await tester.pumpAndSettle();
      expect(
        find.byKey(const Key('agent-bubble-popup-researchbot')),
        findsOneWidget,
      );
      expect(find.text('Ready to help.'), findsOneWidget);

      // Send a message from the mini-chat popup.
      await tester.enterText(
        find.byKey(const Key('agent-bubble-composer')),
        'Check latest logs',
      );
      await tester.tap(find.byKey(const Key('agent-bubble-send')));
      await tester.pump();
      expect(sentAgent, 'researchbot');
      expect(sentText, 'Check latest logs');

      // Tap Open in Ares.
      await tester.tap(find.byKey(const Key('agent-bubble-open-main')));
      await tester.pump();
      expect(openedMain, 'researchbot');

      // Collapse popup.
      await tester.tap(find.byKey(const Key('agent-bubble-collapse')));
      await tester.pumpAndSettle();
      expect(
        find.byKey(const Key('agent-bubble-popup-researchbot')),
        findsNothing,
      );
    });
  });

  group('AgentBubblesController', () {
    test('shows pinned bubbles only when enabled and minimised', () async {
      final prefs = AgentBubblesPrefs();
      await prefs.load();
      final platform = _FakeBubblesPlatform();
      final controller = AgentBubblesController(
        prefs: prefs,
        platform: platform,
      );
      addTearDown(controller.dispose);

      // Disabled -> minimising does not show bubbles.
      await controller.setMinimised(true);
      expect(platform.lastShown, isNull);

      // Enabled with no pinned agents -> still no bubbles.
      await prefs.setEnabled(true);
      expect(platform.lastShown, isNull);

      // Pin an agent while minimised -> bubbles appear.
      await prefs.setPinned('researchbot', true);
      await controller.syncNow();
      expect(platform.lastShown, hasLength(1));
      expect(platform.lastShown!.single.name, 'researchbot');

      // Restore Ares -> bubbles dismissed.
      await controller.setMinimised(false);
      expect(platform.lastShown, isNull);
      expect(platform.dismissCount, greaterThan(0));
    });
  });
}
