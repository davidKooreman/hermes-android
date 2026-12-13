import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';

import '../parked_automotive.dart';
import '../play_build.dart';

/// Phone use: Hermes (on this device OR a remote server) runs `phone_*` tools on
/// this phone through Ares. This file is the Dart side of the native
/// `com.hermesagent.ares/phone_use` channel (Kotlin `PhoneUseHostApi`), plus
/// the pure policy shared by the settings page and the request broker.
///
/// The native engine re-checks every toggle and blocks Ares itself, password
/// fields and protected system apps on its own; nothing here can widen that.
const String phoneUseChannelName = 'com.hermesagent.ares/phone_use';

/// Category keys, identical to Kotlin `PhoneCategory.key`.
abstract final class PhoneCategories {
  static const screenRead = 'screen_read';
  static const screenControl = 'screen_control';
  static const apps = 'apps';
  static const calendar = 'calendar';
  static const contacts = 'contacts';
  static const messaging = 'messaging';
  static const alarms = 'alarms';
  static const location = 'location';
  static const notifications = 'notifications';
  static const clipboard = 'clipboard';

  static const all = <String>[
    screenRead,
    screenControl,
    apps,
    calendar,
    contacts,
    messaging,
    alarms,
    location,
    notifications,
    clipboard,
  ];

  static const allSet = <String>{
    screenRead,
    screenControl,
    apps,
    calendar,
    contacts,
    messaging,
    alarms,
    location,
    notifications,
    clipboard,
  };

  /// Categories supported by the iOS native plugin (`docs/phone-use-ios.md`).
  static const iosSupportedSet = <String>{
    apps,
    calendar,
    contacts,
    messaging,
    location,
    clipboard,
  };

  /// Categories in the Google Play build, which ships without the
  /// accessibility service (no reading or controlling the screen).
  static const playSupportedSet = <String>{
    apps,
    calendar,
    contacts,
    messaging,
    alarms,
    location,
    notifications,
    clipboard,
  };

  /// Categories with no state-changing tool never ask, so "allow without
  /// asking" is meaningless for them.
  static const withActions = <String>{
    screenControl,
    apps,
    calendar,
    messaging,
    alarms,
    clipboard,
  };
}

/// Prominent in-app disclosure categories, identical to Kotlin
/// `PhoneUseSettings.DISCLOSURE_KEYS`.
abstract final class PhoneDisclosures {
  static const accessibility = 'accessibility';
  static const notifications = 'notifications';
  static const calendar = 'calendar';
  static const contacts = 'contacts';
  static const location = 'location';

  static const all = <String>[
    accessibility,
    notifications,
    calendar,
    contacts,
    location,
  ];

  /// Returns the disclosure key required for [category], or null if none.
  static String? forCategory(String category) => switch (category) {
    PhoneCategories.screenRead ||
    PhoneCategories.screenControl => accessibility,
    PhoneCategories.notifications => notifications,
    PhoneCategories.calendar => calendar,
    PhoneCategories.contacts => contacts,
    PhoneCategories.location => location,
    _ => null,
  };
}

/// Tool wire names (`phone_<wire>`), identical to Kotlin `PhoneTool`.
abstract final class PhoneTools {
  static const categoryOf = <String, String?>{
    'status': null,
    'screen_read': PhoneCategories.screenRead,
    'screenshot': PhoneCategories.screenRead,
    'tap': PhoneCategories.screenControl,
    'type': PhoneCategories.screenControl,
    'swipe': PhoneCategories.screenControl,
    'scroll': PhoneCategories.screenControl,
    'navigate': PhoneCategories.screenControl,
    'open_app': PhoneCategories.apps,
    'open_url': PhoneCategories.apps,
    'calendar_read': PhoneCategories.calendar,
    'calendar_create': PhoneCategories.calendar,
    'contacts_search': PhoneCategories.contacts,
    'sms_draft': PhoneCategories.messaging,
    'call_draft': PhoneCategories.messaging,
    'alarm': PhoneCategories.alarms,
    'location': PhoneCategories.location,
    'notifications_read': PhoneCategories.notifications,
    'clipboard_read': PhoneCategories.clipboard,
    'clipboard_write': PhoneCategories.clipboard,
  };

  static const stateChanging = <String>{
    'tap',
    'type',
    'swipe',
    'scroll',
    'navigate',
    'open_app',
    'open_url',
    'calendar_create',
    'sms_draft',
    'call_draft',
    'alarm',
    'clipboard_write',
  };

  static bool isKnown(String wire) => categoryOf.containsKey(wire);
}

@immutable
class PhoneUseSettings {
  const PhoneUseSettings({
    this.masterEnabled = false,
    this.enabled = const {},
    this.allowWithoutAsking = const {},
    this.disclosuresAccepted = const {},
  });

  final bool masterEnabled;
  final Set<String> enabled;
  final Set<String> allowWithoutAsking;
  final Set<String> disclosuresAccepted;

