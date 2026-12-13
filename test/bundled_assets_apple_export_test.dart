// App Store export signs every code object in the app and refuses an unsigned
// script inside it ("Code object is not signed at all"). It decides by content
// as well as by name: Python text renamed to .txt was still refused. Flutter
// copies asset folders verbatim into App.framework, so no bundled asset may be
// a script or binary by extension or by `file`'s reading of its content; keep
// such text in Dart instead (see ares_catalog_patch.dart).
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';

void main() {
  test('no bundled asset looks like code to the App Store exporter', () {
    final pubspec = File('pubspec.yaml').readAsLinesSync();
    final start = pubspec.indexWhere((l) => l.trim() == 'assets:');
    expect(start, isNonNegative);
    final entries = <String>[];
    for (final line in pubspec.skip(start + 1)) {
      final m = RegExp(r'^\s+-\s+(\S+)\s*$').firstMatch(line);
      if (m == null) break;
      entries.add(m.group(1)!);
    }
    expect(entries, isNotEmpty);
    final code = RegExp(
      r'\.(py|pyc|sh|bash|zsh|rb|pl|command|ps1|bat|cmd|dylib|so|bundle)$',
    );
    final offenders = <String>[];
    for (final entry in entries) {
      final type = FileSystemEntity.typeSync(entry);
      final files = type == FileSystemEntityType.directory
          ? Directory(
              entry,
            ).listSync(recursive: true).whereType<File>().map((f) => f.path)
          : [entry];
      offenders.addAll(files.where(code.hasMatch));
    }
    expect(offenders, isEmpty);

    // Content: what `file` calls a script or an executable.
    final sniffed = <String>[];
    for (final entry in entries) {
      final type = FileSystemEntity.typeSync(entry);
      final files = type == FileSystemEntityType.directory
          ? Directory(
              entry,
            ).listSync(recursive: true).whereType<File>().map((f) => f.path)
          : [entry];
      for (final path in files) {
        final ProcessResult res;
        try {
          res = Process.runSync('file', ['-b', path]);
        } on ProcessException {
          return; // No `file` on this host; the extension check still ran.
        }
        final kind = '${res.stdout}'.toLowerCase();
        if (kind.contains('script') ||
            kind.contains('executable') ||
            kind.contains('mach-o')) {
          sniffed.add('$path: ${'${res.stdout}'.trim()}');
        }
      }
    }
    expect(sniffed, isEmpty);
  });
}
