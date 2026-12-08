import 'dart:convert';
import 'dart:io';

import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:hermes_android/core/services/phone_use_platform.dart';
import 'package:hermes_android/core/services/ws_client.dart';

class _Phone extends PhoneUsePlatform {
  _Phone(this.declare) : super(channel: const MethodChannel('test/phone'));
  final bool declare;
  @override
  Future<bool> shouldDeclare() async => declare;
}

class _IosPhone extends PhoneUsePlatform {
  _IosPhone(this.masterEnabled)
    : super(channel: const MethodChannel('test/phone-ios'));
  final bool masterEnabled;

  @override
  Set<String> get supportedCategories => PhoneCategories.iosSupportedSet;

  @override
  Future<PhoneUseStatus> status() async =>
      PhoneUseStatus.fromMap(<String, Object?>{
        'supported': true,
        'supported_categories': const [
          'apps',
          'calendar',
          'contacts',
          'messaging',
          'location',
          'clipboard',
        ],
        'settings': <String, Object?>{'master_enabled': masterEnabled},
      }, fallbackCategories: supportedCategories);
}

/// Real loopback WebSocket peer + real WsClient: what does Ares put on the wire?
Future<List<Map<String, dynamic>>> _capabilityCalls({
  required bool backendSupports,
  required bool phoneOn,
  PhoneUsePlatform? platform,
}) async {
  final saved = PhoneUsePlatform.instance;
  PhoneUsePlatform.instance = platform ?? _Phone(phoneOn);
  final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
  final calls = <Map<String, dynamic>>[];
  final sockets = <WebSocket>[];
  final sub = server.transform(WebSocketTransformer()).listen((socket) {
    sockets.add(socket);
    socket.add(
      jsonEncode({
        'jsonrpc': '2.0',
        'method': 'event',
        'params': {'type': 'gateway.ready', 'payload': <String, dynamic>{}},
      }),
    );
    socket.listen((raw) {
      final frame = jsonDecode(raw as String) as Map<String, dynamic>;
      if (frame['method'] != 'client.capabilities') return;
      final params = Map<String, dynamic>.from(frame['params'] as Map);
      calls.add(params);
      final unknownKey =
          !backendSupports && params.containsKey('client_toolsets');
      socket.add(
        jsonEncode({
          'jsonrpc': '2.0',
          'id': frame['id'],
          if (unknownKey)
            'error': {
              'code': 4000,
              'message': 'client_toolsets: Extra inputs are not permitted',
            }
          else
            'result': {
              'server_requests': ['client.tool'],
              'client_activity': false,
              if (backendSupports) 'client_toolsets': true,
            },
        }),
      );
    });
  });
  final client = WsClient('http://127.0.0.1:${server.port}')
    ..onServerRequest = (_) => false;
  try {
    await client.connect();
    await Future<void>.delayed(const Duration(milliseconds: 300));
    return calls;
  } finally {
    client.close();
    for (final s in sockets) {
      await s.close();
    }
    await sub.cancel();
    await server.close(force: true);
    PhoneUsePlatform.instance = saved;
  }
}

void main() {
  test(
    'declares phone in its own call when backend supports it and phone use is on',
    () async {
      final calls = await _capabilityCalls(
        backendSupports: true,
        phoneOn: true,
      );
      expect(calls.first, {
        'server_requests': true,
      }, reason: 'never mixed into the first call');
      expect(calls, hasLength(2));
      expect(calls[1], {
        'client_toolsets': ['phone'],
      });
    },
  );

  test(
    'no declaration to a backend without client toolsets (older Hermes)',
    () async {
      final calls = await _capabilityCalls(
        backendSupports: false,
        phoneOn: true,
      );
      expect(calls, [
        {'server_requests': true},
      ]);
    },
  );

  test('no declaration while phone use is off or unsupported', () async {
    final calls = await _capabilityCalls(backendSupports: true, phoneOn: false);
    expect(calls, [
      {'server_requests': true},
    ]);
  });

  test(
    'declares phone on iOS when supported subset and master switch are on',
    () async {
      final callsOn = await _capabilityCalls(
        backendSupports: true,
        phoneOn: true,
        platform: _IosPhone(true),
      );
      expect(callsOn, [
        {'server_requests': true},
        {
          'client_toolsets': ['phone'],
        },
      ]);

      final callsOff = await _capabilityCalls(
        backendSupports: true,
        phoneOn: false,
        platform: _IosPhone(false),
      );
      expect(callsOff, [
        {'server_requests': true},
      ]);
    },
  );
}
