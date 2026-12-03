// The in-app "What's new" notes, newest release first.
//
// Every release adds its entry at the top: test/release_identity_test.dart
// fails when the first entry is not the pubspec version. Keep earlier
// entries of the same release line so a user who skipped one still sees it.
import 'package:flutter/foundation.dart';

import '../../l10n/app_localizations.dart';

class ReleaseNoteItem {
  const ReleaseNoteItem(this.text, {this.platforms});

  final String Function(AppLocalizations l10n) text;

  /// Platforms the item applies to; null means every platform.
  final Set<TargetPlatform>? platforms;
}

class ReleaseNote {
  const ReleaseNote(this.version, this.items);

  final String version;
  final List<ReleaseNoteItem> items;
}

String _dictation503(AppLocalizations l) => l.whats_new_503_dictation;
String _drafts502(AppLocalizations l) => l.whats_new_502_drafts;
String _sidebar501(AppLocalizations l) => l.whats_new_501_sidebar;
String _popup501(AppLocalizations l) => l.whats_new_501_popup;
String _workspace500(AppLocalizations l) => l.whats_new_500_workspace;
String _terminals500(AppLocalizations l) => l.whats_new_500_terminals;
String _fleet500(AppLocalizations l) => l.whats_new_500_fleet;
String _voice500(AppLocalizations l) => l.whats_new_500_voice;
String _history500(AppLocalizations l) => l.whats_new_500_history;
String _models500(AppLocalizations l) => l.whats_new_500_models;
String _fixes500(AppLocalizations l) => l.whats_new_500_fixes;
String _languages500(AppLocalizations l) => l.whats_new_500_languages;

const List<ReleaseNote> releaseNotes = [
  ReleaseNote('5.0.3', [ReleaseNoteItem(_dictation503)]),
  ReleaseNote('5.0.2', [ReleaseNoteItem(_drafts502)]),
  ReleaseNote('5.0.1', [
    ReleaseNoteItem(_sidebar501, platforms: {TargetPlatform.android}),
    ReleaseNoteItem(_popup501),
  ]),
  ReleaseNote('5.0.0', [
    ReleaseNoteItem(_workspace500),
    ReleaseNoteItem(_terminals500),
    ReleaseNoteItem(_fleet500),
    ReleaseNoteItem(_voice500),
    ReleaseNoteItem(_history500),
    ReleaseNoteItem(_models500),
    ReleaseNoteItem(_fixes500),
    ReleaseNoteItem(_languages500),
  ]),
];

/// Negative, zero or positive as [a] is older than, equal to or newer than
/// [b]. Compares the dotted numbers; anything after a `-` or `+` is ignored.
int compareReleaseVersions(String a, String b) {
  List<int> parts(String v) => [
    for (final p in v.split(RegExp(r'[-+]')).first.split('.'))
      int.tryParse(p) ?? 0,
  ];
  final x = parts(a);
  final y = parts(b);
  for (var i = 0; i < x.length || i < y.length; i++) {
    final d = (i < x.length ? x[i] : 0) - (i < y.length ? y[i] : 0);
    if (d != 0) return d;
  }
  return 0;
}
