import 'dart:math' as math;

import 'package:flutter/material.dart';
import 'package:intl/intl.dart' hide TextDirection;
import 'package:url_launcher/url_launcher.dart';

import 'render_contract.dart';

/// Renders a Hermes GenUI board. [markdown] is a trusted, local renderer; it
/// must not itself fetch resources or execute links.
class GenuiBoard extends StatefulWidget {
  const GenuiBoard({
    super.key,
    required this.id,
    required this.loadBoard,
    required this.markdown,
    this.loadMarkdown,
    this.onIntent,
  });

  final String id;
  final Future<Map<String, dynamic>> Function(String) loadBoard;
  final Widget Function(String) markdown;
  final Future<String> Function(String)? loadMarkdown;
  final Future<void> Function(String)? onIntent;

  @override
  State<GenuiBoard> createState() => _GenuiBoardState();
}

class _GenuiBoardState extends State<GenuiBoard> {
  late Future<Map<String, dynamic>> _board;
  String? _actionError;
  int _generation = 0;
  final Stopwatch _clock = Stopwatch()..start();
  int? _lastAcceptedAt;
  bool _inFlight = false;
  bool _fallbackLoading = false;
  int _fallbackGeneration = 0;
  String? _fallbackText;
  String? _fallbackError;

  @override
  void initState() {
    super.initState();
    _load();
  }

  void _load() {
    _generation++;
    _actionError = null;
    _clearFallback();
    _board = Future.sync(() => widget.loadBoard(widget.id));
  }

  void _clearFallback() {
    _fallbackGeneration++;
    _fallbackLoading = false;
    _fallbackText = null;
    _fallbackError = null;
  }

  @override
  void didUpdateWidget(covariant GenuiBoard oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.id != widget.id || oldWidget.loadBoard != widget.loadBoard) {
      _load();
    } else if (oldWidget.loadMarkdown != widget.loadMarkdown) {
      _clearFallback();
    }
  }

  Future<void> _loadFallback() async {
    if (_fallbackLoading) return;
    final load = widget.loadMarkdown;
    if (load == null) {
      setState(() => _fallbackError = 'Plain-text fallback unavailable.');
      return;
    }
    final generation = _fallbackGeneration;
    setState(() {
      _fallbackLoading = true;
      _fallbackError = null;
    });
    try {
      final result = await load(widget.id);
      if (mounted && generation == _fallbackGeneration) {
        setState(() {
          _fallbackLoading = false;
          _fallbackText = result.isEmpty
              ? null
              : result.length > 12000
                  ? '${result.substring(0, 12000)}…'
                  : result;
          _fallbackError = result.isEmpty ? 'Plain-text fallback unavailable.' : null;
        });
      }
    } catch (_) {
      if (mounted && generation == _fallbackGeneration) {
        setState(() {
          _fallbackLoading = false;
          _fallbackError = 'Could not load plain-text fallback.';
        });
      }
    }
  }

  String _safeFallback(String value) {
    const limit = 12000;
    final bounded = value.length > limit ? '${value.substring(0, limit)}…' : value;
    const replacements = {
      '[': '［', ']': '］', '<': '＜', '>': '＞', '!': '！',
      ':': '：', '/': '／', '\\': '＼', '@': '＠', '.': '．',
    };
    return bounded.replaceAllMapped(
      RegExp(r'[\[\]<>!:./\\@]'),
      (match) => replacements[match[0]]!,
    );
  }

  Future<void> _send(String message) async {
    final now = _clock.elapsedMilliseconds;
    if (_inFlight ||
        (_lastAcceptedAt != null && now - _lastAcceptedAt! < intentThrottleMs)) {
      setState(() => _actionError = 'Message refused: please wait before sending again.');
      return;
    }
    _inFlight = true;
    final generation = _generation;
    final deliver = widget.onIntent;
    try {
      final confirmed = await showDialog<bool>(
        context: context,
        builder: (context) => AlertDialog(
          title: const Text('Send this message?'),
          content: SingleChildScrollView(child: SelectableText(message.trim())),
          actions: [
            TextButton(
              onPressed: () => Navigator.pop(context, false),
              child: const Text('Cancel'),
            ),
            TextButton(
              onPressed: () => Navigator.pop(context, true),
              child: const Text('Send'),
            ),
          ],
        ),
      );
      if (!mounted ||
          generation != _generation ||
          confirmed != true ||
          deliver == null ||
          deliver != widget.onIntent) {
        return;
      }
      _lastAcceptedAt = _clock.elapsedMilliseconds;
      await deliver(message.trim());
      if (mounted && generation == _generation && _actionError != null) {
        setState(() => _actionError = null);
      }
    } catch (_) {
      if (mounted && generation == _generation) {
        setState(() => _actionError = 'Message refused: could not send message.');
      }
    } finally {
      _inFlight = false;
    }
  }

  @override
  Widget build(BuildContext context) {
    return FutureBuilder<Map<String, dynamic>>(
      future: _board,
      builder: (context, snapshot) {
        if (snapshot.connectionState != ConnectionState.done) {
          return const Center(child: CircularProgressIndicator());
        }
        if (snapshot.hasError || snapshot.data?['blocks'] is! List) {
          return const Text('Could not load board.');
        }
        final renderer = _BoardRenderer(
          context,
          widget.markdown,
          widget.onIntent == null ? null : _send,
          boardGeneration: _generation,
        );
        final board = snapshot.data!;
        final content = renderer.blocks(board['blocks'], 0);
        return Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          mainAxisSize: MainAxisSize.min,
          children: [
            ...content,
            if (board['follow_ups'] != null)
              renderer.actions(board['follow_ups']),
            if (renderer.hasUnsupported) ...[
              OutlinedButton(
                onPressed: _fallbackLoading ? null : _loadFallback,
                child: const Text('Load plain-text fallback'),
              ),
              if (_fallbackLoading) const Text('Loading plain-text fallback…'),
              if (_fallbackError != null) Text(_fallbackError!),
              if (_fallbackText != null) widget.markdown(_safeFallback(_fallbackText!)),
            ],
            if (_actionError != null) Text(_actionError!),
          ],
        );
      },
    );
  }
}

class _BoardRenderer {
  _BoardRenderer(
    this.context,
    this.markdown,
    this.send, {
    required this.boardGeneration,
  });

  final BuildContext context;
  final Widget Function(String) markdown;
  final Future<void> Function(String)? send;
  final int boardGeneration;
  static const int maxItems = 30;
  static const int maxDepth = 6;
  static const int maxText = 2000;
  int remaining = 200;
  int remainingTableCells = 1200;
  int tableIndex = 0;
  bool hasUnsupported = false;

  String text(Object? value, [int limit = maxText]) {
    if (value is! String && value is! num) return '';
    final s = value.toString();
    return s.length > limit ? '${s.substring(0, limit)}…' : s;
  }

  String first(Map block, List<String> keys) {
    for (final key in keys) {
      final value = text(block[key]);
      if (value.trim().isNotEmpty) return value;
    }
    return '';
  }

  List? firstList(Map block, List<String> keys) {
    for (final key in keys) {
      if (block[key] is List) return block[key] as List;
    }
    return null;
  }

  Widget prose(Object? value) {
    final s = text(value);
    // Keep potentially active markdown (links, images, HTML, autolinks) inert.
    if (RegExp(r'[\[\]<>!:./\\@]').hasMatch(s)) return Text(s);
    return markdown(s);
  }

  List<Widget> blocks(Object? value, int depth) {
    if (value is! List) return [const Text('Invalid block list.')];
    if (depth > maxDepth) return [const Text('Nested content omitted.')];
    final result = <Widget>[];
    var count = 0;
    for (final block in value) {
      if (count >= maxItems || remaining <= 0) {
        result.add(const Text('Additional content omitted.'));
        break;
      }
      count++;
      remaining--;
      result.add(Padding(
        padding: const EdgeInsets.symmetric(vertical: 4),
        child: render(block, depth),
      ));
    }
    return result;
  }

