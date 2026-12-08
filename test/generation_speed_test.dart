import 'package:flutter_test/flutter_test.dart';
import 'package:hermes_android/core/composer/generation_speed.dart';

Map<String, dynamic> snapshot({int revision = 1}) => {
  'version': 1,
  'revision': revision,
  'measurement': 'completed_api_response',
  'coverage': 'measured_calls_only',
  'models': [
    {
      'provider': 'openai',
      'model': 'a',
      'output_tokens': 100,
      'duration_s': 10.0,
      'calls': 1,
    },
    {
      'provider': 'anthropic',
      'model': 'b',
      'output_tokens': 300,
      'duration_s': 10.0,
      'calls': 1,
    },
  ],
  'latest': {
    'provider': 'anthropic',
    'model': 'b',
    'output_tokens': 300,
    'duration_s': 10.0,
    'calls': 1,
  },
};

void main() {
  test('weighted session totals and actual model routes', () {
    final speed = GenerationSpeed.fromJson(snapshot())!;
    expect(speed.average, 20);
    expect(speed.latest!.rate, 30);
    expect(speed.models.first.rate, 10);
    expect(speed.calls, 2);
    // Unequal durations distinguish weighted totals from a mean of rates.
    final unequal = snapshot();
    (unequal['models'] as List)[1]['duration_s'] = 20.0;
    (unequal['latest'] as Map)['duration_s'] = 20.0;
    expect(
      GenerationSpeed.fromJson(unequal)!.average,
      closeTo(400 / 30, 0.00001),
    );
  });
  test('unknown is not rolling avg_tps or a fabricated zero', () {
    expect(GenerationSpeed.fromJson({'avg_tps': 70}), isNull);
    expect(GenerationSpeed.fromJson(null), isNull);
  });
  test('reject malformed nonfinite negative and zero-duration snapshots', () {
    for (final value in [0, -1, double.nan, double.infinity]) {
      final data = snapshot();
      (data['models'] as List).first['duration_s'] = value;
      expect(GenerationSpeed.fromJson(data), isNull);
    }
    final data = snapshot();
    (data['models'] as List).first['output_tokens'] = -1;
    expect(GenerationSpeed.fromJson(data), isNull);
  });
  test('zero output is a valid observed zero', () {
    final data = snapshot();
    (data['latest'] as Map)['output_tokens'] = 0;
    expect(GenerationSpeed.fromJson(data)!.latest!.rate, 0);
  });
  test('speed colour band boundaries', () {
    expect(speedBand(null), 'Not reported');
    expect(speedBand(0), 'Very slow');
    expect(speedBand(4.99), 'Very slow');
    expect(speedBand(5), 'Slow');
    expect(speedBand(15), 'Fast');
    expect(speedBand(40), 'Very fast');
  });
}
