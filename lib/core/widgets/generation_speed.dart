import 'package:flutter/material.dart';
import '../composer/generation_speed.dart';
import '../theme/hermes_theme.dart';

class GenerationSpeedScope extends InheritedWidget {
  const GenerationSpeedScope({super.key, this.speed, required super.child});
  final GenerationSpeed? speed;
  static GenerationSpeed? of(BuildContext context) =>
      context.dependOnInheritedWidgetOfExactType<GenerationSpeedScope>()?.speed;
  @override
  bool updateShouldNotify(GenerationSpeedScope oldWidget) =>
      !identical(speed, oldWidget.speed);
}

/// A usable `avg_tps` (stock Hermes's rolling average), or null.
double? reportedAverageTps(double? tps) =>
    tps != null && tps.isFinite && tps > 0 ? tps : null;

class GenerationSpeedLabel extends StatelessWidget {
  const GenerationSpeedLabel({super.key, this.speed, this.averageTps});
  final GenerationSpeed? speed;

  /// Stock Hermes's `avg_tps`: output tokens over API time for the last few
  /// model calls. Shown when the server sends no measured speed.
  final double? averageTps;
  @override
  Widget build(BuildContext context) {
    final current = speed?.live?.sample;
    final active = speed?.live != null && !speed!.live!.closed;
    final measured = active ? current?.rate : speed?.latest?.rate;
    final average = measured == null ? reportedAverageTps(averageTps) : null;
    final rate = measured ?? average;
    final band = speedBand(rate);
    final color = rate == null
        ? Theme.of(context).colorScheme.onSurfaceVariant
        : HermesTokens.of(context).colorForGenerationSpeed(rate);
    final label = rate == null
        ? generationRateLabel(null)
        : '${average != null
              ? 'Avg'
              : current != null
              ? 'Current'
              : 'Last'} ${generationRateLabel(rate)}';
    final description =
        '$label · $band. ${rate == null
            ? 'Provider has not reported measured speed.'
            : average != null
            ? 'Average of the last few model calls as Hermes reports it: output tokens over API time, including prompt processing. Not a hardware decode benchmark.'
            : current != null
            ? 'Actual cumulative native output tokens / local server generation elapsed time, including prompt processing. Not a hardware decode benchmark.'
            : 'Last completed API response, not live inference speed. Includes prompt processing and network time.'}';
    return Tooltip(
      message: description,
      child: Semantics(
        label: description,
        child: ExcludeSemantics(
          child: Text(
            label,
            key: const ValueKey('composer-generation-speed'),
            maxLines: 1,
            softWrap: false,
            overflow: TextOverflow.ellipsis,
            textAlign: TextAlign.end,
            style: TextStyle(color: color, fontSize: 12),
          ),
        ),
      ),
    );
  }
}

class GenerationSpeedBreakdown extends StatelessWidget {
  const GenerationSpeedBreakdown({super.key, this.speed, this.averageTps});
  final GenerationSpeed? speed;

  /// See [GenerationSpeedLabel.averageTps].
  final double? averageTps;
  @override
  Widget build(BuildContext context) => Column(
    key: const ValueKey('composer-generation-breakdown'),
    crossAxisAlignment: CrossAxisAlignment.stretch,
    mainAxisSize: MainAxisSize.min,
    children: [
      const SizedBox(height: 8),
      if (speed == null && reportedAverageTps(averageTps) != null)
        Text('Recent avg · ${generationRateLabel(averageTps)}')
      else
        Text('Session avg · ${generationRateLabel(speed?.average)}'),
      for (final row in speed?.models ?? const <GenerationSample>[])
        Text(
          '${row.provider} / ${row.model} · ${generationRateLabel(row.rate)}',
          softWrap: true,
        ),
      Text(
        speed == null
            ? reportedAverageTps(averageTps) != null
                  ? 'Average of the last few model calls, as Hermes reports it: ${generationRateLabel(averageTps)}. Per-model detail needs a Hermes that reports measured speed.'
                  : 'Measured speed not reported by this server.'
            : '${speed!.calls} measured calls · ${speed!.outputTokens} output tokens · ${speed!.duration.toStringAsFixed(1)}s API time. Earlier or unsupported calls may not be covered.',
        style: Theme.of(context).textTheme.bodySmall,
      ),
      if (speed != null)
        Text(
          speed?.live?.sample == null
              ? 'Last completed response; not live. API time includes prompt processing and network, excludes time between calls.'
              : 'Current: actual native counters / local server elapsed time including prompt processing. Averages use completed API responses including network, not progress. Other providers may not supply live counters.',
          style: Theme.of(context).textTheme.bodySmall,
        ),
    ],
  );
}
