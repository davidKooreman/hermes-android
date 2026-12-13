// Ares's own local-model catalogue for the Hermes it manages on this computer.
//
// Hermes attaches a model's vision projector, drafter and tuned sampling only
// to entries of its built-in catalogue, and refreshes that catalogue from
// GitHub, so Ares cannot add models from outside. Instead Ares appends a small
// block to its private copy of `hermes_cli/local_runtime/catalog.py`. The
// block reads the file named by `ARES_LOCAL_CATALOG`, which Ares sets only for
// the `hermes serve` it starts. The block goes back in after every install or
// update and comes out before the Hermes installer runs, so the installer
// never finds local changes in its checkout.
//
// It is tied to Hermes's code: when the names it hooks are missing (a Hermes
// rewrite), Ares leaves the file alone and Hermes shows its own catalogue.
import 'dart:io';

import 'package:flutter/services.dart' show rootBundle;

import 'ares_catalog_patch.dart';
import 'hermes_install_paths.dart';

/// Where the block stands after [AresLocalCatalog.apply].
enum AresCatalogPatchState {
  /// The block is in `catalog.py` and the catalogue file is written.
  applied,

  /// `catalog.py` is not where Ares expects it (Hermes not installed yet).
  missing,

  /// `catalog.py` no longer has the names the block hooks; left unpatched.
  incompatible,
}

class AresLocalCatalog {
  AresLocalCatalog({
    Future<String> Function()? loadCatalog,
    Future<String> Function()? loadPatch,
  }) : _loadCatalog =
           loadCatalog ??
           (() =>
               rootBundle.loadString('assets/local_models/ares_catalog.json')),
       _loadPatch = loadPatch ?? (() async => aresCatalogPatch);

  final Future<String> Function() _loadCatalog;
  final Future<String> Function() _loadPatch;

  static const begin = '# >>> ares-local-catalog';
  static const end = '# <<< ares-local-catalog';

  /// What the block hooks in `catalog.py`. All must be present.
  static const anchors = [
    'def _load_catalog(',
    'CATALOG: tuple',
    'def refresh_catalog(',
    'def entry_for_model(',
  ];

  /// Environment variable naming the catalogue file for `hermes serve`.
  static const environmentKey = 'ARES_LOCAL_CATALOG';

  static String catalogPy(DesktopHermesPaths paths) => paths.join(
    paths.join(paths.join(paths.agentDir, 'hermes_cli'), 'local_runtime'),
    'catalog.py',
  );

  static String catalogFile(DesktopHermesPaths paths) =>
      paths.join(paths.homeDir, 'ares-local-catalog.json');

  /// [source] without Ares's block and the one blank line [apply] puts
  /// before it, so the file is byte for byte what the installer checked out.
  static String strip(String source) {
    final start = source.indexOf(begin);
    if (start < 0) return source;
    final stop = source.indexOf(end, start);
    if (stop < 0) return source;
    final lineEnd = source.indexOf('\n', stop);
    final after = lineEnd < 0 ? '' : source.substring(lineEnd + 1);
    var before = source.substring(0, start);
    if (before.endsWith('\n\n')) {
      before = before.substring(0, before.length - 1);
    }
    return before + after;
  }

  /// Writes the catalogue file and puts the current block into `catalog.py`.
  /// Rewrites nothing that is already current.
  Future<AresCatalogPatchState> apply(DesktopHermesPaths paths) async {
    final target = File(catalogPy(paths));
    if (!await target.exists()) return AresCatalogPatchState.missing;
    final source = await target.readAsString();
    final clean = strip(source);
    if (!anchors.every(clean.contains)) {
      // Never leave a block hooking names that are gone.
      if (clean != source) await target.writeAsString(clean, flush: true);
      return AresCatalogPatchState.incompatible;
    }
    final catalog = File(catalogFile(paths));
    final json = await _loadCatalog();
    if (!await catalog.exists() || await catalog.readAsString() != json) {
      await catalog.parent.create(recursive: true);
      await catalog.writeAsString(json, flush: true);
    }
    final block = (await _loadPatch()).trim();
    final patched = '${clean.endsWith('\n') ? clean : '$clean\n'}\n$block\n';
    if (patched != source) await target.writeAsString(patched, flush: true);
    return AresCatalogPatchState.applied;
  }

  /// Takes the block out of `catalog.py` so the installer finds a clean
  /// checkout. Safe when it is not there.
  Future<void> remove(DesktopHermesPaths paths) async {
    final target = File(catalogPy(paths));
    if (!await target.exists()) return;
    final source = await target.readAsString();
    final clean = strip(source);
    if (clean != source) await target.writeAsString(clean, flush: true);
  }
}
