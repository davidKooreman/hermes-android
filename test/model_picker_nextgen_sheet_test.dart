// NextGen model sheet: Automatic detection on both dashboard behaviours, and
// the user's Model picker settings.
import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:hermes_android/core/services/connection_manager.dart';
import 'package:hermes_android/core/services/model_picker_visibility.dart';
import 'package:hermes_android/l10n/app_localizations.dart';
import 'package:hermes_android/nextgen/data/chat_controller.dart';
import 'package:hermes_android/nextgen/data/nextgen_gateway.dart';
import 'package:hermes_android/nextgen/nextgen_preferences.dart';
import 'package:hermes_android/nextgen/theme/nextgen_theme.dart';
import 'package:hermes_android/nextgen/ui/chat_view.dart';
import 'package:hermes_android/nextgen/ui/nextgen_scope.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'support/model_options_openapi.dart';

SavedConnection _connection() => SavedConnection(
  id: 'c1',
  label: 'Home',
  host: '10.0.0.5',
  port: 9119,
  apiKey: 'fixture',
  desktopGatewayUrl: 'http://10.0.0.5:9119',
  singleLogin: true,
  signInMethod: 'none',
  dashboardProxied: true,
);

List<Map<String, Object>> _allRows() => [
  {
    'slug': 'custom:halogen',
    'name': 'Halogen',
    'models': ['chat-a'],
    'is_user_defined': true,
    'is_current': true,
    'authenticated': true,
  },
  {
    'slug': 'nous',
    'name': 'Nous Portal',
    'models': ['hermes-4-405b'],
    'is_user_defined': false,
    'is_current': false,
    'authenticated': true,
  },
  {
    'slug': 'openrouter',
    'name': 'OpenRouter',
    'models': ['anthropic/claude-sonnet-4'],
    'is_user_defined': false,
    'is_current': false,
    'authenticated': true,
  },
  {
    'slug': 'copilot',
    'name': 'GitHub Copilot',
    'models': ['gpt-5'],
    'is_user_defined': false,
    'is_current': false,
    'authenticated': true,
  },
];

const _explicitSlugs = {'custom:halogen', 'nous', 'openrouter'};

({MockClient client, List<Uri> requests}) _dashboard(String openApi) {
  final requests = <Uri>[];
  final declares = openApi == currentDashboardOpenApi;
  final client = MockClient((request) async {
    requests.add(request.url);
    final path = request.url.path;
    if (path == '/openapi.json') return http.Response(openApi, 200);
    if (path.endsWith('/model/options')) {
      final explicit =
          declares && request.url.queryParameters['explicit_only'] == '1';
      return http.Response(
        jsonEncode({
          'providers': [
            for (final row in _allRows())
              if (!explicit || _explicitSlugs.contains(row['slug'])) row,
          ],
        }),
        200,
      );
    }
    if (path.endsWith('/model/info')) {
      return http.Response(
        jsonEncode({'provider': 'custom:halogen', 'model': 'chat-a'}),
        200,
      );
    }
    return http.Response('{}', 200);
  });
  return (client: client, requests: requests);
}

Widget _app(
  NgChatController chat,
  NextGenGateway gateway,
  ConnectionManager connections,
) => MaterialApp(
  localizationsDelegates: AppLocalizations.localizationsDelegates,
  supportedLocales: AppLocalizations.supportedLocales,
  theme: nextGenTheme(Brightness.dark, NextGenLook.instance),
  home: NgScope(
    connManager: connections,
    gateway: gateway,
    connections: [gateway.connection],
    switchTo: (_) async {},
    addGateway: () async {},
    signOut: (_) async {},
    reload: () async {},
    signInAgain: () async {},
    child: Scaffold(
      body: NgChatView(chat: chat, onOpenSidebar: () {}, onNewChat: () {}),
    ),
  ),
);

Finder _inSheet(String text) => find.descendant(
  of: find.byType(DraggableScrollableSheet),
  matching: find.text(text),
  skipOffstage: false,
);

/// Narrows the lazy sheet list so a present row is built and an absent row
/// cannot pass by being out of the built range.
Future<void> _search(WidgetTester tester, String query) async {
  await tester.enterText(find.byKey(const ValueKey('ng-model-search')), query);
  await tester.pumpAndSettle();
}

