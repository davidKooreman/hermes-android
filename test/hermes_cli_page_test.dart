import 'dart:convert';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:hermes_android/core/services/device_terminal.dart';
import 'package:hermes_android/l10n/app_localizations.dart';
import 'package:hermes_android/nextgen/data/nextgen_gateway.dart';
import 'package:hermes_android/nextgen/ui/cli_page.dart';
import 'package:xterm/xterm.dart';

import 'support/host_terminal_fixture.dart';

/// Real loopback IO completes outside the fake clock: let it run, then pump.
Future<void> _settle(WidgetTester tester, bool Function() done) async {
  for (var i = 0; i < 400; i++) {
    if (done()) {
      await tester.pump();
      return;
    }
    await tester.runAsync(
      () => Future<void>.delayed(const Duration(milliseconds: 10)),
    );
    await tester.pump(const Duration(milliseconds: 10));
  }
  fail('Timed out waiting for the host-terminal fixture');
}

Future<void> _idle(WidgetTester tester, [int rounds = 20]) async {
  for (var i = 0; i < rounds; i++) {
    await tester.runAsync(
      () => Future<void>.delayed(const Duration(milliseconds: 10)),
    );
    await tester.pump(const Duration(milliseconds: 10));
  }
}

Widget _app(NextGenGateway gateway) => MaterialApp(
  localizationsDelegates: AppLocalizations.localizationsDelegates,
  supportedLocales: AppLocalizations.supportedLocales,
  home: NgCliPage(gateway: gateway),
);

