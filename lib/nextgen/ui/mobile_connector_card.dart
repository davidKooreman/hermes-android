import 'dart:async';
import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:url_launcher/url_launcher.dart';

import '../../core/services/connection_manager.dart';
import '../../core/services/connector_push.dart';
import '../../l10n/app_localizations.dart';
import '../theme/nextgen_theme.dart';
import 'widgets.dart';

/// Nous's official `hermes-mobile-app-connector` plugin, delivered to Ares by
/// the Ares push relay (server/ares-push-relay): push alerts when Hermes
/// replies, needs an approval, asks a question or a cron job delivers, even
/// while Ares is closed. The card combines three facts: the connector's
/// server pairing, the relay's health, and whether this phone holds the keys.
class NgMobileConnectorCard extends StatefulWidget {
  const NgMobileConnectorCard({
    required this.dashboard,
    required this.connectionId,
    this.profile,
    this.push,
    super.key,
  });

  final DashboardClient dashboard;
  final String connectionId;
  final String? profile;

  /// Injectable for tests; defaults to the app-wide instance.
  final ConnectorPush? push;

  static const pluginName = 'hermes-mobile-app-connector';
  static const pluginUrl =
      'https://github.com/NousResearch/hermes-official-plugins/tree/main/'
      'hermes-mobile-app-connector';
  static const announcementUrl =
      'https://x.com/BkashJosi/status/2129999674946015389';
  static const installCommand = 'hermes plugins install $pluginName';
  static const relayInstallCommand = 'server/ares-push-relay/install.sh';

  @override
  State<NgMobileConnectorCard> createState() => _NgMobileConnectorCardState();
}

enum _ConnectorState {
  loading,
  paired,
  notPaired,
  relayMissing,
  missing,
  error,
}

class _NgMobileConnectorCardState extends State<NgMobileConnectorCard> {
  _ConnectorState _state = _ConnectorState.loading;
  // Server facts from the last completed refresh; local pairing changes are
  // re-derived against these without another network round trip.
  bool _serverChecked = false;
  bool _relayRunning = false;
  String? _detail;
  bool _busy = false;
  String? _actionError;
  int _generation = 0;

  ConnectorPush get _push => widget.push ?? ConnectorPush.instance;

  /// Link buttons start at the card's left edge like the rows above them.
  static final _flush = TextButton.styleFrom(
    padding: const EdgeInsets.only(right: 12),
    minimumSize: const Size(0, 40),
    tapTargetSize: MaterialTapTargetSize.shrinkWrap,
  );

  @override
  void initState() {
    super.initState();
    _push.state.addListener(_onLocal);
    unawaited(_refresh());
  }

  @override
  void didUpdateWidget(NgMobileConnectorCard old) {
    super.didUpdateWidget(old);
    if (!identical(old.dashboard, widget.dashboard) ||
        old.profile != widget.profile ||
        old.connectionId != widget.connectionId) {
      unawaited(_refresh());
    }
  }

  @override
  void dispose() {
    _push.state.removeListener(_onLocal);
    super.dispose();
  }

  /// Local pairing changed (native counters, pair/unpair): re-derive only.
  /// Never start a refresh here: refresh() itself updates the local state.
  void _onLocal() {
    if (!mounted || !_serverChecked) return;
    setState(() => _state = _derive());
  }

  _ConnectorState _derive() {
    if (_push.state.value.deliversRepliesFor(widget.connectionId)) {
      return _ConnectorState.paired;
    }
    return _relayRunning
        ? _ConnectorState.notPaired
        : _ConnectorState.relayMissing;
  }

  Future<void> _refresh({bool quiet = false}) async {
    final generation = ++_generation;
    if (mounted && !quiet) setState(() => _state = _ConnectorState.loading);
    try {
      final res = await widget.dashboard.apiRequest(
        'GET',
        'plugins/${NgMobileConnectorCard.pluginName}/pair',
        queryParameters: widget.profile == null
            ? null
            : {'profile': widget.profile!},
        timeout: const Duration(seconds: 8),
      );
      if (!mounted || generation != _generation) return;
      if (res.statusCode == 404) {
        setState(() => _state = _ConnectorState.missing);
        return;
      }
      if (res.statusCode != 200 || jsonDecode(res.body) is! Map) {
        setState(() {
          _state = _ConnectorState.error;
          _detail = 'HTTP ${res.statusCode}';
        });
        return;
      }
      await _push.refresh();
      final relay = await _push.relayStatus(widget.dashboard);
      if (!mounted || generation != _generation) return;
      setState(() {
        _detail = null;
        _serverChecked = true;
        _relayRunning = relay != null && relay['relay_running'] == true;
        _state = _derive();
      });
    } catch (e) {
      if (!mounted || generation != _generation) return;
      setState(() {
        _state = _ConnectorState.error;
        _detail = '$e';
      });
    }
  }

  Future<void> _run(Future<void> Function() action) async {
    setState(() {
      _busy = true;
      _actionError = null;
    });
    try {
      await action();
    } catch (e) {
      if (mounted) setState(() => _actionError = '$e');
    } finally {
      if (mounted) setState(() => _busy = false);
      await _refresh(quiet: true);
    }
  }