  Widget render(Object? raw, int depth) {
    if (raw is! Map) {
      hasUnsupported = true;
      return const Text('Unsupported block.');
    }
    final kind = text(raw['type'], 80);
    switch (kind) {
      case 'heading':
        return Text(text(raw['text']), style: Theme.of(context).textTheme.titleLarge);
      case 'text':
        return prose(raw['text']);
      case 'callout':
        return Card(
          child: Padding(
            padding: const EdgeInsets.all(12),
            child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
              if (first(raw, ['title']).isNotEmpty)
                Text(text(raw['title']), style: Theme.of(context).textTheme.titleMedium),
              prose(raw['text']),
            ]),
          ),
        );
      case 'divider':
        return const Divider();
      case 'stat':
        return stat(raw);
      case 'kpis':
        final items = raw['items'];
        if (items is! List) return fallback(raw);
        return Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
          for (final item in items.take(maxItems))
            item is Map ? stat(item) : const Text('Invalid stat.'),
          if (items.length > maxItems) const Text('Additional items omitted.'),
        ]);
      case 'list':
        return list(raw);
      case 'chart':
        return chart(raw);
      case 'table':
        return table(raw);
      case 'source':
        return source(raw);
      case 'button':
        return action(raw);
      case 'actions':
        return actions(raw['items']);
      case 'section':
      case 'row':
      case 'grid':
      case 'columns':
        final children = firstList(raw, ['children', 'items', 'blocks', 'content']);
        if (children == null) return fallback(raw);
        final contents = blocks(children, depth + 1);
        final title = first(raw, ['title', 'label']);
        if (kind == 'section' && raw['collapsed'] == true) {
          return ExpansionTile(
            title: Text(title.isEmpty ? 'Details' : title),
            children: contents,
          );
        }
        return Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
          if (title.isNotEmpty)
            Text(title, style: Theme.of(context).textTheme.titleMedium),
          ...contents,
        ]);
      case 'tabs':
        final tabs = raw['tabs'];
        if (tabs is! List) return fallback(raw);
        return Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
          for (final tab in tabs.take(maxItems))
            if (tab is Map)
              Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
                Text(first(tab, ['label']), style: Theme.of(context).textTheme.titleMedium),
                ...blocks(tab['children'], depth + 1),
              ])
            else
              const Text('Invalid tab.'),
          if (tabs.length > maxItems) const Text('Additional tabs omitted.'),
        ]);
      default:
        return fallback(raw);
    }
  }

  Widget stat(Map raw) {
    final label = first(raw, ['label', 'title']);
    final value = text(raw['value']);
    final unit = text(raw['unit'], 80);
    return Text('$label: ${value.isEmpty ? 'no data' : '$value${unit.isEmpty ? '' : ' $unit'}'}');
  }

  Widget list(Map raw) {
    final items = firstList(raw, ['items', 'rows']);
    if (items == null) return fallback(raw);
    final title = first(raw, ['title']);
    return Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
      if (title.isNotEmpty) Text(title, style: Theme.of(context).textTheme.titleMedium),
      for (var i = 0; i < items.length && i < maxItems; i++)
        listItem(items[i], i, raw['ranked'] == true),
      if (items.length > maxItems) const Text('Additional items omitted.'),
    ]);
  }

  Widget listItem(Object? item, int index, bool ranked) {
    final prefix = ranked ? '${index + 1}.' : '•';
    if (item is String) return Text('$prefix ${text(item)}');
    if (item is! Map) return Text('$prefix Unsupported item');
    final name = first(item, ['title', 'name', 'label', 'text']);
    final subtitle = first(item, ['subtitle']);
    final value = first(item, ['value', 'price', 'rating', 'score', 'meta', 'badge']);
    return Text('$prefix $name${subtitle.isEmpty ? '' : ' — $subtitle'}${value.isEmpty ? '' : ' · $value'}');
  }

  Widget chart(Map raw) {
    final chartKind = text(raw['kind'], 80).trim().toLowerCase();
    final normalized = chartKind.replaceAll(RegExp(r'[\s_-]'), '');
    if (normalized == 'bar' ||
        normalized == 'hbar' ||
        normalized == 'horizontalbar' ||
        normalized == 'barh' ||
        normalized == 'line') {
      return _xyChart(raw, normalized);
    }
    if (chartKind != 'pie' && chartKind != 'donut') return fallback(raw);
    final rawX = raw['x'];
    final rawSeries = raw['series'];
    if (rawX is! List || rawSeries is! List || rawSeries.isEmpty) {
      return fallback(raw);
    }
    final firstSeries = rawSeries.first;
    if (firstSeries is! Map) return fallback(raw);
    final rawData = firstSeries['data'];
    if (rawData is! List) return fallback(raw);

    final count = math.min(math.min(rawX.length, rawData.length), maxItems);
    final entries = <({String label, double value})>[];
    var total = 0.0;
    for (var i = 0; i < count; i++) {
      final rawValue = rawData[i];
      if (rawValue is! num || !rawValue.isFinite || rawValue <= 0) continue;
      final label = text(rawX[i]);
      final value = rawValue.toDouble();
      entries.add((label: label, value: value));
      total += value;
    }
    if (entries.isEmpty || total <= 0) return fallback(raw);

    final slices = <_PieSlice>[];
    if (entries.length > _piePalette.length) {
      final named = [
        for (var i = 0; i < entries.length; i++)
          if (entries[i].label != 'Other') (index: i, entry: entries[i]),
      ]..sort((a, b) {
          final cmp = b.entry.value.compareTo(a.entry.value);
          return cmp != 0 ? cmp : a.index.compareTo(b.index);
        });
      final keepCount = _piePalette.length - 1;
      final keepIndexes = <int>{
        for (var i = 0; i < keepCount && i < named.length; i++) named[i].index,
      };
      var otherValue = 0.0;
      for (final entry in entries) {
        if (entry.label == 'Other') otherValue += entry.value;
      }
      // The web reference keeps the top slices in input order
      // (`shown = slices.filter(s => kept.has(s))`) and assigns palette
      // colors by position, so replay the kept set through `entries`
      // instead of emitting them in sorted-descending order.
      var palettePos = 0;
      for (var i = 0; i < entries.length; i++) {
        if (keepIndexes.contains(i)) {
          slices.add(_PieSlice(
            label: entries[i].label,
            value: entries[i].value,
            color: _piePalette[palettePos++],
          ));
        } else if (entries[i].label != 'Other') {
          otherValue += entries[i].value;
        }
      }
      if (otherValue > 0) {
        slices.add(_PieSlice(
          label: 'Other',
          value: otherValue,
          color: _pieOtherColor,
        ));
      }
    } else {
      for (final entry in entries) {
        final color = entry.label == 'Other'
            ? _pieOtherColor
            : _piePalette[slices.length % _piePalette.length];
        slices.add(_PieSlice(label: entry.label, value: entry.value, color: color));
      }
    }

    final rawTitle = first(raw, ['title']);
    final seriesName = first(firstSeries, ['name']);
    final title = rawTitle.isNotEmpty
        ? rawTitle
        : (seriesName.isNotEmpty ? seriesName : 'Chart');
    final seriesUnit = text(firstSeries['unit'], 40).trim();
    final chartUnit = text(raw['unit'], 40).trim();
    final unit = seriesUnit.isNotEmpty ? seriesUnit : chartUnit;
    final rawHeight = raw['height'];
    final size = rawHeight is num && rawHeight.isFinite
        ? rawHeight.toDouble().clamp(120.0, 480.0)
        : 240.0;

    return _PieChartBlock(
      title: title,
      seriesName: seriesName,
      unit: unit,
      donut: chartKind == 'donut',
      size: size,
      total: total,
      slices: slices,
    );
  }

  Widget _xyChart(Map raw, String normalizedKind) {
    final rawX = raw['x'];
    final rawSeries = raw['series'];
    if (rawX is! List || rawX.isEmpty || rawSeries is! List || rawSeries.isEmpty) {
      return fallback(raw);
    }
    final isLine = normalizedKind == 'line';
    final pointCap = isLine ? 120 : maxItems;
    final xCount = math.min(rawX.length, pointCap);
    var xLabels = [for (var i = 0; i < xCount; i++) text(rawX[i])];
    final chartUnit = text(raw['unit'], 40).trim();

    final parsedSeries = <_XYSeries>[];
    for (final entry in rawSeries) {
      if (parsedSeries.length >= 3) break;
      if (entry is! Map || entry['data'] is! List) continue;
      final rawData = entry['data'] as List;
      final data = <double?>[
        for (var i = 0; i < xLabels.length; i++)
          () {
            if (i >= rawData.length) return null;
            final v = rawData[i];
            if (v is num && v.isFinite) return v.toDouble();
            return null;
          }(),
      ];
      final seriesName = first(entry, ['name']);
      final seriesUnit = text(entry['unit'], 40).trim();
      parsedSeries.add(_XYSeries(
        name: seriesName,
        data: data,
        unit: seriesUnit.isNotEmpty ? seriesUnit : chartUnit,
      ));
    }
    if (parsedSeries.isEmpty ||
        parsedSeries.every((s) => s.data.every((v) => v == null))) {
      return fallback(raw);
    }

    final requestedType = isLine
        ? 'line'
        : (normalizedKind == 'bar' ? 'bar' : 'hbar');
    final drawnKind = requestedType == 'bar'
        ? _kindToDrawBar(xLabels, parsedSeries.length)
        : requestedType;

    var finalSeries = parsedSeries;
    if (raw['sortDesc'] == true && (drawnKind == 'bar' || drawnKind == 'hbar')) {
      final firstData = parsedSeries.first.data;
      final order = [for (var i = 0; i < xLabels.length; i++) i]
        ..sort((a, b) {
          final av = firstData[a];
          final bv = firstData[b];
          if (av == null && bv == null) return a.compareTo(b);
          if (av == null) return 1;
          if (bv == null) return -1;
          final cmp = bv.compareTo(av);
          return cmp != 0 ? cmp : a.compareTo(b);
        });
      xLabels = [for (final i in order) xLabels[i]];
      finalSeries = [
        for (final s in parsedSeries)
          _XYSeries(
            name: s.name,
            unit: s.unit,
            data: [for (final i in order) s.data[i]],
          ),
      ];
    }

    final rawTitle = first(raw, ['title']);
    final firstSeriesName = finalSeries.first.name;
    final title = rawTitle.isNotEmpty
        ? rawTitle
        : (firstSeriesName.isNotEmpty ? firstSeriesName : 'Chart');
    final rawHeight = raw['height'];
    final defaultHeight = drawnKind == 'line' ? 220.0 : 210.0;
    final height = rawHeight is num && rawHeight.isFinite
        ? rawHeight.toDouble().clamp(120.0, 480.0)
        : defaultHeight;
    final caveat = _clipCaption(raw['caveat'], 120);
    final source = _clipCaption(raw['source'], 120);
    final rawXLabel = _clipCaption(raw['xLabel'], 40);
    final rawYLabel = _clipCaption(raw['yLabel'], 40);
    final xLabel = drawnKind == 'hbar' ? (rawXLabel ?? rawYLabel) : rawXLabel;
    final yLabel = drawnKind == 'hbar' ? null : rawYLabel;
    final showFigure = raw['figure'] is bool ? raw['figure'] as bool : true;
    final changeTone = drawnKind == 'line' &&
        raw['tone'] == 'change' &&
        finalSeries.length == 1;
    final stepped = raw['stepped'] == true;

    final spec = _XYChartSpec(
      kind: drawnKind,
      title: title,
      x: xLabels,
      series: finalSeries,
      unit: chartUnit,
      height: height,
      caveat: caveat,
      source: source,
      xLabel: xLabel,
      yLabel: yLabel,
      showFigure: showFigure,
      changeTone: changeTone,
      stepped: stepped,
    );

    switch (drawnKind) {
      case 'hbar':
        return _HBarChartBlock(spec: spec);
      case 'bar':
        return _BarChartBlock(spec: spec);
      default:
        return _LineChartBlock(spec: spec);
    }
  }

  Widget table(Map raw) {
    final columns = raw['columns'];
    final rows = raw['rows'];
    if (columns is! List || columns.isEmpty || rows is! List) return fallback(raw);
    final cols = columns.take(8).toList();
    final rowCount = (remainingTableCells ~/ cols.length).clamp(0, maxItems);
    final visibleRows = rows.take(rowCount).toList();
    remainingTableCells -= visibleRows.length * cols.length;
    final omitted = columns.length > 8 || rows.length > visibleRows.length;
    if (omitted) hasUnsupported = true;
    final title = first(raw, ['caption', 'title']);
    String cell(Object? value) {
      if (value is Map) return text(value['text'] ?? value['value']);
      return value == null ? '–' : text(value);
    }

    if (cols.every((col) => col is Map)) {
      final locale = Localizations.localeOf(context).toString();
      final parsedCols = [
        for (final col in cols.cast<Map>())
          _TableColumn(
            id: col['id'],
            label: first(col, ['label', 'title', 'name', 'id']),
            kind: text(col['kind'], 40).trim().toLowerCase(),
            unit: text(col['unit'], 12).trim(),
            align: _parseTableAlign(col['align']),
            tone: _parseTableTone(col['tone']),
            max: _parsePositiveMax(col['max']),
          ),
      ];
      final parsedRows = [
        for (final row in visibleRows)
          () {
            final rowSources = row is Map
                ? _readTableSources(row['sources'] ?? row['sourceIds'])
                : const <_TableSource>[];
            return _TableRow(
              cells: [
                for (var i = 0; i < parsedCols.length; i++)
                  () {
                    final col = parsedCols[i];
                    final rawCell = _lookupStructuredCell(row, col, i);
                    if (col.kind == 'sources') {
                      final cellSources = _readTableSources(
                        rawCell is List
                            ? rawCell
                            : rawCell != null
                                ? [rawCell]
                                : const [],
                      );
                      final sources = cellSources.isNotEmpty
                          ? cellSources
                          : rowSources;
                      final display = sources.isEmpty
                          ? '–'
                          : sources.map((s) => s.label).join(', ');
                      return _TableCellData(
                        display: display,
                        sortKey: _parseSortKey(null, display, col.kind),
                        sources: sources,
                      );
                    }
                    final display = _formatTableCell(
                      rawCell,
                      col,
                      cell,
                      locale: locale,
                    );
                    final rawValue = rawCell is Map ? rawCell['value'] ?? rawCell['number'] : rawCell;
                    double? numericValue;
                    if (rawValue is num && rawValue.isFinite) {
                      numericValue = rawValue.toDouble();
                    } else if (rawValue is String &&
                        (col.kind == 'number' ||
                            col.kind == 'currency' ||
                            col.kind == 'percent' ||
                            col.kind == 'bar')) {
                      numericValue = _parseNumeric(rawValue);
                    }
                    final url = rawCell is Map
                        ? _safeHttpUrl(rawCell['url'] ?? rawCell['href'])
                        : null;
                    final tone = rawCell is Map
                        ? _parseTableTone(rawCell['tone'])
                        : null;
                    return _TableCellData(
                      display: display,
                      sortKey: _parseSortKey(rawCell, display, col.kind),
                      numericValue: numericValue,
                      url: url,
                      tone: tone,
                    );
                  }(),
              ],
            );
          }(),
      ];
      final aggregates = _readTableAggregates(raw['aggregates'], parsedCols);
      return _SortableTable(
        key: ValueKey('genui_table_${boardGeneration}_${tableIndex++}'),
        title: title,
        columns: parsedCols,
        rows: parsedRows,
        aggregates: aggregates,
        omitted: omitted,
      );
    }

    return Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
      if (title.isNotEmpty) Text(title, style: Theme.of(context).textTheme.titleMedium),
      SingleChildScrollView(
        scrollDirection: Axis.horizontal,
        child: DataTable(
          columns: [
            for (final col in cols)
              DataColumn(label: Text(col is Map ? first(col, ['label', 'id']) : text(col))),
          ],
          rows: [
            for (final row in visibleRows)
              DataRow(cells: [
                for (var i = 0; i < cols.length; i++)
                  DataCell(Text(cell(
                    row is List
                        ? (i < row.length ? row[i] : '')
                        : row is Map
                            ? (cols[i] is Map
                                ? (row['cells'] is Map ? (row['cells'] as Map)[(cols[i] as Map)['id']] : row[(cols[i] as Map)['id']])
                                : row[cols[i]])
                            : '',
                  ))),
              ]),
          ],
        ),
      ),
      if (omitted)
        const Text('Additional table data omitted.'),
    ]);
  }

  bool safeMessage(Object? value) {
    if (value is! String || value.length > maxText ||
        value.trim().isEmpty || value.trim().length > maxIntentLength) {
      return false;
    }
    // Refuse control and Unicode format characters, including invisible
    // prefixes that can hide commands from a visual inspection.
    for (final c in value.runes) {
      if (c <= 0x1f || (c >= 0x7f && c <= 0x9f) ||
          c == 0xad || (c >= 0x600 && c <= 0x605) || c == 0x61c ||
          c == 0x6dd || c == 0x70f || (c >= 0x890 && c <= 0x891) ||
          c == 0x8e2 || c == 0x180e || (c >= 0x200b && c <= 0x200f) ||
          (c >= 0x202a && c <= 0x202e) || (c >= 0x2060 && c <= 0x206f) ||
          c == 0xfeff || (c >= 0xfff9 && c <= 0xfffb) || c == 0x110bd ||
          c == 0x110cd || (c >= 0x13430 && c <= 0x1343f) ||
          (c >= 0x1bca0 && c <= 0x1bca3) || (c >= 0x1d173 && c <= 0x1d17a) ||
          c == 0xe0001 || (c >= 0xe0020 && c <= 0xe007f)) {
        return false;
      }
    }
    final s = value.trim();
    return !RegExp(r'^[/@!]|@\w[\w-]*:|@(?:diff|staged)\b', caseSensitive: false).hasMatch(s);
  }

  Widget source(Map raw) {
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    final captionStyle = theme.textTheme.bodySmall?.copyWith(
      fontSize: 11.5,
      color: scheme.onSurfaceVariant,
    );
    final title = text(raw['title'], 80).trim();

    // Structured list form (mirrors web/src/blocks/source/read.ts & Source.tsx).
    final rawItems = raw['items'];
    if (rawItems is List && rawItems.isNotEmpty) {
      final items = <_SourceBlockItem>[];
      for (final entry in rawItems) {
        if (items.length >= 32) break;
        if (entry is! Map) continue;
        final label = text(entry['label'], 80).trim();
        if (label.isEmpty) continue;
        final url = _safeHttpUrl(entry['url']);
        final rawKind = entry['kind'] is String
            ? (entry['kind'] as String).trim().toLowerCase()
            : '';
        final kind = _sourceBlockKinds.contains(rawKind) ? rawKind : null;
        final rawAccessed = entry['accessed'] is String
            ? (entry['accessed'] as String).trim()
            : '';
        final accessedMatch = _sourceAccessedDate.firstMatch(rawAccessed);
        final accessed = accessedMatch?.group(1);
        final note = text(entry['note'], 160).trim();
        items.add(_SourceBlockItem(
          label: label,
          url: url,
          kind: kind,
          accessed: accessed,
          note: note.isEmpty ? null : note,
        ));
      }
      if (items.isNotEmpty) {
        return Padding(
          key: const ValueKey('genui_source_block'),
          padding: const EdgeInsets.symmetric(vertical: 2),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            mainAxisSize: MainAxisSize.min,
            children: [
              if (title.isNotEmpty)
                Padding(
                  padding: const EdgeInsets.only(bottom: 4),
                  child: Row(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      Icon(
                        Icons.source_outlined,
                        size: 14,
                        color: scheme.onSurfaceVariant,
                      ),
                      const SizedBox(width: 4),
                      Flexible(
                        child: Text(
                          title,
                          style: captionStyle?.copyWith(
                            fontWeight: FontWeight.w600,
                            color: scheme.onSurface,
                          ),
                        ),
                      ),
                    ],
                  ),
                ),
              for (var i = 0; i < items.length; i++)
                _buildSourceItemRow(items[i], i, captionStyle, scheme),
            ],
          ),
        );
      }
    }

    // Single-line / legacy `sources` list form.
    final namedNames = <String>[];
    String? firstSourceUrl;
    final rawSources = raw['sources'];
    if (rawSources is List) {
      for (final entry in rawSources) {
        if (entry is Map) {
          final name = first(entry, const ['name', 'title', 'label']);
          if (name.isNotEmpty) {
            namedNames.add(text(name, 80).trim());
          }
          firstSourceUrl ??= _safeHttpUrl(entry['url']);
        } else if (entry is String && entry.trim().isNotEmpty) {
          namedNames.add(text(entry, 80).trim());
        }
      }
    }

    var body = text(raw['text'], 500).trim();
    if (body.isEmpty) body = text(raw['caption'], 500).trim();
    if (body.isEmpty && namedNames.isNotEmpty) body = namedNames.join(' · ');
    if (body.isEmpty) body = text(raw['label'], 500).trim();
    if (body.isEmpty) body = title;
    if (body.isEmpty) {
      return const SizedBox.shrink(key: ValueKey('genui_source_block'));
    }

    final url = _safeHttpUrl(raw['url']) ?? firstSourceUrl;
    final content = url != null
        ? InkWell(
            onTap: () => _openSafeTableLink(url),
            child: Text(
              body,
              style: captionStyle?.copyWith(
                decoration: TextDecoration.underline,
                decorationColor: scheme.onSurfaceVariant,
              ),
            ),
          )
        : Text(body, style: captionStyle);

    return Padding(
      key: const ValueKey('genui_source_block'),
      padding: const EdgeInsets.symmetric(vertical: 2),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Padding(
            padding: const EdgeInsets.only(top: 1, right: 5),
            child: Icon(
              url != null ? Icons.link : Icons.info_outline,
              size: 13.5,
              color: scheme.onSurfaceVariant,
            ),
          ),
          Expanded(child: content),
        ],
      ),
    );
  }

  Widget action(Object? raw) {
    if (raw is! Map) return const Text('Unsupported action.');
    final label = first(raw, ['label', 'text']);
    final message = raw['run'] ?? raw['ask'] ?? raw['message'];
    final enabled = label.isNotEmpty && safeMessage(message) && send != null;
    return OutlinedButton(
      onPressed: enabled ? () => send!(message as String) : null,
      child: Text(label.isEmpty ? 'Unsupported action' : label),
    );
  }

  Widget actions(Object? raw) {
    if (raw is! List) return const Text('Unsupported actions.');
    return Wrap(spacing: 8, runSpacing: 4, children: [
      for (final item in raw.take(maxItems)) action(item),
      if (raw.length > maxItems) const Text('Additional actions omitted.'),
    ]);
  }

  Widget fallback(Map raw) {
    hasUnsupported = true;
    final kind = text(raw['type'], 80);
    final description = first(raw, ['title', 'label', 'text', 'caption']);
    return Text('Unsupported block${kind.isEmpty ? '' : ': $kind'}${description.isEmpty ? '' : ' — $description'}');
  }
}