void main() {
  late HostTerminalFixture server;
  late NextGenGateway gateway;
  var gatewayDisposed = false;

  Future<void> start(WidgetTester tester) async {
    tester.view.devicePixelRatio = 1;
    tester.view.physicalSize = const Size(1200, 900);
    addTearDown(tester.view.reset);
    // The fixture is a real loopback server; widget tests mock HttpClient.
    final saved = HttpOverrides.current;
    HttpOverrides.global = null;
    addTearDown(() => HttpOverrides.global = saved);
    server = (await tester.runAsync(HostTerminalFixture.start))!;
    gateway = NextGenGateway(server.connection);
    gatewayDisposed = false;
    addTearDown(() async {
      if (!gatewayDisposed) gateway.dispose();
      await tester.runAsync(server.close);
    });
    await tester.pumpWidget(_app(gateway));
    await tester.pump();
    await tester.pump();
  }

  /// The gateway socket keeps a heartbeat timer; end it inside the test body.
  Future<void> finish(WidgetTester tester) async {
    await tester.pumpWidget(const SizedBox());
    if (!gatewayDisposed) {
      gatewayDisposed = true;
      gateway.dispose();
    }
    await _idle(tester, 30);
  }

  testWidgets(
    'confirms the host, opens one gateway tab, types hermes once, closes on exit',
    (tester) async {
      await start(tester);
      // The one tap still goes through the host-naming confirmation.
      expect(find.text('Open a gateway shell?'), findsOneWidget);
      expect(
        find.text(
          'Start a shell on ${server.origin} in the gateway\'s default '
          'folder, then run hermes. This is not a device shell.',
        ),
        findsOneWidget,
      );
      await _idle(tester, 5);
      expect(server.terminalUris, isEmpty);

      await tester.tap(find.text('Confirm'));
      await _settle(tester, () => server.terminalInput.isNotEmpty);
      await _idle(tester);
      expect(find.byType(TerminalView), findsOneWidget);
      expect(find.byType(ChoiceChip), findsOneWidget);
      expect(find.text('Gateway ${server.origin} · 1'), findsOneWidget);
      expect(server.opens.single.queryParameters, {'profile': 'work'});
      expect(server.terminalInput, ['hermes\r']);

      // Leaving the page closes the host shell.
      await tester.pumpWidget(const SizedBox());
      await _settle(tester, () => server.closes.isNotEmpty);
      await _idle(tester);
      expect(server.closes.single.queryParameters, {
        'profile': 'work',
        'attach': HostTerminalFixture.terminalId,
        'action': 'close',
      });
      expect(server.terminalInput, ['hermes\r']);
      await finish(tester);
    },
  );

  testWidgets('cancelling the confirmation starts nothing and says so', (
    tester,
  ) async {
    await start(tester);
    await tester.tap(find.text('Cancel'));
    await _idle(tester);
    expect(server.terminalUris, isEmpty);
    expect(find.byType(TerminalView), findsNothing);
    expect(
      find.text('Hermes CLI has not started. Choose + to open a terminal.'),
      findsOneWidget,
    );
    expect(
      find.text('Choose + to open a terminal. No shell starts automatically.'),
      findsNothing,
    );
    await finish(tester);
  });

  testWidgets('a gateway switch with the CLI open closes its host shell', (
    tester,
  ) async {
    await start(tester);
    await tester.tap(find.text('Confirm'));
    await _settle(tester, () => server.terminalInput.isNotEmpty);
    expect(server.closes, isEmpty);
    // NextGenHome disposes the old gateway before the old route unmounts.
    gatewayDisposed = true;
    gateway.dispose();
    await tester.pumpWidget(const SizedBox());
    await _settle(tester, () => server.closes.isNotEmpty);
    await _idle(tester);
    expect(server.closes, hasLength(1));
    expect(
      server.closes.single.queryParameters['attach'],
      HostTerminalFixture.terminalId,
    );
    await finish(tester);
  });

  testWidgets(
    'a failed CLI start never types hermes into a later local shell',
    (tester) async {
      final home = (await tester.runAsync(() async {
        final root = Directory('build/pty-homes');
        await root.create(recursive: true);
        final dir = await root.createTemp('cli-local-');
        final script = File('${dir.path}/record-stdin.sh');
        await script.writeAsString(
          '#!/bin/sh\nexec /bin/cat > "\$HOME/stdin.bin"\n',
        );
        await Process.run('chmod', ['+x', script.path]);
        return dir;
      }))!;
      addTearDown(() => tester.runAsync(() => home.delete(recursive: true)));
      LocalTerminal.supportedOverride = true;
      LocalTerminal.helperOverride = File(
        '${home.absolute.path}/record-stdin.sh',
      );
      LocalTerminal.directoryOverride = home.absolute;
      addTearDown(() {
        LocalTerminal.supportedOverride = null;
        LocalTerminal.helperOverride = null;
        LocalTerminal.directoryOverride = null;
      });

      await start(tester);
      server.backend = 'ssh'; // The gateway refuses a host shell.
      await tester.tap(find.text('Confirm'));
      await _settle(
        tester,
        () => find
            .textContaining('No matching live session')
            .evaluate()
            .isNotEmpty,
      );
      await _idle(tester);
      expect(server.terminalUris, isEmpty);
      expect(find.byType(TerminalView), findsNothing);

      await tester.tap(find.byTooltip('New terminal'));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 400));
      await tester.tap(find.text('This device (local shell)'));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 400));
      await tester.tap(find.text('Confirm'));
      final record = File('${home.path}/stdin.bin');
      var bytes = <int>[];
      for (var i = 0; i < 200 && bytes.isEmpty; i++) {
        await _idle(tester, 1);
        bytes =
            (await tester.runAsync(
              () async =>
                  await record.exists() ? await record.readAsBytes() : <int>[],
            )) ??
            <int>[];
      }
      // The resize frame proves the local stdin is recorded at all.
      expect(bytes, isNotEmpty);
      await _idle(tester);
      final all = (await tester.runAsync(record.readAsBytes))!;
      expect(
        latin1.decode(all, allowInvalid: true).contains('hermes'),
        isFalse,
      );
      await finish(tester);
    },
    skip: !(Platform.isMacOS || Platform.isLinux),
  );
}
