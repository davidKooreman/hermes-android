import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:hermes_android/core/services/chat_presentation_state.dart';
import 'package:hermes_android/core/services/composer_draft_store.dart';
import 'package:hermes_android/core/services/connection_manager.dart';
import 'package:hermes_android/core/services/server_profile_switcher.dart';
import 'package:shared_preferences/shared_preferences.dart';

SavedConnection _account(String? profile) => SavedConnection(
  id: 'conn',
  label: 'test',
  host: 'host-a',
  port: 443,
  apiKey: 'fixture',
  singleLogin: true,
  gatewayProfile: profile,
);

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  setUp(() => SharedPreferences.setMockInitialValues({}));

  test(
    'a named profile uses its profile-scoped bucket and migrates pre-upgrade drafts to the saved owner only',
    () async {
      final connection = _account('work');
      // Seed a pre-upgrade raw-connectionId draft first, then install
      // saved_connections pointing at 'work' (matching an upgrade on disk).
      await ComposerDraftStore.save(
        connectionId: connection.id,
        sessionId: 'stored',
        text: 'typed before upgrade',
      );
      final prefs = await SharedPreferences.getInstance();
      await prefs.setStringList('saved_connections', [
        jsonEncode(connection.toMap()),
      ]);
      final registry = ChatPresentationRegistry.forConnection(connection);
      final writer = registry.chatFor('stored').openWriter();
      expect(
        writer.draftHandle.connectionId,
        connectionProfileScopeKey(connection.id, 'work'),
      );
      expect(await writer.read(), 'typed before upgrade');
      writer.edit('typed after upgrade');
      await writer.close();
      expect(
        await ComposerDraftStore.read(
          connectionId: connection.id,
          profile: 'work',
          sessionId: 'stored',
        ),
        'typed after upgrade',
      );
      // Legacy raw bucket was migrated away so Server default cannot read it.
      expect(
        await ComposerDraftStore.read(
          connectionId: connection.id,
          sessionId: 'stored',
        ),
        isNull,
      );

      // Aliases and held prompts stay inside the named profile bucket.
      final local = registry.chatFor('local').openWriter()
        ..edit('unsent local');
      await local.close();
      await ComposerDraftStore.bind(
        connectionId: connection.id,
        profile: 'work',
        localSessionId: 'local',
        storedSessionId: 'bound',
      );
      final bound = registry.chatFor('bound').openWriter();
      expect(await bound.read(), 'unsent local');
      await bound.close();

      await ComposerDraftStore.saveHeldPrompts(
        connectionId: writer.draftHandle.connectionId,
        sessionId: 'stored',
        texts: ['held prompt'],
      );
      expect(
        await ComposerDraftStore.readHeldPrompts(
          connectionId: connection.id,
          profile: 'work',
          sessionId: 'stored',
        ),
        ['held prompt'],
      );
      expect(
        await ComposerDraftStore.readHeldPrompts(
          connectionId: connection.id,
          profile: 'home',
          sessionId: 'stored',
        ),
        isEmpty,
      );
      registry.close();
    },
  );

  test(
    'another profile on the same connection cannot read or recover drafts across chats',
    () async {
      final work = ChatPresentationRegistry.forConnection(_account('work'));
      final source = work.chatFor('orphan').openWriter()..edit('work draft');
      await source.close();
      final home = ChatPresentationRegistry.forConnection(_account('home'));
      final sameId = home.chatFor('orphan').openWriter();
      expect(await sameId.read(), isEmpty);
      await sameId.close();
      final target = home.chatFor('dest').openWriter();
      expect(
        await ComposerDraftStore.recoveryCandidates(target.draftHandle),
        isEmpty,
      );
      expect(
        await ComposerDraftStore.recoveryText(target.draftHandle, 'orphan'),
        isNull,
      );
      final own = work.chatFor('dest-work').openWriter();
      expect(await ComposerDraftStore.recoveryCandidates(own.draftHandle), [
        'orphan',
      ]);
      await target.close();
      await own.close();
      home.close();
      work.close();
    },
  );
}