  bool categoryOn(String category) =>
      masterEnabled && enabled.contains(category);

  bool hasAcceptedDisclosure(String disclosureKey) =>
      disclosuresAccepted.contains(disclosureKey);

  /// Fail-closed: unknown tools and state-changing tools ask unless the user
  /// allowed that category without asking.
  bool requiresApproval(String wire) {
    if (!PhoneTools.isKnown(wire)) return true;
    if (!PhoneTools.stateChanging.contains(wire)) return false;
    final category = PhoneTools.categoryOf[wire];
    return category == null || !allowWithoutAsking.contains(category);
  }

  PhoneUseSettings copyWith({
    bool? masterEnabled,
    Set<String>? enabled,
    Set<String>? allowWithoutAsking,
    Set<String>? disclosuresAccepted,
  }) => PhoneUseSettings(
    masterEnabled: masterEnabled ?? this.masterEnabled,
    enabled: enabled ?? this.enabled,
    allowWithoutAsking: allowWithoutAsking ?? this.allowWithoutAsking,
    disclosuresAccepted: disclosuresAccepted ?? this.disclosuresAccepted,
  );

  /// Same shape as Kotlin `PhoneUseSettings.toJson`.
  Map<String, Object?> toMap() => {
    'version': 1,
    'master_enabled': masterEnabled,
    'categories': {for (final c in PhoneCategories.all) c: enabled.contains(c)},
    'allow_without_asking': {
      for (final c in PhoneCategories.all) c: allowWithoutAsking.contains(c),
    },
    'disclosures_accepted': {
      for (final d in PhoneDisclosures.all) d: disclosuresAccepted.contains(d),
    },
  };

  /// Only literal `true` enables anything (mirrors Kotlin).
  factory PhoneUseSettings.fromMap(Object? raw) {
    if (raw is! Map) return const PhoneUseSettings();
    Set<String> flags(Object? m, List<String> allowedKeys) => m is Map
        ? {
            for (final k in allowedKeys)
              if (m[k] == true) k,
          }
        : const {};
    return PhoneUseSettings(
      masterEnabled: raw['master_enabled'] == true,
      enabled: flags(raw['categories'], PhoneCategories.all),
      allowWithoutAsking: flags(
        raw['allow_without_asking'],
        PhoneCategories.all,
      ),
      disclosuresAccepted: flags(
        raw['disclosures_accepted'],
        PhoneDisclosures.all,
      ),
    );
  }
}

@immutable
class PhoneUseStatus {
  const PhoneUseStatus({
    required this.supported,
    this.settings = const PhoneUseSettings(),
    this.accessibilityEnabled = false,
    this.notificationAccessEnabled = false,
    this.screenshotSupported = false,
    this.permissions = const {},
    this.sdkInt = 0,
    Set<String>? supportedCategories,
  }) : supportedCategories = supported
           ? (supportedCategories ?? PhoneCategories.allSet)
           : const <String>{};

  static const unsupported = PhoneUseStatus(supported: false);

  final bool supported;
  final PhoneUseSettings settings;
  final bool accessibilityEnabled;
  final bool notificationAccessEnabled;
  final bool screenshotSupported;
  final Map<String, bool> permissions;
  final int sdkInt;

  /// Tool categories supported on this platform/device.
  final Set<String> supportedCategories;

  factory PhoneUseStatus.fromMap(
    Object? raw, {
    Set<String>? fallbackCategories,
  }) {
    if (raw is! Map || raw['supported'] != true) return unsupported;
    final perms = raw['permissions'];
    final rawCats = raw['supported_categories'] ?? raw['supportedCategories'];
    final Set<String>? parsedCats = rawCats is List
        ? {
            for (final item in rawCats)
              if (item is String && PhoneCategories.allSet.contains(item)) item,
          }
        : fallbackCategories;
    if (parsedCats != null && parsedCats.isEmpty) return unsupported;
    return PhoneUseStatus(
      supported: true,
      settings: PhoneUseSettings.fromMap(raw['settings']),
      accessibilityEnabled: raw['accessibilityEnabled'] == true,
      notificationAccessEnabled: raw['notificationAccessEnabled'] == true,
      screenshotSupported: raw['screenshotSupported'] == true,
      permissions: perms is Map
          ? {
              for (final e in perms.entries)
                if (e.key is String) e.key as String: e.value == true,
            }
          : const {},
      sdkInt: (raw['sdkInt'] as num?)?.toInt() ?? 0,
      supportedCategories: parsedCats,
    );
  }
}

/// Native seam (swappable in tests).
class PhoneUsePlatform {
  PhoneUsePlatform({MethodChannel? channel})
    : _channel = channel ?? const MethodChannel(phoneUseChannelName);

  static PhoneUsePlatform instance = PhoneUsePlatform();

  final MethodChannel _channel;
  PhoneUseStatus? _last;

  /// The last status read (no I/O); null before the first [status] call.
  PhoneUseStatus? get lastStatus => _last;

