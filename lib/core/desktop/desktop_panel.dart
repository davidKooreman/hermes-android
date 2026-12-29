/// Menu bar mode: the primary window as a small message box anchored to the
/// tray / menu-bar icon (`docs/desktop-os-native.md`, "Menu bar mode").
///
/// Dart owns the mode and the height; the runner owns placement, chrome,
/// visibility and the icon click. The box is the real chat on the real
/// connection, so what is typed there is sent, unlike quick entry.
library;

import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:flutter/widgets.dart'
    show WidgetsBinding, WidgetsBindingObserver;

import 'desktop_os.dart';

/// Builds and draws now when the window is hidden. The framework stops
/// asking for frames then, so a start in the menu bar would never get past
/// its first screen (and never add the icon), and a chat swapped while the
/// box is closed would flash the old one when it opens.
void drawWhileHidden() {
  final binding = WidgetsBinding.instance;
  if (!binding.framesEnabled) binding.scheduleWarmUpFrame();
}

/// Waits until the display clock is running, before a visible window changes
/// size. macOS holds the app until Flutter draws the new size, and an idle
/// Flutter stops its clock, which cannot start again inside that wait: the
/// resize then freezes Ares for a second. The first frame after a pause does
/// not need the clock; the ones after it do, so they prove that it runs.
Future<void> settleDisplayClock() async {
  if (defaultTargetPlatform != TargetPlatform.macOS) return;
  final binding = WidgetsBinding.instance;
  for (var drawn = 0, tries = 0; drawn < 3 && tries < 20; tries++) {
    if (binding.framesEnabled) {
      drawn++;
      await binding.endOfFrame.timeout(
        const Duration(milliseconds: 100),
        onTimeout: () {},
      );
    } else {
      // Opening: the box is shown just before the app hears it is visible.
      await Future<void>.delayed(const Duration(milliseconds: 16));
    }
  }
  // Keeps it running until the resize asks for its own frame.
  binding.scheduleFrame();
}

enum DesktopPanelMode {
  /// The ordinary window.
  off,

  /// The message box beside the icon.
  panel,

  /// Menu bar mode is on, with the full window open for now.
  window,
}

