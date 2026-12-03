import 'dart:convert';

import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_local_notifications/flutter_local_notifications.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:hermes_android/core/screens/chat_screen.dart';
import 'package:hermes_android/core/services/auto_messaging_service.dart';
import 'package:hermes_android/core/services/connection_manager.dart';
import 'package:hermes_android/core/services/mobile_push_service.dart';
import 'package:hermes_android/core/services/notification_prefs.dart';
import 'package:hermes_android/core/services/notification_tap_routing.dart';
import 'package:hermes_android/core/services/turn_notification_service.dart';
import 'package:hermes_android/l10n/app_localizations_en.dart';
import 'package:hermes_android/main.dart';
import 'package:hermes_android/nextgen/nextgen_preferences.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'support/recording_turn_notification_sink.dart';

class _Memory implements CredentialStore {
  @override
  Future<String?> read(String key) async => null;
  @override
  String? readCached(String key) => null;
  @override
  Future<void> delete(String key) async {}
  @override
  Future<void> write(String key, String value) async {}
}

SavedConnection _saved(String id) => SavedConnection(
  id: id,
  label: id,
  host: '127.0.0.1',
  port: 1,
  apiKey: '',
  gatewayProfile: id,
);

NotificationResponse _tap(String connectionId, String sessionId) =>
    NotificationResponse(
      notificationResponseType: NotificationResponseType.selectedNotification,
      payload: jsonEncode({
        'turnId': 'turn-1',
        'sessionId': sessionId,
        'connectionId': connectionId,
      }),
    );

/// Two saved gateways; the user last worked in `alpha`, the notification is
/// about a chat on `beta`.
Future<ConnectionManager> _manager() async {
  SharedPreferences.setMockInitialValues({
    'saved_connections': [
      for (final id in ['alpha', 'beta']) jsonEncode(_saved(id).toMap()),
    ],
    'last_connection_id': 'alpha',
    NextGenPreferences.currentConnectionKey: 'alpha',
    '${NextGenPreferences.lastSessionKeyPrefix}alpha': 'alpha-last-chat',
  });
  final prefs = await SharedPreferences.getInstance();
  return ConnectionManager(prefs, credentialStore: _Memory());
}

