import 'dart:async';
import 'dart:convert';

import 'package:crypto/crypto.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:uuid/uuid.dart';

import 'server_profile_switcher.dart';

/// An unavailable read is not evidence that a draft is absent. Keep provider
/// details out of this public error, including paths and stored values.
class ComposerDraftReadException implements Exception {
  const ComposerDraftReadException();

  @override
  String toString() => 'Composer draft is unavailable.';
}

/// A route's write authority, independent of its composer edit revision. A
/// replacement route owns later writes; disposing the old route cannot erase
/// the replacement's draft. This handle contains no widget or callback.
class ComposerDraftHandle {
  final String connectionId;
  final String sessionId;
  final int _owner;
  final String? recoveryScope;
  final bool _deviceLocal;

  ComposerDraftHandle._(
    this.connectionId,
    this.sessionId,
    this._owner,
    this.recoveryScope,
    this._deviceLocal,
  );

  /// True while this composer belongs to a chat that has never been sent.
  /// Its unsent text is then the connection's new-chat draft, which the next
  /// new chat picks up (see [ComposerDraftStore.newChatDraftFor]). The view
  /// keeps this current; a chat that now exists on the server is not one.
  bool newChat = false;

  /// An explicit edit may take ownership back, including a deliberate clear.
  void edited() => ComposerDraftStore._claim(this);

  /// The composer that held this lease is gone. Its text may now move on.
  void release() => ComposerDraftStore._live.remove(this);

  Future<bool> ownsLease() => ComposerDraftStore._serialized((prefs) async {
    await ComposerDraftStore._ensureLegacyMigrated(prefs, connectionId);
    return ComposerDraftStore._owners[ComposerDraftStore._resolve(
          prefs,
          connectionId,
          sessionId,
        )] ==
        _owner;
  }).catchError((Object _) => false);

  /// Transfer only a participating lease after a verified durable alias. This
  /// does not manufacture user intent or reclaim an unrelated newer writer.
  Future<void> handoffFrom(
    Iterable<ComposerDraftHandle> participants, {
    required String canonicalSessionId,
    required bool Function() isCurrent,
  }) => ComposerDraftStore._serialized((prefs) async {
    if (!isCurrent()) return;
    await ComposerDraftStore._ensureLegacyMigrated(prefs, connectionId);
    final key = ComposerDraftStore._resolve(prefs, connectionId, sessionId);
    final canonical = ComposerDraftStore._resolve(
      prefs,
      connectionId,
      canonicalSessionId,
    );
    if (key != canonical) return; // failed alias publication is not a handoff
    final owner = ComposerDraftStore._owners[key];
    if (participants.any(
      (handle) => handle.connectionId == connectionId && handle._owner == owner,
    )) {
      ComposerDraftStore._owners[key] = _owner;
    }
  }).catchError((Object _) {});

  Future<void> save(String text, {bool Function()? isCurrent}) =>
      ComposerDraftStore._save(
        connectionId: connectionId,
        sessionId: sessionId,
        text: text,
        owner: _owner,
        recoveryScope: recoveryScope,
        deviceLocal: _deviceLocal,
        newChat: newChat,
        isCurrent: isCurrent,
      );
}

/// Connection-scoped composer drafts and durable local -> stored aliases.
/// All reads, writes, and alias migrations share one physical queue, including
/// writes from an old route during replacement. Empty strings are tombstones:
/// an intentional canonical clear must not resurrect an older local draft.
abstract final class ComposerDraftStore {
  static const _prefix = 'composer_draft';
  static const _aliasPrefix = 'composer_draft_alias';
  static const _writtenPrefix = 'composer_draft_written';
  static const _recoveryPrefix = 'composer_draft_recovery';
  static const _heldPrefix = 'client_held_queue';
  static const _newChatPrefix = 'composer_new_chat_draft';
  static const _legacyOwnerPrefix = 'composer_draft_legacy_owner';
  static const _defaultProfileOwner = '__default__';
  static const _savedConnectionsKey = 'saved_connections';

