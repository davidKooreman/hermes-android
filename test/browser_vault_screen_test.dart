// Browser Vault controls: every change surfaces its failure, a repeated tap
// cannot send a duplicate request, and Lock never asks for a password.
import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:hermes_android/core/capabilities/capability_admin.dart';
import 'package:hermes_android/core/capabilities/capability_pages.dart';
import 'package:hermes_android/core/services/ws_client.dart';

class _Vault {
  _Vault({this.unlocked = false});

  bool unlocked;
  bool enabled = true;
  final calls = <(String, Map<String, dynamic>)>[];

  /// Methods that answer with a JSON-RPC error.
  final failing = <String>{};

  /// Methods held until the completer finishes.
  final held = <String, Completer<void>>{};

  int count(String method) => calls.where((c) => c.$1 == method).length;

  late final admin = CapabilityAdmin(
    rest: (method, path, {query, body, timeout}) async =>
        throw StateError('no REST in this test'),
    rpc: (method, params) async {
      calls.add((method, params));
      final hold = held[method];
      if (hold != null) await hold.future;
      if (failing.contains(method)) {
        throw JsonRpcError(
          method,
          'vault backend refused ${params['password'] ?? 'it'}',
          code: -32000,
        );
      }
      switch (method) {
        case 'vault.list':
          return {
            'items': [
              {
                'id': 'item-1',
                'kind': 'login',
                'label': 'Fixture login',
                'origin': 'https://example.com',
                'backend': 'local',
              },
            ],
          };
        case 'vault.sources':
          return {
            'sources': [
              {
                'name': 'pm',
                'display_name': 'Fixture manager',
                'enabled': enabled,
                'installed': true,
                'needs_unlock': true,
                'unlocked': unlocked,
              },
            ],
          };
        case 'vault.source.set':
          enabled = params['enabled'] == true;
          return {'ok': true};
        case 'vault.lock':
          unlocked = false;
          return {'ok': true};
        case 'vault.unlock':
          unlocked = true;
          return {'ok': true};
        default:
          return {'ok': true};
      }
    },
  );
}

Future<void> _show(WidgetTester tester, _Vault vault) async {
  tester.view.physicalSize = const Size(900, 2000);
  tester.view.devicePixelRatio = 1;
  addTearDown(tester.view.reset);
  await tester.pumpWidget(
    MaterialApp(home: BrowserVaultScreen(admin: vault.admin)),
  );
  await tester.pumpAndSettle();
}

String _error(WidgetTester tester) =>
    tester.widget<Text>(find.byKey(const Key('vault-error'))).data!;

