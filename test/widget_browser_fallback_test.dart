import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:hermes_android/core/render/rich_transcript.dart';
import 'package:hermes_android/core/render/sandbox_webview.dart';
import 'package:hermes_android/l10n/app_localizations.dart';

const _page =
    '<!doctype html><html><head><title>Board</title></head><body>'
    '<p>ALPHA</p><button data-hermes-send="go">Go</button>'
    '<script>document.title = "ran"</script></body></html>';

Widget _app(Widget child) => MaterialApp(
  localizationsDelegates: AppLocalizations.localizationsDelegates,
  supportedLocales: AppLocalizations.supportedLocales,
  home: Scaffold(body: SingleChildScrollView(child: child)),
);

Future<void> _pumpCard(WidgetTester tester) async {
  await tester.pumpWidget(
    _app(
      SandboxPreviewCard(
        file: '/tmp/board.html',
        readHtml: (_) async => const WidgetHtmlSource(_page),
        onIntent: (_) async {},
      ),
    ),
  );
  await tester.pump();
  final load = find.text('Load widget');
  if (load.evaluate().isNotEmpty) {
    await tester.tap(load);
    await tester.pumpAndSettle();
  }
}

void main() {
  tearDown(() => SandboxWebView.debugBrowserSupported = null);

  testWidgets('where widgets open in the browser, the card says so', (
    tester,
  ) async {
    SandboxWebView.debugBrowserSupported = true;
    await _pumpCard(tester);

    // No web view here: the text version and its controls stay, and the
    // browser is offered beside them.
    expect(find.textContaining('ALPHA'), findsOneWidget);
    expect(find.text('Go'), findsOneWidget);
    expect(find.byKey(const Key('widget-open-in-browser')), findsOneWidget);
    expect(find.text('Open in browser'), findsOneWidget);
  });

  testWidgets('with neither a web view nor a browser, only the text shows', (
    tester,
  ) async {
    SandboxWebView.debugBrowserSupported = false;
    await _pumpCard(tester);

    expect(find.textContaining('ALPHA'), findsOneWidget);
    expect(find.text('Go'), findsOneWidget);
    expect(find.byKey(const Key('widget-open-in-browser')), findsNothing);
  });
}
