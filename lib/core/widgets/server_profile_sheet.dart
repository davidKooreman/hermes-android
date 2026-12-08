// Shared server-profile picker bottom sheet for Classic and NextGen.
//
// Discovers available profiles via authenticated `GET /api/profiles` (and
// best-effort `GET /api/profiles/active`), never mutating the server's global
// CLI default. Handles loading, unsupported, auth, malformed, and network
// failures with Retry while keeping the current connection usable.
import 'dart:async';

import 'package:flutter/material.dart';
import 'package:http/http.dart' as http;

import '../../nextgen/theme/nextgen_theme.dart';
import '../../nextgen/ui/widgets.dart';
import '../l10n/l10n.dart';
import '../services/connection_manager.dart';
import '../services/server_profile_switcher.dart';
import '../theme/hermes_theme.dart';
import 'hermes_components.dart';

/// Explicit choice returned by [showServerProfileSheet].
///
/// Wraps [profile] so choosing Server default (`profile == null`) is distinct
/// from dismissing the sheet (`showServerProfileSheet` returning `null`).
@immutable
class ServerProfileSelection {
  const ServerProfileSelection(this.profile);

  /// Selected Hermes profile name, or `null` for Server default.
  final String? profile;
}

typedef ServerProfileLoader = Future<ServerProfileDirectory> Function();

/// Opens the server-profile picker sheet for [connection].
///
/// Pass [dashboard] to reuse an existing authenticated [DashboardClient]
/// (the sheet will not close a borrowed client). When [dashboard] is null, the
/// sheet constructs and owns a [DashboardClient] from [connection] and closes
/// it on disposal.
Future<ServerProfileSelection?> showServerProfileSheet(
  BuildContext context, {
  required SavedConnection connection,
  DashboardClient? dashboard,
  http.Client? testHttpClient,
  ServerProfileLoader? loadProfiles,
  bool useNextGenTheme = false,
}) {
  Widget buildSheet(BuildContext sheetContext) => _ServerProfileSheetBody(
    connection: connection,
    borrowedDashboard: dashboard,
    testHttpClient: testHttpClient,
    loadProfiles: loadProfiles,
    useNextGenTheme: useNextGenTheme,
  );

  if (useNextGenTheme) {
    return showNgSheet<ServerProfileSelection>(context, builder: buildSheet);
  }
  return showModalBottomSheet<ServerProfileSelection>(
    context: context,
    showDragHandle: true,
    isScrollControlled: true,
    useSafeArea: true,
    builder: buildSheet,
  );
}

class _ServerProfileSheetBody extends StatefulWidget {
  const _ServerProfileSheetBody({
    required this.connection,
    this.borrowedDashboard,
    this.testHttpClient,
    this.loadProfiles,
    required this.useNextGenTheme,
  });

  final SavedConnection connection;
  final DashboardClient? borrowedDashboard;
  final http.Client? testHttpClient;
  final ServerProfileLoader? loadProfiles;
  final bool useNextGenTheme;

  @override
  State<_ServerProfileSheetBody> createState() =>
      _ServerProfileSheetBodyState();
}

class _ServerProfileSheetBodyState extends State<_ServerProfileSheetBody> {
  DashboardClient? _ownedDashboard;
  int _generation = 0;
  bool _loading = true;
  ServerProfileDirectory? _directory;
  ServerProfileLoadFailureKind? _failureKind;

  String? get _currentProfile =>
      normalizeServerProfile(widget.connection.gatewayProfile);

  @override
  void initState() {
    super.initState();
    unawaited(_load());
  }

  @override
  void dispose() {
    _generation++;
    _ownedDashboard?.close();
    _ownedDashboard = null;
    super.dispose();
  }

  DashboardClient _ensureDashboard() {
    final borrowed = widget.borrowedDashboard;
    if (borrowed != null) return borrowed;
    return _ownedDashboard ??= DashboardClient.fromConnection(
      widget.connection,
      httpClient: widget.testHttpClient,
    );
  }

  Future<void> _load() async {
    final generation = ++_generation;
    setState(() {
      _loading = true;
      _failureKind = null;
    });
    try {
      final loader = widget.loadProfiles;
      final directory = loader != null
          ? await loader()
          : await fetchServerProfiles(_ensureDashboard());
      if (!mounted || generation != _generation) return;
      setState(() {
        _directory = directory;
        _failureKind = null;
        _loading = false;
      });
    } on ServerProfileLoadException catch (e) {
      if (!mounted || generation != _generation) return;
      setState(() {
        _failureKind = e.kind;
        _loading = false;
      });
    } catch (_) {
      if (!mounted || generation != _generation) return;
      // Release a potentially failed owned client so Retry reconstructs it.
      _ownedDashboard?.close();
      _ownedDashboard = null;
      setState(() {
        _failureKind = ServerProfileLoadFailureKind.network;
        _loading = false;
      });
    }
  }

  String _failureMessage(
    AppLocalizations l10n,
    ServerProfileLoadFailureKind k,
  ) => switch (k) {
    ServerProfileLoadFailureKind.unsupported => l10n.server_profile_unsupported,
    ServerProfileLoadFailureKind.auth => l10n.server_profile_auth_failed,
    ServerProfileLoadFailureKind.malformed => l10n.server_profile_malformed,
    ServerProfileLoadFailureKind.network => l10n.server_profile_network_failed,
  };

  String? _profileSubtitle(ServerProfileOption option) {
    final parts = <String>[
      if (option.model != null && option.model!.isNotEmpty) option.model!,
      if (option.description != null && option.description!.isNotEmpty)
        option.description!,
    ];
    return parts.isEmpty ? null : parts.join(' · ');
  }

