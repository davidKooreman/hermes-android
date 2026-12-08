# Mobile full runtime — Android runtime/packaging (worker B)

Branch `feat/mobile-full-runtime-android` (base `420632af`). Experimental `com.hermesagent.ares.localdebug`
("Ares Local Test") only; emulator evidence only — **no physical-phone verification**, nothing pushed,
tagged or published. Runtime archive still built from fork pin **`de9a4a49`**.

## What changed

| Area | Change |
|---|---|
| Config | `config.yaml` is created on first run, then **merge-only** (`ares_local_runtime/mobile_config.py`, ruamel round-trip, comments kept, file `0600`, atomic). Managed keys only: `providers.ares-local` (replaced each start: loopback `base_url`/port, per-start bearer `api_key`, `api_mode: chat_completions`, `model: qwen3-0.6b-q8_0`, `context_length` 2048/4096), `terminal.cwd = $HERMES_HOME/workspace`, `dashboard.turn_isolation: false`, `local_runtime.enabled: false`. Everything else (model.default/provider, other providers, toolsets, fallback, comments) is preserved. Credentials (`.env`, `auth.json`) are never touched. Fresh install: `model: {provider: ares-local, default: qwen3-0.6b-q8_0}` and **no** `platform_toolsets` restriction. The exact V1 rewritten profile (custom loopback + `platform_toolsets.cli: []`) is migrated once to the named provider; a user's own custom loopback config is not. Unparseable files are kept aside as `config.yaml.unparseable-<ts>`. |
| Network | `install_offline_network_guard` removed (no socket/DNS patching); `INTERNET` permission in the module manifest. The llama server is still `127.0.0.1`, OS-assigned port, bearer-authenticated. The V1 `OPENAI_BASE_URL`/`OPENAI_API_KEY` loopback export is gone (it would shadow/leak against the real OpenAI provider); only values equal to the managed token or a loopback URL are removed, a user's own key is left alone. |
| Env contract | Set in `runtime_service.prepare_mobile_environment` **before** Hermes import: `HERMES_HOME`, `HOME`, `HERMES_MOBILE_PYTHON=<nativeLibraryDir>/libhermes_python.so` (only when the launcher and its Python home are ready), `HERMES_MOBILE_SHELL=/system/bin/sh`, `SHELL`, `TMPDIR=<cacheDir>/hermes-tmp`, `PATH=$HERMES_HOME/bin:<existing>:/system/bin:/system/xbin:/vendor/bin`, `LD_LIBRARY_PATH=<nativeLibraryDir>:…`, `PYTHONHOME`/`HERMES_MOBILE_PYTHONHOME`, `PYTHONPATH`/`HERMES_MOBILE_PYTHONPATH=<extracted Hermes source>`, `SSL_CERT_FILE=<python-home>/cacert.pem`, `PYTHONUNBUFFERED=1`. `$HERMES_HOME/bin/{python3,python,python3.14}` are symlinks to the launcher; `$HERMES_HOME/.python-home` names the prefix for children whose env was scrubbed. |
| Python launcher | `tools/local_runtime/python-launcher/hermes_python_launcher.c` → `libhermes_python.so`, NDK 28.2, PIE, `linker64`, 16 KB `PT_LOAD`, `DT_NEEDED` only `libdl.so`/`libc.so`; it `dlopen`s `libpython3.14.so` from its own directory and calls `Py_BytesMain` (full `python3` CLI). If `LD_LIBRARY_PATH` lacks its directory it adds it and re-execs once (extension DT_NEEDED like `libssl_python.so`). Built by the preparer (`android_python_launcher.py`, reproducible, audited, fail-closed) into `build/local-runtime/staged/python-launcher/arm64-v8a/`, added to `jniLibs`. `android/app/build.gradle.kts`: `jniLibs.useLegacyPackaging = localRuntime` so the package manager **extracts** native libs to `nativeLibraryDir` (W^X only allows `execve` there). Remote-only builds unchanged (`false`). |
| Python home | `mobile_env.prepare_python_home(apk, files/local-hermes/python-home)` extracts, once per APK build (key = Chaquopy `build.json` + asset CRCs), a standard prefix from the installed APK: `bootstrap.imy` (minus `java/`) + `stdlib-common.imy` → `lib/python3.14/`, `stdlib-arm64-v8a.imy` + `bootstrap-native/arm64-v8a/*.so` → `lib-dynload/`, `requirements-*.imy` → `site-packages/`, `cacert.pem`. Traversal-safe, staged+renamed, stale keys pruned. |
| Self-check | After start, a daemon thread runs `$HERMES_MOBILE_PYTHON -c …` as a **child of the runtime process**; non-secret result in `$HERMES_HOME/logs/ares-python-cli-selftest.json` and runtime status `python_cli_selftest`. It checks CPython/SSL/SQLite plus cffi allocation, RSA PKCS#8 load/sign/verify, Fernet, Google service-account JWT signing, Azure/MSAL imports, rpds `HashTrieMap`, and Hermes's Vertex/Azure adapters without network requests or real credentials. |
| Provider deps | Lock contains **84 wheels**: the original provider SDKs plus `google-auth==2.62.0`, `azure-identity==1.26.0`, their pure-Python closures, native `cryptography==50.0.2` + `cffi==2.1.1`, and MCP's native `rpds-py==2026.9.1`. Cryptography statically links OpenSSL 3.5.9; cffi statically links libffi 3.5.2. Versions = fork `uv.lock`. Closure verified with `pip download --require-hashes --platform android_24_arm64_v8a`; 36/36 Python tests and 52/52 Kotlin runtime tests pass. |
| Local model foreground-only | `runtime_service.unload_local_model()` frees only the JNI weights (Hermes + both loopback servers stay up; local requests get the authenticated `503 not_loaded`); `ensure_local_model_loaded()` reloads; `start_local_hermes` on an already-running runtime reloads the model and returns the **same** port/token. `onTrimMemory` in the worker now unloads the model only. |
| Foreground service | `LocalRuntimeService` declares `foregroundServiceType="specialUse"` (+ subtype justification) in `:local_hermes`; `ACTION_ENTER_FOREGROUND` → `startForeground(…, FOREGROUND_SERVICE_TYPE_SPECIAL_USE)` with the ongoing, low-importance "**Hermes is working**" notification (channel `hermes_runtime_work`, tap opens the app); `ACTION_EXIT_FOREGROUND` → `stopForeground(REMOVE)` + `stopSelf` (binding keeps Hermes). `START_NOT_STICKY`. Decisions in pure `BackgroundWorkPolicy`. |
| Archive builder | `python3.14 -m tools.local_runtime.runtime_archive --fork-repo <fork> --commit <sha/ref> [--branch B] --output-dir <dir> [--update-pins]` = `git archive` of the exact commit → production bundler → gzip MTIME 0 → manifest; `--update-pins` rewrites `runtime-artifacts.lock.json` `hermes_fork` and `LocalRuntimeCatalog.kt` constants. Reproduces the current pin byte-exactly (`de9a4a49` → 17551102 bytes, `8994e1c8…`). The preparer's previously broken `--hermes-repo` fallback now uses it at the locked commit. |

