import 'dart:async';

import 'package:flutter/material.dart';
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
}
