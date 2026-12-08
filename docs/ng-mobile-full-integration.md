# Integrated on-phone Hermes candidate (emulator only)

**Working integrated APK, not a live-cloud/full-background release.** The real embedded Hermes
core runs local Qwen or cloud models per chat, dispatches terminal/Python tools, executes approved
phone tools, and finishes cloud turns in the background with its foreground service. The follow-up
native-crypto addendum closes Vertex/Azure identity packaging and adapter imports; cron-specific
background registration and transcript settlement defects remain open (see **Limits**). No
physical-phone, real-cloud-key, OAuth-success or release claim.
Nothing pushed, tagged or published; no installed/global Hermes configuration changed.

## Source and artifact identities

| Component | Exact identity |
|---|---|
| Hermes fork A input | `6f5913df86eb6eebda60e1628d9be2261a0f65cb` |
| Integrated Hermes fork | **`8f4fe1c4a6ab8ac95a46bb191355b0a98901aa2b`**, branch `feat/ares-mobile-full` |
| Fork upstream base | `13bed071c448c7b2d63a89cc1db1eae2005aaf35` (not latest upstream main) |
| Ares UI + meter starting point | `cb1c8654a25cc9ec8beef737cf10064793cbcff9` |
| B runtime input | `1b81bf54cd5e7ceeb95ed11fdf89db79c96a1c3d` |
| D phone-use input | `316a731205f9af503696c38a57388bff0aa303f2` (includes `4b7bcb2e`) |
| B merge | `2fccd291` |
| D merge | `ca71ae7e` |
| **APK compiled source commit** | **`0e2e017f98b32499a9b87e95acd9eee50a6a812b`** |
| Candidate APK | `build/apk-candidate/ares-0e2e017f-localdebug.apk` |
| APK bytes | **181147052** |
| APK SHA-256 | **`8334a45a785e7ac928ce746e13f9fdf3aed8265310f95b62d53281c93c03a6bd`** |

This document and proof-stub adjustments follow the compiled commit; they do not change packaged
runtime/app sources. The final documentation commit is obtainable with `git rev-parse HEAD`.

## Integration changes

### Fork

