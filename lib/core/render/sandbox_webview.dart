import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';
import 'package:path_provider/path_provider.dart';
import 'package:url_launcher/url_launcher.dart';
import 'package:webview_flutter/webview_flutter.dart';
import 'package:webview_windows/webview_windows.dart' as win;

import 'rich_blocks.dart';

/// Renders an agent widget inside an isolated web view.
///
/// The HTML is the sanitised [SandboxDocument.renderHtml]: inline styles and
/// scripts are kept, but the document carries a CSP that allows no network,
/// no frames and no app-origin access. The view frames it with the app's
/// theme colours and a small bridge that reports the content height and
/// forwards `data-hermes-send` / `window.hermes.send` prompts.
///
/// Android, iOS and macOS use the system WebView, which refuses every
/// navigation. Windows uses WebView2, which cannot refuse one, so there the
/// widget sits in a sandboxed frame inside a host page ([hostWidgetHtml]).
/// Linux has no web view: see [openWidgetInBrowser].
///
/// `flutter test` has no web view either, so callers check
/// [inlineSupported] and keep their text fallback.
class SandboxWebView extends StatelessWidget {
  const SandboxWebView({
    super.key,
    required this.html,
    this.fill = false,
    this.maxHeight = 1200,
    this.onSend,
    this.onUnavailable,
  });

  /// The sanitised HTML document.
  final String html;

  /// Fill the parent and scroll inside it (the full-screen viewer). When
  /// false the view is as tall as its content, up to [maxHeight].
  final bool fill;

  final double maxHeight;

  /// A prompt the widget asked to send. [userGesture] is true only when the
  /// user touched the view just before: a script cannot send on its own.
  final void Function(String prompt, bool userGesture)? onSend;

  /// The web view could not start (Windows without the WebView2 runtime).
  final VoidCallback? onUnavailable;

  static bool get _underTest => WidgetsBinding.instance.runtimeType
      .toString()
      .contains('TestWidgetsFlutterBinding');

  /// True where the widget can be drawn inside the chat.
  static bool get inlineSupported {
    if (kIsWeb || _underTest) return false;
    return switch (defaultTargetPlatform) {
      TargetPlatform.android ||
      TargetPlatform.iOS ||
      TargetPlatform.macOS ||
      TargetPlatform.windows => true,
      _ => false,
    };
  }

  /// Set by tests to exercise the browser fallback.
  @visibleForTesting
  static bool? debugBrowserSupported;

  /// True where the widget can be handed to the default browser instead:
  /// Linux always, and Windows when WebView2 is missing.
  static bool get browserSupported {
    if (debugBrowserSupported case final forced?) return forced;
    if (kIsWeb || _underTest) return false;
    return defaultTargetPlatform == TargetPlatform.linux ||
        defaultTargetPlatform == TargetPlatform.windows;
  }

  @override
  Widget build(BuildContext context) {
    if (!inlineSupported) return const SizedBox.shrink();
    if (defaultTargetPlatform == TargetPlatform.windows) {
      return _WindowsSandboxView(
        html: html,
        fill: fill,
        maxHeight: maxHeight,
        onSend: onSend,
        onUnavailable: onUnavailable,
      );
    }
    return _SystemSandboxView(
      html: html,
      fill: fill,
      maxHeight: maxHeight,
      onSend: onSend,
    );
  }
}

/// A colour as CSS `rgba()`.
String cssColor(Color color) {
  int channel(double value) => (value * 255).round().clamp(0, 255);
  return 'rgba(${channel(color.r)}, ${channel(color.g)}, '
      '${channel(color.b)}, ${color.a.toStringAsFixed(3)})';
}

/// [html] framed with the theme around [context].
String _framed(BuildContext context, String html) {
  final scheme = Theme.of(context).colorScheme;
  return frameWidgetHtml(
    html,
    foreground: cssColor(scheme.onSurface),
    mutedForeground: cssColor(scheme.onSurfaceVariant),
    accent: cssColor(scheme.primary),
    border: cssColor(scheme.outlineVariant),
    card: cssColor(scheme.surfaceContainerHigh),
    dark: scheme.brightness == Brightness.dark,
  );
}

const _initialHeight = 160.0;
const _gestureWindow = Duration(seconds: 2);

/// What one bridge message asks for; both null when it is not one of ours.
({double? height, String? send}) _readBridge(Object? raw) {
  const nothing = (height: null, send: null);
  if (raw is! String || raw.length > 20000) return nothing;
  Object? data;
  try {
    data = jsonDecode(raw);
  } catch (_) {
    return nothing;
  }
  if (data is! Map) return nothing;
  final height = data['height'];
  final send = data['send'];
  return (
    height: height is num && height.isFinite ? height.toDouble() : null,
    send: send is String && send.trim().isNotEmpty ? send : null,
  );
}

