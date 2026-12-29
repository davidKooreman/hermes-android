// Menu bar mode in the app: the real chat page as a message box.
import 'dart:async';
import 'dart:convert';

import 'package:flutter/foundation.dart';
import 'package:flutter/gestures.dart' show PointerDeviceKind;
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:hermes_android/core/widgets/composer_context_status.dart';
import 'package:hermes_android/core/desktop/desktop_integration.dart';
import 'package:hermes_android/core/desktop/desktop_integration_card.dart';
import 'package:hermes_android/core/desktop/desktop_os.dart';
import 'package:hermes_android/core/desktop/desktop_panel.dart';
import 'package:hermes_android/core/services/connection_manager.dart';
import 'package:hermes_android/core/services/hermes_sign_in.dart';
import 'package:hermes_android/core/services/notification_prefs.dart';
import 'package:hermes_android/l10n/app_localizations.dart';
import 'package:hermes_android/nextgen/data/nextgen_gateway.dart';
import 'package:hermes_android/nextgen/nextgen_home.dart';
import 'package:hermes_android/nextgen/nextgen_preferences.dart';
import 'package:hermes_android/nextgen/theme/nextgen_theme.dart';
import 'package:hermes_android/nextgen/ui/brand.dart';
import 'package:hermes_android/nextgen/ui/chat_panel.dart';
import 'package:hermes_android/nextgen/ui/chat_view.dart';
import 'package:hermes_android/nextgen/ui/sessions_sidebar.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'support/fake_panel_shell.dart';

const _field = ValueKey('ng-composer-field');
final _mac = TargetPlatformVariant.only(TargetPlatform.macOS);

class _MemCredStore implements CredentialStore {
  final Map<String, String> values = {};
  @override
  String? readCached(String key) => values[key];
  @override
  Future<String?> read(String key) async => values[key];
  @override
  Future<void> write(String key, String value) async => values[key] = value;
  @override
  Future<void> delete(String key) async => values.remove(key);
}

class _Gateway extends NextGenGateway {
  _Gateway(super.connection)
    : super(
        dashboard: DashboardClient.fromConnection(
          connection,
          httpClient: MockClient(
            (req) async => http.Response(
              jsonEncode(
                req.url.path.endsWith('/api/sessions')
                    ? {
                        'sessions': [
                          {
                            'id': 'old-chat',
                            'title': 'Gum tree survey',
                            'source': 'desktop',
                            'message_count': 2,
                            'started_at': 1700000000,
                          },
                        ],
                        'total': 1,
                      }
                    : req.url.path.endsWith('/old-chat/messages')
                    ? {
                        'messages': [
                          {'id': 1, 'role': 'user', 'content': 'How many?'},
                          {
                            'id': 2,
                            'role': 'assistant',
                            'content': 'Forty-two gum trees.',
                          },
                        ],
                      }
                    : {'ok': true},
              ),
              200,
              headers: {'content-type': 'application/json'},
            ),
          ),
        ),
      );

  @override
  void start() {}

  NgConnectionState shown = const NgConnectionState(
    NgConnectionPhase.connected,
  );

  @override
  NgConnectionState get state => shown;

  void show(NgConnectionState next) {
    shown = next;
    notifyListeners();
  }

  @override
  Future<Map<String, dynamic>> call(
    String method,
    Map<String, dynamic> params, {
    Duration timeout = const Duration(seconds: 30),
  }) async => {};
}

Future<void> _frames(WidgetTester tester, {int count = 12}) async {
  for (var i = 0; i < count; i++) {
    await tester.pump(const Duration(milliseconds: 50));
  }
}

