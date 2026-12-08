import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:hermes_android/core/widgets/fallback_models.dart';

import 'support/fallback_config_contract.dart';
import 'support/fallback_model_fixture.dart';
import 'support/l10n_test_utils.dart';

Finder control(String id) => find.byKey(ValueKey(id));
Finder row(int i) => control('fallback-row-$i');
Finder picker(int i, int which) => find
    .descendant(
      of: row(i),
      matching: find.byType(DropdownButtonFormField<String>),
    )
    .at(which);
Future<void> reveal(WidgetTester tester, Finder finder) async {
  await tester.ensureVisible(finder);
  await tester.pumpAndSettle();
}

Future<void> tap(WidgetTester tester, Finder finder) async {
  await reveal(tester, finder);
  await tester.tap(finder);
  await tester.pumpAndSettle();
}

Future<void> choose(WidgetTester tester, int i, int which, String value) async {
  await tap(tester, picker(i, which));
  await tester.tap(find.text(value).last);
  await tester.pumpAndSettle();
}

Future<void> mount(WidgetTester tester, FallbackFixture fixture) async {
  await tester.pumpWidget(
    testAppWithL10n(
      Scaffold(
        body: SingleChildScrollView(
          child: FallbackModels(client: fixture.client),
        ),
      ),
    ),
  );
  await tester.pumpAndSettle();
}

bool saveEnabled(WidgetTester tester) =>
    tester.widget<FilledButton>(control('fallback-save')).onPressed != null;