Future<({NgChatController chat, NextGenGateway gateway, List<Uri> requests})>
_open(
  WidgetTester tester,
  String openApi, {
  String? pinnedProvider,
  String? pinnedModel,
}) async {
  final fixture = _dashboard(openApi);
  final dashboard = DashboardClient(
    host: '10.0.0.5',
    proxied: true,
    httpClient: fixture.client,
  );
  final gateway = NextGenGateway(_connection(), dashboard: dashboard);
  final prefs = await SharedPreferences.getInstance();
  final chat = NgChatController(gateway, sessionId: 'stored');
  if (pinnedModel != null) chat.model = pinnedModel;
  if (pinnedProvider != null) chat.provider = pinnedProvider;
  await tester.pumpWidget(_app(chat, gateway, ConnectionManager(prefs)));
  await tester.pump(const Duration(milliseconds: 300));
  await tester.tap(find.byKey(const ValueKey('ng-model-picker')));
  await tester.pumpAndSettle();
  return (chat: chat, gateway: gateway, requests: fixture.requests);
}

Future<void> _close(
  WidgetTester tester,
  ({NgChatController chat, NextGenGateway gateway, List<Uri> requests}) opened,
) async {
  await tester.pumpWidget(const SizedBox());
  opened.chat.dispose();
  opened.gateway.dispose();
}

void _seed(ModelPickerVisibility visibility) {
  SharedPreferences.setMockInitialValues({
    NextGenPreferences.wheelModelPickerKey: false,
    ModelPickerVisibilityStore.keyFor(
      ModelPickerVisibilityStore.identityOf(_connection()),
    ): jsonEncode(
      visibility.toJson(),
    ),
  });
}

void main() {
  setUp(() {
    SharedPreferences.setMockInitialValues({
      NextGenPreferences.wheelModelPickerKey: false,
    });
    NextGenLook.instance
      ..themeMode = ThemeMode.dark
      ..accent = NgAccent.blue
      ..pureBlack = false
      ..glow = true;
  });

  testWidgets('dashboard that declares explicit_only: Nous and OpenRouter '
      'show, borrowed credentials do not', (tester) async {
    final opened = await _open(tester, currentDashboardOpenApi);
    expect(
      opened.requests
          .lastWhere((u) => u.path.endsWith('/model/options'))
          .queryParameters['explicit_only'],
      '1',
    );
    await _search(tester, 'hermes');
    expect(_inSheet('hermes-4-405b'), findsOneWidget);
    await _search(tester, 'claude');
    expect(_inSheet('anthropic/claude-sonnet-4'), findsOneWidget);
    await _search(tester, 'gpt');
    expect(_inSheet('gpt-5'), findsNothing);
    await _close(tester, opened);
  });

  testWidgets('older dashboard ignoring explicit_only: authenticated rows '
      'are not trusted', (tester) async {
    final opened = await _open(tester, olderDashboardOpenApi);
    await _search(tester, 'chat-a');
    expect(_inSheet('chat-a'), findsWidgets);
    for (final (query, hidden) in [
      ('hermes', 'hermes-4-405b'),
      ('claude', 'anthropic/claude-sonnet-4'),
      ('gpt', 'gpt-5'),
    ]) {
      await _search(tester, query);
      expect(_inSheet(hidden), findsNothing, reason: hidden);
    }
    await _close(tester, opened);
  });

  testWidgets(
    'Model picker settings Show and Hide apply to the NextGen sheet',
    (tester) async {
      _seed(
        ModelPickerVisibility.empty
            .withProvider('copilot', ProviderVisibility.show)
            .withProvider('openrouter', ProviderVisibility.hide),
      );
      final opened = await _open(tester, currentDashboardOpenApi);
      await _search(tester, 'gpt');
      expect(_inSheet('gpt-5'), findsOneWidget);
      await _search(tester, 'claude');
      expect(_inSheet('anthropic/claude-sonnet-4'), findsNothing);
      await _search(tester, 'hermes');
      expect(_inSheet('hermes-4-405b'), findsOneWidget);
      await _close(tester, opened);
    },
  );

  testWidgets('NextGen keeps the pinned model when its provider is hidden', (
    tester,
  ) async {
    _seed(
      ModelPickerVisibility.empty
          .withProvider('nous', ProviderVisibility.hide)
          .withModelHidden('nous', 'hermes-4-405b', true),
    );
    final opened = await _open(
      tester,
      currentDashboardOpenApi,
      pinnedProvider: 'nous',
      pinnedModel: 'hermes-4-405b',
    );
    await _search(tester, 'hermes');
    expect(_inSheet('hermes-4-405b'), findsWidgets);
    await _close(tester, opened);
  });

  testWidgets('NextGen explains when every model is hidden', (tester) async {
    _seed(
      ModelPickerVisibility.empty
          .withProvider('custom:halogen', ProviderVisibility.hide)
          .withProvider('nous', ProviderVisibility.hide)
          .withProvider('openrouter', ProviderVisibility.hide),
    );
    final opened = await _open(tester, currentDashboardOpenApi);
    final l10n = lookupAppLocalizations(const Locale('en'));
    expect(_inSheet(l10n.model_picker_all_hidden), findsOneWidget);
    await _close(tester, opened);
  });
}
