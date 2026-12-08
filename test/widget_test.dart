import 'dart:math' as math;

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:hermes_android/core/theme/hermes_theme.dart';

void main() {
  test(
    'user bubble foreground passes WCAG AA in every palette and brightness',
    () {
      for (final palette in HermesPalette.values) {
        for (final brightness in Brightness.values) {
          final tokens = hermesTheme(
            brightness,
            palette: palette,
          ).extension<HermesTokens>()!;
          expect(
            _contrastRatio(tokens.onAccent, tokens.accent),
            greaterThanOrEqualTo(4.5),
            reason: '${palette.name} $brightness',
          );
        }
      }
    },
  );
}

double _contrastRatio(Color first, Color second) {
  final light = _relativeLuminance(first);
  final dark = _relativeLuminance(second);
  final lighter = light > dark ? light : dark;
  final darker = light > dark ? dark : light;
  return (lighter + 0.05) / (darker + 0.05);
}

double _relativeLuminance(Color color) {
  double linearize(double channel) {
    final value = channel;
    return value <= 0.04045
        ? value / 12.92
        : math.pow((value + 0.055) / 1.055, 2.4).toDouble();
  }

  return 0.2126 * linearize(color.r) +
      0.7152 * linearize(color.g) +
      0.0722 * linearize(color.b);
}