class DesktopPanelController extends ChangeNotifier
    with WidgetsBindingObserver {
  DesktopPanelController({
    required this._prefs,
    this._channel = DesktopOsChannels.shell,
    this.trayGrace = const Duration(seconds: 10),
    this._settle = settleDisplayClock,
  }) : _mode = _prefs.menuBarMode
           ? DesktopPanelMode.panel
           : DesktopPanelMode.off;

  static const double width = 480;

  /// Room for a conversation, or for a sheet or list over the message box.
  static const double chatHeight = 640;

  /// Used until the message box has been laid out once.
  static const double _firstComposeHeight = 168;
  static const double _minHeight = 96;

  final DesktopOsPrefs _prefs;
  final MethodChannel _channel;
  final Future<void> Function() _settle;

  /// How long the icon may be missing (a tray that starts after Ares) before
  /// the ordinary window comes back.
  final Duration trayGrace;

  /// Whether this runner has the panel: null until it answers.
  final ValueNotifier<bool?> supported = ValueNotifier(null);

  DesktopPanelMode _mode;
  bool _visible = false;
  bool _pinned = false;
  final Set<Object> _covers = {};
  bool _composeOnly = false;
  double _composeHeight = _firstComposeHeight;
  double? _sentHeight;
  bool _started = false;
  bool _disposed = false;
  Timer? _trayTimer;
  Future<void> _queue = Future<void>.value();

  DesktopPanelMode get mode => _mode;

  /// The window is the message box (shown or hidden).
  bool get isPanel => _mode == DesktopPanelMode.panel;

  /// Menu bar mode is on, whichever window is open.
  bool get isOn => _mode != DesktopPanelMode.off;

  /// The box is on screen. Meaningful only while [isPanel].
  bool get visible => _visible;

  /// Ares cannot be seen because the box is closed. The app lifecycle does
  /// not say so: with a menu-bar icon macOS keeps reporting a visible app.
  bool get hidden => isPanel && !_visible;

  bool get pinned => _pinned;

  /// Something above the chat page (a dialog, a sheet, What's new) needs the
  /// full height.
  bool get covered => _covers.isNotEmpty;

  @visibleForTesting
  double get height => _composeOnly && !covered ? _composeHeight : chatHeight;

  void start() {
    if (_started || _disposed) return;
    _started = true;
    desktopOsPrefsChanges.addListener(_onPrefs);
    WidgetsBinding.instance.addObserver(this);
    unawaited(_begin());
  }

  Future<void> _begin() async {
    final answer = await _invoke<bool>('isPanelSupported') == true;
    if (_disposed) return;
    supported.value = answer;
    if (!isOn) return;
    if (!answer || !await _sync()) await _leave();
  }

  /// The runner sizes the closed box ahead of its next opening, and macOS
  /// holds the app until a frame of the new size arrives. A hidden app draws
  /// none by itself, which would otherwise cost a second.
  @override
  void didChangeMetrics() {
    if (!_disposed && hidden) drawWhileHidden();
  }

  void _onPrefs() {
    if (_disposed) return;
    if (_prefs.menuBarMode && !isOn) {
      if (supported.value == true) unawaited(_enter());
    } else if (!_prefs.menuBarMode && isOn) {
      unawaited(_leave());
    }
  }

  /// The setting was turned on: fold the window into the box and show it by
  /// the icon, so it is clear where Ares went.
  Future<void> _enter() async {
    _setMode(DesktopPanelMode.panel);
    if (await _sync()) {
      await show();
    } else {
      await _leave();
    }
  }

  /// Back to the ordinary window. The saved choice is left alone, so a
  /// missing tray does not turn the setting off.
  Future<void> _leave() async {
    _trayTimer?.cancel();
    _trayTimer = null;
    if (!isOn) return;
    _setMode(DesktopPanelMode.off);
    await _sync();
    await _invoke<void>('showWindow');
  }

  void _setMode(DesktopPanelMode mode) {
    if (_mode == mode) return;
    _mode = mode;
    if (mode != DesktopPanelMode.panel) {
      _visible = false;
      _pinned = false;
    }
    notifyListeners();
  }

  Future<void> show() => _ordered('showPanel');
  Future<void> hide() => _ordered('hidePanel');
  Future<void> toggle() => _ordered('togglePanel');

  /// Opens the full window. Closing it folds back into the box.
  Future<void> openWindow() async {
    if (_disposed || !isPanel) return;
    _setMode(DesktopPanelMode.window);
    if (!await _sync()) await _invoke<void>('showWindow');
  }

  void setPinned(bool value) {
    if (_disposed || !isPanel || _pinned == value) return;
    _pinned = value;
    notifyListeners();
    unawaited(_sync());
  }

  /// The chat's layout: [compose] is the height of the bare message box, or
  /// null while there is a conversation (or anything else) to show.
  void layOut({required double? compose}) {
    final only = compose != null;
    final next = compose == null
        ? _composeHeight
        : compose.clamp(_minHeight, chatHeight).ceilToDouble();
    if (_disposed || (only == _composeOnly && next == _composeHeight)) return;
    _composeOnly = only;
    _composeHeight = next;
    if (isPanel) unawaited(_sync());
  }

  /// A new chat replaced the conversation while nothing is being laid out
  /// (the box is closed): open at the box's last height, not the chat's.
  void expectCompose() {
    if (_disposed || _composeOnly) return;
    _composeOnly = true;
    if (isPanel) unawaited(_sync());
  }

  /// [by] is the page reporting: the app root and the chat page each have
  /// their own navigator, and both can be covered at once.
  void setCovered(Object by, bool value) {
    if (_disposed) return;
    final before = covered;
    value ? _covers.add(by) : _covers.remove(by);
    if (covered == before) return;
    if (isPanel) unawaited(_sync());
    notifyListeners();
  }

  /// The icon is shown, or is not. Without it the box cannot be reached, so
  /// after a grace period the ordinary window comes back for this session.
  void onTray({required bool shown}) {
    if (_disposed) return;
    if (shown || !isOn) {
      _trayTimer?.cancel();
      _trayTimer = null;
      return;
    }
    _trayTimer ??= Timer(trayGrace, () {
      _trayTimer = null;
      if (!_disposed) unawaited(_leave());
    });
  }

  /// Panel events on the shared shell channel; false for anything else.
  bool handleCall(MethodCall call) {
    if (_disposed) return false;
    switch (call.method) {
      case 'onPanelVisible':
        final shown = call.arguments == true;
        if (isPanel && shown != _visible) {
          _visible = shown;
          // Keeping it open lasts until it is closed.
          if (!shown && _pinned) {
            _pinned = false;
            unawaited(_sync());
          }
          notifyListeners();
        }
        return true;
      case 'onPanelCollapse':
        if (_mode == DesktopPanelMode.window) {
          _setMode(DesktopPanelMode.panel);
          unawaited(_sync());
        }
        return true;
    }
    return false;
  }

  /// Sends the current state. Calls run in order and each reads the state
  /// when it runs, so the last change wins.
  Future<bool> _sync() {
    final result = _queue.then((_) async {
      if (isPanel && _visible && height != _sentHeight) await _settle();
      if (_disposed) return false;
      _sentHeight = height;
      return await _invoke<bool>('setPanel', {
            'mode': _mode.name,
            'width': width,
            'height': height,
            'pinned': _pinned,
          }) ==
          true;
    });
    _queue = result.then((_) {});
    return result;
  }

  Future<void> _ordered(String method) => _queue = _queue.then((_) async {
    if (!_disposed && isOn) await _invoke<void>(method);
  });

  Future<T?> _invoke<T>(String method, [Object? arguments]) async {
    try {
      return await _channel.invokeMethod<T>(method, arguments);
    } on MissingPluginException {
      return null;
    } on PlatformException {
      return null;
    }
  }

  @override
  void dispose() {
    if (_disposed) return;
    _disposed = true;
    _trayTimer?.cancel();
    if (_started) {
      desktopOsPrefsChanges.removeListener(_onPrefs);
      WidgetsBinding.instance.removeObserver(this);
    }
    super.dispose();
  }
}
