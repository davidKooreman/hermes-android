# Android On-Device Hermes — Phase A Feasibility Report (A1–A4)

- **Date:** 2026-12-04
- **Branch:** `spike/android-local-hermes-feasibility`
- **Ares base SHA:** `512ccbd326f4870ac916c5778250efd67eea7a24` (`pubspec.yaml`: `5.0.5+5005`)
- **Scope:** Phase A embedded CPython feasibility (`A1`–`A4`) only. Native `llama.cpp` inference (`A5`), combined offline inference (`A6`), and Ares onboarding/Settings UI (`Phase B`–`H`) were **not attempted** in this spike.
- **Test target:** Android Emulator `emulator-5580` (`sdk_gphone64_arm64`, `arm64-v8a`, Android 15 / API 35, kernel `6.6.30-android15-8`). **No physical Android phone was attached; this report makes zero physical-device latency, throughput, memory, or thermal claims.**
- **Probe application identity:** Standalone proof project [`tools/local_runtime/probe-android`](../../tools/local_runtime/probe-android) with unique `applicationId = "com.hermesagent.ares.localprobe"`. Ares's existing `android/` build, remote-only ABIs, Play/Automotive lanes, and `com.hermesagent.hermes_android` package were left completely untouched.

---

## 1. Executive Gate Verdict

| Gate | Status | Summary |
|---|---|---|
| **A1** Exact sources, dependency closure & licence audit | **PASS (with GPLv2 core dep flag)** | Verified live Chaquopy `17.2.0`, Hermes `v0.23.6` (`a6d60eda2aa6d0bf59189a79647ca8e35600a141`) and `main` (`66f987f4137fd0ebab35ffc42fa26773601956d1`). Audited all 72 Android-relevant core packages. **Flagged `pillow-heif 1.8.1` binary wheels as GPLv2 (`libx265`) + LGPLv3 (`libheif`, `libde265`)** despite BSD-3-Clause PyPI wrapper metadata. |
| **A2** Embedded CPython 3.14 + AGP 9.5.3 + full Hermes closure | **BLOCKED (missing Android native wheels)** | Chaquopy `17.2.0` + AGP `9.5.3` + Gradle `9.9.2` + Kotlin `2.4.21` + CPython `3.14.8` builds cleanly on `arm64-v8a` API 24+ (all Chaquopy/CPython `.so`s are 16 KB aligned). **However**, full Hermes `v0.23.6` Android core resolution **fails (`exit 1`)** in both `pip` and real Chaquopy Gradle `installDebugPythonRequirements` because **10 required native packages lack `android_24_arm64_v8a` `cp314` wheels** on PyPI and `https://chaquo.com/pypi-13.1` (hard blockers: `pydantic-core==2.50.1`, `jiter==0.17.0` for `openai`, `cryptography==50.0.2` + `cffi==2.1.1`, `psutil` VCS C-extension pin, `firecrawl-anydoc`, `httptools`, `watchfiles`, `Pillow==13.0.0`, `pillow-heif`, `browser-harness`). **Python 3.13 alternate also fails (`exit 1`)** — Hermes gates all 47 core deps behind `python_version >= '3.14'`, and even with markers stripped `pydantic-core` and `jiter` have zero Android wheels for any Python version. |
| **A3** On-device Android ARM64 imports, persistence & TLS | **PARTIAL — CORE BLOCKED** | On `emulator-5580` (`6/6` probe instrumentation tests exit 0): CPython `3.14.8`, `sys_platform == "android"`, `aarch64`, SQLite `3.53.4` + **FTS5**, unmodified Hermes `persistence_assembly` / `SQLiteStore` durable session write/reopen (`state.db`), unmodified Hermes `agent.ssl_verify.install_truststore()` + trusted HTTPS + untrusted cert rejection + `secrets.token_bytes(32)`, and PEP 738 wheels (`aiohttp==3.14.5`, `markupsafe==3.0.4`, `charset-normalizer==3.5.3`) **all work**. Unmodified `run_agent.AIAgent` (`ModuleNotFoundError: psutil` -> then `openai`/`jiter`/`pydantic`), `hermes_cli.web_server.app`, and `hermes_cli.web_routers.local_models.router` **fail on-device** due to the A2 wheel gap. Additionally, PyPI's `resvg-py==0.5.0` `android_24_arm64_v8a` wheel **crashes on `dlopen` (`PyBool_Type`) and fails 16 KB alignment (`0x1000`)**. |
| **A4** Real Hermes dashboard lifespan, auth & JSON-RPC session | **BLOCKED (transport substrate verified separately)** | Real `hermes_cli.web_server.app` cannot import or start lifespan without `fastapi` + Pydantic v2 (`pydantic-core`), and `run_agent.AIAgent` cannot execute turns without `psutil`, `openai` (`jiter`), and `pydantic`. A separate-process (`:local_hermes_probe`) `uvicorn==0.54.0` + `starlette==1.9.0` probe **passed on-device** (ephemeral `127.0.0.1` bind, `401`/`401`/`200` 32-byte bearer auth, `244 ms` cooperative shutdown), validating the Android process/socket/auth substrate **only** — **not** a Hermes dashboard or agent session pass. |
| **A5 / A6** Native `llama.cpp` inference & integrated offline Hermes | **NOT ATTEMPTED** | Out of scope for this worker; owned separately by parent investigation. |

**Recommendation:** **Do not enable or build Ares Phase B–E on-device Hermes UI yet.** The Chaquopy 17.2.0 / CPython 3.14.8 / AGP 9.5.3 / SQLite FTS5 / TLS / separate-process `uvicorn` foundation is **proven viable**, but shipping real upstream Hermes on Android ARM64 requires first closing a concrete, bounded set of **upstream wheel & portability prerequisites** (Section 9).

---

## 2. Verified Source & Toolchain Provenance

All external artifacts were fetched and hashed directly during execution on 2026-12-04. No placeholder hashes or unverified assumptions remain.

| Component | Version / Ref | Exact Commit / Artifact Hash (SHA-256) | Source URL | Licence |
|---|---|---|---|---|
| **Ares** | `5.0.5+5005` | Git base: `512ccbd326f4870ac916c5778250efd67eea7a24` | `https://github.com/rusty4444/ares` | MIT |
| **Hermes Agent (latest stable)** | `v0.23.6` (2026-12-02) | Tag object: `da946250c0b2007b2a0b04efe51815849fa63ed3`<br>Peeled commit: `a6d60eda2aa6d0bf59189a79647ca8e35600a141`<br>Tarball (`94 MB`, `98,642,324 B`): `bf8032249be5d5e64bbed77aef555dbc67da90ee3897388047a030feec44a0c7` | `https://codeload.github.com/NousResearch/hermes-agent/tar.gz/a6d60eda2aa6d0bf59189a79647ca8e35600a141` | MIT |
| **Hermes Agent (`main` observed)** | `main` (2026-12-04) | Commit: `66f987f4137fd0ebab35ffc42fa26773601956d1` (1,671 commits ahead of `v0.23.6`; `pyproject.toml` core dependencies identical to `v0.23.6`, only dev tool `ty` bumped `0.0.89 -> 1.1.0`) | `https://github.com/NousResearch/hermes-agent` | MIT |
| **Chaquopy Gradle Plugin** | `17.2.0` (2026-10-26) | `gradle-17.2.0.jar`: `c2a057a7aaa8946400f75f9d3c7400ec92b9833c7101605c47c25af02799ed16` | `https://repo1.maven.org/maven2/com/chaquo/python/gradle/17.2.0/gradle-17.2.0.jar` | MIT ([`chaquopy-MIT.txt`](../../third_party/licenses/chaquopy-MIT.txt)) |
| **Chaquopy Wheel Index** | `pypi-13.1` (hardcoded in `chaquopy/pip_install.py`) | 133 packages indexed; **0 `cp314` compiled wheels** (newest compiled wheels are `cp313`) | `https://chaquo.com/pypi-13.1/` | Per-package |
| **Embedded CPython (via Chaquopy 17.2.0)** | `3.14.8` (Clang 18.0.4 Android NDK) | Runtime verified on-device (`libpython3.14.so`, `libpython3.so`, SQLite `3.53.4` with `ENABLE_FTS5`) | Bundled via Chaquopy Maven artifacts | PSF-2.0 |
| **Android Build Toolchain** | AGP `9.5.3`, Gradle `9.9.2`, Kotlin `2.4.21`, JDK `21.0.13`, `compileSdk 36`, `minSdk 24`, NDK `28.2.13676358` | Matched Ares's [`android/settings.gradle.kts`](../../android/settings.gradle.kts) and `gradle-wrapper.properties` | Existing local toolchain | Apache-2.0 |
| **Lock files committed** | `hermes.lock.json` & `requirements-probe-android-314.lock` | Real verified SHA-256 hashes for tarball + 50 resolving Android 3.14 wheels | [`android/local-runtime/hermes.lock.json`](../../android/local-runtime/hermes.lock.json), [`android/local-runtime/requirements-probe-android-314.lock`](../../android/local-runtime/requirements-probe-android-314.lock) | MIT / Per-wheel |

