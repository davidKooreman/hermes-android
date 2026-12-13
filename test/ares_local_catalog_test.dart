// Ares's local-model catalogue for the Hermes it manages: the shipped list,
// the block it adds to Hermes's catalog.py, and when the desktop runtime adds
// and removes it.
import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:hermes_android/core/services/desktop_local_runtime/ares_catalog_patch.dart';
import 'package:hermes_android/core/services/desktop_local_runtime/ares_local_catalog.dart';
import 'package:hermes_android/core/services/desktop_local_runtime/desktop_local_runtime_platform.dart';
import 'package:hermes_android/core/services/desktop_local_runtime/hermes_install_paths.dart';
import 'package:hermes_android/core/services/desktop_local_runtime/hermes_installer.dart';
import 'package:hermes_android/core/services/desktop_local_runtime/hermes_serve_supervisor.dart';

const _hermesCatalogPy = '''"""Curated starter catalog."""
import json


def _load_catalog(doc: dict) -> tuple:
    return ()


CATALOG: tuple = _load_catalog({})


def refresh_catalog(force: bool = False) -> bool:
    return False


def entry_for_model(model_id: str):
    return None
''';

AresLocalCatalog _catalog() => AresLocalCatalog(
  loadCatalog: () async =>
      File('assets/local_models/ares_catalog.json').readAsString(),
  loadPatch: () async => aresCatalogPatch,
);

Future<DesktopHermesPaths> _paths() async {
  final temp = await Directory.systemTemp.createTemp('ares-local-catalog-');
  addTearDown(() => temp.delete(recursive: true));
  return DesktopHermesPaths(
    root: '${temp.path}/local-hermes',
    os: HermesHostOs.macos,
  );
}

Future<File> _writeHermesCatalog(DesktopHermesPaths paths, String text) async {
  final file = File(AresLocalCatalog.catalogPy(paths));
  await file.parent.create(recursive: true);
  await file.writeAsString(text);
  return file;
}

class _FakeProcess implements Process {
  _FakeProcess({this.pid = 4242});

  @override
  final int pid;
  final _exit = Completer<int>();
  final _out = StreamController<List<int>>();
  final _err = StreamController<List<int>>();

  void completeExit(int code) {
    if (!_exit.isCompleted) _exit.complete(code);
    unawaited(_out.close());
    unawaited(_err.close());
  }

  @override
  Future<int> get exitCode => _exit.future;
  @override
  Stream<List<int>> get stdout => _out.stream;
  @override
  Stream<List<int>> get stderr => _err.stream;
  @override
  IOSink get stdin => throw UnimplementedError();
  @override
  bool kill([ProcessSignal signal = ProcessSignal.sigterm]) {
    completeExit(0);
    return true;
  }
}

