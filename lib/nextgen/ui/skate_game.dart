// A one-button skateboard game for the wait while Hermes or a model installs.
//
// Tap (or Space) to start, tap to ollie over what is coming, tap again after a
// wipe-out. Drawn in two colours as chunky pixels, like the offline dinosaur.
// Nothing runs until the first tap, and the loop stops whenever the game is
// not being played.
import 'dart:math' as math;

import 'package:flutter/material.dart';
import 'package:flutter/scheduler.dart';
import 'package:flutter/services.dart';

import '../../core/desktop/desktop_os.dart';
import '../nextgen_l10n.dart';
import '../theme/nextgen_theme.dart';

enum SkatePhase { idle, running, crashed }

enum SkateObstacleKind { cone, hydrant, barrier, bin }

class SkateObstacle {
  SkateObstacle(this.kind, this.x);

  final SkateObstacleKind kind;

  /// Left edge, in game pixels from the left of the field.
  double x;

  int get width => skateObstacleSprites[kind]!.first.length;
  int get height => skateObstacleSprites[kind]!.length;
}

/// Sprites as rows of pixels: `#` is ink.
const Map<SkateObstacleKind, List<String>> skateObstacleSprites = {
  SkateObstacleKind.cone: [
    '..##..',
    '..##..',
    '.####.',
    '.#..#.',
    '.####.',
    '######',
    '######',
  ],
  SkateObstacleKind.hydrant: [
    '..##..',
    '.####.',
    '.####.',
    '######',
    '.####.',
    '.#..#.',
    '.####.',
    '.####.',
    '######',
  ],
  SkateObstacleKind.barrier: [
    '############',
    '#.##.##.##.#',
    '############',
    '.#........#.',
    '.#........#.',
    '.#........#.',
  ],
  SkateObstacleKind.bin: [
    '.#####.',
    '#######',
    '.#####.',
    '.#.#.#.',
    '.#.#.#.',
    '.#.#.#.',
    '.#.#.#.',
    '.#.#.#.',
    '.#####.',
  ],
};

const List<String> _skaterRollA = [
  '....###......',
  '...#####.....',
  '...##.##.....',
  '....###......',
  '.....#.......',
  '...#####.....',
  '..#.###.#....',
  '.#..###..#...',
  '....###......',
  '....#.#......',
  '...##.##.....',
  '...#...#.....',
  '..##...##....',
  '#############',
  '.#.#.....#.#.',
  '..#.......#..',
];

const List<String> _skaterRollB = [
  '....###......',
  '...#####.....',
  '...##.##.....',
  '....###......',
  '.....#.......',
  '...#####.....',
  '..#.###.#....',
  '.#..###..#...',
  '....###......',
  '....#.#......',
  '...##.##.....',
  '...#...#.....',
  '..##...##....',
  '#############',
  '..#.......#..',
  '.#.#.....#.#.',
];

const List<String> _skaterAir = [
  '....###......',
  '...#####.....',
  '...##.##.....',
  '....###......',
  '.#...#...#...',
  '..#######....',
  '....###......',
  '....###......',
  '...##.##.....',
  '..##...##....',
  '..#.....#....',
  '.##.....##...',
  '#############',
  '.#.#.....#.#.',
  '..#.......#..',
  '.............',
];

const List<String> _skaterDown = [
  '.............',
  '.............',
  '.............',
  '.............',
  '.............',
  '.............',
  '.............',
  '.............',
  '.........###.',
  '........#####',
  '..#.....##.##',
  '...#.....###.',
  '.#############',
  '#..###..###..',
  '...#.#..#.#..',
  '..##.##.#.##.',
];

/// The rules, with no Flutter in them, so tests can drive them directly.
class SkateGameModel {
  SkateGameModel({math.Random? random, this.fieldWidth = 120})
    : _random = random ?? math.Random();

  static const int skaterX = 10;
  static const int skaterWidth = 13;
  static const int skaterHeight = 16;
  static const double gravity = 300;
  static const double jumpSpeed = 104;
  static const double startSpeed = 62;
  static const double topSpeed = 132;

  /// The best distance this run of the app, shared by every copy of the game.
  static int best = 0;

  final math.Random _random;

  /// Field width in game pixels; follows the widget.
  double fieldWidth;

  SkatePhase phase = SkatePhase.idle;
  final List<SkateObstacle> obstacles = [];

  /// Height of the board above the ground, in game pixels.
  double lift = 0;
  double _rise = 0;
  double distance = 0;
  double speed = startSpeed;
  double _nextGap = 0;