  /// Storage scope key for `(connectionId, profile)`.
  static String scopeId(String connectionId, {String? profile}) =>
      connectionProfileScopeKey(connectionId, profile);

  static String _baseConnectionId(String storageConnectionId) {
    final idx = storageConnectionId.indexOf('::profile:');
    return idx < 0
        ? storageConnectionId
        : storageConnectionId.substring(0, idx);
  }

  static String _legacyOwnerKey(String baseConnectionId) =>
      '$_legacyOwnerPrefix.${base64Url.encode(utf8.encode(baseConnectionId)).replaceAll('=', '')}';

  static String _rekey(String prefix, String connectionId, String sessionId) {
    final namespace = base64Url
        .encode(utf8.encode('$connectionId\u0000$sessionId'))
        .replaceAll('=', '');
    return '$prefix.$namespace';
  }

  /// One-owner migration of pre-upgrade raw-`connectionId` drafts, aliases,
  /// written markers, recovery proofs, held prompts, and new-chat pointers to
  /// the saved pre-switch [ownerProfile]. Never copies ambiguously into other
  /// profiles; runs at most once per connection.
  static Future<void> migrateLegacyConnectionDrafts({
    required String connectionId,
    required String? ownerProfile,
  }) async {
    try {
      await _serialized((prefs) async {
        await prefs.reload();
        await _migrateLegacyInPrefs(
          prefs,
          _baseConnectionId(connectionId),
          explicitOwner: normalizeServerProfile(ownerProfile),
          hasExplicitOwner: true,
        );
      });
    } catch (_) {
      // Best-effort; never block profile switching.
    }
  }

  static Future<void> _ensureLegacyMigrated(
    SharedPreferences prefs,
    String storageConnectionId,
  ) async {
    final baseId = _baseConnectionId(storageConnectionId);
    if (prefs.getString(_legacyOwnerKey(baseId)) != null) return;
    await _migrateLegacyInPrefs(prefs, baseId, hasExplicitOwner: false);
  }

  static Future<void> _migrateLegacyInPrefs(
    SharedPreferences prefs,
    String baseId, {
    String? explicitOwner,
    required bool hasExplicitOwner,
  }) async {
    final ownerKey = _legacyOwnerKey(baseId);
    if (prefs.getString(ownerKey) != null) return;
    String? ownerProfile;
    if (hasExplicitOwner) {
      ownerProfile = explicitOwner;
    } else {
      final rawConnections = prefs.getStringList(_savedConnectionsKey);
      if (rawConnections == null) return;
      var found = false;
      for (final raw in rawConnections) {
        try {
          final decoded = jsonDecode(raw);
          if (decoded is Map && decoded['id'] == baseId) {
            ownerProfile = normalizeServerProfile(
              decoded['gateway_profile'] as String?,
            );
            found = true;
            break;
          }
        } catch (_) {
          // Ignore malformed connection rows.
        }
      }
      if (!found) return;
    }
    if (ownerProfile == null) {
      await prefs.setString(ownerKey, _defaultProfileOwner);
      return;
    }
    final targetScope = connectionProfileScopeKey(baseId, ownerProfile);
    final rawMarker = '$baseId\u0000';
    for (final key in prefs.getKeys().toList()) {
      if (key.startsWith('$_newChatPrefix.')) {
        final decoded = _decode(key, _newChatPrefix);
        if (decoded != null &&
            (decoded == baseId || decoded.startsWith(rawMarker))) {
          final suffix = decoded == baseId
              ? ''
              : decoded.substring(baseId.length);
          final newKey =
              '$_newChatPrefix.${base64Url.encode(utf8.encode('$targetScope$suffix')).replaceAll('=', '')}';
          final existing = prefs.getString(key);
          if (existing != null && !prefs.containsKey(newKey)) {
            await prefs.setString(newKey, existing);
          }
          await prefs.remove(key);
        }
        continue;
      }
      final prefix = key.startsWith('$_prefix.')
          ? _prefix
          : key.startsWith('$_aliasPrefix.')
          ? _aliasPrefix
          : key.startsWith('$_writtenPrefix.')
          ? _writtenPrefix
          : key.startsWith('$_recoveryPrefix.')
          ? _recoveryPrefix
          : key.startsWith('$_heldPrefix.')
          ? _heldPrefix
          : null;
      if (prefix == null) continue;
      final decoded = _decode(key, prefix);
      if (decoded == null || !decoded.startsWith(rawMarker)) continue;
      final sessionId = decoded.substring(rawMarker.length);
      final newKey = _rekey(prefix, targetScope, sessionId);
      if (!prefs.containsKey(newKey)) {
        if (prefix == _writtenPrefix) {
          final flag = prefs.getBool(key);
          if (flag != null) await prefs.setBool(newKey, flag);
        } else {
          final val = prefs.getString(key);
          if (val != null) await prefs.setString(newKey, val);
        }
      }
      await prefs.remove(key);
      if (prefix == _prefix && _owners.containsKey(key)) {
        _owners[newKey] ??= _owners[key]!;
        _owners.remove(key);
      }
    }
    await prefs.setString(ownerKey, ownerProfile);
  }

