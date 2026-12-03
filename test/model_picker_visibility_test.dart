import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:hermes_android/core/services/connection_manager.dart';
import 'package:hermes_android/core/services/model_picker_visibility.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'support/model_options_openapi.dart';

/// What `build_model_options_payload` returns WITHOUT explicit filtering
/// (API server, older dashboard): every discovered credential is a row, and
/// picker hints mark every non-skeleton row authenticated.
Map<String, dynamic> _unfiltered() => {
  'model': 'chat-llm',
  'provider': 'custom:halogen',
  'providers': [
    {
      'slug': 'custom:halogen',
      'name': 'Halogen',
      'models': ['chat-llm'],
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
      'source': 'built-in',
    },
    {
      'slug': 'copilot',
      'name': 'GitHub Copilot',
      'models': ['gpt-5'],
      'is_user_defined': false,
      'is_current': false,
      'authenticated': true,
      'source': 'built-in',
    },
    {
      'slug': 'deepseek',
      'name': 'DeepSeek',
      'models': <String>[],
      'is_user_defined': false,
      'is_current': false,
      'authenticated': false,
      'source': 'canonical',
    },
  ],
};

/// The same host with `explicit_only` applied: the borrowed Copilot login
/// and the skeleton row are gone.
Map<String, dynamic> _explicit() {
  final all = _unfiltered();
  return {
    ...all,
    'providers': [
      for (final row in all['providers'] as List)
        if (const {'custom:halogen', 'nous'}.contains((row as Map)['slug']))
          row,
    ],
  };
}

SavedConnection _conn({String host = 'h', String? profile}) => SavedConnection(
  id: 'c1',
  label: 'Home',
  host: host,
  port: 8642,
  apiKey: 'fixture',
  gatewayProfile: profile,
);

List<ModelPickerPair> _pairs(ModelPickerInventory inventory) => [
  for (final provider in inventory.providers)
    for (final model in provider.models)
      (provider: provider.slug, model: model),
];

