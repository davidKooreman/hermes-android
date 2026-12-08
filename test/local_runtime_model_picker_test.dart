import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:hermes_android/core/l10n/l10n.dart';
import 'package:hermes_android/core/services/connection_manager.dart';
import 'package:hermes_android/core/services/local_runtime_platform.dart';
import 'package:hermes_android/nextgen/nextgen_preferences.dart';
import 'package:hermes_android/nextgen/theme/nextgen_theme.dart';
import 'package:hermes_android/nextgen/ui/local_runtime_screen.dart';
import 'package:shared_preferences/shared_preferences.dart';

const _basic = LocalRuntimeModelSpec(
  id: 'qwen3-0.6b-q8_0',
  displayName: 'Qwen3 0.6B (Q8_0)',
  filename: 'Qwen3-0.6B-Q8_0.gguf',
  repository: 'https://huggingface.co/Qwen/Qwen3-0.6B-GGUF',
  revision: '23749fefcc72300e3a2ad315e1317431b06b590a',
  expectedBytes: 639446688,
  expectedSha256: '9465e63a',
  license: 'Apache-2.0',
  fp16KvBytesAt4096: 469762048,
  capabilityLabel: 'Basic chat only',
  description: 'Small default model with a 2–4K context and no tools.',
  totalDownloadBytes: 639446688,
);

const _qwen4 = LocalRuntimeModelSpec(
  id: 'qwen4-35b-a3b-tarkh-96e',
  displayName: 'Qwen4 35B A3B 96E (Tarkh + MTP)',
  filename: 'Qwen4-35B-A3B-Tarkh-Mobile-96E-Turbo-Q4Core-Q2-PV.gguf',
  repository: 'https://huggingface.co/RTorney/Qwen4-35B-A3B-Tarkh-Mobile-GGUF',
  revision: '862d684cd1fb8bce5a48425a6f4df164539a695e',
  expectedBytes: 10842199232,
  expectedSha256: 'ce2f417e',
  license: 'Apache-2.0',
  fp16KvBytesAt4096: 121000000,
  capabilityLabel: 'Tools enabled',
  description: 'Experimental tool-capable option with a 64K context.',
  minimumTotalRamBytes: 11000000000,
  ramRequirementLabel: '12 GB+',
  recommendedRamLabel: '16 GB recommended',
  accelerationDescription:
      'Updated December 7 native two-token MTP Q4_K. Phone speed, thermals and Android memory retention are not yet verified.',
  supportsTools: true,
  maxContextLength: 65536,
  decodeBackend: 'llama.cpp + native MTP Q4_K',
  totalDownloadBytes: 12420629152,
  recommendedContextLength: 65536,
  draftFilename: 'mtp-Qwen4-35B-A3B-Q4_K.gguf',
  draftExpectedBytes: 1578429920,
  draftExpectedSha256: '7f8c0bb4',
);

const _mini = LocalRuntimeModelSpec(
  id: 'minicpm5-15b-a2.5b-q4-k-m',
  displayName: 'MiniCPM5 15B A2.5B (Q4_K_M)',
  filename: 'MiniCPM5-15B-A2.5B-Q4_K_M.gguf',
  repository: 'https://huggingface.co/openbmb/MiniCPM5-15B-A2.5B-GGUF',
  revision: '9f0e57b2c67d789c4d746ea10090653fa37886c9',
  expectedBytes: 9115883936,
  expectedSha256: '658e7b69',
  license: 'Apache-2.0',
  fp16KvBytesAt4096: 117440512,
  capabilityLabel: 'Tools enabled',
  description:
      'Official OpenBMB Q4_K_M + DSpark. 9.29 GiB combined download, 64K context and tools.',
  minimumTotalRamBytes: 15000000000,
  ramRequirementLabel: '16 GB+',
  recommendedRamLabel: '24 GB recommended for tool workloads',
  accelerationDescription:
      'Native two-token DSpark. Phone speed, acceptance rate, thermals and Android memory retention are not yet verified.',
  supportsTools: true,
  maxContextLength: 65536,
  decodeBackend: 'llama.cpp + native DSpark',
  totalDownloadBytes: 9978329408,
  recommendedContextLength: 65536,
  draftFilename: 'MiniCPM5-15B-A2.5B-DSpark.gguf',
  draftExpectedBytes: 862445472,
  draftExpectedSha256: '13841d58',
);