  int get score => distance ~/ 8;
  bool get airborne => lift > 0;

  /// The one button: start, jump, or start again.
  void press() {
    switch (phase) {
      case SkatePhase.idle:
      case SkatePhase.crashed:
        obstacles.clear();
        lift = 0;
        _rise = 0;
        distance = 0;
        speed = startSpeed;
        _nextGap = fieldWidth * 0.9;
        phase = SkatePhase.running;
      case SkatePhase.running:
        if (!airborne) _rise = jumpSpeed;
    }
  }

  /// Advances the world by [seconds]. Returns true when it wiped out.
  bool step(double seconds) {
    if (phase != SkatePhase.running) return false;
    final dt = seconds.clamp(0.0, 0.05);
    speed = math.min(topSpeed, startSpeed + distance / 55);
    final moved = speed * dt;
    distance += moved;

    if (airborne || _rise > 0) {
      lift += _rise * dt;
      _rise -= gravity * dt;
      if (lift <= 0) {
        lift = 0;
        _rise = 0;
      }
    }

    for (final obstacle in obstacles) {
      obstacle.x -= moved;
    }
    obstacles.removeWhere((o) => o.x + o.width < -2);

    _nextGap -= moved;
    if (_nextGap <= 0) {
      const kinds = SkateObstacleKind.values;
      obstacles.add(
        SkateObstacle(kinds[_random.nextInt(kinds.length)], fieldWidth + 2),
      );
      // Always room to land and take off again at the current speed.
      final air = 2 * jumpSpeed / gravity;
      final least = speed * (air + 0.45);
      _nextGap = least + _random.nextDouble() * least * 0.9;
    }

    if (obstacles.any(_hits)) {
      phase = SkatePhase.crashed;
      if (score > best) best = score;
      return true;
    }
    return false;
  }

  bool _hits(SkateObstacle o) {
    // A forgiving box: the board and legs, not the arms or head.
    const left = skaterX + 3.0;
    const right = skaterX + skaterWidth - 3.0;
    final bottom = lift;
    return o.x < right && o.x + o.width > left && bottom < o.height - 1;
  }
}

/// The playable strip. [height] is the whole widget, hint text included.
class SkateGame extends StatefulWidget {
  const SkateGame({
    super.key,
    this.height = 132,
    this.random,
    this.waiting = true,
  });

  /// True under an install or download bar ("…while you wait"); false when
  /// the game was opened for its own sake.
  final bool waiting;

  final double height;
  final math.Random? random;

  @override
  State<SkateGame> createState() => SkateGameState();
}

