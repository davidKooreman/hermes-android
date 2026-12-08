import 'package:flutter_test/flutter_test.dart';
import 'package:hermes_android/core/render/rich_blocks.dart';

void main() {
  test('the sandboxed render keeps styles and the inline script', () {
    final document = parseSandboxedHtml('''
      <!doctype html><html><head>
        <meta charset="utf-8">
        <meta name="viewport" content="width=device-width">
        <title>Sandbox</title>
        <style>body{background:#111;color:#fff}.x{background:url(https://evil.example/t.png)}</style>
      </head><body>
        <h1 onclick="alert(1)">Safe</h1>
        <iframe src="https://evil.example/frame"></iframe>
        <img src="https://evil.example/a.png">
        <a href="javascript:alert(2)">bad</a>
        <button data-hermes-send="run">Go</button>
        <script>document.body.dataset.ran='yes';</script>
        <script src="https://evil.example/x.js"></script>
      </body></html>
    ''')!;

    expect(document.text, contains('Safe'));
    expect(document.text, isNot(contains('alert')));
    expect(document.text, isNot(contains('Go')));
    expect(document.droppedActiveContent, isTrue);

    expect(document.renderHtml, contains('Content-Security-Policy'));
    expect(document.renderHtml, contains("default-src 'none'"));
    expect(document.renderHtml, contains("script-src 'unsafe-inline'"));
    expect(document.renderHtml, contains('document.body.dataset.ran'));
    expect(document.renderHtml, contains('<h1'));
    expect(document.renderHtml, contains('Safe'));
    expect(document.renderHtml, isNot(contains('evil.example')));
    expect(document.renderHtml, isNot(contains('<iframe')));
    expect(document.renderHtml, isNot(contains('javascript:')));
    expect(document.renderHtml, isNot(contains('onclick')));
    // Send buttons stay in the live page; the bridge forwards their taps.
    expect(document.renderHtml, contains('data-hermes-send="run"'));
    expect(document.renderHtml, isNot(contains('AresWidget')));
  });

  test('the render keeps data images and drops external sources', () {
    final document = parseSandboxedHtml('''
      <p>Safe</p>
      <img src="data:image/png;base64,AAAA">
      <img src="https://evil.example/a.png">
      <a href="https://evil.example/link">link</a>
    ''')!;

    expect(document.renderHtml, contains('data:image/png;base64'));
    expect(document.renderHtml, isNot(contains('evil.example')));
  });

  test('the CSS sanitiser removes imports, expressions and external urls', () {
    final document = parseSandboxedHtml('''
      <style>
        @import url(https://evil.example/a.css);
        body{background:url(https://evil.example/x.png);width:expression(alert(1));color:url(data:image/png;base64,AAAA)}
      </style>
      <p>Safe</p>
    ''')!;

    expect(document.renderHtml, isNot(contains('evil.example')));
    expect(document.renderHtml, isNot(contains('expression(')));
    expect(document.renderHtml, contains('background:none'));
    expect(document.renderHtml, contains('data:image/png;base64'));
  });

  test('the frame adds theme variables and the bridge before page styles', () {
    final document = parseSandboxedHtml('''
      <!doctype html><html><head>
        <style>.card{color:var(--foreground)}</style>
      </head><body><button data-hermes-send="go">Go</button></body></html>
    ''')!;
    final framed = frameWidgetHtml(
      document.renderHtml,
      foreground: 'rgba(242, 242, 245, 1.000)',
      mutedForeground: 'rgba(154, 154, 166, 1.000)',
      accent: 'rgba(123, 97, 255, 1.000)',
      border: 'rgba(255, 255, 255, 0.200)',
      card: 'rgba(28, 28, 34, 1.000)',
      dark: true,
    );

    expect(framed, contains('--foreground:rgba(242, 242, 245, 1.000)'));
    expect(framed, contains('--border:rgba(255, 255, 255, 0.200)'));
    expect(framed, contains('color-scheme:dark'));
    expect(framed, contains('$widgetBridgeChannel.postMessage'));
    expect(framed, contains('window.hermes'));
    expect(framed, isNot(contains('ares-widget-frame')));
    // CSP first, then the frame, then the widget's own styles.
    final csp = framed.indexOf('Content-Security-Policy');
    final theme = framed.indexOf('--foreground:rgba');
    final own = framed.indexOf('.card{color');
    expect(csp, greaterThanOrEqualTo(0));
    expect(theme, greaterThan(csp));
    expect(own, greaterThan(theme));
  });

  test('the host page holds the widget in a sandboxed frame', () {
    final document = parseSandboxedHtml(
      '<!doctype html><html><head></head><body>'
      '<p title="a &quot;quoted&quot; title">Hi & bye</p>'
      '<script>window.hermes.send("x")</script></body></html>',
    )!;
    final framed = frameWidgetHtml(
      document.renderHtml,
      foreground: 'rgba(0, 0, 0, 1.000)',
      mutedForeground: 'rgba(0, 0, 0, 1.000)',
      accent: 'rgba(0, 0, 0, 1.000)',
      border: 'rgba(0, 0, 0, 1.000)',
      card: 'rgba(0, 0, 0, 1.000)',
      dark: false,
    );
    final host = hostWidgetHtml(
      framed,
      background: 'rgba(255, 255, 255, 1.000)',
      dark: false,
    );

    // Scripts only: no same-origin, top navigation, popups or forms.
    expect(host, contains('<iframe id="widget" sandbox="allow-scripts" '));
    expect(host, contains("frame-src 'none'"));
    expect(host, contains("default-src 'none'"));
    // The widget travels as an attribute: nothing of it may close the
    // attribute or the tag early.
    final srcdoc = RegExp(r'srcdoc="([^"]*)"').firstMatch(host)!.group(1)!;
    expect(srcdoc, isNot(contains('<')));
    expect(srcdoc, contains('&lt;script&gt;'));
    expect(srcdoc, contains('&amp;quot;quoted&amp;quot;'));
    // Inline the frame stops at the cap and the page is see-through.
    expect(host, contains('Math.min(data.height,1200)'));
    expect(host, contains('background:transparent;}'));
    expect(host, contains('window.chrome.webview.postMessage'));

    final page = hostWidgetHtml(
      framed,
      background: 'rgba(255, 255, 255, 1.000)',
      dark: false,
      standalone: true,
    );
    expect(page, contains('background:rgba(255, 255, 255, 1.000);'));
    expect(page, contains('Math.min(data.height,100000)'));
  });

  test('the bridge talks to the native channel or to the host page', () {
    final document = parseSandboxedHtml('<p>Hi</p>')!;
    final framed = frameWidgetHtml(
      document.renderHtml,
      foreground: 'rgba(0, 0, 0, 1.000)',
      mutedForeground: 'rgba(0, 0, 0, 1.000)',
      accent: 'rgba(0, 0, 0, 1.000)',
      border: 'rgba(0, 0, 0, 1.000)',
      card: 'rgba(0, 0, 0, 1.000)',
      dark: false,
    );
    expect(framed, contains('window.$widgetBridgeChannel'));
    expect(framed, contains("window.parent.postMessage(text, '*')"));
  });
}
