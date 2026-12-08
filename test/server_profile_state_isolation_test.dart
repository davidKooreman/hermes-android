import 'dart:async';

import 'package:flutter_test/flutter_test.dart';
import 'package:hermes_android/core/models/gateway_turn_contract.dart';
import 'package:hermes_android/core/services/chat_presentation_state.dart';
import 'package:hermes_android/core/services/chat_space_store.dart';
import 'package:hermes_android/core/services/composer_draft_store.dart';
import 'package:hermes_android/core/services/connection_manager.dart';
import 'package:hermes_android/core/services/gateway_turn_application_controller.dart';
import 'package:hermes_android/core/services/gateway_turn_journal.dart';
import 'package:hermes_android/core/services/local_chat_pin_store.dart';
import 'package:hermes_android/core/services/operational_activity_store.dart';
import 'package:hermes_android/core/services/projects_root_preference.dart';
import 'package:hermes_android/core/services/quick_chat_store.dart';
import 'package:hermes_android/core/services/server_profile_switcher.dart';
import 'package:hermes_android/core/services/ws_client.dart';
import 'package:hermes_android/core/utils/home_turn_signals.dart';
import 'package:hermes_android/nextgen/data/seen_chats.dart';
import 'package:hermes_android/nextgen/nextgen_preferences.dart';
import 'package:shared_preferences/shared_preferences.dart';

SavedConnection _singleLoginConnection({String? profile}) => SavedConnection(
  id: 'srv-1',
  label: 'Main Server',
  host: 'hermes.example.test',
  port: 443,
  apiKey: '',
  useHttps: true,
  singleLogin: true,
  signInMethod: 'password',
  desktopGatewayUrl: 'https://hermes.example.test/dash',
  dashboardPrefix: '/dash',
  dashboardUsername: 'alice',
  dashboardPassword: 'secret',
  gatewayProfile: profile,
);

class _MemoryJournalStore implements GatewayTurnJournalStore {
  String? _data;

  @override
  Future<void> delete() async => _data = null;

  @override
  Future<void> deleteLegacy() async {}

  @override
  Future<String?> read() async => _data;

  @override
  Future<String?> readLegacy() async => null;

  @override
  Future<void> write(String value) async => _data = value;
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  setUp(() {
    SharedPreferences.setMockInitialValues({});
  });

  test(
    'supportsServerProfileSwitching allows single-login connections and rejects legacy API-key connections',
    () {
      expect(supportsServerProfileSwitching(_singleLoginConnection()), isTrue);
      expect(
        supportsServerProfileSwitching(_singleLoginConnection(profile: 'work')),
        isTrue,
      );
      final legacy = SavedConnection(
        id: 'legacy-1',
        label: 'API Server',
        host: '192.168.1.10',
        port: 8642,
        apiKey: 'api-secret',
        singleLogin: false,
      );
      expect(supportsServerProfileSwitching(legacy), isFalse);
      final hybridClassic = SavedConnection(
        id: 'hybrid-1',
        label: 'Hybrid Classic',
        host: '192.168.1.10',
        port: 8642,
        apiKey: 'api-secret',
        desktopGatewayUrl: 'http://192.168.1.10:9119',
        dashboardUsername: 'alice',
        dashboardPassword: 'secret',
        singleLogin: false,
      );
      expect(supportsServerProfileSwitching(hybridClassic), isFalse);
    },
  );