  // The slash disambiguates this client-only namespace from a server ID.
  static String newLocalKey() => 'local-draft/${const Uuid().v4()}';
  static bool isLocalKey(String id) => RegExp(
    r'^local-draft/[0-9a-f]{8}-(?:[0-9a-f]{4}-){3}[0-9a-f]{12}$',
  ).hasMatch(id);

  static Future<void>? _tail;
  static int _nextOwner = 0;
  static final Map<String, int> _owners = {};
  // Leases whose composer is still mounted. A new chat never takes the text
  // of a composer that is still on screen (a second pane, a covered route).
  static final Set<ComposerDraftHandle> _live = {};
  static SharedPreferences? _ownerPreferences;

  static String _key(String connectionId, String sessionId) {
    final namespace = base64Url
        .encode(utf8.encode('$connectionId\u0000$sessionId'))
        .replaceAll('=', '');
    return '$_prefix.$namespace';
  }

  static String _aliasKey(String key) =>
      '$_aliasPrefix.${key.substring(_prefix.length + 1)}';

  static String _resolve(
    SharedPreferences prefs,
    String connectionId,
    String sessionId,
  ) {
    var key = _key(connectionId, sessionId);
    final seen = <String>{};
    while (seen.add(key)) {
      final target = prefs.getString(_aliasKey(key));
      if (target == null) return key;
      key = _key(connectionId, target);
    }
    throw StateError('Cyclic composer draft alias.');
  }

  static Future<T> _serialized<T>(
    Future<T> Function(SharedPreferences) action,
  ) {
    Future<T> perform() async {
      final prefs = await SharedPreferences.getInstance();
      if (!identical(_ownerPreferences, prefs)) {
        _owners.clear();
        _ownerPreferences = prefs;
      }
      return action(prefs);
    }

    final previous = _tail;
    final flight = previous == null
        ? perform()
        : previous.then((_) => perform());
    final tail = flight.then<void>(
      (_) {},
      onError: (Object _, StackTrace _) {},
    );
    _tail = tail;
    tail.whenComplete(() {
      if (identical(_tail, tail)) _tail = null;
    }).ignore();
    return flight;
  }

  static ComposerDraftHandle open({
    required String connectionId,
    String? profile,
    required String sessionId,
    String? recoveryScope,
    bool deviceLocal = false,
  }) {
    final storageId = scopeId(connectionId, profile: profile);
    final handle = ComposerDraftHandle._(
      storageId,
      sessionId,
      ++_nextOwner,
      recoveryScope,
      deviceLocal,
    );
    _claim(handle);
    _live.add(handle);
    return handle;
  }

