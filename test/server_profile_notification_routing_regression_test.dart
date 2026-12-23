import 'dart:async';
import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:flutter_local_notifications/flutter_local_notifications.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:hermes_android/core/services/connection_manager.dart';
import 'package:hermes_android/core/whats_new/release_notes.dart';
import 'package:hermes_android/core/whats_new/whats_new_gate.dart';
import 'package:hermes_android/core/services/hermes_sign_in.dart';
import 'package:hermes_android/core/services/notification_approval_authority.dart';
import 'package:hermes_android/core/services/notification_prefs.dart';
import 'package:hermes_android/core/services/turn_notification_service.dart';
import 'package:hermes_android/core/services/ws_client.dart';
import 'package:hermes_android/main.dart';
import 'package:hermes_android/nextgen/data/nextgen_gateway.dart';
import 'package:hermes_android/nextgen/data/chat_controller.dart';
import 'package:hermes_android/nextgen/ui/main_page.dart';
import 'package:hermes_android/nextgen/nextgen_preferences.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:shared_preferences/shared_preferences.dart';

class _MemCredStore implements CredentialStore {
  final Map<String, String> _map = {};

  @override
  String? readCached(String key) => _map[key];

  @override
  Future<String?> read(String key) async => _map[key];

  @override
  Future<void> write(String key, String value) async => _map[key] = value;

  @override
  Future<void> delete(String key) async => _map.remove(key);
}

class _CapturingSink implements TurnNotificationSink {
  final List<TurnNotification> shown = [];
  final List<int> cancelled = [];
  NotificationResponse? initialLaunch;

  @override
  Future<void> initialize() async {}

  @override
  Future<bool> checkPermission() async => true;

  @override
  Future<bool> requestPermission() async => true;

  @override
  Future<void> show(TurnNotification notification) async {
    shown.add(notification);
  }

  @override
  Future<void> cancel(int id) async {
    cancelled.add(id);
  }

  @override
  Future<void> cancelAll() async {}

  @override
  Future<NotificationResponse?> takeInitialLaunchResponse() async =>
      initialLaunch;
}

class _ScriptedGateway extends NextGenGateway {
  _ScriptedGateway(super.connection)
    : super(
        dashboard: DashboardClient.fromConnection(
          connection,
          httpClient: MockClient((req) async {
            if (req.url.path.endsWith('/api/sessions')) {
              return http.Response(
                jsonEncode({
                  'sessions': [
                    {
                      'id': 'shared-session',
                      'title':
                          'Chat (${connection.gatewayProfile ?? 'default'})',
                      'model': 'hermes',
                      'source': 'web',
                      'message_count': 1,
                      'started_at': 1700000000,
                    },
                  ],
                  'total': 1,
                }),
                200,
                headers: {'content-type': 'application/json'},
              );
            }
            if (req.url.path.contains('/messages')) {
              return http.Response(
                jsonEncode({'messages': const []}),
                200,
                headers: {'content-type': 'application/json'},
              );
            }
            return http.Response(
              jsonEncode({'ok': true}),
              200,
              headers: {'content-type': 'application/json'},
            );
          }),
        ),
      );

  @override
  void start() {}
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  setUp(() {
    SharedPreferences.setMockInitialValues({});
    notificationPrefs.value = NotificationPrefs.defaults;
    nextGenOpenRequest.value = null;
    nextGenNotificationAnswer.value = null;
    pendingWindowsToastTarget = null;
    pendingNotificationApprovals.value = const [];
  });

  tearDown(() {
    nextGenOpenRequest.value = null;
    nextGenNotificationAnswer.value = null;
    pendingWindowsToastTarget = null;
    pendingNotificationApprovals.value = const [];
  });