void main() {
  late FakePanelShell shell;
  late DesktopIntegration desktop;
  late SharedPreferences prefs;

  /// NextGen as the primary window runs it, sized as the runner would size
  /// it: the height Dart last asked for.
  Future<void> pump(
    WidgetTester tester, {
    bool panel = true,
    bool signedIn = true,
    Locale locale = const Locale('en'),
    double textScale = 1,
  }) async {
    SharedPreferences.setMockInitialValues({
      if (panel) DesktopOsPrefs.menuBarModeKey: true,
    });
    HermesSignInVault.resetForTesting(MemorySignInSecretStore());
    addTearDown(HermesSignInVault.resetForTesting);
    prefs = await SharedPreferences.getInstance();
    shell = FakePanelShell();
    desktop = DesktopIntegration(
      preferences: prefs,
      shell: FakePanelShell.shell,
      notifications: ValueNotifier(NotificationPrefs.defaults),
      hotkeyChannel: const MethodChannel('test/none'),
      strings: () => lookupAppLocalizations(const Locale('en')),
      platform: TargetPlatform.macOS,
    )..start();
    tester.view.devicePixelRatio = 1;
    tester.view.physicalSize = panel
        ? const Size(480, 640)
        : const Size(1280, 720);
    addTearDown(tester.view.reset);
    final manager = ConnectionManager(
      prefs,
      credentialStore: _MemCredStore(),
      nativePushSupported: false,
    );
    if (signedIn) {
      await manager.saveSingleLoginConnection(
        url: GatewayUrl.parse('https://hermes.test'),
        signInMethod: 'token',
        deploymentToken: 'fixture',
      );
    }
    await tester.pumpWidget(
      MaterialApp(
        locale: locale,
        localizationsDelegates: AppLocalizations.localizationsDelegates,
        supportedLocales: AppLocalizations.supportedLocales,
        theme: nextGenTheme(Brightness.dark, NextGenLook.instance),
        builder: (context, child) => MediaQuery(
          data: MediaQuery.of(
            context,
          ).copyWith(textScaler: TextScaler.linear(textScale)),
          child: child!,
        ),
        home: NextGenHome(
          connManager: manager,
          testGatewayFactory: _Gateway.new,
        ),
      ),
    );
    await _frames(tester);
  }

  /// The runner applying the height Dart asked for.
  Future<void> fit(WidgetTester tester) async {
    await _frames(tester, count: 3);
    tester.view.physicalSize = Size(480, shell.height);
    await _frames(tester, count: 3);
  }

  Future<void> close(WidgetTester tester) async {
    await tester.pumpWidget(const SizedBox());
    await tester.pump(const Duration(seconds: 1));
    unawaited(desktop.dispose());
    await tester.pump(const Duration(seconds: 30));
    shell.dispose();
  }

  NgChatView view(WidgetTester tester) =>
      tester.widget(find.byType(NgChatView));
  String typed(WidgetTester tester) =>
      tester.widget<TextField>(find.byKey(_field)).controller!.text;
  bool focused(WidgetTester tester) =>
      tester.widget<TextField>(find.byKey(_field)).focusNode!.hasFocus;

  testWidgets('starts as a bare message box, ready to type', (tester) async {
    await pump(tester);
    expect(find.byType(NgBrandLanding), findsNothing);
    expect(find.byType(NgSessionsSidebar), findsNothing);
    expect(find.byType(NgPanelHeader), findsOneWidget);
    expect(find.byType(AppBar), findsNothing);
    expect(find.byKey(_field), findsOneWidget);
    expect(find.byType(ComposerContextStatus), findsNothing);
    // An empty chat offers no "New chat", but always the way out.
    expect(find.byKey(const ValueKey('ng-panel-new-chat')), findsNothing);
    expect(find.byKey(const ValueKey('ng-panel-open-window')), findsOneWidget);

    await fit(tester);
    expect(shell.height, inInclusiveRange(120, 220));
    expect(tester.takeException(), isNull);

    await shell.userOpens();
    await _frames(tester);
    expect(focused(tester), isTrue);
    await close(tester);
  }, variant: _mac);

  testWidgets('grows line by line, then for suggestions, keeping the draft', (
    tester,
  ) async {
    await pump(tester);
    await shell.userOpens();
    await fit(tester);
    final oneLine = shell.height;
    await tester.enterText(find.byKey(_field), 'one\ntwo\nthree\nfour');
    await fit(tester);
    expect(shell.height, greaterThan(oneLine + 40));
    expect(shell.height, lessThan(DesktopPanelController.chatHeight));

    await tester.enterText(find.byKey(_field), '/');
    await _frames(tester);
    expect(shell.height, DesktopPanelController.chatHeight);
    expect(typed(tester), '/');
    expect(focused(tester), isTrue);

    await tester.enterText(find.byKey(_field), 'plain words');
    await fit(tester);
    expect(shell.height, oneLine);
    expect(typed(tester), 'plain words');
    expect(focused(tester), isTrue);
    await close(tester);
  }, variant: _mac);

  testWidgets('a sheet gets the room it needs', (tester) async {
    await pump(tester);
    await shell.userOpens();
    await fit(tester);
    final bare = shell.height;
    final context = tester.element(find.byKey(_field));
    unawaited(
      showModalBottomSheet<void>(
        context: context,
        builder: (_) => const SizedBox(height: 300, child: Text('sheet')),
      ),
    );
    await _frames(tester);
    expect(shell.height, DesktopPanelController.chatHeight);
    Navigator.of(tester.element(find.text('sheet'))).pop();
    await _frames(tester);
    expect(shell.height, bare);

    // Above the nested navigator too (What's new).
    unawaited(
      showDialog<void>(
        context: context,
        builder: (_) => const AlertDialog(title: Text('dialog')),
      ),
    );
    await _frames(tester);
    expect(shell.height, DesktopPanelController.chatHeight);
    await close(tester);
  }, variant: _mac);

  testWidgets('an unreachable server does not resize it with every retry', (
    tester,
  ) async {
    await pump(tester);
    await shell.userOpens();
    await fit(tester);
    final gateway = view(tester).chat.gateway as _Gateway;
    gateway.show(const NgConnectionState(NgConnectionPhase.connecting));
    await fit(tester);
    final waiting = shell.height;
    const reason =
        'ClientException with SocketException: The remote computer refused '
        'the network connection (OS Error: The remote computer refused the '
        'network connection, errno = 1225), address = 127.0.0.1, port = 18777';
    gateway.show(
      const NgConnectionState(NgConnectionPhase.reconnecting, reason: reason),
    );
    await fit(tester);
    expect(shell.height, waiting);
    expect(find.byTooltip('Reconnecting… $reason'), findsOneWidget);
    expect(tester.takeException(), isNull);
    await close(tester);
  }, variant: _mac);

  testWidgets('Escape puts it away and keeps what was typed', (tester) async {
    await pump(tester);
    await shell.userOpens();
    await _frames(tester);
    await tester.enterText(find.byKey(_field), 'half a thought');
    await tester.sendKeyEvent(LogicalKeyboardKey.escape);
    await _frames(tester);
    expect(shell.visible, isFalse);
    await shell.userOpens();
    await _frames(tester);
    expect(typed(tester), 'half a thought');
    await close(tester);
  }, variant: _mac);

  testWidgets('Keep open leaves the caret; Escape works without one', (
    tester,
  ) async {
    await pump(tester);
    await shell.userOpens();
    await _frames(tester);
    await tester.tap(
      find.byKey(const ValueKey('ng-panel-pin')),
      kind: PointerDeviceKind.mouse,
    );
    await _frames(tester);
    expect(shell.pinned, isTrue);
    expect(focused(tester), isTrue);

    // As after a click into the conversation.
    tester.widget<TextField>(find.byKey(_field)).focusNode!.unfocus();
    await _frames(tester);
    expect(focused(tester), isFalse);
    await tester.sendKeyEvent(LogicalKeyboardKey.escape);
    await _frames(tester);
    expect(shell.visible, isFalse);
    await shell.userOpens();
    await _frames(tester);
    expect(focused(tester), isTrue);
    await close(tester);
  }, variant: _mac);

  testWidgets('the full window opens on the same chat and folds back', (
    tester,
  ) async {
    await pump(tester);
    await shell.userOpens();
    await _frames(tester);
    await tester.enterText(find.byKey(_field), 'carry me over');
    final chat = view(tester).chat;
    final state = tester.state(find.byType(NgChatView));
    await tester.tap(find.byKey(const ValueKey('ng-panel-open-window')));
    tester.view.physicalSize = const Size(1280, 720);
    await _frames(tester);
    expect(shell.mode, 'window');
    expect(find.byType(NgPanelHeader), findsNothing);
    expect(find.byType(AppBar), findsOneWidget);
    expect(find.byType(NgSessionsSidebar), findsOneWidget);
    expect(view(tester).chat, same(chat));
    // Moved, not rebuilt: staged attachments live in this state.
    expect(tester.state(find.byType(NgChatView)), same(state));
    expect(typed(tester), 'carry me over');

    await shell.userClosesWindow();
    tester.view.physicalSize = const Size(480, 640);
    await _frames(tester);
    expect(find.byType(NgPanelHeader), findsOneWidget);
    expect(find.byType(NgSessionsSidebar), findsNothing);
    expect(typed(tester), 'carry me over');
    await close(tester);
  }, variant: _mac);

  testWidgets('opens empty after ten minutes, but never loses a live chat', (
    tester,
  ) async {
    await pump(tester);
    final saved = prefs.getStringList('saved_connections')!.single;
    routeNotificationToNextGen(
      (jsonDecode(saved) as Map)['id'] as String,
      'old-chat',
    );
    await _frames(tester);
    // A tapped notification brings the box up on its chat.
    expect(shell.visible, isTrue);
    expect(view(tester).chat.storedId, 'old-chat');
    expect(find.textContaining('Forty-two'), findsWidgets);
    expect(find.byType(ComposerContextStatus), findsOneWidget);
    expect(shell.height, DesktopPanelController.chatHeight);
    expect(find.byKey(const ValueKey('ng-panel-new-chat')), findsOneWidget);

    await shell.userHides();
    await tester.pump(const Duration(minutes: 9));
    await shell.userOpens();
    await _frames(tester);
    expect(view(tester).chat.storedId, 'old-chat');

    await shell.userHides();
    await tester.pump(const Duration(minutes: 11));
    await _frames(tester);
    expect(view(tester).chat.isNew, isTrue);
    expect(shell.height, lessThan(DesktopPanelController.chatHeight));
    await close(tester);
  }, variant: _mac);

  testWidgets('signed out, it opens the full window to sign in, once', (
    tester,
  ) async {
    await pump(tester, signedIn: false);
    expect(shell.mode, 'window');
    expect(shell.windowShown, isTrue);
    await shell.userClosesWindow();
    await _frames(tester);
    expect(shell.mode, 'panel');
    expect(shell.windowShown, isFalse);
    await close(tester);
  }, variant: _mac);

  for (final (name, locale, scale) in [
    ('German', const Locale('de'), 1.0),
    ('Arabic', const Locale('ar'), 1.0),
    ('large text', const Locale('en'), 2.0),
  ]) {
    testWidgets('fits in $name', (tester) async {
      await pump(tester, locale: locale, textScale: scale);
      await shell.userOpens();
      await fit(tester);
      expect(tester.takeException(), isNull);
      final box = tester.getRect(find.byKey(_field));
      expect(box.bottom, lessThanOrEqualTo(shell.height));
      expect(
        tester.getRect(find.byIcon(Icons.arrow_upward_rounded)).bottom,
        lessThanOrEqualTo(shell.height),
      );
      await close(tester);
    }, variant: _mac);
  }

  testWidgets('Settings offers it, and drops the switches it replaces', (
    tester,
  ) async {
    SharedPreferences.setMockInitialValues({});
    prefs = await SharedPreferences.getInstance();
    shell = FakePanelShell();
    desktop = DesktopIntegration(
      preferences: prefs,
      shell: FakePanelShell.shell,
      hotkeyChannel: const MethodChannel('test/none'),
      strings: () => lookupAppLocalizations(const Locale('en')),
    )..start();
    await tester.pumpWidget(
      MaterialApp(
        localizationsDelegates: AppLocalizations.localizationsDelegates,
        supportedLocales: AppLocalizations.supportedLocales,
        home: Scaffold(
          body: SingleChildScrollView(
            child: DesktopIntegrationCard(preferences: prefs),
          ),
        ),
      ),
    );
    await _frames(tester);
    const mode = Key('desktop-menu-bar-mode-switch');
    expect(
      find.descendant(
        of: find.byKey(mode),
        matching: find.text(
          debugDefaultTargetPlatformOverride == TargetPlatform.macOS
              ? 'Use Ares from the menu bar'
              : 'Use Ares from the system tray',
        ),
      ),
      findsOneWidget,
    );
    expect(find.byKey(const Key('desktop-tray-switch')), findsOneWidget);
    await tester.tap(find.byKey(mode));
    await _frames(tester);
    expect(shell.mode, 'panel');
    expect(shell.visible, isTrue);
    expect(find.byKey(const Key('desktop-tray-switch')), findsNothing);
    expect(find.byKey(const Key('desktop-close-to-tray-switch')), findsNothing);
    await close(tester);
  }, variant: TargetPlatformVariant.desktop());
}
