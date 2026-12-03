// Classic chat picker: Automatic detection on both server behaviours, and the
// user's Model picker settings.
import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:hermes_android/core/screens/chat_screen.dart';
import 'package:hermes_android/core/services/connection_manager.dart';
import 'package:hermes_android/core/services/dashboard_api_client.dart';
import 'package:hermes_android/core/services/model_picker_visibility.dart';
import 'package:hermes_android/l10n/app_localizations.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'support/fake_voice_composer_adapter.dart';
import 'support/model_options_openapi.dart';
import 'support/pump_chat_updates.dart';

SavedConnection _connection() => SavedConnection(
  id: 'api-only-test',
  label: 'API only',
  host: 'api.fixture',
  port: 8642,
  apiKey: 'fixture-key',
);

/// Every provider an unfiltered producer reports. Nous is Sam's; Copilot is
/// a borrowed gh CLI login; DeepSeek is a skeleton with no credentials.
List<Map<String, Object>> _allRows() => [
  {
    'slug': 'custom:halogen',
    'models': ['chat-llm', 'util-model'],
    'is_user_defined': true,
    'is_current': true,
    'authenticated': true,
  },
  {
    'slug': 'nous',
    'models': ['hermes-4-405b'],
    'is_user_defined': false,
    'is_current': false,
    'authenticated': true,
    'source': 'built-in',
  },
  {
    'slug': 'openrouter',
    'models': ['anthropic/claude-sonnet-4'],
    'is_user_defined': false,
    'is_current': false,
    'authenticated': true,
    'source': 'built-in',
  },
  {
    'slug': 'copilot',
    'models': ['gpt-5'],
    'is_user_defined': false,
    'is_current': false,
    'authenticated': true,
    'source': 'built-in',
  },
  {
    'slug': 'deepseek',
    'models': ['deepseek-chat'],
    'is_user_defined': false,
    'is_current': false,
    'authenticated': false,
    'source': 'canonical',
  },
];

String _options(List<Map<String, Object>> rows) => jsonEncode({
  'model': 'chat-llm',
  'provider': 'custom:halogen',
  'providers': rows,
});

Map<String, Object> _prefsWith(ModelPickerVisibility visibility) => {
  'verbose_mode': false,
  ModelPickerVisibilityStore.keyFor(
    ModelPickerVisibilityStore.identityOf(_connection()),
  ): jsonEncode(
    visibility.toJson(),
  ),
};

/// The Hermes API server: ignores explicit_only and serves no OpenAPI.
ApiClient _apiServer({List<Uri>? requests, String sessionModel = 'chat-llm'}) =>
    ApiClient(
      baseUrl: 'http://api.fixture:8642',
      apiKey: 'fixture-key',
      httpClient: MockClient((request) async {
        requests?.add(request.url);
        final path = request.url.path;
        if (request.method == 'GET' && path.endsWith('/messages')) {
          return http.Response('{"data":[]}', 200);
        }
        if (request.method == 'GET' && path == '/api/sessions/s1') {
          return http.Response(
            jsonEncode({
              'session': {'id': 's1', 'model': sessionModel},
            }),
            200,
          );
        }
        if (request.method == 'GET' && path == '/api/model/options') {
          return http.Response(_options(_allRows()), 200);
        }
        return http.Response('not found', 404);
      }),
    );