const _inkling = LocalRuntimeModelSpec(
  id: 'inkling-2-mini-dondon-q2-k-xxs',
  displayName: 'Inkling 2 Mini Q2_K_XXS + DSpark',
  filename: 'Inkling-2-Mini-dondon-Q2_K_XXS.gguf',
  repository: 'https://huggingface.co/kaitchup/Inkling-2-Mini-dondon-GGUF',
  revision: '3979ca364825c630e076fffd7593e363960b4f3f',
  expectedBytes: 6482438688,
  expectedSha256: '65443635',
  license: 'Apache-2.0',
  fp16KvBytesAt4096: 301989888,
  capabilityLabel: 'Tools enabled',
  description:
      'Experimental low-bit GGUF, not the incompatible 5 GB kaiPTQ file. 6.51 GiB target + mainline DSpark download, 64K tools.',
  minimumTotalRamBytes: 11000000000,
  ramRequirementLabel: '12 GB+',
  recommendedRamLabel: '16 GB recommended',
  accelerationDescription:
      'Native two-token DSpark with the current mainline-layout drafter. Phone speed, acceptance rate, thermals and memory retention are unverified.',
  supportsTools: true,
  maxContextLength: 65536,
  decodeBackend: 'llama.cpp + native DSpark',
  totalDownloadBytes: 6986328640,
  recommendedContextLength: 65536,
  draftFilename: 'dspark-Inkling-2-Mini-Q8_0.gguf',
  draftExpectedBytes: 503889952,
  draftExpectedSha256: '3da00cf7',
);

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
  LocalRuntimeModelSpec selected = _basic;
  String? requestedSelection;
  bool running = false;
  final events = StreamController<LocalRuntimeStatus>.broadcast();

  LocalRuntimeCapabilities get caps => LocalRuntimeCapabilities(
    supported: true,
    buildEnabled: true,
    totalRamBytes: 16000000000,
    freeStorageBytes: 30000000000,
    requiredFreeStorageBytes: selected.totalDownloadBytes + 314572800,
    storageSufficient: true,
    memorySufficient: true,
    recommendedContextLength: selected.recommendedContextLength,
    singlePinnedModelOnly: false,
    basicChatTextOnly: false,
    model: selected,
    models: const [_basic, _qwen4, _mini, _inkling],
  );

  LocalRuntimeStatus get status => LocalRuntimeStatus(
    supported: true,
    runtimeState: running ? 'running' : 'stopped',
    running: running,
    modelInstalled: selected == _basic,
    modelId: selected.id,
    downloadState: selected == _basic ? 'ready' : 'idle',
  );

  @override
  Future<LocalRuntimeCapabilities> getCapabilities() async => caps;
  @override
  Future<LocalRuntimeStatus> getStatus() async => status;
  @override
  Stream<LocalRuntimeStatus> statusStream() => events.stream;
  @override
  Future<Map<String, Object?>> selectModel({String? modelId}) async {
    requestedSelection = modelId;
    selected = modelId == _qwen4.id
        ? _qwen4
        : modelId == _mini.id
        ? _mini
        : modelId == _inkling.id
        ? _inkling
        : _basic;
    events.add(status);
    return {'ok': true, ..._stringMap(status)};
  }

  Map<String, Object?> _stringMap(LocalRuntimeStatus value) => {
    'modelId': value.modelId,
  };

  @override
  Future<Map<String, Object?>> startDownload({String? modelId}) async => const {
    'ok': true,
  };
  @override
  Future<LocalRuntimeStatus> pauseDownload() async => status;
  @override
  Future<LocalRuntimeStatus> cancelDownload() async => status;
  @override
  Future<bool> deleteModel({String? modelId}) async => true;
  @override
  Future<LocalRuntimeStartResult> startRuntime({String? modelId}) async =>
      const LocalRuntimeStartResult(ok: false);
  @override
  Future<void> stopRuntime() async {
    running = false;
  }
}