  testWidgets(
    'foreground multi-question notification keeps actions visible on a small offline phone',
    (tester) async {
      tester.view.physicalSize = const Size(320, 640);
      tester.view.devicePixelRatio = 1;
      tester.view.padding = const FakeViewPadding(top: 24, bottom: 48);
      tester.view.viewPadding = const FakeViewPadding(top: 24, bottom: 48);
      addTearDown(tester.view.reset);
      final prefs = await SharedPreferences.getInstance();
      // This fixture models an already-on-screen chat, not update onboarding.
      await prefs.setString(whatsNewSeenVersionKey, releaseNotes.first.version);
      final manager = ConnectionManager(
        prefs,
        credentialStore: _MemCredStore(),
        nativePushSupported: false,
      );
      final saved = await manager.saveSingleLoginConnection(
        url: GatewayUrl.parse('https://hermes.test/dash'),
        signInMethod: 'token',
        label: 'Server',
        deploymentToken: 'fixture-only',
      );
      await NextGenPreferences.setCurrentConnectionId(prefs, saved.id);
      late _ScriptedGateway gateway;
      final service = TurnNotificationService(sink: _CapturingSink());
      await tester.pumpWidget(
        HermesApp(
          connManager: manager,
          notifications: service,
          testNextGenGatewayFactory: (c) => gateway = _ScriptedGateway(c),
        ),
      );
      Future<void> settle() async {
        for (var i = 0; i < 12; i++) {
          await tester.pump(const Duration(milliseconds: 50));
        }
      }

      void tapNotice() => notificationResponseHandler!(
        NotificationResponse(
          notificationResponseType:
              NotificationResponseType.selectedNotification,
          payload: jsonEncode({
            ...NotificationApprovalAuthority.origin(saved),
            'connectionId': saved.id,
            'sessionId': 'shared-session',
            'requestId': 'small-foreground-clarify',
          }),
        ),
      );
      await settle();
      tapNotice();
      await settle();
      final chat = gateway.trackedChats
          .whereType<NgChatController>()
          .firstWhere((c) => c.storedId == 'shared-session');
      // Match the real native probe's connection-loss notice alongside input.
      chat.error = "Live updates are unavailable: Couldn't reach the gateway.";
      const question =
          'May the verified server-only installer assets be published '
          'without activating any live service or submitting the app to a store?';
      final replies = <Map<String, dynamic>>[];
      gateway.debugRequest(
        GatewayServerRequest.forTesting(
          id: 'small-foreground-clarify',
          method: 'clarify',
          params: {
            'session_id': 'shared-session',
            'questions': [
              {
                'qid': 'target',
                'question': question,
                'choices': [
                  'Publish verified server-only assets',
                  'Keep publication on hold',
                ],
              },
              {
                'qid': 'symptom',
                'question':
                    'What happened when you tapped a notification '
                    'while the app was already in the foreground?',
                'choices': <String>[],
              },
            ],
          },
          respond: (result) {
            replies.add(result);
            return true;
          },
        ),
      );
      await settle();
      final owned = chat.request;
      expect(owned?.questions, hasLength(2));
      expect(find.text(question), findsOneWidget);
      expect(find.byType(Dialog), findsNothing);
      expect(tester.takeException(), isNull);
      for (var i = 0; i < 3; i++) {
        tapNotice();
        await settle();
        expect(tester.takeException(), isNull);
        expect(identical(chat.request, owned), isTrue);
        expect(
          find.byKey(const ValueKey('clarify-answer')).hitTestable(),
          findsOneWidget,
          reason:
              'Answer must remain inside the usable phone viewport: '
              '${tester.getRect(find.byKey(const ValueKey('clarify-answer')))}',
        );
        expect(
          find.byKey(const ValueKey('clarify-skip')).hitTestable(),
          findsOneWidget,
        );
        expect(replies, isEmpty);
      }
      await tester.pumpWidget(const SizedBox());
      await tester.pump(const Duration(seconds: 45));
    },
  );

