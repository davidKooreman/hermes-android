import 'package:flutter/widgets.dart';

/// Exposes whether the pane it wraps is currently visible.
///
/// Widgets that poll or hold active presence read this so hidden panes pause
/// their background work. Standalone hosts without a visibility wrapper see
/// `true`.
class HermesPaneVisibility extends InheritedWidget {
  const HermesPaneVisibility({
    required this.active,
    required super.child,
    super.key,
  });

  /// Whether this pane is currently active/visible.
  final bool active;

  /// True when the calling pane is active/visible.
  static bool of(BuildContext context) =>
      context
          .dependOnInheritedWidgetOfExactType<HermesPaneVisibility>()
          ?.active ??
      true;

  @override
  bool updateShouldNotify(HermesPaneVisibility oldWidget) =>
      oldWidget.active != active;
}