const _piePalette = <Color>[
  Color(0xFF4F7CFF),
  Color(0xFFF59E0B),
  Color(0xFF10B981),
  Color(0xFF8B5CF6),
  Color(0xFF06B6D4),
  Color(0xFFEF4444),
  Color(0xFF84CC16),
  Color(0xFFEC4899),
];

const _pieOtherColor = Color(0xFF9E9E9E);

class _PieSlice {
  const _PieSlice({
    required this.label,
    required this.value,
    required this.color,
  });

  final String label;
  final double value;
  final Color color;
}

class _PieChartBlock extends StatelessWidget {
  const _PieChartBlock({
    required this.title,
    required this.seriesName,
    required this.unit,
    required this.donut,
    required this.size,
    required this.total,
    required this.slices,
  });

  final String title;
  final String seriesName;
  final String unit;
  final bool donut;
  final double size;
  final double total;
  final List<_PieSlice> slices;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final valuesAreShares = unit == '%';
    final showSeriesHeader = seriesName.isNotEmpty && seriesName != title;

    Widget buildLegend() {
      return Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        mainAxisSize: MainAxisSize.min,
        children: [
          if (showSeriesHeader)
            Padding(
              padding: const EdgeInsets.only(bottom: 6),
              child: Text(seriesName, style: theme.textTheme.bodySmall),
            ),
          for (var i = 0; i < slices.length; i++)
            Padding(
              key: ValueKey('genui_pie_legend_row_$i'),
              padding: const EdgeInsets.symmetric(vertical: 3),
              child: Row(
                children: [
                  Container(
                    width: 12,
                    height: 12,
                    decoration: BoxDecoration(
                      color: slices[i].color,
                      borderRadius: BorderRadius.circular(3),
                    ),
                  ),
                  const SizedBox(width: 8),
                  Expanded(
                    child: Text(
                      slices[i].label,
                      overflow: TextOverflow.ellipsis,
                    ),
                  ),
                  const SizedBox(width: 8),
                  if (valuesAreShares)
                    Text(_formatChartValue(slices[i].value, '%'))
                  else ...[
                    Text(_formatChartValue(slices[i].value, unit)),
                    const SizedBox(width: 8),
                    Text(
                      _formatSharePct(slices[i].value / total),
                      style: theme.textTheme.bodySmall,
                    ),
                  ],
                ],
              ),
            ),
        ],
      );
    }

    return Card(
      child: Padding(
        padding: const EdgeInsets.all(12),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          mainAxisSize: MainAxisSize.min,
          children: [
            Text(title, style: theme.textTheme.titleMedium),
            const SizedBox(height: 12),
            LayoutBuilder(
              builder: (context, constraints) {
                final effectiveSize = math.min(size, constraints.maxWidth);
                final chartDrawing = SizedBox(
                  width: effectiveSize,
                  height: effectiveSize,
                  child: CustomPaint(
                    painter: _PieChartPainter(
                      slices: slices,
                      total: total,
                      donut: donut,
                    ),
                  ),
                );
                final sideBySide =
                    constraints.maxWidth >= 440 &&
                    constraints.maxWidth >= effectiveSize + 180;
                if (sideBySide) {
                  return Row(
                    crossAxisAlignment: CrossAxisAlignment.center,
                    children: [
                      chartDrawing,
                      const SizedBox(width: 16),
                      Expanded(child: buildLegend()),
                    ],
                  );
                }
                return Column(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    Center(child: chartDrawing),
                    const SizedBox(height: 12),
                    buildLegend(),
                  ],
                );
              },
            ),
          ],
        ),
      ),
    );
  }
}

class _PieChartPainter extends CustomPainter {
  const _PieChartPainter({
    required this.slices,
    required this.total,
    required this.donut,
  });

  // Geometry ratios matching PieChart.tsx (BOX=168, OUTER=80, HOLE=52).
  static const double _outerRatio = 80.0 / 168.0;
  static const double _holeRatio = 52.0 / 168.0;

  final List<_PieSlice> slices;
  final double total;
  final bool donut;

  @override
  void paint(Canvas canvas, Size size) {
    if (slices.isEmpty || total <= 0) return;
    final diameter = math.min(size.width, size.height);
    if (diameter <= 0) return;
    final center = Offset(size.width / 2, size.height / 2);
    final outerRadius = diameter * _outerRatio;
    final innerRadius = donut ? diameter * _holeRatio : 0.0;

    var startAngle = -math.pi / 2;
    const fullTurn = 2 * math.pi;

    for (final slice in slices) {
      final sweep = (slice.value / total) * fullTurn;
      if (sweep <= 0) continue;
      if (donut) {
        final ringWidth = outerRadius - innerRadius;
        final midRadius = innerRadius + ringWidth / 2;
        final paint = Paint()
          ..color = slice.color
          ..style = PaintingStyle.stroke
          ..strokeWidth = ringWidth
          ..strokeCap = StrokeCap.butt;
        if (sweep >= fullTurn - 1e-6) {
          canvas.drawCircle(center, midRadius, paint);
        } else {
          canvas.drawArc(
            Rect.fromCircle(center: center, radius: midRadius),
            startAngle,
            sweep,
            false,
            paint,
          );
        }
      } else {
        final paint = Paint()
          ..color = slice.color
          ..style = PaintingStyle.fill;
        if (sweep >= fullTurn - 1e-6) {
          canvas.drawCircle(center, outerRadius, paint);
        } else {
          canvas.drawArc(
            Rect.fromCircle(center: center, radius: outerRadius),
            startAngle,
            sweep,
            true,
            paint,
          );
        }
      }
      startAngle += sweep;
    }
  }

  @override
  bool shouldRepaint(covariant _PieChartPainter oldDelegate) {
    if (oldDelegate.donut != donut ||
        oldDelegate.total != total ||
        oldDelegate.slices.length != slices.length) {
      return true;
    }
    for (var i = 0; i < slices.length; i++) {
      if (oldDelegate.slices[i].value != slices[i].value ||
          oldDelegate.slices[i].color != slices[i].color) {
        return true;
      }
    }
    return false;
  }
}

const double _int64AbsBound = 9223372036854775808.0; // 2^63

// --- XY charts: bar, hbar and line (matching chart/chartData.ts, geometry.ts, layout.ts, hbarLayout.ts) ---

class _XYSeries {
  const _XYSeries({
    required this.name,
    required this.data,
    required this.unit,
  });

  final String name;
  final List<double?> data;
  final String unit;
}

class _XYChartSpec {
  const _XYChartSpec({
    required this.kind,
    required this.title,
    required this.x,
    required this.series,
    required this.unit,
    required this.height,
    this.caveat,
    this.source,
    this.xLabel,
    this.yLabel,
    required this.showFigure,
    required this.changeTone,
    required this.stepped,
  });

  final String kind; // 'bar' | 'hbar' | 'line'
  final String title;
  final List<String> x;
  final List<_XYSeries> series;
  final String unit;
  final double height;
  final String? caveat;
  final String? source;
  final String? xLabel;
  final String? yLabel;
  final bool showFigure;
  final bool changeTone;
  final bool stepped;

  String seriesUnit(int k) => series[k].unit.isNotEmpty ? series[k].unit : unit;

  String seriesLabel(int k) {
    final name = series[k].name;
    if (name.isNotEmpty) return name;
    return series.length == 1 ? 'Value' : 'Series ${k + 1}';
  }
}

const _monthPattern =
    r'(jan(uary)?|feb(ruary)?|mar(ch)?|apr(il)?|may|june?|july?|aug(ust)?|sep(t(ember)?)?|oct(ober)?|nov(ember)?|dec(ember)?)\.?';
const _yearPattern = r"('?\d{2}|\d{4})";
const _fyPattern = r'(fy\s*)?' + _yearPattern + r'([-/]\d{2,4})?';

final _orderedLabelPatterns = <RegExp>[
  RegExp(r'^-?\d+(\.\d+)?$', caseSensitive: false),
  RegExp('^$_monthPattern' r"(\s*[-'’/]?\s*" '$_yearPattern)?\$', caseSensitive: false),
  RegExp(r'^\d{1,2}\s+' + _monthPattern + r'(,?\s+' + _yearPattern + r')?$', caseSensitive: false),
  RegExp('^$_monthPattern' r'\s+\d{1,2}(,?\s+\d{4})?$', caseSensitive: false),
  RegExp(r'^q[1-4](\s*[-\x27\u2019]?\s*' + _fyPattern + r')?$', caseSensitive: false),
  RegExp('^$_fyPattern' r'\s*-?\s*q[1-4]$', caseSensitive: false),
  RegExp(r'^fy\s*' + _yearPattern + r'([-/]\d{2,4})?$', caseSensitive: false),
  RegExp(r'^\d{4}-\d{2}(-\d{2}([t ].*)?)?$', caseSensitive: false),
  RegExp(r'^\d{1,2}[/.-]\d{1,2}[/.-]\d{2,4}$', caseSensitive: false),
  RegExp(r'^(year|yr|month|week|wk|day|hour|hr)s?\s*\d+$', caseSensitive: false),
];

bool _isOrderedLabel(String label) {
  final t = label.trim();
  return _orderedLabelPatterns.any((re) => re.hasMatch(t));
}

String _kindToDrawBar(List<String> x, int seriesCount) {
  if (x.every(_isOrderedLabel)) return 'bar';
  final lieDown = x.any((label) => label.length > 12) ||
      (x.length >= 2 && x.length <= 3) ||
      (seriesCount == 1 && x.length >= 9);
  return lieDown ? 'hbar' : 'bar';
}

String? _clipCaption(Object? value, int maxLen) {
  if (value is! String) return null;
  final trimmed = value.trim();
  if (trimmed.isEmpty) return null;
  if (trimmed.length <= maxLen) return trimmed;
  return '${trimmed.substring(0, maxLen - 1).trimRight()}…';
}

Color _chartSeriesColor(int index) => _piePalette[index % _piePalette.length];

Color _chartGoodColor() => _piePalette[2]; // emerald green from chart palette
Color _chartWarnColor() => _piePalette[1]; // amber/orange from chart palette

double _approxTextWidth(String s, [double fontSize = 11]) =>
    s.length * fontSize * 0.6;

List<int> _xLabelsShown(int n, double step, double minGap) {
  if (n <= 1 || step <= 0) return const [0];
  final every = math.max(1, (minGap / step).ceil());
  return [for (var i = 0; i < n; i += every) i];
}

({double slot, double bar, double start}) _columnLayout(
  double plotWidth,
  int n,
  int seriesCount,
) {
  final slot = math.min(plotWidth / math.max(n, 1), 96.0);
  final wanted = ((slot * 0.6) / seriesCount).clamp(14.0, 56.0);
  final bar = math.min(wanted, (slot * 0.9) / seriesCount);
  return (slot: slot, bar: bar, start: (plotWidth - slot * n) / 2);
}

({double min, double max}) _scaleFor(List<double> values, bool fromZero) {
  if (values.isEmpty) return (min: 0.0, max: 1.0);
  var lo = values.first;
  var hi = values.first;
  for (final v in values) {
    if (v < lo) lo = v;
    if (v > hi) hi = v;
  }
  if (fromZero) lo = math.min(0.0, lo);
  final span = hi - lo;
  final pad = (span != 0 ? span : (hi.abs() != 0 ? hi.abs() : 1.0)) * 0.08;
  final startsAtZero = fromZero && lo >= 0;
  return (min: startsAtZero ? 0.0 : lo - pad, max: hi + pad);
}

List<double> _niceTicks(double lo, double hi, [int steps = 3]) {
  if (lo == hi) {
    lo -= 1;
    hi += 1;
  }
  final raw = (hi - lo) / steps;
  final power = math.pow(10, (math.log(raw) / math.ln10).floor()).toDouble();
  var factor = 10.0;
  for (final f in const [1.0, 2.0, 2.5, 5.0]) {
    if (raw / power <= f) {
      factor = f;
      break;
    }
  }
  final step = power * factor;
  final start = (lo / step).floor();
  final end = (hi / step).ceil();
  return [
    for (var k = start; k <= end; k++)
      double.parse((k * step).toStringAsFixed(10)),
  ];
}

({double? first, int last}) _seriesEnds(List<double?> data) {
  double? first;
  for (final v in data) {
    if (v != null) {
      first = v;
      break;
    }
  }
  var last = data.length - 1;
  while (last >= 0 && data[last] == null) {
    last--;
  }
  return (first: first, last: last);
}

double? _changePct(List<double?> data) {
  final values = [for (final v in data) ?v];
  if (values.length < 2 || values.first == 0) return null;
  return ((values.last - values.first) / values.first.abs()) * 100;
}

List<({int from, List<Offset> pts})> _lineRuns(List<Offset?> pts) {
  final runs = <({int from, List<Offset> pts})>[];
  List<Offset>? current;
  for (var i = 0; i < pts.length; i++) {
    final p = pts[i];
    if (p == null) {
      current = null;
      continue;
    }
    if (current == null) {
      current = <Offset>[];
      runs.add((from: i, pts: current));
    }
    current.add(p);
  }
  return runs;
}

