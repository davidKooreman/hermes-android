import 'dart:async';
import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:hermes_android/core/services/connection_manager.dart';
import 'package:hermes_android/nextgen/data/local_background_work.dart';
import 'package:hermes_android/nextgen/data/nextgen_gateway.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  test(
    'runtime reader uses the exact profile credential and strips labels',
    () async {
      final requests = <http.Request>[];
      final connection = SavedConnection(
        id: 'dev',
        label: 'This device',
        host: '127.0.0.1',
        port: 9119,
        apiKey: '',
        singleLogin: true,
        desktopGatewayUrl: 'http://127.0.0.1:9119',
        signInMethod: SavedConnection.localDeviceSignInMethod,
        deploymentToken: 'live-session-token',
        gatewayProfile: 'work',
      );
      final dashboard = DashboardClient.fromConnection(
        connection,
        httpClient: MockClient((request) async {
          requests.add(request);
          return http.Response(
            jsonEncode({
              'work': [
                {'id': 'cron:j1', 'kind': 'cron', 'label': 'private prompt'},
              ],
            }),
            200,
          );
        }),
      );
      final gateway = NextGenGateway(connection, dashboard: dashboard);
      addTearDown(gateway.dispose);
      final items = await readLocalHermesBackgroundWork(gateway);
      expect(items.single.id, 'cron:j1');
      expect(items.single.label, 'Hermes is working');
      expect(requests.single.url.path, '/api/local-runtime/background-work');
      expect(requests.single.url.queryParameters, {'profile': 'work'});
      expect(
        requests.single.headers['X-Hermes-Session-Token'],
        'live-session-token',
      );
    },
  );

  group('LocalBackgroundWorkSync autonomous aggregation', () {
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

    test(
      'cloud turns and server jobs aggregate without clearing each other',
      () async {
        const cloud = LocalBackgroundWorkItem(
          'chat:dev:s1',
          'Hermes is working',
        );
        const cron = LocalBackgroundWorkItem(
          'server:dev:cron:j1',
          'Hermes is working',
        );
        final owner = Object();
        sync.beginServerOwner(owner);
        sync.sync([cloud]);
        sync.updateServerWork(owner, [cron]);
        await sync.idle;
        expect(wire, [
          ('chat:dev:s1', true, 'Hermes is working'),
          ('server:dev:cron:j1', true, 'Hermes is working'),
        ]);

        sync.sync(const []);
        await sync.idle;
        expect(wire.last, ('chat:dev:s1', false, null));
        expect(sync.hasActiveWork, isTrue);

        sync.sync([cloud]);
        sync.updateServerWork(owner, const []);
        await sync.idle;
        expect(wire, contains(('server:dev:cron:j1', false, null)));
        expect(sync.hasActiveWork, isTrue);

        sync.sync(const []);
        await sync.idle;
        expect(sync.hasActiveWork, isFalse);
      },
    );

    test(
      'owner replacement and late old-owner observations cannot leak work',
      () async {
        final oldOwner = Object();
        final newOwner = Object();
        const oldJob = LocalBackgroundWorkItem(
          'server:old:cron:j1',
          'Hermes is working',
        );
        const newJob = LocalBackgroundWorkItem(
          'server:new:cron:j2',
          'Hermes is working',
        );
        sync.beginServerOwner(oldOwner);
        sync.updateServerWork(oldOwner, [oldJob]);
        await sync.idle;
        sync.beginServerOwner(newOwner);
        sync.updateServerWork(oldOwner, [oldJob]);
        sync.updateServerWork(newOwner, [newJob]);
        await sync.idle;
        expect(wire.map((call) => (call.$1, call.$2)), [
          ('server:old:cron:j1', true),
          ('server:old:cron:j1', false),
          ('server:new:cron:j2', true),
        ]);
        sync.endServerOwner(oldOwner);
        await sync.idle;
        expect(sync.hasActiveWork, isTrue);
        sync.endServerOwner(newOwner);
        await sync.idle;
        expect(sync.hasActiveWork, isFalse);
      },
    );

    test(
      'clear unregisters every source and failed native calls retry',
      () async {
        var failFirst = true;
        var attempts = 0;
        final retrying = LocalBackgroundWorkSync(
          setWork: (id, {required active, label}) async {
            attempts++;
            if (!active && failFirst) {
              failFirst = false;
              return false;
            }
            return true;
          },
          enabled: () => true,
        );
        final owner = Object();
        retrying.beginServerOwner(owner);
        retrying.sync([
          const LocalBackgroundWorkItem('chat:dev:s1', 'Hermes is working'),
        ]);
        retrying.updateServerWork(owner, [
          const LocalBackgroundWorkItem(
            'server:dev:cron:j1',
            'Hermes is working',
          ),
        ]);
        await retrying.idle;
        retrying.clear();
        await retrying.idle;
        expect(retrying.hasActiveWork, isFalse);
        expect(
          attempts,
          greaterThanOrEqualTo(5),
        ); // two additions, one refused removal, two removals
      },
    );

    test('background policy off still cleans held server jobs', () async {
      final owner = Object();
      sync.beginServerOwner(owner);
      sync.updateServerWork(owner, [
        const LocalBackgroundWorkItem(
          'server:dev:cron:j1',
          'Hermes is working',
        ),
      ]);
      await sync.idle;
      enabled = false;
      sync.updateServerWork(owner, [
        const LocalBackgroundWorkItem(
          'server:dev:cron:j1',
          'Hermes is working',
        ),
      ]);
      await sync.idle;
      expect(wire.last, ('server:dev:cron:j1', false, null));
      expect(sync.hasActiveWork, isFalse);
    });
  });

  group('LocalBackgroundWorkMonitor fencing', () {
    late LocalBackgroundWorkSync sync;
    late List<(String, bool)> wire;
    late List<LocalBackgroundWorkMonitor> monitors;

    setUp(() {
      wire = [];
      monitors = [];
      sync = LocalBackgroundWorkSync(
        setWork: (id, {required active, label}) async {
          wire.add((id, active));
          return true;
        },
        enabled: () => true,
      );
    });

    tearDown(() async {
      for (final monitor in monitors) {
        monitor.dispose();
      }
      await sync.idle;
    });

    LocalBackgroundWorkMonitor monitor() {
      final created = LocalBackgroundWorkMonitor(
        sync: sync,
        pollInterval: const Duration(days: 1),
      );
      monitors.add(created);
      return created;
    }

    test(
      'an active authoritative job registers and dispose unregisters it',
      () async {
        final owner = Object();
        final socket = Object();
        final poller = monitor();
        poller.bind(
          LocalBackgroundWorkBinding(
            owner: owner,
            scope: 'dev:default',
            socket: () => socket,
            isValid: () => true,
            read: () async => [
              const LocalBackgroundWorkItem('cron:j1', 'Hermes is working'),
            ],
          ),
        );
        await poller.refresh();
        await sync.idle;
        expect(wire, [('server:dev:default:cron:j1', true)]);
        poller.dispose();
        await sync.idle;
        expect(wire.last, ('server:dev:default:cron:j1', false));
        expect(sync.hasActiveWork, isFalse);
      },
    );

    test('a response from a replaced socket is discarded', () async {
      final owner = Object();
      var socket = Object();
      final firstRead = Completer<List<LocalBackgroundWorkItem>>();
      var reads = 0;
      final poller = monitor();
      poller.bind(
        LocalBackgroundWorkBinding(
          owner: owner,
          scope: 'dev:default',
          socket: () => socket,
          isValid: () => true,
          read: () {
            reads++;
            if (reads == 1) return firstRead.future;
            return Future.value([
              const LocalBackgroundWorkItem('cron:new', 'Hermes is working'),
            ]);
          },
        ),
      );
      final pending = poller.refresh();
      socket = Object();
      firstRead.complete([
        const LocalBackgroundWorkItem('cron:old', 'Hermes is working'),
      ]);
      await pending;
      await sync.idle;
      expect(wire, isEmpty);
      await poller.refresh();
      await sync.idle;
      expect(wire, [('server:dev:default:cron:new', true)]);
    });

    test('account replacement fences an in-flight old account read', () async {
      final oldRead = Completer<List<LocalBackgroundWorkItem>>();
      final oldOwner = Object();
      final newOwner = Object();
      final oldSocket = Object();
      final newSocket = Object();
      final poller = monitor();
      poller.bind(
        LocalBackgroundWorkBinding(
          owner: oldOwner,
          scope: 'old',
          socket: () => oldSocket,
          isValid: () => true,
          read: () => oldRead.future,
        ),
      );
      final pending = poller.refresh();
      poller.bind(
        LocalBackgroundWorkBinding(
          owner: newOwner,
          scope: 'new',
          socket: () => newSocket,
          isValid: () => true,
          read: () async => [
            const LocalBackgroundWorkItem('cron:new', 'Hermes is working'),
          ],
        ),
      );
      oldRead.complete([
        const LocalBackgroundWorkItem('cron:old', 'Hermes is working'),
      ]);
      await pending;
      await poller.refresh();
      await sync.idle;
      expect(wire.where((call) => call.$2), [('server:new:cron:new', true)]);
      expect(wire.any((call) => call.$1.contains('cron:old')), isFalse);
    });

    test(
      'account bind clears old work before the replacement read settles',
      () async {
        final oldOwner = Object();
        final newOwner = Object();
        final oldSocket = Object();
        final newSocket = Object();
        final newRead = Completer<List<LocalBackgroundWorkItem>>();
        final poller = monitor();
        poller.bind(
          LocalBackgroundWorkBinding(
            owner: oldOwner,
            scope: 'old',
            socket: () => oldSocket,
            isValid: () => true,
            read: () async => [
              const LocalBackgroundWorkItem('cron:old', 'Hermes is working'),
            ],
          ),
        );
        await poller.refresh();
        await sync.idle;
        expect(wire, [('server:old:cron:old', true)]);

        poller.bind(
          LocalBackgroundWorkBinding(
            owner: newOwner,
            scope: 'new',
            socket: () => newSocket,
            isValid: () => true,
            read: () => newRead.future,
          ),
        );
        final replacement = poller.refresh();
        await sync.idle;
        expect(wire.last, ('server:old:cron:old', false));
        expect(sync.hasActiveWork, isFalse);
        newRead.complete(const []);
        await replacement;
      },
    );

    test(
      'probe failure clears only autonomous work and cannot pin the FGS',
      () async {
        final owner = Object();
        final socket = Object();
        var fail = false;
        final poller = monitor();
        poller.bind(
          LocalBackgroundWorkBinding(
            owner: owner,
            scope: 'dev',
            socket: () => socket,
            isValid: () => true,
            read: () async {
              if (fail) throw StateError('offline');
              return [
                const LocalBackgroundWorkItem('cron:j1', 'Hermes is working'),
              ];
            },
          ),
        );
        await poller.refresh();
        await sync.idle;
        sync.sync([
          const LocalBackgroundWorkItem('chat:dev:s1', 'Hermes is working'),
        ]);
        fail = true;
        await poller.refresh();
        await sync.idle;
        expect(wire, [
          ('server:dev:cron:j1', true),
          ('chat:dev:s1', true),
          ('server:dev:cron:j1', false),
        ]);
        expect(sync.hasActiveWork, isTrue);
      },
    );
  });
}