/// A dashboard-backed Classic connection. [openApi] decides whether the
/// dashboard declares explicit_only; only a declaring host filters.
ApiClient _dashboardServer(String openApi, {List<Uri>? requests}) {
  final declares = openApi == currentDashboardOpenApi;
  final dashboard = DashboardClient(
    host: 'api.fixture',
    proxied: true,
    httpClient: MockClient((request) async {
      requests?.add(request.url);
      final path = request.url.path;
      if (path == '/openapi.json') return http.Response(openApi, 200);
      if (path.endsWith('/messages')) {
        return http.Response('{"messages":[]}', 200);
      }
      if (path == '/api/sessions/s1') {
        return http.Response(
          jsonEncode({
            'session': {'id': 's1', 'model': 'chat-llm'},
          }),
          200,
        );
      }
      if (path == '/api/model/options') {
        final explicit =
            declares && request.url.queryParameters['explicit_only'] == '1';
        return http.Response(
          _options([
            for (final row in _allRows())
              if (!explicit ||
                  const {
                    'custom:halogen',
                    'nous',
                    'openrouter',
                  }.contains(row['slug']))
                row,
          ]),
          200,
        );
      }
      return http.Response('{}', 200);
    }),
  );
  return DashboardApiClient.withDashboard(dashboard);
}

Future<void> _pump(
  WidgetTester tester,
  ApiClient client, {
  String sessionModel = 'chat-llm',
}) async {
  await tester.pumpWidget(
    MaterialApp(
      localizationsDelegates: AppLocalizations.localizationsDelegates,
      supportedLocales: AppLocalizations.supportedLocales,
      home: ChatScreen(
        connection: _connection(),
        session: Session(
          id: 's1',
          title: 'Picker',
          model: sessionModel,
          source: 'api_server',
          messageCount: 0,
          isActive: true,
          preview: '',
          startedAt: 1,
        ),
        testApiClient: client,
        testVoiceComposerAdapter: FakeVoiceComposerAdapter(),
      ),
    ),
  );
  await pumpChatUpdates(tester);
}

Future<void> _openPicker(WidgetTester tester) async {
  await tester.tap(find.bySemanticsLabel('Choose chat model'));
  // A progress spinner stays active while this modal is open.
  await tester.pump();
  await tester.pump(const Duration(milliseconds: 500));
}

Finder _inPicker(String text) =>
    find.descendant(of: find.byType(BottomSheet), matching: find.text(text));

