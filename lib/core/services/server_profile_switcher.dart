// Authenticated server-profile discovery and per-connection profile scoping.
//
// Reads `GET /api/profiles` (and best-effort `GET /api/profiles/active`)
// through the connection's authenticated DashboardClient. Never calls
// `POST /api/profiles/active`: that endpoint mutates the server's sticky CLI
// default rather than this client's selected profile.
import 'dart:convert';

import 'package:flutter/foundation.dart';

import 'connection_manager.dart';
import 'dashboard_api_client.dart';

/// Normalizes a Hermes server profile name (trimmed, or `null` when blank).
String? normalizeServerProfile(String? profile) {
  final trimmed = profile?.trim();
  return (trimmed == null || trimmed.isEmpty) ? null : trimmed;
}

/// Validates a plain Hermes profile name returned by the server or entered by
/// the user. Rejects path separators, whitespace, and control characters.
bool isValidServerProfileName(String name) {
  if (name.isEmpty || name.trim() != name) return false;
  if (name.contains('/') || name.contains('\\')) return false;
  if (RegExp(r'[\s\x00-\x1f\x7f]').hasMatch(name)) return false;
  return true;
}

/// Whether [connection] supports switching server profiles after login.
///
/// Only Dashboard-backed single-login connections route all session, history,
/// chat, and management calls through profile-scoped Dashboard/WS contracts.
/// Legacy API-server connections (port 8642) do not support `?profile=` on
/// `/api/sessions` or `/api/profiles` discovery and must stay unscoped.
/// The experimental local runtime likewise has one fixed, zero-tool profile.
bool supportsServerProfileSwitching(SavedConnection connection) =>
    connection.singleLogin && !connection.isLocalDevice;

/// Storage namespace scoped to a saved connection AND its selected server
/// profile.
///
/// When [profile] is `null`/blank (legacy or server-default), returns
/// [connectionId] unchanged so existing persisted preferences, pins, spaces,
/// caches, and tests remain backwards-compatible. When [profile] is named,
/// produces a distinct, collision-free key on the same connection id.
String connectionProfileScopeKey(String connectionId, String? profile) {
  final normalized = normalizeServerProfile(profile);
  if (normalized == null) return connectionId;
  return '$connectionId::profile:${Uri.encodeComponent(normalized)}';
}

/// Prefix matching profile-scoped keys for [connectionId] (excluding the base
/// unscoped key).
String connectionProfileScopePrefix(String connectionId) =>
    '$connectionId::profile:';

@immutable
class ServerProfileOption {
  const ServerProfileOption({
    required this.name,
    this.displayName,
    this.description,
    this.model,
    this.isDefault = false,
  });

  final String name;
  final String? displayName;
  final String? description;
  final String? model;
  final bool isDefault;

  /// Human-facing label: uses [displayName] when distinct from [name].
  String get title =>
      displayName != null && displayName!.isNotEmpty && displayName != name
      ? '$displayName ($name)'
      : name;
}

@immutable
class ServerProfileDirectory {
  const ServerProfileDirectory({
    required this.profiles,
    this.serverCurrentProfile,
  });

  final List<ServerProfileOption> profiles;

  /// Profile the running dashboard process is scoped to (from best-effort
  /// `GET /api/profiles/active` → `current`), or `null` when unknown.
  final String? serverCurrentProfile;
}

enum ServerProfileLoadFailureKind {
  /// Server does not implement `GET /api/profiles` (e.g. HTTP 404/405/501).
  unsupported,

  /// Authentication or authorization rejected (HTTP 401/403).
  auth,

  /// Server answered 2xx with invalid JSON, missing `profiles`, or invalid rows.
  malformed,

  /// Transport error, timeout, or 5xx/other HTTP failure.
  network,
}

class ServerProfileLoadException implements Exception {
  const ServerProfileLoadException(this.kind, {this.statusCode, this.detail});

  final ServerProfileLoadFailureKind kind;
  final int? statusCode;
  final String? detail;

  @override
  String toString() =>
      detail ??
      (statusCode != null
          ? 'HTTP $statusCode (${kind.name})'
          : 'Server profile load failed (${kind.name})');
}

