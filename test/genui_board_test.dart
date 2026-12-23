import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_localizations/flutter_localizations.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:hermes_android/core/render/genui_board.dart';

Widget _app({
  String id = 'board',
  required Future<Map<String, dynamic>> Function(String) load,
  Future<String> Function(String)? loadMarkdown,
  Future<void> Function(String)? send,
}) {
  return MaterialApp(
    home: Scaffold(
      body: SingleChildScrollView(
        child: GenuiBoard(
          id: id,
          loadBoard: load,
          loadMarkdown: loadMarkdown,
          markdown: (text) => Text('markdown: $text'),
          onIntent: send,
        ),
      ),
    ),
  );
}

void main() {
  testWidgets('renders upstream blocks, nested sections and unknowns', (tester) async {
    final board = <String, dynamic>{
      'blocks': [
        {'type': 'heading', 'text': 'Trip'},
        {'type': 'text', 'text': '**Kyoto**'},
        {'type': 'callout', 'title': 'Tip', 'text': 'Take the train'},
        {'type': 'stat', 'label': 'Days', 'value': 3, 'unit': 'days'},
        {
          'type': 'table',
          'columns': ['Place', 'Cost'],
          'rows': [
            ['Kyoto', 42],
            {'Place': 'Nara', 'Cost': 12},
          ],
        },
        {
          'type': 'list',
          'ranked': true,
          'items': ['Temple', {'name': 'Garden', 'subtitle': 'Morning', 'value': 4.5}],
        },
        {'type': 'divider'},
        {
          'type': 'section',
          'title': 'Details',
          'collapsed': true,
          'children': [
            {
              'type': 'row',
              'children': [
                {'type': 'text', 'text': 'Hidden detail'},
                {'type': 'mystery', 'title': 'Unrecognized'},
              ],
            },
          ],
        },
      ],
    };
    await tester.pumpWidget(_app(load: (_) async => board));
    await tester.pumpAndSettle();
    expect(find.text('Trip'), findsOneWidget);
    expect(find.text('markdown: **Kyoto**'), findsOneWidget);
    expect(find.text('Tip'), findsOneWidget);
    expect(find.text('Days: 3 days'), findsOneWidget);
    expect(find.text('Kyoto'), findsOneWidget);
    expect(find.text('42'), findsOneWidget);
    expect(find.text('1. Temple'), findsOneWidget);
    expect(find.text('2. Garden — Morning · 4.5'), findsOneWidget);
    expect(find.byType(Divider), findsWidgets);
    expect(find.text('markdown: Hidden detail'), findsNothing);
    await tester.ensureVisible(find.text('Details'));
    await tester.tap(find.text('Details'));
    await tester.pumpAndSettle();
    expect(find.text('markdown: Hidden detail'), findsOneWidget);
    expect(find.text('Unsupported block: mystery — Unrecognized'), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  testWidgets('structured table and unsafe markdown remain inert', (tester) async {
    final seen = <String>[];
    await tester.pumpWidget(MaterialApp(
      home: Scaffold(
        body: GenuiBoard(
          id: 'x',
          loadBoard: (_) async => {
            'blocks': [
              {'type': 'text', 'text': '![image](https://example.com/a.png)'},
              {'type': 'image', 'url': 'https://example.com/a.png', 'caption': 'Picture'},
              {
                'type': 'table',
                'columns': [{'id': 'city', 'label': 'City'}, {'id': 'count', 'label': 'Count'}],
                'rows': [
                  {'cells': {'city': {'text': 'Osaka'}, 'count': {'value': 7}}},
                ],
              },
            ],
          },
          markdown: (s) {
            seen.add(s);
            return Text(s);
          },
        ),
      ),
    ));
    await tester.pumpAndSettle();
    expect(seen, isEmpty);
    expect(find.text('![image](https://example.com/a.png)'), findsOneWidget);
    expect(find.text('Unsupported block: image — Picture'), findsOneWidget);
    expect(find.text('Osaka'), findsOneWidget);
    expect(find.text('7'), findsOneWidget);
  });

  testWidgets('loading, failure, malformed envelope and board replacement', (tester) async {
    final first = Completer<Map<String, dynamic>>();
    final second = Completer<Map<String, dynamic>>();
    Future<Map<String, dynamic>> load(String id) => id == 'first' ? first.future : second.future;
    await tester.pumpWidget(_app(id: 'first', load: load));
    expect(find.byType(CircularProgressIndicator), findsOneWidget);
    await tester.pumpWidget(_app(id: 'second', load: load));
    first.complete({'blocks': [{'type': 'heading', 'text': 'Old'}]});
    await tester.pump();
    expect(find.text('Old'), findsNothing);
    second.complete({'blocks': [{'type': 'heading', 'text': 'New'}]});
    await tester.pumpAndSettle();
    expect(find.text('New'), findsOneWidget);
    await tester.pumpWidget(_app(load: (_) async => throw StateError('offline')));
    await tester.pumpAndSettle();
    expect(find.text('Could not load board.'), findsOneWidget);
    await tester.pumpWidget(_app(load: (_) async => {'blocks': 'bad'}));
    await tester.pumpAndSettle();
    expect(find.text('Could not load board.'), findsOneWidget);
  });

  testWidgets('only sends safe bounded messages and gates concurrent taps', (tester) async {
    final pending = Completer<void>();
    final sent = <String>[];
    await tester.pumpWidget(_app(
      load: (_) async => {
        'blocks': [
          {'type': 'button', 'label': 'Ask', 'run': '  Tell me more  '},
          {
            'type': 'actions',
            'items': [
              {'label': 'Command', 'run': '/reset'},
              {'label': 'Reference', 'run': 'Read @file:secret'},
              {'label': 'Hidden command', 'run': '\u200b!ls'},
              {'label': 'Long', 'run': 'x' * 501},
              {'label': 'Link only', 'url': 'https://example.com'},
            ],
          },
        ],
        'follow_ups': [{'label': 'Next', 'run': 'Next question'}],
      },
      send: (message) {
        sent.add(message);
        return pending.future;
      },
    ));
    await tester.pumpAndSettle();
    for (final label in ['Command', 'Reference', 'Hidden command', 'Long', 'Link only']) {
      expect(tester.widget<OutlinedButton>(find.widgetWithText(OutlinedButton, label)).onPressed, isNull);
    }
    await tester.tap(find.text('Ask'));
    await tester.pumpAndSettle();
    expect(find.text('Tell me more'), findsOneWidget);
    expect(sent, isEmpty);
    await tester.tap(find.text('Send'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Next'));
    await tester.pump();
    expect(sent, ['Tell me more']);
    expect(find.text('Message refused: please wait before sending again.'), findsOneWidget);
    pending.complete();
    await tester.pump();
    await tester.tap(find.text('Next'));
    await tester.pump();
    expect(sent, hasLength(1));
  });

  testWidgets('failed delivery is visible and absent handler disables actions', (tester) async {
    final board = {
      'blocks': [{'type': 'button', 'label': 'Ask', 'run': 'Help'}],
    };
    await tester.pumpWidget(_app(load: (_) async => board, send: (_) async => throw StateError('offline')));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Ask'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Send'));
    await tester.pumpAndSettle();
    expect(find.text('Message refused: could not send message.'), findsOneWidget);
    await tester.pumpWidget(_app(load: (_) async => board));
    await tester.pumpAndSettle();
    expect(tester.widget<OutlinedButton>(find.widgetWithText(OutlinedButton, 'Ask')).onPressed, isNull);
  });

  testWidgets('cancelling a board action does not send its prompt', (tester) async {
    final sent = <String>[];
    await tester.pumpWidget(_app(
      load: (_) async => {
        'blocks': [{'type': 'button', 'label': 'Show', 'run': 'Private request'}],
      },
      send: (message) async => sent.add(message),
    ));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Show'));
    await tester.pumpAndSettle();
    expect(find.text('Private request'), findsOneWidget);
    await tester.tap(find.text('Cancel'));
    await tester.pumpAndSettle();
    expect(sent, isEmpty);
  });

  testWidgets('caps nested blocks, lists and text without traversing cycles', (tester) async {
    final cycle = <String, dynamic>{'type': 'section', 'title': 'Loop'};
    cycle['children'] = [cycle];
    await tester.pumpWidget(_app(load: (_) async => {
      'blocks': [
        cycle,
        {'type': 'text', 'text': 'x' * 2100},
        {'type': 'list', 'items': List.generate(31, (i) => 'Item $i')},
      ],
    }));
    await tester.pumpAndSettle();
    expect(find.text('Nested content omitted.'), findsOneWidget);
    expect(find.text('markdown: ${'x' * 2000}…'), findsOneWidget);
    expect(find.text('Additional items omitted.'), findsOneWidget);
    expect(find.text('• Item 30'), findsNothing);
  });

  testWidgets('loads fallback only on request, preserving native cards', (tester) async {
    final request = Completer<String>();
    final ids = <String>[];
    await tester.pumpWidget(_app(
      id: 'abc123',
      load: (_) async => {
        'blocks': [
          {'type': 'heading', 'text': 'Native'},
          {'type': 'chart', 'title': 'Revenue'},
        ],
      },
      loadMarkdown: (id) {
        ids.add(id);
        return request.future;
      },
    ));
    await tester.pumpAndSettle();
    expect(ids, isEmpty);
    expect(find.text('Unsupported block: chart — Revenue'), findsOneWidget);
    await tester.tap(find.text('Load plain-text fallback'));
    await tester.pump();
    expect(ids, ['abc123']);
    expect(find.text('Loading plain-text fallback…'), findsOneWidget);
    request.complete('**Revenue** ![photo](https://example.com/a.png)');
    await tester.pumpAndSettle();
    expect(find.text('Native'), findsOneWidget);
    expect(find.text('Unsupported block: chart — Revenue'), findsOneWidget);
    expect(find.text('markdown: **Revenue** ！［photo］(https：／／example．com／a．png)'), findsOneWidget);
  });

  testWidgets('missing and failed fallbacks are visible', (tester) async {
    final board = {'blocks': [{'type': 'chart'}]};
    await tester.pumpWidget(_app(load: (_) async => board));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Load plain-text fallback'));
    await tester.pump();
    expect(find.text('Plain-text fallback unavailable.'), findsOneWidget);
    await tester.pumpWidget(_app(
      load: (_) async => board,
      loadMarkdown: (_) async => throw StateError('offline'),
    ));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Load plain-text fallback'));
    await tester.pumpAndSettle();
    expect(find.text('Could not load plain-text fallback.'), findsOneWidget);
  });

  testWidgets('ignores a fallback from a previous board', (tester) async {
    final pending = Completer<String>();
    Future<Map<String, dynamic>> load(String id) async => {
      'blocks': [{'type': 'chart', 'title': id}],
    };
    Future<String> fallback(String id) => pending.future;
    await tester.pumpWidget(_app(id: 'old', load: load, loadMarkdown: fallback));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Load plain-text fallback'));
    await tester.pump();
    await tester.pumpWidget(_app(id: 'new', load: load, loadMarkdown: fallback));
    await tester.pumpAndSettle();
    pending.complete('Outdated');
    await tester.pump();
    expect(find.text('markdown: Outdated'), findsNothing);
    expect(find.text('Unsupported block: chart — new'), findsOneWidget);
  });

  testWidgets('accepts a 500 character prompt and handles disposal during delivery', (tester) async {
    final pending = Completer<void>();
    final sent = <String>[];
    await tester.pumpWidget(_app(
      load: (_) async => {
        'blocks': [{'type': 'button', 'label': 'Ask', 'run': 'x' * 500}],
      },
      send: (message) {
        sent.add(message);
        return pending.future;
      },
    ));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Ask'));
    await tester.pumpAndSettle();
    // Board messages are confirmed before they are sent.
    expect(find.text('Send this message?'), findsOneWidget);
    await tester.tap(find.text('Send'));
    await tester.pump();
    await tester.pumpWidget(const MaterialApp(home: SizedBox()));
    pending.completeError(StateError('offline'));
    await tester.pump();
    expect(sent.single, hasLength(500));
    expect(tester.takeException(), isNull);
  });

  testWidgets('renders pie and donut chart blocks with legend and guards edge cases', (tester) async {
    final pieLabels = ['Core ETFs', 'Cash', 'Bonds', 'Individual stocks', 'Crypto'];
    await tester.pumpWidget(_app(
      id: 'pie-board',
      load: (_) async => {
        'blocks': [
          {
            'type': 'chart',
            'kind': 'pie',
            'title': 'Sample portfolio split',
            'x': pieLabels,
            'series': [
              {'name': 'Share', 'data': [40, 25, 15, 12, 8]},
            ],
            'unit': '%',
          },
        ],
      },
    ));
    await tester.pumpAndSettle();

    expect(find.text('Sample portfolio split'), findsOneWidget);
    expect(find.text('Load plain-text fallback'), findsNothing);
    final piePaints = tester
        .widgetList<CustomPaint>(
          find.descendant(of: find.byType(GenuiBoard), matching: find.byType(CustomPaint)),
        )
        .where((cp) => cp.painter != null)
        .toList();
    expect(piePaints, hasLength(1));
    expect(tester.getSize(find.byWidget(piePaints.single)), const Size(240, 240));
    for (var i = 0; i < pieLabels.length; i++) {
      expect(find.byKey(ValueKey('genui_pie_legend_row_$i')), findsOneWidget);
      expect(find.text(pieLabels[i]), findsOneWidget);
    }
    expect(find.byKey(ValueKey('genui_pie_legend_row_${pieLabels.length}')), findsNothing);
    for (final pct in ['40%', '25%', '15%', '12%', '8%']) {
      expect(find.text(pct), findsOneWidget);
    }
    expect(tester.takeException(), isNull);

    final donutLabels = ['Housing', 'Food', 'Other'];
    await tester.pumpWidget(_app(
      id: 'donut-board',
      load: (_) async => {
        'blocks': [
          {
            'type': 'chart',
            'kind': 'donut',
            'height': 180,
            'x': donutLabels,
            'series': [
              {'name': 'Monthly spend', 'data': [60, 30, 10]},
            ],
            'unit': r'$',
          },
        ],
      },
    ));
    await tester.pumpAndSettle();

    expect(find.text('Monthly spend'), findsOneWidget);
    expect(find.text('Load plain-text fallback'), findsNothing);
    final donutPaints = tester
        .widgetList<CustomPaint>(
          find.descendant(of: find.byType(GenuiBoard), matching: find.byType(CustomPaint)),
        )
        .where((cp) => cp.painter != null)
        .toList();
    expect(donutPaints, hasLength(1));
    expect(tester.getSize(find.byWidget(donutPaints.single)), const Size(180, 180));
    for (var i = 0; i < donutLabels.length; i++) {
      expect(find.byKey(ValueKey('genui_pie_legend_row_$i')), findsOneWidget);
      expect(find.text(donutLabels[i]), findsOneWidget);
    }
    expect(find.byKey(ValueKey('genui_pie_legend_row_${donutLabels.length}')), findsNothing);
    expect(find.text(r'$60'), findsOneWidget);
    expect(find.text('60%'), findsOneWidget);
    expect(find.text(r'$30'), findsOneWidget);
    expect(find.text('30%'), findsOneWidget);
    expect(find.text(r'$10'), findsOneWidget);
    expect(find.text('10%'), findsOneWidget);
    final otherSwatch = tester.widget<Container>(
      find.descendant(
        of: find.byKey(const ValueKey('genui_pie_legend_row_2')),
        matching: find.byType(Container),
      ),
    );
    expect((otherSwatch.decoration as BoxDecoration).color, const Color(0xFF9E9E9E));

    await tester.pumpWidget(_app(
      id: 'fallback-charts',
      load: (_) async => {
        'blocks': [
          {
            'type': 'chart',
            'kind': 'scatter',
            'title': 'Unsupported scatter',
            'x': ['A', 'B'],
            'series': [
              {'name': 'S', 'data': [1, 2]},
            ],
          },
          {
            'type': 'chart',
            'kind': 'pie',
            'title': 'Empty pie',
            'x': ['A', 'B'],
            'series': [
              {'name': 'S', 'data': [0, 0]},
            ],
          },
        ],
      },
    ));
    await tester.pumpAndSettle();

    expect(find.text('Unsupported block: chart — Unsupported scatter'), findsOneWidget);
    expect(find.text('Unsupported block: chart — Empty pie'), findsOneWidget);
    expect(find.text('Load plain-text fallback'), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  testWidgets('sorts structured table rows when column headers are tapped', (tester) async {
    await tester.pumpWidget(_app(
      load: (_) async => {
        'blocks': [
          {
            'type': 'table',
            'title': 'Trips',
            'columns': [
              {'id': 'city', 'label': 'City'},
              {'id': 'cost', 'label': 'Cost', 'kind': 'currency'},
              {'id': 'date', 'label': 'Date', 'kind': 'date'},
            ],
            'rows': [
              {
                'cells': {
                  'city': {'text': 'osaka'},
                  'cost': {'text': r'$150', 'value': 150, 'kind': 'currency'},
                  'date': {'text': 'Feb 12', 'value': '2025-02-12', 'kind': 'date'},
                },
              },
              {
                'cells': {
                  'city': {'text': 'Tokyo'},
                  'cost': {'text': r'$30', 'value': 30, 'kind': 'currency'},
                  'date': {'text': 'Mar 20', 'value': '2025-03-20', 'kind': 'date'},
                },
              },
              {
                'cells': {
                  'city': {'text': 'Kyoto'},
                  'cost': {'text': r'$75', 'value': 75, 'kind': 'currency'},
                  'date': {'text': 'Jan 5', 'value': '2025-01-05', 'kind': 'date'},
                },
              },
            ],
          },
        ],
      },
    ));
    await tester.pumpAndSettle();

    List<String> renderedCityOrder() {
      final table = tester.widget<DataTable>(find.byType(DataTable));
      final labels = [
        for (final row in table.rows) (row.cells.first.child as Text).data!,
      ];
      for (var i = 0; i + 1 < labels.length; i++) {
        expect(
          tester.getTopLeft(find.text(labels[i])).dy,
          lessThan(tester.getTopLeft(find.text(labels[i + 1])).dy),
        );
      }
      return labels;
    }

    expect(renderedCityOrder(), ['osaka', 'Tokyo', 'Kyoto']);

    // City cycles ascending -> descending -> clear (back to the order as written).
    await tester.tap(find.text('City'));
    await tester.pumpAndSettle();
    expect(renderedCityOrder(), ['Kyoto', 'osaka', 'Tokyo']);

    await tester.tap(find.text('City'));
    await tester.pumpAndSettle();
    expect(renderedCityOrder(), ['Tokyo', 'osaka', 'Kyoto']);

    await tester.tap(find.text('City'));
    await tester.pumpAndSettle();
    expect(renderedCityOrder(), ['osaka', 'Tokyo', 'Kyoto']);

    // Cost cycles ascending -> descending -> clear.
    await tester.tap(find.text('Cost'));
    await tester.pumpAndSettle();
    expect(renderedCityOrder(), ['Tokyo', 'Kyoto', 'osaka']);

    await tester.tap(find.text('Cost'));
    await tester.pumpAndSettle();
    expect(renderedCityOrder(), ['osaka', 'Kyoto', 'Tokyo']);

    await tester.tap(find.text('Cost'));
    await tester.pumpAndSettle();
    expect(renderedCityOrder(), ['osaka', 'Tokyo', 'Kyoto']);

    // Date cycles ascending -> descending -> clear.
    await tester.tap(find.text('Date'));
    await tester.pumpAndSettle();
    expect(renderedCityOrder(), ['Kyoto', 'osaka', 'Tokyo']);

    await tester.tap(find.text('Date'));
    await tester.pumpAndSettle();
    expect(renderedCityOrder(), ['Tokyo', 'osaka', 'Kyoto']);

    await tester.tap(find.text('Date'));
    await tester.pumpAndSettle();
    expect(renderedCityOrder(), ['osaka', 'Tokyo', 'Kyoto']);

    expect(tester.takeException(), isNull);
  });

  testWidgets('merges pie slices past 8 into a single Other slice without repeating colors', (tester) async {
    Color swatchColor(int index) {
      final swatch = tester.widget<Container>(
        find.descendant(
          of: find.byKey(ValueKey('genui_pie_legend_row_$index')),
          matching: find.byType(Container),
        ),
      );
      return (swatch.decoration as BoxDecoration).color!;
    }

    await tester.pumpWidget(_app(
      id: 'ten-slices',
      load: (_) async => {
        'blocks': [
          {
            'type': 'chart',
            'kind': 'pie',
            'title': 'Ten categories',
            'x': ['A', 'B', 'C', 'D', 'E', 'F', 'G', 'H', 'I', 'J'],
            'series': [
              {'name': 'Count', 'data': [5, 30, 12, 25, 8, 2, 18, 1, 15, 10]},
            ],
          },
        ],
      },
    ));
    await tester.pumpAndSettle();

    expect(find.byKey(const ValueKey('genui_pie_legend_row_7')), findsOneWidget);
    expect(find.byKey(const ValueKey('genui_pie_legend_row_8')), findsNothing);
    final colors = [for (var i = 0; i < 8; i++) swatchColor(i)];
    expect(colors.toSet(), hasLength(8));
    expect(colors[7], const Color(0xFF9E9E9E));

    // Kept slices stay in input order, matching the web reference renderer.
    final expectedTop = ['B', 'C', 'D', 'E', 'G', 'I', 'J'];
    for (var i = 0; i < expectedTop.length; i++) {
      expect(
        find.descendant(
          of: find.byKey(ValueKey('genui_pie_legend_row_$i')),
          matching: find.text(expectedTop[i]),
        ),
        findsOneWidget,
      );
    }
    expect(
      find.descendant(
        of: find.byKey(const ValueKey('genui_pie_legend_row_7')),
        matching: find.text('Other'),
      ),
      findsOneWidget,
    );
    expect(
      find.descendant(
        of: find.byKey(const ValueKey('genui_pie_legend_row_7')),
        matching: find.text('8'),
      ),
      findsOneWidget,
    );
    for (final merged in ['A', 'F', 'H']) {
      expect(find.text(merged), findsNothing);
    }

    // When 'Other' already exists among 9+ slices, merge into one 'Other' row.
    await tester.pumpWidget(_app(
      id: 'nine-with-other',
      load: (_) async => {
        'blocks': [
          {
            'type': 'chart',
            'kind': 'donut',
            'title': 'Existing Other',
            'x': ['Other', 'A', 'B', 'C', 'D', 'E', 'F', 'G', 'H'],
            'series': [
              {'name': 'Count', 'data': [50, 20, 18, 16, 14, 12, 10, 8, 6]},
            ],
          },
        ],
      },
    ));
    await tester.pumpAndSettle();

    expect(find.byKey(const ValueKey('genui_pie_legend_row_7')), findsOneWidget);
    expect(find.byKey(const ValueKey('genui_pie_legend_row_8')), findsNothing);
    expect(find.text('Other'), findsOneWidget);
    expect(
      find.descendant(
        of: find.byKey(const ValueKey('genui_pie_legend_row_7')),
        matching: find.text('56'),
      ),
      findsOneWidget,
    );
    final mergedColors = [for (var i = 0; i < 8; i++) swatchColor(i)];
    expect(mergedColors.toSet(), hasLength(8));
    expect(mergedColors[7], const Color(0xFF9E9E9E));
    expect(find.text('H'), findsNothing);

    // Exactly 8 slices remain unmerged with 8 unique colors.
    final eightLabels = ['S1', 'S2', 'S3', 'S4', 'S5', 'S6', 'S7', 'S8'];
    await tester.pumpWidget(_app(
      id: 'eight-slices',
      load: (_) async => {
        'blocks': [
          {
            'type': 'chart',
            'kind': 'pie',
            'title': 'Eight categories',
            'x': eightLabels,
            'series': [
              {'name': 'Count', 'data': [1, 2, 3, 4, 5, 6, 7, 8]},
            ],
          },
        ],
      },
    ));
    await tester.pumpAndSettle();

    expect(find.text('Other'), findsNothing);
    for (final label in eightLabels) {
      expect(find.text(label), findsOneWidget);
    }
    expect({for (var i = 0; i < 8; i++) swatchColor(i)}, hasLength(8));
    expect(tester.takeException(), isNull);
  });

  testWidgets('formats chart values beyond int64 without overflowing', (tester) async {
    await tester.pumpWidget(_app(
      id: 'huge-values',
      load: (_) async => {
        'blocks': [
          {
            'type': 'chart',
            'kind': 'pie',
            'title': 'Huge values',
            'x': ['Alpha', 'Beta', 'Boundary'],
            'series': [
              {
                'name': 'Total',
                'data': [1e20, 1.5e20, 9223372036854775808.0],
              },
            ],
            'unit': r'$',
          },
        ],
      },
    ));
    await tester.pumpAndSettle();

    expect(find.text(r'$1e+20'), findsOneWidget);
    expect(find.text(r'$1.5e+20'), findsOneWidget);
    expect(find.text(r'$9.22e+18'), findsOneWidget);
    expect(find.textContaining('9223372036854775807'), findsNothing);
    expect(find.textContaining('-9223372036854775808'), findsNothing);

    await tester.pumpWidget(_app(
      id: 'normal-values',
      load: (_) async => {
        'blocks': [
          {
            'type': 'chart',
            'kind': 'pie',
            'title': 'Normal values',
            'x': ['Whole', 'Decimal', 'Large'],
            'series': [
              {'name': 'Total', 'data': [42, 42.5, 1000000]},
            ],
            'unit': r'$',
          },
        ],
      },
    ));
    await tester.pumpAndSettle();

    expect(find.text(r'$42'), findsOneWidget);
    expect(find.text(r'$42.5'), findsOneWidget);
    expect(find.text(r'$1,000,000'), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  testWidgets('resets table sort state on board reload and preserves it on unrelated rebuilds', (tester) async {
    List<String> firstColumnOrder() {
      final table = tester.widget<DataTable>(find.byType(DataTable));
      return [
        for (final row in table.rows) (row.cells.first.child as Text).data!,
      ];
    }

    Future<Map<String, dynamic>> loadBoardA(String _) async => {
          'blocks': [
            {
              'type': 'table',
              'title': 'Trips',
              'columns': [
                {'id': 'city', 'label': 'City'},
                {'id': 'cost', 'label': 'Cost', 'kind': 'number'},
              ],
              'rows': [
                ['Osaka', 150],
                ['Tokyo', 30],
                ['Kyoto', 75],
              ],
            },
            {'type': 'mystery', 'title': 'Triggers fallback'},
          ],
        };

    await tester.pumpWidget(_app(
      id: 'board-a',
      load: loadBoardA,
      loadMarkdown: (_) async => 'Plain fallback',
    ));
    await tester.pumpAndSettle();

    await tester.tap(find.text('Cost'));
    await tester.pumpAndSettle();
    expect(tester.widget<DataTable>(find.byType(DataTable)).sortColumnIndex, 1);
    expect(firstColumnOrder(), ['Tokyo', 'Kyoto', 'Osaka']);

    // Unrelated rebuild inside GenuiBoard preserves the active sort.
    await tester.tap(find.text('Load plain-text fallback'));
    await tester.pumpAndSettle();
    expect(tester.widget<DataTable>(find.byType(DataTable)).sortColumnIndex, 1);
    expect(firstColumnOrder(), ['Tokyo', 'Kyoto', 'Osaka']);

    // Reloading a different board with the same column count resets sort.
    await tester.pumpWidget(_app(
      id: 'board-b',
      load: (_) async => {
        'blocks': [
          {
            'type': 'table',
            'title': 'Scores',
            'columns': [
              {'id': 'item', 'label': 'Item'},
              {'id': 'score', 'label': 'Score', 'kind': 'number'},
            ],
            'rows': [
              ['Z', 30],
              ['A', 10],
              ['M', 20],
            ],
          },
        ],
      },
    ));
    await tester.pumpAndSettle();

    final tableB = tester.widget<DataTable>(find.byType(DataTable));
    expect(tableB.sortColumnIndex, isNull);
    expect(tableB.sortAscending, isTrue);
    expect(firstColumnOrder(), ['Z', 'A', 'M']);

    // Reloading the same id with a new loadBoard returning identical schema also resets sort.
    await tester.tap(find.text('Score'));
    await tester.pumpAndSettle();
    expect(tester.widget<DataTable>(find.byType(DataTable)).sortColumnIndex, 1);
    expect(firstColumnOrder(), ['A', 'M', 'Z']);

    await tester.pumpWidget(_app(
      id: 'board-b',
      load: (_) async => {
        'blocks': [
          {
            'type': 'table',
            'title': 'Scores',
            'columns': [
              {'id': 'item', 'label': 'Item'},
              {'id': 'score', 'label': 'Score', 'kind': 'number'},
            ],
            'rows': [
              ['Z', 30],
              ['A', 10],
              ['M', 20],
            ],
          },
        ],
      },
    ));
    await tester.pumpAndSettle();

    final tableBReloaded = tester.widget<DataTable>(find.byType(DataTable));
    expect(tableBReloaded.sortColumnIndex, isNull);
    expect(tableBReloaded.sortAscending, isTrue);
    expect(firstColumnOrder(), ['Z', 'A', 'M']);
    expect(tester.takeException(), isNull);
  });

  testWidgets('formats numeric table cells by column kind with adaptive decimals', (tester) async {
    await tester.pumpWidget(_app(
      id: 'formatted-table',
      load: (_) async => {
        'blocks': [
          {
            'type': 'table',
            'title': 'Metrics',
            'columns': [
              {'id': 'label', 'label': 'Label', 'kind': 'text'},
              {'id': 'usd', 'label': 'USD', 'kind': 'currency', 'unit': r'$'},
              {'id': 'eur', 'label': 'EUR', 'kind': 'currency', 'unit': 'EUR'},
              {'id': 'bad_unit', 'label': 'NoCurr', 'kind': 'currency', 'unit': 'kg'},
              {'id': 'num', 'label': 'Count', 'kind': 'number'},
              {'id': 'pct', 'label': 'Share', 'kind': 'percent'},
              {'id': 'bar', 'label': 'Bar', 'kind': 'bar'},
              {'id': 'date', 'label': 'Date', 'kind': 'date'},
            ],
            'rows': [
              {
                'cells': {
                  'label': {'value': 1440},
                  'usd': {'text': '1440', 'value': 1440},
                  'eur': {'value': 1440},
                  'bad_unit': {'value': 1440},
                  'num': {'value': 1440},
                  'pct': {'value': 12.5},
                  'bar': {'value': 1440},
                  'date': {'text': 'Feb 12', 'value': '2025-02-12'},
                },
              },
              {
                'cells': {
                  'label': {'text': 'Mid'},
                  'usd': {'value': 144.5},
                  'eur': {'value': 12.345},
                  'bad_unit': {'text': 'TBD'},
                  'num': {'value': 144.5},
                  'pct': {'value': 12},
                  'bar': {'value': 144.5},
                  'date': {'text': 'Mar 20', 'value': '2025-03-20'},
                },
              },
              {
                'cells': {
                  'label': {'text': 'Small'},
                  'usd': {'value': 12.345},
                  'eur': {'value': -1440},
                  'bad_unit': null,
                  'num': {'value': 12.345},
                  'pct': {'value': 12.345},
                  'bar': {'value': 1440},
                  'date': {'text': 'Apr 1', 'value': '2025-04-01'},
                },
              },
            ],
          },
          {
            'type': 'table',
            'title': 'Legacy',
            'columns': ['Item', 'Amount'],
            'rows': [
              ['Widget', 1440],
            ],
          },
        ],
      },
    ));
    await tester.pumpAndSettle();

    String cellText(Widget widget) {
      if (widget is Text) return widget.data!;
      if (widget is Row) {
        final texts = widget.children.whereType<Text>();
        if (texts.isNotEmpty) return texts.first.data!;
      }
      throw StateError('Unexpected cell widget: ${widget.runtimeType}');
    }

    List<List<String>> tableRows(int index) {
      final table = tester.widget<DataTable>(find.byType(DataTable).at(index));
      return [
        for (final row in table.rows)
          [for (final cell in row.cells) cellText(cell.child)],
      ];
    }

    expect(tableRows(0), [
      ['1440', r'$1,440', '€1,440', '1,440', '1,440', '12.5%', '1,440', 'Feb 12'],
      ['Mid', r'$144.50', '€12.35', 'TBD', '144.5', '12.0%', '144.5', 'Mar 20'],
      ['Small', r'$12.35', '-€1,440', '–', '12.35', '12.3%', '1,440', 'Apr 1'],
    ]);
    // Legacy table (columns: string[]) keeps bare numeric rendering.
    expect(tableRows(1), [
      ['Widget', '1440'],
    ]);
    expect(tester.takeException(), isNull);
  });

  testWidgets('currency column without unit falls back to thousands separators', (tester) async {
    await tester.pumpWidget(_app(
      id: 'currency-no-unit',
      load: (_) async => {
        'blocks': [
          {
            'type': 'table',
            'columns': [
              {'id': 'cost', 'label': 'Cost', 'kind': 'currency'},
              {'id': 'pct', 'label': 'BigPct', 'kind': 'percent'},
            ],
            'rows': [
              [1440, 1440],
              [-1440, -12.5],
            ],
          },
        ],
      },
    ));
    await tester.pumpAndSettle();

    final table = tester.widget<DataTable>(find.byType(DataTable));
    final rows = [
      for (final row in table.rows)
        [for (final cell in row.cells) (cell.child as Text).data!],
    ];
    expect(rows, [
      ['1,440', '1,440.0%'],
      ['-1,440', '-12.5%'],
    ]);
    expect(tester.takeException(), isNull);
  });

  testWidgets('formats structured table numbers using the ambient locale', (tester) async {
    await tester.pumpWidget(MaterialApp(
      locale: const Locale('de'),
      localizationsDelegates: const [
        GlobalMaterialLocalizations.delegate,
        GlobalWidgetsLocalizations.delegate,
        GlobalCupertinoLocalizations.delegate,
      ],
      supportedLocales: const [Locale('en'), Locale('de')],
      home: Scaffold(
        body: SingleChildScrollView(
          child: GenuiBoard(
            id: 'de-table',
            loadBoard: (_) async => {
              'blocks': [
                {
                  'type': 'table',
                  'columns': [
                    {'id': 'usd', 'label': 'USD', 'kind': 'currency', 'unit': r'$'},
                    {'id': 'eur', 'label': 'EUR', 'kind': 'currency', 'unit': 'EUR'},
                    {'id': 'num', 'label': 'Count', 'kind': 'number'},
                    {'id': 'pct', 'label': 'Share', 'kind': 'percent'},
                  ],
                  'rows': [
                    [144.5, 1440, 1440, 12.345],
                  ],
                },
              ],
            },
            markdown: (text) => Text(text),
          ),
        ),
      ),
    ));
    await tester.pumpAndSettle();

    final table = tester.widget<DataTable>(find.byType(DataTable));
    final row = [
      for (final cell in table.rows.single.cells) (cell.child as Text).data!,
    ];
    // Normalize non-breaking spaces that intl inserts before currency/percent symbols in de.
    final normalized = [for (final s in row) s.replaceAll('\u00a0', ' ')];
    expect(normalized, [r'144,50 $', '1.440 €', '1.440', '12,3 %']);
    expect(tester.takeException(), isNull);
  });

  testWidgets('renders vertical bar chart for ordered labels and multi-series legend', (tester) async {
    await tester.pumpWidget(_app(
      id: 'vertical-bar',
      load: (_) async => {
        'blocks': [
          {
            'type': 'chart',
            'kind': 'bar',
            'title': 'Quarterly revenue',
            'x': ['Q1', 'Q2', 'Q3', 'Q4'],
            'series': [
              {'name': '2024', 'data': [100, 140, null, 180]},
              {'name': '2025', 'data': [120, 160, 190, 210]},
            ],
            'unit': r'$',
            'xLabel': 'Quarter',
            'yLabel': 'USD',
            'caveat': 'Q3 2024 missing.',
            'source': 'Internal ledger',
          },
        ],
      },
    ));
    await tester.pumpAndSettle();

    expect(find.text('Quarterly revenue'), findsOneWidget);
    expect(find.text('Load plain-text fallback'), findsNothing);
    expect(find.byKey(const ValueKey('genui_bar_chart_canvas')), findsOneWidget);
    expect(find.text(r'$180'), findsOneWidget);
    expect(find.text(r'2025 $210'), findsOneWidget);
    expect(find.byKey(const ValueKey('genui_chart_legend_0')), findsOneWidget);
    expect(find.byKey(const ValueKey('genui_chart_legend_1')), findsOneWidget);
    expect(find.text('2024'), findsOneWidget);
    expect(find.text('2025'), findsOneWidget);
    expect(find.text('Q3 2024 missing.'), findsOneWidget);
    expect(find.text('Internal ledger'), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  testWidgets('renders horizontal bar chart for explicit hbar and long/few unordered bar labels', (tester) async {
    await tester.pumpWidget(_app(
      id: 'auto-hbar',
      load: (_) async => {
        'blocks': [
          {
            'type': 'chart',
            'kind': 'bar',
            'title': 'Trip spend',
            'x': ['Stay', 'Flights', 'Local transport'],
            'series': [
              {'name': 'Cost', 'data': [500, 1000, null]},
            ],
            'unit': r'$',
            'sortDesc': true,
          },
        ],
      },
    ));
    await tester.pumpAndSettle();

    expect(find.text('Trip spend'), findsOneWidget);
    expect(find.text('Load plain-text fallback'), findsNothing);
    expect(find.byKey(const ValueKey('genui_hbar_chart')), findsOneWidget);
    expect(find.byKey(const ValueKey('genui_bar_chart_canvas')), findsNothing);
    // sortDesc puts Flights (1000) first, Stay (500) second, Local transport (null) last.
    expect(
      find.descendant(of: find.byKey(const ValueKey('genui_hbar_row_0')), matching: find.text('Flights')),
      findsOneWidget,
    );
    expect(
      find.descendant(of: find.byKey(const ValueKey('genui_hbar_row_1')), matching: find.text('Stay')),
      findsOneWidget,
    );
    expect(
      find.descendant(of: find.byKey(const ValueKey('genui_hbar_row_2')), matching: find.text('Local transport')),
      findsOneWidget,
    );
    expect(find.text(r'$1,000'), findsOneWidget);
    expect(find.text(r'$500'), findsOneWidget);
    expect(find.text('–'), findsOneWidget);
    // Flights bar is twice as wide as Stay bar.
    final flightsW = tester.getSize(find.byKey(const ValueKey('genui_hbar_fill_0_0'))).width;
    final stayW = tester.getSize(find.byKey(const ValueKey('genui_hbar_fill_1_0'))).width;
    expect(flightsW / stayW, closeTo(2.0, 0.05));
    expect(find.byKey(const ValueKey('genui_hbar_fill_2_0')), findsNothing);

    // Explicit signed hbar renders positive green and negative amber bars without throwing.
    await tester.pumpWidget(_app(
      id: 'signed-hbar',
      load: (_) async => {
        'blocks': [
          {
            'type': 'chart',
            'kind': 'hbar',
            'title': 'Sector returns',
            'x': ['Tech', 'Energy'],
            'series': [
              {'name': 'Return', 'data': [12, -4]},
            ],
            'unit': '%',
          },
        ],
      },
    ));
    await tester.pumpAndSettle();

    expect(find.byKey(const ValueKey('genui_hbar_chart')), findsOneWidget);
    expect(find.text('12%'), findsOneWidget);
    expect(find.text('-4%'), findsOneWidget);
    final techColor = (tester.widget<Container>(find.byKey(const ValueKey('genui_hbar_fill_0_0'))).decoration as BoxDecoration).color;
    final energyColor = (tester.widget<Container>(find.byKey(const ValueKey('genui_hbar_fill_1_0'))).decoration as BoxDecoration).color;
    expect(techColor, const Color(0xFF10B981));
    expect(energyColor, const Color(0xFFF59E0B));
    expect(tester.takeException(), isNull);
  });

  testWidgets('renders single- and multi-series line charts and falls back on empty data', (tester) async {
    await tester.pumpWidget(_app(
      id: 'single-line',
      load: (_) async => {
        'blocks': [
          {
            'type': 'chart',
            'kind': 'line',
            'title': 'Daily price',
            'x': ['Mon', 'Tue', 'Wed', 'Thu'],
            'series': [
              {'name': 'Price', 'data': [100, 110, null, 125]},
            ],
            'unit': r'$',
            'tone': 'change',
          },
        ],
      },
    ));
    await tester.pumpAndSettle();

    expect(find.text('Daily price'), findsOneWidget);
    expect(find.text('Load plain-text fallback'), findsNothing);
    expect(find.byKey(const ValueKey('genui_line_chart_canvas')), findsOneWidget);
    expect(find.text(r'$125'), findsOneWidget);
    expect(find.text('▲ 25.0%'), findsOneWidget);

    // Multi-series line chart with >12 points (smooth path) and legend, figure: false.
    await tester.pumpWidget(_app(
      id: 'multi-line',
      load: (_) async => {
        'blocks': [
          {
            'type': 'chart',
            'kind': 'line',
            'title': 'Growth comparison',
            'figure': false,
            'x': [for (var i = 1; i <= 14; i++) 'D$i'],
            'series': [
              {'name': 'Alpha', 'data': [for (var i = 1; i <= 14; i++) i * 2]},
              {'name': 'Beta', 'data': [for (var i = 1; i <= 14; i++) i - 5]},
            ],
            'unit': '%',
          },
        ],
      },
    ));
    await tester.pumpAndSettle();

    expect(find.byKey(const ValueKey('genui_line_chart_canvas')), findsOneWidget);
    expect(find.byKey(const ValueKey('genui_chart_legend_0')), findsOneWidget);
    expect(find.byKey(const ValueKey('genui_chart_legend_1')), findsOneWidget);
    expect(find.text('Alpha'), findsOneWidget);
    expect(find.text('Beta'), findsOneWidget);
    expect(find.textContaining('▲'), findsNothing);

    // Empty / all-null bar and line charts still fall back safely.
    await tester.pumpWidget(_app(
      id: 'empty-xy',
      load: (_) async => {
        'blocks': [
          {
            'type': 'chart',
            'kind': 'bar',
            'title': 'No data bar',
            'x': ['A', 'B'],
            'series': [
              {'name': 'S', 'data': [null, 'bad']},
            ],
          },
          {
            'type': 'chart',
            'kind': 'line',
            'title': 'No x line',
            'x': [],
            'series': [
              {'name': 'S', 'data': [1, 2]},
            ],
          },
        ],
      },
    ));
    await tester.pumpAndSettle();

    expect(find.text('Unsupported block: chart — No data bar'), findsOneWidget);
    expect(find.text('Unsupported block: chart — No x line'), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  testWidgets('renders structured table cell kinds: bar, badge, link, sources, date', (tester) async {
    final launched = <String>[];
    const channel = MethodChannel('plugins.flutter.io/url_launcher');
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(channel, (call) async {
      if (call.method == 'launch' || call.method == 'launchUrl') {
        final args = call.arguments as Map;
        launched.add(args['url'] as String);
        return true;
      }
      return false;
    });
    addTearDown(() {
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
          .setMockMethodCallHandler(channel, null);
    });

    await tester.pumpWidget(_app(
      id: 'rich-cells',
      load: (_) async => {
        'blocks': [
          {
            'type': 'table',
            'title': 'Services',
            'columns': [
              {'id': 'score', 'label': 'Score', 'kind': 'bar', 'max': 100},
              {'id': 'status', 'label': 'Status', 'kind': 'badge', 'tone': 'neutral'},
              {'id': 'docs', 'label': 'Docs', 'kind': 'link'},
              {'id': 'sources', 'label': 'Sources', 'kind': 'sources'},
              {'id': 'updated', 'label': 'Updated', 'kind': 'date'},
            ],
            'rows': [
              {
                'cells': {
                  'score': {'value': 75},
                  'status': {'text': 'Healthy', 'tone': 'good'},
                  'docs': {'text': 'Guide', 'url': 'https://example.com/guide'},
                  'sources': [
                    {'label': 'Spec', 'url': 'https://example.com/spec'},
                    {'label': 'Notes'},
                  ],
                  'updated': {'value': '2025-02-12'},
                },
              },
              {
                'cells': {
                  'score': {'value': 25},
                  'status': {'text': 'Degraded', 'tone': 'warn'},
                  'docs': {'text': 'Blocked', 'url': 'javascript:alert(1)'},
                  'updated': {'text': 'Mar 20', 'value': '2025-03-20'},
                },
                'sources': [
                  {'label': 'RowSrc'},
                ],
              },
            ],
          },
        ],
      },
    ));
    await tester.pumpAndSettle();

    // bar fills match value / column.max (75/100 and 25/100)
    final bar0 = tester.widget<FractionallySizedBox>(
      find.byKey(const ValueKey('genui_table_bar_fill_0_0')),
    );
    final bar1 = tester.widget<FractionallySizedBox>(
      find.byKey(const ValueKey('genui_table_bar_fill_1_0')),
    );
    expect(bar0.widthFactor, closeTo(0.75, 0.001));
    expect(bar1.widthFactor, closeTo(0.25, 0.001));
    expect(find.text('75'), findsOneWidget);
    expect(find.text('25'), findsOneWidget);

    // badge pills use tone colors
    final goodBadge = tester.widget<Container>(
      find.byKey(const ValueKey('genui_table_badge_0_1')),
    );
    final warnBadge = tester.widget<Container>(
      find.byKey(const ValueKey('genui_table_badge_1_1')),
    );
    expect(
      (goodBadge.decoration as BoxDecoration).color,
      const Color(0xFF10B981).withValues(alpha: 0.14),
    );
    expect(
      (warnBadge.decoration as BoxDecoration).color,
      const Color(0xFFF59E0B).withValues(alpha: 0.14),
    );
    expect(find.text('Healthy'), findsOneWidget);
    expect(find.text('Degraded'), findsOneWidget);

    // link opens safe https URL; javascript: URL stays plain text
    expect(find.byKey(const ValueKey('genui_table_link_0_2')), findsOneWidget);
    expect(find.byKey(const ValueKey('genui_table_link_1_2')), findsNothing);
    expect(find.text('Blocked'), findsOneWidget);
    await tester.tap(find.byKey(const ValueKey('genui_table_link_0_2')));
    await tester.pumpAndSettle();
    expect(launched, ['https://example.com/guide']);

    // sources renders cell-level links/labels and falls back to row-level sources
    expect(find.byKey(const ValueKey('genui_table_sources_0_3')), findsOneWidget);
    expect(find.text('Spec'), findsOneWidget);
    expect(find.text('Notes'), findsOneWidget);
    expect(find.text('RowSrc'), findsOneWidget);
    await tester.tap(find.text('Spec'));
    await tester.pumpAndSettle();
    expect(launched, ['https://example.com/guide', 'https://example.com/spec']);

    // date formats ISO string when text is absent and keeps explicit text
    expect(find.text('Feb 12, 2025'), findsOneWidget);
    expect(find.text('Mar 20'), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  testWidgets('renders structured table aggregate footer and keeps it pinned during sorting', (tester) async {
    await tester.pumpWidget(_app(
      id: 'table-aggregates',
      load: (_) async => {
        'blocks': [
          {
            'type': 'table',
            'title': 'Budget',
            'columns': [
              {'id': 'item', 'label': 'Item', 'kind': 'text'},
              {'id': 'cost', 'label': 'Cost', 'kind': 'currency', 'unit': r'$'},
              {'id': 'rate', 'label': 'Rate', 'kind': 'number'},
              {'id': 'low', 'label': 'Low', 'kind': 'number'},
              {'id': 'high', 'label': 'High', 'kind': 'number'},
            ],
            'rows': [
              {
                'cells': {
                  'item': {'text': 'Beta'},
                  'cost': {'value': 200},
                  'rate': {'value': 10},
                  'low': {'value': 5},
                  'high': {'value': 40},
                },
              },
              {
                'cells': {
                  'item': {'text': 'Alpha'},
                  'cost': {'value': 100},
                  'rate': {'value': 30},
                  'low': {'value': 2},
                  'high': {'value': 80},
                },
              },
              {
                'cells': {
                  'item': {'text': 'Gamma'},
                  'cost': {'value': 300},
                  'rate': {'value': 20},
                  'low': {'value': 9},
                  'high': {'value': 60},
                },
              },
            ],
            'aggregates': [
              {'column': 'item', 'op': 'count', 'label': 'Items'},
              {'column': 'cost', 'op': 'sum'},
              {'column': 'rate', 'op': 'avg'},
              {'column': 'low', 'op': 'min'},
            ],
          },
        ],
      },
    ));
    await tester.pumpAndSettle();

    // Aggregates are capped at 4: item(count), cost(sum), rate(avg), low(min).
    expect(find.byKey(const ValueKey('genui_table_footer_cell_0')), findsOneWidget);
    expect(find.byKey(const ValueKey('genui_table_footer_cell_1')), findsOneWidget);
    expect(find.byKey(const ValueKey('genui_table_footer_cell_2')), findsOneWidget);
    expect(find.byKey(const ValueKey('genui_table_footer_cell_3')), findsOneWidget);
    expect(find.byKey(const ValueKey('genui_table_footer_cell_4')), findsNothing);

    String footerText(int col) =>
        (tester.widget<Text>(find.byKey(ValueKey('genui_table_footer_cell_$col'))).textSpan!).toPlainText();

    // count tallies non-empty cells in the column (not just numeric values)
    expect(footerText(0), 'Items 3');
    expect(footerText(1), 'Total 600');
    expect(footerText(2), 'Average 20');
    expect(footerText(3), 'Lowest 2');

    // Sorting data rows keeps footer row last.
    await tester.tap(find.text('Item'));
    await tester.pumpAndSettle();

    final table = tester.widget<DataTable>(find.byType(DataTable));
    expect(table.rows, hasLength(4)); // 3 data rows + 1 footer row
    expect((table.rows[0].cells[0].child as Text).data, 'Alpha');
    expect((table.rows[1].cells[0].child as Text).data, 'Beta');
    expect((table.rows[2].cells[0].child as Text).data, 'Gamma');
    expect(table.rows[3].cells[0].child, isA<Text>());
    expect((table.rows[3].cells[0].child as Text).key, const ValueKey('genui_table_footer_cell_0'));
    expect(tester.takeException(), isNull);
  });

  testWidgets('count aggregate tallies rows on text columns and skips blank cells', (tester) async {
    await tester.pumpWidget(_app(
      id: 'table-count-text',
      load: (_) async => {
        'blocks': [
          {
            'type': 'table',
            'title': 'Portfolio',
            'columns': [
              {'id': 'project', 'label': 'Project', 'kind': 'text'},
              {'id': 'owner', 'label': 'Owner', 'kind': 'text'},
              {'id': 'budget', 'label': 'Budget', 'kind': 'currency', 'unit': r'$'},
            ],
            'rows': [
              {'cells': {'project': {'text': 'Atlas'}, 'owner': {'text': 'A'}, 'budget': {'value': 10}}},
              {'cells': {'project': {'text': 'Beacon'}, 'owner': {'text': ''}, 'budget': {'value': 20}}},
              {'cells': {'project': {'text': 'Cinder'}, 'owner': {'text': 'C'}, 'budget': {'value': 30}}},
              {'cells': {'project': {'text': 'Drift'}, 'owner': {'text': 'D'}, 'budget': {'value': 40}}},
              {'cells': {'project': {'text': 'Echo'}, 'owner': {'text': 'E'}, 'budget': {'value': 50}}},
            ],
            'aggregates': [
              {'column': 'project', 'op': 'count', 'label': 'Projects'},
              {'column': 'owner', 'op': 'count'},
              {'column': 'budget', 'op': 'sum'},
            ],
          },
        ],
      },
    ));
    await tester.pumpAndSettle();

    String footerText(int col) =>
        (tester.widget<Text>(find.byKey(ValueKey('genui_table_footer_cell_$col'))).textSpan!).toPlainText();

    expect(footerText(0), 'Projects 5');
    expect(footerText(1), 'Count 4');
    expect(footerText(2), 'Total 150');
    expect(tester.takeException(), isNull);
  });

  testWidgets('renders source blocks as subtle attributions and lists', (tester) async {
    final launched = <String>[];
    const channel = MethodChannel('plugins.flutter.io/url_launcher');
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(channel, (call) async {
      if (call.method == 'launch' || call.method == 'launchUrl') {
        final args = call.arguments as Map;
        launched.add(args['url'] as String);
        return true;
      }
      return false;
    });
    addTearDown(() {
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
          .setMockMethodCallHandler(channel, null);
    });

    await tester.pumpWidget(_app(
      id: 'source-blocks',
      load: (_) async => {
        'blocks': [
          {
            'type': 'source',
            'text': 'screener.in',
            'url': 'https://screener.in/company/demo',
          },
          {
            'type': 'source',
            'caption': 'Internal telemetry snapshot',
          },
          {
            'type': 'source',
            'sources': [
              {'name': 'Filing Q3'},
              {'title': 'Desk note'},
            ],
          },
          {
            'type': 'source',
            'title': 'Sources',
            'items': [
              {
                'label': 'Annual Report',
                'url': 'https://example.com/report',
                'kind': 'web',
                'accessed': '2026-11-17T08:00:00Z',
                'note': 'FY26 audited figures',
              },
              {
                'label': 'Local sheet',
                'url': 'javascript:alert(1)',
                'kind': 'file',
              },
            ],
          },
        ],
      },
    ));
    await tester.pumpAndSettle();

    expect(find.textContaining('Unsupported block'), findsNothing);
    expect(find.byKey(const ValueKey('genui_source_block')), findsNWidgets(4));
    expect(find.text('screener.in'), findsOneWidget);
    expect(find.text('Internal telemetry snapshot'), findsOneWidget);
    expect(find.text('Filing Q3 · Desk note'), findsOneWidget);
    expect(find.text('Sources'), findsOneWidget);
    expect(find.text('Annual Report'), findsOneWidget);
    expect(find.text('web'), findsOneWidget);
    expect(find.text('accessed 2026-11-17'), findsOneWidget);
    expect(find.text('FY26 audited figures'), findsOneWidget);
    expect(find.text('Local sheet'), findsOneWidget);
    expect(find.text('file'), findsOneWidget);

    await tester.tap(find.text('screener.in'));
    await tester.tap(find.text('Annual Report'));
    await tester.tap(find.text('Local sheet'));
    await tester.pumpAndSettle();
    expect(launched, [
      'https://screener.in/company/demo',
      'https://example.com/report',
    ]);
    expect(tester.takeException(), isNull);
  });

  testWidgets('bar chart tap-to-value card opens, moves, toggles off and dismisses outside', (tester) async {
    await tester.pumpWidget(_app(
      id: 'bar-tap-tip',
      load: (_) async => {
        'blocks': [
          {
            'type': 'chart',
            'kind': 'bar',
            'title': 'Quarterly Revenue',
            'unit': r'$',
            'x': ['Q1', 'Q2', 'Q3', 'Q4'],
            'series': [
              {'name': 'Revenue', 'data': [100, 150, 120, 180]},
            ],
          },
        ],
      },
    ));
    await tester.pumpAndSettle();

    expect(find.byKey(const ValueKey('genui_chart_tip')), findsNothing);

    final canvas = find.byKey(const ValueKey('genui_bar_chart_canvas'));
    final rect = tester.getRect(canvas);
    final plotWidth = rect.width - 8; // left=4, right=width-4
    final slot = (plotWidth / 4).clamp(0.0, 96.0);
    final start = (plotWidth - slot * 4) / 2;
    double barCenterX(int i) => rect.left + 4 + start + slot * (i + 0.5);
    final tapY = rect.top + rect.height * 0.5;

    // Tap first bar -> opens tip with Q1 and $100
    await tester.tapAt(Offset(barCenterX(0), tapY));
    await tester.pumpAndSettle();
    final tip = find.byKey(const ValueKey('genui_chart_tip'));
    expect(tip, findsOneWidget);
    expect(find.descendant(of: tip, matching: find.text('Q1')), findsOneWidget);
    expect(find.descendant(of: tip, matching: find.text('Revenue')), findsOneWidget);
    expect(find.descendant(of: tip, matching: find.text(r'$100')), findsOneWidget);

    // Tap second bar -> moves tip to Q2 and $150
    await tester.tapAt(Offset(barCenterX(1), tapY));
    await tester.pumpAndSettle();
    expect(tip, findsOneWidget);
    expect(find.descendant(of: tip, matching: find.text('Q2')), findsOneWidget);
    expect(find.descendant(of: tip, matching: find.text(r'$150')), findsOneWidget);

    // Tap same bar again -> dismisses tip
    await tester.tapAt(Offset(barCenterX(1), tapY));
    await tester.pumpAndSettle();
    expect(tip, findsNothing);

    // Reopen, then tap outside the canvas (chart title) -> dismisses tip
    await tester.tapAt(Offset(barCenterX(2), tapY));
    await tester.pumpAndSettle();
    expect(tip, findsOneWidget);
    await tester.tap(find.text('Quarterly Revenue'));
    await tester.pumpAndSettle();
    expect(tip, findsNothing);
    expect(tester.takeException(), isNull);
  });

  testWidgets('line chart tap-to-value card shows change since start and dismisses', (tester) async {
    await tester.pumpWidget(_app(
      id: 'line-tap-tip',
      load: (_) async => {
        'blocks': [
          {
            'type': 'chart',
            'kind': 'line',
            'title': 'Active Users',
            'x': ['Jan', 'Feb', 'Mar', 'Apr'],
            'series': [
              {'name': 'Users', 'data': [100, 120, 110, 150]},
            ],
          },
        ],
      },
    ));
    await tester.pumpAndSettle();

    final canvas = find.byKey(const ValueKey('genui_line_chart_canvas'));
    final rect = tester.getRect(canvas);
    final tip = find.byKey(const ValueKey('genui_chart_tip'));
    expect(tip, findsNothing);

    // Tap near the start point -> shows card without "since start" note
    await tester.tapAt(Offset(rect.left + 14, rect.top + rect.height * 0.5));
    await tester.pumpAndSettle();
    expect(tip, findsOneWidget);
    expect(find.descendant(of: tip, matching: find.text('Jan')), findsOneWidget);
    expect(find.descendant(of: tip, matching: find.text('100')), findsOneWidget);
    expect(find.descendant(of: tip, matching: find.textContaining('since start')), findsNothing);

    // Tap further right (middle/end) -> shows card with ▲ % since start note
    await tester.tapAt(Offset(rect.right - 60, rect.top + rect.height * 0.5));
    await tester.pumpAndSettle();
    expect(tip, findsOneWidget);
    expect(find.descendant(of: tip, matching: find.text('Apr')), findsOneWidget);
    expect(find.descendant(of: tip, matching: find.text('150')), findsOneWidget);
    expect(find.descendant(of: tip, matching: find.text('▲ 50.0% since start')), findsOneWidget);

    // Tap same spot again -> dismisses
    await tester.tapAt(Offset(rect.right - 60, rect.top + rect.height * 0.5));
    await tester.pumpAndSettle();
    expect(tip, findsNothing);

    // Reopen then tap outside -> dismisses
    await tester.tapAt(Offset(rect.right - 60, rect.top + rect.height * 0.5));
    await tester.pumpAndSettle();
    expect(tip, findsOneWidget);
    await tester.tap(find.text('Active Users'));
    await tester.pumpAndSettle();
    expect(tip, findsNothing);
    expect(tester.takeException(), isNull);
  });

  testWidgets('multi-series line chart tap card lists each series with palette colours', (tester) async {
    await tester.pumpWidget(_app(
      id: 'multi-line-tap-tip',
      load: (_) async => {
        'blocks': [
          {
            'type': 'chart',
            'kind': 'line',
            'title': 'Cash Flow',
            'x': ['Jan', 'Feb', 'Mar'],
            'series': [
              {'name': 'Inflow', 'data': [100, 120, 140]},
              {'name': 'Outflow', 'data': [80, 90, 100]},
            ],
          },
        ],
      },
    ));
    await tester.pumpAndSettle();

    final canvas = find.byKey(const ValueKey('genui_line_chart_canvas'));
    final rect = tester.getRect(canvas);
    await tester.tapAt(Offset(rect.left + rect.width * 0.5, rect.top + rect.height * 0.5));
    await tester.pumpAndSettle();

    final tip = find.byKey(const ValueKey('genui_chart_tip'));
    expect(tip, findsOneWidget);
    expect(find.descendant(of: tip, matching: find.text('Inflow')), findsOneWidget);
    expect(find.descendant(of: tip, matching: find.text('Outflow')), findsOneWidget);
    // Single-series change-since-start note is omitted for multi-series charts.
    expect(find.descendant(of: tip, matching: find.textContaining('since start')), findsNothing);

    final swatches = tester
        .widgetList<Container>(find.descendant(of: tip, matching: find.byType(Container)))
        .where((c) => c.decoration is BoxDecoration && (c.decoration as BoxDecoration).color != null)
        .map((c) => (c.decoration as BoxDecoration).color)
        .toList();
    expect(swatches, containsAll([const Color(0xFF4F7CFF), const Color(0xFFF59E0B)]));
    expect(tester.takeException(), isNull);
  });

  testWidgets('formats chart numbers with thousands separators across chart kinds', (tester) async {
    // Bar chart: headline and tap-to-value tooltip
    await tester.pumpWidget(_app(
      id: 'thousands-bar',
      load: (_) async => {
        'blocks': [
          {
            'type': 'chart',
            'kind': 'bar',
            'title': 'Sales',
            'x': ['Q1', 'Q2'],
            'series': [
              {'name': 'Revenue', 'data': [1400, 12500.5]},
            ],
          },
        ],
      },
    ));
    await tester.pumpAndSettle();

    expect(find.text('12,500.5'), findsOneWidget);
    expect(find.text('12500.5'), findsNothing);

    final barCanvas = find.byKey(const ValueKey('genui_bar_chart_canvas'));
    final barRect = tester.getRect(barCanvas);
    final plotWidth = barRect.width - 8;
    final slot = (plotWidth / 2).clamp(0.0, 96.0);
    final start = (plotWidth - slot * 2) / 2;
    await tester.tapAt(Offset(barRect.left + 4 + start + slot * 0.5, barRect.top + barRect.height * 0.5));
    await tester.pumpAndSettle();

    final barTip = find.byKey(const ValueKey('genui_chart_tip'));
    expect(find.descendant(of: barTip, matching: find.text('1,400')), findsOneWidget);
    expect(find.descendant(of: barTip, matching: find.text('1400')), findsNothing);

    // Horizontal bar chart
    await tester.pumpWidget(_app(
      id: 'thousands-hbar',
      load: (_) async => {
        'blocks': [
          {
            'type': 'chart',
            'kind': 'hbar',
            'title': 'Costs',
            'x': ['Infra', 'Ops'],
            'series': [
              {'name': 'Spend', 'data': [1400, 1234567]},
            ],
            'unit': r'$',
          },
        ],
      },
    ));
    await tester.pumpAndSettle();

    expect(find.text(r'$1,400'), findsOneWidget);
    expect(find.text(r'$1,234,567'), findsOneWidget);
    expect(find.text(r'$1400'), findsNothing);

    // Line chart: headline and tap-to-value tooltip
    await tester.pumpWidget(_app(
      id: 'thousands-line',
      load: (_) async => {
        'blocks': [
          {
            'type': 'chart',
            'kind': 'line',
            'title': 'Traffic',
            'x': ['Mon', 'Tue'],
            'series': [
              {'name': 'Visits', 'data': [1400, 2800]},
            ],
          },
        ],
      },
    ));
    await tester.pumpAndSettle();

    expect(find.text('2,800'), findsOneWidget);
    expect(find.text('2800'), findsNothing);

    final lineCanvas = find.byKey(const ValueKey('genui_line_chart_canvas'));
    final lineRect = tester.getRect(lineCanvas);
    await tester.tapAt(Offset(lineRect.left + 14, lineRect.top + lineRect.height * 0.5));
    await tester.pumpAndSettle();

    final lineTip = find.byKey(const ValueKey('genui_chart_tip'));
    expect(find.descendant(of: lineTip, matching: find.text('1,400')), findsOneWidget);
    expect(find.descendant(of: lineTip, matching: find.text('1400')), findsNothing);

    // Pie / donut legend values
    await tester.pumpWidget(_app(
      id: 'thousands-donut',
      load: (_) async => {
        'blocks': [
          {
            'type': 'chart',
            'kind': 'donut',
            'title': 'Allocation',
            'x': ['Bonds', 'Equities'],
            'series': [
              {'name': 'Amount', 'data': [1400, 3600]},
            ],
          },
        ],
      },
    ));
    await tester.pumpAndSettle();

    expect(find.text('1,400'), findsOneWidget);
    expect(find.text('3,600'), findsOneWidget);
    expect(find.text('1400'), findsNothing);
    expect(find.text('3600'), findsNothing);
    expect(tester.takeException(), isNull);
  });
}