/// Writes the widget to a temporary page and opens it in the default
/// browser, inside the same sandboxed frame Windows uses. Returns false
/// when it could not be opened. Sends do not work from there.
Future<bool> openWidgetInBrowser(BuildContext context, String html) async {
  final scheme = Theme.of(context).colorScheme;
  final page = hostWidgetHtml(
    _framed(context, html),
    background: cssColor(scheme.surface),
    dark: scheme.brightness == Brightness.dark,
    standalone: true,
  );
  try {
    final base = await getTemporaryDirectory();
    final dir = Directory('${base.path}${Platform.pathSeparator}ares-widgets');
    await dir.create(recursive: true);
    // Yesterday's pages are of no use to anyone.
    final cutoff = DateTime.now().subtract(const Duration(days: 1));
    await for (final entry in dir.list()) {
      if (entry is File && (await entry.lastModified()).isBefore(cutoff)) {
        await entry.delete().catchError((Object _) => entry);
      }
    }
    final file = File(
      '${dir.path}${Platform.pathSeparator}'
      'widget-${page.hashCode.toUnsigned(32).toRadixString(16)}.html',
    );
    await file.writeAsString(page, flush: true);
    return await launchUrl(
      Uri.file(file.path),
      mode: LaunchMode.externalApplication,
    );
  } catch (_) {
    return false;
  }
}

class _SystemSandboxView extends StatefulWidget {
  const _SystemSandboxView({
    required this.html,
    required this.fill,
    required this.maxHeight,
    required this.onSend,
  });

  final String html;
  final bool fill;
  final double maxHeight;
  final void Function(String prompt, bool userGesture)? onSend;

  @override
  State<_SystemSandboxView> createState() => _SystemSandboxViewState();
}

class _SystemSandboxViewState extends State<_SystemSandboxView> {
  WebViewController? _controller;
  String? _loadedHtml;
  bool _ready = false;
  double _height = _initialHeight;
  DateTime? _lastTouch;

  void _create() {
    final controller = WebViewController();
    unawaited(controller.setJavaScriptMode(JavaScriptMode.unrestricted));
    // Not every platform can make the view transparent; the surface colour
    // behind it is the fallback.
    unawaited(
      controller
          .setBackgroundColor(Colors.transparent)
          .catchError((Object _) {}),
    );
    unawaited(
      controller.addJavaScriptChannel(
        widgetBridgeChannel,
        onMessageReceived: (message) => _onBridge(message.message),
      ),
    );
    unawaited(
      controller.setNavigationDelegate(
        NavigationDelegate(
          onNavigationRequest: (request) {
            final uri = Uri.tryParse(request.url);
            if (uri == null) return NavigationDecision.prevent;
            // The document is loaded from a data/about URL; keep everything
            // else from moving the WebView to another origin.
            if (uri.scheme == 'data' || uri.scheme == 'about') {
              return NavigationDecision.navigate;
            }
            return NavigationDecision.prevent;
          },
          onPageStarted: (_) {
            if (mounted) setState(() => _ready = false);
          },
          onPageFinished: (_) {
            if (mounted) setState(() => _ready = true);
          },
          // A missing favicon or a blocked image is not a preview failure;
          // the page itself still renders.
          onWebResourceError: (_) {},
        ),
      ),
    );
    _controller = controller;
  }

  void _onBridge(String raw) {
    if (!mounted) return;
    final message = _readBridge(raw);
    if (message.height case final height? when !widget.fill) {
      final next = height.clamp(40.0, widget.maxHeight);
      if ((next - _height).abs() >= 1) setState(() => _height = next);
    }
    if (message.send case final prompt?) {
      final touch = _lastTouch;
      final gesture =
          touch != null && DateTime.now().difference(touch) < _gestureWindow;
      // One touch sends one prompt.
      _lastTouch = null;
      widget.onSend?.call(prompt, gesture);
    }
  }

  /// Loads the document framed with the current theme; again when either
  /// the document or the theme changes.
  void _load(BuildContext context) {
    final controller = _controller;
    if (controller == null) return;
    final framed = _framed(context, widget.html);
    if (framed == _loadedHtml) return;
    _loadedHtml = framed;
    _ready = false;
    unawaited(controller.loadHtmlString(framed));
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    if (_controller == null) _create();
    _load(context);
  }

  @override
  void didUpdateWidget(covariant _SystemSandboxView oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.html != widget.html) _load(context);
  }

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final controller = _controller;
    if (controller == null) return const SizedBox.shrink();
    final view = Listener(
      onPointerDown: (_) => _lastTouch = DateTime.now(),
      child: Stack(
        fit: StackFit.expand,
        children: [
          WebViewWidget(
            controller: controller,
            // Full screen, the page scrolls itself. Inline it is as tall as
            // its content, so vertical drags stay with the chat.
            gestureRecognizers: widget.fill
                ? {
                    Factory<OneSequenceGestureRecognizer>(
                      EagerGestureRecognizer.new,
                    ),
                  }
                : const {},
          ),
          if (!_ready)
            const Center(child: CircularProgressIndicator(strokeWidth: 2)),
        ],
      ),
    );
    if (widget.fill) return ColoredBox(color: scheme.surface, child: view);
    return AnimatedContainer(
      duration: const Duration(milliseconds: 120),
      height: _height,
      child: view,
    );
  }
}