  void _select(String? profile) {
    final normalized = normalizeServerProfile(profile);
    if (normalized == _currentProfile) {
      Navigator.of(context).pop();
      return;
    }
    Navigator.of(context).pop(ServerProfileSelection(normalized));
  }

  @override
  Widget build(BuildContext context) {
    final l10n = context.sharedL10n;
    final maxHeight = MediaQuery.sizeOf(context).height * 0.75;
    final ng = widget.useNextGenTheme ? NgColors.of(context) : null;
    final hermes = widget.useNextGenTheme ? null : HermesTokens.of(context);
    final titleColor = ng?.text ?? hermes!.onSurface;
    final mutedColor = ng?.text3 ?? hermes!.muted;
    final accentColor = ng?.accent ?? hermes!.accent;
    final dividerColor = ng?.stroke ?? hermes!.border;

    return SafeArea(
      child: ConstrainedBox(
        constraints: BoxConstraints(maxHeight: maxHeight),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Padding(
              padding: const EdgeInsets.fromLTRB(20, 4, 20, 12),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(
                    l10n.server_profile_sheet_title,
                    style: widget.useNextGenTheme
                        ? NgType.title.copyWith(color: titleColor)
                        : Theme.of(
                            context,
                          ).textTheme.titleLarge?.copyWith(color: titleColor),
                  ),
                  const SizedBox(height: 2),
                  Text(
                    widget.connection.label,
                    maxLines: 2,
                    overflow: TextOverflow.ellipsis,
                    style: widget.useNextGenTheme
                        ? NgType.caption.copyWith(color: mutedColor)
                        : Theme.of(
                            context,
                          ).textTheme.bodySmall?.copyWith(color: mutedColor),
                  ),
                ],
              ),
            ),
            Divider(height: 1, color: dividerColor),
            Flexible(
              child: SingleChildScrollView(
                padding: const EdgeInsets.only(bottom: 12),
                child: _buildContent(
                  context,
                  l10n: l10n,
                  titleColor: titleColor,
                  mutedColor: mutedColor,
                  accentColor: accentColor,
                ),
              ),
            ),
          ],
        ),
      ),
    );
  }

  Widget _buildContent(
    BuildContext context, {
    required AppLocalizations l10n,
    required Color titleColor,
    required Color mutedColor,
    required Color accentColor,
  }) {
    if (_loading) {
      return const Padding(
        key: Key('server-profile-loading'),
        padding: EdgeInsets.symmetric(vertical: 12),
        child: LoadingSkeleton(rows: 3),
      );
    }

    final failure = _failureKind;
    if (failure != null) {
      final message = _failureMessage(l10n, failure);
      if (widget.useNextGenTheme) {
        return Padding(
          key: const Key('server-profile-error'),
          padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 12),
          child: NgEmpty(
            icon: failure == ServerProfileLoadFailureKind.unsupported
                ? Icons.info_outline
                : Icons.cloud_off,
            title: l10n.server_profile_load_failed,
            body: message,
            action: FilledButton.tonal(
              key: const Key('server-profile-retry'),
              onPressed: _load,
              child: Text(l10n.retry),
            ),
          ),
        );
      }
      return Padding(
        key: const Key('server-profile-error'),
        padding: const EdgeInsets.only(bottom: 12),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            if (failure == ServerProfileLoadFailureKind.unsupported)
              ErrorState.unsupported(
                title: l10n.server_profile_load_failed,
                message: message,
              )
            else
              ErrorState(
                title: l10n.server_profile_load_failed,
                message: message,
              ),
            FilledButton.tonal(
              key: const Key('server-profile-retry'),
              onPressed: _load,
              child: Text(l10n.retry),
            ),
          ],
        ),
      );
    }

    final directory = _directory!;
    final current = _currentProfile;
    final hasCurrentInList =
        current == null || directory.profiles.any((p) => p.name == current);
    final defaultSubtitle = directory.serverCurrentProfile != null
        ? l10n.server_profile_server_default_subtitle(
            directory.serverCurrentProfile!,
          )
        : l10n.server_profile_server_default_hint;

    return Column(
      mainAxisSize: MainAxisSize.min,
      children: [
        if (current != null && !hasCurrentInList)
          ListTile(
            key: ValueKey('server-profile-option-missing-$current'),
            leading: Icon(Icons.radio_button_checked, color: accentColor),
            title: Text(current, style: TextStyle(color: titleColor)),
            subtitle: Text(
              l10n.server_profile_unavailable_current,
              style: TextStyle(color: mutedColor),
            ),
            onTap: () => _select(current),
          ),
        ListTile(
          key: const ValueKey('server-profile-option-server-default'),
          leading: Icon(
            current == null
                ? Icons.radio_button_checked
                : Icons.radio_button_off,
            color: current == null ? accentColor : mutedColor,
          ),
          title: Text(
            l10n.ng_server_default,
            style: TextStyle(color: titleColor),
          ),
          subtitle: Text(defaultSubtitle, style: TextStyle(color: mutedColor)),
          onTap: () => _select(null),
        ),
        for (final option in directory.profiles)
          ListTile(
            key: ValueKey('server-profile-option-${option.name}'),
            leading: Icon(
              current == option.name
                  ? Icons.radio_button_checked
                  : Icons.radio_button_off,
              color: current == option.name ? accentColor : mutedColor,
            ),
            title: Text(option.title, style: TextStyle(color: titleColor)),
            subtitle: _profileSubtitle(option) == null
                ? null
                : Text(
                    _profileSubtitle(option)!,
                    maxLines: 2,
                    overflow: TextOverflow.ellipsis,
                    style: TextStyle(color: mutedColor),
                  ),
            onTap: () => _select(option.name),
          ),
      ],
    );
  }
}