  static void _claim(ComposerDraftHandle handle) {
    _serialized((prefs) async {
      await _ensureLegacyMigrated(prefs, handle.connectionId);
      _owners[_resolve(prefs, handle.connectionId, handle.sessionId)] =
          handle._owner;
    }).ignore();
  }

  /// Copy before publishing the alias, with best-effort physical rollback.
  /// Existing canonical text/clear wins; retain the public legacy source copy.
  /// This shares the same physical queue and writer ownership as normal saves.
  static Future<void> bind({
    required String connectionId,
    String? profile,
    required String localSessionId,
    required String storedSessionId,
    bool Function()? isCurrent,
  }) async {
    final storageId = scopeId(connectionId, profile: profile);
    try {
      await _serialized((prefs) async {
        // Activity/WAL reloads can roll back the speculative cache during a
        // draft write. Join draft writes, then read the physical source,
        // canonical value and clear marker before migrating.
        await prefs.reload();
        if (isCurrent?.call() == false) return;
        await _ensureLegacyMigrated(prefs, storageId);
        final local = _resolve(prefs, storageId, localSessionId);
        final stored = _resolve(prefs, storageId, storedSessionId);
        if (local == stored) return;
        final targetMarker = _writtenKey(stored);
        final aliasKey = _aliasKey(local);
        final oldAlias = prefs.getString(aliasKey);
        final oldText = prefs.getString(stored);
        final oldMarker = prefs.getBool(targetMarker);
        final canonicalExists = oldText != null || oldMarker == true;
        var copied = false;
        try {
          if (!canonicalExists) {
            final draft = prefs.getString(local);
            if (draft != null || prefs.getBool(_writtenKey(local)) == true) {
              await _write(prefs, stored, draft ?? '');
              copied = true;
              await _restoreValue(
                prefs,
                _recoveryKey(stored),
                prefs
                    .getString(_recoveryKey(local))
                    ?.replaceFirst(RegExp(r':local$'), ''),
              );
            }
          }
          if (isCurrent?.call() == false ||
              !await prefs.setString(aliasKey, storedSessionId)) {
            throw StateError('Composer draft alias was not committed.');
          }
        } catch (_) {
          await _restoreValue(prefs, aliasKey, oldAlias);
          await prefs.reload();
          // A physically committed alias after ACK loss and rejected rollback
          // retains its copied target AND joins the same ownership handoff.
          if (prefs.getString(aliasKey) != storedSessionId) {
            if (copied) {
              await _restoreValue(prefs, stored, oldText);
              await _restoreValue(prefs, targetMarker, oldMarker);
            }
            await prefs.reload();
            return;
          }
        }
        // Never let an old local checkpoint/rejection steal a canonical draft.
        // Only an explicit later edit can claim this shared lease again.
        _owners[stored] ??= canonicalExists ? 0 : _owners[local] ?? 0;
        _owners.remove(local);
        final targetHeld = _heldStorageKey(stored);
        if (prefs.getString(targetHeld) == null) {
          final held = prefs.getString(_heldStorageKey(local));
          if (held != null && held.isNotEmpty) {
            await prefs.setString(targetHeld, held);
          }
        }
      });
    } catch (_) {
      // Best-effort; the untouched source remains available to retry migration.
    }
  }

  /// Returns null only after successfully observing no nonempty draft. Throws
  /// [ComposerDraftReadException] if storage or alias resolution is unavailable.
  static Future<String?> read({
    required String connectionId,
    String? profile,
    required String sessionId,
    String? expectedScope,
  }) async {
    final storageId = scopeId(connectionId, profile: profile);
    try {
      return await _serialized((prefs) async {
        // Remount hydration must observe physical drafts, not a process-wide
        // cache that an older unrelated reload may have replaced during save.
        await prefs.reload();
        await _ensureLegacyMigrated(prefs, storageId);
        final key = _resolve(prefs, storageId, sessionId);
        final value = prefs.getString(key);
        if (expectedScope != null && value != null) {
          final proof = _proof(expectedScope, value);
          final stamp = prefs.getString(_recoveryKey(key));
          if (stamp != proof && stamp != '$proof:local') return null;
        }
        return (value == null || value.isEmpty) ? null : value;
      });
    } catch (_) {
      throw const ComposerDraftReadException();
    }
  }

