import 'dart:io';
import 'dart:ui' as ui;

import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:hermes_android/core/services/connection_manager.dart';
import 'package:hermes_android/core/services/ws_client.dart';
import 'package:hermes_android/l10n/app_localizations.dart';
import 'package:hermes_android/nextgen/data/nextgen_gateway.dart';
import 'package:hermes_android/nextgen/nextgen_preferences.dart';
import 'package:hermes_android/nextgen/theme/nextgen_theme.dart';
import 'package:hermes_android/nextgen/ui/nextgen_scope.dart';
import 'package:hermes_android/nextgen/ui/settings_page.dart';
import 'package:shared_preferences/shared_preferences.dart';

class _Gateway extends NextGenGateway {
  _Gateway(super.connection);
  @override
  Future<Map<String, dynamic>> call(
    String method,
    Map<String, dynamic> params, {
    Duration timeout = const Duration(seconds: 30),
  }) async => {};
  @override
  Future<WsClient> connected({
    Duration timeout = const Duration(seconds: 20),
  }) async => throw StateError('not connected');
}

SavedConnection _remote() => SavedConnection(
  id: 'c1',
  label: 'Home',
  host: '10.0.0.5',
  port: 9119,
  apiKey: 'k',
  desktopGatewayUrl: 'http://10.0.0.5:9119',
  singleLogin: true,
  signInMethod: 'none',
);

Future<void> _frames(WidgetTester tester, int n) async {
  for (var i = 0; i < n; i++) {
    await tester.pump(const Duration(milliseconds: 50));
  }
}

void main() {
  setUp(() {
    SharedPreferences.setMockInitialValues(<String, Object>{});
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(
          const MethodChannel('flutter_tts'),
          (_) async => <Object>[],
        );
  });

  testWidgets('Notifications: one consolidated page, every row left-aligned', (
    tester,
  ) async {
    await tester.binding.setSurfaceSize(const Size(412, 2200));
    addTearDown(() => tester.binding.setSurfaceSize(null));
    final gateway = _Gateway(_remote());
    addTearDown(gateway.dispose);
    final prefs = await SharedPreferences.getInstance();
    await tester.pumpWidget(
      RepaintBoundary(
        key: const ValueKey('capture'),
        child: MaterialApp(
          locale: const Locale('en'),
          localizationsDelegates: AppLocalizations.localizationsDelegates,
          supportedLocales: AppLocalizations.supportedLocales,
          theme: nextGenTheme(Brightness.dark, NextGenLook.instance),
          home: NgScope(
            connManager: ConnectionManager(prefs),
            gateway: gateway,
            connections: [gateway.connection],
            switchTo: (_) async {},
            addGateway: () async {},
            signOut: (_) async {},
            reload: () async {},
            signInAgain: () async {},
            child: const NgSettingsPage(),
          ),
        ),
      ),
    );
    await _frames(tester, 4);
    final row = find.byKey(const ValueKey('settings-category-notifications'));
    await tester.ensureVisible(row);
    await _frames(tester, 6);
    await tester.tap(row);
    await _frames(tester, 20);

    // No Classic duplicates: its master switch, per-kind toggles, test and
    // recent rows, and the UnifiedPush hints panel are all gone.
    for (final key in [
      'notifications-test',
      'classic-recent-notifications',
      'notifications-turnDone',
      'notifications-approval',
      'notifications-credits',
    ]) {
      expect(find.byKey(ValueKey(key)), findsNothing, reason: key);
    }
    expect(find.byKey(const ValueKey('ng-notify-enabled')), findsOneWidget);
    expect(
      find.byKey(const ValueKey('ng-recent-notifications')),
      findsOneWidget,
    );
    expect(find.byKey(const ValueKey('completion-sound')), findsOneWidget);
    expect(find.byKey(const ValueKey('share-chat-activity')), findsOneWidget);
    expect(find.byKey(const ValueKey('ng-keep-running')), findsNothing);
    expect(
      find.byKey(const ValueKey('ng-mobile-connector-card')),
      findsOneWidget,
    );

    // Alignment: every row title's left edge, and the connector card title.
    double left(Finder f) => tester.getTopLeft(f).dx;
    final titles = <String, double>{};
    for (final key in [
      'ng-notify-enabled',
      'ng-notify-replies',
      'ng-notify-requests',
      'ng-notify-jobs',
      'completion-sound',
      'mute-app-sounds',
      'ng-send-test-notification',
      'ng-recent-notifications',
      'share-chat-activity',
    ]) {
      final title = find
          .descendant(
            of: find.byKey(ValueKey(key)),
            matching: find.byType(Text),
          )
          .first;
      titles[key] = left(title);
    }
    titles['connector-title'] = left(find.text('Hermes Mobile connector'));
    final x0 = titles.values.first;
    for (final entry in titles.entries) {
      expect(
        entry.value,
        closeTo(x0, 0.5),
        reason: '${entry.key} at ${entry.value}, expected $x0',
      );
    }

    final root = Platform.environment['ARES_NOTIFY_PREVIEW'];
    if (root != null && root.isNotEmpty) {
      await tester.runAsync(() async {
        final boundary = tester.renderObject<RenderRepaintBoundary>(
          find.byKey(const ValueKey('capture')),
        );
        final image = await boundary.toImage(pixelRatio: 2);
        final bytes = await image.toByteData(format: ui.ImageByteFormat.png);
        final file = await File(
          '$root/notifications.png',
        ).create(recursive: true);
        file.writeAsBytesSync(bytes!.buffer.asUint8List());
      });
    }
    expect(tester.takeException(), isNull);
    await tester.pumpWidget(const SizedBox.shrink());
  });
}