Applied `docs/patches/hermes-client-toolsets.patch` to A's mobile-v2 fork in one commit. Generic
`agent.client_tools` declares client toolsets per transport, withholds them from non-declaring sessions,
folds them into the standalone session agent, and sends `client.tool` server requests. Contracts are
regenerated and `scripts/gen_gateway_contracts.py --check` exited 0. Local-viewer callbacks are wired
on the session-authority path, but its frozen launch-policy toolset fold-in remains absent (documented
in the fork's `website/docs/developer-guide/mobile-runtime.md`). The embedded runtime uses the working
standalone/legacy path.

### Ares

Merged B and D without dropping C or the meter changes. The only Git conflict was the runtime-module
manifest: retained both FGS specialUse/network declarations and phone-use permissions/services.
Settings keeps the Local Hermes card, Cloud providers/background toggle, and a separate Phone use
section with the remote setup guide.

Cross-worker gaps closed:

- `mobile_config` writes `model_overrides.ares-local.qwen3-0.6b-q8_0` with `supports_tools: false` and
  the actual `context_window` (2048/4096). It pins `model.context_length` while the default is that
  local route, refreshes the managed window, and removes a stale managed-sized pin after a cloud
  default switch. Unrelated provider/model overrides and the user's other cloud window are preserved.
  Toolsets remain globally available; model-specific gating happens inside Hermes.
- The archive carries `hermes_plugins/ares_phone` as `ares_plugins/ares_phone`. Runtime start installs
  real files at `$HERMES_HOME/plugins/ares_phone`, replaces stale bundled copies, and appends
  `ares_phone` to `plugins.enabled` without deleting other plugins. Explicit `plugins.disabled`
  wins. No toolset is enabled from environment or globally via `platform_toolsets`.
- Root NextGen activity reconciliation registers running **cloud-model chats on device accounts**
  through native `setBackgroundWork`; unregisters on settlement; excludes local/unknown-model and
  remote-account chats. It reasserts the saved background switch at startup and reacts to policy
  changes. Notification label is generic, not a chat title/command. B's native policy prevents its
  trim/finish stops while registered work exists and unloads local weights instead. Inspection found
  no independent Dart stop-on-background call in this integrated tree; actual background turns were
  verified below. Cron-specific registration is not implemented.
- Native full-profile capabilities report `basicChatTextOnly: false`; Dart explicitly reads
  `runtimeCapabilities` (with old-native fallback). `setBackgroundEnabled` now returns `{ok, enabled}`
  plus status, and Dart also accepts the `backgroundEnabled` alias. Before this fix, C's switch could
  not recognize B's status-only reply.
- Formatted all changed Dart files. Repaired two lint suppressions/braces exposed by formatting D's
  files; whole-project analyzer is clean.

## Runtime archive

Production builder, exact committed fork plus the Ares-owned plugin source:

```sh
env -u PYTHONPATH python3.14 -m tools.local_runtime.runtime_archive \
  --fork-repo /Volumes/Storage/Hermes/workspace/hermes-ares-mobile-full \
  --commit 8f4fe1c4a6ab8ac95a46bb191355b0a98901aa2b \
  --branch feat/ares-mobile-full --output-dir build/runtime-refresh/8f4fe1c4 --update-pins
```

Two independent builds were byte-identical (gzip MTIME 0).

- Archive: **17565410 bytes**, **3399 files**.
- SHA-256: **`de3ba209cd2f9f0bd8af5c7ee26bb9aa2e32f9b199d57422edd013b65084f782`**.
- Bundled `ares_phone` source-tree digest:
  `5559b8691c1de1b478db7f75d26cd72ab526d80a4424131a46df463de6daeac9`.
- Lock, Kotlin catalog, third-party notice and runtime fixture tests updated. Plugin digest is in the
  lock/build manifest; the APK's manifest records the combined archive's hash, commit and file count.
- Verified archive contains `agent/client_tools.py`, `agent/model_tool_gate.py`, mobile-v2 seam, all
  three plugin files and core locale catalogs; no plugin `__pycache__` is shipped.

## RED → GREEN and tests

Machine-readable counts and exact failed names: [`ng-mobile-full-integration-evidence.json`](ng-mobile-full-integration-evidence.json).
Raw logs/JSON/XML are ignored under **`build/integration-evidence/`**.

### New integration tests

- Python `test_mobile_full_integration`: genuine RED on B's original implementation: **11 run,
  1 failure + 10 errors** (missing declarations, plugin bundle/install arguments, archive contents).
  After implementation and archive repin all pass. Preserved real config readback and plugin-file
  byte equality, not source-text assertions.
- Real-Hermes `test_mobile_full_integration_wire`: RED against original runtime config (5 failures),
  then **5/5 GREEN**. Production config merge + real standalone dashboard/WS + actual AIAgent,
  scripted loopback endpoints, local 2048-token route → cloud → local in the same session. Observed
  zero tools → **39 tools including terminal/execute_code/phone** → zero tools. A separate no-gate
  control reproduced the **2048 < 64000 context refusal**, proving the managed declaration fixes B's
  blocker. This is wire/policy proof with synthetic model replies, not local inference proof.
- Flutter `local_full_integration_test`: compiling skeleton RED: **9 visible, 7 failed, 2 guard
  controls passed, 1 hidden, 7 errors**, terminal done=false/exit 1; GREEN: **9/9**, terminal
  success/exit 0, 1 hidden, 0 skipped/error/unfinished. Settings finder correction was re-proved RED
  against pre-change settings and GREEN afterward.
- Kotlin `FullRuntimeContractTest`: genuine **2/2 assertion failures** against the old/skeleton flags
  and status reply, then GREEN in the full runtime JVM suite.

### Final verification

| Gate | Real result |
|---|---|
| Fork A + client-tool tests (6 files) | **62 passed**, exit 0 |
| Fork targeted contracts/server-request/factory/deferral/local-viewer tests | **114 passed**, exit 0 for those paths |
| Fork `tests/tui_gateway` + client tools + deferral | **3496 passed, 12 failed, 14 skipped**, exit 1; same exact 12 on clean A base, **0 new** |
| Fork prompt-surface gate | 2 passed, 2 failed, 1 skipped on both head/base (`_sysconfigdata__linux_darwin` import), not relabelled green |
| Ares full `python_tests` | **96/96 OK, 0 skipped**, exit 0 |
| `:local-runtime-android:testDebugUnitTest` | **51/51**, 0 skipped/failure/error, exit 0 |
| `:app:testDebugUnitTest`, runtime enabled | **115/115**, exit 0 |
| `:app:testDebugUnitTest`, remote-only | **115/115**, exit 0 |
| Flutter requested selection, 21 files | **238 visible: 227 pass / 11 fail**, 25 hidden, 0 skip/unfinished, 11 error events, terminal done success=false, exit 1 |
| Same selection's existing files at `420632af`, 14 files | **175 visible: 164 pass / same 11 fail**, 16 hidden, 0 skip/unfinished, terminal done=false, exit 1 |
| Extra keyboard/model regression selection, 6 files | **233 visible: 230 pass / 3 fail**, 6 hidden, 0 skip/unfinished, 3 error events, exit 1; identical on base |
| Unique combined Flutter selection, 27 files | **471 visible: 457 pass / 14 fail**, 31 hidden; **0 new failed names versus base** |
| Final small post-lint check (overlaps above, not added to totals) | **29/29**, 3 hidden, 0 skip/error/unfinished, terminal done success=true, exit 0 |
| Whole `flutter analyze --no-pub --fatal-infos` | **exit 0, No issues found** |

The 14 pre-existing Flutter names are preserved in the JSON: composer review ×7, context meter ×2,
attachment keyboard reorder, tiny IME viewport, named endpoint protection, api_url/user-defined rows,
and missing mTLS identity. No disabled tests or weakened semantic assertions. This was a targeted
integrated sweep, **not the entire Flutter repository suite**.

Python prerequisites: `ARES_HERMES_SOURCE=/tmp/integ-fork-src` was an exact `git archive` of the new
fork, `ARES_HERMES_PYTHON` was an isolated Hermes dependency venv under `/private/tmp/integ-hh/`.
It was used for `-m unittest discover -s python_tests -t . -v`; no test skipped due to missing env.
The pure plugin no-core test was made deterministic by explicitly masking `agent.client_tools`
(rather than assuming no earlier test had made Hermes importable).

All Flutter/Gradle invocations used:

```sh
env -u PYTHONPATH python3 /Users/sam.russell/.hermes/cache/scratch/ares-flutter-slots.py -- <command>
# Tests: flutter test --no-pub -j1 --reporter json <explicit validated file list>
# JVM from android/:
./gradlew --max-workers=4 -Pdart-defines=QVJFU19MT0NBTF9SVU5USU1FPXRydWU= \
  :local-runtime-android:testDebugUnitTest
# :app:testDebugUnitTest run both with that local flag and with ARES_LOCAL_RUNTIME=false/-Pdart-defines=
```

Exit codes were recorded before log inspection; Flutter results count testDone visible/hidden/skips,
error events, unfinished tests and terminal done. Base/head failed names were compared in Python.

## APK build and verification

Build procedure follows `docs/local-runtime/debug-integration.md`, `docs/ng-runtime-refresh-apk.md`
and worker B's `docs/ng-mobile-full-runtime.md`.

```sh
export JAVA_HOME=/Volumes/Storage/Hermes/gradle-home/jdks/eclipse_adoptium-25-aarch64-os_x.2/jdk-25.0.3+9/Contents/Home
export GRADLE_USER_HOME=/Volumes/Storage/Hermes/gradle-home
export ARES_LOCAL_RUNTIME=true ARES_LOCAL_RUNTIME_CACHE=$PWD/build/runtime-cache
export GRADLE_OPTS='-Dorg.gradle.workers.max=2 -Dorg.gradle.parallel=false -Dorg.gradle.jvmargs=-Xmx2048m'
export JAVA_TOOL_OPTIONS=-XX:ActiveProcessorCount=2 CMAKE_BUILD_PARALLEL_LEVEL=2
env -u PYTHONPATH python3 /Users/sam.russell/.hermes/cache/scratch/ares-flutter-slots.py -- \
  flutter build apk --debug --no-pub --target-platform android-arm64 --dart-define=ARES_LOCAL_RUNTIME=true
```

The staged old archive failed closed on size mismatch after repin (expected 17565410, old 17551102).
Removed only ignored `build/local-runtime/staged` and stale asset intermediates; the production
preparer then reverified the new cache. Before packaging removed ignored APK outputs and incremental
`packageDebug` to avoid retaining dead ZIP entries. Build **exit 0**, assembleDebug 39.2 s.

Verified using build-tools 36.0.0:

- Package **`com.hermesagent.ares.localdebug`**, label **Ares Local Test**, code **5005** /
  **5.0.5-local-debug**, arm64-v8a only. Installs beside production Ares; do not uninstall store Ares.
- `apksigner verify --verbose --print-certs`: **exit 0**; Android Debug SHA-256
  `2e1c94446d3c1d33f843ca3b5425c6dfd1383bbd5fc3408d0c3039278715eff7`.
- `zipalign -c -P 16 -v 4`: **exit 0**.
- ELF audit including nested Chaquopy `.imy`: **88 ELF objects, 0 below 16 KB PT_LOAD alignment**.
- Runtime archive is Stored and SHA matches lock exactly; packaged fork commit = `8f4fe1c4…`.
- **0 GGUF ZIP entries**. Existing app-private Qwen weights reused, no model pushed/downloaded.
- `adb install -r` succeeded; installed `base.apk` SHA-256 readback **matches candidate** exactly.

## Emulator E2E observations

Device **`emulator-5580`**, API 35 shared AVD. Another session's MedScript was top-resumed before
launch. Every tap/text/key/swipe re-read `dumpsys activity activities` immediately before input and
refused unless `com.hermesagent.ares.localdebug` was top-resumed. Only own activity launches and a
harmless Clock launch by the approved phone tool; no input into MedScript/other apps. No reset.

### Local inference and per-chat switch

New device-account chat used `ares-local/qwen3-0.6b-q8_0` at **2048 context**, globally enabled
Hermes tools but model-gated zero schemas. Prompt: “Name five fruits in one short sentence.” Real
JNI model completed; output was poor (a `fruits.md` reference plus echoed Android delivery guidance),
not a valid fruit answer and not a tool execution. Captured **Current 0.2 → 0.6 → 1.0 → 1.4 → 1.7
tok/s**, then **Last 2.2 tok/s**. Vision confirmed the right-justified speed slot and context bar /
percentage spanning toward it without clipping. Rates include prefill, not phone performance.

Same chat's picker showed local “On device · text only · foreground only” and cloud “Tools: …” badges.
Selected **host-stub / stub-cloud** without changing the profile default.

### Provider setup

Used **Settings → Connections & models → Local Hermes → Cloud providers → Providers and routes →
Custom endpoints**. Name `host-stub`, model `stub-cloud`, dummy key (not a real credential).
The UI correctly rejected plain HTTP `http://10.0.2.2:18799/v1` with its existing HTTPS rule. Did not
weaken that rule: `adb reverse tcp:18799 tcp:18799`, then saved **`http://127.0.0.1:18799/v1`** through
the same UI; **“Reachable · chat_completions · 1 models”** and **“Endpoint saved.”** observed. Thus the
host stub was used through emulator reverse-loopback rather than the originally requested 10.0.2.2
URL. It is a scripted OpenAI-compatible endpoint, not real cloud inference/account validation.

### Real tool calls and approvals

`tools/mobile_full_proof/stub_cloud_model.py` issues actual tool_calls; runtime AIAgent dispatches
real tools, and the next model HTTP request contains their results. It returns ESCALATE to the smart
reviewer so flagged commands reach the user card.

| Turn | Actual observation |
|---|---|
| Terminal | `sh -c 'echo $((6*7)); uname -a'` → **Allow this command?** (shell `-c` flag), **Allow once** → `42` + `Linux localhost 6.6.30-android15… aarch64 Toybox`, **exit_code 0**; result received by model |
| Python | `python3 -c 'print(2**10)'` → approval for script `-c`, **Allow once** → **1024**, **exit_code 0**; result received by model |
| Phone | One turn `phone_status` → `master_enabled:true`, accessibility connected; `phone_open_app {app: Clock}` → **Allow this phone action?**, Allow once → `com.google.android.deskclock`; then `phone_screen_read` returned Clock's UI tree (Clock label, more-options node, bounds/action ids) to the model while Clock was foreground; own activity launch returned to Ares |

The echo command is wrapped in `sh -c` to exercise the normal approval detector: bare echo/uname is
not dangerous and correctly does not require approval. The Python launcher self-test independently
reported **CPython 3.14.8**, platform **android**, executable **libhermes_python.so**, OpenSSL 3.5.9,
SQLite 3.53.4, **returncode 0**, parent pid = runtime worker.

### Background cloud work (twice)

Granted **only this package's POST_NOTIFICATIONS** permission after the UI honestly reported denial;
returned to foreground so permission refresh ran, then enabled the background toggle (switch true).
Started a **60-second slowly streamed** stub-cloud turn while visible, then guarded Home.

- Android service dump while visible and after Home: runtime **isForeground=true**, id **18501**,
  type **specialUse / 0x40000000**, channel **hermes_runtime_work**, ongoing/no-clear flags.
- NotificationManager dump after Home contains title/body **“Hermes is working”** (no chat title or
  command). The separate existing connection keepalive service is not mistaken for this runtime FGS.
- While launcher was top-resumed, forwarded public loopback `/api/health` returned
  **`model_ready:false`**; Hermes server remained responsive. Local model had unloaded.
- **Before returning to Ares**, copied the app's SQLite DB/WAL and read the persisted assistant row:
  `Working slowly: part0 … part29 SLOW-DONE`. This proves completion while backgrounded rather than
  merely a later resumed stream. Runtime FGS was gone after settlement.
- Return to Ares showed **SLOW-DONE**, **Last 1.4 tok/s**; health returned **`model_ready:true`**.
  A second 60-second turn repeated background completion and local unload/reload.

### Settings and presentation limits observed

Cloud provider page (full key catalogue loaded), Phone use page and its actual bundled remote guide
all rendered. Guide contains client-toolsets prerequisite, patch path and plugin installation steps.
Vision inspected the key frames, including local meter, picker, approvals, Python result, Clock,
returned slow reply and guide.

**Not a clean transcript pass:** after successful tools the UI displayed **“The turn’s outcome could
not be confirmed”**; duplicate user/received-history material and a stale previous response remained.
The actual successful tool result is confirmed by model requests and durable DB, but those do not
prove the client receipt settled. The stub's first auxiliary title response also produced a misleading
chat title (“The terminal tool is not offered…”); the fixture was corrected and this is not a gateway
capability verdict. Neither presentation issue was hidden or relabelled success.

Logcat for package UID: **0 FATAL EXCEPTION / 0 Fatal signal**.

## Cleanup and handoff state

- Ares force-stopped (only this package); host proof server stopped; adb forward/reverse removed.
- **Phone use master off**, **Ares accessibility service disabled**. Removed only its own component
  from enabled services; no other accessibility service was present. Categories retain their old
  choices but cannot act while master is off. Re-enable explicitly for later phone-use tests.
- Background user preference remains enabled; notification permission remains granted for this
  experimental package. No FGS remains after force-stop.
- Dummy `host-stub` endpoint remains saved for reproducibility but its host server is stopped. Local
  Qwen remains the default. The permitted dead proof gateway `10.0.2.2:9339` was left untouched.
- Ignored evidence root: `build/integration-evidence/`; selected downscaled screenshots committed in
  [`mobile-full-integration-images/`](mobile-full-integration-images/).

## Limits / remaining gates

1. **Provider live authentication remains unproven, but the native packaging gap is closed.** The native-crypto
   addendum bundles and on-device-imports OpenAI, Anthropic, Mistral, boto3/Bedrock, Vertex/google-auth
   and Azure identity/msal, including cryptography/cffi/OpenSSL. Hermes's Vertex and Azure adapters pass
   local operation checks on emulator-5580 (see `ng-mobile-full-runtime.md`). Real provider keys, OAuth,
   token refresh and billable requests were not exercised. Missing core / optional packages still include
   the previously documented Pillow/resvg/browser-harness/etc. inventory; a provider appearing in the UI
   is not proof of a live account or network flow.
2. **Cron:** fork starts the in-process cron ticker, but this integration's Dart registration observes
   running chat owners, not cron jobs. No autonomous scheduled wake/FGS start/cron completion while
   suspended is proven. Do not advertise general always-on background automation.
3. **Session authority:** client-toolset policy fold-in stays absent; phone tools work on the embedded
   and remote standalone dashboard topology. Authority-based remote servers still withhold them.
4. **Transcript receipt/presentation:** the emulator observations above remain the historical APK
   result. A later Dart follow-up diagnoses the legacy whitespace/receipt mismatch and proves the
   real-wire settlement, refresh and reconnect case in
   [`mobile-cloud-transcript-correctness.md`](mobile-cloud-transcript-correctness.md). That source
   fix is not repackaged or re-proven on the emulator; unidentified receipts remain honestly
   unconfirmed.
5. Local 0.6B model is text-only and low quality, foreground-only; no physical-device RAM, thermal,
   LMK, battery or Play specialUse-policy validation. Runtime packaging is debug/arm64 only. No
   remote-server live phone-use test (real standalone loopback contract test only), no unrestricted
   shell/root/system-app promise; Android sandbox and available toybox commands still apply.

## Follow-up: autonomous background-work registration

The later `fix/mobile-background-registration` source change adds an authenticated server-side
live-work signal and aggregates confirmed non-local cron, async-delegation and standalone `/bg`
work with cloud turns. Its tests, implementation and remaining Android/route coverage limits are
in [`ng-mobile-background-registration.md`](ng-mobile-background-registration.md). That follow-up
is **not** part of the compiled APK identified above and does not remove this candidate's
cron/device-verification limit.

## Final a5356e88 build and emulator verification

The three follow-ups above are now packaged together. The APK below was compiled from Ares
**`a5356e88ca67f610d3092526311bdf37568910a4`** and pinned fork
**`8f4fe1c4a6ab8ac95a46bb191355b0a98901aa2b`**. The final documentation commit follows the
compiled source and changes only documentation/evidence. Raw logs, JSON streams, XML, databases and
full-size screenshots are ignored under `build/final-verification/`; machine-readable results are
in [`ng-mobile-a5356e88-final-evidence.json`](ng-mobile-a5356e88-final-evidence.json).

### Wheels, tests and analyzer

- All six native wheels were copied into `build/runtime-cache/wheels` and matched the artifact lock's
  byte counts and SHA-256 values. An isolated `pip download --require-hashes --only-binary=:all:
  --platform android_24_arm64_v8a` resolved **84/84** locked wheels; every downloaded hash matched,
  including cffi 2.1.1, cryptography 50.0.2, rpds-py 2026.9.1, google-auth 2.62.0 and
  azure-identity 1.26.0.
- Full `python_tests` discovery: **104 run, 104 passed, 0 skipped**, exit 0, using an exact fork
  archive and a dependency-complete isolated Hermes venv. An initial reused-venv attempt had one
  failure because `azure.identity` was absent; that environment was corrected and the entire suite
  rerun. Background-work, standalone-wire and probe-lock suites all passed.
- Kotlin JVM: runtime **52/52**, app local-runtime **115/115**, app remote-only **115/115**; every
  lane had zero failures/errors/skips and exit 0.
- Flutter expanded requested selection, **38 files / 38 loaded suites**: **688 visible = 674 pass +
  the same 14 documented failures**, 42 hidden, 0 skipped, 0 unfinished, 14 error events, terminal
  `done.success=false`, exit 1. Exact failed-name comparison produced **0 new and 0 missing** known
  failures. This is a targeted selection, not the whole Flutter repository suite.
- Whole `flutter analyze --no-pub --fatal-infos`: **exit 0, No issues found**.

### APK identity and packaging

| Field | Verified value |
|---|---|
| Candidate | `build/apk-candidate/ares-a5356e88-localdebug.apk` |
| Bytes | **188843084** |
| SHA-256 | **`07321f304b20e8042697c36025baf49131e6067d2426a2e4ecaa4570e357fb38`** |
| Package / label | `com.hermesagent.ares.localdebug` / **Ares Local Test** |
| Version / ABI | 5005, `5.0.5-local-debug` / arm64-v8a only |
| Signature | apksigner exit 0, Android Debug cert `2e1c9444…eff7` |
| ZIP alignment | `zipalign -c -P 16 -v 4` exit 0 |
| ELF alignment | **91/91**, zero below 16 KB, including nested cffi, cryptography and rpds |
| Runtime | Stored archive SHA `de3ba209…f782`, exact lock/fork manifest match |
| GGUF entries | **0**; existing app-private model reused |
| Installed artifact | emulator `base.apk` SHA-256 exactly matches candidate |

### Emulator observations

Only `com.hermesagent.ares.localdebug` was installed/launched. The shared emulator also had
MedScript activity from another session; the input helper refused input whenever Ares was not
top-resumed. No input was intentionally sent to MedScript or any other app.

1. **Local Qwen and meter.** Fresh local turns really ran on the JNI model. The first named five
   fruits and ended at **Last 1.4 tok/s**. A longer turn showed **Current 1.1 tok/s** in the live UI
   dump and **Current 1.6 tok/s** in its screenshot a moment later, then **Last 1.8 tok/s**. The
   second answer was weak (eleven names and repeated papaya instead of twelve unique fruits), which
   is reported rather than treated as a model-quality pass. Vision confirmed the speed value's own
   right-justified slot and no clipping. [Current meter](mobile-full-integration-images/a5356e88-local-current.png).
2. **Approved cloud tool and transcript receipt.** A **fresh cloud-only** chat used the scripted
   host-stub through `adb reverse tcp:18799`. `python demo` requested `python3 -c 'print(2**10)'`;
   **Allow once** produced **1024 / exit_code 0**. Immediately after settlement, after explicit
   history reload, and after cold process restart plus fresh socket reconnect, vision/UI dumps showed
   one `python demo`, one final assistant, and no match/outcome-unconfirmed banner. Durable history
   contained exactly **four rows: user, assistant tool-call, one terminal result, final assistant**.
   [Settled receipt](mobile-full-integration-images/a5356e88-cloud-receipt.png).
   A separate chat that had earlier local turns and was then switched to the stub **did not pass**:
   it retained duplicate prompt/received material and the unconfirmed banner after its approved
   1024 turn. The fresh-cloud receipt fix is proven; mixed-model history remains a limitation.
3. **Background cloud completion.** A 60-second streamed `slow demo` held runtime FGS id **18501**,
   type **specialUse / 0x40000000**, channel `hermes_runtime_work`, both while visible and while the
   launcher was top-resumed. The separate keepalive notification is not counted as this service.
   The runtime notification title and body were both **“Hermes is working.”**
   [Notification](mobile-full-integration-images/a5356e88-background-notification.png).
   Before returning to Ares, the app-private database already held `Working slowly: part0 … part29
   SLOW-DONE` with `finish_reason=stop`. Returning showed one prompt, one SLOW-DONE reply,
   **Last 1.4 tok/s**, and no warning. [Completed turn](mobile-full-integration-images/a5356e88-background-complete.png).
4. **Phone status.** With the previous cleanup state, new sessions offered 18 non-phone tools and
   correctly reported that `phone_status` was unavailable. After enabling phone-use master, restoring
   only Ares's accessibility component setting and cold-restarting, the next session offered **38
   tools**. The stub issued `phone_status` and received `ok:true`, `master_enabled:true`, categories
   `screen_read/screen_control/apps`, SDK 35, `accessibility_connected:false`, and no notification
   listener. No state-changing phone action or screen control was attempted in this final pass.
5. **Native crypto child process.** The latest cold start's automatic child-CPython self-check had
   `ok:true`, return code 0, parent pid **24107** equal to `:local_hermes`, CPython 3.14.8 and OpenSSL
   3.5.9. It passed cffi allocation, RSA PKCS#8 load/sign/verify, Fernet, Google service-account JWT
   signing, Azure/MSAL construction, rpds `HashTrieMap`, and Vertex/Azure adapter imports, with
   **0 network requests**. Package-UID logcat contained **0 FATAL EXCEPTION / 0 Fatal signal**.

Ares is force-stopped, phone-use master is off, accessibility settings were restored to their prior
`null` / disabled state, the host stub is stopped, and no adb reverse mapping remains. The dummy
host-stub endpoint and on-device GGUF remain for reproducibility. No real cloud account/OAuth or
physical-phone validation was performed; no autonomous post-process-death wake, general always-on
cron guarantee, complete MCP-extra support, thermal/LMK/battery or Play-policy claim is made.

## Follow-up: mixed-model transcript producer fix

The remaining mixed local→cloud transcript defect was reproduced over the real legacy wire. Model
switching preserved all session identities and local rows, but its durable pivot suppressed the following
cloud turn's `persisted_turn`; the client therefore correctly refused to invent a receipt. The essential
server-only fixes are Hermes fork commits **`7a91fd8698d92bfe50fc0afc90603ee745f802fc`** and
**`ac696a8de263828fa40047385c11de8338bd24db`**. The latter preserves a pivot represented in later turn
prefixes, fixing the long non-tool follow-up as well as the original approved-tool turn. Exact real-wire
RED/GREEN, the fixed receipt contract, Flutter reload/reconnect replay, regression counts, and the old-server
compatibility limit are in
[`mobile-mixed-transcript-correctness.md`](mobile-mixed-transcript-correctness.md). Ares production Dart
is unchanged. The runtime archive/APK was rebuilt with fork commit `ac696a8d…` (see the follow-up below).
<!--INTEGRATION-FINAL-SECTION-->

## Final dc340358 / 7a91fd86 APK verification

Ares runtime-pin commit **`5b29911440c28baf3768a2d1b6d57f8dca56981e`** sits directly on integration
HEAD **`dc3403587dc2449df6cc8f255a876a843f2441c4`** and updates only the archive lock/catalog,
notice and runtime-version fixture. Two independent archive builds from fork
**`7a91fd8698d92bfe50fc0afc90603ee745f802fc`** were byte-identical: **17,565,522 bytes**, SHA-256
**`2f4d5b9f5d9225b2cd2ebedb3cdfa0187bde1635de0e6a9e92c15e9f56e61633`**, 3,399 files. The final
documentation commit follows the compiled source. Full machine evidence is in
[`ng-mobile-dc340358-final-evidence.json`](ng-mobile-dc340358-final-evidence.json).

- Wheel closure: **84/84**, `--require-hashes`, every hash matched; native crypto wheels unchanged.
- Python: **108/108 passed, 0 skipped**, including all four real mixed-wire tests.
- Kotlin: runtime **52/52**, app local **115/115**, app remote **115/115**, no failures/errors/skips.
- Flutter requested/retained expanded selection: 38/38 suites loaded, **689 visible = 675 passed +
  exactly the same 14 known failures**, 42 hidden, 0 skipped/unfinished, terminal `done`, exit 1;
  mechanical comparison found **0 new and 0 missing failed names**. Whole analyzer exited 0.

### Release candidate artifact

| Field | Value |
|---|---|
| APK | `build/apk-candidate/ares-dc340358-localdebug.apk` |
| Bytes | **188843232** |
| SHA-256 | **`6bacf434077ef54eec052a6d4917de916e32e23a5a3d926176efe927b05dba78`** |
| Package / ABI | `com.hermesagent.ares.localdebug` / arm64-v8a only |
| Signature / ZIP | apksigner exit 0 / `zipalign -c -P 16 -v 4` exit 0 |
| ELF | **91/91** at least 16 KB, including nested cffi, cryptography and rpds |
| Runtime | Stored archive matches `2f4d5b9f…61633`; packaged manifest names `7a91fd86…` |
| GGUF / install | **0 GGUF entries** / installed emulator `base.apk` hash matches exactly |

### Explicit same-chat mixed emulator proof

A fresh chat first completed a real local Qwen turn (**Last 2.2 tok/s**). The small model's answer was
poor—it echoed client-context instructions instead of naming fruits—but its local receipt completed.
Without leaving that chat, the picker switched to `stub-cloud`; `python demo` requested
`python3 -c 'print(2**10)'`, and **Allow once** produced **1024 / exit_code 0**.

Immediately after completion, after explicit history reload, and after cold process restart plus fresh
socket reconnect, UI and vision showed **one cloud prompt, one final assistant, no duplicate cloud
material, and no match/outcome-unconfirmed banner**. Durable history at the tool proof had exactly seven
rows: local user/assistant, model-switch pivot, cloud user/assistant-tool-call, **one terminal result**,
and final assistant. [Mixed chat after cold reconnect](mobile-full-integration-images/dc340358-mixed-reconnect.png).

A separate fresh cloud-only chat then ran the 60-second `slow demo`. Runtime FGS id **18501**, type
**specialUse**, channel `hermes_runtime_work`, remained foreground while the launcher was top-resumed.
The app-private database contained complete `part0 … part29 SLOW-DONE` history before returning. The
returned UI had one prompt, one SLOW-DONE reply, **Last 1.4 tok/s**, and no warning.
[Background completion](mobile-full-integration-images/dc340358-background-complete.png).
The native crypto child-process self-check also remained green with 0 network requests; package UID
logcat had 0 fatal exceptions/signals.

**Remaining limit:** after the passed mixed tool proof, an unrelated later long non-tool turn in that
already-mixed chat left duplicate received/canonical slow-turn material and a match-unconfirmed marker.
This does not alter the approved-tool completion/reload/cold-reconnect result above, and the fresh
cloud-only background turn was clean, but the additional mixed long-turn path is not claimed fixed.
No real cloud account/OAuth or physical-phone validation was performed. Flutter remains a targeted
selection with the same 14 known failures; autonomous post-process-death wake, always-on cron and
complete MCP-extra support remain unproven.

Ares is force-stopped, the host stub is stopped, and no adb reverse mapping remains.

## Follow-up: later long mixed turns (fork ac696a8d)

The remaining long non-tool mixed turn is fixed in the Hermes fork
(`ac696a8de263828fa40047385c11de8338bd24db`): the model-switch pivot is preserved when it is present
in the result prefix and excluded only when absent, so later-turn receipts are complete. See
`mobile-mixed-transcript-correctness.md`.
