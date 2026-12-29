// Menu bar mode's controller: what the runner is asked to do, and when the
// ordinary window has to come back.
import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:flutter/widgets.dart'
    show AppLifecycleState, LayoutBuilder, Locale, Size, SizedBox;
import 'package:flutter_test/flutter_test.dart';
import 'package:hermes_android/core/desktop/desktop_integration.dart';
import 'package:hermes_android/core/desktop/desktop_os.dart';
import 'package:hermes_android/core/desktop/desktop_panel.dart';
import 'package:hermes_android/core/desktop/tray_controller.dart';
import 'package:hermes_android/core/services/notification_prefs.dart';
import 'package:hermes_android/l10n/app_localizations.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'support/fake_panel_shell.dart';

const _on = <String, Object>{DesktopOsPrefs.menuBarModeKey: true};

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  late FakePanelShell shell;
  late DesktopOsPrefs prefs;

  Future<DesktopPanelController> controller({
    Map<String, Object> saved = const {},
    bool supported = true,
    Duration grace = const Duration(seconds: 10),
    Future<void> Function()? settle,
  }) async {
    SharedPreferences.setMockInitialValues(saved);
    prefs = DesktopOsPrefs(await SharedPreferences.getInstance());
    shell = FakePanelShell(panelSupported: supported);
    addTearDown(shell.dispose);
    final panel = DesktopPanelController(
      prefs: prefs,
      channel: FakePanelShell.channel,
      trayGrace: grace,
      settle: settle ?? () async {},
    );
    addTearDown(panel.dispose);
    // The integration's tray controller owns the channel handler.
    FakePanelShell.channel.setMethodCallHandler((call) async {
      panel.handleCall(call);
      return null;
    });
    addTearDown(() => FakePanelShell.channel.setMethodCallHandler(null));
    panel.start();
    await pumpEventQueue();
    return panel;
  }

  test('is off by default and leaves the window alone', () async {
    final panel = await controller();
    expect(panel.mode, DesktopPanelMode.off);
    expect(panel.hidden, isFalse);
    expect(shell.calls, isEmpty);
  });

  test('a saved choice starts folded away, showing nothing', () async {
    final panel = await controller(saved: _on);
    expect(panel.isPanel, isTrue);
    expect(panel.hidden, isTrue);
    expect(shell.names, ['setPanel']);
    expect(shell.mode, 'panel');
    expect(shell.windowShown, isFalse);
  });

  test('turning it on folds the window and shows where it went', () async {
    final panel = await controller();
    await prefs.setMenuBarMode(true);
    await pumpEventQueue();
    expect(shell.names, ['setPanel', 'showPanel']);
    expect(panel.visible, isTrue);

    await prefs.setMenuBarMode(false);
    await pumpEventQueue();
    expect(shell.names.skip(2), ['setPanel', 'showWindow']);
    expect(shell.mode, 'off');
    expect(shell.windowShown, isTrue);
    expect(panel.mode, DesktopPanelMode.off);
  });

  test('a runner without the panel keeps the ordinary window', () async {
    final panel = await controller(saved: _on, supported: false);
    expect(panel.supported.value, isFalse);
    expect(panel.mode, DesktopPanelMode.off);
    expect(shell.windowShown, isTrue);
    // Not the user's choice to undo.
    expect(prefs.menuBarMode, isTrue);
  });

  test('the full window opens, and closing it folds back', () async {
    final panel = await controller(saved: _on);
    await panel.show();
    await panel.openWindow();
    await pumpEventQueue();
    expect(panel.mode, DesktopPanelMode.window);
    expect(panel.visible, isFalse);
    expect(panel.hidden, isFalse, reason: 'the full window is in sight');
    expect(shell.windowShown, isTrue);

    await shell.userClosesWindow();
    await pumpEventQueue();
    expect(panel.isPanel, isTrue);
    expect(panel.hidden, isTrue);
    expect(shell.mode, 'panel');
  });

  test('the box fits its composer, and grows for a conversation', () async {
    final panel = await controller(saved: _on);
    panel.layOut(compose: 151.3);
    await pumpEventQueue();
    expect(shell.height, 152);

    panel.setCovered('sheet', true);
    await pumpEventQueue();
    expect(shell.height, DesktopPanelController.chatHeight);
    panel.setCovered('dialog', true);
    panel.setCovered('sheet', false);
    expect(panel.covered, isTrue);
    panel.setCovered('dialog', false);
    await pumpEventQueue();
    expect(shell.height, 152);

    panel.layOut(compose: null);
    await pumpEventQueue();
    expect(shell.height, DesktopPanelController.chatHeight);
    // Swapped for a new chat while closed: opens at the box's own height.
    panel.expectCompose();
    await pumpEventQueue();
    expect(shell.height, 152);

    panel.layOut(compose: 4000);
    await pumpEventQueue();
    expect(shell.height, DesktopPanelController.chatHeight);
  });

  testWidgets('a closed box draws the size it was just given', (tester) async {
    // macOS holds the app until that frame arrives, and a hidden app is asked
    // for none.
    addTearDown(tester.view.reset);
    tester.view.devicePixelRatio = 1;
    tester.view.physicalSize = const Size(480, 640);
    final panel = (await tester.runAsync(() => controller(saved: _on)))!;
    Size? drawn;
    await tester.pumpWidget(
      LayoutBuilder(
        builder: (_, constraints) {
          drawn = constraints.biggest;
          return const SizedBox();
        },
      ),
    );
    final binding = tester.binding;
    binding.handleAppLifecycleStateChanged(AppLifecycleState.inactive);
    binding.handleAppLifecycleStateChanged(AppLifecycleState.hidden);
    addTearDown(() {
      binding.handleAppLifecycleStateChanged(AppLifecycleState.inactive);
      binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
    });
    expect(panel.hidden, isTrue);
    expect(binding.framesEnabled, isFalse);

    tester.view.physicalSize = const Size(480, 208);
    expect(drawn, const Size(480, 208));
  });

  test('an open box waits for the display clock before each resize', () async {
    final settling = <Completer<void>>[];
    final panel = await controller(
      saved: _on,
      settle: () {
        settling.add(Completer<void>());
        return settling.last.future;
      },
    );
    // Closed: nothing to wait for.
    panel.layOut(compose: 160);
    await pumpEventQueue();
    expect(shell.height, 160);
    await shell.userOpens();
    expect(settling, isEmpty);

    panel.layOut(compose: null);
    await pumpEventQueue();
    expect(settling, hasLength(1));
    expect(shell.height, 160);
    // What it needs by then is what it gets, once.
    panel.layOut(compose: 208);
    settling.single.complete();
    await pumpEventQueue();
    expect(shell.height, 208);
    expect(settling, hasLength(1));

    // Not a resize.
    panel.setPinned(true);
    await pumpEventQueue();
    expect(shell.pinned, isTrue);
    expect(settling, hasLength(1));
  });

  testWidgets('the display clock counts only once frames are drawn again', (
    tester,
  ) async {
    await tester.pumpWidget(const SizedBox());
    final binding = tester.binding;
    binding.handleAppLifecycleStateChanged(AppLifecycleState.inactive);
    binding.handleAppLifecycleStateChanged(AppLifecycleState.hidden);
    var settled = false;
    unawaited(settleDisplayClock().then((_) => settled = true));
    await tester.pump(const Duration(milliseconds: 50));
    expect(settled, isFalse);

    binding.handleAppLifecycleStateChanged(AppLifecycleState.inactive);
    binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
    await tester.pump(const Duration(milliseconds: 16));
    await tester.pump(const Duration(milliseconds: 16));
    expect(settled, isFalse);
    await tester.pump(const Duration(milliseconds: 16));
    await tester.pump(const Duration(milliseconds: 16));
    expect(settled, isTrue);
    await tester.pump(const Duration(seconds: 1));
  }, variant: TargetPlatformVariant.only(TargetPlatform.macOS));

  test('keeping it open lasts until it is closed', () async {
    final panel = await controller(saved: _on);
    await panel.show();
    panel.setPinned(true);
    await pumpEventQueue();
    expect(shell.pinned, isTrue);
    await panel.hide();
    await pumpEventQueue();
    expect(panel.pinned, isFalse);
    expect(shell.pinned, isFalse);
  });

  test('without an icon the ordinary window comes back', () async {
    final panel = await controller(
      saved: _on,
      grace: const Duration(milliseconds: 20),
    );
    panel.onTray(shown: false);
    // A tray that turns up in time changes nothing.
    panel.onTray(shown: true);
    await Future<void>.delayed(const Duration(milliseconds: 40));
    expect(panel.isPanel, isTrue);

    panel.onTray(shown: false);
    await Future<void>.delayed(const Duration(milliseconds: 40));
    await pumpEventQueue();
    expect(panel.mode, DesktopPanelMode.off);
    expect(shell.windowShown, isTrue);
    expect(prefs.menuBarMode, isTrue);
  });

  group('in the desktop integration', () {
    Future<DesktopIntegration> integration(Map<String, Object> saved) async {
      SharedPreferences.setMockInitialValues(saved);
      final store = await SharedPreferences.getInstance();
      prefs = DesktopOsPrefs(store);
      shell = FakePanelShell();
      addTearDown(shell.dispose);
      const hotkey = MethodChannel('test/panel_hotkey');
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
          .setMockMethodCallHandler(
            hotkey,
            (call) async => switch (call.method) {
              'isSupported' => true,
              'register' => 'registered',
              _ => null,
            },
          );
      final desktop = DesktopIntegration(
        preferences: store,
        shell: FakePanelShell.shell,
        notifications: ValueNotifier(NotificationPrefs.defaults),
        hotkeyChannel: hotkey,
        onNewChat: () {},
        quickEntrySpawn: () => throw StateError('no quick-entry window'),
        strings: () => lookupAppLocalizations(const Locale('en')),
        platform: TargetPlatform.macOS,
      )..start();
      addTearDown(desktop.dispose);
      await pumpEventQueue();
      return desktop;
    }

    test('brings the icon with it, and a menu that fits', () async {
      final desktop = await integration(_on);
      expect(prefs.trayEnabled, isTrue);
      expect(prefs.traySetting, isFalse);
      expect(desktop.tray.status.value, TrayStatus.shown);
      expect(shell.trayItems.map((i) => i['label']), [
        'New chat',
        'Open full window',
        'Pause notifications',
        'Quit Ares',
      ]);
    });

    test('the menu follows the switch', () async {
      final desktop = await integration({DesktopOsPrefs.trayKey: true});
      expect(shell.trayItems.first['label'], 'Open Ares');
      await prefs.setMenuBarMode(true);
      await pumpEventQueue();
      expect(shell.trayItems[1]['label'], 'Open full window');
      await prefs.setMenuBarMode(false);
      await pumpEventQueue();
      expect(shell.trayItems.first['label'], 'Open Ares');
      expect(desktop.tray.status.value, TrayStatus.shown);
    });

    test('quick entry and its shortcut use the box', () async {
      final desktop = await integration({
        ..._on,
        DesktopOsPrefs.hotkeyEnabledKey: true,
      });
      expect(await desktop.openQuickEntry(), isTrue);
      await pumpEventQueue();
      expect(desktop.panel.visible, isTrue);
      await TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
          .handlePlatformMessage(
            'test/panel_hotkey',
            const StandardMethodCodec().encodeMethodCall(
              const MethodCall('onHotKey'),
            ),
            (_) {},
          );
      await pumpEventQueue();
      expect(desktop.panel.visible, isFalse);
    });

    test('Open full window opens it; New chat opens the box', () async {
      final desktop = await integration(_on);
      desktop.handleTrayAction(TrayAction.newChat);
      await pumpEventQueue();
      expect(desktop.panel.visible, isTrue);
      desktop.handleTrayAction(TrayAction.open);
      await pumpEventQueue();
      expect(shell.mode, 'window');
    });
  });
}