void main() {
  testWidgets(
    'initial empty: add is draft-only and complete selections must be saved explicitly',
    (tester) async {
      final fixture = FallbackFixture();
      addTearDown(fixture.client.close);
      await mount(tester, fixture);
      expect(find.text('No entries in this fallback list.'), findsOneWidget);
      expect(fixture.writes, isEmpty);
      await tap(tester, control('fallback-add'));
      expect(saveEnabled(tester), isFalse);
      await choose(tester, 0, 0, 'other');
      expect(saveEnabled(tester), isFalse);
      await choose(tester, 0, 1, 'other-2');
      expect(fixture.writes, isEmpty);
      await tap(tester, control('fallback-save'));
      expect(fixture.writes.single, {
        'config': {
          'fallback_providers': [
            {'provider': 'other', 'model': 'other-2'},
          ],
        },
        'profile': 'research & development',
      });
      expect(fixture.configReads, 2);
      expect(find.text('Fallback list saved and verified.'), findsOneWidget);
      for (final request in fixture.requests.where((r) => r.method == 'GET')) {
        if (request.url.path.endsWith('/openapi.json')) {
          expect(request.url.path, '/proxy/openapi.json');
          expect(request.url.queryParameters, isEmpty);
          continue;
        }
        expect(request.url.path, startsWith('/proxy/api/'));
        expect(
          request.url.queryParameters['profile'],
          'research & development',
        );
        if (request.url.path.endsWith('/config')) {
          expect(request.url.queryParameters['include_defaults'], 'false');
        }
      }
    },
  );

  testWidgets(
    'populated: change model and provider, add, reorder both ways and delete final row',
    (tester) async {
      final fixture = FallbackFixture()
        ..config = {
          'fallback_providers': [
            {'provider': 'openai', 'model': 'old'},
          ],
        };
      addTearDown(fixture.client.close);
      await mount(tester, fixture);
      await choose(tester, 0, 1, 'new');
      await tap(tester, control('fallback-save'));
      expect(
        (fixture.config['fallback_providers'] as List).single['model'],
        'new',
      );
      await choose(tester, 0, 0, 'other');
      expect(saveEnabled(tester), isFalse);
      await choose(tester, 0, 1, 'other-1');
      await tap(tester, control('fallback-add'));
      await choose(tester, 1, 0, 'openai');
      await choose(tester, 1, 1, 'old');
      await tap(tester, control('fallback-up-1'));
      expect(
        find.descendant(of: row(0), matching: find.text('openai')),
        findsWidgets,
      );
      await tap(tester, control('fallback-down-0'));
      await tap(tester, control('fallback-save'));
      expect(fixture.config['fallback_providers'], [
        {'provider': 'other', 'model': 'other-1'},
        {'provider': 'openai', 'model': 'old'},
      ]);
      await tap(tester, control('fallback-delete-0'));
      await tap(tester, control('fallback-save'));
      expect(fixture.config['fallback_providers'], [
        {'provider': 'openai', 'model': 'old'},
      ]);
      await tap(tester, control('fallback-delete-0'));
      await tap(tester, control('fallback-save'));
      expect(fixture.config['fallback_providers'], isEmpty);
      expect(find.text('Fallback list saved and verified.'), findsOneWidget);
      expect(fixture.modelWrites, isEmpty);
    },
  );

  testWidgets(
    'unknown pair, custom/secret metadata and legacy are preserved, never displayed',
    (tester) async {
      final metadata = <String, dynamic>{
        'provider': 'openai',
        'model': 'private-model',
        'base_url': 'https://private.invalid/v1/',
        'api_key': r'${RAW_SECRET}',
        'key_env': 'FALLBACK_SECRET',
        'api_key_env': 'ALIAS_SECRET',
        'future': {
          'raw': [null, true, 3, 'preserve me'],
        },
      };
      final unknown = {
        'provider': 'retired-provider',
        'model': 'retired-model',
      };
      final legacy = {
        'provider': 'legacy',
        'model': 'legacy-model',
        'api_key': 'legacy-secret',
      };
      final fixture = FallbackFixture()
        ..config = {
          'fallback_providers': [
            metadata,
            unknown,
            {'provider': 'openai', 'model': 'unlisted-model'},
          ],
          'fallback_model': legacy,
          'unrelated': {'api_key': 'unrelated-secret'},
        };
      addTearDown(fixture.client.close);
      await mount(tester, fixture);
      expect(
        find.descendant(
          of: row(0),
          matching: find.byType(DropdownButtonFormField<String>),
        ),
        findsNothing,
      );
      expect(find.text('retired-provider / retired-model'), findsOneWidget);
      expect(
        find.descendant(of: row(2), matching: find.text('unlisted-model')),
        findsWidgets,
      );
      for (final secret in [
        'private.invalid',
        r'${RAW_SECRET}',
        'FALLBACK_SECRET',
        'ALIAS_SECRET',
        'legacy-secret',
        'unrelated-secret',
      ]) {
        expect(find.textContaining(secret), findsNothing);
      }
      await tap(tester, control('fallback-up-1'));
      await tap(tester, control('fallback-save'));
      expect(fixture.config['fallback_providers'], [
        unknown,
        metadata,
        {'provider': 'openai', 'model': 'unlisted-model'},
      ]);
      expect(fixture.writes.single['config'], {
        'fallback_providers': fixture.config['fallback_providers'],
      });
      expect(fixture.config['fallback_model'], legacy);
      for (var i = 0; i < 3; i++) {
        await tap(tester, control('fallback-delete-0'));
      }
      await tap(tester, control('fallback-save'));
      expect(fixture.config['fallback_providers'], isEmpty);
      expect(fixture.config['fallback_model'], legacy);
      expect(find.text('Legacy fallbacks (read-only)'), findsOneWidget);
      expect(find.text('legacy / legacy-model'), findsOneWidget);
      expect(
        find.textContaining('even when the list above is empty'),
        findsOneWidget,
      );
      expect(tester.takeException(), isNull);
    },
  );

  for (final mode in [
    'rejected',
    'ignored',
    'metadata changed',
    'legacy changed',
  ]) {
    testWidgets(
      '$mode fails verification without losing draft or announcing success',
      (tester) async {
        final fixture = FallbackFixture()
          ..config = {
            'fallback_providers': [
              {'provider': 'openai', 'model': 'old'},
              {
                'provider': 'custom',
                'model': 'secret-model',
                'api_key': r'${KEY}',
              },
            ],
            'fallback_model': {'provider': 'legacy', 'model': 'legacy-model'},
          };
        if (mode == 'rejected') fixture.accepted = false;
        if (mode == 'ignored') fixture.persist = false;
        if (mode == 'metadata changed') {
          fixture.corrupt = (c) =>
              (c['fallback_providers'] as List)[1]['api_key'] = 'redacted';
        }
        if (mode == 'legacy changed') {
          fixture.corrupt = (c) => c['fallback_model'] = [];
        }
        addTearDown(fixture.client.close);
        await mount(tester, fixture);
        await choose(tester, 0, 0, 'other');
        await choose(tester, 0, 1, 'other-2');
        await tap(tester, control('fallback-save'));
        expect(find.text('Fallback list saved and verified.'), findsNothing);
        expect(find.textContaining('Your draft is preserved.'), findsOneWidget);
        expect(
          find.descendant(of: row(0), matching: find.text('other-2')),
          findsWidgets,
        );
        expect(saveEnabled(tester), isTrue);
        expect(fixture.configReads, mode == 'rejected' ? 1 : 2);
        expect(find.textContaining(r'${KEY}'), findsNothing);
      },
    );
  }

  for (final mode in [
    'malformed primary',
    'malformed legacy',
    'old host',
    'old HTTP-200 ignored query',
    'missing schema',
    'malformed schema',
    'denied schema',
  ]) {
    testWidgets(
      '$mode fails closed independently of main and auxiliary, retry recovers',
      (tester) async {
        final fixture = FallbackFixture();
        if (mode == 'malformed primary') {
          fixture.config['fallback_providers'] = [
            {'provider': 'p'},
          ];
        }
        if (mode == 'malformed legacy') {
          fixture.config['fallback_model'] = [false];
        }
        if (mode == 'old host') fixture.configStatus = 404;
        final schemaFailure = {
          'old HTTP-200 ignored query',
          'missing schema',
          'malformed schema',
          'denied schema',
        }.contains(mode);
        if (mode == 'old HTTP-200 ignored query') {
          fixture.schema = fallbackConfigSchema(older: true);
          // The actual old producer returns this expanded value with HTTP 200
          // despite include_defaults=false. The editor must never request it.
          fixture.config =
              fallbackConfigContract()['old_ignored_query']['response']
                  as Map<String, dynamic>;
        }
        if (mode == 'missing schema') fixture.schemaStatus = 404;
        if (mode == 'malformed schema') {
          fixture.schema = 'never-show-schema-secret';
        }
        if (mode == 'denied schema') fixture.schemaStatus = 401;
        addTearDown(fixture.client.close);
        await mount(tester, fixture);
        expect(control('fallback-save'), findsNothing);
        expect(
          find.textContaining('Fallback settings are unavailable or invalid.'),
          findsOneWidget,
        );
        expect(find.textContaining('never-show-server-secret'), findsNothing);
        expect(find.textContaining('never-show-schema-secret'), findsNothing);
        expect(find.textContaining('fake-expanded-review-value'), findsNothing);
        expect(control('fallback-up-1'), findsNothing);
        expect(control('fallback-add'), findsNothing);
        expect(fixture.writes, isEmpty);
        if (schemaFailure) expect(fixture.configReads, 0);
        fixture.configStatus = 200;
        fixture.schemaStatus = 200;
        fixture.schema = fallbackConfigSchema();
        fixture.config = {'fallback_providers': []};
        await tap(tester, control('fallback-retry'));
        expect(saveEnabled(tester), isTrue);
        expect(fixture.writes, isEmpty);
      },
    );
  }

  testWidgets(
    'discovery failure and retry keep unknown pairs and draft additions',
    (tester) async {
      final fixture = FallbackFixture()
        ..failDiscovery = true
        ..config = {
          'fallback_providers': [
            {'provider': 'unknown', 'model': 'unlisted'},
          ],
        };
      addTearDown(fixture.client.close);
      await mount(tester, fixture);
      expect(find.text('unknown / unlisted'), findsOneWidget);
      await tap(tester, control('fallback-add'));
      expect(saveEnabled(tester), isFalse);
      fixture.failDiscovery = false;
      await tap(tester, control('fallback-discovery-retry'));
      expect(row(1), findsOneWidget);
      await choose(tester, 1, 0, 'other');
      await choose(tester, 1, 1, 'other-1');
      await tap(tester, control('fallback-save'));
      expect(fixture.config['fallback_providers'], [
        {'provider': 'unknown', 'model': 'unlisted'},
        {'provider': 'other', 'model': 'other-1'},
      ]);
      expect(find.textContaining('never-show-server-secret'), findsNothing);
    },
  );

  testWidgets(
    '320px, text scale 2 and keyboard inset have no layout overflow',
    (tester) async {
      tester.view.physicalSize = const Size(320, 568);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.reset);
      final fixture = FallbackFixture()
        ..config = {
          'fallback_providers': [
            {
              'provider': 'openai',
              'model': 'unlisted-model-with-a-very-long-name',
            },
          ],
        };
      addTearDown(fixture.client.close);
      await tester.pumpWidget(
        testAppWithL10n(
          Builder(
            builder: (context) => MediaQuery(
              data: MediaQuery.of(context).copyWith(
                textScaler: TextScaler.linear(2),
                viewInsets: const EdgeInsets.only(bottom: 260),
              ),
              child: Scaffold(
                body: SingleChildScrollView(
                  child: FallbackModels(client: fixture.client),
                ),
              ),
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();
      await reveal(tester, control('fallback-save'));
      await tap(tester, control('fallback-add'));
      await choose(tester, 1, 0, 'other');
      await choose(tester, 1, 1, 'other-1');
      expect(tester.takeException(), isNull);
      expect(fixture.writes, isEmpty);
    },
  );
}