  test(
    'same-connection profile-scoped stores isolate drafts, last session, seen chats, projects root, spaces, quick chats, and pins across switch and switch-back',
    () async {
      final prefs = await SharedPreferences.getInstance();
      final defaultConn = _singleLoginConnection(profile: null);
      final workConn = _singleLoginConnection(profile: 'work');
      final homeConn = _singleLoginConnection(profile: 'home');

      // 1. NextGen lastSession / launchSession.
      await NextGenPreferences.setLastSession(prefs, defaultConn.id, 's-def');
      await NextGenPreferences.setLastSession(
        prefs,
        workConn.id,
        's-work',
        profile: workConn.gatewayProfile,
      );
      await NextGenPreferences.setLastSession(
        prefs,
        homeConn.id,
        's-home',
        profile: homeConn.gatewayProfile,
      );
      expect(
        NextGenPreferences.launchSession(prefs, defaultConn.id, profile: null),
        's-def',
      );
      expect(
        NextGenPreferences.launchSession(prefs, workConn.id, profile: 'work'),
        's-work',
      );
      expect(
        NextGenPreferences.launchSession(prefs, homeConn.id, profile: 'home'),
        's-home',
      );
      expect(
        NextGenPreferences.launchSession(prefs, homeConn.id, profile: 'other'),
        isNull,
      );

      // 2. NextGen seen/unread store.
      final seenWork = NgSeenStore(
        prefs,
        connectionProfileScopeKey(workConn.id, workConn.gatewayProfile),
      );
      final seenHome = NgSeenStore(
        prefs,
        connectionProfileScopeKey(homeConn.id, homeConn.gatewayProfile),
      );
      seenWork.markLooked('chat-1', 1000);
      seenHome.markUnread('chat-1');
      expect(
        NgSeenStore(
          prefs,
          connectionProfileScopeKey(workConn.id, 'work'),
        ).chats.chats['chat-1'],
        1000,
      );
      expect(
        NgSeenStore(
          prefs,
          connectionProfileScopeKey(homeConn.id, 'home'),
        ).chats.markedUnread,
        contains('chat-1'),
      );
      expect(
        NgSeenStore(
          prefs,
          connectionProfileScopeKey(workConn.id, 'work'),
        ).chats.markedUnread,
        isEmpty,
      );

      // 3. New-chat composer drafts survive work -> home -> work round-trip.
      final workRegistry = ChatPresentationRegistry.forConnection(workConn);
      final workWriter = workRegistry
          .chatFor(ComposerDraftStore.newLocalKey())
          .openWriter(deviceLocal: true);
      workWriter.draftHandle.newChat = true;
      workWriter.edit('draft for work');
      await workWriter.close();

      final homeRegistry = ChatPresentationRegistry.forConnection(homeConn);
      final homeProbe = homeRegistry
          .chatFor(ComposerDraftStore.newLocalKey())
          .openWriter(deviceLocal: true);
      homeProbe.draftHandle.newChat = true;
      expect(
        await ComposerDraftStore.newChatDraftFor(homeProbe.draftHandle),
        isNull,
      );
      homeProbe.edit('draft for home');
      await homeProbe.close();

      // Switch back to work: work's draft is still intact!
      final workReturn = workRegistry
          .chatFor(ComposerDraftStore.newLocalKey())
          .openWriter(deviceLocal: true);
      workReturn.draftHandle.newChat = true;
      expect(
        (await ComposerDraftStore.newChatDraftFor(
          workReturn.draftHandle,
        ))?.text,
        'draft for work',
      );
      await workReturn.close();
      workRegistry.close();
      homeRegistry.close();

      // 4. Projects root preference.
      final rootPrefs = ProjectsRootPreference(prefs);
      await rootPrefs.save(
        connectionIdentity: ProjectsRootPreference.identityOf(workConn),
        path: '/srv/work/projects',
      );
      await rootPrefs.save(
        connectionIdentity: ProjectsRootPreference.identityOf(homeConn),
        path: '/srv/home/projects',
      );
      expect(
        rootPrefs.read(
          connectionIdentity: ProjectsRootPreference.identityOf(workConn),
        ),
        '/srv/work/projects',
      );
      expect(
        rootPrefs.read(
          connectionIdentity: ProjectsRootPreference.identityOf(homeConn),
        ),
        '/srv/home/projects',
      );
      expect(
        rootPrefs.read(
          connectionIdentity: ProjectsRootPreference.identityOf(defaultConn),
        ),
        isNull,
      );

      // 5. Chat spaces, Quick chats, and Legacy pins.
      final workSpaces = ChatSpaceStore(
        prefs,
        connectionId: connectionProfileScopeKey(workConn.id, 'work'),
      );
      final homeSpaces = ChatSpaceStore(
        prefs,
        connectionId: connectionProfileScopeKey(homeConn.id, 'home'),
      );
      await workSpaces.createSpace('Work Space');
      expect((await workSpaces.load()).spaces, hasLength(1));
      expect((await homeSpaces.load()).spaces, isEmpty);

      final workQuick = QuickChatStore(
        prefs,
        connectionId: connectionProfileScopeKey(workConn.id, 'work'),
      );
      final homeQuick = QuickChatStore(
        prefs,
        connectionId: connectionProfileScopeKey(homeConn.id, 'home'),
      );
      await workQuick.record('quick-1', expiresAt: DateTime.utc(2030, 1, 1));
      expect((await workQuick.load()).isQuick('quick-1'), isTrue);
      expect((await homeQuick.load()).isQuick('quick-1'), isFalse);

      final workPins = LocalChatPinStore(
        prefs,
        connectionId: connectionProfileScopeKey(workConn.id, 'work'),
      );
      final homePins = LocalChatPinStore(
        prefs,
        connectionId: connectionProfileScopeKey(homeConn.id, 'home'),
      );
      await workPins.setPinned('pin-work', pinned: true);
      expect(await workPins.load(), ['pin-work']);
      expect(await homePins.load(), isEmpty);
      await LocalChatPinStore.removeConnection(prefs, workConn.id);
      expect(await workPins.load(), isEmpty);
    },
  );

