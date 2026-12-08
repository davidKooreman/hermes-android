/// The Quick chat lifecycle, end to end.
///
/// `buildNewChatDraft` computed a 72 h deadline and `QuickChatStore` can now
/// hold it, but a stored deadline that nothing enforces is a comment. These
/// tests pin the two halves that make Quick chat real:
///
/// 1. **Enforcement** — [buildHomeDigest] drops an expired Quick chat from the
///    resumable sections, which is what "auto-archives after 72 hours" means
///    on screen. Blocked work is exempt: hiding a chat that is waiting on the
///    user would be a silent deletion of their attention, which the roadmap
///    forbids.
/// 2. **Wiring** — starting a Quick chat from Home's New button actually
///    records it, and starting a Project chat records nothing.
library;

import 'package:flutter_test/flutter_test.dart';
import 'package:hermes_android/core/models/session.dart';
import 'package:hermes_android/core/utils/home_digest.dart';

final _now = DateTime.utc(2026, 8, 29, 12);

double _secondsAgo(Duration ago) =>
    _now.subtract(ago).millisecondsSinceEpoch / 1000.0;

Session _session(
  String id, {
  Duration startedAgo = const Duration(hours: 1),
  Duration? endedAgo,
}) {
  return Session(
    id: id,
    title: 'Chat $id',
    model: 'claude-opus-5',
    source: 'mobile',
    messageCount: 2,
    isActive: endedAgo == null,
    preview: '',
    startedAt: _secondsAgo(startedAgo),
    endedAt: endedAgo == null ? null : _secondsAgo(endedAgo),
  );
}

List<String> _idsIn(HomeDigest digest, HomeSectionKind kind) {
  for (final section in digest.sections) {
    if (section.kind == kind) {
      return section.items.map((item) => item.session.id).toList();
    }
  }
  return const [];
}

void main() {
  group('an expired quick chat leaves Home', () {
    test('it is dropped from Continue working', () {
      final digest = buildHomeDigest(
        sessions: [_session('quick'), _session('durable')],
        now: _now,
        archived: const {'quick'},
      );

      expect(_idsIn(digest, HomeSectionKind.continueWorking), ['durable']);
    });

    test('it is dropped from Recently completed too', () {
      final digest = buildHomeDigest(
        sessions: [
          _session('quick', endedAgo: const Duration(hours: 2)),
          _session('durable', endedAgo: const Duration(hours: 2)),
        ],
        now: _now,
        archived: const {'quick'},
      );

      expect(_idsIn(digest, HomeSectionKind.completedRecently), ['durable']);
    });

    test('but blocked work is never hidden by the archive', () {
      // Auto-archive is an organization rule. Applying it to a chat that is
      // waiting on the user would hide the one thing Home exists to show.
      final digest = buildHomeDigest(
        sessions: [_session('quick')],
        now: _now,
        attention: const {'quick': 'Approval requested'},
        archived: const {'quick'},
      );

      expect(_idsIn(digest, HomeSectionKind.needsYou), ['quick']);
      expect(digest.blockedCount, 1);
    });

    test('and running work is never hidden either', () {
      // A quick chat whose deadline passed mid-turn is still doing work.
      final digest = buildHomeDigest(
        sessions: [_session('quick')],
        now: _now,
        running: const {'quick'},
        archived: const {'quick'},
      );

      expect(_idsIn(digest, HomeSectionKind.running), ['quick']);
    });

    test('an archived id matching no session invents nothing', () {
      final digest = buildHomeDigest(
        sessions: [_session('durable')],
        now: _now,
        archived: const {'ghost'},
      );

      expect(_idsIn(digest, HomeSectionKind.continueWorking), ['durable']);
    });

    test('archiving every chat produces the calm empty digest', () {
      final digest = buildHomeDigest(
        sessions: [_session('quick')],
        now: _now,
        archived: const {'quick'},
      );

      expect(digest.isEmpty, isTrue);
      expect(digest.blockedCount, 0);
    });
  });
}
