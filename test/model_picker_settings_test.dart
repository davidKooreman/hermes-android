// Model picker settings in Classic and NextGen Settings: placement, lazy
// discovery, provider hints, persistence and per-model hiding.
import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:hermes_android/core/screens/model_picker_settings_screen.dart';
import 'package:hermes_android/core/services/model_picker_visibility.dart';
import 'package:hermes_android/core/settings/settings_browser.dart';
import 'package:hermes_android/l10n/app_localizations.dart';
import 'package:hermes_android/nextgen/nextgen_preferences.dart';
import 'package:http/http.dart' as http;
import 'package:shared_preferences/shared_preferences.dart';

import 'support/model_options_openapi.dart';
import 'support/settings_fixture.dart';

final _en = lookupAppLocalizations(const Locale('en'));

List<Map<String, Object>> _rows() => [
  {
    'slug': 'custom:halogen',
    'name': 'Halogen',
    'models': ['chat-a', 'util-model'],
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
    'slug': 'copilot',
    'name': 'GitHub Copilot',
    'models': ['gpt-5'],
    'is_user_defined': false,
    'is_current': false,
    'authenticated': true,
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
];

class _Gateway {
  _Gateway(this.openApi);
  final String openApi;
  final requests = <Uri>[];

  Future<http.Response> reply(http.Request request) async {
    requests.add(request.url);
    final path = request.url.path;
    if (path == '/' || path.isEmpty) {
      return http.Response(
        '<html>window.__HERMES_SESSION_TOKEN__="fixture-token";</html>',
        200,
      );
    }
    if (path.endsWith('/openapi.json')) return http.Response(openApi, 200);
    if (path.endsWith('/model/options')) {
      final explicit =
          openApi == currentDashboardOpenApi &&
          request.url.queryParameters['explicit_only'] == '1';
      return http.Response(
        jsonEncode({
          'providers': [
            for (final row in _rows())
              if (!explicit ||
                  const {'custom:halogen', 'nous'}.contains(row['slug']))
                row,
          ],
        }),
        200,
      );
    }
    return http.Response('{}', 503);
  }

  Iterable<Uri> get modelReads => requests.where(
    (u) => u.path.endsWith('/model/options') || u.path.endsWith('openapi.json'),
  );
}

Future<SettingsFixture> _fixture(
  _Gateway gateway, {
  Map<String, Object> prefs = const {},
}) async {
  SharedPreferences.setMockInitialValues(prefs);
  SettingsFixture.platforms();
  final fixture = SettingsFixture(
    await SharedPreferences.getInstance(),
    id: 'picker-settings',
    reply: gateway.reply,
  );
  return fixture;
}

String _identity(SettingsFixture fixture) =>
    ModelPickerVisibilityStore.identityOf(fixture.connection);

ModelPickerVisibility _saved(SettingsFixture fixture) =>
    ModelPickerVisibilityStore.read(fixture.prefs, _identity(fixture));

Future<void> _openFromSettings(
  WidgetTester tester,
  SettingsFixture fixture,
  _Gateway gateway,
  SettingsMode mode, {
  double scale = 1,
  Locale locale = const Locale('en'),
}) async {
  await tester.pumpWidget(
    fixture.app(
      mode,
      category: SettingsCategory.connections,
      scale: scale,
      locale: locale,
    ),
  );
  await tester.pumpAndSettle();
  final entry = find.byKey(
    ValueKey(
      mode == SettingsMode.nextgen
          ? 'ng-settings-model-picker'
          : 'model-picker-settings',
    ),
  );
  await tester.scrollUntilVisible(
    entry,
    200,
    scrollable: find.byType(Scrollable).first,
  );
  await tester.pumpAndSettle();
  // Settings itself performs no model discovery.
  expect(gateway.modelReads, isEmpty);
  await tester.tap(entry);
  await tester.pumpAndSettle();
  expect(find.byType(ModelPickerSettingsScreen), findsOneWidget);
}

Finder _chip(String slug, ProviderVisibility choice) =>
    find.byKey(ValueKey('model-picker-provider-$slug-${choice.name}'));

void main() {
  setUp(() {
    NextGenLook.instance
      ..themeMode = ThemeMode.light
      ..accent = NgAccent.blue
      ..pureBlack = false
      ..glow = true;
  });

  for (final mode in SettingsMode.values) {
    testWidgets('${mode.name}: lists every provider with hints and persists '
        'Show/Hide across reopening', (tester) async {
      final gateway = _Gateway(currentDashboardOpenApi);
      final fixture = await _fixture(gateway);
      addTearDown(fixture.dispose);
      await _openFromSettings(tester, fixture, gateway, mode);

      expect(find.byKey(const ValueKey('model-picker-confirmed')), findsOne);
      // The settings list every provider, including the borrowed Copilot
      // login the explicit_only answer leaves out.
      Future<String> hint(String slug) async {
        final finder = find.byKey(ValueKey('model-picker-hint-$slug'));
        await tester.scrollUntilVisible(
          finder,
          200,
          scrollable: find.byType(Scrollable).first,
        );
        return tester.widget<Text>(finder).data!;
      }

      expect(
        await hint('custom:halogen'),
        contains(_en.model_picker_hint_custom),
      );
      expect(await hint('nous'), contains(_en.model_picker_hint_configured));
      expect(await hint('nous'), contains(_en.model_picker_auto_shown));
      expect(
        await hint('copilot'),
        contains(_en.model_picker_hint_unconfirmed),
      );
      expect(await hint('copilot'), contains(_en.model_picker_auto_hidden));
      expect(
        await hint('deepseek'),
        contains(_en.model_picker_hint_not_signed_in),
      );

      await tester.ensureVisible(_chip('copilot', ProviderVisibility.show));
      await tester.tap(_chip('copilot', ProviderVisibility.show));
      await tester.pumpAndSettle();
      await tester.ensureVisible(_chip('nous', ProviderVisibility.hide));
      await tester.tap(_chip('nous', ProviderVisibility.hide));
      await tester.pumpAndSettle();
      expect(_saved(fixture).providers, {
        'copilot': ProviderVisibility.show,
        'nous': ProviderVisibility.hide,
      });

      // Survives leaving and reopening (and a restart: it is preferences).
      await tester.pageBack();
      await tester.pumpAndSettle();
      final reopened = find.byKey(
        ValueKey(
          mode == SettingsMode.nextgen
              ? 'ng-settings-model-picker'
              : 'model-picker-settings',
        ),
      );
      await tester.tap(reopened);
      await tester.pumpAndSettle();
      await tester.scrollUntilVisible(
        _chip('copilot', ProviderVisibility.show),
        200,
        scrollable: find.byType(Scrollable).first,
      );
      expect(
        tester
            .widget<ChoiceChip>(_chip('copilot', ProviderVisibility.show))
            .selected,
        isTrue,
      );

      // Automatic again removes the override.
      await tester.ensureVisible(
        _chip('copilot', ProviderVisibility.automatic),
      );
      await tester.pumpAndSettle();
      await tester.tap(_chip('copilot', ProviderVisibility.automatic));
      await tester.pumpAndSettle();
      expect(_saved(fixture).providers, {'nous': ProviderVisibility.hide});
      expect(tester.takeException(), isNull);
    });

    testWidgets('${mode.name}: hides individual models', (tester) async {
      final gateway = _Gateway(currentDashboardOpenApi);
      final fixture = await _fixture(gateway);
      addTearDown(fixture.dispose);
      await _openFromSettings(tester, fixture, gateway, mode);

      await tester.tap(
        find.byKey(const ValueKey('model-picker-models-custom:halogen')),
      );
      await tester.pumpAndSettle();
      final row = find.byKey(
        const ValueKey('model-picker-model-custom:halogen/util-model'),
      );
      expect(tester.widget<SwitchListTile>(row).value, isTrue);
      await tester.tap(row);
      await tester.pumpAndSettle();
      expect(tester.widget<SwitchListTile>(row).value, isFalse);
      expect(
        _saved(fixture).isModelHidden('custom:halogen', 'util-model'),
        isTrue,
      );

      await tester.pageBack();
      await tester.pumpAndSettle();
      expect(
        find.textContaining(_en.model_picker_hidden_count(1)),
        findsOneWidget,
      );
    });

    testWidgets('${mode.name}: an unconfirmed server explains the safe '
        'default, and a vanished provider can be forgotten', (tester) async {
      final gateway = _Gateway(olderDashboardOpenApi);
      final placeholder = await _fixture(gateway);
      final identity = _identity(placeholder);
      placeholder.dispose();
      final fixture = await _fixture(
        gateway,
        prefs: {
          ModelPickerVisibilityStore.keyFor(identity): jsonEncode(
            ModelPickerVisibility.empty
                .withProvider('gone', ProviderVisibility.show)
                .withModelHidden('gone', 'old-model', true)
                .withProvider('nous', ProviderVisibility.show)
                .toJson(),
          ),
        },
      );
      addTearDown(fixture.dispose);
      await _openFromSettings(tester, fixture, gateway, mode);

      expect(find.byKey(const ValueKey('model-picker-unconfirmed')), findsOne);
      expect(
        tester
            .widget<Text>(find.byKey(const ValueKey('model-picker-hint-nous')))
            .data,
        contains(_en.model_picker_hint_unconfirmed),
      );
      final forget = find.byKey(const ValueKey('model-picker-forget-gone'));
      await tester.scrollUntilVisible(
        forget,
        200,
        scrollable: find.byType(Scrollable).first,
      );
      await tester.tap(forget);
      await tester.pumpAndSettle();
      expect(
        find.byKey(const ValueKey('model-picker-missing-gone')),
        findsNothing,
      );
      final saved = _saved(fixture);
      expect(saved.providers, {'nous': ProviderVisibility.show});
      expect(saved.hiddenModels, isEmpty);
    });
  }

  for (final mode in SettingsMode.values) {
    testWidgets('${mode.name}: page fits 320 px at 2x German text', (
      tester,
    ) async {
      tester.view.physicalSize = const Size(320, 720);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.reset);
      final gateway = _Gateway(currentDashboardOpenApi);
      final fixture = await _fixture(gateway);
      addTearDown(fixture.dispose);
      await _openFromSettings(
        tester,
        fixture,
        gateway,
        mode,
        scale: 2,
        locale: const Locale('de'),
      );
      final de = lookupAppLocalizations(const Locale('de'));
      expect(find.text(de.model_picker_settings_title), findsWidgets);
      final list = find.byKey(const ValueKey('model-picker-settings-list'));
      for (var i = 0; i < 8; i++) {
        await tester.drag(list, const Offset(0, -300));
        await tester.pumpAndSettle();
        expect(tester.takeException(), isNull);
      }
      // ngL is global: leave English for the next test.
      await tester.pumpWidget(fixture.app(mode));
      await tester.pumpAndSettle();
    });
  }
}
