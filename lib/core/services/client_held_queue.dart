import '../l10n/l10n.dart';
import '../l10n/service_strings.dart';

/// Prompts this client has not admitted yet.
///
/// Desktop 0.23.4 keeps this list in the composer and parks it on Stop or
/// Esc. A healthy gateway FIFO is a different queue: nothing here holds,
/// releases or reorders it. Classic persists the texts beside the draft;
/// reopening restores them parked and does not send them.
final class ClientHeldPrompt {
  ClientHeldPrompt(this.id, this.text, {this.uncertainTurnId});

  final String id;
  final String text;

  /// The recovery-v2 `client_turn_id` of an automatic send whose socket
  /// dropped after `prompt.submit` was written but before the gateway
  /// acknowledged it. The gateway may already be running it, so the row is
  /// held until recovery reports that turn: found means it ran and the row is
  /// dropped; `turn_unknown` means it never arrived and the row becomes an
  /// ordinary parked prompt again. Until then no drain, Resume or empty Enter
  /// sends it; only an explicitly confirmed row send does.
  final String? uncertainTurnId;

  bool get deliveryUncertain => uncertainTurnId != null;
}

final class ClientHeldQueue {
  final List<ClientHeldPrompt> entries = [];
  bool parked = false;
  var _sequence = 0;

  bool get isEmpty => entries.isEmpty;

  /// Whether any row may be sent without first resolving an uncertain
  /// delivery.
  bool get hasSendable => entries.any((entry) => !entry.deliveryUncertain);

  ClientHeldPrompt? get firstSendable {
    for (final entry in entries) {
      if (!entry.deliveryUncertain) return entry;
    }
    return null;
  }

  /// A newly typed prompt is fresh intent, so it lifts a park from an earlier
  /// Stop. It does not itself send.
  void enqueue(String text) {
    final trimmed = text.trim();
    if (trimmed.isEmpty) return;
    entries.add(ClientHeldPrompt('held-$_sequence', trimmed));
    _sequence += 1;
    parked = false;
  }

  /// Stop or Esc. An empty list cannot be parked, or a later prompt would
  /// inherit a stale hold.
  bool park() {
    if (entries.isEmpty) return false;
    parked = true;
    return true;
  }

  void unpark() => parked = false;

  /// Reopen. The texts come back parked, so nothing is sent until Resume or
  /// a row send.
  ///
  /// [uncertainTurnIds] is index-aligned with [texts]; a non-null value
  /// restores that row as an unresolved uncertain delivery.
  void restoreParked(
    Iterable<String> texts, {
    List<String?> uncertainTurnIds = const [],
  }) {
    entries.clear();
    _sequence = 0;
    parked = false;
    var index = -1;
    for (final text in texts) {
      index += 1;
      final trimmed = text.trim();
      if (trimmed.isEmpty) continue;
      final uncertain = index < uncertainTurnIds.length
          ? uncertainTurnIds[index]
          : null;
      entries.add(
        ClientHeldPrompt(
          'held-$_sequence',
          trimmed,
          uncertainTurnId: uncertain == null || uncertain.isEmpty
              ? null
              : uncertain,
        ),
      );
      _sequence += 1;
    }
    parked = entries.isNotEmpty;
  }

  /// Next automatic drain. [skipId] is the row whose editor is open; later
  /// rows may still drain, in their original order. The entry stays until
  /// the send is accepted.
  /// Rows with an uncertain delivery are never taken here.
  ClientHeldPrompt? peekAuto({String? skipId}) {
    if (parked) return null;
    for (final entry in entries) {
      if (entry.id == skipId || entry.deliveryUncertain) continue;
      return entry;
    }
    return null;
  }

  bool promote(String id) {
    final index = entries.indexWhere((entry) => entry.id == id);
    if (index < 0) return false;
    if (index == 0) return true;
    entries.insert(0, entries.removeAt(index));
    return true;
  }

  /// [manual] is Resume, Enter or a row send: it lifts the park. An automatic
  /// drain leaves a park in place and takes nothing.
  /// A row whose delivery is uncertain is skipped, never taken.
  ClientHeldPrompt? takeHead({required bool manual}) {
    if (entries.isEmpty) return null;
    if (!manual && parked) return null;
    final index = entries.indexWhere((entry) => !entry.deliveryUncertain);
    if (index < 0) return null;
    final head = entries.removeAt(index);
    if (manual || entries.isEmpty) parked = false;
    return head;
  }

  /// The send of [id] went out but its acknowledgement was lost.
  bool markUncertain(String id, String clientTurnId) {
    final index = entries.indexWhere((entry) => entry.id == id);
    if (index < 0 || clientTurnId.isEmpty) return false;
    final entry = entries[index];
    entries[index] = ClientHeldPrompt(
      entry.id,
      entry.text,
      uncertainTurnId: clientTurnId,
    );
    return true;
  }

  /// Recovery reported [clientTurnId]. An accepted turn already ran, so its
  /// row is dropped; a turn the gateway does not know never arrived, so the
  /// row stays as an ordinary (still parked) prompt. Returns whether a row
  /// matched.
  bool resolveUncertain(String clientTurnId, {required bool accepted}) {
    final index = entries.indexWhere(
      (entry) => entry.uncertainTurnId == clientTurnId,
    );
    if (index < 0) return false;
    if (accepted) {
      entries.removeAt(index);
      if (entries.isEmpty) parked = false;
    } else {
      final entry = entries[index];
      entries[index] = ClientHeldPrompt(entry.id, entry.text);
    }
    return true;
  }

  /// The user confirmed sending [id] again despite the uncertain delivery.
  bool clearUncertain(String id) {
    final index = entries.indexWhere((entry) => entry.id == id);
    if (index < 0 || !entries[index].deliveryUncertain) return false;
    final entry = entries[index];
    entries[index] = ClientHeldPrompt(entry.id, entry.text);
    return true;
  }

  bool remove(String id) {
    final before = entries.length;
    entries.removeWhere((entry) => entry.id == id);
    if (entries.isEmpty) parked = false;
    return entries.length != before;
  }

  bool edit(String id, String text) {
    final trimmed = text.trim();
    if (trimmed.isEmpty) return false;
    final index = entries.indexWhere((entry) => entry.id == id);
    if (index < 0) return false;
    // An edit does not prove the earlier send never ran.
    entries[index] = ClientHeldPrompt(
      id,
      trimmed,
      uncertainTurnId: entries[index].uncertainTurnId,
    );
    return true;
  }
}

String clientHeldQueueLabel({
  required int count,
  required bool parked,
  AppLocalizations? strings,
}) {
  final l10n = strings ?? serviceStrings;
  return parked
      ? l10n.release_core_client_queue_paused_count(count)
      : l10n.release_core_client_queue_count(count);
}

const heldPromptMissingMessage =
    'That unsent prompt is no longer in the queue.';