void main() {
  setUp(mockChatImageRecovery);
  setUp(() {
    SharedPreferences.setMockInitialValues({'verbose_mode': false});
  });

  testWidgets('API server ignoring explicit_only: Automatic does not trust '
      'authenticated rows', (tester) async {
    final requests = <Uri>[];
    await _pump(tester, _apiServer(requests: requests));
    await _openPicker(tester);

    final options = requests.lastWhere((u) => u.path == '/api/model/options');
    expect(options.queryParameters['explicit_only'], '1');
    expect(options.queryParameters['include_unconfigured'], '0');
    // No schema probe goes to the API server: it has nothing to confirm.
    expect(requests.where((u) => u.path == '/openapi.json'), isEmpty);
    expect(_inPicker('chat-llm'), findsOneWidget);
    expect(_inPicker('util-model'), findsOneWidget);
    for (final hidden in [
      'hermes-4-405b',
      'anthropic/claude-sonnet-4',
      'gpt-5',
      'deepseek-chat',
    ]) {
      expect(_inPicker(hidden), findsNothing, reason: hidden);
    }
  });

  testWidgets('API server: Show and per-model Hide from Model picker settings '
      'apply to the Classic picker', (tester) async {
    SharedPreferences.setMockInitialValues(
      _prefsWith(
        ModelPickerVisibility.empty
            .withProvider('nous', ProviderVisibility.show)
            .withProvider('openrouter', ProviderVisibility.show)
            .withModelHidden('custom:halogen', 'util-model', true),
      ),
    );
    await _pump(tester, _apiServer());
    await _openPicker(tester);

    expect(_inPicker('chat-llm'), findsOneWidget);
    expect(_inPicker('hermes-4-405b'), findsOneWidget);
    expect(_inPicker('anthropic/claude-sonnet-4'), findsOneWidget);
    expect(_inPicker('util-model'), findsNothing);
    expect(_inPicker('gpt-5'), findsNothing);
  });

  testWidgets('hiding the current provider never hides the pinned model', (
    tester,
  ) async {
    SharedPreferences.setMockInitialValues(
      _prefsWith(
        ModelPickerVisibility.empty
            .withProvider('custom:halogen', ProviderVisibility.hide)
            .withModelHidden('custom:halogen', 'chat-llm', true),
      ),
    );
    await _pump(tester, _apiServer());
    await _openPicker(tester);

    expect(_inPicker('chat-llm'), findsOneWidget);
    expect(_inPicker('util-model'), findsNothing);
    // Still the selected row: one Apply keeps the session where it is.
    expect(
      tester
          .widget<FilledButton>(
            find.widgetWithText(FilledButton, 'Apply to this chat'),
          )
          .onPressed,
      isNotNull,
    );
  });

  testWidgets('hiding every model says so instead of showing the catalogue', (
    tester,
  ) async {
    SharedPreferences.setMockInitialValues(
      _prefsWith(
        ModelPickerVisibility.empty.withProvider(
          'custom:halogen',
          ProviderVisibility.hide,
        ),
      ),
    );
    await _pump(
      tester,
      _apiServer(sessionModel: 'deleted-model'),
      sessionModel: 'deleted-model',
    );
    await _openPicker(tester);

    final l10n = lookupAppLocalizations(const Locale('en'));
    expect(_inPicker(l10n.model_picker_all_hidden), findsOneWidget);
    expect(_inPicker('gpt-5'), findsNothing);
    expect(_inPicker('chat-llm'), findsNothing);
  });

  testWidgets('dashboard that declares explicit_only: configured providers '
      'such as Nous and OpenRouter show', (tester) async {
    final requests = <Uri>[];
    await _pump(
      tester,
      _dashboardServer(currentDashboardOpenApi, requests: requests),
    );
    await _openPicker(tester);

    expect(
      requests
          .lastWhere((u) => u.path == '/api/model/options')
          .queryParameters['explicit_only'],
      '1',
    );
    expect(_inPicker('chat-llm'), findsOneWidget);
    expect(_inPicker('hermes-4-405b'), findsOneWidget);
    expect(_inPicker('anthropic/claude-sonnet-4'), findsOneWidget);
    // The list is lazy: search so an absent row cannot pass by being
    // scrolled out of the built range.
    for (final (query, hidden) in [
      ('gpt', 'gpt-5'),
      ('deep', 'deepseek-chat'),
    ]) {
      await tester.enterText(find.byKey(const Key('chat-model-search')), query);
      await tester.pump();
      expect(_inPicker(hidden), findsNothing, reason: hidden);
    }
  });

  testWidgets('older dashboard without explicit_only: authenticated rows are '
      'not trusted', (tester) async {
    await _pump(tester, _dashboardServer(olderDashboardOpenApi));
    await _openPicker(tester);

    expect(_inPicker('chat-llm'), findsOneWidget);
    expect(_inPicker('hermes-4-405b'), findsNothing);
    expect(_inPicker('gpt-5'), findsNothing);
  });

  testWidgets('a shown provider the dashboard filtered out is fetched and '
      'offered', (tester) async {
    SharedPreferences.setMockInitialValues(
      _prefsWith(
        ModelPickerVisibility.empty.withProvider(
          'copilot',
          ProviderVisibility.show,
        ),
      ),
    );
    final requests = <Uri>[];
    await _pump(
      tester,
      _dashboardServer(currentDashboardOpenApi, requests: requests),
    );
    await _openPicker(tester);

    final reads = requests.where((u) => u.path == '/api/model/options');
    expect(reads.map((u) => u.queryParameters['explicit_only']), ['1', null]);
    // The list is lazy: search narrows it to the merged row.
    await tester.enterText(find.byKey(const Key('chat-model-search')), 'gpt');
    await tester.pump();
    expect(_inPicker('gpt-5'), findsOneWidget);
    await tester.enterText(find.byKey(const Key('chat-model-search')), 'deep');
    await tester.pump();
    expect(_inPicker('deepseek-chat'), findsNothing);
  });
}
