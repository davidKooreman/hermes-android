import 'dart:convert';

import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:hermes_android/core/services/connection_manager.dart';
import 'package:hermes_android/core/services/connector_push.dart';
import 'package:http/http.dart' as http;

const _installId =
    '0123456789abcdef0123456789abcdef0123456789abcdef0123456789abcdef';

/// Scripted dashboard: the relay plugin and the connector plugin.
class _Dashboard extends DashboardClient {
  _Dashboard({this.relayRunning = true})
    : super(host: 'example.test', useHttps: true, proxied: true);
  final bool relayRunning;
  final calls = <String>[];
  final bodies = <String, Object?>{};

  @override
  Future<http.Response> apiRequest(
    String method,
    String endpoint, {
    Object? body,
    Map<String, String>? queryParameters,
    Duration timeout = const Duration(seconds: 30),
    bool retried = false,
    bool Function()? maySend,
  }) async {
    calls.add('$method $endpoint');
    bodies['$method $endpoint'] = body;
    Object? reply;
    if (endpoint == 'plugins/ares-push-relay/status') {
      reply = {
        'relay_url': 'http://127.0.0.1:8651',
        'relay_running': relayRunning,
        'vapid_public_key': 'BVAPID',
        'devices': 0,
      };
    } else if (endpoint == 'plugins/hermes-mobile-app-connector/pair') {
      reply = {
        'install_key': 'secret-install-key',
        'install_id': _installId,
        'preview_key': base64Encode(List.filled(32, 7)),
        'relay_url': 'http://127.0.0.1:8651',
        'notifications_ready': true,
      };
    } else if (endpoint.startsWith('plugins/ares-push-relay/devices/')) {
      reply = {'status': method == 'PUT' ? 'registered' : 'removed'};
    } else {
      return http.Response('', 404);
    }
    return http.Response(jsonEncode(reply), 200);
  }
}

/// Native side: the endpoint only appears after a couple of status polls,
/// as it does when the distributor answers asynchronously.
class _Native {
  final calls = <MethodCall>[];
  int statusPolls = 0;
  bool registered = false;
  String? installId;

  Future<Object?> handle(MethodCall call) async {
    calls.add(call);
    switch (call.method) {
      case 'register':
        registered = true;
        return _status();
      case 'status':
        statusPolls++;
        return _status();
      case 'setPairing':
        installId = (call.arguments as Map)['installId'] as String;
        return _status();
      case 'unpair':
        installId = null;
        registered = false;
        return _status();
      case 'takeTap':
        return null;
    }
    return null;
  }

  Map<String, Object?> _status() {
    final ready = registered && statusPolls >= 3;
    return {
      'deviceId': 'ares-test-device-1',
      'registering': registered && !ready,
      if (ready) 'endpoint': 'https://up.example/ep',
      if (ready) 'p256dh': 'P256DH',
      if (ready) 'auth': 'AUTH',
      'installId': installId,
      'connectionId': installId == null ? null : 'conn-1',
      'paired': ready && installId != null,
      'received': 0,
      'shown': 0,
    };
  }
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  late _Native native;

  setUp(() {
    native = _Native();
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(
          const MethodChannel(ConnectorPush.channelName),
          native.handle,
        );
  });
  tearDown(() {
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(
          const MethodChannel(ConnectorPush.channelName),
          null,
        );
  });

  test('pairs in order: relay keys, endpoint, connector pair, keys, relay '
      'registration', () async {
    final dash = _Dashboard();
    final push = ConnectorPush.forTest();
    final state = await push.pair(
      dashboard: dash,
      connectionId: 'conn-1',
      profile: 'work',
    );

    expect(dash.calls, [
      'GET plugins/ares-push-relay/status',
      'POST plugins/hermes-mobile-app-connector/pair',
      'PUT plugins/ares-push-relay/devices/ares-test-device-1',
    ]);
    // The UnifiedPush registration used the relay's VAPID key.
    final register = native.calls.firstWhere((c) => c.method == 'register');
    expect((register.arguments as Map)['vapid'], 'BVAPID');
    // The connector was told to deliver to the loopback relay.
    expect(dash.bodies['POST plugins/hermes-mobile-app-connector/pair'], {
      'relay_url': 'http://127.0.0.1:8651',
    });
    // Only the preview key and install id go native; never the install key.
    final pairing = native.calls.firstWhere((c) => c.method == 'setPairing');
    final args = pairing.arguments as Map;
    expect(args['installId'], _installId);
    expect(args['connectionId'], 'conn-1');
    expect(args.containsKey('installKey'), isFalse);
    // The relay learns where to push, keyed by install id (not the key).
    expect(
      dash.bodies['PUT plugins/ares-push-relay/devices/ares-test-device-1'],
      {
        'install_id': _installId,
        'endpoint': 'https://up.example/ep',
        'p256dh': 'P256DH',
        'auth': 'AUTH',
        'name': 'Ares',
      },
    );
    expect(state.paired, isTrue);
    expect(state.deliversRepliesFor('conn-1'), isTrue);
    expect(state.deliversRepliesFor('other'), isFalse);
  });

  test('refuses to pair while the relay service is down', () async {
    final dash = _Dashboard(relayRunning: false);
    final push = ConnectorPush.forTest();
    await expectLater(
      push.pair(dashboard: dash, connectionId: 'conn-1'),
      throwsA(isA<ConnectorPairingException>()),
    );
    expect(native.calls.where((c) => c.method == 'register'), isEmpty);
    expect(dash.calls, ['GET plugins/ares-push-relay/status']);
  });

  test('unpair removes the relay registration and native keys', () async {
    final dash = _Dashboard();
    final push = ConnectorPush.forTest();
    await push.pair(dashboard: dash, connectionId: 'conn-1');
    final state = await push.unpair(dashboard: dash);
    expect(
      dash.calls.last,
      'DELETE plugins/ares-push-relay/devices/ares-test-device-1',
    );
    expect(native.calls.last.method, 'status');
    expect(state.deliversRepliesFor('conn-1'), isFalse);
  });
}