/// Fetches available server profiles from an authenticated [DashboardClient].
///
/// Strictly validates `GET /api/profiles` so malformed or unsupported responses
/// fail closed instead of silently falling back to default. Reads
/// `GET /api/profiles/active` best-effort to label the server's current launch
/// profile, and never calls `POST /api/profiles/active`.
Future<ServerProfileDirectory> fetchServerProfiles(
  DashboardClient dashboard, {
  Duration timeout = const Duration(seconds: 15),
}) async {
  final res = await dashboard.apiRequest('GET', 'profiles', timeout: timeout);
  if (res.statusCode == 404 || res.statusCode == 405 || res.statusCode == 501) {
    throw ServerProfileLoadException(
      ServerProfileLoadFailureKind.unsupported,
      statusCode: res.statusCode,
      detail: dashboardErrorMessage(res),
    );
  }
  if (res.statusCode == 401 || res.statusCode == 403) {
    throw ServerProfileLoadException(
      ServerProfileLoadFailureKind.auth,
      statusCode: res.statusCode,
      detail: dashboardErrorMessage(res),
    );
  }
  if (res.statusCode < 200 || res.statusCode >= 300) {
    throw ServerProfileLoadException(
      ServerProfileLoadFailureKind.network,
      statusCode: res.statusCode,
      detail: dashboardErrorMessage(res),
    );
  }

  final Object? decoded;
  try {
    decoded = jsonDecode(res.body);
  } on FormatException {
    throw const ServerProfileLoadException(
      ServerProfileLoadFailureKind.malformed,
      detail: 'Invalid JSON response',
    );
  }
  if (decoded is! Map) {
    throw const ServerProfileLoadException(
      ServerProfileLoadFailureKind.malformed,
      detail: 'Expected JSON object',
    );
  }
  final rawProfiles = decoded['profiles'];
  if (rawProfiles is! List || rawProfiles.isEmpty) {
    throw const ServerProfileLoadException(
      ServerProfileLoadFailureKind.malformed,
      detail: 'Missing or empty profiles list',
    );
  }

  final seen = <String>{};
  final parsed = <ServerProfileOption>[];
  for (final item in rawProfiles) {
    if (item is! Map) {
      throw const ServerProfileLoadException(
        ServerProfileLoadFailureKind.malformed,
        detail: 'Profile entry is not an object',
      );
    }
    final rawName = item['name'];
    if (rawName is! String || !isValidServerProfileName(rawName)) {
      throw const ServerProfileLoadException(
        ServerProfileLoadFailureKind.malformed,
        detail: 'Invalid profile name',
      );
    }
    if (!seen.add(rawName)) continue;
    String? optionalString(Object? value) {
      if (value is! String) return null;
      final trimmed = value.trim();
      return trimmed.isEmpty ? null : trimmed;
    }

    parsed.add(
      ServerProfileOption(
        name: rawName,
        displayName: optionalString(item['display_name']),
        description: optionalString(item['description']),
        model: optionalString(item['model']),
        isDefault: item['is_default'] == true,
      ),
    );
  }

  if (parsed.isEmpty) {
    throw const ServerProfileLoadException(
      ServerProfileLoadFailureKind.malformed,
      detail: 'No valid profiles returned',
    );
  }

  // Best-effort read of the server's current launch profile for display only.
  String? currentProfile;
  try {
    final activeRes = await dashboard.apiRequest(
      'GET',
      'profiles/active',
      timeout: const Duration(seconds: 5),
    );
    if (activeRes.statusCode >= 200 && activeRes.statusCode < 300) {
      final activeDecoded = jsonDecode(activeRes.body);
      if (activeDecoded is Map) {
        final rawCurrent = activeDecoded['current'];
        if (rawCurrent is String && isValidServerProfileName(rawCurrent)) {
          currentProfile = rawCurrent;
        }
      }
    }
  } catch (_) {
    // Optional metadata: never fail discovery if /api/profiles/active fails.
  }

  return ServerProfileDirectory(
    profiles: List.unmodifiable(parsed),
    serverCurrentProfile: currentProfile,
  );
}