  static Future<void> save({
    required String connectionId,
    String? profile,
    required String sessionId,
    required String text,
    bool Function()? isCurrent,
  }) => _save(
    connectionId: scopeId(connectionId, profile: profile),
    sessionId: sessionId,
    text: text,
    isCurrent: isCurrent,
  );

  static Future<void> _save({
    required String connectionId,
    required String sessionId,
    required String text,
    int? owner,
    String? recoveryScope,
    bool deviceLocal = false,
    bool newChat = false,
    bool Function()? isCurrent,
  }) async {
    try {
      await _serialized((prefs) async {
        if (isCurrent?.call() == false) return;
        await _ensureLegacyMigrated(prefs, connectionId);
        final key = _resolve(prefs, connectionId, sessionId);
        if (owner != null && _owners[key] != owner) return;
        if (owner == null) _owners[key] = 0;
        await _write(prefs, key, text);
        // The newest unsent text of a never-sent chat is the connection/profile's
        // new-chat draft. Sending, clearing or the chat becoming a stored
        // one ends that.
        final pointer = _newChatKey(connectionId, recoveryScope: recoveryScope);
        if (newChat &&
            text.isNotEmpty &&
            key == _key(connectionId, sessionId)) {
          if (prefs.getString(pointer) != sessionId) {
            await prefs.setString(pointer, sessionId);
          }
        } else if (prefs.getString(pointer) == sessionId) {
          await prefs.remove(pointer);
        }
        // Cross-chat discovery requires provenance that exact-chat legacy
        // reads never recorded. Bind the proof to these exact bytes so a
        // failed/partial publication cannot lend an old scope to new text.
        if (recoveryScope != null && text.isNotEmpty) {
          final local = deviceLocal && key == _key(connectionId, sessionId);
          final proof = _proof(recoveryScope, text);
          await prefs.setString(
            _recoveryKey(key),
            local ? '$proof:local' : proof,
          );
        } else if (prefs.containsKey(_recoveryKey(key))) {
          await prefs.remove(_recoveryKey(key));
        }
      });
    } catch (_) {
      // Best-effort: a failed save must never break the screen.
    }
  }

  static Future<void> _write(
    SharedPreferences prefs,
    String key,
    String text,
  ) async {
    // A clear is a deliberate value, even though the string entry is removed.
    // Without this marker, a delayed local alias migration can resurrect it.
    final marker = _writtenKey(key);
    final oldText = prefs.getString(key);
    final oldMarker = prefs.getBool(marker);
    try {
      // Whitespace may be the literal body of a recovered paste. Only an
      // explicit empty string is a clear; keep all nonempty draft bytes.
      final saved = text.isEmpty
          ? await prefs.remove(key)
          : await prefs.setString(key, text);
      if (!saved || !await prefs.setBool(marker, true)) {
        throw StateError('Composer draft write was rejected.');
      }
    } catch (_) {
      // SharedPreferences updates its cache even when the platform rejects a
      // write. Restore that cache as well as making a best-effort disk rollback.
      if (oldText == null) {
        await prefs.remove(key);
      } else {
        await prefs.setString(key, oldText);
      }
      if (oldMarker == null) {
        await prefs.remove(marker);
      } else {
        await prefs.setBool(marker, oldMarker);
      }
      rethrow;
    }
  }

  static String _writtenKey(String key) =>
      "$_writtenPrefix.${key.substring(_prefix.length + 1)}";

  static String _recoveryKey(String key) =>
      '$_recoveryPrefix.${key.substring(_prefix.length + 1)}';
  static String _proof(String scope, String text) =>
      '$scope:${sha256.convert(utf8.encode(text))}';

