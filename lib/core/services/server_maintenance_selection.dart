import 'dart:convert';

import 'package:crypto/crypto.dart';
import 'package:flutter/foundation.dart';

import 'server_maintenance_release.dart';

/// Frozen, explicitly reviewed predecessor and host binding, never an arbitrary
/// rollback source inferred from a later active_source string.
@immutable
class MaintenanceSelection {
  const MaintenanceSelection._(
    this.source,
    this.payload,
    this.priorAction,
    this.bindingDigest,
  );
  final String source;
  final String payload;
  final String priorAction;
  final String bindingDigest;

  static MaintenanceSelection? fromJson(Object? raw) {
    if (raw is! Map<String, dynamic>) return null;
    final source = raw['source'];
    final payload = raw['payload'];
    final action = raw['priorAction'];
    final binding = raw['bindingDigest'];
    if (!((source == maintenancePriorSource &&
                payload == maintenancePriorPayloadSha256) ||
            (source == maintenanceOverlaySource &&
                payload == maintenanceOverlayPayloadSha256)) ||
        action is! String ||
        !RegExp(
          r'^[0-9a-f]{8}-[0-9a-f]{4}-4[0-9a-f]{3}-[89ab][0-9a-f]{3}-[0-9a-f]{12}$',
        ).hasMatch(action) ||
        binding is! String ||
        !RegExp(r'^[0-9a-f]{64}$').hasMatch(binding)) {
      return null;
    }
    return MaintenanceSelection._(
      source as String,
      payload as String,
      action,
      binding,
    );
  }

  Map<String, dynamic> toJson() => {
    'source': source,
    'payload': payload,
    'priorAction': priorAction,
    'bindingDigest': bindingDigest,
  };

  static MaintenanceSelection? fromReceipt(Map<String, dynamic> data) {
    final binding = data['binding'];
    Object? canonical(Object? value) {
      if (value is Map<String, dynamic>) {
        final keys = value.keys.toList()..sort();
        return {for (final key in keys) key: canonical(value[key])};
      }
      if (value is List) return value.map(canonical).toList();
      return value;
    }

    final digest = binding is Map<String, dynamic>
        ? sha256
              .convert(
                utf8.encode(
                  jsonEncode(canonical(binding)).replaceAllMapped(
                    RegExp(r'[\u0080-\uFFFF]'),
                    (m) =>
                        '\\u${m[0]!.codeUnitAt(0).toRadixString(16).padLeft(4, '0')}',
                  ),
                ),
              )
              .toString()
        : data['binding_digest'];
    if (data['checkout_base'] != maintenanceCheckoutBase ||
        (data['binding_digest'] != null && data['binding_digest'] != digest) ||
        data['file_baseline_source'] != data['prior_source'] ||
        (binding is Map<String, dynamic> &&
            (binding['source'] != data['source'] ||
                binding['payload'] != data['payload'] ||
                binding['checkout_base'] != maintenanceCheckoutBase ||
                binding['file_baseline_source'] !=
                    data['file_baseline_source'] ||
                binding['prior_source'] != data['prior_source'] ||
                binding['prior_action'] != data['prior_action'] ||
                binding['prior_payload'] != data['prior_payload']))) {
      return null;
    }
    return fromJson({
      'source': data['prior_source'],
      'payload': data['prior_payload'],
      'priorAction': data['prior_action'],
      'bindingDigest': digest,
    });
  }

  bool matches(MaintenanceSelection other) =>
      source == other.source &&
      payload == other.payload &&
      priorAction == other.priorAction &&
      bindingDigest == other.bindingDigest;
}