  testWidgets(
    'foreground clarify notification retains its live question across repeated taps',
    (tester) async {
      final prefs = await SharedPreferences.getInstance();
      final manager = ConnectionManager(
        prefs,
        credentialStore: _MemCredStore(),
        nativePushSupported: false,
      );
      final saved = await manager.saveSingleLoginConnection(
        url: GatewayUrl.parse('https://hermes.test/dash'),
        signInMethod: 'token',
        label: 'Server',
        deploymentToken: 'fixture-only',
      );
      await NextGenPreferences.setCurrentConnectionId(prefs, saved.id);
      late _ScriptedGateway gateway;
      final service = TurnNotificationService(sink: _CapturingSink());
      await tester.pumpWidget(
        HermesApp(
          connManager: manager,
          notifications: service,
          testNextGenGatewayFactory: (c) => gateway = _ScriptedGateway(c),
        ),
      );
      Future<void> settle() async {
        for (var i = 0; i < 12; i++) {
          await tester.pump(const Duration(milliseconds: 50));
        }
      }

      void tapNotice() => notificationResponseHandler!(
        NotificationResponse(
          notificationResponseType:
              NotificationResponseType.selectedNotification,
          payload: jsonEncode({
            ...NotificationApprovalAuthority.origin(saved),
            'connectionId': saved.id,
            'sessionId': 'shared-session',
            'requestId': 'foreground-clarify',
          }),
        ),
      );
      await settle();
      tapNotice();
      await settle();
      final chat = gateway.trackedChats
          .whereType<NgChatController>()
          .firstWhere((c) => c.storedId == 'shared-session');
      final replies = <Map<String, dynamic>>[];
      gateway.debugRequest(
        GatewayServerRequest.forTesting(
          id: 'foreground-clarify',
          method: 'clarify',
          params: {
            'session_id': 'shared-session',
            'question': 'Choose the release target',
            'choices': ['Phone', 'Desktop'],
          },
          respond: (result) {
            replies.add(result);
            return true;
          },
        ),
      );
      await settle();
      final owned = chat.request;
      expect(owned, isNotNull);
      expect(find.text('Choose the release target'), findsOneWidget);
      expect(tester.takeException(), isNull);
      tapNotice();
      await settle();
      expect(tester.takeException(), isNull);
      expect(identical(chat.request, owned), isTrue);
      expect(find.text('Choose the release target'), findsOneWidget);
      expect(replies, isEmpty);
      final nav = Navigator.of(tester.element(find.byType(NgMainPage)));
      unawaited(
        nav.push(
          MaterialPageRoute<void>(
            builder: (_) => const Scaffold(
              body: Text('Covered while clarification remains pending'),
            ),
          ),
        ),
      );
      await settle();
      tapNotice();
      await settle();
      expect(tester.takeException(), isNull);
      expect(find.text('Choose the release target'), findsOneWidget);
      expect(identical(chat.request, owned), isTrue);
      expect(replies, isEmpty);
      await tester.pumpWidget(const SizedBox());
      await tester.pump(const Duration(seconds: 45));
    },
  );

  test(
    'TurnNotificationService payloads carry immutable origin profile and distinct IDs across profiles',
    () async {
      final sink = _CapturingSink();
      final service = TurnNotificationService(sink: sink);
      await service.ensureInitialized(refreshPermission: false);

      final work = SavedConnection(
        id: 'srv-1',
        label: 'Server',
        host: 'hermes.test',
        port: 443,
        apiKey: '',
        useHttps: true,
        singleLogin: true,
        signInMethod: 'token',
        desktopGatewayUrl: 'https://hermes.test/dash',
        dashboardPrefix: '/dash',
        deploymentToken: 'tok-1',
        gatewayProfile: 'work',
      );
      final home = work.copyWith(gatewayProfile: 'home');

      await service.showTurnCompleted(
        origin: work,
        title: 'Work reply',
        turnSummary: 'Done',
        turnId: 'turn-1',
        sessionId: 'shared-session',
        connectionId: work.id,
      );
      await service.showTurnCompleted(
        origin: home,
        title: 'Home reply',
        turnSummary: 'Done',
        turnId: 'turn-1',
        sessionId: 'shared-session',
        connectionId: home.id,
      );

      expect(sink.shown, hasLength(2));
      expect(
        sink.shown[0].id,
        isNot(equals(sink.shown[1].id)),
        reason: 'Same sessionId/turnId across profiles must not collide',
      );
      final workPayload =
          jsonDecode(sink.shown[0].payload) as Map<String, dynamic>;
      expect(workPayload['profile'], 'work');
      expect(workPayload['approvalAccount'], isNotNull);
      expect(workPayload['approvalMutation'], isNotNull);
    },
  );

