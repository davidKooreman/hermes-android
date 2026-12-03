// Shows "What's new" once after an update, in both interfaces.
import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../l10n/l10n.dart';
import 'release_notes.dart';

/// The newest release whose notes this install has been shown.
const whatsNewSeenVersionKey = 'whats_new_seen_version';

/// Present once the install has ever saved a connection; its absence marks a
/// fresh install, which has nothing "new" to be told about.
const _savedConnectionsKey = 'saved_connections';

/// The notes to show now, newest first, or empty when there is nothing to
/// show. An install that never recorded a version (it updated from a build
/// without this screen) gets every entry in [notes].
List<ReleaseNote> pendingReleaseNotes(
  SharedPreferences prefs, {
  List<ReleaseNote> notes = releaseNotes,
  TargetPlatform? platform,
}) {
  if (notes.isEmpty || !prefs.containsKey(_savedConnectionsKey)) {
    return const [];
  }
  final seen = prefs.getString(whatsNewSeenVersionKey);
  if (seen != null && compareReleaseVersions(notes.first.version, seen) <= 0) {
    return const [];
  }
  final target = platform ?? defaultTargetPlatform;
  return [
    for (final note in notes)
      if (seen == null || compareReleaseVersions(note.version, seen) > 0)
        if (note.items.any((i) => i.platforms?.contains(target) ?? true))
          ReleaseNote(note.version, [
            for (final item in note.items)
              if (item.platforms?.contains(target) ?? true) item,
          ]),
  ];
}

class WhatsNewGate extends StatefulWidget {
  const WhatsNewGate({
    required this.prefs,
    required this.child,
    this.notes = releaseNotes,
    super.key,
  });

  final SharedPreferences prefs;
  final Widget child;
  final List<ReleaseNote> notes;

  @override
  State<WhatsNewGate> createState() => _WhatsNewGateState();
}

class _WhatsNewGateState extends State<WhatsNewGate> {
  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addPostFrameCallback((_) => _maybeShow());
  }

  void _maybeShow() {
    if (!mounted || widget.notes.isEmpty) return;
    final List<ReleaseNote> pending;
    try {
      pending = pendingReleaseNotes(widget.prefs, notes: widget.notes);
      // Recorded before the dialog opens, so it is shown once per release
      // even if the app is closed while it is up.
      unawaited(
        widget.prefs
            .setString(whatsNewSeenVersionKey, widget.notes.first.version)
            .catchError((Object _) => false),
      );
    } catch (_) {
      // A preference store that cannot be read must not block the app, and
      // a dialog that could not be recorded would come back on every launch.
      return;
    }
    if (pending.isEmpty) return;
    showDialog<void>(
      context: context,
      builder: (_) => WhatsNewDialog(notes: pending),
    );
  }

  @override
  Widget build(BuildContext context) => widget.child;
}

class WhatsNewDialog extends StatelessWidget {
  const WhatsNewDialog({required this.notes, super.key});

  final List<ReleaseNote> notes;

  @override
  Widget build(BuildContext context) {
    final l10n = context.l10n;
    final theme = Theme.of(context);
    return AlertDialog(
      key: const ValueKey('whats-new-dialog'),
      scrollable: true,
      title: Text(l10n.whats_new_title),
      content: ConstrainedBox(
        constraints: const BoxConstraints(maxWidth: 480),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            for (final (index, note) in notes.indexed) ...[
              if (index > 0) const SizedBox(height: 16),
              Text(
                l10n.version_label(note.version),
                style: theme.textTheme.titleSmall,
              ),
              const SizedBox(height: 6),
              for (final item in note.items)
                Padding(
                  padding: const EdgeInsets.only(bottom: 6),
                  child: Row(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      const Text('•  '),
                      Expanded(child: Text(item.text(l10n))),
                    ],
                  ),
                ),
            ],
          ],
        ),
      ),
      actions: [
        FilledButton(
          onPressed: () => Navigator.of(context).pop(),
          child: Text(l10n.whats_new_dismiss),
        ),
      ],
    );
  }
}
