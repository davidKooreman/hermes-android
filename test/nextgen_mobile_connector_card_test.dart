import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:hermes_android/core/services/connection_manager.dart';
import 'package:hermes_android/core/services/connector_push.dart';
import 'package:hermes_android/l10n/app_localizations.dart';
import 'package:hermes_android/nextgen/nextgen_preferences.dart';
import 'package:hermes_android/nextgen/theme/nextgen_theme.dart';
import 'package:hermes_android/nextgen/ui/mobile_connector_card.dart';
import 'package:hermes_android/nextgen/ui/widgets.dart';
import 'package:http/http.dart' as http;

/// Scripted dashboard over the real authenticated request path (apiRequest):
/// the connector's `GET /pair` and the relay's `GET /status`.
class _Dashboard extends DashboardClient {
  _Dashboard({this.connectorStatus = 200, this.relay})
    : super(host: 'example.test', useHttps: true, proxied: true);
  final int connectorStatus;

  /// null = the relay plugin is not installed (404).
  final Map<String, Object?>? relay;
  final requests = <String>[];

  @override
  Future<http.Response> apiRequest(
    String method,
    String endpoint, {
    Object? body,
    Map<String, String>? queryParameters,
    Duration timeout = const Duration(seconds: 30),
    bool retried = false,
    bool Function()? maySend,
  }) async {
    requests.add('$method $endpoint ${queryParameters ?? {}}');
    if (endpoint == 'plugins/hermes-mobile-app-connector/pair') {
      return http.Response(
        connectorStatus == 200 ? jsonEncode({'paired': false}) : '',
        connectorStatus,
      );
    }
    if (endpoint == 'plugins/ares-push-relay/status') {
      return relay == null
          ? http.Response('', 404)
          : http.Response(jsonEncode(relay), 200);
    }
    return http.Response('', 404);
  }
}

/// Local pairing state without a native channel.
class _Push extends ConnectorPush {
  _Push(ConnectorPushState initial) : super.forTest() {
    state.value = initial;
  }
  int pairs = 0;

  @override
  Future<ConnectorPushState> refresh() async => state.value;

  @override
  Future<ConnectorPushState> pair({
    required DashboardClient dashboard,
    required String connectionId,
    String? profile,
    Duration endpointTimeout = const Duration(seconds: 25),
  }) async {
    pairs++;
    state.value = ConnectorPushState(
      paired: true,
      connectionId: connectionId,
      endpoint: 'https://up.example/ep',
      p256dh: 'P',
      auth: 'A',
      received: 3,
      shown: 2,
    );
    return state.value;
  }
}

const _running = {'relay_running': true, 'relay_url': 'http://127.0.0.1:8651'};

Future<_Dashboard> _pump(
  WidgetTester tester, {
  int connectorStatus = 200,
  Map<String, Object?>? relay = _running,
  ConnectorPushState local = const ConnectorPushState(),
  String? profile,
  _Push? push,
}) async {
  final dash = _Dashboard(connectorStatus: connectorStatus, relay: relay);
  await tester.pumpWidget(
    MaterialApp(
      locale: const Locale('en'),
      localizationsDelegates: AppLocalizations.localizationsDelegates,
      supportedLocales: AppLocalizations.supportedLocales,
      theme: nextGenTheme(Brightness.dark, NextGenLook.instance),
      home: Scaffold(
        body: NgMobileConnectorCard(
          dashboard: dash,
          connectionId: 'conn-1',
          profile: profile,
          push: push ?? _Push(local),
        ),
      ),
    ),
  );
  await tester.pump();
  await tester.pump(const Duration(milliseconds: 50));
  return dash;
}

String _pillText(WidgetTester tester) => tester
    .widget<NgPill>(find.byKey(const ValueKey('ng-mobile-connector-status')))
    .text;

