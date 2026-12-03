// Device preferences for the NextGen interface.
//
// NextGen and the classic interface share every saved connection, chat and
// sign-in. Only how the app looks and which connection NextGen opens on launch
// are kept here.
import 'package:flutter/material.dart';
import '../core/services/turn_notification_service.dart'
    show WindowsToastTarget;
import 'package:shared_preferences/shared_preferences.dart';

/// Whether the app runs the NextGen interface. Toggled from Settings in either
/// interface; the root rebuilds when it changes. [NextGenPreferences.load]
/// resolves it at startup: a saved choice wins, fresh installs get NextGen.
final ValueNotifier<bool> nextGenEnabled = ValueNotifier(false);

/// A chat a notification tap asked NextGen to open.
typedef NgOpenRequest = ({String connectionId, String sessionId});

/// Set by the app root when a notification is tapped while NextGen runs.
/// NextGen switches to the connection, opens the chat and clears it.
final ValueNotifier<NgOpenRequest?> nextGenOpenRequest = ValueNotifier(null);

/// Set by the app root when something owned by a connection (a quick-entry
/// hand-back waiting in the deep-link service) must be shown there: NextGen
/// switches to that connection and clears it. Its main page then consumes
/// the owned link.
final ValueNotifier<String?> nextGenConnectionRequest = ValueNotifier(null);

/// Routes a notification tap to NextGen. Returns false when NextGen is off
/// or the payload names no chat, so the classic routing handles it.
WindowsToastTarget? pendingWindowsToastTarget;

bool routeNotificationToNextGen(
  String? connectionId,
  String? sessionId, {
  WindowsToastTarget? target,
}) {
  if (!nextGenEnabled.value) return false;
  if (connectionId == null || connectionId.isEmpty) return false;
  if (sessionId == null || sessionId.isEmpty) return false;
  pendingWindowsToastTarget = target;
  nextGenOpenRequest.value = (connectionId: connectionId, sessionId: sessionId);
  return true;
}

/// An approval answered from a notification's button while NextGen runs.
typedef NgNotificationAnswer = ({
  String connectionId,
  String? sessionId,
  String requestId,
  String choice,
});

/// Set by the app root when an approval notification's button is pressed;
/// NextGen answers the request on its socket and clears it.
final ValueNotifier<NgNotificationAnswer?> nextGenNotificationAnswer =
    ValueNotifier(null);

/// Routes an approval button to NextGen; false when NextGen is off.
bool routeNotificationAnswerToNextGen({
  required String? connectionId,
  required String? sessionId,
  required String? requestId,
  required String? choice,
}) {
  if (!nextGenEnabled.value) return false;
  if (connectionId == null || connectionId.isEmpty) return false;
  if (requestId == null || requestId.isEmpty || choice == null) return false;
  nextGenNotificationAnswer.value = (
    connectionId: connectionId,
    sessionId: sessionId,
    requestId: requestId,
    choice: choice,
  );
  return true;
}

/// Whether a NextGen turn is running, so the app root keeps the process up
/// (its foreground service) while the app is in the background, as Kyllene's
/// ChatService does.
final ValueNotifier<bool> nextGenTurnActive = ValueNotifier(false);

/// A car reply that must open a NextGen chat once the shell is ready.
final ValueNotifier<String?> pendingNextGenVoiceReply = ValueNotifier(null);

/// The accents NextGen offers (Kyllene's palette: one blue, five others).
enum NgAccent { blue, violet, green, orange, pink, teal }

/// Look-and-feel settings for NextGen, observed by its theme.
class NextGenLook extends ChangeNotifier {
  NextGenLook._();
  static final NextGenLook instance = NextGenLook._();

  ThemeMode themeMode = ThemeMode.system;
  NgAccent accent = NgAccent.blue;
  bool pureBlack = false;

  /// Soft coloured light behind the top of each screen.
  bool glow = true;

  void _apply(void Function() change) {
    change();
    notifyListeners();
  }
}

abstract final class NextGenPreferences {
  static const enabledKey = 'nextgen_enabled';
  static const currentConnectionKey = 'nextgen_current_connection';
  static const themeModeKey = 'nextgen_theme_mode';
  static const accentKey = 'nextgen_accent';
  static const pureBlackKey = 'nextgen_pure_black';
  static const glowKey = 'nextgen_glow';
  static const starredModelsKey = 'nextgen_starred_models';
  static const recentModelsKey = 'nextgen_recent_models';
  static const lastSessionKeyPrefix = 'nextgen_last_session.';

  /// The connection manager's saved-connection list. Its presence marks an
  /// install that existed before NextGen became the default.
  static const savedConnectionsKey = 'saved_connections';

