// Cross-worker integration contracts for the full on-device Hermes build:
// (c) cloud-model turns on the device account hold the native background
//     work registration (persistent "Hermes is working" service) while the
//     user enabled background operation; on-device-model turns never do;
// (d) the native full profile's `runtimeCapabilities.basicChatTextOnly:false`
//     drives the Local Hermes notices, and the native background reply shape
//     is understood;
// (e) Settings shows Phone use as its own section next to Local Hermes.
import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:hermes_android/core/l10n/l10n.dart';
import 'package:hermes_android/core/services/connection_manager.dart';
import 'package:hermes_android/core/services/local_runtime_platform.dart';
import 'package:hermes_android/core/settings/settings_browser.dart';
import 'package:hermes_android/nextgen/data/local_background_controller.dart';
import 'package:hermes_android/nextgen/data/local_background_work.dart';
import 'package:hermes_android/nextgen/data/nextgen_gateway.dart';
import 'package:hermes_android/nextgen/nextgen_preferences.dart';
import 'package:hermes_android/nextgen/theme/nextgen_theme.dart';
import 'package:hermes_android/nextgen/ui/nextgen_scope.dart';
import 'package:hermes_android/nextgen/ui/settings_page.dart';
import 'package:shared_preferences/shared_preferences.dart';

const _channel = MethodChannel('com.hermesagent.ares/local_runtime');

class _Chat implements NgTrackedChat {
  _Chat(this.draftKey, {this.storedId, this.title = ''});
  @override
  final String draftKey;
  @override
  bool running = true;
  @override
  final String? storedId;
  final String title;
  String? get status => null;
  @override
  bool get hasOpenRequest => false;
  @override
  void dispose() {}
}

class _MemoryCredentials implements CredentialStore {
  final values = <String, String>{};
  @override
  String? readCached(String key) => values[key];
  @override
  Future<String?> read(String key) async => values[key];
  @override
  Future<void> write(String key, String value) async => values[key] = value;
  @override
  Future<void> delete(String key) async => values.remove(key);
}

class _Platform implements LocalRuntimePlatform {
  final events = StreamController<LocalRuntimeStatus>.broadcast();
  @override
  Future<LocalRuntimeCapabilities> getCapabilities() async =>
      const LocalRuntimeCapabilities(
        supported: true,
        buildEnabled: true,
        storageSufficient: true,
        memorySufficient: true,
        basicChatTextOnly: false,
      );
  @override
  Future<LocalRuntimeStatus> getStatus() async => const LocalRuntimeStatus(
    supported: true,
    runtimeState: 'stopped',
    modelInstalled: true,
    downloadState: 'ready',
  );
  @override
  Stream<LocalRuntimeStatus> statusStream() => events.stream;

  @override
  Future<Map<String, Object?>> selectModel({String? modelId}) async => const {
    'ok': false,
    'errorCode': 'not_implemented',
  };
  @override
  Future<LocalRuntimeStartResult> startRuntime({String? modelId}) async =>
      const LocalRuntimeStartResult(ok: false);
  @override
  Future<void> stopRuntime() async {}
  @override
  Future<Map<String, Object?>> startDownload({String? modelId}) async => const {
    'ok': false,
  };
  @override
  Future<LocalRuntimeStatus> pauseDownload() => getStatus();
  @override
  Future<LocalRuntimeStatus> cancelDownload() => getStatus();
  @override
  Future<bool> deleteModel({String? modelId}) async => false;
}

class _Background implements LocalRuntimeBackgroundPlatform {
  @override
  Future<LocalRuntimeBackgroundResult> setBackgroundEnabled(
    bool enabled,
  ) async => LocalRuntimeBackgroundResult(ok: true, enabled: enabled);
  @override
  Future<Map<String, Object?>> runtimeCapabilities() async => const {};
}

