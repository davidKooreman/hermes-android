# Desktop Local Hermes (macOS, Windows, Linux)

Ares Desktop lets users install and run an official Hermes Agent instance on their own computer and manage local GGUF models directly from the **Connect** screen and **Settings → Local Hermes**.

Unlike the separate Android on-device build, desktop builds do **not** bundle Python or `llama.cpp`. Instead, Ares manages a private, official Hermes installation inside Ares's own application-support directory and drives Hermes's built-in `local_models` dashboard API over authenticated loopback HTTP.

---

## Architecture

### 1. Isolated Ares-managed Hermes install
All state lives under `<application support>/local-hermes` (via `path_provider`'s `getApplicationSupportDirectory()`):

- `<root>/agent` — Hermes checkout (`--dir` / `-InstallDir`)
- `<root>/home` — private `HERMES_HOME` (`--hermes-home` / `-HermesHome`)
- `<root>/ares-install.json` — non-secret install metadata (resolved binary path, version, timestamp, `--isolated` support)
- `<root>/ares-serve.pid` — PID of the last `hermes serve` child started by Ares (used only for crash-recovery cleanup after verifying the command line belongs to `<root>/agent`)
- `<root>/logs/ares-install.log` — transcript of the last installer run (contains no secrets)

Ares never reads or writes a user's own `~/.hermes` or `%LOCALAPPDATA%\hermes`.

Before the first install, Ares seeds `<root>/home/config.yaml` (if absent) with:

```yaml
cli:
  expose_on_path: false
```

so Hermes's launcher publication writes `<root>/agent/.hermes/bin/hermes` without modifying `~/.local/bin` or shadowing any existing user `hermes` command. On Windows, `install.ps1` adds `<HermesHome>\bin` to the User `PATH`; Ares removes that exact private entry immediately after installation using an environment variable (never interpolating paths into a shell string). The removal reads and writes `HKCU\Environment\Path` raw so it keeps the value's registry kind (REG_EXPAND_SZ by default) and unexpanded `%VAR%` entries. Note that `install.ps1` itself writes the PATH through `[Environment]::SetEnvironmentVariable`, which already flattens it to an expanded REG_SZ; that is upstream behaviour Ares cannot avoid without patching the installer.

### 2. Official installer execution
Install and update both download and execute the official Nous Research installer from GitHub (`stable` channel, non-interactive, without browser or computer-use extras):

- **macOS / Linux**: downloads `https://raw.githubusercontent.com/NousResearch/hermes-agent/main/scripts/install.sh` to a temp file and runs:
  ```text
  /bin/bash <script> --non-interactive --skip-browser --skip-computer-use --channel stable --dir <agent> --hermes-home <home>
  ```
- **Windows**: downloads `https://raw.githubusercontent.com/NousResearch/hermes-agent/main/scripts/install.ps1` to a temp file and runs (with console window hidden):
  ```text
  powershell.exe -NoProfile -NonInteractive -WindowStyle Hidden -ExecutionPolicy Bypass -File <script> -NonInteractive -SkipBrowser -SkipComputerUse -Channel stable -InstallDir <agent> -HermesHome <home>
  ```

All paths are passed as separate `argv` entries—never interpolated into a shell command string. Both installers automatically skip the interactive `setup` and `gateway` stages when `--non-interactive` / `-NonInteractive` is set. Output streams live to the UI and can be cancelled (SIGTERM → SIGKILL on Unix; `taskkill /PID <pid> /T /F` on Windows).

### 3. Process supervision and connection binding
When starting Local Hermes (`HermesServeSupervisor`):

1. Picks an ephemeral free TCP port on `127.0.0.1`.
2. Mints a fresh 32-byte CSPRNG session token (`base64url`, unpadded, 43 chars).
3. Spawns `hermes serve --host 127.0.0.1 --port <port> [--isolated]` with `HERMES_HOME=<home>` and `HERMES_DASHBOARD_SESSION_TOKEN=<token>` in the child environment.
4. Polls `desktopHermesHealthProbe`: verifies `GET /api/status` returns `200` and `GET /api/config` with `Authorization: Bearer <token>` returns `200` (using `/api/config` rather than `/api/sessions` because a brand-new `HERMES_HOME` has no `state.db` yet and returns `503 Session store is not initialized` on `/api/sessions` until the first chat).
5. Saves/updates the single stable local-device account (`signInMethod == 'local_device'`, `id == 'local-device-hermes'`, label `"This computer (Local Hermes)"`) through `ConnectionManager.saveLocalDeviceConnection`, keeping the token strictly in secure storage / memory.
6. Stops gracefully on Stop or app exit (`didRequestAppExit` / `AppLifecycleState.detached`): SIGTERM (or `taskkill /T` on Windows) followed by SIGKILL (or `taskkill /T /F`) after a 10s timeout.

### 4. Local models API integration
`LocalModelsClient` (`lib/core/services/desktop_local_runtime/local_models_client.dart`) is a typed, Bearer-authenticated loopback client matching `hermes_cli/web_routers/local_models.py`:

- `GET /api/local-models/status`, `/hardware`, `/catalog`, `/jobs`, `/jobs/{id}`, `/search`, `/search/files`
- `POST /api/local-models/runtime/install`, `/download`, `/download/pause`, `/download/resume`, `/quickstart`, `/server`, `/eject`, `/activate`, `/download-browsed`, `/sideload`
- `DELETE /api/local-models/models/{id}`

`DesktopLocalRuntimePlatform` implements `LocalRuntimePlatform` and `DesktopLocalHermesService`, plugging directly into `LocalRuntimeController`, `NgLocalRuntimeScreen`, `NgConnectScreen`, `NgSettingsPage`, and `NextGenHome` recovery. Android continues using `MethodChannelLocalRuntimePlatform` and `defaultLocalHealthProbe` unchanged.

---

## Per-Platform Behavior & Build Flags

Gating is controlled by the compile-time Dart define `ARES_DESKTOP_LOCAL_RUNTIME` (`lib/core/services/desktop_local_runtime/desktop_local_runtime_config.dart`):

| Platform | Default (`ARES_DESKTOP_LOCAL_RUNTIME` unset) | Override `=true` | Override `=false` |
| --- | --- | --- | --- |
| **Windows** (installer & MSIX) | Enabled | Enabled | Disabled |
| **Linux** | Enabled | Enabled | Disabled |
| **macOS** | **Disabled** (Mac App Store safe) | **Enabled** (direct-download DMG) | Disabled |
| **Android / iOS / Web** | Disabled (Android keeps its separate `ARES_LOCAL_RUNTIME` embedded build) | Disabled | Disabled |

### macOS: App Store vs Direct-Download DMG

- **Mac App Store build (default, `ARES_DESKTOP_LOCAL_RUNTIME` unset or `false`)**:
  - Uses existing `macos/Runner/Release.entitlements` (App Sandboxed) untouched.
  - No Hermes installer, no child process spawning, and no **Settings → Local Hermes** card.
  - The **Connect** screen offers **"Connect to Hermes on this Mac"**, which probes `http://127.0.0.1:9119` (Hermes's default dashboard port) and, if reachable, pre-fills the normal connect flow.
- **Direct-download macOS DMG (`--dart-define=ARES_DESKTOP_LOCAL_RUNTIME=true`)**:
  - Uses `macos/Runner/ReleaseDirect.entitlements`, which omits `com.apple.security.app-sandbox` (so Ares can download and execute Hermes and `llama.cpp`) and omits `com.apple.security.keychain-access-groups` (because explicit keychain access groups require an embedded provisioning profile and Developer ID DMG distribution without a profile fails code-signing / launch with that entitlement). It keeps `com.apple.security.network.client`, `com.apple.security.network.server`, `com.apple.security.device.audio-input`, and `com.apple.security.files.user-selected.read-write`.
  - Build a direct-download release by passing `--dart-define=ARES_DESKTOP_LOCAL_RUNTIME=true` and pointing Xcode's `CODE_SIGN_ENTITLEMENTS` for the Runner target at `Runner/ReleaseDirect.entitlements` (for example in the DMG release workflow / `xcodebuild` override `CODE_SIGN_ENTITLEMENTS=Runner/ReleaseDirect.entitlements` when archiving `macos/Runner.xcworkspace`, without mutating `Release.entitlements` or `DebugProfile.entitlements`).

### Windows: Installer & Microsoft Store (MSIX) Caveats

- All Ares-managed files live under `getApplicationSupportDirectory()` (`%APPDATA%\...\local-hermes`), which inside an MSIX package automatically resolves to the app's packaged AppData root (`%LOCALAPPDATA%\Packages\<PFN>\LocalCache\Roaming\...`).
- **MSIX virtualization caveats requiring real-PC verification**:
  - MSIX virtualizes writes under AppData and HKCU Registry (`HKCU\Environment\Path`), and child processes (`powershell.exe`, `uv`, `git`, Python, `hermes.exe`) inherit the package identity/virtualized filesystem context.
  - Although all Hermes paths stay inside the app's own support directory (so child processes see consistent paths), `install.ps1` downloads `uv`, PortableGit, and Python and writes into `<InstallDir>` and `<HermesHome>`, and `Set-LauncherUserPath` / Ares's PATH tidy touch `HKCU\Environment`. Execution policy, SmartScreen / Defender behavior, long-path limits (>260 chars inside deep `LocalCache\Packages\<PFN>` roots), and `taskkill /T` inside an MSIX AppContainer / full-trust `runFullTrust` package **must be verified on a real Windows PC** before shipping MSIX with the feature on.

---

## Security Notes

- **Loopback only**: `hermes serve` binds strictly to `127.0.0.1` on an ephemeral OS-assigned port.
- **Token handling**:
  - A fresh 32-byte CSPRNG token is minted on every start.
  - Passed to `hermes serve` exclusively via the `HERMES_DASHBOARD_SESSION_TOKEN` child environment variable—never on command-line arguments (which are visible in process tables).
  - Stored only in memory and in `ConnectionManager`'s secure credential store—never in plaintext `SharedPreferences` or install records.
  - Redacted defensively from captured child `stdout`/`stderr` logs before storing in memory (`<redacted>`).
  - Never printed by `HermesServeEndpoint.toString()`.
- **Process isolation & cleanup**:
  - `HERMES_HOME` and `HERMES_INSTALL_DIR` are forced to Ares's private directories, and any inherited `HERMES_DASHBOARD_SESSION_TOKEN` is stripped before running the installer or version probes.
  - Stale PID cleanup on launch inspects the process command line (`ps` / `Get-CimInstance Win32_Process`) and terminates the PID **only** if its command line contains both Ares's exact `agentDir` and `serve`, so a user's own Hermes process or a reused PID is never touched.
- **WebSocket auth on loopback**: Desktop `hermes serve` runs in loopback mode (`auth_required = false`) without a cookie/OAuth session, so `NextGenGateway` connects to `/api/ws` with the loopback session token on desktop while Android retains its `POST /api/auth/ws-ticket` subprotocol ticket path unchanged.

---

## Verification Status (Verified vs Not Yet Verified)

| Area | Status | Evidence / Notes |
| --- | --- | --- |
| Static analysis (`flutter analyze --fatal-infos`) | **Verified** | Clean across entire repo (`0` issues). |
| Unit & widget tests (desktop runtime, supervisor, REST client, UI, Connect, Settings) | **Verified** | 28 new tests + 53 existing Android local-runtime tests passing (`81/81`). Full `flutter test` suite run: 7,069 passed, 14 skipped; 3 unrelated perf-budget tests timed out under full-suite CPU load and passed 28/28 when re-run standalone. |
| Android regression safety | **Verified** | Controller selection test confirms `MethodChannelLocalRuntimePlatform` on Android; all 53 existing `test/local_runtime_*_test.dart` and `test/local_full_*_test.dart` tests pass unchanged. |
| macOS debug build (`--dart-define=ARES_DESKTOP_LOCAL_RUNTIME=true`) | **Verified** | `flutter build macos --debug --dart-define=ARES_DESKTOP_LOCAL_RUNTIME=true` succeeded (`build/macos/Build/Products/Debug/Ares.app`). |
| Real macOS end-to-end (official GitHub `install.sh` → `hermes serve` → Bearer auth → `/api/status`, `/api/local-models/status`, `/hardware`, `/catalog` → saved connection → `DashboardApiClient.getSessionsPage()` → clean stop) | **Verified** | Passed against a throwaway directory on macOS: installed Hermes `v0.23.6`, started `hermes serve` on ephemeral loopback port, rejected unauthenticated `/api/config` (`401`), received `uma=true` / `24.0 GB` hardware and 5 catalog entries, loaded sessions (`0 sessions`), verified token redaction and zero lingering `hermes serve` processes. |
| Real local GGUF download + token generation on macOS | **Not yet verified** | Catalog/hardware/status endpoints were verified live, but no model binary or llama.cpp engine was downloaded during automated E2E. |
| macOS direct-download DMG code-signing & notarization with `ReleaseDirect.entitlements` | **Not yet verified** | Entitlements file added and documented; release archive + notarization pipeline not run on this machine. |
| macOS App Store sandboxed GUI run (`ARES_DESKTOP_LOCAL_RUNTIME=false`) | **Not yet verified** | Connect screen loopback probe and Settings card absence are verified in widget tests, not in a signed App Store sandbox container. |
| Windows install + serve path (real PC, unpackaged) | **Verified 2026-12-08** (SAM-GAMING, Windows 11, RTX 5080; S4U task as a standard user) | The exact installer argv ran the official `install.ps1` non-interactively into `...\AppData\...\Sam Russell\Ares\local-hermes` (path with a space): exit 0 in 539 s, Hermes v0.23.6 stable, `--isolated` supported. The first binary candidate `agent\.hermes\bin\hermes.exe` exists (and `home\bin\hermes.exe`). `hermes serve --host 127.0.0.1 --port 18765 --isolated` with `HERMES_DASHBOARD_SESSION_TOKEN` passed Bearer `/api/config` in 12 s; unauthenticated 401; `/api/status`, `/api/local-models/status`, `/hardware` (RTX 5080, 15.9 GB VRAM) and `/catalog` returned 200; `taskkill /T /F` left no process. The PATH tidy, rewritten to keep the registry kind, was tested on the PC against a scratch `HKCU\Environment` value (REG_EXPAND_SZ, `%USERPROFILE%` and trailing `;` kept, only the Ares entry removed). The Ares GUI itself was not run on Windows, and no model was downloaded there. |
| Windows installer build (real PCs) | **Verified** | `test_live/desktop_local_hermes_live_test.dart` passed on a Windows 11 PC (install, serve, API, stop; user PATH unchanged, nothing left behind). The Inno Setup installer build was then installed on a second PC and Hermes installed from the app's own screen. A first attempt failed with `os error 448`: Setup's RedirectionGuard was inherited by the launched app; the installer now sets `RedirectionGuard=no`. Not run: a model download and chat. |
| Windows Microsoft Store MSIX (real PC) | **Not yet verified** | Requires real Windows MSIX testing for virtualized AppData paths, long path lengths, PowerShell/Git/Python execution inside package context, and User PATH virtualization. |
| Linux (Debian 12 arm64 container, ordinary user) | **Verified** | `test_live/desktop_local_hermes_live_test.dart` ran the official installer into a throwaway directory, started `hermes serve`, checked `/api/status`, the 401 without a token, the local-models status/hardware/catalogue endpoints and the session list, then stopped it with no process or `~/.hermes` left behind. `flutter build linux --release` succeeded with no missing libraries. The installer needs the distro's `libatomic1` package; without it Ares now says so. Not run: the GTK app's own window, x64, a model download. |