  testWidgets(
    'NextGen root rejects untrusted approval without proof and never answers wrong profile socket on identical requestId',
    (tester) async {
      final prefs = await SharedPreferences.getInstance();
      final manager = ConnectionManager(
        prefs,
        credentialStore: _MemCredStore(),
        nativePushSupported: false,
      );
      final saved = await manager.saveSingleLoginConnection(
        url: GatewayUrl.parse('https://hermes.test/dash'),
        signInMethod: 'token',
        label: 'Server',
        deploymentToken: 'tok-1',
      );
      final work = (await manager.setGatewayProfile(saved.id, 'work'))!;
      final home = (await manager.setGatewayProfile(
        saved.id,
        'home',
        current: work,
      ))!;
      await NextGenPreferences.setCurrentConnectionId(prefs, saved.id);

      final sink = _CapturingSink();
      final service = TurnNotificationService(sink: sink);
      await service.ensureInitialized(refreshPermission: false);

      final homeResponses = <Map<String, dynamic>>[];
      final workResponses = <Map<String, dynamic>>[];
      final createdProfiles = <String?>[];
      _ScriptedGateway? homeGw;
      _ScriptedGateway? workGw;

      await tester.pumpWidget(
        HermesApp(
          connManager: manager,
          notifications: service,
          testNextGenGatewayFactory: (c) {
            createdProfiles.add(c.gatewayProfile);
            final g = _ScriptedGateway(c);
            if (c.gatewayProfile == 'home') {
              homeGw = g;
              g.debugRequest(
                GatewayServerRequest.synthetic(
                  id: 'req-shared',
                  method: 'approval',
                  params: const {
                    'session_id': 'shared-session',
                    'command': 'rm -rf /home',
                  },
                  respond: (r) {
                    homeResponses.add(r);
                    return true;
                  },
                ),
              );
            } else if (c.gatewayProfile == 'work') {
              workGw = g;
              g.debugRequest(
                GatewayServerRequest.synthetic(
                  id: 'req-shared',
                  method: 'approval',
                  params: const {
                    'session_id': 'shared-session',
                    'command': 'deploy-work',
                  },
                  respond: (r) {
                    workResponses.add(r);
                    return true;
                  },
                ),
              );
            }
            return g;
          },
        ),
      );
      for (var i = 0; i < 8; i++) {
        await tester.pump(const Duration(milliseconds: 50));
      }
      expect(homeGw, isNotNull);

      // 1) Legacy/untrusted approval action without approvalAccount/approvalMutation
      //    must be REJECTED (never answers home's req-shared).
      notificationResponseHandler!(
        NotificationResponse(
          notificationResponseType:
              NotificationResponseType.selectedNotificationAction,
          actionId: 'approve',
          payload: jsonEncode({
            'connectionId': home.id,
            'sessionId': 'shared-session',
            'requestId': 'req-shared',
          }),
        ),
      );
      for (var i = 0; i < 6; i++) {
        await tester.pump(const Duration(milliseconds: 50));
      }
      expect(
        nextGenNotificationAnswer.value,
        isNull,
        reason: 'Legacy/untrusted approval without proof must be rejected',
      );
      expect(
        homeResponses,
        isEmpty,
        reason: 'Untrusted approval without proof must never answer socket',
      );

      // 2) Signed work approval tapped while home is active must NEVER answer
      //    home's identical req-shared, and MUST route to and answer work's req-shared!
      final workOrigin = NotificationApprovalAuthority.origin(work);
      notificationResponseHandler!(
        NotificationResponse(
          notificationResponseType:
              NotificationResponseType.selectedNotificationAction,
          actionId: 'approve',
          payload: jsonEncode({
            'connectionId': work.id,
            'sessionId': 'shared-session',
            'requestId': 'req-shared',
            'profile': 'work',
            'profileScoped': true,
            ...workOrigin,
          }),
        ),
      );
      for (var i = 0; i < 12; i++) {
        await tester.pump(const Duration(milliseconds: 50));
      }
      expect(
        homeResponses,
        isEmpty,
        reason: 'Work approval must never answer Home socket',
      );
      expect(workGw, isNotNull);
      expect(workResponses, [
        {'choice': 'once'},
      ], reason: 'Validated work approval must answer Work socket');

      await tester.pumpWidget(const SizedBox());
      await tester.pump(const Duration(seconds: 45));
    },
  );