@visibleForTesting
class SkateGameState extends State<SkateGame>
    with SingleTickerProviderStateMixin {
  static const double _pixel = 3;

  late final SkateGameModel model = SkateGameModel(random: widget.random);
  late final Ticker _ticker;
  final FocusNode _focus = FocusNode(debugLabel: 'skate-game');
  Duration _last = Duration.zero;

  @override
  void initState() {
    super.initState();
    // Made here, not on first use: a game nobody played is still disposed.
    _ticker = createTicker(_tick);
  }

  void _tick(Duration elapsed) {
    final seconds = (elapsed - _last).inMicroseconds / 1e6;
    _last = elapsed;
    final crashed = model.step(seconds);
    if (crashed) {
      _ticker.stop();
      HapticFeedback.mediumImpact();
    }
    setState(() {});
  }

  void press() {
    _focus.requestFocus();
    final wasRunning = model.phase == SkatePhase.running;
    setState(model.press);
    if (!wasRunning) {
      _last = Duration.zero;
      if (!_ticker.isActive) _ticker.start();
    }
  }

  KeyEventResult _onKey(FocusNode node, KeyEvent event) {
    if (event is! KeyDownEvent) return KeyEventResult.ignored;
    final key = event.logicalKey;
    if (key == LogicalKeyboardKey.space ||
        key == LogicalKeyboardKey.arrowUp ||
        key == LogicalKeyboardKey.enter) {
      press();
      return KeyEventResult.handled;
    }
    return KeyEventResult.ignored;
  }

  @override
  void dispose() {
    _ticker.dispose();
    _focus.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final c = NgColors.of(context);
    final l = ngL;
    final caption = NgType.caption.copyWith(
      color: c.text2,
      fontFamily: 'GeistMono',
    );
    final message = switch (model.phase) {
      // A phone is tapped; a computer is clicked or uses the keyboard.
      SkatePhase.idle => switch ((widget.waiting, isDesktopOs)) {
        (true, false) => l.ng_skate_start,
        (true, true) => l.ng_skate_start_desktop,
        (false, false) => l.ng_skate_play,
        (false, true) => l.ng_skate_play_desktop,
      },
      SkatePhase.crashed =>
        isDesktopOs ? l.ng_skate_again_desktop : l.ng_skate_again,
      SkatePhase.running => null,
    };
    return Semantics(
      button: true,
      label: l.ng_skate_semantics,
      value: '${model.score}',
      onTap: press,
      child: Focus(
        focusNode: _focus,
        onKeyEvent: _onKey,
        child: GestureDetector(
          key: const ValueKey('ng-skate-game'),
          behavior: HitTestBehavior.opaque,
          onTapDown: (_) => press(),
          child: ExcludeSemantics(
            child: Container(
              height: widget.height,
              decoration: BoxDecoration(
                color: c.well,
                borderRadius: BorderRadius.circular(12),
                border: Border.all(color: c.stroke),
              ),
              clipBehavior: Clip.antiAlias,
              child: LayoutBuilder(
                builder: (context, constraints) {
                  model.fieldWidth = constraints.maxWidth / _pixel;
                  return Stack(
                    children: [
                      Positioned.fill(
                        child: CustomPaint(
                          painter: _SkatePainter(
                            model: model,
                            ink: c.text,
                            pixel: _pixel,
                            // Repaint every frame the model moved.
                            tick: model.distance,
                            lift: model.lift,
                            phase: model.phase,
                          ),
                        ),
                      ),
                      Positioned(
                        top: 8,
                        right: 12,
                        child: Text(
                          SkateGameModel.best > 0
                              ? 'HI ${_pad(SkateGameModel.best)}  ${_pad(model.score)}'
                              : _pad(model.score),
                          key: const ValueKey('ng-skate-score'),
                          style: caption,
                        ),
                      ),
                      if (message != null)
                        Positioned(
                          top: 26,
                          left: 12,
                          right: 12,
                          child: Text(
                            message,
                            key: const ValueKey('ng-skate-message'),
                            textAlign: TextAlign.center,
                            maxLines: 2,
                            overflow: TextOverflow.ellipsis,
                            style: caption.copyWith(color: c.text),
                          ),
                        ),
                    ],
                  );
                },
              ),
            ),
          ),
        ),
      ),
    );
  }

  static String _pad(int score) => score.toString().padLeft(5, '0');
}

class _SkatePainter extends CustomPainter {
  _SkatePainter({
    required this.model,
    required this.ink,
    required this.pixel,
    required this.tick,
    required this.lift,
    required this.phase,
  });

  final SkateGameModel model;
  final Color ink;
  final double pixel;
  final double tick;
  final double lift;
  final SkatePhase phase;

  @override
  void paint(Canvas canvas, Size size) {
    final paint = Paint()
      ..color = ink
      ..isAntiAlias = false;
    // The ground sits a few pixels above the bottom edge.
    final groundRow = (size.height / pixel).floor() - 5;

    void block(double col, double row, double w, double h) {
      canvas.drawRect(
        Rect.fromLTWH(
          (col * pixel).roundToDouble(),
          (row * pixel).roundToDouble(),
          w * pixel,
          h * pixel,
        ),
        paint,
      );
    }

    void sprite(List<String> rows, double col, double bottomRow) {
      final top = bottomRow - rows.length;
      for (var r = 0; r < rows.length; r++) {
        final line = rows[r];
        var start = -1;
        for (var x = 0; x <= line.length; x++) {
          final on = x < line.length && line.codeUnitAt(x) == 0x23;
          if (on && start < 0) start = x;
          if (!on && start >= 0) {
            block(col + start, top + r, (x - start).toDouble(), 1);
            start = -1;
          }
        }
      }
    }

    // Ground line, then pavement cracks that scroll with the distance.
    block(0, groundRow.toDouble(), size.width / pixel + 1, 1);
    const spacing = 23;
    final shift = tick % spacing;
    for (var x = -shift; x < size.width / pixel; x += spacing) {
      block(x.floorToDouble(), groundRow + 2, 4, 1);
      block((x + 11).floorToDouble(), groundRow + 3, 2, 1);
    }

    for (final o in model.obstacles) {
      sprite(
        skateObstacleSprites[o.kind]!,
        o.x.floorToDouble(),
        groundRow.toDouble(),
      );
    }

    final frame = switch (phase) {
      SkatePhase.crashed => _skaterDown,
      _ when lift > 0 => _skaterAir,
      SkatePhase.running => (tick ~/ 6).isEven ? _skaterRollA : _skaterRollB,
      SkatePhase.idle => _skaterRollA,
    };
    sprite(
      frame,
      SkateGameModel.skaterX.toDouble(),
      groundRow - lift.floorToDouble(),
    );
  }

