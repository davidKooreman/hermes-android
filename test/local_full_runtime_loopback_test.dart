// Real private-loopback coverage for the device (Local Hermes) account in the
// full on-device profile: an actual HttpServer + WebSocket peer authenticated
// with the account's X-Hermes-Session-Token and single-use ws tickets, exactly
// like the embedded mobile ASGI wrapper. Exercises the capability-driven
// greeting, model picker badges, provider-key entry and tool approvals over
// the production DashboardClient/NextGenGateway transports. This is a
// protocol fixture, not proof of native/on-device inference.
import 'dart:convert';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:hermes_android/core/services/connection_manager.dart';
import 'package:hermes_android/l10n/app_localizations.dart';
import 'package:hermes_android/nextgen/data/chat_controller.dart';
import 'package:hermes_android/nextgen/data/model_capabilities.dart';
import 'package:hermes_android/nextgen/data/nextgen_gateway.dart';
import 'package:hermes_android/nextgen/ui/chat_view.dart';
import 'package:hermes_android/nextgen/ui/cloud_providers_page.dart';
import 'package:hermes_android/nextgen/ui/nextgen_scope.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'support/generation_speed_fixture_gateway.dart';
import 'support/pump_chat_updates.dart';

const _token = 'device-loopback-session-token';

class _MemoryCredentials implements CredentialStore {
  final values = <String, String>{};
  @override
  String? readCached(String key) => values[key];
  @override
  Future<String?> read(String key) async => values[key];
  @override
  Future<void> write(String key, String value) async => values[key] = value;
  @override
  Future<void> delete(String key) async => values.remove(key);
}

/// In-memory Hermes dashboard state behind the loopback peer.
class _Dashboard {
  Map<String, dynamic> info = {'model': 'qwen3-0.6b', 'provider': 'ares-local'};
  List<Map<String, dynamic>> providers = [
    {
      'slug': 'ares-local',
      'name': 'On-device (ares-local)',
      'models': ['qwen3-0.6b'],
    },
    {
      'slug': 'openrouter',
      'name': 'OpenRouter',
      'models': ['anthropic/claude-sonnet-4'],
    },
  ];
  List<Map<String, dynamic>> toolsets = [
    {'name': 'terminal', 'label': 'Terminal', 'enabled': true},
    {'name': 'web', 'label': 'Web', 'enabled': true},
    {'name': 'image_gen', 'label': 'Image generation', 'enabled': false},
  ];
  final env = <String, Map<String, dynamic>>{
    'OPENROUTER_API_KEY': {
      'is_set': false,
      'redacted_value': null,
      'description': 'OpenRouter API key',
      'category': 'provider',
      'is_password': true,
      'provider': 'openrouter',
      'provider_label': 'OpenRouter',
      'provider_primary': true,
    },
  };
  final writes = <Map<String, dynamic>>[];
  final validations = <Map<String, dynamic>>[];
  final unauthorized = <String>[];

  Future<(int, Object?)?> handle(HttpRequest request) async {
    final path = request.uri.path;
    if (request.headers.value('X-Hermes-Session-Token') != _token) {
      unauthorized.add(path);
      return (401, {'detail': 'Unauthorized'});
    }
    final body = await utf8.decoder.bind(request).join();
    Map<String, dynamic> json() => body.isEmpty
        ? <String, dynamic>{}
        : Map<String, dynamic>.from(jsonDecode(body) as Map);
    switch ((request.method, path)) {
      case ('POST', '/api/auth/ws-ticket'):
        return (200, {'ticket': 'single-use-ticket'});
      case ('GET', '/api/model/info'):
        return (200, info);
      case ('GET', '/api/model/options'):
        return (200, {'providers': providers});
      case ('GET', '/api/tools/toolsets'):
        return (200, toolsets);
      case ('GET', '/api/env'):
        return (200, env);
      case ('POST', '/api/providers/validate'):
        validations.add(json());
        return (200, {'ok': true, 'reachable': true, 'message': ''});
      case ('PUT', '/api/env'):
        final write = json();
        writes.add(write);
        env[write['key'] as String]?['is_set'] = true;
        return (200, {'ok': true});
    }
    if (path.endsWith('/messages')) return (200, {'data': <Object>[]});
    return (200, <String, dynamic>{});
  }
}

