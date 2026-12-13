// The agent forms pick their model on the model wheel (as a plain picker:
// nothing is switched), and New agent's Advanced has no shape or colour grid.
import 'dart:convert';
import 'dart:io';
import 'dart:ui' as ui;

import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:hermes_android/core/screens/bot_profile_forms.dart';
import 'package:hermes_android/core/services/connection_manager.dart';
import 'package:hermes_android/l10n/app_localizations.dart';
import 'package:hermes_android/nextgen/data/nextgen_gateway.dart';
import 'package:hermes_android/nextgen/nextgen_preferences.dart';
import 'package:hermes_android/nextgen/theme/nextgen_theme.dart';
import 'package:hermes_android/nextgen/ui/model_sheet.dart';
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
  apiKey: 'test-key',
  desktopGatewayUrl: 'http://10.0.0.5:9119',
  singleLogin: true,
  signInMethod: 'none',
  dashboardProxied: true,
);

MockClient _client() => MockClient((request) async {
  if (request.url.path.endsWith('/model/options')) {
    return http.Response(
      jsonEncode({
        'providers': [
          {
            'slug': 'anthropic',
            'name': 'Anthropic',
            'models': ['claude-sonnet-4-5', 'claude-opus-4-5'],
            'is_current': true,
            'authenticated': true,
          },
          {
            'slug': 'openai',
            'name': 'OpenAI',
            'models': ['gpt-5.2', 'gpt-5.2-codex'],
            'is_current': true,
            'authenticated': true,
          },
          {
            'slug': 'nous',
            'name': 'Nous Portal',
            'models': ['hermes-4-405b'],
            'is_current': true,
            'authenticated': true,
          },
        ],
      }),
      200,
      headers: {'content-type': 'application/json'},
    );
  }
  if (request.url.path.endsWith('/openapi.json')) {
    return http.Response(currentDashboardOpenApi, 200);
  }
  return http.Response(
    '{}',
    200,
    headers: {'content-type': 'application/json'},
  );
});

Future<void> _frames(WidgetTester tester, [int count = 20]) async {
  for (var i = 0; i < count; i++) {
    await tester.pump(const Duration(milliseconds: 50));
  }
}

Future<void> _capture(WidgetTester tester, String name) async {
  final root = Platform.environment['ARES_WHEEL_PREVIEW'];
  if (root == null || root.isEmpty) return;
  await tester.runAsync(() async {
    await Future<void>.delayed(const Duration(milliseconds: 150));
    await tester.pump();
    final boundary = tester.renderObject<RenderRepaintBoundary>(
      find.byKey(const ValueKey('preview-root')),
    );
    final image = await boundary.toImage(pixelRatio: 3);
    final bytes = await image.toByteData(format: ui.ImageByteFormat.png);
    if (bytes == null) return;
    final file = File('$root/$name.png');
    await file.parent.create(recursive: true);
    await file.writeAsBytes(bytes.buffer.asUint8List());
  });
}

Future<void> _tapKey(WidgetTester tester, Key key) async {
  final target = find.byKey(key);
  await tester.ensureVisible(target);
  await _frames(tester, 4);
  await tester.tap(target, warnIfMissed: false);
  await _frames(tester, 30);
}

/// The form as the agents screen opens it: pushed outside the scope, with
/// the wheel reading its models from the scope handed over.
Future<({NextGenGateway gateway, MockClient client})> _pump(
  WidgetTester tester,
  Widget Function(BotModelPicker pick) form,
) async {
  tester.view.devicePixelRatio = 2;
  tester.view.physicalSize = const Size(780, 1688);
  addTearDown(tester.view.reset);
  final client = _client();
  final gateway = NextGenGateway(
    _connection(),
    dashboard: DashboardClient(
      host: '10.0.0.5',
      proxied: true,
      httpClient: client,
    ),
  );
  final prefs = await SharedPreferences.getInstance();
  await tester.pumpWidget(
    RepaintBoundary(
      key: const ValueKey('preview-root'),
      child: MaterialApp(
        localizationsDelegates: AppLocalizations.localizationsDelegates,
        supportedLocales: AppLocalizations.supportedLocales,
        theme: nextGenTheme(Brightness.dark, NextGenLook.instance),
        home: NgScope(
          connManager: ConnectionManager(prefs),
          gateway: gateway,
          connections: [gateway.connection],
          switchTo: (_) async {},
          addGateway: () async {},
          signOut: (_) async {},
          reload: () async {},
          signInAgain: () async {},
          child: Builder(
            builder: (context) {
              final scope = NgScope.of(context);
              return Scaffold(
                body: Center(
                  child: TextButton(
                    key: const Key('open-form'),
                    onPressed: () => showBotForm(
                      context,
                      form((formContext, {provider, model}) async {
                        final choice = await showNgModelWheelPicker(
                          formContext,
                          scope: scope,
                          provider: provider,
                          model: model,
                        );
                        return choice == null
                            ? null
                            : (provider: choice.provider, model: choice.model);
                      }),
                    ),
                    child: const Text('open'),
                  ),
                ),
              );
            },
          ),
        ),
      ),
    ),
  );
  await tester.tap(find.byKey(const Key('open-form')));
  await _frames(tester);
  return (gateway: gateway, client: client);
}