  /// Tool categories supported on [platform].
  ///
  /// Android supports every category, except that the Google Play build has
  /// no screen categories and parked Automotive has none at all.
  /// iOS supports the App Store–compliant subset (`apps`, `calendar`,
  /// `contacts`, `messaging`, `location`, `clipboard`). Desktop and web return
  /// empty.
  static Set<String> supportedCategoriesFor({
    TargetPlatform? platform,
    bool isWeb = kIsWeb,
    bool parkedAutomotive = isParkedAutomotive,
    bool playBuild = isPlayBuild,
  }) {
    if (isWeb || parkedAutomotive) return const <String>{};
    return switch (platform ?? defaultTargetPlatform) {
      TargetPlatform.android =>
        playBuild ? PhoneCategories.playSupportedSet : PhoneCategories.allSet,
      TargetPlatform.iOS => PhoneCategories.iosSupportedSet,
      TargetPlatform.fuchsia ||
      TargetPlatform.linux ||
      TargetPlatform.macOS ||
      TargetPlatform.windows => const <String>{},
    };
  }

  /// Categories supported by this platform instance. Subclasses/tests may
  /// override to exercise platform subsets (e.g. a future iOS subset).
  Set<String> get supportedCategories => supportedCategoriesFor();

  /// Whether this platform and build can host Phone use at all.
  bool get isSupportedPlatform => supportedCategories.isNotEmpty;

  Future<PhoneUseStatus> status() async {
    if (!isSupportedPlatform) return _last = PhoneUseStatus.unsupported;
    try {
      return _last = PhoneUseStatus.fromMap(
        await _channel.invokeMethod<Object?>('getStatus'),
        fallbackCategories: supportedCategories,
      );
    } on MissingPluginException {
      return _last = PhoneUseStatus.unsupported;
    } on PlatformException {
      return _last = PhoneUseStatus.unsupported;
    }
  }

  Future<PhoneUseStatus> saveSettings(PhoneUseSettings settings) async {
    if (!isSupportedPlatform) return _last = PhoneUseStatus.unsupported;
    final raw = await _channel.invokeMethod<Object?>('saveSettings', {
      'settings': settings.toMap(),
    });
    return _last = PhoneUseStatus.fromMap(
      raw,
      fallbackCategories: supportedCategories,
    );
  }

  Future<List<Map<String, Object?>>> audit({int limit = 100}) async {
    if (!isSupportedPlatform) return const [];
    final raw = await _channel.invokeMethod<Object?>('readAudit', {
      'limit': limit,
    });
    if (raw is! List) return const [];
    return [
      for (final e in raw)
        if (e is Map) {for (final k in e.keys) k.toString(): e[k]},
    ];
  }

  Future<void> clearAudit() => _channel.invokeMethod<Object?>('clearAudit');

  Future<bool> openAccessibilitySettings() async =>
      await _channel.invokeMethod<Object?>('openAccessibilitySettings') == true;

  Future<bool> openNotificationAccessSettings() async =>
      await _channel.invokeMethod<Object?>('openNotificationAccessSettings') ==
      true;

  Future<bool> requestPermission(String group) async =>
      await _channel.invokeMethod<Object?>('requestPermission', {
        'group': group,
      }) ==
      true;

  /// Runs one phone tool through the native engine (policy + audit). Never
  /// throws: a channel failure becomes an `{ok: false}` result.
  Future<Map<String, Object?>> execute(
    String wire,
    Map<String, Object?> args, {
    Duration timeout = const Duration(seconds: 20),
  }) async {
    if (!isSupportedPlatform) {
      return const {
        'ok': false,
        'error': 'phone_use_unsupported',
        'message': 'Phone use is not available on this device or Ares build.',
      };
    }
    try {
      final raw = await _channel
          .invokeMethod<Object?>('execute', {
            'method': wire,
            'args': args,
            'timeoutMs': timeout.inMilliseconds,
          })
          .timeout(timeout + const Duration(seconds: 2));
      if (raw is Map) return {for (final k in raw.keys) k.toString(): raw[k]};
      return const {
        'ok': false,
        'error': 'phone_bad_answer',
        'message': 'Ares returned no result.',
      };
    } on TimeoutException {
      return const {
        'ok': false,
        'error': 'timeout',
        'message': 'The phone did not finish the action in time.',
      };
    } on MissingPluginException {
      return const {
        'ok': false,
        'error': 'phone_use_unsupported',
        'message': 'Phone use is not available in this Ares build.',
      };
    } on PlatformException catch (e) {
      return {
        'ok': false,
        'error': 'phone_platform_error',
        'message': e.message ?? e.code,
      };
    }
  }

  /// Whether this connection should declare `client_toolsets: [phone]`:
  /// supported on this device and the master switch is on. Refreshes status.
  Future<bool> shouldDeclare() async {
    final s = await status();
    return s.supported && s.settings.masterEnabled;
  }
}