  Future<void> _pair() => _run(
    () => _push.pair(
      dashboard: widget.dashboard,
      connectionId: widget.connectionId,
      profile: widget.profile,
    ),
  );

  Future<void> _unpair() =>
      _run(() => _push.unpair(dashboard: widget.dashboard));

  Future<void> _open(String url) =>
      launchUrl(Uri.parse(url), mode: LaunchMode.externalApplication);

  @override
  Widget build(BuildContext context) {
    final c = NgColors.of(context);
    final ngL = AppLocalizations.of(context)!;
    final local = _push.state.value;
    final (
      IconData icon,
      NgTone tone,
      String status,
      String hint,
    ) = switch (_state) {
      _ConnectorState.loading => (
        Icons.hourglass_top_rounded,
        NgTone.neutral,
        ngL.ng_connector_checking,
        ngL.ng_connector_hint,
      ),
      _ConnectorState.paired => (
        Icons.notifications_active_rounded,
        NgTone.success,
        ngL.ng_connector_paired,
        ngL.ng_connector_this_phone(local.received, local.shown),
      ),
      _ConnectorState.notPaired => (
        Icons.notifications_paused_rounded,
        NgTone.warning,
        ngL.ng_connector_not_paired,
        ngL.ng_connector_not_paired_hint,
      ),
      _ConnectorState.relayMissing => (
        Icons.cloud_off_rounded,
        NgTone.warning,
        ngL.ng_connector_relay_missing,
        ngL.ng_connector_relay_missing_hint(
          NgMobileConnectorCard.relayInstallCommand,
        ),
      ),
      _ConnectorState.missing => (
        Icons.extension_off_outlined,
        NgTone.neutral,
        ngL.ng_connector_missing,
        ngL.ng_connector_missing_hint(NgMobileConnectorCard.installCommand),
      ),
      _ConnectorState.error => (
        Icons.error_outline_rounded,
        NgTone.warning,
        ngL.ng_connector_unavailable,
        _detail ?? ngL.ng_connector_hint,
      ),
    };
    return NgCard(
      key: const ValueKey('ng-mobile-connector-card'),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      ngL.ng_connector_title,
                      style: NgType.heading.copyWith(color: c.text),
                    ),
                    Text(hint, style: NgType.caption.copyWith(color: c.text3)),
                  ],
                ),
              ),
              const SizedBox(width: 8),
              // Flexible: at narrow widths with large text the status shares
              // the row with the title (and ellipsises) instead of overflowing.
              Flexible(
                child: NgPill(
                  status,
                  key: const ValueKey('ng-mobile-connector-status'),
                  tone: tone,
                ),
              ),
            ],
          ),
          if (_actionError != null) ...[
            const SizedBox(height: 8),
            Text(
              _actionError!,
              key: const ValueKey('ng-mobile-connector-error'),
              style: NgType.caption.copyWith(color: c.danger),
            ),
          ],
          const SizedBox(height: 8),
          Wrap(
            spacing: 4,
            runSpacing: 4,
            crossAxisAlignment: WrapCrossAlignment.center,
            children: [
              if (_state == _ConnectorState.notPaired)
                FilledButton.icon(
                  key: const ValueKey('ng-mobile-connector-pair'),
                  onPressed: _busy ? null : _pair,
                  icon: _busy
                      ? const SizedBox.square(
                          dimension: 16,
                          child: CircularProgressIndicator(strokeWidth: 2),
                        )
                      : const Icon(Icons.link_rounded, size: 18),
                  label: Text(
                    _busy ? ngL.ng_connector_pairing : ngL.ng_connector_pair,
                  ),
                ),
              if (_state == _ConnectorState.paired)
                OutlinedButton.icon(
                  key: const ValueKey('ng-mobile-connector-unpair'),
                  onPressed: _busy ? null : _unpair,
                  icon: const Icon(Icons.link_off_rounded, size: 18),
                  label: Text(ngL.ng_connector_unpair),
                ),
              TextButton.icon(
                key: const ValueKey('ng-mobile-connector-plugin-link'),
                style: _flush,
                onPressed: () => _open(NgMobileConnectorCard.pluginUrl),
                icon: const Icon(Icons.open_in_new, size: 18),
                label: Text(ngL.ng_connector_plugin_page),
              ),
              TextButton.icon(
                key: const ValueKey('ng-mobile-connector-announcement-link'),
                style: _flush,
                onPressed: () => _open(NgMobileConnectorCard.announcementUrl),
                icon: const Icon(Icons.campaign_outlined, size: 18),
                label: Text(ngL.ng_connector_announcement),
              ),
              TextButton.icon(
                key: const ValueKey('ng-mobile-connector-refresh'),
                style: _flush,
                onPressed: _state == _ConnectorState.loading || _busy
                    ? null
                    : _refresh,
                icon: const Icon(Icons.refresh, size: 18),
                label: Text(ngL.ng_connector_refresh),
              ),
            ],
          ),
        ],
      ),
    );
  }
}
