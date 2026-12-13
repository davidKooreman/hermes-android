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
A first install (and the fallback for a failed update, below) downloads and executes the official Nous Research installer from GitHub (`stable` channel, non-interactive, without browser or computer-use extras, login service declined):

- **macOS / Linux**: downloads `https://raw.githubusercontent.com/NousResearch/hermes-agent/main/scripts/install.sh` to a temp file and runs:
  ```text
  /bin/bash <script> --non-interactive --skip-browser --skip-computer-use --channel stable --dir <agent> --hermes-home <home> --no-gateway-service
  ```
- **Windows**: downloads `https://raw.githubusercontent.com/NousResearch/hermes-agent/main/scripts/install.ps1` to a temp file and runs (with console window hidden):
  ```text
  powershell.exe -NoProfile -NonInteractive -WindowStyle Hidden -ExecutionPolicy Bypass -File <script> -NonInteractive -SkipBrowser -SkipComputerUse -Channel stable -InstallDir <agent> -HermesHome <home> -NoGatewayService
  ```

All paths are passed as separate `argv` entries—never interpolated into a shell command string. Both installers automatically skip the interactive `setup` and `gateway` stages when `--non-interactive` / `-NonInteractive` is set. Output streams live to the UI and can be cancelled (SIGTERM → SIGKILL on Unix; `taskkill /PID <pid> /T /F` on Windows). Hermes 1.0's installers can register a "run at login" service; `--no-gateway-service` / `-NoGatewayService` saves the opt-out, because Ares starts and stops this private copy itself.

### 2a. Updates: Hermes's own in-place update
**Update** on an existing install runs that install's own `hermes update` instead of the installer:

```text
<agent>/.hermes/bin/hermes update --yes --keep-stash --no-gateway-restart --channel stable
```

Hermes 1.0 stages the new release and its dependencies (a new dependency generation) while the old ones stay selected, swaps at one commit point, and rolls back cleanly if anything fails before it. On macOS and Linux the running `hermes serve` keeps answering throughout, so Ares then shows **Restart to update**: it stops and starts the server and refreshes the saved This computer account's port and token in place. Measured on an M-series Mac updating v0.23.6 → v1.0.0: the update took 67 s with the server answering every health check (58/58), and the restart took 4 s. The old path (installer with the server stopped) took 146 s of downtime. An "already up to date" run takes about 35 s.

- `--keep-stash` leaves Ares's catalogue patch parked rather than reapplied onto the new code; Ares removes it before the update anyway and `startRuntime` reapplies it.
- `--no-gateway-restart`: Ares restarts its own server; Hermes restarts nothing.
- On Windows the running server holds the venv's native files open, so Ares stops it first; there is no restart prompt afterwards.
- If `hermes update` fails (or the install predates it), Ares logs "Falling back to the full Hermes installer." and runs the installer as before, keeping the update's transcript above it in the log.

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

### 5. Ares's model catalogue

The **Model catalog** section lists Ares's own models, not Hermes's built-in ones. The list is `assets/local_models/ares_catalog.json`, in Hermes's catalogue format (schema 3):

