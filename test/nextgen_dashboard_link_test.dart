import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:hermes_android/core/services/connection_manager.dart';
import 'package:hermes_android/l10n/app_localizations.dart';
import 'package:hermes_android/nextgen/data/nextgen_gateway.dart';
import 'package:hermes_android/nextgen/nextgen_preferences.dart';
import 'package:hermes_android/nextgen/theme/nextgen_theme.dart';
import 'package:hermes_android/nextgen/ui/more_page.dart';
import 'package:hermes_android/nextgen/ui/nextgen_scope.dart';
import 'package:shared_preferences/shared_preferences.dart';

void main() {
  testWidgets('More opens the authenticated dashboard origin', (tester) async {
    SharedPreferences.setMockInitialValues({});
    tester.view.devicePixelRatio = 1;
    tester.view.physicalSize = const Size(480, 1000);
    addTearDown(tester.view.reset);
    final prefs = await SharedPreferences.getInstance();
    final connection = SavedConnection(
      id: 'c1',
      label: 'Home',
      host: 'gateway.example',
      port: 443,
      apiKey: '',
      useHttps: true,
      desktopGatewayUrl: 'https://gateway.example/hermes',
      dashboardPrefix: '/hermes',
      dashboardProxied: true,
      singleLogin: true,
      signInMethod: 'none',
    );
    final gateway = NextGenGateway(connection);
    String? opened;
    await tester.pumpWidget(
      MaterialApp(
        localizationsDelegates: AppLocalizations.localizationsDelegates,
        supportedLocales: AppLocalizations.supportedLocales,
        theme: nextGenTheme(Brightness.dark, NextGenLook.instance),
        home: NgScope(
          connManager: ConnectionManager(prefs),
          gateway: gateway,
          connections: [connection],
          switchTo: (_) async {},
          addGateway: () async {},
          signOut: (_) async {},
          reload: () async {},
          signInAgain: () async {},
          child: NgMorePage(
            onOpenSession: (_) {},
            onOpenDashboard: (url) async => opened = url,
          ),
        ),
      ),
    );
    final row = find.byKey(const Key('ng-more-open-dashboard'));
    await tester.fling(
      find.byType(ListView).last,
      const Offset(0, -5000),
      5000,
    );
    await tester.pumpAndSettle();
    await tester.tap(row);
    await tester.pump();
    expect(opened, gateway.dashboard.baseUrl);
    expect(opened, contains('/hermes'));
    await tester.pumpWidget(const SizedBox());
    gateway.dispose();
  });
}
