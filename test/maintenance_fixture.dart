// Synthetic binding proof for transport doubles only, not deployment evidence.
import 'package:hermes_android/core/services/server_maintenance_release.dart';

Map<String, dynamic> maintenanceProof({String? binding}) => {
  'checkout_base': maintenanceCheckoutBase,
  'file_baseline_source': maintenancePriorSource,
  'prior_source': maintenancePriorSource,
  'prior_payload': maintenancePriorPayloadSha256,
  'prior_action': '46b6d44f-fc74-49ae-b6c2-a9381aa009be',
  'binding_digest': binding ?? 'a' * 64,
};
Map<String, dynamic> maintenanceInspection() => {
  'schema': 1,
  'state': 'inspected',
  'pid': 12345,
  'source': maintenanceSource,
  'payload': maintenancePayloadSha256,
  'voice_cooperation': 'not_needed',
  'voice_eligible': false,
  'voice_running': false,
  'voice_idle': false,
  'root_idle': true,
  'readiness_reasons': <String>[],
  ...maintenanceProof(),
};