  static String _newChatKey(String connectionId, {String? recoveryScope}) {
    final payload = recoveryScope == null
        ? connectionId
        : '$connectionId\u0000$recoveryScope';
    return '$_newChatPrefix.${base64Url.encode(utf8.encode(payload)).replaceAll('=', '')}';
  }

  /// The text typed into the last never-sent chat of this connection, for a
  /// new chat's empty composer to continue. Null when there is none, when it
  /// was written under another account or profile, when that chat has since
  /// been sent, or while its composer is still mounted somewhere. Read-only:
  /// the caller shows the text, then calls [dropNewChatDraft].
  static Future<({String source, String text})?> newChatDraftFor(
    ComposerDraftHandle target,
  ) => _serialized((prefs) async {
    await prefs.reload();
    await _ensureLegacyMigrated(prefs, target.connectionId);
    final scope = target.recoveryScope;
    final connectionId = target.connectionId;
    if (scope == null || !target.newChat) return null;
    final source =
        prefs.getString(_newChatKey(connectionId, recoveryScope: scope)) ??
        prefs.getString(_newChatKey(connectionId));
    if (source == null || source == target.sessionId) return null;
    final sourceKey = _key(connectionId, source);
    final targetKey = _resolve(prefs, connectionId, target.sessionId);
    if (targetKey != _key(connectionId, target.sessionId) ||
        sourceKey == targetKey ||
        _owners[targetKey] != target._owner ||
        prefs.containsKey(_aliasKey(sourceKey)) ||
        (prefs.getString(targetKey) ?? '').isNotEmpty ||
        _live.any(
          (handle) =>
              !identical(handle, target) &&
              handle.connectionId == connectionId &&
              handle.sessionId == source,
        )) {
      return null;
    }
    final text = prefs.getString(sourceKey);
    if (text == null || text.isEmpty) return null;
    final proof = _proof(scope, text);
    final stamp = prefs.getString(_recoveryKey(sourceKey));
    if (stamp != proof && stamp != '$proof:local') return null;
    return (source: source, text: text);
  }).catchError((Object _) => null);

  /// The new chat now holds [text]; the chat it was typed in gives it up, so
  /// it is offered neither twice nor as a separate orphan. Leaves the source
  /// alone if it changed, was sent, or is open again.
  static Future<void> dropNewChatDraft(
    ComposerDraftHandle target, {
    required String source,
    required String text,
  }) => _serialized((prefs) async {
    await _ensureLegacyMigrated(prefs, target.connectionId);
    final connectionId = target.connectionId;
    final sourceKey = _key(connectionId, source);
    if (source == target.sessionId ||
        prefs.containsKey(_aliasKey(sourceKey)) ||
        prefs.getString(sourceKey) != text ||
        _live.any(
          (handle) =>
              !identical(handle, target) &&
              handle.connectionId == connectionId &&
              handle.sessionId == source,
        )) {
      return;
    }
    await _write(prefs, sourceKey, '');
    if (prefs.containsKey(_recoveryKey(sourceKey))) {
      await prefs.remove(_recoveryKey(sourceKey));
    }
    final scopedPointer = _newChatKey(
      connectionId,
      recoveryScope: target.recoveryScope,
    );
    if (prefs.getString(scopedPointer) == source) {
      await prefs.remove(scopedPointer);
    }
    final legacyPointer = _newChatKey(connectionId);
    if (legacyPointer != scopedPointer &&
        prefs.getString(legacyPointer) == source) {
      await prefs.remove(legacyPointer);
    }
  }).catchError((Object _) {});

