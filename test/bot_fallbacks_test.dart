// Fallback models per agent: the config API scoped to the agent's own
// profile, the list in New agent and Edit profile, and Advanced's first
// field label (Clone from profile) drawn clear of the tile's clip.
import 'dart:async';
import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:hermes_android/core/models/fallback_config.dart';
import 'package:hermes_android/core/screens/bot_profile_forms.dart';
import 'package:hermes_android/core/services/connection_manager.dart';
import 'package:hermes_android/core/services/remote_workspace.dart';
import 'package:hermes_android/l10n/app_localizations.dart';
import 'package:hermes_android/nextgen/nextgen_preferences.dart';
import 'package:hermes_android/nextgen/theme/nextgen_theme.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';

import 'support/fallback_config_contract.dart';

/// The form on a pushed route over a blank home, as the app shows it: a
/// finished form pops back to the home.
Future<void> _show(WidgetTester tester, Widget form) async {
  final nav = GlobalKey<NavigatorState>();
  await tester.pumpWidget(
    MaterialApp(
      navigatorKey: nav,
      theme: nextGenTheme(Brightness.light, NextGenLook.instance),
      localizationsDelegates: AppLocalizations.localizationsDelegates,
      supportedLocales: AppLocalizations.supportedLocales,
      home: const Scaffold(body: SizedBox()),
    ),
  );
  unawaited(
    nav.currentState!.push(
      MaterialPageRoute<void>(builder: (_) => Scaffold(body: form)),
    ),
  );
  await tester.pumpAndSettle();
}

FallbackEntry _e(String provider, String model, [Map<String, dynamic>? x]) =>
    FallbackEntry({'provider': provider, 'model': model, ...?x});

/// A store over an in-memory list, recording what was saved.
class _Store {
  _Store([List<FallbackEntry> initial = const [], this.failLoad = false])
    : saved = List.of(initial);

  List<FallbackEntry> saved;
  final bool failLoad;
  final saves = <(String, List<FallbackEntry>, FallbackConfig?)>[];
  final loads = <String>[];

  FallbackConfig _config() => FallbackConfig.fromConfig({
    'fallback_providers': [for (final e in saved) e.toJson()],
  });

  BotFallbackStore get store => BotFallbackStore(
    load: (profile) async {
      loads.add(profile);
      if (failLoad) throw const FormatException('unavailable');
      return _config();
    },
    save: (profile, entries, before) async {
      saves.add((profile, entries, before));
      saved = List.of(entries);
      return true;
    },
  );
}

/// A wheel that answers with each queued pick in turn.
BotModelPicker _wheel(List<({String provider, String model})> picks) {
  var next = 0;
  return (context, {provider, model}) async =>
      next < picks.length ? picks[next++] : null;
}