void main() {
  testWidgets('reads status through the authenticated dashboard', (
    tester,
  ) async {
    final dash = await _pump(tester, profile: 'work');
    expect(dash.requests, [
      'GET plugins/hermes-mobile-app-connector/pair {profile: work}',
      'GET plugins/ares-push-relay/status {}',
    ]);
  });

  testWidgets('relay up, phone unpaired: offers Pair, and pairing works', (
    tester,
  ) async {
    final push = _Push(const ConnectorPushState());
    await _pump(tester, push: push);
    expect(_pillText(tester), 'Not paired');
    final pair = find.byKey(const ValueKey('ng-mobile-connector-pair'));
    expect(pair, findsOneWidget);

    await tester.tap(pair);
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 50));
    expect(push.pairs, 1);
    expect(_pillText(tester), 'Paired');
    expect(find.textContaining('3 received, 2 shown'), findsOneWidget);
    expect(
      find.byKey(const ValueKey('ng-mobile-connector-unpair')),
      findsOneWidget,
    );
  });

  testWidgets('a phone paired to another connection is not paired here', (
    tester,
  ) async {
    await _pump(
      tester,
      local: const ConnectorPushState(paired: true, connectionId: 'other'),
    );
    expect(_pillText(tester), 'Not paired');
  });

  testWidgets('relay plugin missing or stopped: Relay offline, no Pair', (
    tester,
  ) async {
    await _pump(tester, relay: null);
    expect(_pillText(tester), 'Relay offline');
    expect(find.textContaining('install.sh'), findsOneWidget);
    expect(
      find.byKey(const ValueKey('ng-mobile-connector-pair')),
      findsNothing,
    );

    await _pump(tester, relay: {'relay_running': false});
    expect(_pillText(tester), 'Relay offline');
  });

  testWidgets('connector 404 means not installed and shows the command', (
    tester,
  ) async {
    await _pump(tester, connectorStatus: 404);
    expect(_pillText(tester), 'Not installed');
    expect(
      find.textContaining('hermes plugins install hermes-mobile-app-connector'),
      findsOneWidget,
    );
  });

  testWidgets('links to the plugin page and the announcement are present', (
    tester,
  ) async {
    await _pump(tester);
    expect(
      find.byKey(const ValueKey('ng-mobile-connector-plugin-link')),
      findsOneWidget,
    );
    expect(
      find.byKey(const ValueKey('ng-mobile-connector-announcement-link')),
      findsOneWidget,
    );
    expect(tester.takeException(), isNull);
  });

  testWidgets('settles with the real ConnectorPush (status returns a fresh '
      'map every call)', (tester) async {
    // Regression: refresh() publishing a new-but-equal state re-triggered the
    // card's listener, which restarted refresh() forever: stuck on Checking.
    var statusCalls = 0;
    const channel = MethodChannel(ConnectorPush.channelName);
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(channel, (call) async {
          if (call.method == 'status') statusCalls++;
          return call.method == 'status'
              ? <String, Object?>{'deviceId': 'ares-x', 'paired': false}
              : null;
        });
    addTearDown(
      () => TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
          .setMockMethodCallHandler(channel, null),
    );
    final dash = _Dashboard(relay: _running);
    await tester.pumpWidget(
      MaterialApp(
        locale: const Locale('en'),
        localizationsDelegates: AppLocalizations.localizationsDelegates,
        supportedLocales: AppLocalizations.supportedLocales,
        theme: nextGenTheme(Brightness.dark, NextGenLook.instance),
        home: Scaffold(
          body: NgMobileConnectorCard(
            dashboard: dash,
            connectionId: 'conn-1',
            push: ConnectorPush.forTest(),
          ),
        ),
      ),
    );
    for (var i = 0; i < 20; i++) {
      await tester.pump(const Duration(milliseconds: 50));
    }
    expect(_pillText(tester), 'Not paired');
    expect(statusCalls, lessThan(5), reason: 'refresh must not loop');
    expect(dash.requests.length, lessThan(5));
  });
}
