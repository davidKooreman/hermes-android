import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:path_provider/path_provider.dart';

import 'agent_bubbles_prefs.dart';
import 'agent_bubbles_protocol.dart';

/// Status reported by the Android native Bubbles API.
@immutable
class AndroidBubblesStatus {
  const AndroidBubblesStatus({
    required this.supported,
    required this.bubblesAllowed,
    required this.sdkInt,
  });

  final bool supported;
  final bool bubblesAllowed;
  final int sdkInt;

  static const unsupported = AndroidBubblesStatus(
    supported: false,
    bubblesAllowed: false,
    sdkInt: 0,
  );
}

/// Callbacks delivered from either the Android native BubbleChatActivity or
/// the Desktop floating bubbles child process.
typedef BubbleSendCallback =
    Future<void> Function(String agentName, String text);
typedef BubbleSelectCallback = Future<void> Function(String agentName);
typedef BubbleOpenMainCallback = Future<void> Function(String agentName);

/// Platform bridge for Agent Bubbles:
/// - On Android: talks to `AgentBubblesPlugin.kt` via
///   `com.hermesagent.ares/agent_bubbles` (Android 11+ Bubbles API).
/// - On Desktop (macOS, Windows, Linux): spawns and communicates with the
///   credential-free `--ares-agent-bubbles-v1` floating child window over
///   stdin/stdout JSON lines.
class AgentBubblesPlatform {
  AgentBubblesPlatform({MethodChannel? channel})
    : _channel =
          channel ?? const MethodChannel('com.hermesagent.ares/agent_bubbles');

  static final AgentBubblesPlatform instance = AgentBubblesPlatform();

  final MethodChannel _channel;
  bool _handlerInstalled = false;

  BubbleSendCallback? onSend;
  BubbleSelectCallback? onSelect;
  BubbleOpenMainCallback? onOpenMain;
  VoidCallback? onDismissed;

  // Desktop child process state.
  Process? _desktopProcess;
  Directory? _desktopTempDir;
  bool _desktopStarting = false;
  bool _desktopReady = false;
  List<String> _pendingFrames = [];

  bool get _isAndroid =>
      !kIsWeb && defaultTargetPlatform == TargetPlatform.android;

  bool get _isDesktop =>
      !kIsWeb &&
      switch (defaultTargetPlatform) {
        TargetPlatform.macOS ||
        TargetPlatform.windows ||
        TargetPlatform.linux => true,
        _ => false,
      };

  bool get isDesktopWindowOpen => _desktopProcess != null;

  void installHandler() {
    if (_handlerInstalled) return;
    _handlerInstalled = true;
    _channel.setMethodCallHandler((call) async {
      switch (call.method) {
        case 'onBubbleSend':
          final args = call.arguments;
          if (args is Map) {
            final agent = args['agent'] as String?;
            final text = args['text'] as String?;
            if (agent != null &&
                agent.isNotEmpty &&
                text != null &&
                text.trim().isNotEmpty) {
              await onSend?.call(agent, text.trim());
            }
          }
          return null;
        case 'onBubbleOpen':
          final args = call.arguments;
          final agent = args is Map ? args['agent'] as String? : null;
          if (agent != null && agent.isNotEmpty) {
            await onSelect?.call(agent);
          }
          return null;
        case 'onBubbleOpenMain':
          final args = call.arguments;
          final agent = args is Map ? args['agent'] as String? : null;
          if (agent != null && agent.isNotEmpty) {
            await onOpenMain?.call(agent);
          }
          return null;
        default:
          return null;
      }
    });
  }

  /// Queries Android Bubbles API availability & permission state.
  Future<AndroidBubblesStatus> getAndroidStatus() async {
    if (!_isAndroid) return AndroidBubblesStatus.unsupported;
    try {
      final result = await _channel.invokeMapMethod<String, dynamic>(
        'getStatus',
      );
      if (result == null) return AndroidBubblesStatus.unsupported;
      return AndroidBubblesStatus(
        supported: result['supported'] == true,
        bubblesAllowed: result['bubblesAllowed'] == true,
        sdkInt: result['sdkInt'] is int ? result['sdkInt'] as int : 0,
      );
    } on MissingPluginException {
      return AndroidBubblesStatus.unsupported;
    } on PlatformException {
      return AndroidBubblesStatus.unsupported;
    }
  }

  /// Opens Android's system notification bubble settings for Ares.
  Future<bool> openAndroidBubbleSettings() async {
    if (!_isAndroid) return false;
    try {
      final ok = await _channel.invokeMethod<bool>('openBubbleSettings');
      return ok == true;
    } catch (_) {
      return false;
    }
  }

  /// Shows or updates the floating bubbles for [agents].
  Future<void> showBubbles(
    List<BubbleAgent> agents, {
    BubbleAppearance appearance = const BubbleAppearance(),
  }) async {
    if (!supportsAgentBubbles || agents.isEmpty) {
      await dismissBubbles();
      return;
    }
    installHandler();
    if (_isAndroid) {
      try {
        await _channel.invokeMethod<void>('showBubbles', {
          'agents': [for (final a in agents) a.toJson(includeIcon: true)],
        });
      } catch (_) {
        // Non-fatal on devices/tests without the plugin.
      }
      return;
    }
    if (_isDesktop) {
      await _syncDesktopBubbles(agents, appearance);
    }
  }