List<double> _spreadLabels(List<double> ys, {double gap = 14, double bottom = double.infinity}) {
  if (ys.isEmpty) return const [];
  final order = [for (var i = 0; i < ys.length; i++) i]
    ..sort((a, b) => ys[a].compareTo(ys[b]));
  final placed = [for (final i in order) ys[i]];
  for (var k = 1; k < placed.length; k++) {
    if (placed[k] < placed[k - 1] + gap) {
      placed[k] = placed[k - 1] + gap;
    }
  }
  if (placed.last > bottom) {
    placed[placed.length - 1] = bottom;
    for (var k = placed.length - 2; k >= 0; k--) {
      if (placed[k] > placed[k + 1] - gap) {
        placed[k] = placed[k + 1] - gap;
      }
    }
  }
  final out = List<double>.filled(ys.length, 0);
  for (var k = 0; k < order.length; k++) {
    out[order[k]] = placed[k];
  }
  return out;
}

Path _buildLinePath(List<Offset> pts, {required bool stepped}) {
  final path = Path();
  if (pts.isEmpty) return path;
  path.moveTo(pts.first.dx, pts.first.dy);
  if (stepped) {
    for (var i = 1; i < pts.length; i++) {
      path.lineTo(pts[i].dx, pts[i - 1].dy);
      path.lineTo(pts[i].dx, pts[i].dy);
    }
    return path;
  }
  if (pts.length > 12) {
    for (var i = 0; i < pts.length - 1; i++) {
      final p0 = i > 0 ? pts[i - 1] : pts[i];
      final p1 = pts[i];
      final p2 = pts[i + 1];
      final p3 = i + 2 < pts.length ? pts[i + 2] : p2;
      path.cubicTo(
        p1.dx + (p2.dx - p0.dx) / 6,
        p1.dy + (p2.dy - p0.dy) / 6,
        p2.dx - (p3.dx - p1.dx) / 6,
        p2.dy - (p3.dy - p1.dy) / 6,
        p2.dx,
        p2.dy,
      );
    }
    return path;
  }
  for (var i = 1; i < pts.length; i++) {
    path.lineTo(pts[i].dx, pts[i].dy);
  }
  return path;
}

Path _buildBarPath(double x, double width, double base, double end, {double radius = 4}) {
  final height = (base - end).abs();
  final r = math.min(radius, math.min(width / 2, height));
  final toward = end < base ? 1.0 : -1.0;
  final x2 = x + width;
  return Path()
    ..moveTo(x, base)
    ..lineTo(x, end + toward * r)
    ..quadraticBezierTo(x, end, x + r, end)
    ..lineTo(x2 - r, end)
    ..quadraticBezierTo(x2, end, x2, end + toward * r)
    ..lineTo(x2, base)
    ..close();
}

void _drawDashedLine(
  Canvas canvas,
  Offset p1,
  Offset p2,
  Paint paint, {
  double dash = 3,
  double gap = 3,
}) {
  final dx = p2.dx - p1.dx;
  final dy = p2.dy - p1.dy;
  final distance = math.sqrt(dx * dx + dy * dy);
  if (distance <= 0) return;
  final ux = dx / distance;
  final uy = dy / distance;
  var pos = 0.0;
  while (pos < distance) {
    final end = math.min(pos + dash, distance);
    canvas.drawLine(
      Offset(p1.dx + ux * pos, p1.dy + uy * pos),
      Offset(p1.dx + ux * end, p1.dy + uy * end),
      paint,
    );
    pos += dash + gap;
  }
}

Widget _buildChartLegend(_XYChartSpec spec) {
  return Padding(
    padding: const EdgeInsets.only(top: 8),
    child: Wrap(
      spacing: 12,
      runSpacing: 4,
      children: [
        for (var k = 0; k < spec.series.length; k++)
          Row(
            key: ValueKey('genui_chart_legend_$k'),
            mainAxisSize: MainAxisSize.min,
            children: [
              Container(
                width: 10,
                height: 10,
                decoration: BoxDecoration(
                  color: _chartSeriesColor(k),
                  shape: BoxShape.circle,
                ),
              ),
              const SizedBox(width: 6),
              Text(spec.seriesLabel(k), style: const TextStyle(fontSize: 12)),
            ],
          ),
      ],
    ),
  );
}

Widget _buildChartFooter(_XYChartSpec spec, ThemeData theme) {
  final captionStyle = theme.textTheme.bodySmall;
  return Column(
    crossAxisAlignment: CrossAxisAlignment.stretch,
    mainAxisSize: MainAxisSize.min,
    children: [
      if (spec.series.length > 1) _buildChartLegend(spec),
      if (spec.caveat != null)
        Padding(
          padding: const EdgeInsets.only(top: 6),
          child: Text(spec.caveat!, style: captionStyle),
        ),
      if (spec.source != null)
        Padding(
          padding: const EdgeInsets.only(top: 2),
          child: Text(
            spec.source!,
            textAlign: TextAlign.right,
            style: captionStyle,
          ),
        ),
    ],
  );
}

Widget _buildChartHeadline(
  _XYChartSpec spec,
  ThemeData theme, {
  double? changePct,
}) {
  final lastIdx = _seriesEnds(spec.series.first.data).last;
  final firstValue = lastIdx >= 0 ? spec.series.first.data[lastIdx] : null;
  final firstUnit = spec.seriesUnit(0);
  final bigText = firstValue == null ? '–' : _formatChartValue(firstValue, firstUnit);
  final others = spec.series.length > 1 ? spec.series.sublist(1) : const <_XYSeries>[];

  return Column(
    crossAxisAlignment: CrossAxisAlignment.start,
    mainAxisSize: MainAxisSize.min,
    children: [
      Row(
        children: [
          Expanded(
            child: Text(
              spec.title,
              style: theme.textTheme.titleMedium,
              overflow: TextOverflow.ellipsis,
            ),
          ),
          if (spec.showFigure && changePct != null) ...[
            const SizedBox(width: 8),
            Container(
              padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 2),
              decoration: BoxDecoration(
                color: (changePct >= 0 ? _chartGoodColor() : _chartWarnColor())
                    .withValues(alpha: 0.14),
                borderRadius: BorderRadius.circular(999),
              ),
              child: Text(
                '${changePct >= 0 ? '▲' : '▼'} ${changePct.abs().toStringAsFixed(1)}%',
                style: TextStyle(
                  fontSize: 12,
                  fontWeight: FontWeight.w600,
                  color: changePct >= 0 ? _chartGoodColor() : _chartWarnColor(),
                ),
              ),
            ),
          ],
        ],
      ),
      if (spec.showFigure) ...[
        const SizedBox(height: 2),
        Wrap(
          crossAxisAlignment: WrapCrossAlignment.center,
          spacing: 8,
          runSpacing: 2,
          children: [
            Text(
              bigText,
              style: theme.textTheme.headlineSmall?.copyWith(
                fontWeight: FontWeight.w800,
                fontFeatures: const [FontFeature.tabularFigures()],
              ),
            ),
            if (lastIdx >= 0)
              for (var k = 0; k < others.length; k++)
                if (others[k].data[lastIdx] != null)
                  Text(
                    '${others[k].name.isNotEmpty ? '${others[k].name} ' : ''}'
                    '${_formatChartValue(others[k].data[lastIdx]!, spec.seriesUnit(k + 1))}',
                    style: theme.textTheme.bodySmall?.copyWith(
                      fontFeatures: const [FontFeature.tabularFigures()],
                    ),
                  ),
          ],
        ),
      ],
    ],
  );
}

class _BarChartBlock extends StatefulWidget {
  const _BarChartBlock({required this.spec});

  final _XYChartSpec spec;

  @override
  State<_BarChartBlock> createState() => _BarChartBlockState();
}

class _BarChartBlockState extends State<_BarChartBlock> {
  // Currently tapped x-axis index (null when no tooltip card is shown).
  int? _selected;

  @override
  void didUpdateWidget(covariant _BarChartBlock oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.spec != widget.spec) _selected = null;
  }

  /// Tap-to-value picking for bar charts: finds the column slot containing
  /// the tap (within plot bounds). Tapping the same column again dismisses the
  /// card; tapping another column moves it; tapping outside clears it.
  void _handleTap(Offset localPos, _BarChartLayout layout) {
    final n = widget.spec.x.length;
    if (n == 0 ||
        localPos.dy < layout.top - 12 ||
        localPos.dy > layout.base + 12 ||
        localPos.dx < layout.left - layout.slot * 0.5 ||
        localPos.dx > layout.right + layout.slot * 0.5) {
      if (_selected != null) setState(() => _selected = null);
      return;
    }
    var best = 0;
    var bestDist = (layout.xAt(0) - localPos.dx).abs();
    for (var i = 1; i < n; i++) {
      final d = (layout.xAt(i) - localPos.dx).abs();
      if (d < bestDist) {
        best = i;
        bestDist = d;
      }
    }
    if (bestDist > layout.slot * 0.6) {
      if (_selected != null) setState(() => _selected = null);
      return;
    }
    setState(() => _selected = _selected == best ? null : best);
  }

  @override
  Widget build(BuildContext context) {
    final spec = widget.spec;
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    final xRoom = spec.xLabel != null ? 16.0 : 0.0;
    final yRoom = spec.yLabel != null ? 14.0 : 0.0;
    final totalHeight = spec.height + xRoom + yRoom;

    return Card(
      child: Padding(
        padding: const EdgeInsets.all(12),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          mainAxisSize: MainAxisSize.min,
          children: [
            _buildChartHeadline(spec, theme),
            const SizedBox(height: 8),
            LayoutBuilder(
              builder: (context, constraints) {
                final width = math.max(120.0, constraints.maxWidth);
                final size = Size(width, totalHeight);
                final layout = _computeBarLayout(spec, size);
                final tip = _selected != null && _selected! < spec.x.length
                    ? _buildBarTip(spec, _selected!, layout)
                    : null;
                return TapRegion(
                  onTapOutside: (_) {
                    if (_selected != null) setState(() => _selected = null);
                  },
                  child: Semantics(
                    label: '${spec.title}, bar chart',
                    child: SizedBox(
                      width: width,
                      height: totalHeight,
                      child: Stack(
                        clipBehavior: Clip.none,
                        children: [
                          GestureDetector(
                            behavior: HitTestBehavior.opaque,
                            onTapUp: (details) =>
                                _handleTap(details.localPosition, layout),
                            child: CustomPaint(
                              key: const ValueKey('genui_bar_chart_canvas'),
                              size: size,
                              painter: _BarChartPainter(
                                spec: spec,
                                layout: layout,
                                selectedIndex: _selected,
                                axisColor: scheme.onSurfaceVariant,
                                ruleColor: scheme.outlineVariant,
                                valueColor: scheme.onSurface,
                                gapColor: scheme.surfaceContainerHighest,
                              ),
                            ),
                          ),
                          if (tip != null)
                            Positioned.fill(
                              child: IgnorePointer(
                                child: CustomSingleChildLayout(
                                  delegate: _ChartTipLayoutDelegate(
                                    anchorX: tip.x,
                                    anchorY: tip.y,
                                  ),
                                  child: _ChartTipCard(tip: tip),
                                ),
                              ),
                            ),
                        ],
                      ),
                    ),
                  ),
                );
              },
            ),
            _buildChartFooter(spec, theme),
          ],
        ),
      ),
    );
  }
}

class _BarChartLayout {
  const _BarChartLayout({
    required this.left,
    required this.right,
    required this.top,
    required this.base,
    required this.slot,
    required this.bar,
    required this.start,
    required this.zero,
    required this.scaleMin,
    required this.scaleMax,
    required this.showValueLabels,
  });

  final double left;
  final double right;
  final double top;
  final double base;
  final double slot;
  final double bar;
  final double start;
  final double zero;
  final double scaleMin;
  final double scaleMax;
  final bool showValueLabels;

  double xAt(int i) => left + start + slot * (i + 0.5);

  double yAt(double v) {
    final span = scaleMax - scaleMin;
    return top + (base - top) * (1 - (v - scaleMin) / (span == 0 ? 1 : span));
  }
}

_BarChartLayout _computeBarLayout(_XYChartSpec spec, Size size) {
  final n = spec.x.length;
  final values = <double>[
    for (final s in spec.series)
      for (final v in s.data)
        ?v,
  ];
  final scale = _scaleFor(values, true);
  final xRoom = spec.xLabel != null ? 16.0 : 0.0;
  final yRoom = spec.yLabel != null ? 14.0 : 0.0;
  const left = 4.0;
  final right = size.width - 4.0;
  final plotWidth = math.max(1.0, right - left);
  final base = size.height - 26.0 - xRoom;
  final perSlot = spec.series.length;
  final columns = _columnLayout(plotWidth, n, perSlot);

  final showValueLabels = n * perSlot <= 12 &&
      spec.series.asMap().entries.every((entry) {
        final k = entry.key;
        final unit = spec.seriesUnit(k);
        return entry.value.data.every((v) =>
            v == null ||
            _approxTextWidth(_formatChartValue(v, unit), 11.5) <=
                columns.slot / perSlot);
      });
  final top = 10.0 + (showValueLabels ? 16.0 : 0.0) + yRoom;
  final span = scale.max - scale.min;
  final zero =
      top + (base - top) * (1 - (0 - scale.min) / (span == 0 ? 1 : span));

  return _BarChartLayout(
    left: left,
    right: right,
    top: top,
    base: base,
    slot: columns.slot,
    bar: columns.bar,
    start: columns.start,
    zero: zero,
    scaleMin: scale.min,
    scaleMax: scale.max,
    showValueLabels: showValueLabels,
  );
}

class _BarChartPainter extends CustomPainter {
  const _BarChartPainter({
    required this.spec,
    required this.layout,
    required this.selectedIndex,
    required this.axisColor,
    required this.ruleColor,
    required this.valueColor,
    required this.gapColor,
  });

  final _XYChartSpec spec;
  final _BarChartLayout layout;
  final int? selectedIndex;
  final Color axisColor;
  final Color ruleColor;
  final Color valueColor;
  final Color gapColor;