  test(
    'turn journal endpointDigest isolates profiles on the same connection and restores signals when switching back',
    () async {
      final defaultConn = _singleLoginConnection(profile: null);
      final workConn = _singleLoginConnection(profile: 'work');
      final homeConn = _singleLoginConnection(profile: 'home');

      final defaultDigest = endpointDigestForConnection(defaultConn)!;
      final workDigest = endpointDigestForConnection(workConn)!;
      final homeDigest = endpointDigestForConnection(homeConn)!;
      expect({defaultDigest, workDigest, homeDigest}, hasLength(3));

      final journal = GatewayTurnJournal(store: _MemoryJournalStore());
      final workBinding = GatewayTurnJournalBinding(
        connectionId: workConn.id,
        endpointDigest: workDigest,
        localSessionId: 'local-work',
        mobileSessionId: '11111111-1111-4111-8111-111111111111',
        storedSessionId: 'stored-work',
        bindingVersion: 1,
        updatedAtEpochMs: 1000,
      );
      await journal.upsertBinding(workBinding);
      await journal.upsert(
        GatewayTurnJournalEntry(
          bindingIdentity: workBinding.bindingIdentity,
          clientTurnId: '22222222-2222-4222-8222-222222222222',
          turnId: 'turn-work-1',
          status: GatewayRecoveryTurnStatus.running,
          lastSeq: 1,
          eventPayloadBytes: 0,
          terminalEventRecorded: false,
          ackUncertain: false,
          updatedAtEpochMs: 1000,
        ),
        now: DateTime.fromMillisecondsSinceEpoch(2000),
      );

      final homeSignals = await readHomeTurnSignals(
        journal: journal,
        connectionId: homeConn.id,
        endpointDigest: homeDigest,
        now: DateTime.fromMillisecondsSinceEpoch(2000),
      );
      expect(homeSignals.running, isEmpty);

      final workSignals = await readHomeTurnSignals(
        journal: journal,
        connectionId: workConn.id,
        endpointDigest: workDigest,
        now: DateTime.fromMillisecondsSinceEpoch(2000),
      );
      expect(workSignals.running, {'local-work'});
    },
  );

  test(
    'browsing another profile preserves running turn recovery in original profile; revokeConnection closes all profiles',
    () async {
      final workConn = _singleLoginConnection(profile: 'work');
      final homeConn = _singleLoginConnection(profile: 'home');
      final controller = GatewayTurnApplicationController(
        activityStore: OperationalActivityStore(),
      );
      addTearDown(controller.close);

      final workSubmit = Completer<void>();
      var workDone = false;
      final workSession = controller.normalSessionFor(
        workConn,
        submit:
            ({
              required sessionId,
              required text,
              required onEvent,
              required onSent,
            }) async {
              onSent();
              await workSubmit.future;
              workDone = true;
              onEvent(StreamEvent(type: 'message.start', data: const {}));
              onEvent(
                StreamEvent(
                  type: 'message.complete',
                  data: const {'text': 'done in work'},
                ),
              );
            },
        resume: ({required localSessionId, required storedSessionId}) async =>
            ResumedGatewaySession(
              runtimeSessionId: 'rt-work',
              running: !workDone,
              openRequests: const [],
            ),
        history: (_) async => workDone
            ? [
                {'role': 'user', 'content': 'run long task'},
                {'role': 'assistant', 'content': 'done in work'},
              ]
            : [
                {'role': 'user', 'content': 'run long task'},
              ],
      );
      await workSession.ready;
      final workPresentation = controller.presentationFor(workConn);
      final chat = workSession.chatFor(
        'local-work',
        storedSessionId: 'stored-work',
        title: 'Work chat',
      );
      final reservation = chat.reserve()!;
      final sendFuture = chat.submitPrepared(
        reservation: reservation,
        text: 'run long task',
        localContent: 'run long task',
        knownStoredSessionId: 'stored-work',
      );
      await Future<void>.delayed(const Duration(milliseconds: 20));
      expect(workSession.hasActiveTurn, isTrue);
      expect(controller.hasActiveTurn, isTrue);

      // Browse to another profile on the SAME saved connection id.
      final homeSession = controller.normalSessionFor(
        homeConn,
        submit:
            ({
              required sessionId,
              required text,
              required onEvent,
              required onSent,
            }) async {
              onSent();
            },
      );
      final homePresentation = controller.presentationFor(homeConn);

      expect(identical(workSession, homeSession), isFalse);
      expect(identical(workPresentation, homePresentation), isFalse);
      // Original profile's running turn and presentation registry MUST stay alive!
      expect(workSession.hasActiveTurn, isTrue);
      expect(workPresentation.isClosed, isFalse);

      // Switching back reuses the exact live work session.
      final workAgain = controller.normalSessionFor(workConn);
      expect(identical(workAgain, workSession), isTrue);

      // Completing the running turn lands cleanly in work.
      workSubmit.complete();
      await sendFuture;
      await Future<void>.delayed(const Duration(milliseconds: 50));
      expect(workSession.hasActiveTurn, isFalse);

      // Revoking the connection itself closes ALL profile scopes.
      controller.revokeConnection(workConn.id);
      expect(workPresentation.isClosed, isTrue);
      expect(homePresentation.isClosed, isTrue);
    },
  );
}