## Platform channel contract for Dart (worker C)

Channel `com.hermesagent.ares/local_runtime` (existing methods unchanged: `getCapabilities`, `getStatus`,
`startDownload`, `pauseDownload`, `cancelDownload`, `deleteModel`, `startRuntime`, `stopRuntime`). New:

| Method | Args | Returns |
|---|---|---|
| `runtimeCapabilities` | – | `{profile:"mobile-full", networkEnabled:true, cloudProviders:true, localModelForegroundOnly:true, localProviderId:"ares-local", localModelId, pythonLauncherPresent, pythonLauncherPath, shell:"/system/bin/sh", backgroundWorkSupported:true, foregroundServiceType:"specialUse", backgroundEnabled, notificationPermissionGranted, bundledProviderSdks:[openai, anthropic, mistralai, boto3, google-auth, azure-identity], unavailableProviderSdks:{}}` |
| `setBackgroundEnabled` | `{enabled: bool}` (default true) | status map. User master switch; false never starts the FGS. |
| `setBackgroundWork` | `{workId: String, active: bool, label?: String}` | status map + `ok`. Reference-counted by `workId`; the FGS is held while ≥1 active id, background enabled and runtime running. **Call `active:true` when a cloud turn / cron / task starts, while the app is visible** (Android 12+ forbids starting an FGS from the background → `foregroundServiceError: "ForegroundServiceStartNotAllowedException"`, `ok:false`). Call `active:false` when it settles. Ids expire after 6 h. `label` becomes the notification text. |
| `unloadLocalModel` / `loadLocalModel` | – | worker reply (`ok`, `was_loaded` / `already_loaded`, `load_ms`, error fields) |

