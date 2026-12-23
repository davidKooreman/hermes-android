// Disposable controller/ledger binding fixtures, NOT native deployment proof.
import 'dart:convert';
import 'package:crypto/crypto.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:hermes_android/core/services/managed_server_installer.dart';
import 'package:hermes_android/core/services/server_maintenance.dart';
import 'package:hermes_android/core/services/server_maintenance_release.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'maintenance_fixture.dart';

const target = ManagedServerHost(
  'fixture.example',
  22,
  'fixture',
  'SHA256:AAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAA',
);
const scope = 'successor-fixture';
final ledgerKey = 'ares_maintenance_v1:${sha256.convert(utf8.encode(scope))}';
final runner = utf8.encode('# disposable test double');

class SuccessorChannel implements MaintenanceChannel {
  SuccessorChannel(this.overlay);
  final bool overlay;
  String get source =>
      overlay ? maintenanceOverlaySource : maintenancePriorSource;
  String get payload =>
      overlay ? maintenanceOverlayPayloadSha256 : maintenancePriorPayloadSha256;
  String priorAction = '46b6d44f-fc74-49ae-b6c2-a9381aa009be';
  String? frozenPriorAction;
  String digest = 'a' * 64;
  bool loseReply = false;
  bool voice = false;
  String state = 'staged';
  final calls = <MaintenanceOperation>[];
  Future<void> Function()? beforeInspect;
  Map<String, dynamic> proof() => {
    ...maintenanceProof(binding: digest),
    'file_baseline_source': source,
    'prior_source': source,
    'prior_payload': payload,
    'prior_action': priorAction,
  };
  @override
  Future<String> execute(
    MaintenanceOperation op,
    String action,
    List<int> bytes,
    void Function() check, {
    String? expectedBindingDigest,
  }) async {
    check();
    calls.add(op);
    if (op == MaintenanceOperation.inspect) {
      await beforeInspect?.call();
      check();
      return jsonEncode({
        'action': action,
        ...maintenanceInspection(),
        ...proof(),
        if (voice) ...{
          'voice_cooperation': 'available',
          'voice_eligible': true,
          'voice_running': true,
          'voice_idle': true,
        },
      });
    }
    if (expectedBindingDigest != null) expect(expectedBindingDigest, digest);
    final prefs = await SharedPreferences.getInstance();
    final ledger =
        jsonDecode(prefs.getString(ledgerKey)!) as Map<String, dynamic>;
    frozenPriorAction ??= priorAction;
    if (expectedBindingDigest != null) {
      expect(ledger['base'], source);
      expect(ledger['selection'], {
        'source': source,
        'payload': payload,
        'priorAction': frozenPriorAction,
        'bindingDigest': digest,
      });
    }
    if (loseReply) {
      loseReply = false;
      throw StateError('lost_reply');
    }
    return jsonEncode({
      'schema': 1,
      'action': action,
      'source': maintenanceSource,
      'payload': maintenancePayloadSha256,
      ...proof(),
      'state': state,
      'pid': 12345,
      'active_source':
          ['rolled_back_running', 'cancelled_voice_restored'].contains(state)
          ? source
          : maintenanceSource,
      'revision': state == 'terminal_verified' ? 'old' : 'new',
      if (voice)
        'voice': {
          'profile': 'voice',
          'was_running': true,
          'state': state == 'staged' ? 'paused' : 'restored',
          'restored_pid': 12346,
          'restored_birth': 123,
          'restored_uid': 501,
          'restored_source': source,
        },
    });
  }

  @override
  void close() {}
}

ServerMaintenanceController controller(SuccessorChannel channel) =>
    ServerMaintenanceController.testing(
      scope: scope,
      gatewayHost: target.host,
      isCurrent: () => true,
      verifyRuntime: (_, _) async => true,
      connect: (_, _, check) async {
        check();
        return channel;
      },
      bytes: () async => runner,
      digest: sha256.convert(runner).toString(),
    );