class _IdleGateway extends NextGenGateway {
  _IdleGateway(super.connection);
  @override
  void start() {}
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  group('(d) native capability wire', () {
    final calls = <MethodCall>[];
    tearDown(() {
      calls.clear();
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
          .setMockMethodCallHandler(_channel, null);
    });

    void handle(Map<String, Object? Function()> replies) {
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
          .setMockMethodCallHandler(_channel, (call) async {
            calls.add(call);
            final reply = replies[call.method];
            if (reply == null) throw MissingPluginException();
            return reply();
          });
    }

    test(
      'runtimeCapabilities basicChatTextOnly:false wins over a legacy getCapabilities flag',
      () async {
        handle({
          'getCapabilities': () => {
            'supported': true,
            'buildEnabled': true,
            'basicChatTextOnly': true,
          },
          'runtimeCapabilities': () => {
            'profile': 'mobile-full',
            'basicChatTextOnly': false,
          },
        });
        final caps = await MethodChannelLocalRuntimePlatform(
          buildEnabled: true,
        ).getCapabilities();
        expect(caps.supported, isTrue);
        expect(caps.basicChatTextOnly, isFalse);
      },
    );

    test(
      'a native side without runtimeCapabilities keeps the text-only flag',
      () async {
        handle({
          'getCapabilities': () => {
            'supported': true,
            'buildEnabled': true,
            'basicChatTextOnly': true,
          },
        });
        final caps = await MethodChannelLocalRuntimePlatform(
          buildEnabled: true,
        ).getCapabilities();
        expect(caps.basicChatTextOnly, isTrue);
      },
    );

    test('setBackgroundEnabled understands the native status reply', () async {
      // The Android bridge answers with its status map plus ok/enabled.
      handle({
        'setBackgroundEnabled': () => {
          'ok': true,
          'enabled': true,
          'backgroundEnabled': true,
          'backgroundWorkCount': 0,
          'runtimeState': 'running',
        },
      });
      final result = await MethodChannelLocalRuntimeBackground(
        buildEnabled: true,
      ).setBackgroundEnabled(true);
      expect(result.ok, isTrue);
      expect(result.enabled, isTrue);

      handle({
        'setBackgroundEnabled': () => {'ok': true, 'backgroundEnabled': true},
      });
      final legacy = await MethodChannelLocalRuntimeBackground(
        buildEnabled: true,
      ).setBackgroundEnabled(true);
      expect(legacy.enabled, isTrue, reason: 'backgroundEnabled alias');
    });

    test(
      'setBackgroundWork reaches the native channel with its contract',
      () async {
        handle({
          'setBackgroundWork': () => {'ok': true, 'backgroundWorkCount': 1},
        });
        final ok = await methodChannelSetBackgroundWork(
          'chat:dev:s1',
          active: true,
          label: 'Hermes is working: Plan',
          buildEnabled: true,
        );
        expect(ok, isTrue);
        expect(calls.single.method, 'setBackgroundWork');
        expect(calls.single.arguments, {
          'workId': 'chat:dev:s1',
          'active': true,
          'label': 'Hermes is working: Plan',
        });
      },
    );
  });