Future<ConnectionManager> _manager() async {
  SharedPreferences.setMockInitialValues({});
  return ConnectionManager(
    await SharedPreferences.getInstance(),
    credentialStore: _MemoryCredentials(),
    nativePushSupported: false,
  );
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  testWidgets('picker offers basic Qwen3 and tool-capable Qwen4 with MTP', (
    tester,
  ) async {
    tester.view.physicalSize = const Size(1100, 1400);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    final platform = _Platform();
    final controller = LocalRuntimeController(platform: platform);
    addTearDown(controller.dispose);
    addTearDown(platform.events.close);
    final manager = await _manager();
    await tester.pumpWidget(
      MaterialApp(
        localizationsDelegates: AppLocalizations.localizationsDelegates,
        supportedLocales: AppLocalizations.supportedLocales,
        theme: nextGenTheme(Brightness.dark, NextGenLook.instance),
        home: NgLocalRuntimeScreen(
          connManager: manager,
          controller: controller,
          onConnected: (_) {},
        ),
      ),
    );
    await tester.pumpAndSettle();
    final picker = find.byKey(const ValueKey('ng-local-model-picker'));
    await tester.scrollUntilVisible(picker, 200);
    await tester.pumpAndSettle();
    expect(find.text('Qwen3 0.6B (Q8_0)'), findsOneWidget);
    expect(find.text('Basic chat only'), findsOneWidget);
    expect(find.textContaining('without agent tools'), findsNothing);

    await tester.tap(picker);
    await tester.pumpAndSettle();
    expect(
      find.textContaining('Qwen4 35B A3B 96E (Tarkh + MTP)'),
      findsOneWidget,
    );
    await tester.tap(
      find.textContaining('Qwen4 35B A3B 96E (Tarkh + MTP)').last,
    );
    await tester.pumpAndSettle();

    expect(platform.requestedSelection, _qwen4.id);
    expect(controller.status.modelId, _qwen4.id);
    expect(find.text('Tools enabled'), findsOneWidget);
    expect(find.text('Basic chat only'), findsNothing);
    expect(find.textContaining('64K context'), findsOneWidget);
    expect(find.text('llama.cpp + native MTP Q4_K'), findsOneWidget);
    expect(
      find.byKey(const ValueKey('ng-local-device-requirements')),
      findsOneWidget,
    );
    expect(
      find.textContaining('12 GB+ required; 16 GB recommended'),
      findsOneWidget,
    );
    expect(
      find.textContaining('required for model + companion'),
      findsOneWidget,
    );
    expect(find.textContaining('65536 tokens · tools enabled'), findsOneWidget);

    await tester.tap(picker);
    await tester.pumpAndSettle();
    final miniItem = find.textContaining('MiniCPM5 15B A2.5B (Q4_K_M)');
    expect(miniItem, findsOneWidget);
    await tester.tap(miniItem.last);
    await tester.pumpAndSettle();
    expect(platform.requestedSelection, _mini.id);
    expect(controller.status.modelId, _mini.id);
    expect(find.text('MiniCPM5 15B A2.5B (Q4_K_M)'), findsOneWidget);
    expect(find.text('llama.cpp + native DSpark'), findsOneWidget);
    expect(
      find.textContaining(
        '16 GB+ required; 24 GB recommended for tool workloads',
      ),
      findsOneWidget,
    );
    expect(find.textContaining('Native two-token DSpark'), findsOneWidget);
    expect(
      find.textContaining('required for model + companion'),
      findsOneWidget,
    );

    await tester.tap(picker);
    await tester.pumpAndSettle();
    final inklingItem = find.textContaining('Inkling 2 Mini Q2_K_XXS + DSpark');
    expect(inklingItem, findsOneWidget);
    await tester.tap(inklingItem.last);
    await tester.pumpAndSettle();
    expect(platform.requestedSelection, _inkling.id);
    expect(controller.status.modelId, _inkling.id);
    expect(find.text('Inkling 2 Mini Q2_K_XXS + DSpark'), findsOneWidget);
    expect(
      find.textContaining('not the incompatible 5 GB kaiPTQ file'),
      findsOneWidget,
    );
    expect(
      find.textContaining('current mainline-layout drafter'),
      findsOneWidget,
    );
  });

  test(
    'controller never switches models while the runtime is running',
    () async {
      final platform = _Platform()..running = true;
      final controller = LocalRuntimeController(platform: platform);
      addTearDown(controller.dispose);
      addTearDown(platform.events.close);
      await controller.refresh();
      final result = await controller.selectModel(_qwen4.id);
      expect(result['ok'], isFalse);
      expect(result['errorCode'], 'model_switch_blocked');
      expect(platform.requestedSelection, isNull);
    },
  );
}
