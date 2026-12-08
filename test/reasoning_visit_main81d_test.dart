import 'package:flutter_test/flutter_test.dart';
import 'package:hermes_android/core/services/chat_presentation_state.dart';
import 'package:hermes_android/core/services/tool_activity_group_pins.dart';

void main() {
  for (final reverse in [false, true]) {
    test(
      'MAIN81D independent bounded reasoning visits alias reverse=$reverse',
      () async {
        final registry = ChatPresentationRegistry('visits');
        final local = registry.chatFor('local');
        final stored = registry.chatFor('stored');
        final a = local.openReasoningVisit()..pin('same-id', true);
        final b = stored.openReasoningVisit()..pin('same-id', false);
        final tools = local.openToolVisit()..pin('tool', true);
        registry.bind(
          reverse ? 'stored' : 'local',
          reverse ? 'local' : 'stored',
        );
        expect(a['same-id'], isTrue);
        expect(b['same-id'], isFalse);
        expect(local.openReasoningVisit()['same-id'], isNull);
        for (var i = 0; i < 350; i++) {
          a.alias('r$i', 'durable$i');
          a.pin('r$i', true);
        }
        expect(a.length, ToolActivityGroupPins.maxPins);
        expect(a['r0'], isNull);
        a.pin('r0', false);
        expect(a['durable0'], isNull, reason: 'evicted alias cannot resurrect');
        expect(b['same-id'], isFalse);
        local.closeReasoningVisit(a);
        expect(a.length, 0);
        expect(b['same-id'], isFalse);
        expect(
          tools['tool'],
          isTrue,
          reason: 'reasoning close is not tool close',
        );
        expect(stored.openReasoningVisit()['same-id'], isNull);
        registry.close();
        expect(b.length, 0);
        expect(tools.length, 0);
        expect(() => local.openReasoningVisit(), throwsStateError);
        local.closeReasoningVisit(a);
        await Future<void>.delayed(Duration.zero);
      },
    );
  }
}