void main() {
  group('ModelPickerInventory', () {
    test('trusts authenticated rows only when explicit filtering is '
        'confirmed', () {
      final unconfirmed = ModelPickerInventory.fromOptions(
        _unfiltered(),
        explicitFilterConfirmed: false,
      );
      expect(unconfirmed.automaticallyConfiguredSlugs, {'custom:halogen'});
      final nous = unconfirmed.providers.firstWhere((p) => p.slug == 'nous');
      expect(nous.authenticated, isTrue);
      expect(nous.automaticallyConfigured, isFalse);

      final confirmed = ModelPickerInventory.fromOptions(
        _explicit(),
        explicitFilterConfirmed: true,
      );
      expect(confirmed.automaticallyConfiguredSlugs, {
        'custom:halogen',
        'nous',
      });
      expect(
        confirmed.providers
            .firstWhere((p) => p.slug == 'nous')
            .configuredReason,
        ProviderConfiguredReason.explicitlyConfigured,
      );
    });

    test('flags still configure rows without explicit filtering', () {
      final inventory = ModelPickerInventory.fromOptions({
        'providers': [
          {
            'slug': 'local',
            'models': ['m'],
            'source': 'local-runtime',
          },
          {
            'slug': 'moa',
            'models': ['m'],
            'source': 'virtual',
          },
          {
            'slug': 'nous',
            'models': ['m'],
            'is_current': true,
          },
          {
            'slug': 'custom:x',
            'models': ['m'],
            'is_user_defined': true,
          },
          {
            'slug': 'openrouter',
            'models': ['m'],
            'authenticated': true,
          },
        ],
      }, explicitFilterConfirmed: false);
      expect(inventory.automaticallyConfiguredSlugs, {
        'local',
        'moa',
        'nous',
        'custom:x',
      });
    });

    test('rows merged from an unfiltered read are not trusted', () {
      final inventory = ModelPickerInventory.fromOptions(
        _unfiltered(),
        explicitFilterConfirmed: true,
        explicitSlugs: {'custom:halogen', 'nous'},
      );
      expect(inventory.automaticallyConfiguredSlugs, {
        'custom:halogen',
        'nous',
      });
    });
  });

  group('filterModelPickerChoices', () {
    final inventory = ModelPickerInventory.fromOptions(
      _unfiltered(),
      explicitFilterConfirmed: false,
    );
    final choices = _pairs(inventory);

    test('Automatic keeps flagged providers on an unconfirmed server', () {
      final result = filterModelPickerChoices(
        choices,
        automaticallyConfigured: inventory.automaticallyConfiguredSlugs,
      );
      expect(result.visible, [(provider: 'custom:halogen', model: 'chat-llm')]);
      expect(result.hiddenByUser, isFalse);
    });

    test('Show and Hide override Automatic', () {
      final result = filterModelPickerChoices(
        choices,
        automaticallyConfigured: inventory.automaticallyConfiguredSlugs,
        visibility: ModelPickerVisibility.empty
            .withProvider('nous', ProviderVisibility.show)
            .withProvider('custom:halogen', ProviderVisibility.hide),
      );
      expect(result.visible, [(provider: 'nous', model: 'hermes-4-405b')]);
    });

    test('a hidden model is hidden even when its provider is shown', () {
      final result = filterModelPickerChoices(
        choices,
        automaticallyConfigured: inventory.automaticallyConfiguredSlugs,
        visibility: ModelPickerVisibility.empty
            .withProvider('nous', ProviderVisibility.show)
            .withModelHidden('nous', 'hermes-4-405b', true),
      );
      expect(result.visible, [(provider: 'custom:halogen', model: 'chat-llm')]);
    });

    test('the pinned model survives every hide', () {
      const pinned = (provider: 'custom:halogen', model: 'chat-llm');
      final result = filterModelPickerChoices(
        choices,
        automaticallyConfigured: inventory.automaticallyConfiguredSlugs,
        visibility: ModelPickerVisibility.empty
            .withProvider('custom:halogen', ProviderVisibility.hide)
            .withModelHidden('custom:halogen', 'chat-llm', true),
        pinned: pinned,
      );
      expect(result.visible, [pinned]);
      expect(result.hiddenByUser, isFalse);
    });

    test('hiding everything is reported, not replaced by the full list', () {
      final result = filterModelPickerChoices(
        choices,
        automaticallyConfigured: inventory.automaticallyConfiguredSlugs,
        visibility: ModelPickerVisibility.empty.withProvider(
          'custom:halogen',
          ProviderVisibility.hide,
        ),
      );
      expect(result.visible, isEmpty);
      expect(result.hiddenByUser, isTrue);
    });

    test('a legacy answer with no flags shows everything', () {
      final result = filterModelPickerChoices(const [
        (provider: 'a', model: 'x'),
        (provider: 'b', model: 'y'),
      ], automaticallyConfigured: const {});
      expect(result.visible, hasLength(2));
    });

    test('a configured provider with no models shows only the pinned row', () {
      const pinned = (provider: 'nous', model: 'ghost-a');
      final result = filterModelPickerChoices(
        const [pinned, (provider: 'nous', model: 'ghost-b')],
        automaticallyConfigured: const {'custom:empty'},
        pinned: pinned,
      );
      expect(result.visible, [pinned]);
    });
  });

  group('ModelPickerVisibilityStore', () {
    setUp(() => SharedPreferences.setMockInitialValues({}));

    test('round-trips per connection and profile', () async {
      final prefs = await SharedPreferences.getInstance();
      final home = _conn(profile: 'work');
      final other = _conn();
      final visibility = ModelPickerVisibility.empty
          .withProvider('nous', ProviderVisibility.show)
          .withProvider('copilot', ProviderVisibility.hide)
          .withModelHidden('nous', 'hermes-4-70b', true);
      await ModelPickerVisibilityStore.save(
        prefs,
        ModelPickerVisibilityStore.identityOf(home),
        visibility,
      );

      final read = ModelPickerVisibilityStore.read(
        prefs,
        ModelPickerVisibilityStore.identityOf(home),
      );
      expect(read.providers, {
        'nous': ProviderVisibility.show,
        'copilot': ProviderVisibility.hide,
      });
      expect(read.isModelHidden('nous', 'hermes-4-70b'), isTrue);
      // Another profile on the same connection starts from Automatic.
      expect(
        ModelPickerVisibilityStore.read(
          prefs,
          ModelPickerVisibilityStore.identityOf(other),
        ).isEmpty,
        isTrue,
      );
      // A host edit keeps the identity.
      expect(
        ModelPickerVisibilityStore.identityOf(home),
        ModelPickerVisibilityStore.identityOf(
          _conn(host: 'new-host', profile: 'work'),
        ),
      );

      // Back to Automatic removes the key entirely.
      await ModelPickerVisibilityStore.save(
        prefs,
        ModelPickerVisibilityStore.identityOf(home),
        ModelPickerVisibility.empty,
      );
      expect(
        prefs.getKeys().where((k) => k.startsWith('model_picker_visibility')),
        isEmpty,
      );
    });

    test('corrupt or partial values fall back safely', () async {
      final identity = ModelPickerVisibilityStore.identityOf(_conn());
      SharedPreferences.setMockInitialValues({
        ModelPickerVisibilityStore.keyFor(identity): '{not json',
      });
      var prefs = await SharedPreferences.getInstance();
      expect(ModelPickerVisibilityStore.read(prefs, identity).isEmpty, isTrue);

      SharedPreferences.setMockInitialValues({
        ModelPickerVisibilityStore.keyFor(identity): jsonEncode({
          'providers': {'nous': 'show', 'x': 'sideways', '': 'hide'},
          'hidden_models': [
            ['nous', 'm'],
            ['bad'],
            [1, 2],
          ],
        }),
      });
      prefs = await SharedPreferences.getInstance();
      final read = ModelPickerVisibilityStore.read(prefs, identity);
      expect(read.providers, {'nous': ProviderVisibility.show});
      expect(read.hiddenModels, {(provider: 'nous', model: 'm')});
    });

    test('forgetting a provider drops its hidden models too', () {
      final visibility = ModelPickerVisibility.empty
          .withProvider('gone', ProviderVisibility.show)
          .withModelHidden('gone', 'm', true)
          .withModelHidden('kept', 'm', true);
      final next = visibility.forgetProvider('gone');
      expect(next.providers, isEmpty);
      expect(next.hiddenModels, {(provider: 'kept', model: 'm')});
    });
  });

  group('explicit_only confirmation', () {
    DashboardClient dashboard(
      String? openApi, {
      List<Uri>? requests,
      int status = 200,
    }) => DashboardClient(
      host: '10.0.0.5',
      proxied: true,
      httpClient: MockClient((request) async {
        requests?.add(request.url);
        if (request.url.path == '/openapi.json') {
          return openApi == null
              ? http.Response('not found', 404)
              : http.Response(openApi, status);
        }
        if (request.url.path == '/api/model/options') {
          return http.Response(
            jsonEncode(
              request.url.queryParameters['explicit_only'] == '1'
                  ? _explicit()
                  : _unfiltered(),
            ),
            200,
          );
        }
        return http.Response('{}', 200);
      }),
    );

    test('the current dashboard schema confirms explicit_only', () async {
      final requests = <Uri>[];
      final client = dashboard(currentDashboardOpenApi, requests: requests);
      expect(await client.confirmsExplicitModelOptions(), isTrue);
      // Kept for a while: a second picker open does not refetch the schema.
      expect(await client.confirmsExplicitModelOptions(), isTrue);
      expect(requests.where((u) => u.path == '/openapi.json'), hasLength(1));
    });

    test('an older or unreachable schema does not confirm it', () async {
      expect(
        await dashboard(olderDashboardOpenApi).confirmsExplicitModelOptions(),
        isFalse,
      );
      expect(await dashboard(null).confirmsExplicitModelOptions(), isFalse);
      expect(
        await dashboard('not json').confirmsExplicitModelOptions(),
        isFalse,
      );
    });

    test('the API server is never trusted', () async {
      final api = ApiClient(
        baseUrl: 'http://api.fixture:8642',
        apiKey: 'k',
        httpClient: MockClient((_) async => http.Response('{}', 200)),
      );
      expect(await api.confirmsExplicitModelOptions(), isFalse);
    });

    test('a confirmed dashboard keeps ambient credentials out unless '
        'the user shows them', () async {
      final requests = <Uri>[];
      final client = dashboard(currentDashboardOpenApi, requests: requests);
      final plain = await loadModelPickerInventory(
        ModelPickerSource.dashboard(client),
      );
      expect(plain.explicitFilterConfirmed, isTrue);
      expect(plain.providers.map((p) => p.slug), ['custom:halogen', 'nous']);
      expect(
        requests.where((u) => u.path == '/api/model/options'),
        hasLength(1),
      );

      final shown = await loadModelPickerInventory(
        ModelPickerSource.dashboard(client),
        visibility: ModelPickerVisibility.empty.withProvider(
          'copilot',
          ProviderVisibility.show,
        ),
      );
      expect(shown.providers.map((p) => p.slug), [
        'custom:halogen',
        'nous',
        'copilot',
      ]);
      // Added, but only the user's Show makes it visible.
      expect(shown.automaticallyConfiguredSlugs, {'custom:halogen', 'nous'});
    });

    test('an older dashboard answers unfiltered and is not trusted', () async {
      final inventory = await loadModelPickerInventory(
        ModelPickerSource.dashboard(
          DashboardClient(
            host: '10.0.0.5',
            proxied: true,
            httpClient: MockClient((request) async {
              if (request.url.path == '/openapi.json') {
                return http.Response(olderDashboardOpenApi, 200);
              }
              // Ignores explicit_only, as older hosts do.
              return http.Response(jsonEncode(_unfiltered()), 200);
            }),
          ),
        ),
      );
      expect(inventory.explicitFilterConfirmed, isFalse);
      expect(inventory.providers, hasLength(4));
      expect(inventory.automaticallyConfiguredSlugs, {'custom:halogen'});
    });
  });
}
