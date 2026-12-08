// How far through the official Hermes installer a run is, from its output.
//
// The installer prints no overall percentage, but both `install.sh` and
// `install.ps1` print the same line as each stage finishes. Each of those
// lines moves the bar to a fixed point; between them, the tool downloads'
// own percentages and plain output creep it towards the next point, never
// past it. The result is an estimate by stage that only moves forward, and
// it stays below 100 % until the installer has actually exited cleanly.

/// A stage-finished line and the share of the whole install done by then.
/// The shares follow measured runs: dependencies are most of the time.
const List<(String, double)> hermesInstallMilestones = [
  ('prerequisites ok', 0.06),
  ('Hermes Agent cloned', 0.24),
  ('bootstrap Python ready', 0.36),
  ('dependencies installed', 0.86),
  ('app products and hermes command ready', 0.93),
  ('config prepared', 0.97),
  ('install complete', 0.99),
];

final RegExp _toolPercent = RegExp(r'(\d{1,3}(?:\.\d+)?)%');

/// Fraction (0 to 0.99) of the install that [lines] show as done.
double hermesInstallProgress(Iterable<String> lines) {
  var stage = 0;
  var floor = 0.0;
  var within = 0.0;
  for (final line in lines) {
    if (line.trim().isEmpty) continue;
    var advanced = false;
    for (var i = stage; i < hermesInstallMilestones.length; i++) {
      if (line.contains(hermesInstallMilestones[i].$1)) {
        stage = i + 1;
        floor = hermesInstallMilestones[i].$2;
        within = 0;
        advanced = true;
        break;
      }
    }
    if (advanced || stage >= hermesInstallMilestones.length) continue;
    // Inside a stage: a download's own percentage counts for up to half of
    // the stage (several tools download one after another), and any other
    // line closes a little of what is left.
    final match = _toolPercent.firstMatch(line);
    final percent = match == null ? null : double.tryParse(match.group(1)!);
    if (percent != null && percent <= 100) {
      final share = percent / 100 * 0.5;
      if (share > within) within = share;
    } else {
      within += (0.9 - within) * 0.04;
    }
  }
  if (stage >= hermesInstallMilestones.length) return 0.99;
  final ceiling = hermesInstallMilestones[stage].$2;
  final value = floor + (ceiling - floor) * within.clamp(0.0, 0.9);
  return value.clamp(0.0, 0.99);
}