  group('(c) background work for cloud turns on the device account', () {
    late List<(String, bool, String?)> wire;
    late bool enabled;
    late LocalBackgroundWorkSync sync;

    setUp(() {
      wire = [];
      enabled = true;
      sync = LocalBackgroundWorkSync(
        setWork: (id, {required active, label}) async {
          wire.add((id, active, label));
          return true;
        },
        enabled: () => enabled,
      );
    });

    List<LocalBackgroundWorkItem> items(
      Map<String, List<(_Chat, String?)>> byAccount, {
      Set<String> local = const {'dev'},
    }) => localCloudWorkItems(
      [
        for (final e in byAccount.entries)
          LocalWorkAccount(
            connectionId: e.key,
            isLocalDevice: local.contains(e.key),
            chats: [for (final c in e.value) c.$1],
          ),
      ],
      providerOf: (chat) => byAccount.values
          .expand((l) => l)
          .firstWhere((p) => identical(p.$1, chat))
          .$2,
    );

    test('a running cloud turn registers; settling unregisters', () async {
      final chat = _Chat('d1', storedId: 's1', title: 'Plan trip');
      sync.sync(
        items({
          'dev': [(chat, 'host-stub')],
        }),
      );
      await sync.idle;
      expect(wire, [('chat:dev:s1', true, 'Hermes is working')]);
      expect(sync.hasActiveWork, isTrue);

      chat.running = false;
      sync.sync(
        items({
          'dev': [(chat, 'host-stub')],
        }),
      );
      await sync.idle;
      expect(wire.last, ('chat:dev:s1', false, null));
      expect(sync.hasActiveWork, isFalse);
    });

    test(
      'on-device model turns, unknown providers and remote accounts never hold the service',
      () async {
        sync.sync(
          items({
            'dev': [
              (_Chat('a'), 'ares-local'),
              (_Chat('b'), 'custom:ares-local'),
              (_Chat('c'), null),
            ],
            'remote': [(_Chat('r'), 'openrouter')],
          }),
        );
        await sync.idle;
        expect(wire, isEmpty);
        expect(sync.hasActiveWork, isFalse);
      },
    );

    test(
      'background switched off unregisters held work and registers nothing new',
      () async {
        final chat = _Chat('d1');
        sync.sync(
          items({
            'dev': [(chat, 'anthropic')],
          }),
        );
        await sync.idle;
        expect(wire.single.$2, isTrue);
        enabled = false;
        sync.sync(
          items({
            'dev': [(chat, 'anthropic')],
          }),
        );
        await sync.idle;
        expect(wire.last, ('chat:dev:d1', false, null));
        sync.sync(
          items({
            'dev': [(_Chat('d2'), 'anthropic')],
          }),
        );
        await sync.idle;
        expect(wire, hasLength(2));
      },
    );

    test('repeated syncs with the same work send nothing more', () async {
      final chat = _Chat('d1');
      for (var i = 0; i < 3; i++) {
        sync.sync(
          items({
            'dev': [(chat, 'openai')],
          }),
        );
      }
      await sync.idle;
      expect(wire, hasLength(1));
    });
  });

  group('(e) Settings: Local Hermes without the excluded phone UI', () {
    testWidgets('Local background controls remain and Phone use is absent', (
      tester,
    ) async {
      SharedPreferences.setMockInitialValues({});
      final manager = ConnectionManager(
        await SharedPreferences.getInstance(),
        credentialStore: _MemoryCredentials(),
        nativePushSupported: false,
      );
      final local = await manager.saveLocalDeviceConnection(
        port: 41234,
        sessionToken: 'device-session-token',
      );
      final ctrl = LocalRuntimeController(platform: _Platform());
      await ctrl.refresh();
      final gateway = _IdleGateway(local);
      addTearDown(gateway.dispose);
      await tester.pumpWidget(
        MaterialApp(
          localizationsDelegates: AppLocalizations.localizationsDelegates,
          supportedLocales: AppLocalizations.supportedLocales,
          theme: nextGenTheme(Brightness.dark, NextGenLook.instance),
          home: NgScope(
            connManager: manager,
            gateway: gateway,
            connections: [local],
            switchTo: (_) async {},
            addGateway: () async {},
            signOut: (_) async {},
            reload: () async {},
            signInAgain: () async {},
            localRuntime: ctrl,
            useLocalConnection: (_) async {},
            child: NgSettingsPage(
              initialCategory: SettingsCategory.connections,
              localBackground: LocalCloudBackgroundController(
                platform: _Background(),
                requestNotificationPermission: () async => true,
              ),
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();
      final background = find.byKey(
        const ValueKey('ng-settings-local-background'),
      );
      await tester.scrollUntilVisible(
        background,
        200,
        scrollable: find.byType(Scrollable).last,
      );
      expect(background, findsOneWidget);
      expect(find.byKey(const ValueKey('ng-settings-phone-use')), findsNothing);
    });
  });
}
