// Ares-owned locations and command lines for the desktop Hermes install.
//
// Everything lives under `<application support>/local-hermes`: the agent
// checkout (`agent`), its HERMES_HOME (`home`) and Ares's own non-secret
// bookkeeping. A user's own Hermes (`~/.hermes`, `%LOCALAPPDATA%\hermes`) is
// never read or written.
//
// Pure: no dart:io process or filesystem access, so the exact argv for each OS
// is unit-testable from any host.

/// The desktop OS a command line is built for.
enum HermesHostOs { macos, linux, windows }

/// Official installer locations (NousResearch/hermes-agent, `main` branch).
const String hermesInstallShUrl =
    'https://raw.githubusercontent.com/NousResearch/hermes-agent/main/scripts/install.sh';
const String hermesInstallPs1Url =
    'https://raw.githubusercontent.com/NousResearch/hermes-agent/main/scripts/install.ps1';

/// Latest published release (the installer's `stable` channel).
const String hermesLatestReleaseApiUrl =
    'https://api.github.com/repos/NousResearch/hermes-agent/releases/latest';

/// The release channel Ares installs: the latest published release.
const String hermesInstallChannel = 'stable';

/// Seeded into the Ares-owned HERMES_HOME before the first install so the
/// installer's launcher publication never adds an Ares-managed `hermes`
/// command to the user's PATH (`cli.expose_on_path`, read by Hermes's
/// `_launchers.expose_cli`). Existing config is never overwritten.
const String hermesSeedConfigYaml =
    '# Managed by Ares (Local Hermes on this computer).\n'
    '# Keeps this private install off the user\'s PATH.\n'
    'cli:\n'
    '  expose_on_path: false\n';

/// One process invocation: an executable and its argument vector. Paths are
/// passed as separate arguments, never interpolated into a shell string.
class HermesCommand {
  const HermesCommand(this.executable, this.arguments);

  final String executable;
  final List<String> arguments;

  @override
  String toString() => '$executable ${arguments.join(' ')}';
}

class DesktopHermesPaths {
  DesktopHermesPaths({required String root, required this.os})
    : root = _trimTrailingSeparator(root, os);

  /// `<application support>/local-hermes`.
  final String root;
  final HermesHostOs os;

  String get separator => os == HermesHostOs.windows ? r'\' : '/';

  String join(String a, String b) => '$a$separator$b';

  /// The agent checkout (`install.sh --dir`, `install.ps1 -InstallDir`).
  String get agentDir => join(root, 'agent');

  /// The private HERMES_HOME (`--hermes-home`, `-HermesHome`).
  String get homeDir => join(root, 'home');

  /// Non-secret install record (version, binary path, timestamps).
  String get recordFile => join(root, 'ares-install.json');

  /// PID of the `hermes serve` Ares last started (stale-process cleanup).
  String get pidFile => join(root, 'ares-serve.pid');

  /// Latest installer transcript (no secrets: the installer never sees one).
  String get installLogFile => join(join(root, 'logs'), 'ares-install.log');

  /// Seed config written before the first install.
  String get homeConfigFile => join(homeDir, 'config.yaml');

  /// Where the installer leaves the `hermes` command, in preference order.
  /// The current installers publish `<agent>/.hermes/bin/hermes`
  /// (`hermes_cli/_launchers.py` `ensure_install_launchers`); Windows also
  /// stages `<home>\bin`. Older layouts used the venv's own entry point.
  List<String> get binaryCandidates {
    final launchers = join(join(agentDir, '.hermes'), 'bin');
    if (os == HermesHostOs.windows) {
      final homeBin = join(homeDir, 'bin');
      final venvScripts = join(join(agentDir, 'venv'), 'Scripts');
      return [
        join(launchers, 'hermes.exe'),
        join(launchers, 'hermes.cmd'),
        join(homeBin, 'hermes.exe'),
        join(homeBin, 'hermes.cmd'),
        join(venvScripts, 'hermes.exe'),
      ];
    }
    return [
      join(launchers, 'hermes'),
      join(join(agentDir, 'venv'), 'bin/hermes'),
    ];
  }

  /// The installer script file name for this OS.
  String get installerFileName =>
      os == HermesHostOs.windows ? 'hermes-install.ps1' : 'hermes-install.sh';

  String get installerUrl =>
      os == HermesHostOs.windows ? hermesInstallPs1Url : hermesInstallShUrl;

