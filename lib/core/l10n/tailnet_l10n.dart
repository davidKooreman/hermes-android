// ignore_for_file: non_constant_identifier_names

import 'package:hermes_android/l10n/app_localizations.dart';

/// Localized embedded-tailnet UI strings. These getters intentionally live in
/// an extension so the checked-in generated localizations need no manual edit;
/// the matching ARB keys are ready for the next normal localization generation.
extension TailnetAppLocalizations on AppLocalizations {
  String get tailnet_title => 'Embedded Tailscale';
  String get tailnet_subtitle =>
      'Route only this saved Hermes host and port through an in-process node. No Android VPN is used.';
  String get tailnet_enable => 'Use embedded Tailscale for this connection';
  String get tailnet_unavailable =>
      'Native Tailscale support is not present in this build. The connection remains unchanged.';
  String get tailnet_auth_key => 'Tailscale auth key';
  String get tailnet_auth_key_hint =>
      'Required for first registration; cleared after success';
  String get tailnet_auth_key_masked => 'Auth key stored securely: ';
  String get tailnet_control_url => 'Control URL (optional, for Headscale)';
  String get tailnet_control_url_hint => 'https://headscale.example';
  String get tailnet_hostname => 'Tailnet hostname';
  String get tailnet_ephemeral => 'Ephemeral node';
  String get tailnet_ephemeral_hint =>
      'Remove this node automatically after it goes offline.';
  String get tailnet_status => 'Node status';
  String get tailnet_retry => 'Retry start';
  String get tailnet_forget => 'Forget node';
  String get tailnet_forget_title => 'Forget this Tailscale node?';
  String get tailnet_forget_body =>
      'Ares will log the node out, close its proxy, disable this connection’s opt-in, and erase the saved auth key. Reusable node state cannot be restored after a successful logout.';
  String get tailnet_forget_confirm => 'Forget node';
  String get tailnet_cancel => 'Cancel';
  String get tailnet_acl_guidance =>
      'Use a tagged, reusable auth key restricted to this device. The tailnet ACL must allow this node to reach only the Hermes host and port. External URLs, browser sign-in, WebRTC, and radio are not routed.';
  String get tailnet_validation =>
      'Check the hostname, control URL, and tskey- auth key. The control URL cannot contain credentials, a query, or a fragment.';
  String get tailnet_save_first =>
      'Save this connection before configuring embedded Tailscale.';
  String get tailnet_operation_failed =>
      'The Tailscale settings could not be changed. No direct-network fallback was enabled.';
}