void main() {
  group('DashboardClient names the agent profile', () {
    test('reads and writes fallback_providers on the given profile', () async {
      final seen = <http.Request>[];
      final client = DashboardClient(
        host: 'dashboard.test',
        proxied: true,
        gatewayProfile: 'selected',
        httpClient: MockClient((request) async {
          seen.add(request);
          if (request.url.path == '/openapi.json') {
            return http.Response(jsonEncode(fallbackConfigSchema()), 200);
          }
          if (request.url.path == '/api/config' && request.method == 'GET') {
            return http.Response(
              jsonEncode({
                'fallback_providers': [
                  {'provider': 'openai', 'model': 'gpt-5.2'},
                ],
              }),
              200,
              headers: {'content-type': 'application/json'},
            );
          }
          return http.Response(
            jsonEncode({'ok': true}),
            200,
            headers: {'content-type': 'application/json'},
          );
        }),
      );
      final config = await client.getFallbackConfig(profile: 'researcher');
      expect(config.entries.single.model, 'gpt-5.2');
      expect(
        await client.setFallbackProviders([
          _e('anthropic', 'claude-sonnet-4-5'),
        ], profile: 'researcher'),
        isTrue,
      );
      final get = seen.firstWhere(
        (r) => r.url.path == '/api/config' && r.method == 'GET',
      );
      expect(get.url.queryParameters, {
        'profile': 'researcher',
        'include_defaults': 'false',
      });
      final put = seen.firstWhere((r) => r.method == 'PUT');
      final body = jsonDecode(put.body) as Map;
      expect(body['profile'], 'researcher');
      expect(body['config'], {
        'fallback_providers': [
          {'provider': 'anthropic', 'model': 'claude-sonnet-4-5'},
        ],
      });
    });

    test('an agent profile needs a host that declares the profile query', () {
      final schema = fallbackConfigSchema();
      (schema['paths']['/api/config']['get']['parameters'] as List).removeAt(0);
      final client = DashboardClient(
        host: 'dashboard.test',
        proxied: true,
        httpClient: MockClient((request) async {
          if (request.url.path == '/openapi.json') {
            return http.Response(jsonEncode(schema), 200);
          }
          fail('no config request may be sent: ${request.url}');
        }),
      );
      expect(
        client.getFallbackConfig(profile: 'researcher'),
        throwsA(isA<FormatException>()),
      );
    });
  });

  group('New agent', () {
    testWidgets('fallbacks are picked on the wheel, ordered and sent with '
        'the draft', (tester) async {
      tester.view.physicalSize = const Size(900, 2600);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.reset);
      BotCreateDraft? sent;
      await _show(
        tester,
        BotCreateForm(
          roster: const [],
          pickModel: _wheel([
            (provider: 'anthropic', model: 'claude-sonnet-4-5'),
            (provider: 'openai', model: 'gpt-5.2'),
            (provider: 'openai', model: 'gpt-5.2'), // duplicate: ignored
          ]),
          fallbacks: _Store().store,
          onSubmit: (draft) async {
            sent = draft;
            return const BotFormDone();
          },
        ),
      );
      await tester.enterText(find.byKey(const Key('bots-new-name')), 'scout');
      await tester.tap(find.byKey(const Key('bots-new-advanced')));
      await tester.pumpAndSettle();
      expect(find.byKey(const Key('bots-fallbacks')), findsOneWidget);
      for (var i = 0; i < 3; i++) {
        await tester.ensureVisible(find.byKey(const Key('bots-fallback-add')));
        await tester.tap(find.byKey(const Key('bots-fallback-add')));
        await tester.pumpAndSettle();
      }
      expect(find.byKey(const Key('bots-fallback-1')), findsOneWidget);
      expect(find.byKey(const Key('bots-fallback-2')), findsNothing);
      // OpenAI first.
      await tester.tap(find.byKey(const Key('bots-fallback-up-1')));
      await tester.pumpAndSettle();
      await tester.ensureVisible(find.byKey(const Key('bots-form-save')));
      await tester.tap(find.byKey(const Key('bots-form-save')));
      await tester.pumpAndSettle();
      expect(
        [for (final e in sent!.fallbacks) '${e.provider}/${e.model}'],
        ['openai/gpt-5.2', 'anthropic/claude-sonnet-4-5'],
      );
    });

    testWidgets('no store, no fallback section', (tester) async {
      await _show(
        tester,
        BotCreateForm(
          roster: const [],
          pickModel: _wheel(const []),
          onSubmit: (_) async => const BotFormDone(),
        ),
      );
      await tester.tap(find.byKey(const Key('bots-new-advanced')));
      await tester.pumpAndSettle();
      expect(find.byKey(const Key('bots-fallbacks')), findsNothing);
    });

    testWidgets('Clone from profile is drawn below the Advanced header, not '
        'clipped by it', (tester) async {
      tester.view.physicalSize = const Size(900, 2000);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.reset);
      await _show(
        tester,
        BotCreateForm(
          roster: const [],
          onSubmit: (_) async => const BotFormDone(),
        ),
      );
      await tester.ensureVisible(find.byKey(const Key('bots-new-advanced')));
      await tester.tap(find.byKey(const Key('bots-new-advanced')));
      await tester.pumpAndSettle();
      final header = tester.getRect(
        find
            .descendant(
              of: find.byKey(const Key('bots-new-advanced')),
              matching: find.byType(ListTile),
            )
            .first,
      );
      final label = tester.getRect(find.text('Clone from profile'));
      final field = tester.getRect(find.byKey(const Key('bots-new-clone')));
      // The floating label rides above the field's top border; it must clear
      // the header, or the tile's clip cuts it off.
      expect(label.top, greaterThan(header.bottom));
      expect(label.top, lessThan(field.top));
      final clip = tester.getRect(
        find
            .ancestor(
              of: find.byKey(const Key('bots-new-clone')),
              matching: find.byType(ClipRect),
            )
            .first,
      );
      expect(label.top, greaterThanOrEqualTo(clip.top));
    });
  });

  group('Edit profile', () {
    final bot = BotRosterProfile.fromJson({
      'name': 'scout',
      'description': 'Finds things',
      'is_default': false,
    });

    Future<BotProfileDescription> advanced() async =>
        BotProfileDescription.fromJson({
          'description': 'Finds things',
          'soul': '# scout',
          'model': {'provider': 'nous', 'default': 'hermes-4-405b'},
        });

    Future<void> open(
      WidgetTester tester,
      _Store store,
      void Function(BotProfileEdit) onEdit, {
      BotModelPicker? wheel,
    }) async {
      tester.view.physicalSize = const Size(900, 2600);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.reset);
      await _show(
        tester,
        BotEditForm(
          bot: bot,
          image: null,
          loadAdvanced: advanced,
          confirm: (_, _, _) async => true,
          pickModel: wheel ?? _wheel(const []),
          fallbacks: store.store,
          onSubmit: (edit) async {
            onEdit(edit);
            return const BotFormDone();
          },
        ),
      );
      await tester.tap(find.byKey(const Key('bots-edit-advanced')));
      await tester.pumpAndSettle();
    }

    testWidgets('loads the agent\'s own list and sends only a change', (
      tester,
    ) async {
      final store = _Store([
        _e('openai', 'gpt-5.2'),
        _e('anthropic', 'claude-sonnet-4-5'),
      ]);
      BotProfileEdit? edit;
      await open(
        tester,
        store,
        (e) => edit = e,
        wheel: _wheel([(provider: 'nous', model: 'hermes-4-405b')]),
      );
      expect(store.loads, ['scout']);
      expect(find.text('gpt-5.2'), findsOneWidget);
      expect(find.text('claude-sonnet-4-5'), findsOneWidget);

      // Unchanged: nothing to save.
      await tester.ensureVisible(find.byKey(const Key('bots-form-save')));
      await tester.tap(find.byKey(const Key('bots-form-save')));
      await tester.pumpAndSettle();
      expect(edit!.fallbacks, isNull);

      await open(
        tester,
        store,
        (e) => edit = e,
        wheel: _wheel([(provider: 'nous', model: 'hermes-4-405b')]),
      );
      await tester.ensureVisible(
        find.byKey(const Key('bots-fallback-remove-0')),
      );
      await tester.tap(find.byKey(const Key('bots-fallback-remove-0')));
      await tester.pumpAndSettle();
      await tester.ensureVisible(find.byKey(const Key('bots-fallback-add')));
      await tester.tap(find.byKey(const Key('bots-fallback-add')));
      await tester.pumpAndSettle();
      await tester.ensureVisible(find.byKey(const Key('bots-form-save')));
      await tester.tap(find.byKey(const Key('bots-form-save')));
      await tester.pumpAndSettle();
      expect(
        [for (final e in edit!.fallbacks!) '${e.provider}/${e.model}'],
        ['anthropic/claude-sonnet-4-5', 'nous/hermes-4-405b'],
      );
      expect(edit!.fallbacksBefore!.entries, hasLength(2));
    });

    testWidgets('an entry with routing details keeps them and says it is '
        'edited on the host', (tester) async {
      final store = _Store([
        _e('custom', 'local-qwen', {'base_url': r'${LOCAL_URL}'}),
      ]);
      BotProfileEdit? edit;
      await open(tester, store, (e) => edit = e);
      expect(
        find.textContaining('Edit this provider/model on the host'),
        findsOneWidget,
      );
      await tester.ensureVisible(find.byKey(const Key('bots-form-save')));
      await tester.tap(find.byKey(const Key('bots-form-save')));
      await tester.pumpAndSettle();
      expect(edit!.fallbacks, isNull);
    });

    testWidgets('a list that cannot be read says so and saves nothing', (
      tester,
    ) async {
      BotProfileEdit? edit;
      await open(tester, _Store(const [], true), (e) => edit = e);
      expect(
        find.byKey(const Key('bots-fallbacks-unavailable')),
        findsOneWidget,
      );
      expect(find.byKey(const Key('bots-fallback-add')), findsNothing);
      await tester.ensureVisible(find.byKey(const Key('bots-form-save')));
      await tester.tap(find.byKey(const Key('bots-form-save')));
      await tester.pumpAndSettle();
      expect(edit!.fallbacks, isNull);
    });
  });
}
