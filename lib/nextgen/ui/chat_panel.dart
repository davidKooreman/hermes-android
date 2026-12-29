// Menu bar mode's chrome: the slim header over the message box, and the
// measurement that lets the window fit it.
import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';

import '../../core/desktop/desktop_panel.dart';
import '../nextgen_l10n.dart';
import '../theme/nextgen_theme.dart';

/// Replaces the chat's app bar while Ares is the message box. The full
/// window is always one press away, so the mode can never be a dead end.
class NgPanelHeader extends StatelessWidget implements PreferredSizeWidget {
  const NgPanelHeader({
    super.key,
    required this.panel,
    required this.title,
    this.onNewChat,
  });

  static const double height = 40;

  final DesktopPanelController panel;
  final String title;

  /// Null while the box already holds an empty new chat.
  final VoidCallback? onNewChat;

  @override
  Size get preferredSize => const Size.fromHeight(height);

  @override
  Widget build(BuildContext context) {
    final c = NgColors.of(context);
    Widget button({
      required Key key,
      required String label,
      required IconData icon,
      required VoidCallback onPressed,
      bool? selected,
    }) => IconButton(
      key: key,
      tooltip: label,
      isSelected: selected,
      iconSize: 18,
      visualDensity: VisualDensity.compact,
      style: IconButton.styleFrom(
        foregroundColor: selected == true ? c.accentText : c.text2,
        minimumSize: const Size.square(32),
        padding: const EdgeInsets.all(6),
        tapTargetSize: MaterialTapTargetSize.shrinkWrap,
      ),
      icon: Icon(icon),
      onPressed: onPressed,
    );
    // A click here (Keep open, or beside it) leaves the caret in the message.
    return TextFieldTapRegion(
      child: Material(
        key: const ValueKey('ng-panel-header'),
        color: c.background,
        child: SizedBox(
          height: height,
          child: Padding(
            padding: const EdgeInsetsDirectional.only(start: 18, end: 10),
            child: Row(
              children: [
                Expanded(
                  child: Text(
                    title,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: NgType.label.copyWith(color: c.text2),
                  ),
                ),
                if (onNewChat != null)
                  button(
                    key: const ValueKey('ng-panel-new-chat'),
                    label: ngL.ng_new_chat,
                    icon: Icons.edit_square,
                    onPressed: onNewChat!,
                  ),
                button(
                  key: const ValueKey('ng-panel-pin'),
                  label: ngL.desktop_panel_keep_open,
                  icon: panel.pinned ? Icons.push_pin : Icons.push_pin_outlined,
                  selected: panel.pinned,
                  onPressed: () => panel.setPinned(!panel.pinned),
                ),
                button(
                  key: const ValueKey('ng-panel-open-window'),
                  label: ngL.desktop_panel_open_window,
                  icon: Icons.open_in_full,
                  onPressed: panel.openWindow,
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}

/// Reports its child's laid-out height after the frame, when it changed.
class NgReportHeight extends SingleChildRenderObjectWidget {
  const NgReportHeight({super.key, required this.onHeight, super.child});

  final ValueChanged<double> onHeight;

  @override
  RenderObject createRenderObject(BuildContext context) =>
      _RenderReportHeight(onHeight);

  @override
  void updateRenderObject(
    BuildContext context,
    covariant RenderObject renderObject,
  ) => (renderObject as _RenderReportHeight).onHeight = onHeight;
}

class _RenderReportHeight extends RenderProxyBox {
  _RenderReportHeight(this.onHeight);

  ValueChanged<double> onHeight;
  double? _reported;

  @override
  void performLayout() {
    super.performLayout();
    final height = size.height;
    if (height == _reported) return;
    _reported = height;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (attached && _reported == height) onHeight(height);
    });
  }
}