  /// The interface to run: the saved choice when there is one. Without one,
  /// a fresh install (nothing saved yet) gets NextGen, while an existing
  /// install that never chose keeps the Classic it has been using.
  static bool resolveEnabled(SharedPreferences prefs) {
    final saved = prefs.getBool(enabledKey);
    if (saved != null) return saved;
    return !prefs.containsKey(savedConnectionsKey);
  }

  /// Saves the interface [resolveEnabled] picked when nothing was saved yet,
  /// so the install default sticks once connections exist: a fresh install
  /// that connects without touching the choice stays in NextGen, and an
  /// upgraded install stays in Classic. Never overwrites a saved choice.
  static Future<void> pinInstallDefault(SharedPreferences prefs) async {
    if (prefs.containsKey(enabledKey)) return;
    await prefs.setBool(enabledKey, resolveEnabled(prefs));
  }

  /// Reads every NextGen preference into memory. Synchronous: the shared
  /// [SharedPreferences] instance is already loaded at startup.
  static void load(SharedPreferences prefs) {
    nextGenEnabled.value = resolveEnabled(prefs);
    final look = NextGenLook.instance;
    look.themeMode = switch (prefs.getString(themeModeKey)) {
      'light' => ThemeMode.light,
      'dark' => ThemeMode.dark,
      _ => ThemeMode.system,
    };
    look.accent = NgAccent.values.firstWhere(
      (a) => a.name == prefs.getString(accentKey),
      orElse: () => NgAccent.blue,
    );
    look.pureBlack = prefs.getBool(pureBlackKey) ?? false;
    look.glow = prefs.getBool(glowKey) ?? true;
  }

  static Future<void> setEnabled(SharedPreferences prefs, bool enabled) async {
    nextGenEnabled.value = enabled;
    await prefs.setBool(enabledKey, enabled);
  }

  static String? currentConnectionId(SharedPreferences prefs) =>
      prefs.getString(currentConnectionKey);

  static Future<void> setCurrentConnectionId(
    SharedPreferences prefs,
    String? id,
  ) => id == null
      ? prefs.remove(currentConnectionKey)
      : prefs.setString(currentConnectionKey, id);

  static Future<void> setThemeMode(
    SharedPreferences prefs,
    ThemeMode mode,
  ) async {
    NextGenLook.instance._apply(() => NextGenLook.instance.themeMode = mode);
    await prefs.setString(themeModeKey, mode.name);
  }

  static Future<void> setAccent(
    SharedPreferences prefs,
    NgAccent accent,
  ) async {
    NextGenLook.instance._apply(() => NextGenLook.instance.accent = accent);
    await prefs.setString(accentKey, accent.name);
  }

  static Future<void> setPureBlack(SharedPreferences prefs, bool value) async {
    NextGenLook.instance._apply(() => NextGenLook.instance.pureBlack = value);
    await prefs.setBool(pureBlackKey, value);
  }

  static Future<void> setGlow(SharedPreferences prefs, bool value) async {
    NextGenLook.instance._apply(() => NextGenLook.instance.glow = value);
    await prefs.setBool(glowKey, value);
  }

  static List<String> starredModels(SharedPreferences prefs) =>
      prefs.getStringList(starredModelsKey) ?? const [];

  static Future<void> setStarredModels(
    SharedPreferences prefs,
    List<String> keys,
  ) => prefs.setStringList(starredModelsKey, keys);

  static List<String> recentModels(SharedPreferences prefs) =>
      prefs.getStringList(recentModelsKey) ?? const [];

  static Future<void> pushRecentModel(SharedPreferences prefs, String key) {
    final next = [key, ...recentModels(prefs).where((k) => k != key)];
    return prefs.setStringList(recentModelsKey, next.take(6).toList());
  }

  static const reopenKey = 'nextgen_reopen_last_chat';
  static bool reopenLastChat(SharedPreferences prefs) =>
      prefs.getBool(reopenKey) ?? true;
  static String? launchSession(
    SharedPreferences prefs,
    String connectionId, {
    String? requested,
  }) =>
      requested ??
      (reopenLastChat(prefs) ? lastSession(prefs, connectionId) : null);

  /// The chat NextGen last had open on [connectionId], reopened on launch.
  static String? lastSession(SharedPreferences prefs, String connectionId) =>
      prefs.getString('$lastSessionKeyPrefix$connectionId');

  static Future<void> setLastSession(
    SharedPreferences prefs,
    String connectionId,
    String? sessionId,
  ) => sessionId == null
      ? prefs.remove('$lastSessionKeyPrefix$connectionId')
      : prefs.setString('$lastSessionKeyPrefix$connectionId', sessionId);
}
