import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:hermes_android/core/l10n/l10n.dart';
import 'package:hermes_android/core/screens/provider_oauth_screen.dart';
import 'package:hermes_android/core/services/connection_manager.dart';
import 'package:hermes_android/nextgen/data/model_capabilities.dart';
import 'package:hermes_android/nextgen/ui/cloud_providers_page.dart';

const _token = 'scripted-device-session';

/// A real loopback dashboard with the embedded account's token contract. It
/// scripts provider state only; no provider credentials or network are used.
class ScriptedOAuthDashboard {
  ScriptedOAuthDashboard(this.server) {
    _subscription = server.listen(_handle);
  }

  final HttpServer server;
  late final StreamSubscription<HttpRequest> _subscription;
  final requests = <String>[];
  final loggedIn = <String, bool>{'nous': false, 'xai-oauth': false};
  final sessions = <String, Map<String, Object>>{};
  var pollsBeforeApproval = 1;
  var pollStatus = 'pending';
  var pollHttpStatus = 200;
  var expiresIn = 30.0;
  var pollInterval = 0.05;
  var modelReads = 0;
  var starts = 0;
  var cancels = 0;

  static Future<ScriptedOAuthDashboard> start() async => ScriptedOAuthDashboard(
    await HttpServer.bind(InternetAddress.loopbackIPv4, 0),
  );

  int get port => server.port;

  Future<void> close() async {
    await _subscription.cancel();
    await server.close(force: true);
  }

  Future<void> _handle(HttpRequest request) async {
    final path = request.uri.path;
    requests.add('${request.method} $path');
    final authorized =
        request.headers.value('X-Hermes-Session-Token') == _token;
    final isStatusPoll = path.contains('/poll/');
    if (!authorized && !isStatusPoll) {
      await _json(request, 401, {'detail': 'Unauthorized'});
      return;
    }
    if (request.method == 'GET' && path == '/api/providers/oauth') {
      await _json(request, 200, {
        'providers': [
          for (final id in ['nous', 'xai-oauth'])
            {
              'id': id,
              'name': id == 'nous' ? 'Nous Portal' : 'xAI Grok',
              'flow': 'device_code',
              'status': {'logged_in': loggedIn[id]},
            },
          {'id': 'anthropic', 'name': 'Anthropic', 'flow': 'external'},
          {'id': 'browser-example', 'name': 'Browser OAuth', 'flow': 'pkce'},
        ],
      });
      return;
    }
    final start = RegExp(
      r'^/api/providers/oauth/([a-z-]+)/start$',
    ).firstMatch(path);
    if (request.method == 'POST' && start != null) {
      starts++;
      final provider = start.group(1)!;
      final id = '$provider-$starts';
      sessions[id] = {'provider': provider, 'polls': 0};
      await _json(request, 200, {
        'session_id': id,
        'flow': 'device_code',
        'user_code': provider == 'nous' ? 'NOUS-CODE-42' : 'XAI-CODE-42',
        'verification_url': 'https://provider.test/$provider/device',
        'expires_in': expiresIn,
        'poll_interval': pollInterval,
      });
      return;
    }
    final poll = RegExp(
      r'^/api/providers/oauth/([a-z-]+)/poll/([a-z0-9-]+)$',
    ).firstMatch(path);
    if (request.method == 'GET' && poll != null) {
      final id = poll.group(2)!;
      final session = sessions[id];
      if (session == null || session['provider'] != poll.group(1)) {
        await _json(request, 404, {'detail': 'Unknown session'});
        return;
      }
      if (pollHttpStatus != 200) {
        await _json(request, pollHttpStatus, {'detail': 'scripted outage'});
        return;
      }
      session['polls'] = (session['polls']! as int) + 1;
      final approved =
          pollStatus == 'approved' ||
          (pollStatus == 'pending' &&
              session['polls']! as int >= pollsBeforeApproval);
      if (approved) loggedIn[session['provider']! as String] = true;
      await _json(request, 200, {
        'session_id': id,
        'status': approved ? 'approved' : pollStatus,
      });
      return;
    }
    final cancel = RegExp(
      r'^/api/providers/oauth/sessions/([a-z0-9-]+)$',
    ).firstMatch(path);
    if (request.method == 'DELETE' && cancel != null) {
      cancels++;
      final removed = sessions.remove(cancel.group(1)) != null;
      await _json(request, 200, {'ok': removed});
      return;
    }
    if (request.method == 'GET' && path == '/api/env') {
      await _json(request, 200, <String, Object>{});
      return;
    }
    if (request.method == 'GET' && path == '/api/model/options') {
      modelReads++;
      await _json(request, 200, {
        'providers': [
          if (loggedIn['nous'] == true)
            {
              'slug': 'nous',
              'name': 'Nous',
              'models': ['nous/scripted-cloud'],
            },
          if (loggedIn['xai-oauth'] == true)
            {
              'slug': 'xai-oauth',
              'name': 'xAI',
              'models': ['grok-scripted'],
            },
        ],
      });
      return;
    }
    if (request.method == 'GET' && path == '/api/model/info') {
      await _json(request, 200, {
        'provider': loggedIn['nous'] == true ? 'nous' : 'ares-local',
        'model': loggedIn['nous'] == true
            ? 'nous/scripted-cloud'
            : 'qwen3-0.6b',
      });
      return;
    }
    if (request.method == 'GET' && path == '/api/tools/toolsets') {
      await _json(request, 200, <Object>[]);
      return;
    }
    await _json(request, 404, {'detail': 'Not found'});
  }