### Chaquopy 17.2.0 Verified Live Support Matrix

Verified directly from `https://chaquo.com/chaquopy/doc/current/versions.html`, `changelog.html`, and `chaquopy/pip_install.py` inside `gradle-17.2.0.jar`:

- **Chaquopy 17.2.0:** Python `3.10`–`3.15` (`3.14.8` runtime), AGP `7.3`–`9.5` (matches Ares's AGP `9.5.3`), minimum Android API `24` (matches Ares's phone `minSdk = 24`).
- **PEP 738 / 16 KB / SQLite FTS5:** Chaquopy `17.0.0`+ enables 16 KB page support and `--only-binary :all:` (disallowing sdist builds from PyPI/indexes); `17.1.0`+ ships `libpython3.so` for `abi3` wheels and compiles SQLite with `ENABLE_FTS5`.
- **Chaquopy's own caveat in `17.0.0` changelog:** *"Python version 3.14 is now supported. However, it currently has very few Android wheels available. (#1350)"*

---

## 3. Hermes `v0.23.6` Android Dependency Closure Audit

Hermes `v0.23.6` `pyproject.toml` declares **47 direct dependencies** (expanding to **85 reachable core packages** in `uv.lock`, of which **72** apply to `sys_platform == 'android'`).

- **Excluded cleanly on Android by `pyproject.toml` markers (11 direct deps):** `ruamel.yaml.clib`, `tzdata` (win32), `psutil==7.2.2` (`!= android`), `pywinpty`, `pywin32`, `winrt-windows-*` (4 packages), `concurrent-log-handler`, and `nemo-relay`.
- **Active on `sys_platform == 'android'` & `python_version == '3.14'`:** **36 direct dependencies**.
- **Active on `sys_platform == 'android'` & `python_version == '3.13'`:** **0 direct dependencies** (every core dependency carries `; python_version >= '3.14'`).

### 3.1 Resolving vs Blocked Direct Dependencies (`android_24_arm64_v8a`)