`startRuntime` reply adds `localModelLoaded`, `pythonCliReady`, `pythonCliError`, `localProviderId:"ares-local"`,
`defaultProvider` (token still only in this reply). Status/event map (`local_runtime_events`) adds
`networkEnabled`, `backgroundEnabled`, `backgroundWorkCount`, `foregroundServiceActive`, `foregroundServiceError`,
`appForeground`, `localModelUnloadedForBackground`.

Native behaviour: the bridge tracks app visibility with `ActivityLifecycleCallbacks`; 3 s after the last
Activity stops it unloads the local model (only); on return it reloads it if it was unloaded for background.
Critical `onTrimMemory` stops the runtime only when no work is active, otherwise unloads the model only.
Activity finish stops the runtime only when no work is active. **The existing Dart stop-on-background (observed:
`ws closed … code=1012` then both listeners closed) must be skipped by Dart while it has active work registered**,
otherwise Dart itself kills the cloud turn.

## Verification

Python (`python_tests/`): Hermes venv + `ARES_HERMES_SOURCE` (de9a source) → **59/59 OK, 0 skipped**
(`build/mobile-full-evidence/python-all-venv.log`); bare stdlib `python3.14` → 59 run, 13 skipped (deps/NDK
absent ≠ pass). RED→GREEN: `test_mobile_full_runtime` (RED: import error, then 3 fail + 1 error vs old
runtime_service; GREEN 15 → 18 with self-check; lock test RED `None != '0.125.0'`), wire driver on the real
de9a stack (RED `KeyError: config_model`; GREEN 7/7: full-tool profile turn through `providers.ares-local`
with no `OPENAI_*` env; Hermes records named endpoints as provider `custom`), launcher 5/5 (incl. reproducible
NDK build), archive builder 2/2.

Kotlin JVM `:local-runtime-android:testDebugUnitTest` → **22/22** (RED per XML: 8 assertion failures against
compiling skeletons, saved in `kotlin-red-xml/`; GREEN: 7 policy + 2 notification/manifest + 13 existing).
Remote-only `ARES_LOCAL_RUNTIME=false :app:testDebugUnitTest` → **115/115**.

APK `build/apk-candidate/ares-mobile-full-localdebug.apk` (ignored, not committed): **180935316** bytes,
SHA-256 **`fe07780859ba1351b2dcc6c2bd24b87a8a14589de2c4fd18eebedee79b52d472`** (built from this commit's
sources before this document was written — the only difference is this doc; installed `base.apk` hash matches); 5005/`5.0.5-local-debug`, arm64-v8a only, debug cert
`2e1c9444…`, apksigner OK, `zipalign -c -P 16` OK, 20 `lib/` ELFs 0 below 16 KB, `extractNativeLibs=true`,
FGS specialUse in merged manifest, runtime archive Stored = lock, 0 GGUF, provider SDKs present in
`requirements-common.imy`.

Emulator `emulator-5580` (shared AVD, API 35). Another session's MedScript was top-resumed and idle for
~15 min; following the earlier precedent I launched only Ares's own component with `am start`; every tap/key
went through a top-resumed guard (`build/gin.sh`). Evidence: `build/mobile-full-evidence/` (ignored).

1. Launcher executes from `nativeLibraryDir` under W^X (before runtime start it reaches CPython init and
   reports missing `PYTHONHOME`, as expected).
2. Runtime start: python home extracted, `bin/python3` links, config migrated from the on-device V1 profile
   (`device-config-after-first-start.yaml`, key redacted).
