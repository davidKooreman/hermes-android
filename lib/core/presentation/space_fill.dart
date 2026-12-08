// The moving starfield that fills the thinking-effort slider and the
// composer's context meter: a drifting gradient, nebula haze, three parallax
// star layers and a comet, clipped to the filled part of a pill-shaped track.
import 'dart:math' as math;
import 'dart:ui' as ui;

import 'package:flutter/widgets.dart';

/// The colours of one starfield track.
class SpaceFillColors {
  const SpaceFillColors({
    required this.track,
    required this.from,
    required this.mid,
    required this.to,
    required this.star,
    required this.glow,
  });

  /// The empty track.
  final Color track;

  /// The fill's gradient, start to end.
  final Color from;
  final Color mid;
  final Color to;

  /// Stars, streaks and the comet's head.
  final Color star;

  /// Haze, star flashes and the comet's tail.
  final Color glow;

  @override
  bool operator ==(Object other) =>
      other is SpaceFillColors &&
      other.track == track &&
      other.from == from &&
      other.mid == mid &&
      other.to == to &&
      other.star == star &&
      other.glow == glow;

  @override
  int get hashCode => Object.hash(track, from, mid, to, star, glow);
}

/// Deterministic per-star pseudo-random in [0,1): stable across repaints.
double _hash(int i, int salt) {
  var x = (i * 374761393 + salt * 668265263) & 0x7fffffff;
  x = ((x ^ (x >> 13)) * 1274126177) & 0x7fffffff;
  return (x & 0xffffff) / 0x1000000;
}

/// Paints the track across [size]'s width at [top], [height] tall, filled to
/// [ratio] (0..1), at phase [t] of its loop (0..1; `t == 0` and `t == 1`
/// draw the same frame).
void paintSpaceFill(
  Canvas canvas,
  Size size, {
  required double top,
  required double height,
  required double ratio,
  required double t,
  required SpaceFillColors colors,
}) {
  final w = math.max(size.width, 1.0);
  final rect = Offset(0, top) & Size(size.width, height);
  final rrect = RRect.fromRectAndRadius(rect, const Radius.circular(99));

  // Track well with a faint resting starfield so "Off" is not a dead bar.
  canvas.drawRRect(rrect, Paint()..color = colors.track);
  canvas.save();
  canvas.clipRRect(rrect);
  final dim = Paint()..color = colors.star.withValues(alpha: 0.18);
  for (var i = 0; i < 18; i++) {
    final x = ((_hash(i, 1) + t) % 1.0) * w;
    final y = top + 2 + _hash(i, 2) * (height - 4);
    canvas.drawCircle(Offset(x, y), 0.6, dim);
  }
  canvas.restore();

  final active = Rect.fromLTWH(0, top, size.width * ratio, height);
  if (active.width > 0.5) {
    canvas.save();
    canvas.clipRRect(
      RRect.fromRectAndRadius(active, const Radius.circular(99)),
    );
    final aw = math.max(active.width, 1.0);

    // Base gradient sweep.
    // Mirror-tiled gradient translated by exactly one mirrored period
    // (2 * aw) per cycle, so t=0 and t=1 render identically. The line must
    // be horizontal: a diagonal line's period is along its own axis, so an
    // x-only shift would never land on a seam-free phase.
    final shift = -2 * aw * t;
    final gy = top + height / 2;
    canvas.drawRect(
      active,
      Paint()
        ..shader = ui.Gradient.linear(
          Offset(shift, gy),
          Offset(shift + aw, gy),
          [colors.from, colors.mid, colors.to],
          const [0, 0.5, 1],
          TileMode.mirror,
        ),
    );

    // Two drifting nebula blobs for depth.
    for (var n = 0; n < 2; n++) {
      final nx = ((_hash(n, 7) + t * (n == 0 ? 1 : -1)) % 1.0) * aw;
      final ny = top + height * (n == 0 ? 0.35 : 0.7);
      canvas.drawCircle(
        Offset(nx, ny),
        height * 0.9,
        Paint()
          ..color = (n == 0 ? colors.glow : colors.star).withValues(alpha: 0.10)
          ..maskFilter = const MaskFilter.blur(BlurStyle.normal, 10),
      );
    }

    // Parallax star layers: far (slow, tiny), mid, near (fast, bright).
    // Near stars streak: trail length grows with effort so Ultra feels
    // like warp and Low like a gentle drift.
    const layers = [
      // Speeds are whole laps per 10 s cycle so every star returns to its
      // start exactly at the loop seam.
      (count: 22, speed: 1.0, radius: 0.55, alpha: 0.45, streak: 0.0),
      (count: 14, speed: 2.0, radius: 0.9, alpha: 0.75, streak: 0.5),
      (count: 8, speed: 4.0, radius: 1.3, alpha: 0.95, streak: 1.0),
    ];
    var salt = 10;
    for (final layer in layers) {
      for (var i = 0; i < layer.count; i++) {
        final seed = _hash(i, salt);
        final x = ((seed + t * layer.speed) % 1.0) * w;
        if (x > active.width + 12) continue;
        final y = top + 2 + _hash(i, salt + 1) * (height - 4);
        // Twinkle: each star has its own flash phase; near layer flashes
        // harder so some stars visibly pop.
        final tw = 0.5 + 0.5 * math.sin((t * 2 * math.pi * 3) + seed * 40);
        final a = (layer.alpha * (0.55 + 0.45 * tw)).clamp(0.0, 1.0);
        final star = Paint()..color = colors.star.withValues(alpha: a);
        final r = layer.radius * (0.8 + 0.4 * tw);
        final trail = layer.streak * (6 + 26 * ratio) * (0.4 + 0.6 * tw);
        if (trail > 1) {
          canvas.drawLine(
            Offset(x - trail, y),
            Offset(x, y),
            Paint()
              ..strokeWidth = r * 1.2
              ..strokeCap = StrokeCap.round
              ..shader =
                  ui.Gradient.linear(Offset(x - trail, y), Offset(x, y), [
                    colors.star.withValues(alpha: 0),
                    colors.star.withValues(alpha: a * 0.8),
                  ]),
          );
        }
        canvas.drawCircle(Offset(x, y), r, star);
        // Occasional bright flash halo on the near layer.
        if (layer.streak == 1.0 && tw > 0.92) {
          canvas.drawCircle(
            Offset(x, y),
            r * 3.2,
            Paint()
              ..color = colors.glow.withValues(alpha: 0.35)
              ..maskFilter = const MaskFilter.blur(BlurStyle.normal, 3),
          );
        }
      }
      salt += 2;
    }

    // Comet: sweeps left→right once per loop, offset so it's not always
    // at the same place as the gradient seam; visible above ~Medium.
    if (ratio > 0.3) {
      final cp = (t + 0.2) % 1.0;
      final cx = cp * (aw + 40) - 20;
      final cy = top + height * (0.3 + 0.4 * math.sin(cp * 2 * math.pi));
      final len = 18 + 30 * ratio;
      canvas.drawLine(
        Offset(cx - len, cy + len * 0.08),
        Offset(cx, cy),
        Paint()
          ..strokeWidth = 2.2
          ..strokeCap = StrokeCap.round
          ..shader = ui.Gradient.linear(Offset(cx - len, cy), Offset(cx, cy), [
            colors.glow.withValues(alpha: 0),
            colors.star.withValues(alpha: 0.9),
          ]),
      );
      canvas.drawCircle(
        Offset(cx, cy),
        2.4,
        Paint()
          ..color = colors.star
          ..maskFilter = const MaskFilter.blur(BlurStyle.normal, 1.5),
      );
    }
    canvas.restore();
  }
}