class _WindowsSandboxView extends StatefulWidget {
  const _WindowsSandboxView({
    required this.html,
    required this.fill,
    required this.maxHeight,
    required this.onSend,
    required this.onUnavailable,
  });

  final String html;
  final bool fill;
  final double maxHeight;
  final void Function(String prompt, bool userGesture)? onSend;
  final VoidCallback? onUnavailable;

  @override
  State<_WindowsSandboxView> createState() => _WindowsSandboxViewState();
}

class _WindowsSandboxViewState extends State<_WindowsSandboxView> {
  /// WebView2 keeps its profile in one folder for the whole process, and it
  /// can be named only once, before the first view starts.
  static Future<void>? _environment;

  static Future<void> _ensureEnvironment() => _environment ??= () async {
    try {
      final support = await getApplicationSupportDirectory();
      await win.WebviewController.initializeEnvironment(
        userDataPath: '${support.path}${Platform.pathSeparator}webview2',
      );
    } catch (_) {
      // Already initialised, or no usable folder: the plugin's default
      // profile location still works.
    }
  }();

  final _controller = win.WebviewController();
  StreamSubscription<dynamic>? _messages;
  String? _loadedHtml;
  bool _ready = false;
  bool _failed = false;
  bool _disposed = false;
  double _height = _initialHeight;
  DateTime? _lastTouch;

  @override
  void initState() {
    super.initState();
    unawaited(_start());
  }

  Future<void> _start() async {
    try {
      await _ensureEnvironment();
      await _controller.initialize();
      if (_disposed) return;
      await _controller.setBackgroundColor(Colors.transparent);
      await _controller.setPopupWindowPolicy(win.WebviewPopupWindowPolicy.deny);
      _messages = _controller.webMessage.listen(_onBridge);
      if (!mounted) return;
      setState(() => _ready = true);
      _load();
    } catch (_) {
      // No WebView2 runtime, or it would not start: the caller falls back.
      if (!mounted) return;
      setState(() => _failed = true);
      widget.onUnavailable?.call();
    }
  }

  void _onBridge(dynamic raw) {
    if (!mounted) return;
    final message = _readBridge(raw);
    if (message.height case final height? when !widget.fill) {
      final next = height.clamp(40.0, widget.maxHeight);
      if ((next - _height).abs() >= 1) setState(() => _height = next);
    }
    if (message.send case final prompt?) {
      final touch = _lastTouch;
      final gesture =
          touch != null && DateTime.now().difference(touch) < _gestureWindow;
      _lastTouch = null;
      widget.onSend?.call(prompt, gesture);
    }
  }

  void _load() {
    if (!_ready || !mounted) return;
    final scheme = Theme.of(context).colorScheme;
    final page = hostWidgetHtml(
      _framed(context, widget.html),
      background: cssColor(scheme.surface),
      dark: scheme.brightness == Brightness.dark,
      // Full screen the frame is as tall as its content and the page
      // scrolls; inline it stops at the cap.
      maxHeight: widget.fill ? 100000 : widget.maxHeight,
    );
    if (page == _loadedHtml) return;
    _loadedHtml = page;
    unawaited(_controller.loadStringContent(page).catchError((Object _) {}));
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    _load();
  }

  @override
  void didUpdateWidget(covariant _WindowsSandboxView oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.html != widget.html) _load();
  }

  @override
  void dispose() {
    _disposed = true;
    unawaited(_messages?.cancel());
    unawaited(_controller.dispose().catchError((Object _) {}));
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    if (_failed) return const SizedBox.shrink();
    final scheme = Theme.of(context).colorScheme;
    final view = Listener(
      onPointerDown: (_) => _lastTouch = DateTime.now(),
      // Inline the page has nothing to scroll, but WebView2 would still
      // swallow the wheel: pass it on so the chat keeps scrolling under the
      // pointer.
      onPointerSignal: widget.fill
          ? null
          : (event) {
              if (event is! PointerScrollEvent) return;
              final position = Scrollable.maybeOf(context)?.position;
              if (position == null) return;
              position.pointerScroll(event.scrollDelta.dy);
            },
      child: Stack(
        fit: StackFit.expand,
        children: [
          if (_ready) win.Webview(_controller),
          if (!_ready)
            const Center(child: CircularProgressIndicator(strokeWidth: 2)),
        ],
      ),
    );
    if (widget.fill) return ColoredBox(color: scheme.surface, child: view);
    return AnimatedContainer(
      duration: const Duration(milliseconds: 120),
      height: _height,
      child: view,
    );
  }
}
