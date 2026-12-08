import 'package:flutter_test/flutter_test.dart';
import 'package:hermes_android/core/utils/delivered_files.dart';
import 'package:hermes_android/core/utils/media_tags.dart';

import 'support/media_markdown_fixtures.dart';

void main() {
  group('explicit delivered filesystem links', () {
    final links = <String, String>{
      '[report](/srv/report.pdf)': '/srv/report.pdf',
      '[notes](file:///srv/data/notes.txt)': '/srv/data/notes.txt',
      '[todo](~/todo.md)': '~/todo.md',
      '[article](sandbox:/srv/out/article.md)': '/srv/out/article.md',
      '[article](sandbox:///srv/out/my%20article.md)': '/srv/out/my article.md',
      '[notes](<~/My Notes/todo with spaces.md>)':
          '~/My Notes/todo with spaces.md',
      r'[log](C:\logs\run.txt)': r'C:\logs\run.txt',
      '[literal](/out/100%25%20done.txt)': '/out/100% done.txt',
      '[literal](/out/literal%.txt)': '/out/literal%.txt',
      '[日本語](</out/日本語 & notes.txt>)': '/out/日本語 & notes.txt',
      '![chart](/out/chart.png)': '/out/chart.png',
      '[config](/out/Makefile)': '/out/Makefile',
      '[report][ref]\n\n[ref]: /out/result.pdf': '/out/result.pdf',
    };
    for (final entry in links.entries) {
      test('recognises ${entry.key}', () {
        expect(extractDeliveredFileRefs(entry.key).map((ref) => ref.path), [
          entry.value,
        ]);
      });
    }

    test('preserves explicit MEDIA names without URL-decoding them', () {
      expect(
        extractDeliveredFileRefs('MEDIA:"/out/literal%20.txt"').single.path,
        '/out/literal%20.txt',
      );
      expect(
        extractDeliveredFileRefs(
          'MEDIA:/out/report.pdf\n[report](/out/report.pdf)',
        ).map((ref) => ref.path),
        ['/out/report.pdf'],
      );
    });

    test('does not index relative/web links or arbitrary prose paths', () {
      for (final text in [
        '[documentation](docs/guide.md)',
        '[website](https://example.com/report.pdf)',
        '![web image](https://example.com/image.png)',
        '[network](//example.com/report.pdf)',
        '[content](content://downloads/1)',
        '[script](javascript:alert(1))',
        '[data](data:text/plain,hello)',
        '[remote](file://other-host/out/report.pdf)',
        '[remote](sandbox://mnt/data/report.pdf)',
        '[query](sandbox:/out/a.pdf?x=1)',
        '[bare](sandbox:)',
        '/out/unlinked.pdf',
      ]) {
        expect(extractDeliveredFileRefs(text), isEmpty, reason: text);
      }
    });

    test('keeps all protected Markdown containers inert', () {
      for (final example in mediaMarkdownExamples.values) {
        final source = example.replaceAll(
          'MEDIA:/out/example.pdf',
          '[example](/out/example.pdf)',
        );
        expect(
          extractDeliveredFileRefs(
            '$source\n\n[real](/out/real.pdf)',
          ).map((ref) => ref.path),
          ['/out/real.pdf'],
          reason: source,
        );
      }
      for (final source in [
        '`[example](/out/example.pdf)`',
        '~~~md\n[example](/out/example.pdf)\n~~~',
        '    [example](/out/example.pdf)',
      ]) {
        expect(extractDeliveredFileRefs(source), isEmpty);
      }
    });

    test('partial Markdown and unmatched live code stay non-actionable', () {
      expect(
        extractDeliveredFileRefs('[file](/out/a.pdf', isFinal: false),
        isEmpty,
      );
      expect(
        extractDeliveredFileRefs('`example [file](/out/a.pdf)', isFinal: false),
        isEmpty,
      );
      expect(
        extractDeliveredFileRefs(
          'MEDIA:/out/a.png',
          isFinal: false,
        ).single.path,
        '/out/a.png',
      );
      expect(
        extractDeliveredFileRefs('MEDIA:/out/Makefile', isFinal: false),
        isEmpty,
      );
    });

    test('rejects malformed URLs without throwing from a tap callback', () {
      for (final href in [
        '/out/bad%ZZ.pdf',
        '/out/line%0Abreak.pdf',
        'file:///out/a.pdf?query=not-a-path',
        'file:///out/a.pdf#fragment',
        'media-artifact://%ZZ',
      ]) {
        expect(deliveredFilePathFromHref(href), isNull);
      }
    });

    test(
      'URL filename excludes query and supports producer filename hints',
      () {
        expect(
          const MediaTagRef(
            path: 'https://cdn.example/chart.png?token=example',
          ).filename,
          'chart.png',
        );
        expect(
          const MediaTagRef(
            path: 'https://cdn.example/opaque',
            suggestedFilename: 'generated-image.png',
          ).extension,
          'png',
        );
      },
    );
  });
}
