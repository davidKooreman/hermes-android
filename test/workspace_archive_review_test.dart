import 'package:flutter_test/flutter_test.dart';
import 'package:hermes_android/core/models/session.dart';
import 'package:hermes_android/core/services/session_archive_ledger.dart';
import 'package:shared_preferences/shared_preferences.dart';

const _title = 'Reviewed archive conversation';
Session _row(
  String id, {
  String? root,
  bool archived = false,
  double started = 10,
}) => Session(
  id: id,
  title: _title,
  model: 'model',
  source: 'cli',
  messageCount: 2,
  isActive: false,
  preview: 'Rich conversation preview',
  startedAt: started,
  lastActive: started,
  lineageRootId: root,
  archived: archived,
);

void main() {
  setUp(() => SharedPreferences.setMockInitialValues({'verbose_mode': false}));

  test('canonical rebinding retains the original verified alias', () {
    final original = _row('root-without-lineage');
    final canonical = original.withStoredId('stored-tip');
    expect(canonical.id, 'stored-tip');
    expect(canonical.isLocalDraft, isFalse);
    expect(canonical.lineageRootId, original.id);
    final ledger = SessionArchiveLedger();
    ledger.record(canonical, true);
    expect(ledger.apply([original], 0).single.archived, isTrue);
    ledger.record(canonical, false);
    expect(
      ledger.apply([original.withArchived(true)], 0).single.archived,
      isFalse,
    );
    expect(canonical.preview, original.preview);
    expect(canonical.messageCount, original.messageCount);
  });
}
