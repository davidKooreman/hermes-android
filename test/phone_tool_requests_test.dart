import 'dart:async';
import 'dart:convert';

import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:hermes_android/core/services/connection_manager.dart';
import 'package:hermes_android/core/services/phone_use_platform.dart';
import 'package:hermes_android/core/services/ws_client.dart';
import 'package:hermes_android/nextgen/data/chat_controller.dart';
import 'package:hermes_android/nextgen/data/nextgen_gateway.dart';
import 'package:hermes_android/nextgen/data/phone_tool_requests.dart';
import 'package:shared_preferences/shared_preferences.dart';

class _TestGateway extends NextGenGateway {
  _TestGateway()
    : super(
        SavedConnection(
          id: 'phone-test',
          label: 'Test',
          host: 'fixture.invalid',
          port: 9119,
          apiKey: 'k',
          desktopGatewayUrl: 'http://fixture.invalid:9119',
          singleLogin: true,
          signInMethod: 'none',
        ),
      );

  @override
  Future<Map<String, dynamic>> call(
    String method,
    Map<String, dynamic> params, {
    Duration timeout = const Duration(seconds: 30),
  }) async => {};

  @override
  Future<WsClient> connected({
    Duration timeout = const Duration(seconds: 20),
  }) async => throw StateError('not connected');
}

/// Native phone side stand-in: records executions, returns canned results.
class _FakePhone extends PhoneUsePlatform {
  _FakePhone(this.settings) : super(channel: const MethodChannel('test/phone'));

  PhoneUseSettings settings;
  bool supported = true;
  Set<String>? supportedCategoriesOverride;
  final executed = <String>[];
  Completer<void>? holdExecute;

  @override
  Future<PhoneUseStatus> status() async => supported
      ? PhoneUseStatus(
          supported: true,
          settings: settings,
          supportedCategories: supportedCategoriesOverride,
        )
      : PhoneUseStatus.unsupported;

  @override
  Future<Map<String, Object?>> execute(
    String wire,
    Map<String, Object?> args, {
    Duration timeout = const Duration(seconds: 20),
  }) async {
    executed.add('$wire ${jsonEncode(args)}');
    await holdExecute?.future;
    return {'ok': true, 'tool': wire};
  }
}

const _allOn = PhoneUseSettings(
  masterEnabled: true,
  enabled: {...PhoneCategoriesAll.all},
);

abstract final class PhoneCategoriesAll {
  static const all = {
    'screen_read',
    'screen_control',
    'apps',
    'calendar',
    'contacts',
    'messaging',
    'alarms',
    'location',
    'notifications',
    'clipboard',
  };
}