  @override
  void paint(Canvas canvas, Size size) {
    final n = spec.x.length;
    if (n == 0 || spec.series.isEmpty) return;

    final left = layout.left;
    final right = layout.right;
    final base = layout.base;
    final zero = layout.zero;
    final perSlot = spec.series.length;

    // Axis titles
    final axisStyle = TextStyle(fontSize: 11, color: axisColor);
    if (spec.yLabel != null) {
      _paintText(canvas, spec.yLabel!, Offset(left, 2), axisStyle);
    }
    if (spec.xLabel != null) {
      _paintText(canvas, spec.xLabel!, Offset(left, size.height - 14), axisStyle);
    }

    // X labels
    var longest = 0.0;
    for (final label in spec.x) {
      final w = _approxTextWidth(label, 11);
      if (w > longest) longest = w;
    }
    final shownX = _xLabelsShown(n, layout.slot, longest + 8);
    for (final i in shownX) {
      _paintTextCentered(
        canvas,
        spec.x[i],
        Offset(layout.xAt(i), base + 10),
        axisStyle,
      );
    }

    // Bars and gap ticks
    final valueStyle = TextStyle(
      fontSize: 11.5,
      fontWeight: FontWeight.w500,
      color: valueColor,
    );
    final gapPaint = Paint()..color = gapColor;
    for (var k = 0; k < perSlot; k++) {
      final s = spec.series[k];
      final baseColor = _chartSeriesColor(k);
      final unit = spec.seriesUnit(k);
      for (var i = 0; i < n; i++) {
        final v = s.data[i];
        final isDimmed = selectedIndex != null && selectedIndex != i;
        final barPaint = Paint()
          ..color = isDimmed ? baseColor.withValues(alpha: 0.35) : baseColor;
        final x = layout.xAt(i) - (layout.bar * perSlot) / 2 + k * layout.bar;
        final width = perSlot > 1 ? layout.bar - 2.0 : layout.bar;
        if (v == null) {
          final w = math.min(4.0, width);
          canvas.drawRRect(
            RRect.fromRectAndRadius(
              Rect.fromLTWH(x + (width - w) / 2, zero - 4, w, 8),
              const Radius.circular(1),
            ),
            gapPaint,
          );
          continue;
        }
        final end = layout.yAt(v);
        canvas.drawPath(_buildBarPath(x, width, zero, end), barPaint);
        if (layout.showValueLabels) {
          final labelY = v < 0 ? end + 4 : end - 16;
          _paintTextCentered(
            canvas,
            _formatChartValue(v, unit),
            Offset(x + width / 2, labelY),
            valueStyle,
          );
        }
      }
    }

    // Baseline at zero
    final rulePaint = Paint()
      ..color = ruleColor
      ..strokeWidth = 1;
    canvas.drawLine(Offset(left, zero), Offset(right, zero), rulePaint);
  }

  @override
  bool shouldRepaint(covariant _BarChartPainter oldDelegate) =>
      oldDelegate.spec != spec ||
      oldDelegate.selectedIndex != selectedIndex ||
      oldDelegate.axisColor != axisColor ||
      oldDelegate.ruleColor != ruleColor ||
      oldDelegate.valueColor != valueColor ||
      oldDelegate.gapColor != gapColor;
}

class _HBarChartBlock extends StatelessWidget {
  const _HBarChartBlock({required this.spec});

  final _XYChartSpec spec;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    final values = <double>[
      for (final s in spec.series)
        for (final v in s.data)
          ?v,
    ];
    var lo = 0.0;
    var hi = 0.0;
    for (final v in values) {
      if (v < lo) lo = v;
      if (v > hi) hi = v;
    }
    final span = (hi - lo) == 0 ? 1.0 : (hi - lo);
    final zeroAt = -lo / span;
    final single = spec.series.length == 1;
    final signed = lo < 0;

    Color colorOf(int k, double v) {
      if (!single || !signed) return _chartSeriesColor(k);
      return v >= 0 ? _chartGoodColor() : _chartWarnColor();
    }

    final valueStyle = DefaultTextStyle.of(context).style.merge(
      TextStyle(
        fontSize: single ? 13 : 12,
        fontWeight: FontWeight.w600,
        fontFeatures: const [FontFeature.tabularFigures()],
      ),
    );
    final textScaler = MediaQuery.textScalerOf(context);
    var valueColumnWidth = 0.0;
    for (var i = 0; i < spec.x.length; i++) {
      for (var k = 0; k < spec.series.length; k++) {
        final v = spec.series[k].data[i];
        final textValue =
            v == null ? '–' : _formatChartValue(v, spec.seriesUnit(k));
        final tp = TextPainter(
          text: TextSpan(text: textValue, style: valueStyle),
          textDirection: TextDirection.ltr,
          textScaler: textScaler,
          maxLines: 1,
        )..layout();
        if (tp.width > valueColumnWidth) valueColumnWidth = tp.width;
        tp.dispose();
      }
    }
    valueColumnWidth = valueColumnWidth.ceilToDouble();

    return Card(
      child: Padding(
        padding: const EdgeInsets.all(12),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          mainAxisSize: MainAxisSize.min,
          children: [
            Text(spec.title, style: theme.textTheme.titleMedium),
            if (!single) _buildChartLegend(spec),
            const SizedBox(height: 10),
            Semantics(
              label: '${spec.title}, horizontal bar chart',
              child: Column(
                key: const ValueKey('genui_hbar_chart'),
                crossAxisAlignment: CrossAxisAlignment.stretch,
                mainAxisSize: MainAxisSize.min,
                children: [
                  for (var i = 0; i < spec.x.length; i++)
                    Padding(
                      key: ValueKey('genui_hbar_row_$i'),
                      padding: const EdgeInsets.symmetric(vertical: 4),
                      child: Row(
                        crossAxisAlignment: CrossAxisAlignment.center,
                        children: [
                          Flexible(
                            flex: 2,
                            fit: FlexFit.tight,
                            child: Text(
                              spec.x[i],
                              style: theme.textTheme.bodyMedium?.copyWith(
                                color: scheme.onSurfaceVariant,
                              ),
                            ),
                          ),
                          const SizedBox(width: 10),
                          Expanded(
                            flex: 4,
                            child: Column(
                              mainAxisSize: MainAxisSize.min,
                              children: [
                                for (var k = 0; k < spec.series.length; k++)
                                  Padding(
                                    padding: EdgeInsets.only(top: k == 0 ? 0 : 4),
                                    child: LayoutBuilder(
                                      builder: (context, constraints) {
                                        final v = spec.series[k].data[i];
                                        final trackWidth = constraints.maxWidth;
                                        final barHeight = single ? 14.0 : 12.0;
                                        return SizedBox(
                                          width: trackWidth,
                                          height: barHeight,
                                          child: Stack(
                                            clipBehavior: Clip.none,
                                            children: [
                                              if (signed)
                                                Positioned(
                                                  left: zeroAt * trackWidth,
                                                  top: -4,
                                                  bottom: -4,
                                                  child: Container(
                                                    width: 1,
                                                    color: scheme.outlineVariant,
                                                  ),
                                                ),
                                              if (v != null)
                                                () {
                                                  final fraction = math.max(
                                                    v.abs() / span,
                                                    0.015,
                                                  );
                                                  final barWidth =
                                                      math.min(trackWidth, fraction * trackWidth);
                                                  final left = v < 0
                                                      ? (zeroAt * trackWidth - barWidth)
                                                          .clamp(0.0, trackWidth)
                                                      : (zeroAt * trackWidth)
                                                          .clamp(0.0, trackWidth);
                                                  return Positioned(
                                                    left: left,
                                                    top: 0,
                                                    bottom: 0,
                                                    width: barWidth,
                                                    child: Container(
                                                      key: ValueKey('genui_hbar_fill_${i}_$k'),
                                                      decoration: BoxDecoration(
                                                        color: colorOf(k, v),
                                                        borderRadius:
                                                            BorderRadius.circular(3),
                                                      ),
                                                    ),
                                                  );
                                                }(),
                                            ],
                                          ),
                                        );
                                      },
                                    ),
                                  ),
                              ],
                            ),
                          ),
                          const SizedBox(width: 10),
                          SizedBox(
                            width: valueColumnWidth,
                            child: Column(
                              crossAxisAlignment: CrossAxisAlignment.end,
                              mainAxisSize: MainAxisSize.min,
                              children: [
                                for (var k = 0; k < spec.series.length; k++)
                                  Padding(
                                    padding: EdgeInsets.only(top: k == 0 ? 0 : 4),
                                    child: () {
                                      final v = spec.series[k].data[i];
                                      final textValue = v == null
                                          ? '–'
                                          : _formatChartValue(v, spec.seriesUnit(k));
                                      final toneColor = single && signed && v != null
                                          ? colorOf(k, v)
                                          : scheme.onSurface;
                                      return Text(
                                        textValue,
                                        maxLines: 1,
                                        style: valueStyle.copyWith(color: toneColor),
                                      );
                                    }(),
                                  ),
                              ],
                            ),
                          ),
                        ],
                      ),
                    ),
                ],
              ),
            ),
            if (spec.xLabel != null)
              Padding(
                padding: const EdgeInsets.only(top: 6),
                child: Text(spec.xLabel!, style: theme.textTheme.bodySmall),
              ),
            if (spec.caveat != null)
              Padding(
                padding: const EdgeInsets.only(top: 6),
                child: Text(spec.caveat!, style: theme.textTheme.bodySmall),
              ),
            if (spec.source != null)
              Padding(
                padding: const EdgeInsets.only(top: 2),
                child: Text(
                  spec.source!,
                  textAlign: TextAlign.right,
                  style: theme.textTheme.bodySmall,
                ),
              ),
          ],
        ),
      ),
    );
  }
}

class _LineChartBlock extends StatefulWidget {
  const _LineChartBlock({required this.spec});

  final _XYChartSpec spec;

  @override
  State<_LineChartBlock> createState() => _LineChartBlockState();
}

class _LineChartBlockState extends State<_LineChartBlock> {
  // Currently tapped x-axis index (null when no tooltip card is shown).
  int? _selected;

  @override
  void didUpdateWidget(covariant _LineChartBlock oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.spec != widget.spec) _selected = null;
  }

  /// Tap-to-value picking for line charts: picks the x index nearest the tap
  /// inside the plot band (with a small touch slop). Tapping the same index
  /// again dismisses the card; tapping another moves it; tapping outside
  /// clears it.
  void _handleTap(Offset localPos, _LineChartLayout layout) {
    final n = widget.spec.x.length;
    if (n == 0 ||
        layout.endTexts.isEmpty ||
        localPos.dy < layout.top - 16 ||
        localPos.dy > layout.base + 16 ||
        localPos.dx < layout.left - 16 ||
        localPos.dx > layout.right + 16) {
      if (_selected != null) setState(() => _selected = null);
      return;
    }
    var best = 0;
    var bestDist = (layout.xAt(0) - localPos.dx).abs();
    for (var i = 1; i < n; i++) {
      final d = (layout.xAt(i) - localPos.dx).abs();
      if (d < bestDist) {
        best = i;
        bestDist = d;
      }
    }
    setState(() => _selected = _selected == best ? null : best);
  }

  @override
  Widget build(BuildContext context) {
    final spec = widget.spec;
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    final pct = _changePct(spec.series.first.data);
    final xRoom = spec.xLabel != null ? 16.0 : 0.0;
    final yRoom = spec.yLabel != null ? 14.0 : 0.0;
    final totalHeight = spec.height + xRoom + yRoom;

    return Card(
      child: Padding(
        padding: const EdgeInsets.all(12),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          mainAxisSize: MainAxisSize.min,
          children: [
            _buildChartHeadline(spec, theme, changePct: pct),
            const SizedBox(height: 8),
            LayoutBuilder(
              builder: (context, constraints) {
                final width = math.max(120.0, constraints.maxWidth);
                final size = Size(width, totalHeight);
                final layout = _computeLineLayout(spec, size);
                final tip = _selected != null &&
                        _selected! < spec.x.length &&
                        layout != null
                    ? _buildLineTip(spec, _selected!, layout)
                    : null;
                return TapRegion(
                  onTapOutside: (_) {
                    if (_selected != null) setState(() => _selected = null);
                  },
                  child: Semantics(
                    label: '${spec.title}, line chart',
                    child: SizedBox(
                      width: width,
                      height: totalHeight,
                      child: Stack(
                        clipBehavior: Clip.none,
                        children: [
                          GestureDetector(
                            behavior: HitTestBehavior.opaque,
                            onTapUp: layout == null
                                ? null
                                : (details) => _handleTap(
                                      details.localPosition,
                                      layout,
                                    ),
                            child: CustomPaint(
                              key: const ValueKey('genui_line_chart_canvas'),
                              size: size,
                              painter: _LineChartPainter(
                                spec: spec,
                                layout: layout,
                                selectedIndex: _selected,
                                axisColor: scheme.onSurfaceVariant,
                                ruleColor: scheme.outlineVariant,
                                inkColor: scheme.onSurface,
                                surfaceColor: scheme.surface,
                              ),
                            ),
                          ),
                          if (tip != null)
                            Positioned.fill(
                              child: IgnorePointer(
                                child: CustomSingleChildLayout(
                                  delegate: _ChartTipLayoutDelegate(
                                    anchorX: tip.x,
                                    anchorY: tip.y,
                                  ),
                                  child: _ChartTipCard(tip: tip),
                                ),
                              ),
                            ),
                        ],
                      ),
                    ),
                  ),
                );
              },
            ),
            _buildChartFooter(spec, theme),
          ],
        ),
      ),
    );
  }
}

class _LineChartLayout {
  const _LineChartLayout({
    required this.n,
    required this.one,
    required this.left,
    required this.right,
    required this.top,
    required this.base,
    required this.plotWidth,
    required this.scaleMin,
    required this.scaleMax,
    required this.ticks,
    required this.endTexts,
  });

  final int n;
  final bool one;
  final double left;
  final double right;
  final double top;
  final double base;
  final double plotWidth;
  final double scaleMin;
  final double scaleMax;
  final List<double> ticks;
  final List<({int series, int at, double value, String text})> endTexts;

  double xAt(int i) =>
      left + (n == 1 ? plotWidth / 2 : (plotWidth * i) / (n - 1));

  double yAt(double v) {
    final span = scaleMax - scaleMin;
    return top + (base - top) * (1 - (v - scaleMin) / (span == 0 ? 1 : span));
  }
}