Future<MaintenanceReceipt> run(
  ServerMaintenanceController c,
  MaintenanceOperation op, {
  MaintenanceReceipt? inspection,
  bool voice = false,
}) => c.run(
  operation: op,
  host: target,
  password: 'fixture-only',
  consent: true,
  voiceConsent: voice,
  verifiedInspection: inspection,
);

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  setUp(() => SharedPreferences.setMockInitialValues({}));
  for (final overlay in [false, true]) {
    test(
      'route $overlay freezes before mutation, survives lost reply/reopen and rollback/renew',
      () async {
        final channel = SuccessorChannel(overlay);
        final c = controller(channel);
        channel.beforeInspect = () async {
          expect(
            (await SharedPreferences.getInstance()).containsKey(ledgerKey),
            false,
          );
        };
        channel.loseReply = true;
        expect(
          (await run(c, MaintenanceOperation.stage)).state,
          MaintenanceState.unknown,
        );
        final pending = (await c.readPendingAction())!;
        expect(pending.base, channel.source);
        expect(pending.selection!.priorAction, channel.priorAction);
        expect(pending.toLocalReceipt().selection!.payload, channel.payload);
        c.close();
        final reopened = controller(channel);
        expect(
          (await run(reopened, MaintenanceOperation.receipt)).state,
          MaintenanceState.staged,
        );
        channel.state = 'applied_awaiting_activation';
        await run(reopened, MaintenanceOperation.apply);
        channel.state = 'rolled_back_stopped';
        await run(reopened, MaintenanceOperation.rollback);
        channel.state = 'rolled_back_running';
        expect(
          (await run(reopened, MaintenanceOperation.activateRollback)).state,
          MaintenanceState.rolledBackRunning,
        );
        channel.state = 'terminal_verified';
        expect(
          (await run(reopened, MaintenanceOperation.renew)).state,
          MaintenanceState.newActionReady,
        );
        expect(await reopened.readPendingAction(), isNull);
        expect(
          channel.calls
              .where((op) => op == MaintenanceOperation.inspect)
              .length,
          1,
        );
        reopened.close();
      },
    );
    test('route $overlay Voice binding is captured and preserved', () async {
      final channel = SuccessorChannel(overlay)..voice = true;
      final c = controller(channel);
      final inspection = await run(c, MaintenanceOperation.inspect);
      expect(inspection.selection!.source, channel.source);
      expect(
        (await run(
          c,
          MaintenanceOperation.stageWithVoice,
          inspection: inspection,
          voice: true,
        )).state,
        MaintenanceState.staged,
      );
      expect(
        (await c.readPendingAction())!.selection!.matches(
          inspection.selection!,
        ),
        true,
      );
      channel.state = 'cancelled_voice_restored';
      // Returning to the original Core is a separate explicit Voice restoration.
      final restored = await run(c, MaintenanceOperation.restoreVoice);
      expect(restored.voiceState, MaintenanceVoiceState.restored);
      c.close();
    });
    test(
      'route $overlay changed receipt tip cannot rebind pending action',
      () async {
        final channel = SuccessorChannel(overlay);
        final c = controller(channel);
        await run(c, MaintenanceOperation.stage);
        channel.priorAction = '56b6d44f-fc74-49ae-b6c2-a9381aa009be';
        await expectLater(
          run(c, MaintenanceOperation.receipt),
          throwsFormatException,
        );
        expect(
          (await c.readPendingAction())!.selection!.priorAction,
          '46b6d44f-fc74-49ae-b6c2-a9381aa009be',
        );
        c.close();
      },
    );
  }
  test(
    'unknown digest/source pairs and missing proof never admit stage',
    () async {
      expect(
        MaintenanceSelection.fromJson({
          'source': 'e' * 40,
          'payload': 'a' * 64,
          'priorAction': '46b6d44f-fc74-49ae-b6c2-a9381aa009be',
          'bindingDigest': 'b' * 64,
        }),
        isNull,
      );
      final channel = SuccessorChannel(true)..priorAction = 'not-an-action';
      final c = controller(channel);
      await expectLater(run(c, MaintenanceOperation.stage), throwsStateError);
      expect(channel.calls, [MaintenanceOperation.inspect]);
      expect(await c.readPendingAction(), isNull);
      c.close();
    },
  );
  test(
    'legacy missing base retains 564 and never silently selects 3a0',
    () async {
      final prefs = await SharedPreferences.getInstance();
      await prefs.setString(
        ledgerKey,
        jsonEncode({
          'identity': target.identity,
          'action': '66b6d44f-fc74-49ae-b6c2-a9381aa009be',
          'source': maintenanceSource,
          'payload': maintenancePayloadSha256,
          'state': 'staged',
          'operation': 'stage',
          'uncertain': false,
        }),
      );
      final channel = SuccessorChannel(true)..state = 'rolled_back_running';
      final c = controller(channel);
      expect((await c.readPendingAction())!.base, maintenancePriorSource);
      expect((await c.readPendingAction())!.selection, isNull);
      // Legacy intent has no successor authority; a later 3a0 rollback is rejected.
      await expectLater(
        run(c, MaintenanceOperation.receipt),
        throwsFormatException,
      );
      expect((await c.readPendingAction())!.base, maintenancePriorSource);
      c.close();
    },
  );
  test('binding digest and prior action must agree with canonical binding', () {
    final binding = <String, dynamic>{
      'source': maintenanceSource,
      'payload': maintenancePayloadSha256,
      'checkout_base': maintenanceCheckoutBase,
      'file_baseline_source': maintenanceOverlaySource,
      'prior_source': maintenanceOverlaySource,
      'prior_payload': maintenanceOverlayPayloadSha256,
      'prior_action': '46b6d44f-fc74-49ae-b6c2-a9381aa009be',
    };
    final data = <String, dynamic>{
      'source': maintenanceSource,
      'payload': maintenancePayloadSha256,
      'checkout_base': maintenanceCheckoutBase,
      'file_baseline_source': maintenanceOverlaySource,
      'prior_source': maintenanceOverlaySource,
      'prior_payload': maintenanceOverlayPayloadSha256,
      'prior_action': binding['prior_action'],
      'binding': binding,
    };
    expect(MaintenanceSelection.fromReceipt(data), isNotNull);
    data['binding_digest'] = '0' * 64;
    expect(MaintenanceSelection.fromReceipt(data), isNull);
    data.remove('binding_digest');
    data['prior_action'] = '56b6d44f-fc74-49ae-b6c2-a9381aa009be';
    expect(MaintenanceSelection.fromReceipt(data), isNull);
  });
}
