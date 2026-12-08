import 'package:flutter_test/flutter_test.dart';
import 'package:hermes_android/core/composer/generation_speed.dart';

// Explicit numeric fixtures, not inference measurements.
Map<String, dynamic> frame({
  int generation = 10,
  int sequence = 1,
  int tokens = 17,
  double duration = 2,
  bool closed = false,
  String epoch = 'process',
  String call = 'call',
  int revision = 0,
}) => {
  'version': 1,
  'revision': revision,
  'measurement': 'completed_api_response',
  'coverage': 'measured_calls_only',
  'models': <Object>[],
  'latest': null,
  'live': {
    'epoch': epoch,
    'generation': generation,
    'sequence': sequence,
    'call_id': call,
    'closed': closed,
    'sample': closed
        ? null
        : {
            'provider': 'actual',
            'model': 'served',
            'output_tokens': tokens,
            'duration_s': duration,
            'calls': 1,
          },
  },
};

void main() {
  test('numeric progress replaces, never increments lifetime totals', () {
    final tracker = GenerationSpeedTracker();
    expect(tracker.accept(frame()), isTrue);
    expect(tracker.value!.live!.sample!.rate, 8.5);
    expect(tracker.accept(frame(sequence: 2, tokens: 23, duration: 5)), isTrue);
    expect(tracker.value!.live!.sample!.outputTokens, 23);
    expect(tracker.value!.calls, 0);
    expect(tracker.value!.outputTokens, 0);
  });
  test(
    'old and terminal-after-new calls cannot replace the active generation',
    () {
      final tracker = GenerationSpeedTracker();
      tracker.accept(frame());
      tracker.accept(frame(generation: 11, call: 'new'));
      expect(tracker.accept(frame(sequence: 2, closed: true)), isFalse);
      expect(tracker.value!.live!.callId, 'new');
      tracker.accept(
        frame(generation: 11, call: 'new', sequence: 2, closed: true),
      );
      expect(
        tracker.accept(frame(generation: 11, call: 'new', sequence: 3)),
        isFalse,
      );
      expect(tracker.value!.live!.sample, isNull);
    },
  );
  for (final bad in [
    frame(sequence: 1, tokens: 20, duration: 3),
    frame(sequence: 0),
    frame(sequence: 2, tokens: 16, duration: 3),
    frame(sequence: 2, duration: 1),
    frame(sequence: 2, duration: double.nan),
    frame(sequence: 2, duration: double.infinity),
    frame(sequence: 2, duration: 0),
    frame(sequence: 2, call: 'old'),
    frame(sequence: 2, epoch: 'foreign-process'),
  ].indexed) {
    test('duplicate/out-of-order/invalid guard ${bad.$1}', () {
      final tracker = GenerationSpeedTracker()..accept(frame());
      expect(tracker.accept(bad.$2), isFalse);
      expect(tracker.value!.live!.sample!.outputTokens, 17);
    });
  }
  test(
    'idle binding watermark rejects replay; future actual stream still works',
    () {
      final tracker = GenerationSpeedTracker();
      tracker.accept(
        frame(generation: 11, sequence: 0, closed: true, call: ''),
      );
      expect(tracker.accept(frame()), isFalse);
      expect(tracker.accept(frame(generation: 12)), isTrue);
      expect(tracker.value!.live!.sample, isNotNull);
    },
  );
  test('unsupported/not-yet-bound provider cannot display Current', () {
    final tracker = GenerationSpeedTracker();
    tracker.accept(frame(), allowLive: false);
    expect(tracker.value!.live, isNull);
    expect(tracker.value!.average, isNull);
  });
  test('observed zero is a numeric observation, missing is unknown', () {
    final tracker = GenerationSpeedTracker()..accept(frame(tokens: 0));
    expect(tracker.value!.live!.sample!.rate, 0);
    final missing = frame(sequence: 2);
    (missing['live'] as Map)['sample'] = <String, dynamic>{
      ...((missing['live'] as Map)['sample'] as Map<String, Object>),
      'output_tokens': null,
    };
    expect(tracker.accept(missing), isFalse);
    expect(tracker.value!.live!.sample!.rate, 0);
  });
}