  Future<void> _json(HttpRequest request, int status, Object body) async {
    request.response.statusCode = status;
    request.response.headers.contentType = ContentType.json;
    request.response.write(jsonEncode(body));
    await request.response.close();
  }
}

SavedConnection connectionFor(ScriptedOAuthDashboard server) => SavedConnection(
  id: 'local-device',
  label: 'This device',
  host: '127.0.0.1',
  port: server.port,
  apiKey: '',
  useHttps: false,
  desktopGatewayUrl: 'http://127.0.0.1:${server.port}',
  dashboardPortOverride: server.port,
  singleLogin: true,
  signInMethod: SavedConnection.localDeviceSignInMethod,
  deploymentToken: _token,
);

Future<void> settle(WidgetTester tester, [int milliseconds = 120]) async {
  for (var waited = 0; waited < milliseconds; waited += 20) {
    await tester.runAsync(
      () => Future<void>.delayed(const Duration(milliseconds: 20)),
    );
    await tester.pump(const Duration(milliseconds: 20));
  }
  await tester.pump();
}

Future<(ScriptedOAuthDashboard, DashboardClient)> pumpScreen(
  WidgetTester tester, {
  Future<bool> Function(Uri)? browser,
}) async {
  final server = (await tester.runAsync(ScriptedOAuthDashboard.start))!;
  addTearDown(server.close);
  final connection = connectionFor(server);
  final client = DashboardClient.fromConnection(connection);
  addTearDown(client.close);
  await tester.pumpWidget(
    MaterialApp(
      localizationsDelegates: AppLocalizations.localizationsDelegates,
      supportedLocales: AppLocalizations.supportedLocales,
      home: ProviderOAuthScreen(
        connection: connection,
        dashboardClient: client,
        openBrowser: browser,
      ),
    ),
  );
  await settle(tester);
  return (server, client);
}

Finder providerCard(String name) =>
    find.ancestor(of: find.text(name), matching: find.byType(Card));