_LineChartLayout? _computeLineLayout(_XYChartSpec spec, Size size) {
  final n = spec.x.length;
  if (n == 0 || spec.series.isEmpty) return null;

  final allValues = <double>[
    for (final s in spec.series)
      for (final v in s.data)
        ?v,
  ];
  if (allValues.isEmpty) return null;

  final one = spec.series.length == 1;
  final ticks = !one
      ? _niceTicks(allValues.reduce(math.min), allValues.reduce(math.max))
      : const <double>[];
  final tickRoom = ticks.isNotEmpty
      ? 8.0 +
          ticks
              .map((t) => _approxTextWidth(_formatChartValue(t, spec.unit), 11))
              .reduce(math.max)
      : 0.0;

  final endTexts = <({int series, int at, double value, String text})>[];
  for (var k = 0; k < spec.series.length; k++) {
    final at = _seriesEnds(spec.series[k].data).last;
    if (at < 0) continue;
    final value = spec.series[k].data[at]!;
    final rawName = spec.seriesLabel(k);
    final label = one
        ? _formatChartValue(value, spec.seriesUnit(k))
        : (rawName.length > 16 ? '${rawName.substring(0, 15)}…' : rawName);
    endTexts.add((series: k, at: at, value: value, text: label));
  }
  final endRoom = endTexts.isNotEmpty
      ? math.min(
          110.0,
          14.0 +
              endTexts
                  .map((e) => _approxTextWidth(e.text, 11.5))
                  .reduce(math.max),
        )
      : 8.0;

  final xRoom = spec.xLabel != null ? 16.0 : 0.0;
  final yRoom = spec.yLabel != null ? 14.0 : 0.0;
  final left = 8.0 + tickRoom;
  final right = math.max(left + 1.0, size.width - endRoom);
  final plotWidth = right - left;
  final top = 10.0 + yRoom;
  final base = math.max(top + 1.0, size.height - 26.0 - xRoom);

  final scale = ticks.isNotEmpty
      ? (min: ticks.first, max: ticks.last)
      : _scaleFor(allValues, false);

  return _LineChartLayout(
    n: n,
    one: one,
    left: left,
    right: right,
    top: top,
    base: base,
    plotWidth: plotWidth,
    scaleMin: scale.min,
    scaleMax: scale.max,
    ticks: ticks,
    endTexts: endTexts,
  );
}

class _LineChartPainter extends CustomPainter {
  const _LineChartPainter({
    required this.spec,
    required this.layout,
    required this.selectedIndex,
    required this.axisColor,
    required this.ruleColor,
    required this.inkColor,
    required this.surfaceColor,
  });

  final _XYChartSpec spec;
  final _LineChartLayout? layout;
  final int? selectedIndex;
  final Color axisColor;
  final Color ruleColor;
  final Color inkColor;
  final Color surfaceColor;

  @override
  void paint(Canvas canvas, Size size) {
    final l = layout;
    if (l == null) return;
    final n = l.n;
    final one = l.one;
    final left = l.left;
    final right = l.right;
    final top = l.top;
    final base = l.base;
    final plotWidth = l.plotWidth;
    final ticks = l.ticks;
    final endTexts = l.endTexts;
    double yAt(double v) => l.yAt(v);
    double xAt(int i) => l.xAt(i);

    final axisStyle = TextStyle(fontSize: 11, color: axisColor);
    final rulePaint = Paint()
      ..color = ruleColor
      ..strokeWidth = 1;

    // Axis titles
    if (spec.yLabel != null) {
      _paintText(canvas, spec.yLabel!, Offset(left, top - 16), axisStyle);
    }
    if (spec.xLabel != null) {
      _paintText(canvas, spec.xLabel!, Offset(left, size.height - 14), axisStyle);
    }

    // Gridlines or baseline rule
    if (ticks.isNotEmpty) {
      for (final t in ticks) {
        final y = yAt(t);
        canvas.drawLine(Offset(left, y), Offset(right, y), rulePaint);
        _paintTextRight(
          canvas,
          _formatChartValue(t, spec.unit),
          Offset(left - 8, y - 6),
          axisStyle,
        );
      }
    } else {
      canvas.drawLine(Offset(left, base), Offset(right, base), rulePaint);
    }

    // Dashed zero line when multi-series crosses zero
    final zeroY = yAt(0);
    if (!one && zeroY > top && zeroY < base) {
      _drawDashedLine(canvas, Offset(left, zeroY), Offset(right, zeroY), rulePaint);
    }

    // X labels
    var longest = 0.0;
    for (final label in spec.x) {
      final w = _approxTextWidth(label, 11);
      if (w > longest) longest = w;
    }
    final step = n > 1 ? plotWidth / (n - 1) : 0.0;
    final shownX = _xLabelsShown(n, step, math.max(80.0, longest + 12));
    for (final i in shownX) {
      final x = xAt(i);
      if (i == 0 && n > 1) {
        _paintText(canvas, spec.x[i], Offset(x, base + 10), axisStyle);
      } else if (i == n - 1 && n > 1) {
        _paintTextRight(canvas, spec.x[i], Offset(x, base + 10), axisStyle);
      } else {
        _paintTextCentered(canvas, spec.x[i], Offset(x, base + 10), axisStyle);
      }
    }

    // Change line start mark
    final startValue =
        spec.changeTone ? _seriesEnds(spec.series.first.data).first : null;
    if (startValue != null) {
      final sy = yAt(startValue);
      _drawDashedLine(canvas, Offset(left, sy), Offset(right, sy), rulePaint);
      _paintText(
        canvas,
        'Start ${_formatChartValue(startValue, spec.seriesUnit(0))}',
        Offset(left + 2, sy - 14 >= top ? sy - 14 : sy + 4),
        axisStyle,
      );
    }

    // Series lines and isolated dots
    for (var k = 0; k < spec.series.length; k++) {
      final s = spec.series[k];
      final slots = <Offset?>[
        for (var i = 0; i < n; i++)
          s.data[i] == null ? null : Offset(xAt(i), yAt(s.data[i]!)),
      ];
      final runs = _lineRuns(slots);
      if (runs.isEmpty) continue;
      final end = _seriesEnds(s.data).last;
      final strokePaint = Paint()
        ..style = PaintingStyle.stroke
        ..strokeWidth = one ? 2.25 : 1.75
        ..strokeCap = StrokeCap.round
        ..strokeJoin = StrokeJoin.round;
      final dotPaint = Paint()..style = PaintingStyle.fill;
      if (startValue != null) {
        final sy = yAt(startValue);
        final stop = ((sy - top) / (base - top == 0 ? 1 : base - top)).clamp(0.0, 1.0);
        strokePaint.shader = LinearGradient(
          begin: Alignment.topCenter,
          end: Alignment.bottomCenter,
          colors: [_chartGoodColor(), _chartWarnColor()],
          stops: [stop, stop],
        ).createShader(Rect.fromLTRB(left, top, right, base));
      } else {
        strokePaint.color = _chartSeriesColor(k);
        dotPaint.color = _chartSeriesColor(k);
      }

      for (final run in runs) {
        if (run.pts.length > 1) {
          canvas.drawPath(
            _buildLinePath(run.pts, stepped: spec.stepped),
            strokePaint,
          );
        } else if (run.from != end) {
          final p = run.pts.first;
          if (startValue != null) {
            final v = s.data[run.from]!;
            dotPaint.color = v >= startValue ? _chartGoodColor() : _chartWarnColor();
          }
          canvas.drawCircle(p, 2.5, dotPaint);
        }
      }
    }

    // End dots and spread end labels
    final dotYs = [for (final e in endTexts) yAt(e.value)];
    final textYs = _spreadLabels(dotYs, gap: 14, bottom: base);
    final haloPaint = Paint()..color = surfaceColor;
    for (var j = 0; j < endTexts.length; j++) {
      final e = endTexts[j];
      final dotColor = startValue != null
          ? (e.value >= startValue ? _chartGoodColor() : _chartWarnColor())
          : _chartSeriesColor(e.series);
      final labelColor = one ? inkColor : _chartSeriesColor(e.series);
      final cx = xAt(e.at);
      final cy = dotYs[j];
      canvas.drawCircle(Offset(cx, cy), 5.0, haloPaint);
      canvas.drawCircle(Offset(cx, cy), 3.5, Paint()..color = dotColor);
      _paintText(
        canvas,
        e.text,
        Offset(cx + 8, textYs[j] - 6),
        TextStyle(
          fontSize: 11.5,
          fontWeight: FontWeight.w600,
          color: labelColor,
        ),
      );
    }

    // Crosshair and active dots for the tapped point (tap-to-value card).
    final sel = selectedIndex;
    if (sel != null && sel >= 0 && sel < n) {
      final sx = xAt(sel);
      canvas.drawLine(Offset(sx, top), Offset(sx, base), rulePaint);
      for (var k = 0; k < spec.series.length; k++) {
        final v = spec.series[k].data[sel];
        if (v == null) continue;
        final sy = yAt(v);
        final dotColor = startValue != null
            ? (v >= startValue ? _chartGoodColor() : _chartWarnColor())
            : _chartSeriesColor(k);
        canvas.drawCircle(Offset(sx, sy), 5.5, haloPaint);
        canvas.drawCircle(Offset(sx, sy), 3.8, Paint()..color = dotColor);
      }
    }
  }

  @override
  bool shouldRepaint(covariant _LineChartPainter oldDelegate) =>
      oldDelegate.spec != spec ||
      oldDelegate.selectedIndex != selectedIndex ||
      oldDelegate.axisColor != axisColor ||
      oldDelegate.ruleColor != ruleColor ||
      oldDelegate.inkColor != inkColor ||
      oldDelegate.surfaceColor != surfaceColor;
}

// ---------------------------------------------------------------------------
// Chart tap-to-value tooltip card (ported from web ChartTip.tsx + xyTip).
//
// Desktop tracks pointer hover and picks the nearest x label; on mobile a
// tap picks the nearest bar slot or line point, toggles the card off when the
// same index is tapped again, and dismisses when tapping outside the plot.
// Series swatches reuse `_piePalette` via `_chartSeriesColor`.
// ---------------------------------------------------------------------------

class _ChartTipRow {
  const _ChartTipRow({
    required this.color,
    required this.name,
    required this.value,
  });

  final Color color;
  final String name;
  final String value;
}

class _ChartTipData {
  const _ChartTipData({
    required this.x,
    required this.y,
    required this.title,
    required this.rows,
    this.note,
  });

  final double x;
  final double y;
  final String title;
  final List<_ChartTipRow> rows;
  final String? note;
}

_ChartTipData _buildBarTip(_XYChartSpec spec, int index, _BarChartLayout layout) {
  final rows = <_ChartTipRow>[];
  double? topY;
  for (var k = 0; k < spec.series.length; k++) {
    final v = spec.series[k].data[index];
    if (v == null) continue;
    rows.add(_ChartTipRow(
      color: _chartSeriesColor(k),
      name: spec.seriesLabel(k),
      value: _formatChartValue(v, spec.seriesUnit(k)),
    ));
    final y = layout.yAt(v);
    if (topY == null || y < topY) topY = y;
  }
  return _ChartTipData(
    x: layout.xAt(index),
    y: topY ?? layout.zero,
    title: spec.x[index],
    rows: rows,
    note: rows.isEmpty ? 'no data' : null,
  );
}

_ChartTipData _buildLineTip(_XYChartSpec spec, int index, _LineChartLayout layout) {
  final rows = <_ChartTipRow>[];
  double? topY;
  for (var k = 0; k < spec.series.length; k++) {
    final v = spec.series[k].data[index];
    if (v == null) continue;
    rows.add(_ChartTipRow(
      color: _chartSeriesColor(k),
      name: spec.seriesLabel(k),
      value: _formatChartValue(v, spec.seriesUnit(k)),
    ));
    final y = layout.yAt(v);
    if (topY == null || y < topY) topY = y;
  }
  String? note;
  if (rows.isEmpty) {
    note = 'no data';
  } else if (spec.series.length == 1) {
    final data = spec.series.first.data;
    final startIdx = data.indexWhere((d) => d != null);
    final v = data[index];
    if (startIdx >= 0 && v != null && index > startIdx) {
      final first = data[startIdx]!;
      if (first != 0) {
        final pct = ((v - first) / first.abs()) * 100;
        final arrow = pct >= 0 ? '▲' : '▼';
        note = '$arrow ${pct.abs().toStringAsFixed(1)}% since start';
      }
    }
  }
  return _ChartTipData(
    x: layout.xAt(index),
    y: topY ?? layout.base,
    title: spec.x[index],
    rows: rows,
    note: note,
  );
}

/// Positions the tooltip card 12px right of and above the anchor point,
/// flipping left when it would exit the right edge and below when it would
/// clip above the top edge (matching `tipPlace` in `ChartTip.tsx`).
class _ChartTipLayoutDelegate extends SingleChildLayoutDelegate {
  const _ChartTipLayoutDelegate({
    required this.anchorX,
    required this.anchorY,
  });

  final double anchorX;
  final double anchorY;

  @override
  BoxConstraints getConstraintsForChild(BoxConstraints constraints) =>
      constraints.loosen();

  @override
  Offset getPositionForChild(Size size, Size childSize) {
    const gap = 12.0;
    var left = anchorX + gap;
    if (left + childSize.width > size.width - 2) {
      left = math.max(2.0, anchorX - gap - childSize.width);
    }
    left = left.clamp(2.0, math.max(2.0, size.width - childSize.width - 2.0));
    var top = anchorY - childSize.height - gap;
    if (top < -8.0) {
      top = anchorY + 14.0;
    }
    if (top + childSize.height > size.height) {
      top = math.max(0.0, size.height - childSize.height);
    }
    return Offset(left, top);
  }

  @override
  bool shouldRelayout(covariant _ChartTipLayoutDelegate oldDelegate) =>
      oldDelegate.anchorX != anchorX || oldDelegate.anchorY != anchorY;
}

class _ChartTipCard extends StatelessWidget {
  const _ChartTipCard({required this.tip});

  final _ChartTipData tip;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final mutedStyle = TextStyle(
      fontSize: 11.5,
      height: 1.35,
      color: scheme.onSurfaceVariant,
    );
    return Container(
      key: const ValueKey('genui_chart_tip'),
      constraints: const BoxConstraints(minWidth: 120, maxWidth: 220),
      padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 8),
      decoration: BoxDecoration(
        color: scheme.surface,
        borderRadius: BorderRadius.circular(8),
        border: Border.all(color: scheme.outlineVariant),
        boxShadow: [
          BoxShadow(
            color: scheme.shadow.withValues(alpha: 0.14),
            blurRadius: 8,
            offset: const Offset(0, 2),
          ),
        ],
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        mainAxisSize: MainAxisSize.min,
        children: [
          Text(
            tip.title,
            style: mutedStyle,
            overflow: TextOverflow.ellipsis,
          ),
          for (final row in tip.rows) ...[
            const SizedBox(height: 4),
            Row(
              mainAxisSize: MainAxisSize.min,
              children: [
                Container(
                  width: 8,
                  height: 8,
                  decoration: BoxDecoration(
                    color: row.color,
                    borderRadius: BorderRadius.circular(2),
                  ),
                ),
                const SizedBox(width: 8),
                Flexible(
                  child: Text(
                    row.name,
                    style: TextStyle(
                      fontSize: 12.5,
                      height: 1.35,
                      color: scheme.onSurfaceVariant,
                    ),
                    overflow: TextOverflow.ellipsis,
                  ),
                ),
                const SizedBox(width: 12),
                Text(
                  row.value,
                  style: TextStyle(
                    fontSize: 12.5,
                    height: 1.35,
                    fontWeight: FontWeight.w600,
                    color: scheme.onSurface,
                    fontFeatures: const [FontFeature.tabularFigures()],
                  ),
                ),
              ],
            ),
          ],
          if (tip.note != null) ...[
            const SizedBox(height: 4),
            Text(tip.note!, style: mutedStyle),
          ],
        ],
      ),
    );
  }
}

