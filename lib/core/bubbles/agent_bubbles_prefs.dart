import 'package:flutter/foundation.dart';
import 'package:shared_preferences/shared_preferences.dart';

/// Maximum number of pinned agent bubbles shown at once.
const int maxPinnedAgentBubbles = 8;

/// Test hook to override [supportsAgentBubbles] in widget and unit tests.
@visibleForTesting
bool? debugSupportsAgentBubblesOverride;

/// Whether this platform supports floating agent bubbles when Ares is
/// minimised.
///
/// Supported on Android (native Bubbles API), macOS, Windows and Linux
/// (always-on-top floating bubble window). Hidden/disabled on iOS because iOS
/// forbids third-party apps from drawing floating overlays over other apps.
bool get supportsAgentBubbles {
  final override = debugSupportsAgentBubblesOverride;
  if (override != null) return override;
  if (kIsWeb) return false;
  return switch (defaultTargetPlatform) {
    TargetPlatform.android ||
    TargetPlatform.macOS ||
    TargetPlatform.windows ||
    TargetPlatform.linux => true,
    TargetPlatform.iOS || TargetPlatform.fuchsia => false,
  };
}

/// Persistent preferences for Agent Bubbles: master toggle and which agents
/// the user has pinned to appear as bubbles when Ares is minimised.
class AgentBubblesPrefs extends ChangeNotifier {
  AgentBubblesPrefs([this._prefs]);

  static final AgentBubblesPrefs instance = AgentBubblesPrefs();

  static const String enabledKey = 'agent_bubbles.enabled.v1';
  static const String pinnedKey = 'agent_bubbles.pinned_agents.v1';

  SharedPreferences? _prefs;
  bool _loaded = false;
  bool _enabled = false;
  List<String> _pinnedAgents = const [];

  bool get loaded => _loaded;
  bool get enabled => supportsAgentBubbles && _enabled;

  /// Raw stored toggle value (even on unsupported platforms, for diagnostics).
  bool get rawEnabled => _enabled;

  /// Ordered list of pinned agent profile names (e.g. `['default', 'coder']`).
  List<String> get pinnedAgents => List.unmodifiable(_pinnedAgents);

  bool isPinned(String agentName) =>
      _pinnedAgents.contains(_normalizeName(agentName));

  static String _normalizeName(String name) => name.trim().toLowerCase();

  Future<void> load([SharedPreferences? prefs]) async {
    _prefs = prefs ?? _prefs ?? await SharedPreferences.getInstance();
    _enabled = _prefs!.getBool(enabledKey) ?? false;
    final stored = _prefs!.getStringList(pinnedKey) ?? const <String>[];
    final seen = <String>{};
    final cleaned = <String>[];
    for (final raw in stored) {
      final norm = _normalizeName(raw);
      if (norm.isEmpty || !seen.add(norm)) continue;
      cleaned.add(norm);
      if (cleaned.length >= maxPinnedAgentBubbles) break;
    }
    _pinnedAgents = cleaned;
    _loaded = true;
    notifyListeners();
  }

  Future<void> setEnabled(bool value) async {
    if (!supportsAgentBubbles) return;
    _prefs ??= await SharedPreferences.getInstance();
    if (_enabled == value && _loaded) return;
    _enabled = value;
    _loaded = true;
    await _prefs!.setBool(enabledKey, value);
    notifyListeners();
  }

  Future<bool> setPinned(String agentName, bool pinned) async {
    final norm = _normalizeName(agentName);
    if (norm.isEmpty) return false;
    _prefs ??= await SharedPreferences.getInstance();
    final next = List<String>.from(_pinnedAgents);
    if (pinned) {
      if (next.contains(norm)) return true;
      if (next.length >= maxPinnedAgentBubbles) return false;
      next.add(norm);
    } else {
      if (!next.remove(norm)) return true;
    }
    _pinnedAgents = next;
    _loaded = true;
    await _prefs!.setStringList(pinnedKey, _pinnedAgents);
    notifyListeners();
    return true;
  }

  Future<bool> togglePinned(String agentName) =>
      setPinned(agentName, !isPinned(agentName));

  @visibleForTesting
  void resetForTest() {
    _prefs = null;
    _loaded = false;
    _enabled = false;
    _pinnedAgents = const [];
    notifyListeners();
  }
}