void main() {
  testWidgets('a failed remove shows the error and reloads the list', (
    tester,
  ) async {
    final vault = _Vault()..failing.add('vault.remove');
    await _show(tester, vault);
    expect(vault.count('vault.list'), 1);
    await tester.tap(find.byKey(const Key('vault-remove-item-1')));
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const Key('confirm-vault-remove')));
    await tester.pumpAndSettle();
    expect(vault.count('vault.remove'), 1);
    expect(_error(tester), contains('vault backend refused'));
    expect(vault.count('vault.list'), 2);
    expect(
      tester
          .widget<IconButton>(find.byKey(const Key('vault-remove-item-1')))
          .onPressed,
      isNotNull,
    );
  });

  testWidgets('a cancelled remove sends nothing', (tester) async {
    final vault = _Vault();
    await _show(tester, vault);
    await tester.tap(find.byKey(const Key('vault-remove-item-1')));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Cancel'));
    await tester.pumpAndSettle();
    expect(vault.count('vault.remove'), 0);
    expect(vault.count('vault.list'), 1);
  });

  testWidgets('a remove in flight disables every vault control', (
    tester,
  ) async {
    final vault = _Vault();
    final release = vault.held['vault.remove'] = Completer<void>();
    await _show(tester, vault);
    await tester.tap(find.byKey(const Key('vault-remove-item-1')));
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const Key('confirm-vault-remove')));
    await tester.pump();
    expect(vault.count('vault.remove'), 1);
    expect(
      tester
          .widget<IconButton>(find.byKey(const Key('vault-remove-item-1')))
          .onPressed,
      isNull,
    );
    expect(
      tester
          .widget<SwitchListTile>(find.byKey(const Key('vault-source-pm')))
          .onChanged,
      isNull,
    );
    expect(
      tester
          .widget<TextButton>(find.byKey(const Key('vault-unlock-pm')))
          .onPressed,
      isNull,
    );
    expect(
      tester.widget<TextButton>(find.byKey(const Key('vault-save'))).onPressed,
      isNull,
    );
    await tester.tap(find.byKey(const Key('vault-remove-item-1')));
    await tester.tap(find.byKey(const Key('vault-source-pm')));
    // Let the first confirmation finish closing; no second one opens.
    await tester.pump(const Duration(milliseconds: 500));
    expect(find.byKey(const Key('confirm-vault-remove')), findsNothing);
    release.complete();
    await tester.pumpAndSettle();
    expect(vault.count('vault.remove'), 1);
    expect(vault.count('vault.source.set'), 0);
    expect(find.byKey(const Key('vault-error')), findsNothing);
  });

  testWidgets('a failed source toggle shows the error', (tester) async {
    final vault = _Vault()..failing.add('vault.source.set');
    await _show(tester, vault);
    await tester.tap(find.byKey(const Key('vault-source-pm')));
    await tester.pumpAndSettle();
    expect(vault.count('vault.source.set'), 1);
    expect(_error(tester), contains('vault backend refused'));
    expect(
      tester
          .widget<SwitchListTile>(find.byKey(const Key('vault-source-pm')))
          .value,
      isTrue,
      reason: 'the reloaded inventory still reports the source enabled',
    );
  });

  testWidgets('a failed unlock shows the error without the password', (
    tester,
  ) async {
    final vault = _Vault()..failing.add('vault.unlock');
    await _show(tester, vault);
    await tester.tap(find.byKey(const Key('vault-unlock-pm')));
    await tester.pumpAndSettle();
    expect(find.text('Unlock Fixture manager'), findsOneWidget);
    await tester.enterText(
      find.byKey(const Key('vault-master')),
      'fixture-master',
    );
    await tester.tap(find.byKey(const Key('confirm-unlock')));
    await tester.pumpAndSettle();
    final unlock = vault.calls.singleWhere((c) => c.$1 == 'vault.unlock');
    expect(unlock.$2['password'], 'fixture-master');
    expect(_error(tester), contains('vault backend refused'));
    expect(_error(tester), isNot(contains('fixture-master')));
    expect(find.byKey(const Key('vault-unlock-pm')), findsOneWidget);
  });

  testWidgets('an unlock with an empty password is refused locally', (
    tester,
  ) async {
    final vault = _Vault();
    await _show(tester, vault);
    await tester.tap(find.byKey(const Key('vault-unlock-pm')));
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const Key('confirm-unlock')));
    await tester.pumpAndSettle();
    expect(vault.count('vault.unlock'), 0);
    expect(find.byKey(const Key('vault-error')), findsOneWidget);
  });

  testWidgets('Lock on an unlocked source asks no password and locks', (
    tester,
  ) async {
    final vault = _Vault(unlocked: true);
    await _show(tester, vault);
    expect(find.byKey(const Key('vault-unlock-pm')), findsNothing);
    await tester.tap(find.byKey(const Key('vault-lock-pm')));
    await tester.pumpAndSettle();
    expect(find.text('Lock Fixture manager?'), findsOneWidget);
    expect(find.byKey(const Key('vault-master')), findsNothing);
    expect(find.text('Unlock Fixture manager'), findsNothing);
    await tester.tap(find.byKey(const Key('confirm-lock')));
    await tester.pumpAndSettle();
    expect(vault.count('vault.lock'), 1);
    expect(vault.count('vault.unlock'), 0);
    expect(find.byKey(const Key('vault-unlock-pm')), findsOneWidget);
    expect(find.byKey(const Key('vault-error')), findsNothing);
  });

  testWidgets('a failed lock shows the error', (tester) async {
    final vault = _Vault(unlocked: true)..failing.add('vault.lock');
    await _show(tester, vault);
    await tester.tap(find.byKey(const Key('vault-lock-pm')));
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const Key('confirm-lock')));
    await tester.pumpAndSettle();
    expect(vault.count('vault.lock'), 1);
    expect(_error(tester), contains('vault backend refused'));
    expect(find.byKey(const Key('vault-lock-pm')), findsOneWidget);
  });
}
