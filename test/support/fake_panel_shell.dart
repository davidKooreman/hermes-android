import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:hermes_android/core/desktop/desktop_os.dart';

/// A runner's side of the shell channel for menu bar mode: it keeps the mode
/// and visibility and reports changes, as `docs/desktop-os-native.md` says.
class FakePanelShell {
  FakePanelShell({this.panelSupported = true, this.trayShows = true}) {
    _messenger.setMockMethodCallHandler(channel, _handle);
  }

  static const channel = MethodChannel('test/panel_shell');
  static const shell = DesktopShell(channel);

  static TestDefaultBinaryMessenger get _messenger =>
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;

  final bool panelSupported;
  bool trayShows;

  /// Every call but the support queries.
  final List<MethodCall> calls = [];
  String mode = 'off';
  bool visible = false;

  /// The ordinary or full window is on screen.
  bool windowShown = false;
  double height = 0;
  bool pinned = false;

  List<String> get names => [for (final call in calls) call.method];

  List<Map<Object?, Object?>> get trayItems =>
      ((calls.lastWhere((c) => c.method == 'setTray').arguments as Map)['items']
              as List)
          .cast<Map<Object?, Object?>>();

  Future<Object?> _handle(MethodCall call) async {
    switch (call.method) {
      case 'isTraySupported':
        return true;
      case 'isPanelSupported':
        return panelSupported;
    }
    calls.add(call);
    switch (call.method) {
      case 'setTray':
        return (call.arguments as Map)['enabled'] == true && trayShows;
      case 'setPanel':
        final args = call.arguments as Map;
        final next = args['mode'] as String;
        height = args['height'] as double;
        pinned = args['pinned'] as bool;
        if (next != mode) {
          if (mode == 'panel') await _setVisible(false);
          mode = next;
          windowShown = next == 'window';
        }
        return true;
      case 'showPanel':
        await _setVisible(true);
      case 'hidePanel':
        await _setVisible(false);
      case 'togglePanel':
        await _setVisible(!visible);
      case 'showWindow':
        if (mode == 'panel') {
          await _setVisible(true);
        } else {
          windowShown = true;
        }
    }
    return null;
  }

  Future<void> _setVisible(bool value) async {
    if (mode != 'panel' || visible == value) return;
    visible = value;
    await send('onPanelVisible', value);
  }

  /// The user clicks away, or presses the icon.
  Future<void> userHides() => _setVisible(false);
  Future<void> userOpens() => _setVisible(true);

  Future<void> userClosesWindow() async {
    windowShown = false;
    await send('onPanelCollapse', null);
  }

  Future<void> send(String method, Object? arguments) =>
      _messenger.handlePlatformMessage(
        channel.name,
        const StandardMethodCodec().encodeMethodCall(
          MethodCall(method, arguments),
        ),
        (_) {},
      );

  void dispose() => _messenger.setMockMethodCallHandler(channel, null);
}