Future<void> _dispose(
  WidgetTester tester,
  ({NextGenGateway gateway, MockClient client}) opened,
) async {
  await tester.pumpWidget(const SizedBox());
  opened.gateway.dispose();
  opened.client.close();
}

void main() {
  setUp(() async {
    SharedPreferences.setMockInitialValues({});
    final fonts = FontLoader('Geist');
    for (final weight in ['Regular', 'Medium', 'SemiBold']) {
      fonts.addFont(
        Future.value(
          File(
            'assets/fonts/geist/Geist-$weight.ttf',
          ).readAsBytesSync().buffer.asByteData(),
        ),
      );
    }
    await fonts.load();
    final icons = FontLoader('MaterialIcons')
      ..addFont(rootBundle.load('fonts/MaterialIcons-Regular.otf'));
    await icons.load();
    NextGenLook.instance
      ..themeMode = ThemeMode.dark
      ..accent = NgAccent.blue
      ..pureBlack = false
      ..glow = true;
  });

  testWidgets('New agent picks its model on the wheel; Advanced has no shape '
      'or colour grid', (tester) async {
    final drafts = <BotCreateDraft>[];
    final opened = await _pump(
      tester,
      (pick) => BotCreateForm(
        roster: const [],
        pickModel: pick,
        onSubmit: (draft) async {
          drafts.add(draft);
          return const BotFormDone();
        },
      ),
    );
    await tester.enterText(find.byKey(const Key('bots-new-name')), 'scout');
    await _frames(tester, 4);
    await _tapKey(tester, const Key('bots-new-advanced'));

    expect(find.byKey(const Key('bots-avatar-shape-hexagon')), findsNothing);
    expect(find.byKey(const Key('bots-avatar-colour-2')), findsNothing);
    expect(find.byKey(const Key('bots-avatar-colour-auto')), findsNothing);
    // No typed provider or model: the wheel is the only way in.
    expect(find.byKey(const Key('bots-new-provider')), findsNothing);
    expect(find.byKey(const Key('bots-new-model')), findsNothing);
    final field = find.byKey(const Key('bots-new-model-pick'));
    expect(
      find.descendant(of: field, matching: find.text('Default')),
      findsOneWidget,
    );
    await tester.ensureVisible(field);
    await _frames(tester, 4);
    await _capture(tester, 'form-default');

    await _tapKey(tester, const Key('bots-new-model-pick'));
    expect(find.byKey(const ValueKey('ng-model-wheel')), findsOneWidget);
    // A plain picker with nothing chosen: no current-model key, and no
    // thinking slider (there is no chat to set it on).
    expect(find.byKey(const ValueKey('ng-wheel-current')), findsNothing);
    await _capture(tester, 'wheel-providers');
    await _tapKey(tester, const ValueKey('ng-wheel-provider-openai'));
    await _capture(tester, 'wheel-models');
    await _tapKey(
      tester,
      const ValueKey('ng-wheel-model-openai-gpt-5.2-codex'),
    );

    expect(find.byKey(const ValueKey('ng-model-wheel')), findsNothing);
    expect(
      find.descendant(of: field, matching: find.text('gpt-5.2-codex')),
      findsOneWidget,
    );
    expect(
      find.descendant(of: field, matching: find.text('openai')),
      findsOneWidget,
    );
    await tester.ensureVisible(field);
    await _frames(tester, 4);
    await _capture(tester, 'form-picked');

    // Opened again, the wheel knows the pick.
    await _tapKey(tester, const Key('bots-new-model-pick'));
    expect(find.byKey(const ValueKey('ng-wheel-current')), findsOneWidget);
    await tester.pageBack();
    await _frames(tester, 20);
    expect(find.byKey(const ValueKey('ng-model-wheel')), findsNothing);
    // Dismissing keeps the pick.
    expect(
      find.descendant(of: field, matching: find.text('gpt-5.2-codex')),
      findsOneWidget,
    );

    await _tapKey(tester, const Key('bots-form-save'));
    expect(drafts.single.provider, 'openai');
    expect(drafts.single.model, 'gpt-5.2-codex');
    expect(drafts.single.look.containsKey('color'), isFalse);
    expect(drafts.single.look['shape'], botDefaultShape('scout'));
    await _dispose(tester, opened);
  });

  testWidgets('the picked model can be put back to the default', (
    tester,
  ) async {
    final drafts = <BotCreateDraft>[];
    final opened = await _pump(
      tester,
      (pick) => BotCreateForm(
        roster: const [],
        pickModel: pick,
        onSubmit: (draft) async {
          drafts.add(draft);
          return const BotFormDone();
        },
      ),
    );
    await tester.enterText(find.byKey(const Key('bots-new-name')), 'scout');
    await _frames(tester, 4);
    await _tapKey(tester, const Key('bots-new-advanced'));
    await _tapKey(tester, const Key('bots-new-model-pick'));
    await _tapKey(tester, const ValueKey('ng-wheel-provider-anthropic'));
    await _tapKey(
      tester,
      const ValueKey('ng-wheel-model-anthropic-claude-opus-4-5'),
    );
    expect(find.text('claude-opus-4-5'), findsOneWidget);
    await _tapKey(tester, const Key('bots-model-clear'));
    expect(find.text('claude-opus-4-5'), findsNothing);
    await _tapKey(tester, const Key('bots-form-save'));
    expect(drafts.single.provider, '');
    expect(drafts.single.model, '');
    await _dispose(tester, opened);
  });
}
