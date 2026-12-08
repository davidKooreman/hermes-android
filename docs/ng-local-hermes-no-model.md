# Local Hermes without an on-device model

Branch `feat/local-hermes-no-model`, based on the shipped full-Hermes candidate at
`3cb548fdbbe2f16be614bb60c628fcb4ba115c87`. Experimental
`com.hermesagent.ares.localdebug` / emulator-only work; no push, publication, physical-phone claim,
or installed/global Hermes configuration change.

## Behaviour

- Android starts the isolated Hermes worker with an empty model path when the pinned GGUF is absent.
  Python does not construct the JNI backend or a llama HTTP listener in that state.
- `/api/health` and authenticated `/api/local-runtime/ready` now distinguish `runtime_ready` from
  `model_ready`. Cloud-only Hermes reports `status: ok`, `runtime_ready: true`,
  `model_ready: false`; Dart binds on runtime readiness. Legacy native replies without
  `runtime_ready` retain the old model-readiness fallback.
- The managed `providers.ares-local` entry is omitted while no GGUF listener exists. Other providers,
  model routes, fallback configuration, comments, plugins and credentials are not rewritten. A fresh
  cloud-only profile has no model default. An existing local default is not silently replaced with a
  cloud route: the UI explicitly asks for provider setup or a local download.
- `loadLocalModel` and a repeated start pass the verified GGUF path after a later download/import.
  Python loads JNI, starts the authenticated loopback llama listener, registers `ares-local`, and
  leaves Hermes running. The first explicit local install selects Qwen only when no route was
  configured; an existing cloud default is preserved. Native status reports `localModelLoaded`
  separately from `modelInstalled`.
- Onboarding offers **Start without a local model** and the independent
  **Download for offline use ~640 MB** action. Settings shows **No on-device model installed**,
  Download/Import, Start/Stop, and **Load on-device model** after a GGUF appears. Import verifies the
  pinned length and SHA-256, copies atomically to app-private storage, and writes the native verified
  marker; the resumable downloader is unchanged.
- The model picker uses the server's provider inventory. With no local provider, Qwen and its badge
  are absent. A successful empty model-info response produces a provider-setup prompt; failed or
  incomplete discovery retains the neutral state.

Existing local-model behaviour is unchanged when a GGUF is present: Qwen uses the real JNI backend,
2048/4096 context, model-specific zero-tool gate, measured generation speed and foreground-only
unload/reload. Cloud/background policy and network access remain enabled; no offline socket/DNS guard
was reintroduced.

## RED → GREEN

New Python `python_tests/test_local_hermes_no_model.py` initially produced **5 run, 2 failures + 3
errors** against the old implementation (`build/no-model-evidence/python-red.log`): missing
runtime-readiness/config arguments, llama construction without a GGUF, and no late provider setup.
It is now green. The new Kotlin start-path contract initially had no implementation. The new Dart
selection initially produced **20 visible: 17 pass / 3 fail**; the failed cases were the two
onboarding/settings cloud-only cases and the cloud-only picker/provider-setup case.

A late emulator check also exposed that **Use this device** rebound a healthy cloud-only runtime
without loading a newly restored GGUF. A widget regression and explicit Load action now cover that
path. Final verification counts and artifact identity are recorded below after the final build.

## Final source verification

- Python full discovery with the exact Hermes source and dependency-complete venv: **114 run, 114
  passed, 0 skipped**, exit 0.
- Kotlin JVM: runtime **53/53**, app local-runtime **115/115**, app remote-only **115/115**; every
  lane had zero failures/errors/skips and exit 0.
- Flutter retained selection: **38/38 suites loaded, 693 visible = 679 passed + exactly the same 14
  known failures**, 42 hidden, 0 skipped/unfinished, terminal `done`, exit 1. Mechanical name
  comparison found **0 new and 0 missing** failures. This includes both keyboard files, generation
  speed files and all `local_full_*` suites.
- Whole `flutter analyze --no-pub --fatal-infos`: **exit 0, No issues found**.
- Flutter/Gradle commands used the shared slot wrapper; JSON/XML results and real exit codes are
  under `build/no-model-evidence/`.

## Emulator method

Only `com.hermesagent.ares.localdebug` was installed and launched on shared API-35 `emulator-5580`.
No app-data clear was used. The existing GGUF and verified marker were renamed to `.no-model-hold`
and later restored byte-for-byte. Every tap/text/key/swipe used
`build/no-model-evidence/ares_adb.py`, which rereads `topResumedActivity` and refuses input unless
Ares is resumed. The host model was the existing scripted OpenAI-compatible stub through
`adb reverse tcp:18799 tcp:18799`, not a real cloud account or inference service.

Observed sequence:

1. Cloud-only Settings showed runtime **Running**, **No on-device model installed**, Download,
   Import, Start without a local model and Stop. Stop and Start worked independently of model state.
2. Public health returned exactly `{"status":"ok","runtime_ready":true,"model_ready":false}`.
   Config preserved `host-stub`, omitted `ares-local`, and retained the user's local default rather
   than silently switching it to cloud.
3. A fresh chat displayed **No model is configured. Connect a cloud provider…**. Its picker offered
   only `host-stub/stub-cloud`; no Qwen/local badge appeared.
4. `python demo` produced a real terminal approval for `python3 -c 'print(2**10)'`. **Allow once**
   completed with `1024`, `exit_code: 0`, `error: null`, and no outcome-unconfirmed banner.
5. After restoring the GGUF, **Load on-device model** completed while Hermes stayed running.
   `ares-local` was re-registered on loopback with the 2048 context / `supports_tools: false`
   declaration; `host-stub` remained configured.
6. A fresh Qwen chat answered **LOCAL-OK.** and reported **Last 0.2 tok/s**, with no receipt warning.
   The native child-CPython self-check also remained green (`3.14.8`, Android, return code 0).

Screenshots and UI dumps are ignored under `build/no-model-evidence/`; vision inspected the settings,
picker, cloud tool result and Qwen result. Raw device config captures are local evidence only and are
not committed.

## Limits

- Emulator only; no physical-phone RAM/thermal/battery validation and no real cloud credentials,
  OAuth, token refresh or billable requests. The cloud model and its tool call were scripted, while
  the on-device terminal execution and JNI Qwen inference were real.
- Flutter verification is the retained targeted 38-suite selection, not the entire repository test
  suite. The 14 pre-existing failures listed in `ng-mobile-full-integration.md` remain enabled.
- No autonomous post-process-death wake, always-on cron, complete MCP-extra support, or Play-policy
  validation is claimed. Existing mixed-history and emulator resource limits in the integration doc
  still apply.
