/// Device-local restoration metadata for a host-managed provider OAuth flow.
///
/// The host remains the authority and keeps every provider token. Only the
/// temporary device-session display fields needed to resume polling are saved.
library;

import 'dart:async';
import 'dart:convert';

import 'package:shared_preferences/shared_preferences.dart';

import '../models/provider_oauth.dart';
import 'connection_manager.dart';
import 'server_profile_switcher.dart';

class PendingProviderOAuthFlow {
  const PendingProviderOAuthFlow({
    required this.providerId,
    required this.session,
    required this.expiresAt,
  });

  final String providerId;
  final OAuthDeviceSession? session;
  final DateTime expiresAt;
}

class ProviderOAuthFlowStore {
  const ProviderOAuthFlowStore(this.preferences);

  static const keyPrefix = 'ares.provider_oauth_pending.';
  static const _defaultProfile = '__default__';
  static const _pendingIntentLifetime = Duration(minutes: 15);

  final SharedPreferences preferences;

  String keyFor(SavedConnection connection) {
    final profile =
        normalizeServerProfile(connection.gatewayProfile) ?? _defaultProfile;
    return '$keyPrefix${Uri.encodeComponent(connection.id)}::profile:'
        '${Uri.encodeComponent(profile)}';
  }

  PendingProviderOAuthFlow? read(SavedConnection connection, {DateTime? now}) {
    final key = keyFor(connection);
    final raw = preferences.getString(key);
    if (raw == null) return null;
    try {
      final decoded = jsonDecode(raw);
      if (decoded is! Map) throw const FormatException('Invalid OAuth flow');
      final json = Map<String, dynamic>.from(decoded);
      final providerId = json['provider_id'];
      final expiresMs = json['expires_at_ms'];
      if (providerId is! String ||
          !OAuthProvider.validId(providerId) ||
          expiresMs is! int) {
        throw const FormatException('Invalid OAuth flow');
      }
      final expiresAt = DateTime.fromMillisecondsSinceEpoch(expiresMs);
      if (!expiresAt.isAfter(now ?? DateTime.now())) {
        unawaited(preferences.remove(key));
        return null;
      }
      final rawSession = json['session'];
      OAuthDeviceSession? session;
      if (rawSession != null) {
        if (rawSession is! Map) {
          throw const FormatException('Invalid OAuth session');
        }
        final parsed = OAuthDeviceSession.fromJson(
          Map<String, dynamic>.from(rawSession),
        );
        session = OAuthDeviceSession(
          id: parsed.id,
          userCode: parsed.userCode,
          verificationUrl: parsed.verificationUrl,
          lifetime: expiresAt.difference(now ?? DateTime.now()),
          pollInterval: parsed.pollInterval,
        );
      }
      return PendingProviderOAuthFlow(
        providerId: providerId,
        session: session,
        expiresAt: expiresAt,
      );
    } catch (_) {
      // Corrupt or stale restoration metadata must never block normal launch.
      unawaited(preferences.remove(key));
      return null;
    }
  }

  Future<void> begin(SavedConnection connection, String providerId) {
    return _write(
      connection,
      providerId,
      null,
      DateTime.now().add(_pendingIntentLifetime),
    );
  }

  Future<void> save(
    SavedConnection connection,
    String providerId,
    OAuthDeviceSession session,
  ) {
    return _write(
      connection,
      providerId,
      session,
      DateTime.now().add(session.lifetime),
    );
  }

  Future<void> _write(
    SavedConnection connection,
    String providerId,
    OAuthDeviceSession? session,
    DateTime expiresAt,
  ) {
    if (!OAuthProvider.validId(providerId)) {
      throw ArgumentError.value(providerId, 'providerId');
    }
    final value = <String, dynamic>{
      'version': 1,
      'provider_id': providerId,
      'expires_at_ms': expiresAt.millisecondsSinceEpoch,
      if (session != null)
        'session': {
          'session_id': session.id,
          'flow': 'device_code',
          'user_code': session.userCode,
          'verification_url': session.verificationUrl.toString(),
          'expires_in': session.lifetime.inMilliseconds / 1000,
          'poll_interval': session.pollInterval.inMilliseconds / 1000,
        },
    };
    return preferences.setString(keyFor(connection), jsonEncode(value));
  }

  Future<void> clear(
    SavedConnection connection, {
    String? providerId,
    String? sessionId,
  }) async {
    final key = keyFor(connection);
    final raw = preferences.getString(key);
    if (raw == null) return;
    if (providerId != null || sessionId != null) {
      try {
        final decoded = jsonDecode(raw);
        if (decoded is! Map) throw const FormatException('Invalid OAuth flow');
        final json = Map<String, dynamic>.from(decoded);
        if (providerId != null && json['provider_id'] != providerId) return;
        final session = json['session'];
        if (sessionId != null &&
            (session is! Map || session['session_id'] != sessionId)) {
          return;
        }
      } catch (_) {
        // Malformed data is safe to remove; it cannot identify a live flow.
      }
    }
    await preferences.remove(key);
  }
}
