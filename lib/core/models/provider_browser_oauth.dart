/// Public, non-secret display fields for a browser PKCE session.
library;

import 'provider_oauth.dart';

class OAuthBrowserSession {
  final String id;
  final Uri authorizationUrl;
  final Duration lifetime;
  final Duration pollInterval;

  const OAuthBrowserSession({
    required this.id,
    required this.authorizationUrl,
    required this.lifetime,
    required this.pollInterval,
  });

  factory OAuthBrowserSession.fromJson(Map<String, dynamic> json) {
    final id = json['session_id'];
    final url = json['auth_url'];
    final expires = json['expires_in'];
    final interval = json['poll_interval'];
    final uri = url is String ? safeProviderAuthorizationUrl(url) : null;
    if (id is! String ||
        !OAuthDeviceSession.validSessionId(id) ||
        uri == null ||
        json['flow'] != 'pkce' ||
        expires is! num ||
        !expires.isFinite ||
        expires <= 0 ||
        interval is! num ||
        !interval.isFinite ||
        interval <= 0) {
      throw const FormatException('Unsupported browser OAuth session');
    }
    return OAuthBrowserSession(
      id: id,
      authorizationUrl: uri,
      lifetime: Duration(milliseconds: (expires.clamp(0, 900) * 1000).ceil()),
      pollInterval: Duration(milliseconds: (interval * 1000).ceil()),
    );
  }
}

bool _loopbackHost(String host) =>
    const {'localhost', '127.0.0.1', '::1'}.contains(host.toLowerCase());

/// Provider pages are HTTPS, except an explicitly loopback-literal test/development IdP.
Uri? safeProviderAuthorizationUrl(String value) {
  if (value.length > 16384 || value.contains(RegExp(r'[\s\x00-\x1f\x7f\\]'))) {
    return null;
  }
  final uri = Uri.tryParse(value);
  if (uri == null ||
      !uri.hasAuthority ||
      uri.host.isEmpty ||
      uri.userInfo.isNotEmpty ||
      uri.hasFragment) {
    return null;
  }
  final loopback = _loopbackHost(uri.host);
  if (uri.scheme == 'http') {
    return loopback ? uri : null;
  }
  if (uri.scheme != 'https' || (uri.hasPort && uri.port != 443 && !loopback)) {
    return null;
  }
  return uri;
}

class ProviderOAuthReturn {
  final String sessionId;
  final Uri uri;
  const ProviderOAuthReturn(this.sessionId, this.uri);
}

/// Recognizes only the dedicated Ares OAuth route. The value stays in memory just long
/// enough for the matching screen to submit it to Hermes; it is never logged or persisted.
ProviderOAuthReturn? parseProviderOAuthReturn(String? raw) {
  if (raw == null || raw.isEmpty || raw.length > 16384 || raw.trim() != raw) {
    return null;
  }
  final uri = Uri.tryParse(raw);
  if (uri == null ||
      uri.scheme != 'hermes' ||
      uri.host != 'oauth' ||
      uri.path != '/callback' ||
      uri.userInfo.isNotEmpty ||
      uri.hasPort ||
      uri.hasFragment) {
    return null;
  }
  final params = uri.queryParametersAll;
  if (params.keys.any(
    (key) => !const {'session', 'code', 'state', 'error'}.contains(key),
  )) {
    return null;
  }
  final sessions = params['session'];
  if (sessions == null ||
      sessions.length != 1 ||
      !OAuthDeviceSession.validSessionId(sessions.single)) {
    return null;
  }
  for (final key in const ['code', 'state', 'error']) {
    if ((params[key]?.length ?? 0) > 1) return null;
  }
  final code = params['code']?.singleOrNull;
  final error = params['error']?.singleOrNull;
  if ((code == null || code.isEmpty) && (error == null || error.isEmpty)) {
    return null;
  }
  return ProviderOAuthReturn(sessions.single, uri);
}
