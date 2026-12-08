import 'dart:async';
import 'dart:convert' show ascii, base64;
import 'dart:io' show Platform, SecurityContext;
import 'dart:typed_data';

import 'package:flutter/foundation.dart' show kIsWeb, visibleForTesting;
import 'package:flutter/services.dart'
    show MethodChannel, MissingPluginException, PlatformException;

/// Loads user-installed Android CA certificates (`AndroidCAStore` `user:*`
/// aliases) over a bounded platform channel so `dart:io` connections built by
/// `TlsClientFactory` can verify servers signed by user-trusted private CAs
/// while preserving system roots and strict hostname verification.
class AndroidUserCaStore {
  AndroidUserCaStore._();

  static const String channelName = 'com.hermesagent.hermes_android/user_ca';
  static const String methodGetCertificates = 'getUserCaCertificates';
  static const MethodChannel defaultChannel = MethodChannel(channelName);
  static const Duration defaultTimeout = Duration(seconds: 3);

  static const int maxCertificates = 64;
  static const int maxSingleCertificateDerBytes = 16 * 1024;
  static const int maxSingleCertificateBytes = 24 * 1024;
  static const int maxTotalBytes = 256 * 1024;

  static const String _pemBegin = '-----BEGIN CERTIFICATE-----';
  static const String _pemEnd = '-----END CERTIFICATE-----';

  static List<Uint8List> _trustedCertificates = const <Uint8List>[];
  static int _generation = 0;

  /// Validated, immutable PEM-encoded X.509 certificates loaded from Android's
  /// `AndroidCAStore` (`user:*` entries only). Empty on non-Android platforms,
  /// when no user CAs are installed, or if the channel is unavailable.
  static List<Uint8List> get trustedCertificates => _trustedCertificates;

  /// Loads or refreshes Android user-installed CA certificates.
  ///
  /// Non-Android platforms return immediately without invoking the channel.
  /// Channel failures, timeouts, empty results, and malformed certificates
  /// degrade safely without throwing, preserving system root verification.
  static Future<List<Uint8List>> load({
    MethodChannel? channel,
    bool Function()? isAndroid,
    Duration timeout = defaultTimeout,
  }) async {
    final generation = ++_generation;
    final android = isAndroid?.call() ?? (!kIsWeb && Platform.isAndroid);
    if (!android) {
      if (generation == _generation) {
        _trustedCertificates = const <Uint8List>[];
      }
      return _trustedCertificates;
    }

    final targetChannel = channel ?? defaultChannel;
    Object? raw;
    try {
      raw = await targetChannel
          .invokeMethod<Object?>(methodGetCertificates)
          .timeout(timeout);
    } on MissingPluginException {
      raw = null;
    } on PlatformException {
      raw = null;
    } on TimeoutException {
      raw = null;
    } catch (_) {
      raw = null;
    }

    final validated = sanitizeCertificates(raw);
    if (generation == _generation) {
      _trustedCertificates = validated;
    }
    return validated;
  }

  /// Defensively validates, deduplicates, and bounds raw PEM certificate
  /// buffers returned by the platform channel or tests.
  static List<Uint8List> sanitizeCertificates(Object? raw) {
    if (raw is! List) return const <Uint8List>[];
    final validated = <Uint8List>[];
    final seenKeys = <String>{};
    var totalBytes = 0;

    for (final entry in raw) {
      if (validated.length >= maxCertificates) break;
      if (entry is! Uint8List) continue;
      final candidate = _extractPemCandidate(entry);
      if (candidate == null) continue;
      if (seenKeys.contains(candidate.key)) continue;
      if (totalBytes + candidate.pemBytes.length > maxTotalBytes) continue;
      if (!_isValidX509Pem(candidate.pemBytes)) continue;
      seenKeys.add(candidate.key);
      validated.add(candidate.pemBytes);
      totalBytes += candidate.pemBytes.length;
    }

    if (validated.isEmpty) return const <Uint8List>[];
    return List<Uint8List>.unmodifiable(validated);
  }

  /// Validates a single PEM-encoded X.509 certificate buffer, returning an
  /// immutable canonical PEM copy or `null` when malformed or out of bounds.
  static Uint8List? validateCertificateBytes(Uint8List rawBytes) {
    final candidate = _extractPemCandidate(rawBytes);
    if (candidate == null) return null;
    if (!_isValidX509Pem(candidate.pemBytes)) return null;
    return candidate.pemBytes;
  }

  static ({Uint8List pemBytes, String key})? _extractPemCandidate(
    Uint8List rawBytes,
  ) {
    if (rawBytes.isEmpty || rawBytes.length > maxSingleCertificateBytes) {
      return null;
    }
    for (var i = 0; i < rawBytes.length; i++) {
      final b = rawBytes[i];
      final allowed =
          (b >= 0x20 && b <= 0x7E) || b == 0x0A || b == 0x0D || b == 0x09;
      if (!allowed) return null;
    }
    final text = String.fromCharCodes(rawBytes).trim();
    if (!text.startsWith(_pemBegin) || !text.endsWith(_pemEnd)) {
      return null;
    }
    if (text.length <= _pemBegin.length + _pemEnd.length) {
      return null;
    }
    final body = text.substring(_pemBegin.length, text.length - _pemEnd.length);
    // Reject multi-block payloads or embedded PEM headers/footers.
    if (body.contains('-----')) return null;

    final compact = StringBuffer();
    for (var i = 0; i < body.length; i++) {
      final code = body.codeUnitAt(i);
      if (code == 0x0A || code == 0x0D || code == 0x20 || code == 0x09) {
        continue;
      }
      compact.writeCharCode(code);
    }
    final base64Body = compact.toString();
    if (base64Body.isEmpty) return null;

    final Uint8List der;
    try {
      der = base64.decode(base64Body);
    } on FormatException {
      return null;
    }
    // DER-encoded X.509 certificates begin with ASN.1 SEQUENCE (0x30).
    if (der.isEmpty ||
        der.length > maxSingleCertificateDerBytes ||
        der[0] != 0x30) {
      return null;
    }

    final canonicalBase64 = base64.encode(der);
    final pemBytes = _formatPem(canonicalBase64);
    if (pemBytes.length > maxSingleCertificateBytes) return null;
    return (pemBytes: pemBytes, key: canonicalBase64);
  }

  static Uint8List _formatPem(String canonicalBase64) {
    final buffer = StringBuffer()..writeln(_pemBegin);
    for (var i = 0; i < canonicalBase64.length; i += 64) {
      final end = i + 64 < canonicalBase64.length
          ? i + 64
          : canonicalBase64.length;
      buffer.writeln(canonicalBase64.substring(i, end));
    }
    buffer.writeln(_pemEnd);
    return Uint8List.fromList(
      ascii.encode(buffer.toString()),
    ).asUnmodifiableView();
  }

  static bool _isValidX509Pem(Uint8List pemBytes) {
    for (var attempt = 0; attempt < 2; attempt++) {
      try {
        SecurityContext(
          withTrustedRoots: false,
        ).setTrustedCertificatesBytes(pemBytes);
        return true;
      } catch (_) {
        // A prior malformed certificate can leave an entry on BoringSSL's
        // thread-local error queue; retry once on a fresh throwaway context.
      }
    }
    return false;
  }

  @visibleForTesting
  static void reset() {
    _generation++;
    _trustedCertificates = const <Uint8List>[];
  }

  @visibleForTesting
  static void setTrustedCertificatesForTesting(List<Uint8List> certificates) {
    _generation++;
    _trustedCertificates = sanitizeCertificates(certificates);
  }
}