void main() {
  late _TestGateway gateway;
  late NgChatController owner;
  late NgChatController other;
  late _FakePhone phone;
  late List<Map<String, dynamic>> answers;

  setUpAll(() {
    // Card text comes from the generated localisations. The first touch of
    // that large class is JIT-compiled and can outlast the 300 ms approval
    // timeout below, so warm it once instead of loosening the timeout.
    PhoneToolRequestBroker.describe('tap', const {'element_id': 'e0'});
  });

  setUp(() async {
    TestWidgetsFlutterBinding.ensureInitialized();
    SharedPreferences.setMockInitialValues({'verbose_mode': false});
    gateway = _TestGateway();
    owner = NgChatController(gateway, sessionId: 'stored-own', title: 'Own')
      ..runtimeId = 'rt-own';
    other = NgChatController(gateway, sessionId: 'stored-other', title: 'Other')
      ..runtimeId = 'rt-other';
    phone = _FakePhone(_allOn);
    PhoneToolRequestBroker.instance = PhoneToolRequestBroker(
      platform: phone,
      observeLifecycle: false,
      approvalTimeout: const Duration(milliseconds: 300),
    );
    answers = [];
  });

  tearDown(() {
    PhoneToolRequestBroker.instance.dispose();
    owner.dispose();
    other.dispose();
    gateway.dispose();
  });

  GatewayServerRequest req(
    String tool, {
    String session = 'rt-own',
    String id = 'srq-1',
    Map<String, Object?> args = const {},
    String toolset = 'phone',
  }) => GatewayServerRequest.forTesting(
    id: id,
    method: 'client.tool',
    params: {
      'session_id': session,
      'toolset': toolset,
      'tool': tool,
      'args': {...args, '_timeout_ms': 8000},
    },
    respond: (r) {
      answers.add(Map.of(r));
      return true;
    },
  );

  Map<String, dynamic> value(int i) =>
      jsonDecode(answers[i]['value'] as String) as Map<String, dynamic>;

  Future<void> settle() async {
    for (var i = 0; i < 10; i++) {
      await Future<void>.delayed(Duration.zero);
    }
  }

  test('gateway accepts client.tool requests', () {
    expect(NextGenGateway.answerableMethods, contains('client.tool'));
  });

  test('a read tool runs at once for the owning chat only', () async {
    gateway.debugRequest(req('screen_read', args: {'max_elements': 40}));
    await settle();
    expect(phone.executed, ['screen_read {"max_elements":40}']);
    expect(answers, hasLength(1));
    expect(value(0)['ok'], isTrue);
    expect(gateway.openRequests, isEmpty);
    expect(owner.request, isNull, reason: 'reads never show a card');
    expect(other.request, isNull);
  });

  test('a request for a session no open chat owns is never executed', () async {
    gateway.debugRequest(req('screen_read', session: 'rt-nobody'));
    await settle();
    expect(phone.executed, isEmpty);
    expect(answers, isEmpty, reason: 'left to the server deadline');
  });

  test('state-changing tool asks; Allow once executes exactly once', () async {
    gateway.debugRequest(req('tap', args: {'element_id': 'e3'}));
    await settle();
    expect(phone.executed, isEmpty);
    final card = owner.request!;
    expect(card.kind, NgRequestKind.approval);
    expect(card.choices, ['once', 'deny']);
    expect(card.body, contains('Tap element e3'));
    expect(other.request, isNull);
    expect(owner.answerApproval('once', expected: card), isTrue);
    expect(owner.answerApproval('once', expected: card), isFalse);
    await settle();
    expect(phone.executed, ['tap {"element_id":"e3"}']);
    expect(answers, hasLength(1));
    expect(value(0)['ok'], isTrue);
    expect(owner.request, isNull);
    expect(gateway.openRequests, isEmpty);
  });

  test('Deny answers a refusal and never executes', () async {
    gateway.debugRequest(req('type', args: {'text': 'hello'}));
    await settle();
    expect(owner.answerApproval('deny'), isTrue);
    await settle();
    expect(phone.executed, isEmpty);
    expect(value(0)['error'], 'user_denied');
  });

  test('allow-without-asking category runs without a card', () async {
    phone.settings = _allOn.copyWith(allowWithoutAsking: {'alarms'});
    gateway.debugRequest(req('alarm', args: {'kind': 'show'}));
    await settle();
    expect(owner.request, isNull);
    expect(phone.executed, hasLength(1));
  });

  test('master or category off refuses without a card or execution', () async {
    phone.settings = const PhoneUseSettings();
    gateway.debugRequest(req('tap', args: {'x': 1, 'y': 2}));
    await settle();
    expect(value(0)['error'], 'phone_use_disabled');
    phone.settings = _allOn.copyWith(enabled: {'screen_read'});
    gateway.debugRequest(req('location', id: 'srq-2'));
    await settle();
    expect(value(1)['error'], 'category_disabled');
    expect(phone.executed, isEmpty);
    expect(owner.request, isNull);
  });

  test('unsupported device answers a refusal', () async {
    phone.supported = false;
    gateway.debugRequest(req('screen_read'));
    await settle();
    expect(value(0)['error'], 'phone_use_unsupported');
  });

  test(
    'on iOS an unsupported category like tap returns phone_unavailable without an approval card',
    () async {
      phone.supportedCategoriesOverride = PhoneCategories.iosSupportedSet;
      phone.settings = _allOn;
      gateway.debugRequest(req('tap', args: {'element_id': 'e3'}));
      await settle();
      expect(owner.request, isNull, reason: 'must not show an approval card');
      expect(phone.executed, isEmpty);
      expect(answers, hasLength(1));
      expect(value(0)['ok'], isFalse);
      expect(value(0)['error'], 'phone_unavailable');
      expect(value(0)['message'], isA<String>());
    },
  );

  test(
    'an unanswered approval times out into a refusal, never a hang',
    () async {
      gateway.debugRequest(req('open_app', args: {'app': 'Clock'}));
      await settle();
      expect(owner.request, isNotNull);
      await Future<void>.delayed(const Duration(milliseconds: 450));
      await settle();
      expect(value(0)['error'], 'approval_timeout');
      expect(owner.request, isNull);
      expect(phone.executed, isEmpty);
    },
  );

  test('a cancelled request cannot be approved afterwards', () async {
    gateway.debugRequest(req('tap', args: {'element_id': 'e1'}));
    await settle();
    final card = owner.request!;
    gateway.resolveRequest('srq-1'); // request.cancel from the server
    await settle();
    expect(owner.answerApproval('once', expected: card), isFalse);
    await settle();
    expect(phone.executed, isEmpty);
    expect(answers, isEmpty);
  });

  test('app backgrounded denies waiting approvals', () async {
    gateway.debugRequest(req('sms_draft', args: {'to': '555', 'body': 'hi'}));
    await settle();
    expect(owner.request, isNotNull);
    PhoneToolRequestBroker.instance.denyAllPending('backgrounded');
    await settle();
    expect(value(0)['error'], 'app_backgrounded');
    expect(owner.request, isNull);
    expect(phone.executed, isEmpty);
  });

  test('a disposed owner never starts an approved action late', () async {
    gateway.debugRequest(req('tap', args: {'element_id': 'e2'}));
    await settle();
    final id = owner.request!.request.id;
    owner.dispose();
    owner = NgChatController(gateway, sessionId: 'stored-own', title: 'Own');
    expect(
      await PhoneToolRequestBroker.instance.decide(id, allow: true),
      isFalse,
    );
    expect(phone.executed, isEmpty);
  });

  test('other toolsets and unknown tools are not executed', () async {
    gateway.debugRequest(req('screen_read', toolset: 'browser'));
    gateway.debugRequest(req('format_disk', id: 'srq-2'));
    await settle();
    expect(phone.executed, isEmpty);
    expect(answers, isEmpty);
    expect(gateway.openRequests, isEmpty);
  });

  test('approval wording names the action and the draft-only rule', () {
    expect(
      PhoneToolRequestBroker.describe('sms_draft', {'to': '555', 'body': 'x'}),
      contains('you still press Send'),
    );
    expect(
      PhoneToolRequestBroker.describe('type', {'text': 'hello world'}),
      'Type 11 characters: “hello world”',
    );
  });

  test('settings policy mirrors Kotlin (fail closed)', () {
    const off = PhoneUseSettings();
    expect(off.requiresApproval('tap'), isTrue);
    expect(off.requiresApproval('screen_read'), isFalse);
    expect(off.requiresApproval('nope'), isTrue);
    final parsed = PhoneUseSettings.fromMap({
      'master_enabled': 'true',
      'categories': {'screen_read': 1},
    });
    expect(parsed.masterEnabled, isFalse);
    expect(parsed.enabled, isEmpty);
    final round = PhoneUseSettings.fromMap(
      _allOn.copyWith(allowWithoutAsking: {'apps'}).toMap(),
    );
    expect(round.masterEnabled, isTrue);
    expect(round.allowWithoutAsking, {'apps'});
  });
}