Future<ConnectionManager> _manager() async => ConnectionManager(
  await SharedPreferences.getInstance(),
  credentialStore: _MemoryCredentials(),
  nativePushSupported: false,
);

Widget _app(ConnectionManager manager, NextGenGateway gateway, Widget child) =>
    MaterialApp(
      localizationsDelegates: AppLocalizations.localizationsDelegates,
      supportedLocales: AppLocalizations.supportedLocales,
      home: NgScope(
        connManager: manager,
        gateway: gateway,
        connections: [gateway.connection],
        switchTo: (_) async {},
        addGateway: () async {},
        signOut: (_) async {},
        reload: () async {},
        signInAgain: () async {},
        child: Scaffold(body: child),
      ),
    );

/// Real socket I/O completes outside the fake clock, but continuations bound
/// to the test zone only advance on a pump: alternate both until [ms] of real
/// time has passed.
Future<void> _settle(WidgetTester tester, [int ms = 60]) async {
  for (var waited = 0; waited < ms; waited += 15) {
    await tester.runAsync(
      () => Future<void>.delayed(const Duration(milliseconds: 15)),
    );
    await tester.pump();
  }
}

void main() {
  late HttpOverrides? oldHttp;
  setUp(() {
    SharedPreferences.setMockInitialValues({});
    oldHttp = HttpOverrides.current;
    HttpOverrides.global = null;
  });
  tearDown(() => HttpOverrides.global = oldHttp);

  Future<(GenerationSpeedFixtureGateway, NextGenGateway, ConnectionManager)>
  connect(WidgetTester tester, _Dashboard dashboard) async {
    mockChatImageRecovery();
    final peer = await tester.runAsync(
      () => GenerationSpeedFixtureGateway.start(http: dashboard.handle),
    );
    final manager = await _manager();
    final local = await manager.saveLocalDeviceConnection(
      port: peer!.port,
      sessionToken: _token,
    );
    expect(local.isLocalDevice, isTrue);
    final gateway = NextGenGateway(local);
    await tester.runAsync(() async {
      gateway.start();
      await gateway.connected();
    });
    return (peer, gateway, manager);
  }

  Future<void> close(
    WidgetTester tester,
    GenerationSpeedFixtureGateway peer,
    NextGenGateway gateway, [
    NgChatController? chat,
  ]) async {
    await tester.pumpWidget(const SizedBox.shrink());
    chat?.dispose();
    gateway.dispose();
    await tester.runAsync(peer.close);
    await tester.pump(const Duration(seconds: 1));
  }

  group('capability-driven greeting on the device account', () {
    testWidgets('on-device default model: text only, foreground only', (
      tester,
    ) async {
      final dashboard = _Dashboard();
      final (peer, gateway, manager) = await connect(tester, dashboard);
      final chat = NgChatController(gateway);
      await tester.pumpWidget(_app(manager, gateway, NgChatView(chat: chat)));
      await _settle(tester, 120);
      await _settle(tester);
      expect(
        find.textContaining('This chat uses the on-device model'),
        findsOneWidget,
      );
      expect(find.textContaining('It can run tools'), findsNothing);
      expect(find.textContaining('without agent tools'), findsNothing);
      expect(dashboard.unauthorized, isEmpty);
      await close(tester, peer, gateway, chat);
    });

    testWidgets('cloud default model names the server-enabled tool sets', (
      tester,
    ) async {
      final dashboard = _Dashboard()
        ..info = {
          'model': 'anthropic/claude-sonnet-4',
          'provider': 'openrouter',
        };
      final (peer, gateway, manager) = await connect(tester, dashboard);
      final chat = NgChatController(gateway);
      await tester.pumpWidget(_app(manager, gateway, NgChatView(chat: chat)));
      await _settle(tester, 120);
      await _settle(tester);
      final greeting = find.textContaining(
        'anthropic/claude-sonnet-4 can use tools here: Terminal, Web',
      );
      expect(greeting, findsOneWidget);
      expect(find.textContaining('Image generation'), findsNothing);
      expect(find.textContaining('on-device model'), findsNothing);
      await close(tester, peer, gateway, chat);
    });

    testWidgets('no enabled tool sets is stated, never assumed', (
      tester,
    ) async {
      final dashboard = _Dashboard()
        ..info = {'model': 'gpt-5', 'provider': 'openai'}
        ..toolsets = [
          {'name': 'terminal', 'label': 'Terminal', 'enabled': false},
        ];
      final (peer, gateway, manager) = await connect(tester, dashboard);
      final chat = NgChatController(gateway);
      await tester.pumpWidget(_app(manager, gateway, NgChatView(chat: chat)));
      await _settle(tester, 120);
      await _settle(tester);
      expect(
        find.textContaining('gpt-5 has no tools turned on here'),
        findsOneWidget,
      );
      await close(tester, peer, gateway, chat);
    });
  });

  testWidgets('model picker badges local vs cloud models from server data', (
    tester,
  ) async {
    await tester.binding.setSurfaceSize(const Size(900, 1400));
    addTearDown(() => tester.binding.setSurfaceSize(null));
    final dashboard = _Dashboard();
    final (peer, gateway, manager) = await connect(tester, dashboard);
    final chat = NgChatController(gateway);
    await tester.pumpWidget(_app(manager, gateway, NgChatView(chat: chat)));
    await _settle(tester, 120);
    await tester.tap(find.byKey(const ValueKey('ng-model-picker')));
    await tester.pump();
    await _settle(tester, 150);
    await _settle(tester);
    await tester.pump(const Duration(milliseconds: 400));
    expect(
      find.byKey(const ValueKey('ng-model-badge-ares-local/qwen3-0.6b')),
      findsOneWidget,
    );
    expect(
      find.text('On device · text only · foreground only'),
      findsOneWidget,
    );
    expect(
      find.byKey(
        const ValueKey('ng-model-badge-openrouter/anthropic/claude-sonnet-4'),
      ),
      findsOneWidget,
    );
    expect(find.text('Tools: Terminal, Web'), findsOneWidget);
    // The picker offers provider setup for the device account.
    expect(
      find.byKey(const ValueKey('ng-model-sheet-cloud-providers')),
      findsOneWidget,
    );
    await close(tester, peer, gateway, chat);
  });

  testWidgets(
    'cloud-only picker omits local model and empty default prompts provider setup',
    (tester) async {
      await tester.binding.setSurfaceSize(const Size(900, 1400));
      addTearDown(() => tester.binding.setSurfaceSize(null));
      final dashboard = _Dashboard()
        ..info = <String, dynamic>{}
        ..providers = [
          {
            'slug': 'openrouter',
            'name': 'OpenRouter',
            'models': ['anthropic/claude-sonnet-4'],
          },
        ];
      final (peer, gateway, manager) = await connect(tester, dashboard);
      final chat = NgChatController(gateway);
      await tester.pumpWidget(_app(manager, gateway, NgChatView(chat: chat)));
      await _settle(tester, 120);
      expect(
        find.textContaining('Connect a cloud provider before starting a chat'),
        findsOneWidget,
      );
      await tester.tap(find.byKey(const ValueKey('ng-model-picker')));
      await tester.pump();
      await _settle(tester, 150);
      await tester.pump(const Duration(milliseconds: 400));
      expect(find.text('qwen3-0.6b'), findsNothing);
      expect(find.textContaining('On device ·'), findsNothing);
      expect(find.text('anthropic/claude-sonnet-4'), findsOneWidget);
      expect(
        find.byKey(const ValueKey('ng-model-sheet-cloud-providers')),
        findsOneWidget,
      );
      await close(tester, peer, gateway, chat);
    },
  );

  testWidgets(
    'provider key goes only to the authenticated loopback dashboard',
    (tester) async {
      final dashboard = _Dashboard();
      final (peer, gateway, manager) = await connect(tester, dashboard);
      await tester.pumpWidget(
        _app(
          manager,
          gateway,
          NgCloudProvidersPage(
            connection: gateway.connection,
            client: gateway.dashboard,
          ),
        ),
      );
      await _settle(tester, 120);
      await _settle(tester);
      final row = find.byKey(const ValueKey('ng-cloud-key-OPENROUTER_API_KEY'));
      expect(row, findsOneWidget);
      expect(find.text('Not set'), findsOneWidget);
      await tester.tap(row);
      await tester.pumpAndSettle();
      const secret = 'sk-or-v1-never-persisted-by-ares';
      await tester.enterText(
        find.byKey(const ValueKey('ng-cloud-key-field')),
        secret,
      );
      await tester.tap(find.byKey(const ValueKey('ng-cloud-key-save')));
      await tester.pump();
      await _settle(tester, 120);
      await _settle(tester, 120);
      await tester.pump(const Duration(milliseconds: 400));
      expect(dashboard.validations, [
        {'key': 'OPENROUTER_API_KEY', 'value': secret},
      ]);
      expect(dashboard.writes, [
        {'key': 'OPENROUTER_API_KEY', 'value': secret, 'provider_setup': true},
      ]);
      expect(dashboard.unauthorized, isEmpty);
      expect(find.text('Saved'), findsOneWidget);
      // Ares keeps no copy: neither preferences nor any visible field.
      final prefs = await SharedPreferences.getInstance();
      for (final key in prefs.getKeys()) {
        expect('${prefs.get(key)}', isNot(contains(secret)));
      }
      expect(find.text(secret), findsNothing);
      await close(tester, peer, gateway);
    },
  );

  testWidgets('terminal command approval works on the device account', (
    tester,
  ) async {
    await tester.binding.setSurfaceSize(const Size(900, 1200));
    addTearDown(() => tester.binding.setSurfaceSize(null));
    final dashboard = _Dashboard()
      ..info = {'model': 'anthropic/claude-sonnet-4', 'provider': 'openrouter'};
    final (peer, gateway, manager) = await connect(tester, dashboard);
    final chat = NgChatController(gateway, sessionId: 'device-session');
    await tester.runAsync(chat.open);
    expect(chat.error, isNull);
    await tester.pumpWidget(_app(manager, gateway, NgChatView(chat: chat)));
    await _settle(tester);
    await tester.runAsync(() async {
      peer.requestApproval(
        'device-session',
        'prompt-1',
        command: 'ls -la ~/storage',
      );
      await Future<void>.delayed(const Duration(milliseconds: 60));
    });
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 300));
    expect(chat.request?.kind, NgRequestKind.approval);
    expect(find.text('Allow this command?'), findsOneWidget);
    expect(find.textContaining('ls -la ~/storage'), findsWidgets);
    await tester.tap(find.text('Allow once'));
    await tester.pump();
    await _settle(tester);
    final answers = peer.calls('approval.respond');
    expect(answers, hasLength(1));
    expect(answers.single['choice'], 'once');
    expect(peer.refused, isEmpty);
    await close(tester, peer, gateway, chat);
  });

  test(
    'NgModelCapabilities resolves per-model tools from the real wire',
    () async {
      final dashboard = _Dashboard()
        ..providers.add({
          'slug': 'gemini',
          'name': 'Gemini',
          'models': ['gemini-2.5-pro'],
          'mobile_runtime': {'tools': false},
        });
      final peer = await GenerationSpeedFixtureGateway.start(
        http: dashboard.handle,
      );
      addTearDown(peer.close);
      final manager = await _manager();
      final local = await manager.saveLocalDeviceConnection(
        port: peer.port,
        sessionToken: _token,
      );
      final client = DashboardClient.fromConnection(local);
      addTearDown(client.close);
      final caps = NgModelCapabilities(client);
      await caps.load();
      expect(caps.error, isNull);
      expect(caps.defaultProvider, 'ares-local');
      final onDevice = caps.forModel('ares-local', 'qwen3-0.6b');
      expect(onDevice.onDevice, isTrue);
      expect(onDevice.tools, NgToolAvailability.none);
      expect(onDevice.foregroundOnly, isTrue);
      final cloud = caps.forModel('openrouter', 'anthropic/claude-sonnet-4');
      expect(cloud.onDevice, isFalse);
      expect(cloud.tools, NgToolAvailability.available);
      expect(cloud.toolsetLabels, ['Terminal', 'Web']);
      expect(cloud.foregroundOnly, isFalse);
      // Server per-provider gating wins over the enabled tool sets.
      expect(
        caps.forModel('gemini', 'gemini-2.5-pro').tools,
        NgToolAvailability.none,
      );
      expect(dashboard.unauthorized, isEmpty);
    },
  );
}