| Model | Build | Download | Drafter |
|---|---|---|---|
| AEON Qwen3.8 27B Uncensored | `mradermacher/…AEON-ULTIMATE-UNCENSORED-BF16-i1-GGUF` i1-Q4_K_M | 17.6 GB | z-lab DFlash2 (and the built-in MTP head) |
| Inkling 2 Mini Uncensored | `AtomicChat/Inkling-2-Mini-Uncensored-GGUF` AD-IQ4_XS | 14.6 GB | none: `maternion`'s DFlash2 drafter fails every speculative batch on b12969 (tested on macOS) |
| Qwen4 35B-A3B (16 GB) | `unsloth/Qwen4-35B-A3B-GGUF` UD-IQ2_M; its 11.5 GB n-gram table is read from disk | 26.0 GB | `foobarbif` DFlash2 (and the built-in MTP head) |
| AEON Gemma 4 12B Abliterated | `mradermacher/Gemma-4-12B-it-AEON-Abliterated-K4-BF16-i1-GGUF` i1-Q4_K_M | 7.5 GB | unsloth's Gemma 4 12B MTP head |
| Gemma 4 E2B (QAT + MTP) | `unsloth/gemma-4-E2B-it-qat-GGUF` qat-UD-Q4_K_XL; listed under **Small models**, as on the phone | 3.4 GB | unsloth's Gemma 4 assistant MTP head (59 MB) |
| Qwen3.8 Flash Next Abliterated | `SC117/Qwen3.8-Flash-Next-GSQ-RCO-abliterated-GGUF` Q2_0 | 66.9 GB | SC117's MTP head (stock llama.cpp cannot run its DFlash2 drafter yet) |
| GLM 5.3 Flash REAP | `patrickbdevaney/GLM-5.3-Flash-REAP50-GGUF` IQ3_M | 68.2 GB | none (its DFlash2 GGUF needs a llama.cpp fork) |
| DeepSeek V4.1 Flash | `ISTA-DASLab/DeepSeek-V4.1-Flash-1017-GSQ-RCO-GGUF` IQ1_M; the 110.6 GB Engram table is read from disk | 223.8 GB | unsloth's DSpark head, used when the model spills past GPU memory |

Every entry pins each file to a Hugging Face commit, carries its vision projector and the author's sampling (AEON: temperature 0.6, top-p 0.95, top-k 20, plus presence penalty 0.5 for Flash Next; AEON Gemma: temperature 1.0, top-k 64; Mia's Inkling and GLM recipes: temperature 0.7, top-k 20), and needs llama.cpp `b12969` (Hermes v1.0.0's engine). Hermes prices each one for the machine and marks the ones that do not fit as **Too large**. The **Small models** section is unchanged.

Hermes reads companions and sampling only from its built-in catalogue and re-fetches that from GitHub, so Ares patches its private Hermes copy (`AresLocalCatalog`, `lib/core/services/desktop_local_runtime/ares_local_catalog.dart`):

- `startRuntime` writes the list to `<home>/ares-local-catalog.json`, appends the block in `aresCatalogPatch` (`lib/core/services/desktop_local_runtime/ares_catalog_patch.dart`; kept out of the bundled assets because App Store export rejects Python text in the app) to `<agent>/hermes_cli/local_runtime/catalog.py`, and starts `hermes serve` with `ARES_LOCAL_CATALOG` naming the list. The block makes the list replace the packaged and refreshed catalogues, lets the list's sampling win over the GGUF's own `general.sampling.*` metadata, and tells Hermes that DeepSeek V4.1's Engram table is read from disk, as Hermes already does for Qwen4.
- `install()` takes the block out first, so the official installer finds the checkout exactly as it left it and has nothing to stash.
- When `catalog.py` no longer has `_load_catalog`, `CATALOG`, `refresh_catalog` and `entry_for_model`, Ares leaves it unpatched and does not set the variable. Hermes then shows its own catalogue.

The block also adds ggml's ternary types (TQ1_0, TQ2_0) to Hermes's GGUF reader, which Gemma 4 E2B's mobile build uses; without them Hermes refuses to plan the file.

A small model with a `catalogId` in `phone_models.dart` (Gemma 4 E2B) appears under **Small models** as its catalogue row, so its download brings the drafter and vision projector, and is left out of the catalogue list.

The view shows catalogue models only once Hermes reports the engine installed and new enough for them. Until then a note counts the models still to come.

Verified on macOS against Hermes v1.0.0 (Apple M-series, 24 GB). The patched catalogue replaced Hermes's and survived `refresh_catalog(force=True)`. Hermes priced Inkling 2 Mini and AEON Gemma as fitting and the rest as too large. Its download plan fetched AEON Gemma's three files at the pinned revisions with the expected byte counts. llama.cpp `b12969` (archive SHA-256 matching Hermes's lock) served it from Hermes's own preset: MTP drafting at 67.5% acceptance and 53 tok/s, and an image prompt answered correctly. Gemma 4 E2B ran the same way from Hermes's preset with its MTP draft and vision projector and described an image correctly. Inkling 2 Mini ran from Hermes's preset at 6.9 tok/s. The larger models were checked only through their GGUF headers, read with Hermes's own reader.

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