  /// Only canonical, nonempty drafts written under this account can cross
  /// into a different chat. A legacy unscoped draft remains in its own chat.
  static Future<List<String>> recoveryCandidates(ComposerDraftHandle target) =>
      _serialized((prefs) async {
        await prefs.reload();
        await _ensureLegacyMigrated(prefs, target.connectionId);
        final scope = target.recoveryScope;
        if (scope == null) return [];
        final prefix = '${target.connectionId}\u0000';
        final excluded = _resolve(prefs, target.connectionId, target.sessionId);
        return [
          for (final key in prefs.getKeys())
            if (key.startsWith('$_prefix.') &&
                key != excluded &&
                prefs.getString(_aliasKey(key)) == null &&
                prefs.getString(_recoveryKey(key))?.startsWith('$scope:') ==
                    true)
              if (_decode(key, _prefix) case final value?)
                if (value.startsWith(prefix) &&
                    !value.substring(prefix.length).contains('\u0000'))
                  value.substring(prefix.length),
        ]..sort();
      });

  static Future<String?> recoveryText(
    ComposerDraftHandle target,
    String sourceId,
  ) => _serialized((prefs) async {
    await prefs.reload();
    await _ensureLegacyMigrated(prefs, target.connectionId);
    final scope = target.recoveryScope;
    final targetKey = _resolve(prefs, target.connectionId, target.sessionId);
    final sourceKey = _key(target.connectionId, sourceId);
    if (scope == null ||
        targetKey == sourceKey ||
        _owners[targetKey] != target._owner ||
        prefs.containsKey(_aliasKey(sourceKey))) {
      return null;
    }
    final text = prefs.getString(sourceKey);
    if (text == null || text.isEmpty) return null;
    final proof = _proof(scope, text);
    // Never bypass a server lookup based on just the spelling of a stored ID.
    final expected = isLocalKey(sourceId) ? '$proof:local' : proof;
    return prefs.getString(_recoveryKey(sourceKey)) == expected ? text : null;
  });

  static Future<void> _restoreValue(
    SharedPreferences prefs,
    String key,
    Object? value,
  ) async {
    try {
      if (value == null) {
        await prefs.remove(key);
      } else if (value is String) {
        await prefs.setString(key, value);
      } else if (value is bool) {
        await prefs.setBool(key, value);
      }
    } catch (_) {
      // Continue restoring the other transaction keys if one rollback fails.
    }
  }

  /// Clear through aliases too; retain a tombstone against stale migration.
  static Future<void> remove({
    required String connectionId,
    String? profile,
    required String sessionId,
  }) async {
    final storageId = scopeId(connectionId, profile: profile);
    await save(connectionId: storageId, sessionId: sessionId, text: '');
    await saveHeldPrompts(
      connectionId: storageId,
      sessionId: sessionId,
      texts: const [],
    );
  }

  /// Prompt texts only. Same owner and session resolution as a draft. No
  /// credentials and no attachments.
  static Future<List<String>> readHeldPrompts({
    required String connectionId,
    String? profile,
    required String sessionId,
  }) async => [
    for (final entry in await readHeldPromptEntries(
      connectionId: connectionId,
      profile: profile,
      sessionId: sessionId,
    ))
      entry.text,
  ];

  /// Prompt texts plus, per row, the recovery-v2 `client_turn_id` of a send
  /// whose acknowledgement was lost. A plain string row is an ordinary
  /// prompt; an object row is `{text, uncertain_client_turn_id}`.
  static Future<List<({String text, String? uncertainTurnId})>>
  readHeldPromptEntries({
    required String connectionId,
    String? profile,
    required String sessionId,
  }) async {
    final storageId = scopeId(connectionId, profile: profile);
    try {
      return await _serialized((prefs) async {
        await prefs.reload();
        await _ensureLegacyMigrated(prefs, storageId);
        final raw = prefs.getString(
          _heldStorageKey(_resolve(prefs, storageId, sessionId)),
        );
        if (raw == null || raw.isEmpty) {
          return const <({String text, String? uncertainTurnId})>[];
        }
        final decoded = jsonDecode(raw);
        if (decoded is! List) {
          return const <({String text, String? uncertainTurnId})>[];
        }
        final entries = <({String text, String? uncertainTurnId})>[];
        for (final item in decoded) {
          if (item is String && item.trim().isNotEmpty) {
            entries.add((text: item, uncertainTurnId: null));
          } else if (item is Map) {
            final text = item['text'];
            final turnId = item[_heldUncertainKey];
            if (text is! String || text.trim().isEmpty) continue;
            entries.add((
              text: text,
              uncertainTurnId: turnId is String && turnId.isNotEmpty
                  ? turnId
                  : null,
            ));
          }
        }
        return entries;
      });
    } catch (_) {
      return const <({String text, String? uncertainTurnId})>[];
    }
  }