  /// The exact installer invocation for [scriptPath] (already downloaded).
  ///
  /// Non-interactive (which skips both setup and gateway service stages in
  /// install.sh / install.ps1), latest stable release, no browser /
  /// computer-use extras, explicit Ares-owned directories.
  HermesCommand installCommand(String scriptPath) {
    if (os == HermesHostOs.windows) {
      return HermesCommand('powershell.exe', [
        '-NoProfile',
        '-NonInteractive',
        // No console window flashes up from the GUI app.
        '-WindowStyle',
        'Hidden',
        '-ExecutionPolicy',
        'Bypass',
        '-File',
        scriptPath,
        '-NonInteractive',
        '-SkipBrowser',
        '-SkipComputerUse',
        '-Channel',
        hermesInstallChannel,
        '-InstallDir',
        agentDir,
        '-HermesHome',
        homeDir,
        // Hermes 1.0 installers can register a login service; Ares starts
        // and stops this private copy itself, so the opt-out is saved.
        '-NoGatewayService',
      ]);
    }
    return HermesCommand('/bin/bash', [
      scriptPath,
      '--non-interactive',
      '--skip-browser',
      '--skip-computer-use',
      '--channel',
      hermesInstallChannel,
      '--dir',
      agentDir,
      '--hermes-home',
      homeDir,
      '--no-gateway-service',
    ]);
  }

  /// `hermes update` for the fast in-place update (Hermes 1.0's source
  /// update): it stages the new release and its dependencies while the
  /// running `hermes serve` keeps answering, then swaps at one commit point
  /// and rolls back if anything fails before it. Non-interactive; local
  /// edits (Ares's catalogue patch) stay parked instead of riding along;
  /// Ares restarts its own server, so Hermes restarts nothing.
  List<String> get updateArguments => const [
    'update',
    '--yes',
    '--keep-stash',
    '--no-gateway-restart',
    '--channel',
    hermesInstallChannel,
  ];

  /// Wraps a `.cmd`/`.bat` fallback launcher on Windows in `cmd.exe /d /c`;
  /// invokes native executables directly with no shell.
  HermesCommand binaryCommand(String binary, List<String> arguments) {
    final lower = binary.toLowerCase();
    if (os == HermesHostOs.windows &&
        (lower.endsWith('.cmd') || lower.endsWith('.bat'))) {
      return HermesCommand('cmd.exe', ['/d', '/c', binary, ...arguments]);
    }
    return HermesCommand(binary, arguments);
  }

  /// Environment overrides for installer and runtime children: the private
  /// HERMES_HOME and HERMES_INSTALL_DIR always win over anything Ares itself
  /// inherited.
  Map<String, String> baseEnvironment() => {
    'HERMES_HOME': homeDir,
    'HERMES_INSTALL_DIR': agentDir,
    // The installer prints plain text when not on a terminal; make sure.
    'NO_COLOR': '1',
    'PYTHONIOENCODING': 'utf-8',
  };

  /// `hermes serve` argv for [port]. `--isolated` keeps this private server
  /// from attaching to (or being routed through) another Hermes backend on
  /// the machine; omitted when the installed Hermes does not know the flag.
  List<String> serveArguments(int port, {bool isolated = true}) => [
    'serve',
    '--host',
    '127.0.0.1',
    '--port',
    '$port',
    if (isolated) '--isolated',
  ];

  static String _trimTrailingSeparator(String value, HermesHostOs os) {
    var out = value;
    while (out.length > 1 &&
        (out.endsWith('/') ||
            (os == HermesHostOs.windows && out.endsWith(r'\')))) {
      out = out.substring(0, out.length - 1);
    }
    return out;
  }
}

/// Parses `hermes --version` output ("Hermes Agent v0.12.3 (...)", "0.12.3")
/// into a comparable dotted version, or null.
String? parseHermesVersion(String output) {
  final match = RegExp(
    r'v?(\d+\.\d+(?:\.\d+)?(?:[-+.][0-9A-Za-z.]+)?)',
  ).firstMatch(output);
  return match?.group(1);
}

/// Numeric comparison of dotted versions (pre-release/build suffixes ignored).
int compareHermesVersions(String a, String b) {
  List<int> parts(String v) => v
      .split(RegExp(r'[-+]'))
      .first
      .split('.')
      .map((p) => int.tryParse(p) ?? 0)
      .toList();
  final pa = parts(a);
  final pb = parts(b);
  for (var i = 0; i < 3; i++) {
    final x = i < pa.length ? pa[i] : 0;
    final y = i < pb.length ? pb[i] : 0;
    if (x != y) return x.compareTo(y);
  }
  return 0;
}
