// Build/platform gate for the desktop Local Hermes runtime.
//
// The desktop runtime installs the official Hermes Agent into an Ares-owned
// directory and runs `hermes serve` on private loopback. It is never compiled
// into the Android path: Android keeps the embedded MethodChannel runtime.
//
// `ARES_DESKTOP_LOCAL_RUNTIME` is a compile-time define:
// - unset: on for Windows and Linux, off for macOS (the Mac App Store build is
//   App Sandboxed and may not download or execute code);
// - `true`: on (the direct-download macOS DMG, signed without the sandbox);
// - `false`: off everywhere.
import 'package:flutter/foundation.dart';

/// Raw value of the `ARES_DESKTOP_LOCAL_RUNTIME` define ('' when unset).
const String desktopLocalRuntimeDefine = String.fromEnvironment(
  'ARES_DESKTOP_LOCAL_RUNTIME',
);

/// Hermes's default dashboard port, probed by the Mac App Store build's
/// "Connect to Hermes on this Mac" option.
const int hermesDefaultDashboardPort = 9119;

/// Whether the desktop runtime is enabled for [platform] given the raw define
/// value. Pure, so tests can cover every platform/define combination.
bool desktopLocalRuntimeEnabledFor(
  TargetPlatform platform, {
  String define = desktopLocalRuntimeDefine,
  bool isWeb = kIsWeb,
}) {
  if (isWeb) return false;
  final value = define.trim().toLowerCase();
  switch (platform) {
    case TargetPlatform.windows:
    case TargetPlatform.linux:
      return value != 'false';
    case TargetPlatform.macOS:
      return value == 'true';
    case TargetPlatform.android:
    case TargetPlatform.iOS:
    case TargetPlatform.fuchsia:
      return false;
  }
}

/// True on a desktop build that installs and runs Hermes itself.
///
/// Uses [defaultTargetPlatform], so `flutter test` (which reports Android
/// unless a test overrides it) never turns the desktop runtime on by accident.
bool get isDesktopLocalRuntimeEnabled =>
    desktopLocalRuntimeEnabledFor(defaultTargetPlatform);

/// Whether a macOS build without the desktop runtime (the Mac App Store
/// configuration) should offer "Connect to Hermes on this Mac" instead.
bool macLoopbackConnectOfferedFor(
  TargetPlatform platform, {
  String define = desktopLocalRuntimeDefine,
  bool isWeb = kIsWeb,
}) =>
    !isWeb &&
    platform == TargetPlatform.macOS &&
    !desktopLocalRuntimeEnabledFor(platform, define: define, isWeb: isWeb);

bool get offersMacLoopbackConnect =>
    macLoopbackConnectOfferedFor(defaultTargetPlatform);