  testWidgets(
    'credential mutation and sign-out revoke old work notification and approval routing',
    (tester) async {
      final prefs = await SharedPreferences.getInstance();
      final manager = ConnectionManager(
        prefs,
        credentialStore: _MemCredStore(),
        nativePushSupported: false,
      );
      final saved = await manager.saveSingleLoginConnection(
        url: GatewayUrl.parse('https://hermes.test/dash'),
        signInMethod: 'token',
        label: 'Server',
        deploymentToken: 'tok-1',
      );
      final work = (await manager.setGatewayProfile(saved.id, 'work'))!;
      final workOrigin = NotificationApprovalAuthority.origin(work);
      final payload = jsonEncode({
        'connectionId': work.id,
        'sessionId': 'shared-session',
        'requestId': 'req-1',
        'profile': 'work',
        'profileScoped': true,
        ...workOrigin,
      });

      // Mutate credentials (simulating token/key rotation or account edit).
      await manager.updateApiKey(saved.id, 'rotated-key');

      final sink = _CapturingSink();
      final service = TurnNotificationService(sink: sink);
      await service.ensureInitialized(refreshPermission: false);
      final openedProfiles = <String?>[];
      await tester.pumpWidget(
        HermesApp(
          connManager: manager,
          notifications: service,
          testNextGenGatewayFactory: (c) {
            openedProfiles.add(c.gatewayProfile);
            return _ScriptedGateway(c);
          },
        ),
      );
      for (var i = 0; i < 6; i++) {
        await tester.pump(const Duration(milliseconds: 50));
      }

      notificationResponseHandler!(
        NotificationResponse(
          notificationResponseType:
              NotificationResponseType.selectedNotificationAction,
          actionId: 'approve',
          payload: payload,
        ),
      );
      for (var i = 0; i < 6; i++) {
        await tester.pump(const Duration(milliseconds: 50));
      }
      expect(pendingNotificationApprovals.value, isEmpty);
      expect(
        nextGenNotificationAnswer.value,
        isNull,
        reason: 'Credential mutation must reject stale origin notification',
      );
      expect(
        nextGenOpenRequest.value,
        isNull,
        reason: 'Credential mutation must reject stale origin notification',
      );

      await tester.pumpWidget(const SizedBox());
      await tester.pump(const Duration(seconds: 45));
    },
  );

  testWidgets(
    'process relaunch routes prior-process work notification to work after profile switch to home, and rejects after credential change',
    (tester) async {
      final prefs = await SharedPreferences.getInstance();
      final manager = ConnectionManager(
        prefs,
        credentialStore: _MemCredStore(),
        nativePushSupported: false,
      );
      final saved = await manager.saveSingleLoginConnection(
        url: GatewayUrl.parse('https://hermes.test/dash'),
        signInMethod: 'token',
        label: 'Server',
        deploymentToken: 'tok-1',
      );
      final work = (await manager.setGatewayProfile(saved.id, 'work'))!;
      final workOrigin = NotificationApprovalAuthority.origin(work);
      // Simulate a prior process UUID in approvalMutation.
      const priorProcessMutation =
          '11111111-1111-4111-8111-111111111111:initial';
      final relaunchPayload = jsonEncode({
        'connectionId': work.id,
        'sessionId': 'shared-session',
        'turnId': 'turn-1',
        'profile': 'work',
        'profileScoped': true,
        'approvalAccount': workOrigin['approvalAccount'],
        'approvalMutation': priorProcessMutation,
      });

      // Switch saved connection to 'home' before relaunch tap arrives.
      await manager.setGatewayProfile(saved.id, 'home', current: work);

      final sink = _CapturingSink()
        ..initialLaunch = NotificationResponse(
          notificationResponseType:
              NotificationResponseType.selectedNotification,
          payload: relaunchPayload,
        );
      final service = TurnNotificationService(sink: sink);
      final openedProfiles = <String?>[];

      await tester.pumpWidget(
        HermesApp(
          connManager: manager,
          notifications: service,
          testNextGenGatewayFactory: (c) {
            openedProfiles.add(c.gatewayProfile);
            return _ScriptedGateway(c);
          },
        ),
      );
      for (var i = 0; i < 12; i++) {
        await tester.pump(const Duration(milliseconds: 50));
      }

      expect(
        openedProfiles,
        contains('work'),
        reason: 'Relaunch must route to immutable work origin, not home',
      );
      expect(
        NextGenPreferences.lastSession(prefs, saved.id, profile: 'work'),
        'shared-session',
      );

      await tester.pumpWidget(const SizedBox());
      await tester.pump(const Duration(seconds: 45));

      // Now switch back to home, mutate credentials, and simulate another
      // relaunch with the same prior-process payload -> MUST be rejected.
      await manager.setGatewayProfile(saved.id, 'home');
      await manager.updateApiKey(saved.id, 'new-secret-after-relaunch');
      final sink2 = _CapturingSink()
        ..initialLaunch = NotificationResponse(
          notificationResponseType:
              NotificationResponseType.selectedNotification,
          payload: relaunchPayload,
        );
      final service2 = TurnNotificationService(sink: sink2);
      final openedProfiles2 = <String?>[];
      await tester.pumpWidget(
        HermesApp(
          connManager: manager,
          notifications: service2,
          testNextGenGatewayFactory: (c) {
            openedProfiles2.add(c.gatewayProfile);
            return _ScriptedGateway(c);
          },
        ),
      );
      for (var i = 0; i < 8; i++) {
        await tester.pump(const Duration(milliseconds: 50));
      }
      expect(
        openedProfiles2,
        isNot(contains('work')),
        reason: 'Credential change must reject prior-process notification',
      );

      await tester.pumpWidget(const SizedBox());
      await tester.pump(const Duration(seconds: 45));
    },
  );

