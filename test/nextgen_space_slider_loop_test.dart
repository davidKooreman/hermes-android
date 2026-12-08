import 'dart:typed_data';
import 'dart:ui' as ui;

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:hermes_android/nextgen/nextgen_preferences.dart';
import 'package:hermes_android/nextgen/theme/nextgen_theme.dart';
import 'package:hermes_android/nextgen/ui/model_sheet.dart';

/// The thinking slider's animation controller loops its phase 0→1 every
/// cycle. If any time-driven term is not periodic over that interval, the
/// wrap produces a visible jump. Proof: the frame at phase 0 and the frame at
/// phase 1 must be pixel-identical, at several effort ratios.
Future<Uint8List> _render(double ratio, double phase) async {
  final colors = NgColors.build(Brightness.dark, NgAccent.blue, false, true);
  const size = Size(320, 36);
  final recorder = ui.PictureRecorder();
  final canvas = Canvas(recorder, Offset.zero & size);
  debugSpaceSliderPainter(
    ratio: ratio,
    phase: phase,
    colors: colors,
  ).paint(canvas, size);
  final image = await recorder.endRecording().toImage(
    size.width.toInt(),
    size.height.toInt(),
  );
  final bytes = await image.toByteData(format: ui.ImageByteFormat.rawRgba);
  image.dispose();
  return bytes!.buffer.asUint8List();
}

/// Pixels whose any RGB channel differs by more than [tol]. A seam shows as
/// hundreds of pixels differing by tens of levels; shader float noise shows
/// as ±1-2 levels and must not fail the test.
int _diffPixels(Uint8List a, Uint8List b, {int tol = 0}) {
  var n = 0;
  for (var i = 0; i < a.length; i += 4) {
    if ((a[i] - b[i]).abs() > tol ||
        (a[i + 1] - b[i + 1]).abs() > tol ||
        (a[i + 2] - b[i + 2]).abs() > tol) {
      n++;
    }
  }
  return n;
}

int _maxChannelDelta(Uint8List a, Uint8List b) {
  var m = 0;
  for (var i = 0; i < a.length; i++) {
    if (i % 4 == 3) continue;
    final d = (a[i] - b[i]).abs();
    if (d > m) m = d;
  }
  return m;
}

void main() {
  for (final ratio in const [0.25, 0.6, 1.0]) {
    testWidgets('thinking slider loops seamlessly at ratio $ratio', (
      tester,
    ) async {
      await tester.runAsync(() async {
        final start = await _render(ratio, 0.0);
        final end = await _render(ratio, 1.0);
        final mid = await _render(ratio, 0.5);
        expect(start.length, end.length);
        // Loop seam: no pixel may differ by more than shader float noise.
        final maxDelta = _maxChannelDelta(start, end);
        expect(
          maxDelta,
          lessThanOrEqualTo(3),
          reason:
              'phase 0 and phase 1 differ by up to $maxDelta levels; '
              '${_diffPixels(start, end, tol: 3)} pixels beyond noise '
              '(a visible loop seam)',
        );
        // Sanity: the animation actually moves, so the seam check is not
        // trivially passing on a static image.
        expect(_diffPixels(start, mid), greaterThan(50));
      });
    });
  }
}