void main() {
  test(
    'the shipped catalogue lists the seven models with their companions',
    () {
      final doc =
          jsonDecode(
                File(
                  'assets/local_models/ares_catalog.json',
                ).readAsStringSync(),
              )
              as Map<String, Object?>;
      expect(doc['schema_version'], 3);
      final models = (doc['models'] as List).cast<Map<String, Object?>>();
      final byId = {for (final m in models) m['id'] as String: m};
      expect(byId.keys, [
        'aeon-qwen3.8-27b',
        'inkling-2-mini-uncensored',
        'qwen4-35b-a3b-16gb',
        'aeon-gemma-4-12b',
        'gemma-4-e2b-qat',
        'qwen3.8-flash-next-abliterated',
        'glm-5.3-flash-reap50',
        'deepseek-v4.1-flash-1017',
      ]);
      for (final m in models) {
        // Shown only once Hermes v1.0.0's engine (b12969) is installed.
        expect(m['min_engine'], 'b12969', reason: '${m['id']}');
        expect(m['mmproj'], isNotNull, reason: '${m['id']} sees images');
        final variants = (m['variants'] as List).cast<Map<String, Object?>>();
        expect(variants, hasLength(1), reason: 'Hermes prices one build');
        for (final f in (variants.single['files'] as List).cast<Map>()) {
          expect(f['size_bytes'], isA<int>());
          expect(f['revision'], matches(RegExp(r'^[0-9a-f]{40}$')));
        }
      }
      // The authors' settings.
      expect((byId['aeon-qwen3.8-27b']!['sampling'] as Map)['temp'], '0.6');
      expect(
        (byId['qwen3.8-flash-next-abliterated']!['sampling']
            as Map)['presence-penalty'],
        '0.5',
      );
      expect((byId['aeon-gemma-4-12b']!['sampling'] as Map)['top-k'], '64');
      expect(
        (byId['inkling-2-mini-uncensored']!['sampling'] as Map)['temp'],
        '0.7',
      );
      // DFlash drafters where stock llama.cpp runs them; MTP heads otherwise.
      for (final id in ['aeon-qwen3.8-27b', 'qwen4-35b-a3b-16gb']) {
        expect(byId[id]!['draft_spec_type'], 'draft-dflash', reason: id);
        expect(byId[id]!['draft'], isNotNull, reason: id);
      }
      expect(byId['qwen3.8-flash-next-abliterated']!['mtp_head'], isNotNull);
      expect(byId['aeon-gemma-4-12b']!['mtp_head'], isNotNull);
      expect(
        byId['deepseek-v4.1-flash-1017']!['draft_spec_type'],
        'draft-dspark',
      );
      // Its DFlash2 drafter fails every speculative batch on b12969.
      expect(byId['inkling-2-mini-uncensored']!['draft'], isNull);
      // DeepSeek's shared Engram table lands as the build's sixth shard.
      final ds =
          ((byId['deepseek-v4.1-flash-1017']!['variants'] as List).single
                  as Map)['files']
              as List;
      expect((ds.last as Map)['local'], endsWith('IQ1_M-00006-of-00006.gguf'));
    },
  );

  test(
    'apply adds the block once; remove restores the file byte for byte',
    () async {
      final paths = await _paths();
      final file = await _writeHermesCatalog(paths, _hermesCatalogPy);
      final catalog = _catalog();

      expect(await catalog.apply(paths), AresCatalogPatchState.applied);
      final patched = await file.readAsString();
      expect(patched, startsWith(_hermesCatalogPy));
      expect(patched, contains(AresLocalCatalog.begin));
      expect(patched, contains(AresLocalCatalog.end));
      expect(
        await File(AresLocalCatalog.catalogFile(paths)).readAsString(),
        await File('assets/local_models/ares_catalog.json').readAsString(),
      );

      // A second apply rewrites nothing.
      final stamp = (await file.stat()).modified;
      expect(await catalog.apply(paths), AresCatalogPatchState.applied);
      expect(await file.readAsString(), patched);
      expect((await file.stat()).modified, stamp);
      expect(AresLocalCatalog.begin.allMatches(patched), hasLength(1));

      await catalog.remove(paths);
      expect(await file.readAsString(), _hermesCatalogPy);
      // Removing again is harmless.
      await catalog.remove(paths);
      expect(await file.readAsString(), _hermesCatalogPy);
    },
  );

  test('a changed block replaces the old one', () async {
    final paths = await _paths();
    final file = await _writeHermesCatalog(
      paths,
      '$_hermesCatalogPy\n# >>> ares-local-catalog v0 >>>\nold = 1\n# <<< ares-local-catalog v0 <<<\n',
    );
    expect(await _catalog().apply(paths), AresCatalogPatchState.applied);
    final text = await file.readAsString();
    expect(text, isNot(contains('old = 1')));
    expect(text, contains('ares-local-catalog v2'));
    expect(AresLocalCatalog.strip(text), _hermesCatalogPy);
  });

  test('a Hermes without the hooked names is left unpatched', () async {
    final paths = await _paths();
    const rewritten = 'def load_everything():\n    return ()\n';
    final file = await _writeHermesCatalog(
      paths,
      '$rewritten\n# >>> ares-local-catalog v1 >>>\nx = 1\n# <<< ares-local-catalog v1 <<<\n',
    );
    expect(await _catalog().apply(paths), AresCatalogPatchState.incompatible);
    expect(await file.readAsString(), rewritten);
    expect(File(AresLocalCatalog.catalogFile(paths)).existsSync(), isFalse);
  });

  test('nothing to patch before Hermes is installed', () async {
    final paths = await _paths();
    expect(await _catalog().apply(paths), AresCatalogPatchState.missing);
  });

  test('install hands the installer a clean checkout; start patches it and '
      'names the catalogue for hermes serve', () async {
    final paths = await _paths();
    final file = await _writeHermesCatalog(paths, _hermesCatalogPy);
    final catalog = _catalog();
    await catalog.apply(paths);

    String? atInstall;
    Map<String, String>? serveEnv;
    final serve = _FakeProcess(pid: 8888);
    final platform = DesktopLocalRuntimePlatform(
      resolvePaths: () async => paths,
      observeAppLifecycle: false,
      latestVersion: () async => null,
      localCatalog: catalog,
      installerFactory: (p) => HermesInstaller(
        paths: p,
        download: (_, target) => target.writeAsString('#!/bin/bash\n'),
        startProcess: (_, _, {environment, workingDirectory}) async {
          atInstall = await file.readAsString();
          final bin = File(p.binaryCandidates.first);
          await bin.parent.create(recursive: true);
          await bin.writeAsString('#!/bin/sh\n');
          return _FakeProcess()..completeExit(0);
        },
        runProcess: (_, args, {environment, workingDirectory}) async =>
            args.contains('--version')
            ? ProcessResult(0, 0, 'Hermes Agent v1.0.0\n', '')
            : ProcessResult(0, 0, '--isolated', ''),
      ),
      supervisorFactory: (os) => HermesServeSupervisor(
        os: os,
        pickPort: () async => 42222,
        mintToken: () => 'token',
        healthInterval: const Duration(milliseconds: 5),
        startProcess: (_, _, {environment, workingDirectory}) async {
          serveEnv = environment;
          return serve;
        },
        healthCheck: (_, _) async => true,
      ),
    );
    addTearDown(platform.dispose);

    expect((await platform.install()).ok, isTrue);
    expect(atInstall, _hermesCatalogPy);

    final started = await platform.startRuntime();
    expect(started.ok, isTrue);
    expect(await file.readAsString(), contains(AresLocalCatalog.begin));
    expect(
      serveEnv?[AresLocalCatalog.environmentKey],
      AresLocalCatalog.catalogFile(paths),
    );
    await platform.stopRuntime();
  });

  test(
    'an incompatible Hermes starts without the catalogue variable',
    () async {
      final paths = await _paths();
      await _writeHermesCatalog(paths, 'def something_else():\n    pass\n');
      Map<String, String>? serveEnv;
      final platform = DesktopLocalRuntimePlatform(
        resolvePaths: () async => paths,
        observeAppLifecycle: false,
        latestVersion: () async => null,
        localCatalog: _catalog(),
        installerFactory: (p) => HermesInstaller(
          paths: p,
          download: (_, target) => target.writeAsString('#!/bin/bash\n'),
          startProcess: (_, _, {environment, workingDirectory}) async {
            final bin = File(p.binaryCandidates.first);
            await bin.parent.create(recursive: true);
            await bin.writeAsString('#!/bin/sh\n');
            return _FakeProcess()..completeExit(0);
          },
          runProcess: (_, args, {environment, workingDirectory}) async =>
              args.contains('--version')
              ? ProcessResult(0, 0, 'Hermes Agent v2.0.0\n', '')
              : ProcessResult(0, 0, '--isolated', ''),
        ),
        supervisorFactory: (os) => HermesServeSupervisor(
          os: os,
          pickPort: () async => 42223,
          mintToken: () => 'token',
          healthInterval: const Duration(milliseconds: 5),
          startProcess: (_, _, {environment, workingDirectory}) async {
            serveEnv = environment;
            return _FakeProcess(pid: 9999);
          },
          healthCheck: (_, _) async => true,
        ),
      );
      addTearDown(platform.dispose);
      expect((await platform.install()).ok, isTrue);
      expect((await platform.startRuntime()).ok, isTrue);
      expect(serveEnv, isNotNull);
      expect(serveEnv!.containsKey(AresLocalCatalog.environmentKey), isFalse);
      await platform.stopRuntime();
    },
  );
}