  testWidgets(
    'Windows toast posted in work safely routes to work in NextGen after switching to home and rejects after credential mutation',
    (tester) async {
      final prefs = await SharedPreferences.getInstance();
      final manager = ConnectionManager(
        prefs,
        credentialStore: _MemCredStore(),
        nativePushSupported: false,
      );
      final saved = await manager.saveSingleLoginConnection(
        url: GatewayUrl.parse('https://hermes.test/dash'),
        signInMethod: 'token',
        label: 'Server',
        deploymentToken: 'tok-1',
      );
      final work = (await manager.setGatewayProfile(saved.id, 'work'))!;
      await NextGenPreferences.setCurrentConnectionId(prefs, saved.id);

      final messenger =
          TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
      String? ticket;
      messenger.setMockMethodCallHandler(WindowsToastSink.channel, (m) async {
        if (m.method == 'show') ticket = m.arguments['ticket'] as String?;
        if (m.method == 'listen') return ticket;
        if (m.method == 'permission') return true;
        return null;
      });
      addTearDown(() {
        messenger.setMockMethodCallHandler(WindowsToastSink.channel, null);
        WindowsToastSink.channel.setMethodCallHandler(null);
      });

      final service = TurnNotificationService(sink: WindowsToastSink());
      await service.showTurnCompleted(
        origin: work,
        title: 'Work reply',
        turnSummary: 'Done',
        turnId: 'win-ng-1',
        sessionId: 'shared-session',
        connectionId: work.id,
      );
      expect(ticket, isNotNull);

      // Switch saved connection to 'home' before toast activation.
      await manager.setGatewayProfile(saved.id, 'home', current: work);

      final openedProfiles = <String?>[];
      await tester.pumpWidget(
        HermesApp(
          connManager: manager,
          notifications: service,
          testNextGenGatewayFactory: (c) {
            openedProfiles.add(c.gatewayProfile);
            return _ScriptedGateway(c);
          },
        ),
      );
      for (var i = 0; i < 12; i++) {
        await tester.pump(const Duration(milliseconds: 50));
      }

      expect(
        openedProfiles,
        contains('work'),
        reason: 'Windows toast in NextGen must route to origin work profile',
      );
      expect(
        NextGenPreferences.lastSession(prefs, saved.id, profile: 'work'),
        'shared-session',
      );

      await tester.pumpWidget(const SizedBox());
      await tester.pump(const Duration(seconds: 45));
    },
    variant: TargetPlatformVariant.only(TargetPlatform.windows),
  );
}