void _paintText(Canvas canvas, String text, Offset offset, TextStyle style) {
  final tp = TextPainter(
    text: TextSpan(text: text, style: style),
    textDirection: TextDirection.ltr,
    maxLines: 1,
  )..layout();
  tp.paint(canvas, offset);
}

void _paintTextCentered(Canvas canvas, String text, Offset centerTop, TextStyle style) {
  final tp = TextPainter(
    text: TextSpan(text: text, style: style),
    textDirection: TextDirection.ltr,
    maxLines: 1,
  )..layout();
  tp.paint(canvas, Offset(centerTop.dx - tp.width / 2, centerTop.dy));
}

void _paintTextRight(Canvas canvas, String text, Offset rightTop, TextStyle style) {
  final tp = TextPainter(
    text: TextSpan(text: text, style: style),
    textDirection: TextDirection.ltr,
    maxLines: 1,
  )..layout();
  tp.paint(canvas, Offset(rightTop.dx - tp.width, rightTop.dy));
}

String _formatChartNumber(double value) {
  if (!value.isFinite) return value.toString();
  if (value.abs() >= _int64AbsBound) {
    final exp = value.toStringAsExponential(2);
    final eIndex = exp.indexOf('e');
    var mantissa = exp.substring(0, eIndex);
    while (mantissa.contains('.') &&
        (mantissa.endsWith('0') || mantissa.endsWith('.'))) {
      mantissa = mantissa.substring(0, mantissa.length - 1);
    }
    return '$mantissa${exp.substring(eIndex)}';
  }
  final normalized = value == 0 ? 0 : value;
  final format = NumberFormat.decimalPattern()
    ..minimumFractionDigits = 0
    ..maximumFractionDigits = 2;
  return format.format(
    normalized == normalized.truncateToDouble() ? normalized.toInt() : normalized,
  );
}

String _formatChartValue(double value, String unit) {
  final number = _formatChartNumber(value);
  if (unit.isEmpty) return number;
  if (unit == '%') return '$number%';
  if (unit == r'$' || unit == '€' || unit == '£' || unit == '¥' || unit == '₹') {
    return '$unit$number';
  }
  return '$number $unit';
}

String _formatSharePct(double share) {
  final pct = share * 100;
  if (pct < 10) {
    final s = pct.toStringAsFixed(1);
    return '${s.endsWith('.0') ? s.substring(0, s.length - 2) : s}%';
  }
  return '${pct.round()}%';
}

const _currencySymbols = <String>{
  r'$',
  '€',
  '£',
  '¥',
  '₹',
  '₩',
};

const _currencyCodes = <String>{
  'USD',
  'EUR',
  'GBP',
  'JPY',
  'INR',
  'CNY',
  'KRW',
  'CAD',
  'AUD',
  'CHF',
  'NZD',
  'SEK',
  'NOK',
  'DKK',
  'PLN',
  'BRL',
  'MXN',
  'SGD',
  'HKD',
};

int _tableFractionDigits(num value) {
  final abs = value.abs();
  return abs >= 1000 ? 0 : abs >= 100 ? 1 : 2;
}

String _formatTableNumber(num value, {String? locale}) {
  final format = NumberFormat.decimalPattern(locale)
    ..minimumFractionDigits = 0
    ..maximumFractionDigits = _tableFractionDigits(value);
  return format.format(value);
}

// The web reference (`formatAmount`) recognizes currency symbols plus scale
// suffixes (e.g. `₹Cr`, `$M`) with `abs >= 1000 ? 0 : scale ? 1 : 2`
// decimals. Scale-unit suffixes are not yet handled here; ISO currency codes
// (USD, EUR, …) are an intentional Dart-side extension.
String _formatTableCurrency(num value, String unit, {String? locale}) {
  final digits = value.abs() >= 1000 ? 0 : 2;
  final NumberFormat format;
  if (_currencySymbols.contains(unit)) {
    format = NumberFormat.currency(
      locale: locale,
      symbol: unit,
      decimalDigits: digits,
    );
  } else {
    final upper = unit.toUpperCase();
    if (!_currencyCodes.contains(upper)) {
      return _formatTableNumber(value, locale: locale);
    }
    format = NumberFormat.simpleCurrency(
      locale: locale,
      name: upper,
      decimalDigits: digits,
    );
  }
  return format.format(value);
}

String _formatTablePercent(num value, {String? locale}) {
  final format = NumberFormat.percentPattern(locale)
    ..minimumFractionDigits = 1
    ..maximumFractionDigits = 1;
  return format.format(value / 100);
}

String _formatTableCell(
  Object? rawCell,
  _TableColumn col,
  String Function(Object?) fallbackText, {
  String? locale,
}) {
  final rawValue = rawCell is Map ? rawCell['value'] ?? rawCell['number'] : rawCell;
  if (rawValue is num && rawValue.isFinite) {
    switch (col.kind) {
      case 'currency':
        return _formatTableCurrency(rawValue, col.unit, locale: locale);
      case 'percent':
        return _formatTablePercent(rawValue, locale: locale);
      case 'number':
      case 'bar':
        return _formatTableNumber(rawValue, locale: locale);
    }
  }
  if (col.kind == 'date') {
    if (rawCell is Map) {
      final rawLabel = rawCell['text'] ?? rawCell['label'];
      if (rawLabel != null) {
        final explicit = fallbackText(rawLabel);
        if (explicit.trim().isNotEmpty) return explicit;
      }
    }
    final formatted = _formatTableDate(rawValue);
    if (formatted != null) return formatted;
  }
  return fallbackText(rawCell);
}

String? _formatTableDate(Object? value) {
  if (value is String) {
    final dt = DateTime.tryParse(value.trim());
    if (dt != null) return DateFormat.yMMMd().format(dt);
    return null;
  }
  final ms = _parseDateMs(value);
  if (ms != null) {
    return DateFormat.yMMMd().format(DateTime.fromMillisecondsSinceEpoch(ms));
  }
  return null;
}

const _tableTones = <String>{'accent', 'good', 'warn', 'neutral'};
const _tableAligns = <String>{'left', 'right', 'center'};
const _aggregateOps = <String>{'sum', 'avg', 'min', 'max', 'count'};

String? _parseTableTone(Object? value) {
  if (value is! String) return null;
  final s = value.trim().toLowerCase();
  return _tableTones.contains(s) ? s : null;
}

String? _parseTableAlign(Object? value) {
  if (value is! String) return null;
  final s = value.trim().toLowerCase();
  return _tableAligns.contains(s) ? s : null;
}

double? _parsePositiveMax(Object? value) {
  if (value is num && value.isFinite && value > 0) return value.toDouble();
  return null;
}

String? _safeHttpUrl(Object? value) {
  if (value is! String) return null;
  final s = value.trim();
  if (s.isEmpty || s.length > 500) return null;
  if (RegExp(r'[\x00-\x1f\x7f\s<>]').hasMatch(s)) return null;
  final uri = Uri.tryParse(s);
  if (uri == null ||
      (uri.scheme != 'https' && uri.scheme != 'http') ||
      uri.host.isEmpty ||
      uri.userInfo.isNotEmpty) {
    return null;
  }
  return s;
}

Future<void> _openSafeTableLink(String url) async {
  final safe = _safeHttpUrl(url);
  if (safe == null) return;
  final uri = Uri.tryParse(safe);
  if (uri == null) return;
  try {
    await launchUrl(uri, mode: LaunchMode.externalApplication);
  } catch (_) {
    // Keep table interaction inert when no browser handler is available.
  }
}

const _sourceBlockKinds = <String>{'web', 'file', 'tool', 'derived'};
final _sourceAccessedDate = RegExp(r'^(\d{4}-\d{2}-\d{2})');

class _SourceBlockItem {
  const _SourceBlockItem({
    required this.label,
    this.url,
    this.kind,
    this.accessed,
    this.note,
  });

  final String label;
  final String? url;
  final String? kind;
  final String? accessed;
  final String? note;
}

Widget _buildSourceItemRow(
  _SourceBlockItem item,
  int index,
  TextStyle? captionStyle,
  ColorScheme scheme,
) {
  final labelStyle = item.url != null
      ? captionStyle?.copyWith(
          decoration: TextDecoration.underline,
          decorationColor: scheme.onSurfaceVariant,
        )
      : captionStyle;
  final labelWidget = item.url != null
      ? InkWell(
          onTap: () => _openSafeTableLink(item.url!),
          child: Text(item.label, style: labelStyle),
        )
      : Text(item.label, style: labelStyle);

  Color? kindBg;
  Color? kindFg;
  switch (item.kind) {
    case 'web':
      kindBg = scheme.primaryContainer;
      kindFg = scheme.onPrimaryContainer;
    case 'tool':
      kindBg = scheme.tertiaryContainer;
      kindFg = scheme.onTertiaryContainer;
    case 'derived':
      kindBg = scheme.secondaryContainer;
      kindFg = scheme.onSecondaryContainer;
    case 'file':
      kindBg = scheme.surfaceContainerHighest;
      kindFg = scheme.onSurfaceVariant;
  }

  return Padding(
    padding: const EdgeInsets.only(top: 3),
    child: Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      mainAxisSize: MainAxisSize.min,
      children: [
        Wrap(
          crossAxisAlignment: WrapCrossAlignment.center,
          spacing: 5,
          runSpacing: 2,
          children: [
            Text(
              '${index + 1}',
              style: captionStyle?.copyWith(
                fontFeatures: const [FontFeature.tabularFigures()],
              ),
            ),
            labelWidget,
            if (item.kind != null)
              Container(
                padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 1),
                decoration: BoxDecoration(
                  color: kindBg,
                  borderRadius: BorderRadius.circular(999),
                ),
                child: Text(
                  item.kind!,
                  style: TextStyle(
                    fontSize: 10,
                    height: 1.4,
                    color: kindFg,
                  ),
                ),
              ),
            if (item.accessed != null)
              Text('accessed ${item.accessed}', style: captionStyle),
          ],
        ),
        if (item.note != null)
          Padding(
            padding: const EdgeInsets.only(left: 14, top: 1),
            child: Text(
              item.note!,
              style: captionStyle?.copyWith(color: scheme.onSurface),
            ),
          ),
      ],
    ),
  );
}

class _TableSource {
  const _TableSource({required this.label, this.url});

  final String label;
  final String? url;
}

List<_TableSource> _readTableSources(Object? raw) {
  if (raw is! List) return const [];
  final sources = <_TableSource>[];
  for (final item in raw) {
    if (sources.length >= 4) break;
    String label = '';
    String? url;
    if (item is Map) {
      for (final key in const ['label', 'name', 'title']) {
        final v = item[key];
        if (v is String && v.trim().isNotEmpty) {
          label = v.trim();
          break;
        }
      }
      url = _safeHttpUrl(item['url']);
    } else if (item is String && item.trim().isNotEmpty) {
      label = item.trim();
    }
    if (label.isEmpty) continue;
    if (label.length > 40) label = label.substring(0, 40);
    sources.add(_TableSource(label: label, url: url));
  }
  return sources;
}

String _normalizeColumnId(Object? key) {
  if (key is! String) return '';
  return key.replaceAll(RegExp(r'[^A-Za-z0-9_-]+'), '-').toLowerCase();
}

Object? _lookupStructuredCell(Object? row, _TableColumn col, int index) {
  if (row is List) return index < row.length ? row[index] : '';
  if (row is! Map) return '';
  final container = row['cells'] is Map ? row['cells'] as Map : row;
  if (col.id != null && container.containsKey(col.id) && container[col.id] != null) {
    return container[col.id];
  }
  if (container.containsKey(col.label) && container[col.label] != null) {
    return container[col.label];
  }
  final normalizedTarget = _normalizeColumnId(col.id);
  if (normalizedTarget.isNotEmpty) {
    for (final entry in container.entries) {
      if (entry.value != null && _normalizeColumnId(entry.key) == normalizedTarget) {
        return entry.value;
      }
    }
  }
  return null;
}

class _TableAggregate {
  const _TableAggregate({
    required this.columnId,
    required this.op,
    required this.label,
  });

  final Object? columnId;
  final String op;
  final String label;
}

List<_TableAggregate> _readTableAggregates(Object? raw, List<_TableColumn> columns) {
  if (raw is! List || columns.isEmpty) return const [];
  final out = <_TableAggregate>[];
  for (var i = 0; i < raw.length && out.length < 4; i++) {
    final item = raw[i];
    final map = item is Map ? item : null;
    final rawCol = map?['column'] ?? map?['id'];
    _TableColumn? col;
    if (rawCol is String && rawCol.trim().isNotEmpty) {
      final wanted = rawCol.trim();
      for (final c in columns) {
        if (c.id == wanted || _normalizeColumnId(c.id) == _normalizeColumnId(wanted)) {
          col = c;
          break;
        }
      }
    }
    col ??= i < columns.length ? columns[i] : null;
    if (col == null) continue;
    final rawOp = map?['op'] is String ? (map!['op'] as String).trim().toLowerCase() : '';
    final op = _aggregateOps.contains(rawOp) ? rawOp : 'sum';
    var label = '';
    if (map?['label'] is String && (map!['label'] as String).trim().isNotEmpty) {
      label = (map['label'] as String).trim();
    } else if (col.label.isNotEmpty) {
      label = col.label;
    } else {
      label = op;
    }
    if (label.length > 20) label = label.substring(0, 20);
    out.add(_TableAggregate(columnId: col.id, op: op, label: label));
  }
  return out;
}

String _aggregateOpLabel(String op) {
  switch (op) {
    case 'sum':
      return 'Total';
    case 'avg':
      return 'Average';
    case 'min':
      return 'Lowest';
    case 'max':
      return 'Highest';
    case 'count':
      return 'Count';
    default:
      return op;
  }
}