| Direct Hermes `v0.23.6` Requirement | Python 3.14 (`cp314`) | Python 3.13 Alternate (`cp313`) | Blocking Native Component / Root Cause | Impact on Hermes Core (`A3`/`A4`) |
|---|---|---|---|---|
| `pydantic==2.14.1` | **FAIL** | **FAIL** | `pydantic-core==2.50.1` (Rust/PyO3): 0 Android wheels on PyPI or Chaquopy | **Hard blocker** — required by `fastapi`, `openai`, `local_models.py`, 35+ top-level imports |
| `openai==2.54.0` | **FAIL** | **FAIL** | `jiter<1,>=0.10.0` (Rust/PyO3) + `pydantic-core`: 0 Android wheels on PyPI or Chaquopy | **Hard blocker** — required by `run_agent.AIAgent` for all OpenAI-compatible inference (cloud & local `llama.cpp`) |
| `fastapi>=0.104.0,<1` | **BROKEN BACKTRACK** | **BROKEN BACKTRACK** | Alone, pip backtracks to `fastapi==0.125.0` + **Pydantic v1 (`1.10.27`)** + **`starlette==0.50.0` (CVE-2026-48710)**; incompatible with `pydantic==2.14.1` and Hermes's Pydantic v2 usage | **Hard blocker** — required by `hermes_cli/web_server.py` and all `web_routers/*` |
| `psutil @ git+...@380bd2b5...` | **FAIL (source VCS)** | **FAIL (source VCS)** | C extension pinned to Git commit for Android `#2891` fix; no prebuilt wheel; Chaquopy uses `--only-binary :all:` (Chaquopy's `psutil==7.1.3` is `cp313`-only and predates `#2891`) | **Hard blocker** — eagerly imported by `run_agent.py` via `terminal_backends/file_sync.py:27`, `local_runtime/processes.py`, `recovery.py` |
| `cryptography==50.0.2` & `PyJWT[crypto]==2.15.1` | **FAIL** | **FAIL** (`50.0.2`) | Rust + OpenSSL + `cffi==2.1.1`: 0 Android wheels on PyPI; Chaquopy only has `cryptography==42.0.8` (`cp313`-only), 8 major versions behind with known CVEs (`CVE-2026-69247`, `CVE-2026-39892`, `CVE-2026-34073`) | **Blocker** for exact security pin; plain `PyJWT==2.15.1` without `[crypto]` resolves pure-Python |
| `firecrawl-anydoc==0.2.4` | **FAIL** | **FAIL** | Native `_anydoc.abi3.so`: 0 Android wheels on PyPI or Chaquopy | Core dep for document extraction (`read_file` PDF/Office); lazy-imported at runtime |
| `httptools>=0.6.3,<0.9` | **FAIL** | **FAIL** | C `llhttp` extension (`0.8.0`): 0 Android wheels on PyPI or Chaquopy | Declared core dep; `uvicorn` falls back cleanly to pure-Python `h11` |
| `watchfiles>=0.20,<2` | **FAIL** | **FAIL** | Rust `notify` extension (`1.3.0`): 0 Android wheels on PyPI or Chaquopy | Declared core dep; dev reload only (unneeded in mobile runtime) |
| `Pillow==13.0.0` | **FAIL** | **FAIL** (`13.0.0`) | C image codecs: 0 Android wheels on PyPI; Chaquopy only has `pillow==11.0.0` (`cp313`-only) | Vision image resize recovery |
| `browser-harness==0.1.13` | **FAIL** | **FAIL** | Hard-pins `pillow==12.3.0` (0 Android wheels) | Desktop browser tool (unsupported on phone V1) |
| `pillow-heif>=1.4.0,<2` | **FAIL (+ GPLv2 FLAG)** | **FAIL (+ GPLv2 FLAG)** | C/C++ `libheif`/`libde265`/`libx265`: 0 Android wheels **AND binary wheels are GPLv2 + LGPLv3** | HEIC/AVIF vision decode; **must not be bundled without GPLv2 clearance** |
| `resvg-py==0.5.0` | **RESOLVES, FAILS ON-DEVICE** | **RESOLVES, FAILS ON-DEVICE** | Publishes `resvg_py-0.5.0-cp310-abi3-android_24_arm64_v8a.whl`, **but `resvg_py.abi3.so` omits `DT_NEEDED: libpython3.so` (crashes `dlopen` on `PyBool_Type`) AND uses `0x1000` alignment (fails Android 15+ 16 KB page size)** | SVG icon generation (`scripts/generate_icons.py`); not needed at phone runtime |
| **25 other direct core deps** (`aiohttp==3.14.5`, `jinja2`/`MarkupSafe==3.0.4`, `requests`/`charset-normalizer`, `uvicorn`, `starlette`, `httpx[socks]`, `websockets`, `ruamel.yaml`, `truststore`, `certifi`, `PyJWT` (no `[crypto]`), `rich`, `prompt_toolkit`, `croniter`, `snowballstemmer`, `packaging`, `Markdown`, `python-dotenv`, `fire`, `tomli-w`, `urllib3`, `qrcode`, `pathspec`, `python-multipart`, `ptyprocess`) | **PASS (50 wheels locked)** | **PASS** | `aiohttp`, `MarkupSafe`, and `charset-normalizer` ship valid PEP 738 `cp314-cp314-android_24_arm64_v8a` wheels with `0x4000` (16 KB) ELF alignment; remaining 47 wheels are pure-Python (`py3-none-any` / `py2.py3-none-any`) | Verified loaded and working on `emulator-5580` |

---

## 4. Dependency Licence Audit & Copyleft Flags

Full machine-generated audit across all 72 Android-relevant packages in Hermes `v0.23.6` `uv.lock`: `build/local-runtime/evidence/hermes-v0.23.6-core-licences.json`.

### 4.1 Mandatory Copyleft Flags (Action Required Before Adoption)

1. **`pillow-heif==1.8.1` — HARD FLAG (`GPL-2.0-only` + `LGPL-3.0-only` binary wheels):**
   - PyPI top-level metadata lists `BSD-3-Clause` (for the Python wrapper only).
   - Direct inspection of `pillow_heif-1.8.1.dist-info/licenses/LICENSES_bundled.txt` inside the official PyPI wheel explicitly states:
     > `License for "pillow-heif" binary wheels: GPLv2, due to base library licenses.`
     > Bundles `libx265` (GPLv2), `libheif` (LGPLv3), and `libde265` (LGPLv3).
   - **Rule compliance:** Do **not** adopt `pillow-heif` into Ares's Android core runtime without explicit user approval (or exclude it on Android / use Android platform `ImageDecoder` if HEIF decoding is ever needed).
2. **Weak copyleft (`MPL-2.0`) packages in Hermes core closure (notice & source-availability tracking required):**
   - `certifi==2026.10.19` (`MPL-2.0`)
   - `pathspec==1.1.1` (`MPL-2.0`)
   - `tqdm==4.70.1` (`MPL-2.0 AND MIT`, transitive dep of `openai`)
   - `resvg-py==0.5.0` (Python binding `LICENSE` is MIT; statically linked Rust `resvg` crate is `MPL-2.0` — and wheel is currently broken on Android anyway).
3. **Permissive core runtime stack:** Hermes Agent (`MIT`), Chaquopy (`MIT`), CPython (`PSF-2.0`), `pydantic` / `pydantic-core` (`MIT`), `openai` (`Apache-2.0`), `jiter` (`MIT`), `fastapi` (`MIT`), `uvicorn` (`BSD-3-Clause`), `starlette` (`BSD-3-Clause`), `aiohttp` (`Apache-2.0 AND MIT`), `cryptography` (`Apache-2.0 OR BSD-3-Clause`), `psutil` (`BSD-3-Clause`), `httpx` (`BSD-3-Clause`), `requests` (`Apache-2.0`), `truststore` (`MIT`), `ruamel.yaml` (`MIT`), `websockets` (`BSD-3-Clause`), `Pillow` (`MIT-CMU`), `firecrawl-anydoc` (`MIT`), `httptools` (`MIT`), `watchfiles` (`MIT`).

No other GPL or AGPL packages were found in the 72-package Hermes `v0.23.6` Android core closure.

---

## 5. Actual Commands, Return Codes & Evidence Paths

All evidence files live under `/Volumes/Storage/Hermes/workspace/ares-local-hermes-feasibility/build/local-runtime/evidence/` (gitignored).

| # | Command / Experiment | Exit Code | Outcome | Evidence Path |
|---|---|---|---|---|
| 1 | `env -u PYTHONPATH /opt/homebrew/bin/python3.14 -m unittest python_tests.test_local_runtime_probe_lock -v` (RED before `probe_lock.py`, then GREEN) | RED: `1`<br>GREEN: `0` | 7/7 lock/wheel-tag/licence/staging tests pass | [`python_tests/test_local_runtime_probe_lock.py`](../../python_tests/test_local_runtime_probe_lock.py) |
| 2 | `env -u PYTHONPATH /opt/homebrew/bin/python3.14 -m tools.local_runtime.probe_lock validate-lock --hermes-lock android/local-runtime/hermes.lock.json --requirements-lock android/local-runtime/requirements-probe-android-314.lock` | `0` | Validated immutable Hermes `v0.23.6` SHA-256 lock + 50 SHA-256 wheel pins | [`android/local-runtime/hermes.lock.json`](../../android/local-runtime/hermes.lock.json) |
| 3 | `env -u PYTHONPATH /opt/homebrew/bin/python3.14 -m tools.local_runtime.probe_lock stage-hermes --archive build/local-runtime/scratch/hermes-a6d60eda2aa6d0bf59189a79647ca8e35600a141.tar.gz --hermes-lock android/local-runtime/hermes.lock.json --output build/local-runtime/hermes-v0.23.6-py` | `0` | Verified tarball SHA-256 & safely staged `3,353` runtime Python/data files (`60 MB`; full tarball had `29,702` members) | `build/local-runtime/evidence/hermes-a6d60eda2aa6d0bf59189a79647ca8e35600a141.tar.gz.sha256` |
| 4 | Per-package + combined `pip install --dry-run --only-binary :all: --platform android_24_arm64_v8a --extra-index-url https://chaquo.com/pypi-13.1` for Python `3.14` and `3.13` across all 36 active Hermes deps | Combined `3.14`: `1`<br>Combined `3.13`: `1` | Proved exact 10 blocked native packages on both `3.14` and `3.13` | `build/local-runtime/evidence/pip-combined-3.14.log`, `pip-combined-3.13.log`, `pip-per-package-audit.json` |
| 5 | Real Chaquopy 17.2.0 Gradle build (`-PprobeMode=hermes-full-314`): `gradle -p tools/local_runtime/probe-android :app:generateDebugPythonRequirements -PprobeMode=hermes-full-314 --no-daemon` | `1` | `:app:installDebugPythonRequirements FAILED` (`No matching distribution found for firecrawl-anydoc==0.2.4`; pip exits on first missing wheel) | `build/local-runtime/evidence/gradle-hermes-full-314.log` |
| 6 | Real Chaquopy 17.2.0 Gradle build alternate (`-PprobeMode=hermes-full-313`): `gradle -p tools/local_runtime/probe-android :app:generateDebugPythonRequirements -PprobeMode=hermes-full-313 --no-daemon` | `1` | `:app:installDebugPythonRequirements FAILED` (same wheel gap on Python 3.13) | `build/local-runtime/evidence/gradle-hermes-full-313.log` |
| 7 | Real Chaquopy 17.2.0 + AGP 9.5.3 + CPython 3.14.8 APK build & instrumentation suite on `emulator-5580`: `ANDROID_SERIAL=emulator-5580 gradle -p tools/local_runtime/probe-android :app:assembleDebug :app:connectedDebugAndroidTest -PprobeMode=probe-314 --no-daemon` | `0` | **6/6 instrumentation tests passed** (`0` failures, `0` errors, `4.567s`) on `emulator-5580` (`arm64-v8a`, API 35) | `build/local-runtime/evidence/gradle-probe-314-connected.log`, `build/local-runtime/evidence/androidTest-results/TEST-MedScriptAudit35(AVD) - 15.xml`, `build/local-runtime/evidence/emulator-5580-probe-logcat.txt` |
| 8 | APK 16 KB ELF LOAD alignment audit (`llvm-readelf -lW`) on built `app-debug.apk` (`70,834,173 B`, SHA-256 `8fedd6fb0f01f33eb7c6c44ea39a7f99e8ae64749dbcc5f50482f4ec9911d04f`) | `0` | All 19 APK `.so`s + 48 CPython stdlib `.so`s + `aiohttp`/`markupsafe`/`charset-normalizer` `.so`s are `0x4000` (16 KB OK). `resvg_py.abi3.so` is `0x1000` (`16KB_OK=False`) and lacks `DT_NEEDED: libpython3.so`. | `build/local-runtime/evidence/apk-elf-16kb-audit.txt`, `build/local-runtime/evidence/probe-apk.sha256` |

---

## 6. On-Device Execution Inventory (`emulator-5580`, `arm64-v8a`, API 35)

### 6.1 Imported & Verified Working On-Device

- **Interpreter & SQLite (`pythonReportsAndroid314AndSqliteFts5`):**
  - CPython `3.14.8` (Clang 18.0.4 Android NDK), `sys.platform == "android"`, `platform.machine() == "aarch64"`, `platform.release() == "15"`.
  - SQLite `3.53.4` with `ENABLE_FTS5` compiled and verified via `CREATE VIRTUAL TABLE ... USING fts5` + `MATCH`.
- **Unmodified Hermes `v0.23.6` SQLite Persistence (`hermesPersistenceAssemblyWorksOnAndroid`):**
  - `persistence_assembly.open_persistence(profile_scope(home=...))` created `/data/data/com.hermesagent.ares.localprobe/files/local-hermes-probe-home/state.db` (`344,064 B`), wrote a session and 2 messages, closed all stores, reopened cold, and read both messages back verbatim. (Required explicit repository module registration when loaded from Chaquopy's zip importer — see Section 7.2.)
- **Unmodified Hermes `v0.23.6` TLS & Secure Randomness (`tlsAndSecureRandomWorkOnAndroid`):**
  - `agent.ssl_verify.install_truststore()` imported and returned `true`.
  - Default `urllib.request` HTTPS (`https://pypi.org/simple/certifi/`) returned `200`, `httpx` + `certifi` returned `200`, untrusted certificate context raised `SSLCertVerificationError`, and `secrets.token_bytes(32)` produced 32 non-zero random bytes.
- **Native & Pure Wheels (`resolvingHermesNativeWheelsLoadOnArm64`):**
  - Native `android_24_arm64_v8a` `cp314` wheels: `aiohttp==3.14.5`, `MarkupSafe==3.0.4` (`_speedups` active), `charset-normalizer==3.5.3` (all 16 KB aligned).
  - Pure-Python wheels: `uvicorn==0.54.0`, `starlette==1.9.0`, `httpx==0.28.1`, `requests==2.34.2`, `websockets==15.0.1`, `jinja2==3.1.6`, `ruamel.yaml==0.18.16`, `rich==14.3.4`, `prompt_toolkit==3.0.53`, `croniter==6.2.4`, `snowballstemmer==3.1.1`, `packaging==26.3`, `markdown==3.11.2`, `PyJWT==2.15.1`, `truststore==0.10.5`, `certifi==2026.10.19`, `python-multipart==0.0.32`, `ptyprocess==0.7.0`.
- **Separate-Process Loopback Transport Substrate (`separateProcessUvicornLoopbackAuthAndCleanStop`):**
  - Private non-exported service `:local_hermes_probe` ran in separate PID (`worker_pid=6057` vs `main_pid=6000`), bound OS-assigned `127.0.0.1:33915` with zero probe-rebind race, returned `401` (no header), `401` (wrong bearer), `200` (valid 32-byte bearer token), and stopped cooperatively in `244 ms` without terminating the caller process. *(Substrate proof only; not Hermes dashboard A4.)*

### 6.2 Blocked On-Device (Honest Failure Tracebacks Captured)

- **`run_agent.AIAgent`:** Failed on-device with `ModuleNotFoundError: No module named 'psutil'` at `terminal_backends/file_sync.py:27` (eagerly imported from `run_agent.py:105 -> terminal_backends/lifecycle.py -> backends.py -> modal.py -> file_sync.py`). Even past `psutil`, `AIAgent` hard-requires `openai` (`jiter`) and `pydantic` (`pydantic-core`).
- **`hermes_cli.web_server.app`:** Failed on-device with `ModuleNotFoundError: No module named 'fastapi'` at `hermes_cli/pty_session.py:17` (`fastapi` blocked because Pydantic v2 requires `pydantic-core`).
- **`hermes_cli.web_routers.local_models.router`:** Failed on-device with `ModuleNotFoundError: No module named 'fastapi'` at `hermes_cli/web_routers/local_models.py:27` (line 28 also imports `pydantic.BaseModel`).
- **`resvg_py==0.5.0`:** Official PyPI `android_24_arm64_v8a` wheel failed `dlopen` on-device with `ImportError: dlopen failed: cannot locate symbol "PyBool_Type"` (omits `DT_NEEDED: libpython3.so`) and failed 16 KB alignment (`0x1000`).

### 6.3 Not Attempted

- Real `hermes_cli.web_server` `app_lifespan` / `start_server` execution and real JSON-RPC session create/stream/resume against a deterministic test inference boundary (blocked on `pydantic-core`, `jiter`, `psutil`).
- Native `llama.cpp` JNI compilation/loading (`A5`), GGUF inference, and integrated Hermes + local model (`A6`).
- Any physical Android phone testing or Ares Dart/Flutter UI changes.

---

## 7. Discovered Auth, Process-Model, and Android Packaging Pitfalls

Every pitfall below was observed directly in Hermes `v0.23.6` source and/or reproduced on `emulator-5580`:

1. **`sys.executable` on Chaquopy Android is `/system/bin/app_process64` (NOT Python):**
   - Verified on-device: `sys.executable == "/system/bin/app_process64"`, `os.path.exists == True`, `os.access(..., X_OK) == True`.
   - Any code invoking `subprocess.Popen([sys.executable, "-m", ...])` will pass Python flags to ART's Zygote launcher and fail.
   - Affected upstream sites in `v0.23.6`:
     - `tui_gateway/host_supervisor.py:157` (`[sys.executable, "-m", "tui_gateway.compute_host"]`) — gated by `dashboard.turn_isolation` (default `False` in `hermes_cli/config_defaults.py:987`, so **must remain `False` on Android**).
     - `tui_gateway/slash_worker_client.py:58` (`[sys.executable, "-P", "-m", "tui_gateway.slash_worker", ...]`) — needs an in-process Android fallback or disabled slash-worker subprocess mode.
     - `tui_gateway/methods_tools.py:460` (`[sys.executable, "-P", "-m", "hermes_cli.main", ...]`) — CLI subprocess tool runner must be disabled on Android.
     - `hermes_cli/web_server.py:707` / `web_server_gateway.py` — gateway restart/action subprocess spawning must be disabled on Android.
2. **Chaquopy zip `AssetFinder` breaks `Path(__file__).parent.rglob("*.py")` discovery:**
   - Verified on-device: `persistence/sqlite/__init__.py:33` relies on `Path(__file__).parent.rglob("*.py")` to auto-register `SQLiteStore` repositories (`sessions`, `messages`, `search`, etc.). Inside Chaquopy's zip importer (`app.imy`), `rglob` returned **0 files**, causing `AttributeError: 'SQLiteStore' object has no attribute 'sessions'`.
   - **Fix required in architecture:** Extract verified Hermes source snapshots as **real files on disk** under `Context.filesDir/local-hermes/snapshots/<commit>/source/` and prepend that directory to `sys.path` (which already matches the plan's Section 4.3 directory layout).
3. **Android API 28+ Network Security Config blocks cleartext HTTP to `127.0.0.1`:**
   - Reproduced on `emulator-5580` (`targetSdk = 36`): Java/Kotlin `HttpURLConnection` threw `java.io.IOException: Cleartext HTTP traffic to 127.0.0.1 not permitted` until a `network_security_config.xml` explicitly allowed cleartext **only** for `127.0.0.1` (`<base-config cleartextTrafficPermitted="false" />`). Native health probes / Android clients talking to loopback must keep global cleartext disabled while whitelisting `127.0.0.1` only.
4. **Loopback auth & public paths in `hermes_cli/web_server.py`:**
   - Observed upstream startup entry: `start_server(...)` -> `_start_server_runtime(host="127.0.0.1", port=..., headless=True, isolated=True, ssh_session_token=<32B token>, open_browser=False)` using `uvicorn.Server` with `lifespan=app_lifespan` (`hermes_cli/web_server_app.py:240`).
   - Session token comes from `HERMES_DASHBOARD_SESSION_TOKEN` (or `file:<path>`) via `resolve_session_token()`, validated via `X-Hermes-Session-Token` or `Authorization: Bearer <token>`, plus `host_header_middleware` (`app.state.bound_host`).
   - **Pitfall:** `hermes_cli/dashboard_auth/public_paths.py` exempts 8 `/api/*` paths (`/api/health`, `/api/status`, `/api/config/defaults`, `/api/config/schema`, `/api/model/info`, `/api/dashboard/themes`, `/api/dashboard/plugins`, `/api/cron/fire`) from loopback token auth. On multi-app Android (where any app with `INTERNET` can connect to `127.0.0.1`), review whether `/api/status` or `/api/model/info` exposes undesired metadata to peer apps and tighten/gate if required.
   - **Pitfall:** `_publish_host_rendezvous` writes the live `_SESSION_TOKEN` to a rendezvous record on disk unless suppressed/isolated in app-private `HERMES_HOME`, and `standalone_lifespan` boots `_boot_local_runtime()` (desktop `llama-server` supervisor) and `_start_desktop_cron_ticker()` unless gated by the Android adapter.
5. **In-memory download job state in `hermes_cli/web_routers/local_models.py`:**
   - Verified in `v0.23.6` lines 49–51: `_JOBS` and `_RUNNING` are **process-memory dictionaries only**. When Android kills `:local_hermes` (Doze / LMK / stop), active download jobs vanish from `/api/local-models/jobs` unless persisted to durable state alongside `pm/downloader.py` partials.
6. **Silent resolver downgrade trap with `fastapi`:**
   - Resolving `fastapi>=0.104.0,<1` without an exact `pydantic==2.14.1` pin silently downgraded `fastapi` to `0.125.0`, `pydantic` to `1.10.27` (v1), and `starlette` to `0.50.0` (vulnerable to `CVE-2026-48710`). Android lock tooling must always enforce exact pins, `--require-hashes`, and explicit wheel-tag validation (`tools/local_runtime/probe_lock.py`).

---

## 8. Upstream Pending Runtime Changes & Observations

- **Hermes `pyproject.toml` is strictly Python 3.14:** All 47 dependencies carry `; python_version >= '3.14'`. Supporting Android on Python 3.13 is not an upstream-supported configuration.
- **Hermes's existing Android work targets Termux, not embedded app runtimes:** `pm/lock.json` (`linux-arm64-bionic`) and `pm/termux_libs.py` pin rolling Termux `.deb` packages (`python_3.14.6-1_aarch64.deb`, `nodejs`, `ffmpeg`, `uv`) built for `/data/data/com.termux/files/usr`. There is no upstream PEP 738 / Chaquopy Android wheel pipeline or Android `llama.cpp` pin in `pm/lock.json`.
- **Android `psutil` pin is an unbuilt Git commit:** `pyproject.toml:139` pins `psutil @ git+https://github.com/giampaolo/psutil.git@380bd2b59c67b0e1b04bbf3a90b11744f4f96644` until upstream `psutil` cuts a release containing `#2891` and publishes PEP 738 Android wheels.
- **AGP 10.0 deprecation notice:** Both Ares and the probe app currently rely on `android.newDsl=false` and `android.builtInKotlin=false` under AGP `9.5.3`; Chaquopy `17.2.0` still calls legacy `applicationVariants` / `testVariants` APIs (warned by AGP `9.5.3` for removal in AGP `10.0`).
- **Source archive sizing:** Upstream GitHub source tarball for `v0.23.6` is `94 MB` compressed (`29,702` tar members). Pruning to the runtime packages declared in `[tool.setuptools.packages.find]` reduces this to `3,353` files (`60 MB` uncompressed; probe APK with CPython 3.14.8 + 50 wheels + staged Hermes source was `68 MB` debug).

---

## 9. Recommended Architecture & Actionable Unblock Path

The embedded CPython 3.14 + Chaquopy 17.2.0 + separate `:local_hermes` service architecture is **technically sound at the Android OS, ABI, 16 KB page-size, SQLite FTS5, TLS, and loopback transport layers**, **IF AND ONLY IF** the missing Android ARM64 `cp314` wheel closure is solved cleanly.

### Concrete Unblock Path (Required Before Re-testing A2–A4 or Starting Phase B)

1. **Build and maintain a minimal, reproducible, 16 KB-aligned Android ARM64 `cp314` wheel CI pipeline (4 core wheels only — do NOT port desktop-only extras):**
   - `pydantic-core==2.50.1` (Rust/PyO3 + `maturin` + Android NDK `aarch64-linux-android24`, `-Wl,-z,max-page-size=16384`, linked against `libpython3.14.so` / `libpython3.so`)
   - `jiter==0.17.0` (Rust/PyO3 + `maturin`, same target)
   - `psutil` at Hermes's pinned Android commit `380bd2b59c67b0e1b04bbf3a90b11744f4f96644` (C extension cross-compiled with Android NDK) — OR upstream Hermes lazy-importing `psutil` / `terminal_backends.modal` out of `run_agent.py` import path (note `psutil` is still imported by `local_runtime/processes.py` & `recovery.py`, so building the small C wheel is cleaner)
   - `cryptography==50.0.2` + `cffi==2.1.1` (only if `PyJWT[crypto]` / crypto paths are exercised on Android; verify whether Hermes core agent/dashboard imports `cryptography` at runtime first)
2. **Exclude desktop-only / GPLv2 native dependencies from the Android mobile profile (upstream or thin compatibility manifest):**
   - **Exclude `pillow-heif`** (GPLv2/LGPLv3 binary wheels + no Android wheel).
   - **Exclude `resvg-py`** (broken `dlopen` + `0x1000` 4 KB alignment; only used for icon generation scripts).
   - **Exclude `browser-harness`, `watchfiles`, `httptools`, `firecrawl-anydoc`, `Pillow`** from the initial Android V1 text-chat runtime (or make `Pillow` / `firecrawl-anydoc` optional with explicit capability reporting; `uvicorn` already runs on pure-Python `h11`).
3. **Keep Hermes source on the real filesystem (`Context.filesDir/local-hermes/snapshots/<commit>/source/`), never only inside Chaquopy's zip importer**, so `persistence/sqlite/__init__.py` `rglob` and `hermes_cli` path lookups work unmodified.
4. **Integrate Chaquopy in a dedicated optional Android library module (`android/local-runtime-android/`)** gated by the ARM64 local-runtime build flag so Ares's existing remote-only multi-ABI / Play / Automotive builds remain completely unaffected.
5. **Re-run A2–A4 in `tools/local_runtime/probe-android` on `emulator-5580` once those native wheels are built:** Prove unmodified `run_agent.AIAgent`, `hermes_cli.web_server.app` + `app_lifespan`, `local_models.router`, and real JSON-RPC session create/stream/persist/restart against a deterministic test inference server **before** authorizing Phase B–E UI work. Pydantic-core, jiter and psutil are the initial core targets; cryptography plus cffi may add two more wheels if exercised. Do not interpret “3–4 wheels” as a verified complete native closure.

## 10. Parent verification and scope update

The parent independently reran the seven lock/staging unit tests and lock validation: both returned exit 0. It parsed the stored instrumentation XML (six tests, zero failures/errors/skips), inspected the tests, confirmed that both full-dependency Gradle logs fail at `firecrawl-anydoc==0.2.4`, and checked the recorded on-device `psutil`, `fastapi` and `PyBool_Type` error markers. It rehashed the actual probe APK: SHA-256 `8fedd6fb0f01f33eb7c6c44ea39a7f99e8ae64749dbcc5f50482f4ec9911d04f`, matching the retained evidence. This is independent evidence verification, not a second instrumentation run.

**Interpretation:** six passing probe tests do not mean six successful Hermes runtime gates. One probe intentionally confirms that real Hermes imports fail, and another confirms the resvg wheel fails. A2–A4 remain blocked/partial exactly as above.

The parent also downloaded and hash-verified the pinned Qwen3 0.6B GGUF (`639446688` bytes, SHA-256 `9465e63a22add5354d9bb4b99e90117043c7124007664907259bd16d043bb031`) and official llama.cpp source (`1579b02545274244eb159d204218d8dfab37baf0`, archive SHA-256 `4dbb399c78926173db017bf6305c2293193d6701def327ecb886790ec8016862`). Artifacts and actual GGUF metadata are retained separately in `/Volumes/Storage/Hermes/workspace/ares-native-feasibility/`. The GGUF's key/value geometry implies `469762048` bytes (448 MiB) of FP16 KV cache at context 4096, excluding weights, scratch, Python, Flutter and OS. **No native model inference or JNI proof was run; A5/A6 are not passes.** The core import gate is sufficient to stop the combined-Hermes proof until its prerequisites are fixed.

Sam subsequently requested complete Classic removal with feature parity in NextGen. That authorised interface migration is running independently in `/Volumes/Storage/Hermes/workspace/ares-nextgen-only`; this blocked local-runtime spike must not prevent the interface cleanup or be mistaken for a working local-Hermes build. Any eventual local setup/settings integration is NextGen-only.

---

## 11. Addendum — Android Native Wheels & Local Hermes Fork Verification (A2–A4 Unblocked)

- **Date:** 2026-12-04
- **Ares worktree / branch:** `/Volumes/Storage/Hermes/workspace/ares-mobile-native-wheels`, branch `spike/mobile-native-wheels` (based on `12a3774c`)
- **Local Hermes fork:** `/Volumes/Storage/Hermes/workspace/hermes-ares-runtime`, branch `mobile-runtime/android-portability`
  - **Upstream base commit:** `13bed071c448c7b2d63a89cc1db1eae2005aaf35` (`NousResearch/hermes-agent` `main`, 3 commits ahead of previously observed `66f987f4...`; `[project.dependencies]` in `pyproject.toml` is identical to `v0.23.6` `a6d60eda2aa6d0bf59189a79647ca8e35600a141`).
  - **Local fork HEAD:** `d6d90ea26b12d7c08a89b250fd35d6d4559147c7` (2 small commits: `59f37706` mobile capability & subprocess seam + `d6d90ea2` fresh profile `state.db` single-process bootstrap). No remote push performed.
- **Test target:** Android Emulator `emulator-5580` (`sdk_gphone64_arm64`, `arm64-v8a`, Android 15 / API 35). **Still no physical Android phone attached; zero physical-device performance/memory/thermal claims.**

### 11.1 Updated Gate Verdict

| Gate | Previous Status | New Verified Status | Evidence Summary |
|---|---|---|---|
| **A2** Mobile-runtime Android ARM64 `cp314` wheel closure + Chaquopy 17.2.0 / AGP 9.5.3 build | **BLOCKED** | **PASS (mobile-runtime profile)** | Cross-compiled `pydantic-core==2.50.1`, `jiter==0.17.0`, and pinned `psutil==8.0.0` (`380bd2b59c67b0e1b04bbf3a90b11744f4f96644`) from official sources using Android NDK `28.2.13676358`, isolated official Rust `1.99.1` + `aarch64-linux-android` stdlib, and Chaquopy `target-3.14.8-0-arm64-v8a`. Locked all **61** mobile-runtime wheels with `--require-hashes` in [`android/local-runtime/requirements-hermes-mobile-android-314.lock`](../../android/local-runtime/requirements-hermes-mobile-android-314.lock). Chaquopy `:app:installDebugPythonRequirements` and `:app:assembleDebug` (`-PprobeMode=mobile-hermes-314`) exited `0`. All **77/77** `.so` binaries across APK + Chaquopy `.imy` archives passed 16 KB (`0x4000`) ELF alignment and AArch64/Bionic/`libpython3.14.so` linkage audits (`0` failures). Zero GPL/AGPL deps (`pillow-heif` and broken `resvg-py` explicitly excluded). |
| **A3** On-device Android ARM64 real Hermes imports, real-filesystem SQLite FTS5, TLS & wheel execution | **PARTIAL — CORE BLOCKED** | **PASS** | On `emulator-5580`: verified SHA-256 Hermes snapshot extracted onto real filesystem (`Context.filesDir/local-hermes/snapshots/d6d90ea2.../source`, 3,374 files). `persistence.sqlite` `rglob("*.py")` found **126** files natively (zero Chaquopy zip workaround). Real `run_agent.AIAgent`, `hermes_cli.web_server.app`, `hermes_cli.web_routers.local_models.router`, and `hermes_platform.mobile_runtime.mobile_runtime_profile` all imported and executed from real filesystem. `pydantic_core`, `pydantic`, `jiter`, `openai`, `psutil`, `fastapi`, `aiohttp`, `markupsafe` all verified live on ARM64. |
| **A4** Real Hermes dashboard `app_lifespan`, auth & WebSocket JSON-RPC session create/send/persist/resume | **BLOCKED** | **PASS (transport/agent integration — NOT local model generation)** | In separate `:local_hermes_probe` process (`worker_pid=7991` vs `main_pid=7947`), real `hermes_cli.web_server.app` + real `app_lifespan` bound `127.0.0.1:37011` against an ephemeral local deterministic test inference server (`127.0.0.1:36129`). Verified HTTP auth (`/api/health` `200`, unauth `/api/sessions` `401`, wrong bearer `401`, valid bearer `200`), WS auth (unauth `/api/ws` rejected `HTTP 403`, authenticated `/api/ws?token=...` -> `gateway.ready`), mobile seam (`cli.exec` cleanly returned `blocked: true` instead of invoking `app_process64`), real `session.create` -> `prompt.submit` (emitted `session.info`, `message.start`, `session.title`, `thinking.delta`, `sessions.changed`, `message.delta`, `message.complete`) -> `session.save` -> `session.close` -> fresh WS #2 `session.list` (`1` session) -> `session.resume` (`2` persisted messages restored from `state.db`, `356,352 B`), and clean cooperative stop (`296 ms`). **Explicit caveat:** backed by a deterministic OpenAI-compatible test HTTP server, **not** an on-device LLM. |
| **Optional crypto measurement** (`cryptography==50.0.2` + `cffi==2.1.1`) | Unmeasured | **NOT REQUIRED for A2–A4 core** | Empirically measured on-device after full `AIAgent` import + full dashboard lifespan + session create/prompt/persist/resume/stop: `cryptography_in_sys_modules=false` and `cffi_in_sys_modules=false` in both main and worker processes. Encrypted vault (`agent/vault_store.py`), Bitwarden secret source, and `PyJWT[crypto]` remain explicitly gated/fail-closed (no silent plaintext downgrade) until/unless `cryptography`+`cffi` wheels are built. |
| **A5 / A6** Native `llama.cpp` JNI inference & combined offline Hermes + Qwen3 | **NOT ATTEMPTED** | **NOT ATTEMPTED (STILL OPEN)** | Native `llama.cpp` Android JNI bridge (`A5`) and combined offline Hermes + local Qwen3 generation (`A6`) were not executed in this turn and remain open gates before Phase B–E UI integration. |

### 11.2 Built Native Wheels & Source Provenance

Built reproducibly via [`tools/local_runtime/android_wheels.py`](../../tools/local_runtime/android_wheels.py) (tested by [`python_tests/test_android_wheel_builder.py`](../../python_tests/test_android_wheel_builder.py)):

| Package | Version / Source Pin | Source SHA-256 | Built Wheel (`cp314-cp314-android_24_arm64_v8a`) | Built Wheel SHA-256 | Licence | ELF Audit |
|---|---|---|---|---|---|---|
| `pydantic-core` | `2.50.1` (PyPI sdist) | `e50d7b94baac6c7d09927fa5ca5800a0c7ee5015c7fcff65beb3a1931b5a6e09` | `pydantic_core-2.50.1-cp314-cp314-android_24_arm64_v8a.whl` (`2,028,791 B`) | `0603e7b0623a245732990c90fb74073ffc821efcd5ae80226ab7be82e124e4ee` | MIT | `ELF64 AArch64 DYN`, 4x `PT_LOAD 0x4000`, `DT_NEEDED: libpython3.14.so, libdl.so, libc.so` |
| `jiter` | `0.17.0` (PyPI sdist) | `03e432f226a453851079fb84cd17c6da9991eab723e28d716f14ae3d906e0c12` | `jiter-0.17.0-cp314-cp314-android_24_arm64_v8a.whl` (`310,899 B`) | `a8a4d3801682ae815b19ae02ebce2bb46548f1091dd0bc346f47f5daf69cb1aa` | MIT | `ELF64 AArch64 DYN`, 4x `PT_LOAD 0x4000`, `DT_NEEDED: libpython3.14.so, libdl.so, libc.so` |
| `psutil` | `8.0.0` (Git commit `380bd2b59c67b0e1b04bbf3a90b11744f4f96644`) | `81edb4d4fc8eed2fbaedaf776061104edf9c902722c59628b0149c0712c1ddc8` | `psutil-8.0.0-cp314-cp314-android_24_arm64_v8a.whl` (`114,595 B`) | `0a4e47e1f1933317aa4af63f857239ce1061a9fd154de59685a43ea417be2579` | BSD-3-Clause | `ELF64 AArch64 DYN`, 4x `PT_LOAD 0x4000`, `DT_NEEDED: libpython3.14.so, libdl.so, libc.so` |

**Toolchain inputs verified by SHA-256:**
- Chaquopy target: `target-3.14.8-0-arm64-v8a.zip` (`13e1b17b2bd52983e13bf830a47317109f51a00ed23ecd91e8bc7d007c3f9033`, PSF-2.0)
- Official Rust `1.99.1` macOS host compiler: `rust-1.99.1-aarch64-apple-darwin.tar.xz` (`30976378b6aaefd1861ba475905c6ba22a44c981418ce52285006af26337f98c`, MIT OR Apache-2.0) — required because Homebrew `rustc` embeds `(Homebrew)` in its version string and refuses official `rust-std` `.rlib` crates (`E0514`).
- Official Rust `1.99.1` Android ARM64 stdlib: `rust-std-1.99.1-aarch64-linux-android.tar.xz` (`7463b06bb5f734c02d3bac967538b4de4da910fb90668398bc21b10b5620e35d`, MIT OR Apache-2.0)
- Built probe APK (`mobile-hermes-314`): `tools/local_runtime/probe-android/app/build/outputs/apk/debug/app-debug.apk` (`72,255,303 B`, SHA-256 `318c17fd8d12799a3874a868a78656c1c8cc34938a31e58f01aa24e868ea1b5e`).

### 11.3 Real Device Portability Findings Closed in Local Fork

1. **Android `aapt2` mutates `.tar.gz` assets:** Packaging Hermes source as `assets/hermes-mobile-runtime.tar.gz` caused `aapt2` to automatically gunzip it into a `58 MB` `.tar` asset, breaking asset lookup and SHA-256 verification. Fix: package as `.tgz` with `androidResources { noCompress += listOf("tgz") }`.
2. **Fresh-profile `/api/sessions` returned `503` on embedded single-process Android:** Upstream `standalone_lifespan` assumes a separate desktop `gateway` daemon initializes `state.db` (`503: Session store is not initialized. Start this profile's gateway to initialize it.`). Fix: `hermes_platform.mobile_runtime.ensure_mobile_profile_store()` bootstraps missing `state.db` cleanly during `standalone_lifespan` when `is_embedded_mobile_runtime()` is True (`hermes-ares-runtime` commit `d6d90ea2`).
3. **`sys.executable` is `/system/bin/app_process64`:** Guarded `_SlashWorker`, `HostSupervisor`, and `cli.exec` via `hermes_platform.mobile_runtime.require_python_subprocess()` / `has_python_subprocess_executable()` (`hermes-ares-runtime` commit `59f37706`), verified live via authenticated WS RPC (`cli.exec` -> `blocked: true`).

---

## 12. Planned Cross-Platform Portability Seams (iOS / macOS / Windows — UNTESTED)

The following platform tracks were **NOT built or tested** in this Android-first run; they are documented as explicit architectural seams for future validation:

1. **iOS (`sys.platform == "ios"`, UNTESTED):**
   - Requires PEP 730 `ios_*_arm64_iphoneos` / `iphonesimulator` `cp314` frameworks/wheels (no Chaquopy; BeeWare `Python-Apple-support` CPython 3.14 XCFramework + static/framework-embedded `.so` loading per App Store dynamic-library code-signing rules).
   - Shares the same `hermes_platform.mobile_runtime` seam (`is_embedded_mobile_runtime()` already includes `sys.platform == "ios"`): no `sys.executable` Python subprocesses, single-process `state.db` bootstrap, real-filesystem extraction under app container `Application Support`, no desktop cron/llama-server subprocesses.
   - Native inference (`A5`/`A6`) must use in-process `llama.cpp` XCFramework (Metal + Apple Silicon) via Dart FFI / Swift bridge rather than spawning a child server process (iOS forbids `fork`/`exec` of external binaries).
2. **macOS (UNTESTED in Ares packaging):**
   - Official PyPI `cp314` `macosx_*_arm64` / `x86_64` wheels already exist for `pydantic-core`, `jiter`, `psutil`, `cryptography`, and `cffi`.
   - Primary packaging seams: signed/notarized standalone CPython 3.14 bundle inside Ares `.app` (`python-build-standalone` or framework), App Sandbox vs hardened-runtime child-process entitlements if spawning `hermes`/`llama-server`, and Keychain-backed auth token storage.
3. **Windows (UNTESTED in Ares packaging):**
   - Official PyPI `cp314` `win_amd64` wheels exist; Windows `ARM64` (`win_arm64`) may require targeted native wheel builds (notably `cryptography` as already noted in upstream `pm/native_build.py`).
   - Primary packaging seams: embedded CPython 3.14 distribution, Windows Defender / DLL self-lock avoidance (Hermes's existing lazy `cryptography` discipline), loopback firewall rules for `127.0.0.1`, and `CREATE_NO_WINDOW` (`windows_hide_flags()`) for managed subprocesses.



---

## 13. Addendum — A5 Embedded Android `llama.cpp` JNI & A6 Combined Offline Hermes Proof

- **Date:** 2026-12-04
- **Ares worktree / branch:** `/Volumes/Storage/Hermes/workspace/ares-mobile-native-wheels`, branch `spike/mobile-native-wheels`
- **Local Hermes fork:** `/Volumes/Storage/Hermes/workspace/hermes-ares-runtime`, branch `mobile-runtime/android-portability`
  - **Upstream base commit:** `13bed071c448c7b2d63a89cc1db1eae2005aaf35`
  - **Local fork HEAD:** `838c44a941ce2cbbfb93cb51265d9e40d0e4e585` (2 new commits on top of `d6d90ea2`: `f25f22ad` parent-review remediation + `838c44a9` bounded local text-only context floor). No remote push, tag, or production install performed.
- **Test target:** Android Emulator `emulator-5580` (`sdk_gphone64_arm64`, `arm64-v8a`, Android 15 / API 35, 4 vCPU, `2,531,992 KiB` / `2.41 GiB` total RAM). **No physical Android phone was attached; all timing and memory measurements below are emulator-only diagnostics.**
- **Scope:** Embedded Android ARM64 `llama.cpp` JNI proof (`A5`) and combined offline Hermes + real `Qwen3-0.6B-Q8_0.gguf` basic-chat proof (`A6`) inside unique `com.hermesagent.ares.localprobe`. No product UI shipped; reliable agent tool-calling on a 0.6B model remains **unproven** (`basic-chat-text-only-local-profile` only).

### 13.1 Updated Gate Verdict (A1–A6)

| Gate | Status | Evidence Summary |
|---|---|---|
| **A5** Embedded Android ARM64 `llama.cpp` JNI + real Qwen3 inference | **PASS** | Compiled `libares_llama.so` from pinned upstream `llama.cpp` (`1579b02545274244eb159d204218d8dfab37baf0`) via Android NDK `28.2.13676358`, `arm64-v8a`, `c++_static`, CPU NEON (`CPU : NEON = 1 \| ARM_FMA = 1 \| REPACK = 1`), 16 KB alignment (`0x4000` on all `PT_LOAD` segments), `-j4`, zero GPU/OpenMP/subprocess deps. Staged verified `Qwen3-0.6B-Q8_0.gguf` (`639,446,688 B`, SHA-256 `9465e63a...`) into app-private `files/local-models/` (`0` GGUF files in APK/repo). On `emulator-5580` (`nativeLlamaJniLoadGenerateCancelUtf8Reload`, `2.670s`): real Qwen3 Jinja chat template (`supports_enable_thinking=true`, non-thinking `<think>\n\n</think>` mode), real UTF-8 multi-byte + 4-byte emoji roundtrip (`"I can read UTF-8 text: café, 東京, and 🚀."`, `48` prompt tokens, `19` completion tokens, `256 ms` prefill / `175 ms` decode), cross-thread cancellation (`cancelled=true`, stopped at `3` tokens / `28 ms` decode), and clean unload/reload (`PSS` `1,540,259 KiB` -> `234,494 KiB` on unload; post-reload generation `"2 + 2 = 4"`). |
| **A6** Combined offline Hermes + real Qwen3 + true worker process restart | **PASS (basic-chat text-only local profile — reliable tool-calling UNPROVEN)** | On `emulator-5580` (`realHermesOfflineEndToEndWithLocalQwenAndProcessRestart`, `30.431s`, **no mock/deterministic inference server**): real Hermes `hermes_cli.web_server.app` + `app_lifespan` ran in separate `:local_hermes_probe` worker process backed by an authenticated loopback OpenAI server (`127.0.0.1:0`, Bearer-only auth, query-string tokens rejected `401`) calling `LlamaNative` JNI in-process with `platform_toolsets.cli: []`. Verified strict auth on both Hermes & local llama endpoints, embedded `/api/pty` pre-accept refusal (`HTTP 403`), `cli.exec` blocked, overlapping `/v1/chat/completions` rejection (`409 busy`), stream cancellation (`4` tokens, `cancelled=true`), JNI unload/reload, real streamed Qwen3 Turn 1 (`847` rendered prompt tokens / `4096` `n_ctx` / `64` reserve, `5` `message.delta` frames, `7,074 ms` prefill / `124 ms` decode), durable `state.db` save (`356,352 B`), **true `:local_hermes_probe` worker process kill & cold restart (`worker_pid_1=11343` -> `worker_pid_2=11541`)**, `session.list` + `session.resume` restoring exact 2-message Turn 1 transcript, and real streamed Qwen3 Turn 2 follow-up (`876` prompt tokens, `5` `message.delta` frames, `4,519 ms` prefill / `92 ms` decode, recalled `"ALBATROSS-7"` across cold process death). Process-local offline network guard (`socket.getaddrinfo`/`create_connection`/`connect`) verified active via self-test (`1.1.1.1:443` blocked) and recorded **0** external/cloud network attempts across both phases. |
| **A4** Deterministic transport regression | **PASS (retained isolated regression)** | `realHermesDashboardLifespanAuthWsRpcSessionCreateSendPersistResume` (`9.279s`) retained unchanged as an isolated deterministic transport/session regression; all `8/8` instrumentation tests passed (`0` failures, `0` errors, `46.489s`). |

### 13.2 Parent Review Findings Remediated in Local Hermes Fork

1. **Scoped profile store bootstrap (no global `close_all_stores()`):** Removed `persistence_assembly.close_all_stores()` from `hermes_platform.mobile_runtime.ensure_mobile_profile_store()` (`hermes-ares-runtime` commit `f25f22ad`). Exiting `with persistence_assembly.open_persistence(scope)` releases only that profile's reference while leaving other live profile stores open, proven by a two-profile TDD regression (`test_ensure_mobile_profile_store_preserves_other_live_profile_store`, verified RED before fix and GREEN after).
2. **Removed `HERMES_MOBILE_RUNTIME` env flag & `sys.platform` test mocking:** `is_embedded_mobile_runtime()` now relies solely on native `sys.platform in ("android", "ios")` with explicit optional data inputs (`platform`, `executable`) for host-independent unit tests — zero `sys.platform` patching and zero non-secret `HERMES_*` env flags.
3. **Capability manifest labeled as declaration + `/api/pty` guard tightened:** `mobile_runtime_profile()` now sets `"manifest_kind": "declaration"` and explicitly separates `"enforced_guards"` from declared capabilities/packaging exclusions (removing unverified `"sandboxed_workspace"` enforcement claims). Added an actual backend guard in `hermes_cli/web_routers/chat_ws.py:pty_ws` via `host_pty_disabled_reason()` (verified both in host pytest and live on `emulator-5580` rejecting `/api/pty` pre-accept with `HTTP 403`).
4. **Canonical test runner (`scripts/run_tests.sh`):** Ran `tests/hermes_platform/` (`208` passed, `0` failed, `5` platform-marked Linux/Windows tests skipped on macOS) via canonical `scripts/run_tests.sh` using isolated `HERMES_PYTHON` (`build/local-runtime/hermes-test-venv/bin/python`) without mutating `~/.hermes`. Note: full upstream PM environment provisioning was not run; `hermes-test-venv` provides isolated pytest parity for the touched `hermes_platform` / `persistence` / `web_routers` modules.
5. **Bounded local mobile context floor (`>= 2048` for zero-tool local text-only):** Running real Hermes against an honest `n_ctx: 4096` `/v1/models` server surfaced upstream `agent/agent_init.py:_enforce_minimum_context()`'s hard `64,000`-token floor. Added `minimum_context_length_for_runtime()` (`838c44a9`) relaxing the floor to `2048` **only** when `is_embedded_mobile_runtime() and is_local_server(...) and not has_tools`, leaving desktop, cloud, and tool-enabled sessions strictly at `64,000`.

### 13.3 Pinned Native Artifacts, Hashes, ELF Alignment & Licence Manifest

Full machine-generated manifests: `build/local-runtime/evidence/llama-jni-build-manifest.json` and `build/local-runtime/evidence/a5-a6-hash-and-elf-manifest.json`.

| Artifact | Size (bytes) | SHA-256 | Audit / Licence |
|---|---|---|---|
| `llama.cpp` source archive (`1579b02545274244eb159d204218d8dfab37baf0`) | `40,280,228` | `4dbb399c78926173db017bf6305c2293193d6701def327ecb886790ec8016862` | MIT (`ggml` MIT, `nlohmann/json` MIT, `cpp-httplib` MIT, `sheredom/subprocess.h` Unlicense, `xxhash` BSD-2-Clause, `sha1`/`sha256` Public Domain, `rotate-bits` MIT — **0 GPL/AGPL**) |
| `Qwen3-0.6B-Q8_0.gguf` (rev `23749fef...`, staged app-private only) | `639,446,688` | `9465e63a22add5354d9bb4b99e90117043c7124007664907259bd16d043bb031` | Apache-2.0 (`0` `.gguf` entries in APK or git) |
| Host-built `libares_llama.so` (NDK `28.2.13676358`, `--strip-debug`) | `13,207,096` | `b40adfcbbc56e87070c4d5ca9daf2adf6c77af9da1d14ea64087ccaa1edfe18f` | `ELF64 AArch64 DYN`, 3x `PT_LOAD 0x4000`, `DT_NEEDED: libandroid.so, liblog.so, libm.so, libdl.so, libc.so` |
| APK-packaged `lib/arm64-v8a/libares_llama.so` (AGP stripped) | `10,007,664` | `1123835fb50c5decf9be43cbd42686e121a26a3fa396c8a4e543b2e90114042e` | `ELF64 AArch64 DYN`, 3x `PT_LOAD 0x4000`, same 5 base Android NDK libs |
| `hermes-mobile-runtime.tgz` (fork `838c44a9`, `3,374` files) | `15,963,862` | `7c9a2aef4a8740230b35e9b8d5b580a5331669877e5e129c0d11ed2ff68e5a8f` | MIT |
| Final probe APK (`app-debug.apk`) | `72,256,387` | `535fd94959a20a7329464f7aebb11d998d8a910ca75878c527d34971248b05a2` | **78/78** `.so` binaries across APK + Chaquopy `.imy` pass `AArch64` + `0x4000` (16 KB) audit (`0` failures) |
| Instrumentation test APK (`app-debug-androidTest.apk`) | `977,676` | `a4286129b0aeb64b0e237762cdc9115ca188a52fa74f579f1aefc4dfe0de50b5` | `8/8` passing (`build/local-runtime/evidence/androidTest-results-a5-a6/TEST-MedScriptAudit35(AVD) - 15.xml`) |

### 13.4 Measured Emulator Memory & Timing Diagnostics (Emulator-Only — NOT Physical Device)

- **A5 Standalone JNI (`com.hermesagent.ares.localprobe`, `n_ctx=4096`, `n_threads=2`):**
  - Before load: `totalPss = 192,987 KiB` (`188 MiB`), `VmRSS = 202,900 KiB`
  - After model+KV load (`442 ms`): `totalPss = 1,540,259 KiB` (`1,504 MiB`, `nativePss = 1,168,822 KiB`), `VmRSS = 1,551,528 KiB`, `VmHWM = 1,622,952 KiB`
  - Generation #1 (`48` prompt tokens -> `19` completion tokens): `256 ms` prefill, `175 ms` decode (`431 ms` total)
  - After unload: `totalPss = 234,494 KiB` (`229 MiB`), `VmRSS = 251,532 KiB` (~`1.27 GiB` PSS reclaimed cleanly)
- **A6 Combined Offline Hermes + JNI Qwen3 (`:local_hermes_probe`, `n_ctx=4096`, `n_threads=2`, `platform_toolsets.cli: []`):**
  - Worker #1 (`PID 11343`): before load `VmRSS = 132,516 KiB` (`MemAvailable = 1,302,764 KiB`); after load `VmRSS = 1,610,924 KiB`; peak `VmHWM = 1,853,916 KiB` (`~1,810 MiB`); after unload `VmRSS = 267,372 KiB` (`MemAvailable = 1,500,620 KiB`); Turn 1 (`847` rendered prompt tokens, `64` output reserve, `5` completion tokens): `7,074 ms` prefill / `124 ms` decode (`9,672 ms` end-to-end WS wall time); cooperative stop `795 ms`.
  - Worker #2 after process kill (`PID 11541`): reload `962 ms`; peak `VmHWM = 1,845,404 KiB`, `MemAvailable` dipped to `296,844 KiB` (`~290 MiB`) during Turn 2; Turn 2 (`876` rendered prompt tokens including restored Turn 1 history, `5` completion tokens): `4,519 ms` prefill / `92 ms` decode (`5,943 ms` end-to-end WS wall time); cooperative stop `387 ms`.

### 13.5 Known Limitations, Security Caveats & Product Gaps Before Phase B

1. **Memory headroom at 4096 FP16 KV on 2.5 GiB RAM:** Peak worker `VmHWM` reached `~1.81 GiB` (leaving only `~290 MiB` `MemAvailable` on the `2.41 GiB` emulator). Production mobile builds should consider quantized KV cache (`Q8_0`), device-RAM-tiered `n_ctx` defaults, and `onTrimMemory` unload hooks.
2. **Basic-chat proof only (tool-calling unproven):** A6 ran with explicit `platform_toolsets.cli: []` (`had_tools=false`, `847` rendered system+user prompt tokens). Full Hermes tool schemas and reliable tool-calling on `Qwen3-0.6B` remain unproven and are still gated at `64K` context.
3. **Existing Hermes loopback WS `?token=` auth:** Our new JNI-backed OpenAI server strictly enforces `Authorization: Bearer` headers and rejects query-string tokens (`401`), but Hermes's existing loopback `/api/ws` endpoint still authenticates via `?token=` on non-webapp surfaces (`hermes_cli/web_server_chat.py:357`). Migrating mobile WS auth to one-use ticket or header-only auth remains a pre-production security follow-up.
4. **Offline isolation scope:** A6 enforced zero external/cloud inference via a process-local Python socket/DNS denial guard inside `:local_hermes_probe` (verified active via self-test, `0` blocked external attempts during Hermes operation) without altering global emulator networking; this is a controlled transport-guard proof, not a full device airplane-mode test.
5. **No physical device testing:** Emulator latency/throughput/memory figures do not predict real phone thermals, LMK behaviour, or NEON/dotprod/i8mm/KleidiAI speedups on physical ARM64 SoCs.
6. **Public `/api/*` loopback paths & unexercised security surfaces:** `hermes_cli/dashboard_auth/public_paths.py` still exempts `/api/status`, `/api/model/info`, etc. on loopback, and `cryptography`/`cffi` encrypted-vault/Bitwarden paths remain excluded/unexercised in this mobile V1 closure.

---

## 14. Addendum — Vertex/Azure native crypto and MCP `rpds-py` closure

Superseded locally on 2026-12-05 by `feat/mobile-native-crypto`: the earlier optional cryptography gap is
closed for the experimental full runtime. `cryptography==50.0.2` (`cp314-abi3`) and `cffi==2.1.1`
(`cp314`) were cross-built with statically linked OpenSSL 3.5.9/libffi 3.5.2, and `rpds-py==2026.9.1`
was cross-built with maturin/PyO3. Their bytes/SHA-256 pins are in `runtime-artifacts.lock.json`; the
84-wheel requirements lock adds `google-auth==2.62.0`, `azure-identity==1.26.0` and their closures.
All three extensions pass AArch64/16 KB/linkage/RECORD audits and real operations inside
`com.hermesagent.ares.localdebug` on emulator-5580, including RSA, Fernet, Google service-account JWT
signing, Hermes Vertex/Azure adapter imports, and rpds `HashTrieMap`. Exact artifacts, hashes and evidence
are recorded in [`docs/ng-mobile-full-runtime.md`](../ng-mobile-full-runtime.md#native-crypto--mcp-addendum--2026-12-05).
No real cloud account/OAuth request, complete MCP-extra integration, or physical-phone test is claimed.