Future<void> _settle(WidgetTester t) async {
  for (var i = 0; i < 14; i++) {
    await t.pump(const Duration(milliseconds: 100));
  }
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  group('NotificationTapResolution', () {
    final alpha = _saved('alpha');
    final beta = _saved('beta');

    test('an explicit connection opens exactly that saved connection', () {
      final r = NotificationTapResolution.resolve(
        connectionId: 'beta',
        connections: [alpha, beta],
        lastConnectionId: 'alpha',
      );
      expect(r.outcome, NotificationTapOutcome.open);
      expect(r.connection?.id, 'beta');
    });

    test('a removed connection never falls back to another account', () {
      final r = NotificationTapResolution.resolve(
        connectionId: 'gone',
        connections: [alpha],
        lastConnectionId: 'alpha',
      );
      expect(r.outcome, NotificationTapOutcome.connectionMissing);
      expect(r.connection, isNull);
    });

    test('legacy payloads use the last-used, then the only connection', () {
      expect(
        NotificationTapResolution.resolve(
          connectionId: null,
          connections: [alpha, beta],
          lastConnectionId: 'beta',
        ).connection?.id,
        'beta',
      );
      expect(
        NotificationTapResolution.resolve(
          connectionId: '',
          connections: [alpha],
        ).connection?.id,
        'alpha',
      );
      final ambiguous = NotificationTapResolution.resolve(
        connectionId: null,
        connections: [alpha, beta],
      );
      expect(ambiguous.outcome, NotificationTapOutcome.noConnection);
    });
  });

  group('TurnNotificationService launch details', () {
    test(
      'initialises the plugin before reading launch details, once',
      () async {
        final sink = _OrderedSink()..initialLaunchResponse = _tap('beta', 's');
        final service = TurnNotificationService(sink: sink);
        final first = await service.takeInitialNotificationResponse();
        expect(first?.payload, contains('"connectionId":"beta"'));
        expect(sink.calls, ['initialize', 'launch']);
        expect(await service.takeInitialNotificationResponse(), isNull);
        expect(sink.calls, ['initialize', 'launch']);
      },
    );

    test('a failed initialisation still reads launch details', () async {
      final sink = _OrderedSink()
        ..initializeError = StateError('plugin unavailable')
        ..initialLaunchResponse = _tap('beta', 's');
      final service = TurnNotificationService(sink: sink);
      expect(await service.takeInitialNotificationResponse(), isNotNull);
    });
  });

  group('Darwin approval actions', () {
    const plugin = MethodChannel('dexterous.com/flutter/local_notifications');
    final messenger =
        TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
    for (final platform in [TargetPlatform.iOS, TargetPlatform.macOS]) {
      test(
        '${platform.name} Approve/Deny launch Ares in the foreground',
        () async {
          debugDefaultTargetPlatformOverride = platform;
          addTearDown(() {
            debugDefaultTargetPlatformOverride = null;
            messenger.setMockMethodCallHandler(plugin, null);
          });
          if (platform == TargetPlatform.iOS) {
            IOSFlutterLocalNotificationsPlugin.registerWith();
          } else {
            MacOSFlutterLocalNotificationsPlugin.registerWith();
          }
          final calls = <MethodCall>[];
          messenger.setMockMethodCallHandler(plugin, (call) async {
            calls.add(call);
            return true;
          });
          await PluginTurnNotificationSink().initialize();
          final init = calls.singleWhere((c) => c.method == 'initialize');
          final categories =
              (init.arguments as Map)['notificationCategories'] as List;
          final approval = categories.cast<Map>().singleWhere(
            (c) => c['identifier'] == 'hermes_approval',
          );
          final actions = (approval['actions'] as List).cast<Map>();
          expect(actions.map((a) => a['identifier']), ['approve', 'reject']);
          for (final action in actions) {
            // Without `foreground` iOS hands the press to a background isolate
            // that Ares never registers, and nothing is answered. The plugin
            // sends UNNotificationActionOptions bits (foreground == 1 << 2).
            expect(action['options'], [
              1 << DarwinNotificationActionOption.foreground.index,
            ]);
          }
        },
      );
    }
  });

  for (final platform in [TargetPlatform.android, TargetPlatform.iOS]) {
    for (final ng in [false, true]) {
      final layout = ng ? 'NextGen' : 'Classic';
      final variant = TargetPlatformVariant.only(platform);

      Future<
        ({
          ConnectionManager manager,
          List<(String, String)> lookups,
          RecordingTurnNotificationSink sink,
        })
      >
      mount(WidgetTester t, {NotificationResponse? launch}) async {
        final manager = await _manager();
        nextGenEnabled.value = ng;
        notificationPrefs.value = NotificationPrefs.defaults;
        final sink = RecordingTurnNotificationSink()
          ..initialLaunchResponse = launch;
        final lookups = <(String, String)>[];
        addTearDown(() {
          nextGenEnabled.value = false;
          nextGenOpenRequest.value = null;
          notificationResponseHandler = null;
        });
        await t.pumpWidget(
          HermesApp(
            connManager: manager,
            notifications: TurnNotificationService(sink: sink),
            mobilePush: MobilePushService(supported: false),
            testNotificationSessionLookup: (c, id) async {
              lookups.add((c.id, id));
              return Session.fromJson({
                'id': id,
                'title': 'Notification chat',
                'source': 'mobile',
              });
            },
          ),
        );
        await _settle(t);
        return (manager: manager, lookups: lookups, sink: sink);
      }

      void expectOpened(
        WidgetTester t,
        ConnectionManager manager,
        List<(String, String)> lookups,
      ) {
        if (ng) {
          // NextGen switched to the notification's gateway and opened the
          // chat, not the last-used gateway's last chat.
          expect(NextGenPreferences.currentConnectionId(manager.prefs), 'beta');
          expect(
            NextGenPreferences.lastSession(manager.prefs, 'beta'),
            'beta-chat',
          );
          expect(nextGenOpenRequest.value, isNull, reason: 'consumed once');
        } else {
          expect(lookups, [('beta', 'beta-chat')]);
          final page = t.widget<ChatScreen>(find.byType(ChatScreen).last);
          expect(page.connection.id, 'beta');
          expect(page.session.id, 'beta-chat');
        }
      }

      Future<void> unmount(WidgetTester t) async {
        await t.pumpWidget(const SizedBox());
        await t.pump(const Duration(seconds: 45));
      }

      testWidgets(
        '$layout cold start opens the launch notification chat on its own gateway',
        (t) async {
          final f = await mount(t, launch: _tap('beta', 'beta-chat'));
          expect(f.sink.initializeCount, greaterThan(0));
          expectOpened(t, f.manager, f.lookups);
          await unmount(t);
        },
        variant: variant,
      );

      testWidgets(
        '$layout warm tap opens the chat instead of the last-open one',
        (t) async {
          final f = await mount(t);
          // Delivered by the platform while the app was in the background.
          for (final state in [
            AppLifecycleState.inactive,
            AppLifecycleState.hidden,
            AppLifecycleState.paused,
          ]) {
            t.binding.handleAppLifecycleStateChanged(state);
          }
          await t.pump();
          notificationResponseHandler!(_tap('beta', 'beta-chat'));
          await t.pump();
          expect(find.byType(ChatScreen), findsNothing, reason: 'deferred');
          for (final state in [
            AppLifecycleState.hidden,
            AppLifecycleState.inactive,
            AppLifecycleState.resumed,
          ]) {
            t.binding.handleAppLifecycleStateChanged(state);
          }
          await _settle(t);
          expectOpened(t, f.manager, f.lookups);
          await unmount(t);
        },
        variant: variant,
      );

      testWidgets(
        '$layout tap for a removed connection explains instead of opening',
        (t) async {
          final f = await mount(t);
          notificationResponseHandler!(_tap('removed', 'beta-chat'));
          await _settle(t);
          expect(
            find.text(AppLocalizationsEn().notification_connection_missing),
            findsOneWidget,
          );
          expect(f.lookups, isEmpty);
          expect(find.byType(ChatScreen), findsNothing);
          expect(nextGenOpenRequest.value, isNull);
          expect(
            NextGenPreferences.currentConnectionId(f.manager.prefs),
            'alpha',
          );
          await unmount(t);
        },
        variant: variant,
      );
    }
  }

  for (final ng in [false, true]) {
    final layout = ng ? 'NextGen' : 'Classic';
    testWidgets(
      '$layout Android conversation tap claimed before the first frame opens its chat',
      (t) async {
        final manager = await _manager();
        nextGenEnabled.value = ng;
        notificationPrefs.value = NotificationPrefs.defaults;
        final beta = manager.getConnections().singleWhere(
          (c) => c.id == 'beta',
        );
        final messenger =
            TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
        final native = <String>[];
        var claimed = false;
        messenger.setMockMethodCallHandler(AutoMessagingService.platform, (
          call,
        ) async {
          native.add(call.method);
          switch (call.method) {
            case 'claim':
              if (claimed) return null;
              claimed = true;
              return {
                'token': 'token',
                'connectionId': 'beta',
                'sessionId': 'beta-chat',
                'binding': MobilePushService.binding(beta),
                'kind': 'open',
                'text': '',
              };
            case 'current':
              return true;
          }
          return null;
        });
        // A NextGen turn running elsewhere must not swallow an open.
        nextGenTurnActive.value = true;
        addTearDown(() {
          nextGenEnabled.value = false;
          nextGenOpenRequest.value = null;
          nextGenTurnActive.value = false;
          notificationResponseHandler = null;
          AutoMessagingService.debugOwnerAvailable = false;
          messenger.setMockMethodCallHandler(
            AutoMessagingService.platform,
            null,
          );
        });
        final lookups = <(String, String)>[];
        await t.pumpWidget(
          HermesApp(
            connManager: manager,
            notifications: TurnNotificationService(
              sink: RecordingTurnNotificationSink(),
            ),
            mobilePush: MobilePushService(supported: false),
            testNotificationSessionLookup: (c, id) async {
              lookups.add((c.id, id));
              return Session.fromJson({
                'id': id,
                'title': 'Notification chat',
                'source': 'mobile',
              });
            },
          ),
        );
        await _settle(t);
        expect(native, containsAllInOrder(['claim', 'current', 'finish']));
        if (ng) {
          expect(NextGenPreferences.currentConnectionId(manager.prefs), 'beta');
          expect(
            NextGenPreferences.lastSession(manager.prefs, 'beta'),
            'beta-chat',
          );
        } else {
          expect(lookups, [('beta', 'beta-chat')]);
          final page = t.widget<ChatScreen>(find.byType(ChatScreen).last);
          expect(page.connection.id, 'beta');
          expect(page.session.id, 'beta-chat');
        }
        nextGenTurnActive.value = false;
        await t.pumpWidget(const SizedBox());
        await t.pump(const Duration(seconds: 45));
      },
      variant: TargetPlatformVariant.only(TargetPlatform.android),
    );
  }
}

class _OrderedSink extends RecordingTurnNotificationSink {
  final calls = <String>[];
  @override
  Future<void> initialize() async {
    calls.add('initialize');
    await super.initialize();
  }

  @override
  Future<NotificationResponse?> takeInitialLaunchResponse() async {
    calls.add('launch');
    return super.takeInitialLaunchResponse();
  }
}