double? _computeAggregate(List<_TableRow> rows, int columnIndex, String op) {
  if (op == 'count') {
    // Count non-empty cells in the column (not just numeric cells) so text
    // columns report the row count instead of 0.
    var count = 0;
    for (final row in rows) {
      if (columnIndex >= row.cells.length) continue;
      final cell = row.cells[columnIndex];
      final trimmed = cell.display.trim();
      if (cell.numericValue != null ||
          cell.sources.isNotEmpty ||
          (trimmed.isNotEmpty && trimmed != '–')) {
        count++;
      }
    }
    return count.toDouble();
  }
  final values = <double>[
    for (final row in rows)
      if (columnIndex < row.cells.length &&
          row.cells[columnIndex].numericValue != null)
        row.cells[columnIndex].numericValue!,
  ];
  if (values.isEmpty) return null;
  switch (op) {
    case 'sum':
      return values.fold<double>(0.0, (a, b) => a + b);
    case 'avg':
      return values.fold<double>(0.0, (a, b) => a + b) / values.length;
    case 'min':
      return values.reduce(math.min);
    case 'max':
      return values.reduce(math.max);
    default:
      return null;
  }
}

class _TableColumn {
  const _TableColumn({
    required this.id,
    required this.label,
    required this.kind,
    required this.unit,
    this.align,
    this.tone,
    this.max,
  });

  final Object? id;
  final String label;
  final String kind;
  final String unit;
  final String? align;
  final String? tone;
  final double? max;

  bool get numeric =>
      align == 'right' ||
      (align == null &&
          (kind == 'number' || kind == 'currency' || kind == 'percent'));
}

class _TableCellData {
  const _TableCellData({
    required this.display,
    required this.sortKey,
    this.numericValue,
    this.url,
    this.tone,
    this.sources = const [],
  });

  final String display;
  final _CellSortKey sortKey;
  final double? numericValue;
  final String? url;
  final String? tone;
  final List<_TableSource> sources;
}

class _TableRow {
  const _TableRow({required this.cells});

  final List<_TableCellData> cells;
}

class _CellSortKey {
  const _CellSortKey({
    this.numeric,
    this.timestampMs,
    required this.text,
    required this.isBlank,
  });

  final double? numeric;
  final int? timestampMs;
  final String text;
  final bool isBlank;
}

_CellSortKey _parseSortKey(Object? rawCell, String display, String colKind) {
  final rawValue = rawCell is Map ? rawCell['value'] : rawCell;
  final rawKind = rawCell is Map && rawCell['kind'] is String
      ? (rawCell['kind'] as String).trim().toLowerCase()
      : colKind;
  final trimmedDisplay = display.trim();
  final isBlank = rawCell == null ||
      (rawValue == null && (trimmedDisplay.isEmpty || trimmedDisplay == '–'));
  if (isBlank) {
    return const _CellSortKey(text: '', isBlank: true);
  }

  final fallbackText =
      (rawValue is String && rawValue.trim().isNotEmpty ? rawValue : display)
          .trim()
          .toLowerCase();

  if (rawKind == 'date') {
    final ts = _parseDateMs(rawValue) ?? _parseDateMs(trimmedDisplay);
    if (ts != null) {
      return _CellSortKey(timestampMs: ts, text: fallbackText, isBlank: false);
    }
  } else if (rawValue is String &&
      RegExp(r'^\d{4}-\d{2}-\d{2}').hasMatch(rawValue.trim())) {
    final ts = _parseDateMs(rawValue);
    if (ts != null) {
      return _CellSortKey(timestampMs: ts, text: fallbackText, isBlank: false);
    }
  }

  if (rawValue is num && rawValue.isFinite) {
    return _CellSortKey(
      numeric: rawValue.toDouble(),
      text: fallbackText,
      isBlank: false,
    );
  }

  final isNumericKind =
      rawKind == 'number' || rawKind == 'currency' || rawKind == 'percent';
  if (isNumericKind) {
    final parsed = (rawValue is String ? _parseNumeric(rawValue) : null) ??
        _parseNumeric(trimmedDisplay);
    if (parsed != null) {
      return _CellSortKey(numeric: parsed, text: fallbackText, isBlank: false);
    }
  } else if (rawValue is String) {
    final parsed = double.tryParse(rawValue.trim());
    if (parsed != null && parsed.isFinite) {
      return _CellSortKey(numeric: parsed, text: fallbackText, isBlank: false);
    }
  }

  return _CellSortKey(text: fallbackText, isBlank: false);
}

int? _parseDateMs(Object? value) {
  if (value is num && value.isFinite) return value.toInt();
  if (value is String) {
    final dt = DateTime.tryParse(value.trim());
    if (dt != null) return dt.millisecondsSinceEpoch;
  }
  return null;
}

double? _parseNumeric(String raw) {
  final cleaned = raw.trim().replaceAll(',', '').replaceAll('−', '-');
  if (cleaned.isEmpty) return null;
  final stripped = cleaned.replaceAll(RegExp(r'[\$€£¥₹%\s]'), '');
  final direct = double.tryParse(stripped);
  if (direct != null && direct.isFinite) return direct;
  final match = RegExp(
    r'^([-+]?)[^\d\-+]{0,4}([-+]?\d+(?:\.\d+)?)\s*(?:%|[a-zA-Z]{0,4})?$',
  ).firstMatch(cleaned);
  if (match == null) return null;
  final parsed = double.tryParse(match.group(2)!);
  if (parsed == null || !parsed.isFinite) return null;
  return match.group(1) == '-' ? -parsed : parsed;
}

int _compareSortKeys(_CellSortKey a, _CellSortKey b, bool ascending) {
  if (a.isBlank && b.isBlank) return 0;
  if (a.isBlank) return 1;
  if (b.isBlank) return -1;
  final int cmp;
  if (a.timestampMs != null && b.timestampMs != null) {
    cmp = a.timestampMs!.compareTo(b.timestampMs!);
  } else if (a.numeric != null && b.numeric != null) {
    cmp = a.numeric!.compareTo(b.numeric!);
  } else {
    cmp = a.text.compareTo(b.text);
  }
  return ascending ? cmp : -cmp;
}

class _SortableTable extends StatefulWidget {
  const _SortableTable({
    super.key,
    required this.title,
    required this.columns,
    required this.rows,
    this.aggregates = const [],
    required this.omitted,
  });

  final String title;
  final List<_TableColumn> columns;
  final List<_TableRow> rows;
  final List<_TableAggregate> aggregates;
  final bool omitted;

  @override
  State<_SortableTable> createState() => _SortableTableState();
}

bool _tableColumnsEqual(List<_TableColumn> a, List<_TableColumn> b) {
  if (a.length != b.length) return false;
  for (var i = 0; i < a.length; i++) {
    if (a[i].id != b[i].id ||
        a[i].label != b[i].label ||
        a[i].kind != b[i].kind ||
        a[i].unit != b[i].unit ||
        a[i].align != b[i].align ||
        a[i].tone != b[i].tone ||
        a[i].max != b[i].max) {
      return false;
    }
  }
  return true;
}

class _SortableTableState extends State<_SortableTable> {
  int? _sortColumnIndex;
  bool _sortAscending = true;

  @override
  void didUpdateWidget(covariant _SortableTable oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.title != widget.title ||
        !_tableColumnsEqual(oldWidget.columns, widget.columns)) {
      _sortColumnIndex = null;
      _sortAscending = true;
    }
  }

  /// Three-state cycle per column, mirroring the webapp's `nextSort`: a first tap
  /// sorts the column ascending, a second tap on it sorts descending, and a third
  /// tap clears the sort back to the order as written. Tapping a different column
  /// starts that column over at ascending.
  void _onSort(int columnIndex, bool ascending) {
    setState(() {
      if (columnIndex != _sortColumnIndex) {
        _sortColumnIndex = columnIndex;
        _sortAscending = true;
      } else if (_sortAscending) {
        _sortAscending = false;
      } else {
        _sortColumnIndex = null;
      }
    });
  }

  List<_TableRow> get _sortedRows {
    final col = _sortColumnIndex;
    if (col == null || col >= widget.columns.length) return widget.rows;
    final indexed = [
      for (var i = 0; i < widget.rows.length; i++) (i, widget.rows[i]),
    ];
    indexed.sort((a, b) {
      final cmp = _compareSortKeys(
        a.$2.cells[col].sortKey,
        b.$2.cells[col].sortKey,
        _sortAscending,
      );
      return cmp != 0 ? cmp : a.$1.compareTo(b.$1);
    });
    return [for (final entry in indexed) entry.$2];
  }

  double _barColumnMax(int colIndex) {
    final explicit = widget.columns[colIndex].max;
    if (explicit != null && explicit > 0) return explicit;
    var best = 1.0;
    for (final row in widget.rows) {
      final v = row.cells[colIndex].numericValue;
      if (v != null && v > best) best = v;
    }
    return best;
  }

  Widget _buildCellWidget(
    BuildContext context,
    _TableColumn col,
    _TableCellData cell,
    int colIndex,
    int rowIndex,
  ) {
    final scheme = Theme.of(context).colorScheme;
    switch (col.kind) {
      case 'bar':
        final value = cell.numericValue;
        if (value == null) return Text(cell.display);
        final maxVal = _barColumnMax(colIndex);
        final ratio = (value / maxVal).clamp(0.0, 1.0);
        return Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            Container(
              width: 64,
              height: 6,
              decoration: BoxDecoration(
                color: scheme.surfaceContainerHighest,
                borderRadius: BorderRadius.circular(999),
              ),
              alignment: Alignment.centerLeft,
              child: FractionallySizedBox(
                key: ValueKey('genui_table_bar_fill_${rowIndex}_$colIndex'),
                widthFactor: ratio,
                child: Container(
                  height: 6,
                  decoration: BoxDecoration(
                    color: scheme.primary,
                    borderRadius: BorderRadius.circular(999),
                  ),
                ),
              ),
            ),
            const SizedBox(width: 6),
            Text(
              cell.display,
              style: const TextStyle(
                fontFeatures: [FontFeature.tabularFigures()],
              ),
            ),
          ],
        );
      case 'badge':
        final tone = cell.tone ?? col.tone ?? 'plain';
        final Color bg;
        final Color fg;
        switch (tone) {
          case 'accent':
            bg = scheme.primary.withValues(alpha: 0.14);
            fg = scheme.primary;
            break;
          case 'good':
            bg = _chartGoodColor().withValues(alpha: 0.14);
            fg = _chartGoodColor();
            break;
          case 'warn':
            bg = _chartWarnColor().withValues(alpha: 0.14);
            fg = _chartWarnColor();
            break;
          default:
            bg = scheme.surfaceContainerHighest;
            fg = scheme.onSurfaceVariant;
            break;
        }
        return Container(
          key: ValueKey('genui_table_badge_${rowIndex}_$colIndex'),
          padding: const EdgeInsets.symmetric(horizontal: 9, vertical: 2),
          decoration: BoxDecoration(
            color: bg,
            borderRadius: BorderRadius.circular(999),
          ),
          child: Text(
            cell.display,
            style: TextStyle(
              fontSize: 12,
              fontWeight: FontWeight.w600,
              color: fg,
            ),
          ),
        );
      case 'link':
        final url = cell.url;
        if (url == null) return Text(cell.display);
        return InkWell(
          key: ValueKey('genui_table_link_${rowIndex}_$colIndex'),
          onTap: () => _openSafeTableLink(url),
          child: Text(
            cell.display,
            style: TextStyle(
              color: scheme.primary,
              decoration: TextDecoration.underline,
              decorationColor: scheme.primary,
            ),
          ),
        );
      case 'sources':
        if (cell.sources.isEmpty) {
          return Text(
            '–',
            style: TextStyle(color: scheme.onSurfaceVariant),
          );
        }
        return Wrap(
          key: ValueKey('genui_table_sources_${rowIndex}_$colIndex'),
          spacing: 8,
          runSpacing: 3,
          children: [
            for (final source in cell.sources)
              if (source.url != null)
                InkWell(
                  onTap: () => _openSafeTableLink(source.url!),
                  child: Text(
                    source.label,
                    style: TextStyle(
                      color: scheme.primary,
                      decoration: TextDecoration.underline,
                      decorationColor: scheme.primary,
                    ),
                  ),
                )
              else
                Text(source.label),
          ],
        );
      default:
        return Text(cell.display);
    }
  }

  DataRow _buildFooterRow(BuildContext context, List<_TableRow> rows) {
    final scheme = Theme.of(context).colorScheme;
    final locale = Localizations.localeOf(context).toString();
    return DataRow(
      color: WidgetStatePropertyAll(
        scheme.surfaceContainerHighest.withValues(alpha: 0.45),
      ),
      cells: [
        for (var ci = 0; ci < widget.columns.length; ci++)
          () {
            final col = widget.columns[ci];
            _TableAggregate? agg;
            for (final item in widget.aggregates) {
              if (item.columnId == col.id) {
                agg = item;
                break;
              }
            }
            if (agg == null) {
              return const DataCell(SizedBox.shrink());
            }
            final value = _computeAggregate(rows, ci, agg.op);
            final label = ci == 0 ? agg.label : _aggregateOpLabel(agg.op);
            final formatted = value == null
                ? '–'
                : _formatTableNumber(value, locale: locale);
            return DataCell(
              Text.rich(
                key: ValueKey('genui_table_footer_cell_$ci'),
                TextSpan(
                  children: [
                    TextSpan(
                      text: label,
                      style: TextStyle(
                        fontSize: 11,
                        fontWeight: FontWeight.w400,
                        color: scheme.onSurfaceVariant,
                      ),
                    ),
                    TextSpan(
                      text: ' $formatted',
                      style: TextStyle(
                        fontWeight: FontWeight.w600,
                        color: scheme.onSurface,
                        fontFeatures: const [FontFeature.tabularFigures()],
                      ),
                    ),
                  ],
                ),
              ),
            );
          }(),
      ],
    );
  }

  @override
  Widget build(BuildContext context) {
    final rows = _sortedRows;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        if (widget.title.isNotEmpty)
          Text(widget.title, style: Theme.of(context).textTheme.titleMedium),
        SingleChildScrollView(
          scrollDirection: Axis.horizontal,
          child: DataTable(
            sortColumnIndex: _sortColumnIndex,
            sortAscending: _sortAscending,
            columns: [
              for (final col in widget.columns)
                DataColumn(
                  label: Text(col.label),
                  numeric: col.numeric,
                  onSort: _onSort,
                ),
            ],
            rows: [
              for (var ri = 0; ri < rows.length; ri++)
                DataRow(
                  cells: [
                    for (var ci = 0; ci < rows[ri].cells.length; ci++)
                      DataCell(
                        _buildCellWidget(
                          context,
                          widget.columns[ci],
                          rows[ri].cells[ci],
                          ci,
                          ri,
                        ),
                      ),
                  ],
                ),
              if (widget.aggregates.isNotEmpty) _buildFooterRow(context, rows),
            ],
          ),
        ),
        if (widget.omitted) const Text('Additional table data omitted.'),
      ],
    );
  }
}
