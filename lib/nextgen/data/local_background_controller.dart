// "Keep working in background for cloud models" for the on-device Hermes
// account. The native side (persistent foreground-service notification) is
// reached through [LocalRuntimeBackgroundPlatform]; the on-device model stays
// foreground-only whatever this says.
import 'package:flutter/foundation.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../../core/services/local_runtime_platform.dart';
import '../../core/services/turn_notification_service.dart';

enum LocalBackgroundIssue {
  /// Notifications were not allowed, so the persistent notice cannot show.
  permissionDenied,

  /// This build's native runtime cannot run in the background (yet).
  unavailable,

  /// The native side refused for another reason.
  failed,
}

Future<bool> _defaultNotificationPermission() async {
  final service = TurnNotificationService.shared;
  await service.ensureInitialized(requestPermission: true);
  return service.permissionGranted;
}

class LocalCloudBackgroundController extends ChangeNotifier {
  LocalCloudBackgroundController({
    LocalRuntimeBackgroundPlatform? platform,
    Future<bool> Function()? requestNotificationPermission,
  }) : _platform = platform ?? MethodChannelLocalRuntimeBackground(),
       _requestPermission =
           requestNotificationPermission ?? _defaultNotificationPermission;

  static LocalCloudBackgroundController instance =
      LocalCloudBackgroundController();

  /// Device-local, non-secret preference; excluded from config backups like
  /// the other background-work choices.
  static const prefsKey = 'ares_local_cloud_background_enabled';

  final LocalRuntimeBackgroundPlatform _platform;
  final Future<bool> Function() _requestPermission;

  bool _enabled = false;
  bool _busy = false;
  bool _loaded = false;
  LocalBackgroundIssue? _issue;
  int _revision = 0;

  bool get enabled => _enabled;
  bool get busy => _busy;
  bool get loaded => _loaded;
  LocalBackgroundIssue? get issue => _issue;

  /// Reads the saved choice and re-asserts it to the native side (which may
  /// have been restarted). A failed re-assert turns the switch off.
  Future<void> load() async {
    final revision = _revision;
    final prefs = await SharedPreferences.getInstance();
    final saved = prefs.getBool(prefsKey) ?? false;
    if (revision != _revision) return;
    _loaded = true;
    if (!saved) {
      _enabled = false;
      notifyListeners();
      return;
    }
    final result = await _platform.setBackgroundEnabled(true);
    if (revision != _revision) return;
    _enabled = result.ok && result.enabled;
    if (!_enabled) _issue = _issueFor(result);
    notifyListeners();
  }

  /// Turns background operation on (asking for notification permission
  /// first) or off. Returns the resulting state. The preference is saved
  /// only after the native side confirms.
  Future<bool> setEnabled(bool value) async {
    if (_busy) return _enabled;
    final revision = ++_revision;
    _busy = true;
    _issue = null;
    notifyListeners();
    try {
      final prefs = await SharedPreferences.getInstance();
      if (!value) {
        await _platform.setBackgroundEnabled(false);
        await prefs.setBool(prefsKey, false);
        if (revision == _revision) _enabled = false;
        return false;
      }
      final granted = await _requestPermission();
      if (revision != _revision) return _enabled;
      if (!granted) {
        _issue = LocalBackgroundIssue.permissionDenied;
        _enabled = false;
        return false;
      }
      final result = await _platform.setBackgroundEnabled(true);
      if (revision != _revision) return _enabled;
      if (!result.ok || !result.enabled) {
        _issue = _issueFor(result);
        _enabled = false;
        return false;
      }
      await prefs.setBool(prefsKey, true);
      _enabled = true;
      return true;
    } catch (_) {
      if (revision == _revision) {
        _issue = LocalBackgroundIssue.failed;
        _enabled = false;
      }
      return false;
    } finally {
      if (revision == _revision) {
        _busy = false;
        _loaded = true;
        notifyListeners();
      }
    }
  }

  static LocalBackgroundIssue _issueFor(LocalRuntimeBackgroundResult result) =>
      result.errorCode == 'unavailable' || result.errorCode == null
      ? LocalBackgroundIssue.unavailable
      : result.errorCode == 'permission_denied'
      ? LocalBackgroundIssue.permissionDenied
      : LocalBackgroundIssue.failed;
}