3. **In-runtime subprocess**: parent pid = `:local_hermes` pid → `rc 0`, `3.14.8`, `sys.platform=android`,
   `executable=…/lib/arm64/libhermes_python.so`, OpenSSL 3.5.9, SQLite 3.53.4 (`device-python-cli-selftest.json`);
   repeated after a cold restart from the new pid.
4. **Local Qwen chat**: with tools enabled Hermes refuses (see gate below); with the user-level
   `platform_toolsets.cli: []` (preserved by the merge) the real JNI model answered `PINEAPPLE` via
   `providers.ares-local` (`tool_turns=0`, 29.3 s) — `e08-qwen-zero-tool.*`.
5. **Network/cloud path**: user config switched to an OpenAI-compatible host stub at `http://10.0.2.2:18765/v1`
   with tools on; the runtime's requests reached the host (bearer OK, streamed, 18 tools offered) and the reply
   `CLOUD-STUB-OK from host 10.0.2.2` rendered (`stub-requests.jsonl`, `e10-cloud-reply.*`). No real cloud key.
6. **Cold restart merge**: user comment, `model.provider: host-stub` and its provider preserved; only
   `providers.ares-local` changed (port 44499 → 46421) (`cfg-before/after-restart.txt`).
7. Background with no registered work: Dart's existing stop ran; return re-started and restored the transcript.
8. Device config restored to `ares-local` default (tools enabled); Ares force-stopped; 0 `FATAL EXCEPTION`.

## Gates and limits (not done here)

- **Local Qwen + tools (blocking, workers A/C):** the fork relaxes the 64K minimum context only when the agent
  has **zero tools** (`hermes_platform.mobile_runtime.minimum_context_length_for_runtime`), and toolsets are
  global per platform (`platform_toolsets.cli`). With "everything" enabled, every local-model turn fails
  ("2,048 tokens … below the minimum 64,000"). A per-session/per-provider zero-tool rule for `ares-local` is
  needed in the fork (or Dart must switch toolsets per chat). The runtime does not fake a larger context.
- **FGS not proven on device:** nothing calls `setBackgroundWork` until Dart is wired; the service is not
  exported, so adb cannot start it without root. Covered by JVM/Robolectric tests and the merged manifest only.
  Model-only unload with Hermes alive is covered by Python unit tests, not observed on device.
- **Provider network/auth flows not exercised:** the native packaging/import gap is closed. Vertex
  (`google-auth`) and Azure identity (`azure-identity`/`msal`) are bundled and their Hermes adapters
  import on-device; a generated service-account key signs a Google JWT locally. No real provider key,
  OAuth exchange, token refresh, or billable cloud request was attempted. Other core deps still excluded
  as in V1 (Pillow, pillow-heif, resvg, firecrawl-anydoc, browser-harness, watchfiles, httptools).
- **MCP native dependency only:** `rpds-py` imports and executes on-device. This pass does not bundle or
  claim the complete MCP extra, its server integrations, or live MCP sessions.
- Terminal/shell tool behaviour, PTY, `turn_isolation` and Hermes's own subprocess guards are fork-side
  (worker A) consumers of `HERMES_MOBILE_PYTHON`/`HERMES_MOBILE_SHELL`; not exercised end-to-end here.
- Python home extraction adds a one-time ~45 MB copy per APK build (first start after install).
- Emulator only; no physical-phone, thermal, LMK or Play-policy validation of the specialUse FGS.

## Reproduce

```sh
env -u PYTHONPATH python3 ~/.hermes/cache/scratch/ares-flutter-slots.py -- flutter pub get --offline --enforce-lockfile
# cache = locked wheels + llama JNI + archive (e.g. from runtime_archive above) under build/runtime-cache
JAVA_HOME=…/jdk-25.0.3+9/Contents/Home GRADLE_USER_HOME=/Volumes/Storage/Hermes/gradle-home \
ARES_LOCAL_RUNTIME=true ARES_LOCAL_RUNTIME_CACHE=$PWD/build/runtime-cache \
env -u PYTHONPATH python3 ~/.hermes/cache/scratch/ares-flutter-slots.py -- \
  flutter build apk --debug --no-pub --target-platform android-arm64 --dart-define=ARES_LOCAL_RUNTIME=true
```