  /// [uncertainTurnIds] is index-aligned with [texts].
  static Future<void> saveHeldPrompts({
    required String connectionId,
    String? profile,
    required String sessionId,
    required List<String> texts,
    List<String?> uncertainTurnIds = const [],
  }) async {
    final storageId = scopeId(connectionId, profile: profile);
    try {
      await _serialized((prefs) async {
        await _ensureLegacyMigrated(prefs, storageId);
        final key = _heldStorageKey(_resolve(prefs, storageId, sessionId));
        final body = <Object>[];
        for (var index = 0; index < texts.length; index++) {
          final text = texts[index];
          if (text.trim().isEmpty) continue;
          final turnId = index < uncertainTurnIds.length
              ? uncertainTurnIds[index]
              : null;
          body.add(
            turnId == null || turnId.isEmpty
                ? text
                : <String, String>{'text': text, _heldUncertainKey: turnId},
          );
        }
        if (body.isEmpty) {
          if (prefs.containsKey(key)) await prefs.remove(key);
          return;
        }
        final saved = await prefs.setString(key, jsonEncode(body));
        if (!saved) {
          throw StateError('Client-held queue write was rejected.');
        }
      });
    } catch (_) {
      // Best-effort, same as a draft save.
    }
  }

  static const _heldUncertainKey = 'uncertain_client_turn_id';

  static String _heldStorageKey(String resolvedDraftKey) =>
      '$_heldPrefix.${resolvedDraftKey.substring(_prefix.length + 1)}';

  /// Drops every draft, alias, held prompt, and profile bucket for this
  /// connection only.
  static Future<void> removeConnection(String connectionId) async {
    final baseId = _baseConnectionId(connectionId);
    try {
      await _serialized((prefs) async {
        final marker = '$baseId\u0000';
        final profilePrefix = connectionProfileScopePrefix(baseId);
        await prefs.remove(_newChatKey(baseId));
        await prefs.remove(_legacyOwnerKey(baseId));
        for (final key in prefs.getKeys().toList()) {
          if (key.startsWith('$_newChatPrefix.')) {
            final decoded = _decode(key, _newChatPrefix);
            if (decoded != null &&
                (decoded == baseId ||
                    decoded.startsWith(marker) ||
                    decoded.startsWith(profilePrefix))) {
              await prefs.remove(key);
            }
            continue;
          }
          final prefix = key.startsWith('$_prefix.')
              ? _prefix
              : key.startsWith('$_aliasPrefix.')
              ? _aliasPrefix
              : key.startsWith('$_writtenPrefix.')
              ? _writtenPrefix
              : key.startsWith('$_recoveryPrefix.')
              ? _recoveryPrefix
              : key.startsWith('$_heldPrefix.')
              ? _heldPrefix
              : null;
          if (prefix == null) continue;
          final decoded = _decode(key, prefix);
          if (decoded != null &&
              (decoded.startsWith(marker) ||
                  decoded.startsWith(profilePrefix))) {
            await prefs.remove(key);
            _owners.remove(key);
          }
        }
      });
    } catch (_) {
      // Best-effort.
    }
  }

  static String? _decode(String key, String prefix) {
    final encoded = key.substring(prefix.length + 1);
    try {
      return utf8.decode(base64Url.decode(base64Url.normalize(encoded)));
    } catch (_) {
      return null;
    }
  }
}