Future<void> startProvider(WidgetTester tester, String name) async {
  await tester.tap(
    find.descendant(
      of: providerCard(name),
      matching: find.byType(FilledButton),
    ),
  );
  await tester.pump();
  await settle(tester);
  // Allow the interval armed by a variable-latency real start response to fire.
  await tester.pump(const Duration(milliseconds: 60));
  await settle(tester, 60);
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  late HttpOverrides? oldHttp;
  setUp(() {
    oldHttp = HttpOverrides.current;
    HttpOverrides.global = null;
  });
  tearDown(() => HttpOverrides.global = oldHttp);

  for (final (provider, code) in [
    ('Nous Portal', 'NOUS-CODE-42'),
    ('xAI Grok', 'XAI-CODE-42'),
  ]) {
    testWidgets(
      '$provider completes through real HTTP with a selectable copyable code',
      (tester) async {
        final opened = <Uri>[];
        final clipboard = <String>[];
        tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
          SystemChannels.platform,
          (call) async {
            if (call.method == 'Clipboard.setData') {
              clipboard.add((call.arguments as Map)['text'] as String);
            }
            return null;
          },
        );
        addTearDown(
          () => tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
            SystemChannels.platform,
            null,
          ),
        );
        final (server, _) = await pumpScreen(
          tester,
          browser: (uri) async {
            opened.add(uri);
            return true;
          },
        );
        server.pollsBeforeApproval = 1000;
        await startProvider(tester, provider);
        expect(
          find.byKey(const ValueKey('provider-oauth-user-code')),
          findsOneWidget,
        );
        expect(
          tester.widget(find.byKey(const ValueKey('provider-oauth-user-code'))),
          isA<SelectableText>(),
        );
        await tester.tap(
          find.byKey(const ValueKey('provider-oauth-copy-code')),
        );
        await tester.pump();
        expect(clipboard, [code]);
        expect(find.text('Code copied'), findsWidgets);
        await tester.tap(find.text('Open provider in browser'));
        await tester.pump();
        expect(opened.single.host, 'provider.test');
        tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.paused);
        server.pollStatus = 'approved';
        tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.hidden);
        tester.binding.handleAppLifecycleStateChanged(
          AppLifecycleState.inactive,
        );
        tester.binding.handleAppLifecycleStateChanged(
          AppLifecycleState.resumed,
        );
        await tester.pump();
        await settle(tester);
        expect(server.loggedIn.values, contains(true));
        expect(find.text('Connected'), findsWidgets);
        expect(find.text(code), findsNothing);
        expect(
          server.requests.where((path) => path.contains('/poll/')),
          isNotEmpty,
        );
      },
    );
  }

  testWidgets(
    'returning from the browser polls immediately, not after another interval',
    (tester) async {
      final (server, _) = await pumpScreen(tester);
      server.pollInterval = 30;
      server.pollStatus = 'pending';
      await startProvider(tester, 'Nous Portal');
      tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.paused);
      server.pollStatus = 'approved';
      tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.hidden);
      tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.inactive);
      tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
      await tester.pump();
      await settle(tester);
      expect(
        server.requests.where((path) => path.contains('/poll/')),
        hasLength(1),
      );
      expect(find.text('Connected'), findsWidgets);
    },
  );

  for (final outcome in ['denied', 'expired', 'error']) {
    testWidgets('$outcome is a terminal message with Retry over real HTTP', (
      tester,
    ) async {
      final (server, _) = await pumpScreen(tester);
      server.pollStatus = outcome;
      await startProvider(tester, 'Nous Portal');
      await tester.pump(const Duration(milliseconds: 60));
      await settle(tester);
      expect(find.text('NOUS-CODE-42'), findsNothing);
      expect(find.text('Retry'), findsOneWidget);
      server.pollStatus = 'approved';
      await tester.tap(find.text('Retry'));
      await tester.pump();
      await settle(tester);
      await tester.pump(const Duration(seconds: 1));
      await settle(tester);
      expect(server.starts, 2);
      expect(
        find.text('Connected'),
        findsWidgets,
        reason: server.requests.join('\n'),
      );
    });
  }

  testWidgets('network failure has Retry and never waits forever', (
    tester,
  ) async {
    final (server, _) = await pumpScreen(tester);
    server.pollHttpStatus = 503;
    await startProvider(tester, 'Nous Portal');
    await tester.pump(const Duration(milliseconds: 60));
    await settle(tester);
    expect(
      find.textContaining('Could not check sign-in status'),
      findsOneWidget,
    );
    expect(find.text('Retry'), findsOneWidget);
    expect(server.cancels, 1);
  });

  testWidgets(
    'Cloud providers refreshes capabilities and the model list after approval',
    (tester) async {
      final server = (await tester.runAsync(ScriptedOAuthDashboard.start))!;
      addTearDown(server.close);
      final connection = connectionFor(server);
      final client = DashboardClient.fromConnection(connection);
      addTearDown(client.close);
      await tester.pumpWidget(
        MaterialApp(
          localizationsDelegates: AppLocalizations.localizationsDelegates,
          supportedLocales: AppLocalizations.supportedLocales,
          home: NgCloudProvidersPage(connection: connection, client: client),
        ),
      );
      await settle(tester);
      await tester.tap(find.byKey(const ValueKey('ng-cloud-oauth')));
      await settle(tester);
      await startProvider(tester, 'Nous Portal');
      await tester.pump(const Duration(seconds: 1));
      await settle(tester);
      expect(
        find.text('Connected'),
        findsWidgets,
        reason: server.requests.join('\n'),
      );
      await settle(tester);
      final capabilities = NgModelCapabilities.of(client);
      expect(capabilities.defaultProvider, 'nous');
      expect(capabilities.isProviderOffered('nous'), isTrue);
      expect(server.modelReads, greaterThan(0));
      await tester.pageBack();
      await settle(tester);
      await tester.tap(find.byKey(const ValueKey('ng-cloud-default-model')));
      await settle(tester);
      expect(find.text('nous/scripted-cloud'), findsWidgets);
    },
  );

  testWidgets('leaving during a real flow cancels once and stops polling', (
    tester,
  ) async {
    final (server, _) = await pumpScreen(tester);
    server.pollsBeforeApproval = 1000;
    await startProvider(tester, 'Nous Portal');
    await tester.pump(const Duration(milliseconds: 60));
    await tester.pumpWidget(const SizedBox());
    await settle(tester);
    expect(server.cancels, 1);
    final polls = server.requests
        .where((path) => path.contains('/poll/'))
        .length;
    await tester.pump(const Duration(milliseconds: 200));
    expect(
      server.requests.where((path) => path.contains('/poll/')).length,
      polls,
    );
  });
}