  /// Pushes updated messages/busy state for one agent to an open bubble.
  Future<void> updateAgent(BubbleAgent agent) async {
    if (!supportsAgentBubbles) return;
    if (_isAndroid) {
      try {
        await _channel.invokeMethod<void>('updateBubbleMessages', {
          'agent': agent.name,
          'title': agent.title,
          'busy': agent.busy,
          'error': agent.error,
          'messages': [for (final m in agent.messages) m.toJson()],
        });
      } catch (_) {}
      return;
    }
    if (_isDesktop && _desktopProcess != null) {
      _sendToDesktop(
        encodeBubbleFrame({'type': 'reply', 'agent': agent.toJson()}),
      );
    }
  }

  /// Hides/closes all active floating bubbles (e.g. when Ares is restored).
  Future<void> dismissBubbles() async {
    if (_isAndroid) {
      try {
        await _channel.invokeMethod<void>('dismissBubbles');
      } catch (_) {}
    }
    if (_isDesktop) {
      await _closeDesktopBubbles();
    }
  }

  Future<void> _syncDesktopBubbles(
    List<BubbleAgent> agents,
    BubbleAppearance appearance,
  ) async {
    if (Platform.environment.containsKey('FLUTTER_TEST')) return;
    final frame = encodeBubbleFrame({
      'type': 'sync',
      'agents': [for (final a in agents) a.toJson()],
      'appearance': appearance.toJson(),
    });
    if (_desktopProcess != null) {
      _sendToDesktop(frame);
      return;
    }
    _pendingFrames = [frame];
    if (_desktopStarting) return;
    _desktopStarting = true;
    try {
      final tmp = await getTemporaryDirectory();
      await tmp.create(recursive: true);
      final dir = await tmp.createTemp('ares-bubbles-');
      _desktopTempDir = dir;
      final process = await Process.start(Platform.resolvedExecutable, const [
        agentBubblesMarker,
      ], workingDirectory: dir.path);
      _desktopProcess = process;
      _desktopReady = false;
      process.stdout
          .transform(const Utf8Decoder(allowMalformed: true))
          .transform(const LineSplitter())
          .listen(_handleDesktopLine);
      unawaited(process.stderr.drain<void>());
      unawaited(
        process.exitCode.then((_) async {
          if (identical(_desktopProcess, process)) {
            _desktopProcess = null;
            _desktopReady = false;
            _pendingFrames = [];
          }
          try {
            await dir.delete(recursive: true);
          } catch (_) {}
        }),
      );
      // Send the initial sync immediately so the child can render its first frame.
      for (final f in _pendingFrames) {
        _sendToDesktop(f);
      }
      _pendingFrames = [];
    } catch (_) {
      _desktopProcess = null;
      _desktopReady = false;
      _pendingFrames = [];
      try {
        await _desktopTempDir?.delete(recursive: true);
      } catch (_) {}
      _desktopTempDir = null;
    } finally {
      _desktopStarting = false;
    }
  }

  void _sendToDesktop(String line) {
    final proc = _desktopProcess;
    if (proc == null) return;
    try {
      proc.stdin.writeln(line);
    } catch (_) {}
  }

  void _handleDesktopLine(String line) {
    if (line == agentBubblesReady) {
      _desktopReady = true;
      for (final f in _pendingFrames) {
        _sendToDesktop(f);
      }
      _pendingFrames = [];
      return;
    }
    if (line == agentBubblesFailed) {
      unawaited(_closeDesktopBubbles());
      return;
    }
    final frame = decodeBubbleFrame(line);
    if (frame == null) return;
    switch (frame['type']) {
      case 'send':
        final agent = frame['agent'] as String?;
        final text = frame['text'] as String?;
        if (agent != null &&
            agent.isNotEmpty &&
            text != null &&
            text.trim().isNotEmpty) {
          unawaited(onSend?.call(agent, text.trim()));
        }
      case 'select':
        final agent = frame['agent'] as String?;
        if (agent != null && agent.isNotEmpty) {
          unawaited(onSelect?.call(agent));
        }
      case 'open_main':
        final agent = frame['agent'] as String?;
        if (agent != null && agent.isNotEmpty) {
          unawaited(onOpenMain?.call(agent));
        }
      case 'dismiss':
        onDismissed?.call();
        unawaited(_closeDesktopBubbles());
    }
  }

  Future<void> _closeDesktopBubbles() async {
    final proc = _desktopProcess;
    _desktopProcess = null;
    _desktopReady = false;
    _pendingFrames = [];
    if (proc == null) return;
    try {
      proc.stdin.writeln(encodeBubbleFrame({'type': 'close'}));
      await proc.stdin.flush();
      await proc.stdin.close();
    } catch (_) {
      try {
        proc.kill();
      } catch (_) {}
    }
  }

  /// Unused getter silenced cleanly for diagnostics.
  bool get isDesktopReady => _desktopReady;
}