A fresh worktree has no `android/gradlew` until a Flutter build (or `flutter build apk --config-only`) runs.
The preparer needs Android NDK 28.2 for the launcher.

## Native crypto / MCP addendum — 2026-12-05

Branch `feat/mobile-native-crypto` (base `d6e96a2dabac00370753a278be9dd8972f674b60`) closes the
Vertex/Azure native dependency gap and supplies MCP's native `rpds-py`. Binary wheels remain in the
ignored artifact cache (`build/local-runtime/wheels`, staged into `build/local-runtime/staged/wheels`);
they are **not committed to Git**. `runtime-artifacts.lock.json` and the 84-wheel requirements lock pin
all six native artifacts and the provider closures.

| New wheel | Bytes | SHA-256 |
|---|---:|---|
| `cffi-2.1.1-cp314-cp314-android_24_arm64_v8a.whl` | 209433 | `b3b439632759c1ed699871964cdd24ce0f1ee3c07e7c55bddfff7dc6cb3ca783` |
| `cryptography-50.0.2-cp314-abi3-android_24_arm64_v8a.whl` | 4841177 | `89034a193409c156be9f6d03b0f25aa13debcca68ce5dcbfc359f8b287882ce9` |
| `rpds_py-2026.9.1-cp314-cp314-android_24_arm64_v8a.whl` | 391817 | `6c03fd34a48cf0b0f378a748f76041d0a41b79fdcd685da0ec182e9dd31cc39f` |

`tools/local_runtime/android_wheels.py` builds them from the fork-pinned sdists using the existing
isolated official Rust 1.99.1 toolchain and NDK 28.2. OpenSSL 3.5.9 source SHA-256 is
`603f5602e2eef00d77fbd429d34dcd5822bb301757a1bc9cdb24c670f1eb859a`; libffi 3.5.2 is
`f3a3082a23b37c293a4fcd1053147b371f2ff91fa7ea1b2a52e335676bac82dc`. Both are linked statically.
The three new extensions are AArch64 with four `PT_LOAD` segments at `0x4000`; cffi/rpds need
`libpython3.14.so`, cryptography's abi3 extension needs `libpython3.so`, and none needs a renamed
Chaquopy OpenSSL library. Wheel RECORD and licence audits pass. The final APK's nested Chaquopy
archives contain the same native libraries; all **91/91** packaged `.so` files pass the 16 KB audit,
and `zipalign -c -P 16 -v 4` succeeds.

Validation:

- `pip download --require-hashes --only-binary=:all: --platform android_24_arm64_v8a` resolves all
  **84** locked wheels, including the Google/Azure closures.
- Python: **36 run, 0 failed, 0 skipped** (`build/local-runtime/evidence/python-native-crypto-tests-venv.log`).
- Kotlin `:local-runtime-android:testDebugUnitTest`: **52 run, 0 failures/errors/skips**.
- Final experimental APK: `build/app/outputs/flutter-apk/app-debug.apk`, **188858321 bytes**, SHA-256
  **`509f9f6416c3985661ea882c432ff026791951a07e72a8eff4551c59bb976003`**. The installed
  `com.hermesagent.ares.localdebug` `base.apk` reports the identical digest on emulator-5580.
- After an explicit cold start of only that package, its child CPython 3.14.8 self-check returned
  `ok=true`, `returncode=0`, `parent_pid=17793`, `elapsed_ms=1185`. It executed cffi allocation,
  RSA PKCS#8 generation/load/sign/verify, Fernet encryption/decryption, Google service-account JWT
  signing, Azure `ClientSecretCredential` construction with a dummy non-credential, rpds
  `HashTrieMap.insert`, `agent.vertex_adapter._ensure_google_auth()`, and
  `agent.azure_identity_adapter.has_azure_identity_installed()` / `_install_failure(allow_install=False)`.
  Evidence: `build/local-runtime/evidence/device-python-cli-selftest-final.json`. Network requests: **0**.

These are emulator import/operation proofs, not physical-device results, live cloud authentication,
complete MCP-extra packaging, or a claim that the other excluded desktop/document native dependencies
are available.