  @override
  bool shouldRepaint(_SkatePainter old) =>
      old.tick != tick ||
      old.lift != lift ||
      old.phase != phase ||
      old.ink != ink;
}

/// Opens the game in a small floating window over the current screen. It
/// waits for a tap to start, and closes from its own button.
Future<void> showSkateWindow(BuildContext context) => showGeneralDialog<void>(
  context: context,
  barrierDismissible: true,
  barrierLabel: MaterialLocalizations.of(context).modalBarrierDismissLabel,
  // The screen underneath stays visible: the window is set off by its
  // shadow, not by dimming everything else.
  barrierColor: NgDepth.shade.withValues(alpha: .18),
  transitionDuration: const Duration(milliseconds: 160),
  pageBuilder: (context, _, _) => const _SkateWindow(),
  transitionBuilder: (context, animation, _, child) => FadeTransition(
    opacity: animation,
    child: ScaleTransition(
      scale: Tween<double>(begin: .96, end: 1).animate(animation),
      child: child,
    ),
  ),
);

/// From a menu: closes the menu first, so the game hovers over the screen
/// the menu was opened from (the chat), not over the menu.
Future<void> openSkateFromMenu(BuildContext context) {
  final navigator = Navigator.of(context);
  if (navigator.canPop()) navigator.pop();
  return showSkateWindow(navigator.context);
}

class _SkateWindow extends StatelessWidget {
  const _SkateWindow();

  @override
  Widget build(BuildContext context) {
    final c = NgColors.of(context);
    final radius = BorderRadius.circular(18);
    final window = Material(
      key: const ValueKey('ng-skate-window'),
      color: c.sheet,
      elevation: 24,
      shadowColor: NgDepth.shade,
      borderRadius: radius,
      child: Padding(
        padding: const EdgeInsetsDirectional.fromSTEB(16, 6, 6, 16),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            Row(
              children: [
                Expanded(
                  child: Text(
                    ngL.ng_skate,
                    style: NgType.heading.copyWith(color: c.text),
                  ),
                ),
                IconButton(
                  key: const ValueKey('ng-skate-close'),
                  tooltip: MaterialLocalizations.of(context).closeButtonTooltip,
                  icon: const Icon(Icons.close),
                  onPressed: () => Navigator.of(context).pop(),
                ),
              ],
            ),
            const Padding(
              padding: EdgeInsetsDirectional.only(end: 10),
              child: SkateGame(
                key: ValueKey('ng-skate-window-game'),
                height: 168,
                waiting: false,
              ),
            ),
          ],
        ),
      ),
    );
    // On a phone the window sits near the bottom, under the thumb; on a
    // wider screen it is centred.
    final phone = MediaQuery.sizeOf(context).shortestSide < 600;
    return SafeArea(
      child: Align(
        key: const ValueKey('ng-skate-place'),
        alignment: phone ? Alignment.bottomCenter : Alignment.center,
        child: Padding(
          padding: phone
              ? const EdgeInsets.fromLTRB(12, 16, 12, 28)
              : const EdgeInsets.all(16),
          child: ConstrainedBox(
            constraints: const BoxConstraints(maxWidth: 520),
            // A halo in the theme colour around the window. With the app's
            // glow setting off it is an outline in that colour instead.
            child: DecoratedBox(
              key: const ValueKey('ng-skate-glow'),
              decoration: BoxDecoration(
                borderRadius: radius,
                boxShadow: [
                  if (c.glow) ...[
                    BoxShadow(
                      color: c.accent.withValues(alpha: .6),
                      blurRadius: 22,
                      spreadRadius: 1,
                    ),
                    BoxShadow(
                      color: c.accent.withValues(alpha: .3),
                      blurRadius: 60,
                      spreadRadius: 6,
                    ),
                  ],
                ],
              ),
              child: DecoratedBox(
                position: DecorationPosition.foreground,
                decoration: BoxDecoration(
                  borderRadius: radius,
                  border: Border.all(
                    color: c.accent.withValues(alpha: c.glow ? .6 : .95),
                  ),
                ),
                child: window,
              ),
            ),
          ),
        ),
      ),
    );
  }
}
