# Measured Current / Last generation rate

## Current status

**The missing pure-Python local live numeric bridge is implemented and exercised before completion.** The context header shows **Current … tok/s** only from an active, validated explicit numeric stream observation. On a cleanly ended call it retains **Last … tok/s** from completed provider output usage/API timing. Active streams without numeric counters are neutral unknown; text arrival and rolling `avg_tps` are never called Current.

Producer: **`aade03df06f1d2310f51ef0c2e03d797e0d92ff1`**, on `feat/ares-generation-speed`, directly atop `6dcc8d3f59ad07edb12229a07d7d5a6bfc842e45`. Client base: `da070747251ebddde688e8d4b6cbbd2bcdd36382`. No sibling/keyboard/dialog/core commits were adopted in this bridge change.

**Source only:** Android runtime archive/catalog remains pinned to **838c44a941ce2cbbfb93cb51265d9e40d0e4e585**. Existing APK/native artifacts do not contain these source changes. Parent owns combined integration, native inference, archive provenance and APK gates. No native C++/Kotlin/JNI/ABI, emulator, dependency/version, routing/default/fallback, installed runtime or publication change was made.

## What is measured

The actual phone Python route is `runtime_service.py` → `LocalLlamaHttpServer` → local OpenAI SDK/Hermes stream handler → existing scoped usage publication, forwarded by `MobileHermesAsgiApp` on authenticated `/api/ws`.

- `local_llama_server.py` forwards actual cumulative **`step['completion_tokens']`** from `backend.next_delta()`, plus monotonic elapsed seconds starting immediately before `begin_generation`, random physical call ID, increasing sequence and terminal flag. The additive field is **`ares_generation`**, not repeated standard SSE `usage`.
- **Current = actual cumulative native output tokens / elapsed local-server prefill + generation seconds at the latest numeric observation.** It includes prompt processing/local server work, not client network before arrival. It is not an instantaneous hardware decode benchmark and is not extrapolated between observations.
- Existing **Last** and averages use actual provider output usage divided by monotonic completed API/middleware-boundary seconds, including prompt/network/SDK work inside that boundary and excluding time between calls.
- Session and provider/model averages retain immutable lifetime totals, **sum(tokens) / sum(duration)**, across more than ten calls and actual persisted reopen. Progress replaces a transient observation; it never adds the same call repeatedly. Missing output usage is not a fabricated zero; confirmed zero over valid timing is valid.
- No characters, words, chunks, tokenizer estimates, extra model calls or private prompt storage. User prompt content bytes are unchanged. Existing WAL/admission/finality/send policy is untouched.

Live coverage is **the local numeric extension**, not every remote broker/provider. Old servers, REST-only routes or brokers omitting intermediate actual counts remain unknown for Current. Completed timing coverage remains `measured_calls_only`; historical/unsupported calls and MoA fan-out cannot be reconstructed.

## Client and ownership

The right-aligned label retains the full-width context gauge/16px edges and existing composer geometry. Bands remain red <5, orange 5–<15, green 15–<40, blue ≥40. Text/semantics include units and provenance, not colour alone. Joint expansion shows both context categories and weighted Session avg/provider-model rows; expansion remains view state.

`generation_speed.live` is an additive typed producer contract, with regenerated TypeScript/OpenRPC outputs. It is transient and never persisted. Guards cover physical call ID/model, process epoch/generation, monotonic sequence/counters/time, duplicate/out-of-order/old/terminal frames, existing stream attempt/single-writer identity, cancellation/errors, and the exact scoped turn/agent holder.

The producer advertises `generation_speed_live: true`. The existing one-shot `session.stats` read adds `generation_live: true` **only** when advertised and returns an authoritative live observation or idle process-generation watermark. Client binding fences session/runtime alias, visit/controller generation, socket identity/connectivity, profile and account mutation epoch. Live rendering waits for that read and reconciles bounded pending numeric observations, so an older stats response cannot revive a call that ended while it was in flight. Reconnect replay predating the idle watermark is rejected. No speculative RPC/poll loop is added.

The real ready frame is a JSON-RPC envelope; capability lookup now reads its nested `params.payload` (the previous flat-only lookup worked only in a fake). The feature-owned loopback peer validates new `session.stats` parameters against the actual generated Python schema without modifying the pinned shared/core fixture table or runtime pin.

Owned production client edits remain the existing new metrics model/widget/scope files. The only phone producer edit is pure Python `android/local-runtime-android/src/main/python/ares_local_runtime/local_llama_server.py`. Reserved controller/adapter/core-preparation/picker/error/retry/compress/model-sheet files were not edited.

## Real executed proof

Evidence: [`ng-generation-live-evidence.json`](ng-generation-live-evidence.json), [`ng-generation-live-sha256.json`](ng-generation-live-sha256.json), manifest [`ng-generation-speed-test-manifest.json`](ng-generation-speed-test-manifest.json). Separate raw stdout/stderr and captures: `build/generation-live-proof/` in this checkout. No interrupted stream is counted as a pass.

| Accepted batch | Full files | Visible pass | Hidden pass | Errors | Skips / unfinished | Actual exit |
|---|---:|---:|---:|---:|---:|---:|
| Complete keyboard matrix | 2 | **166** | 2 | **0** | 0 / 0 | 0 |
| Final feature bytes | 6 | **30** | 8 | **0** | 0 / 0 | 0 |
| Relevant 1 | 40 | 417 | 40 | 52 existing | 0 / 0 | 1 |
| Relevant 2 | 40 | 503 | 42 | 42 existing | 0 / 0 | 1 |
| Relevant 3 | 33 | 438 | 33 | 73 existing | 0 / 0 | 1 |

Across **121 full files: 1554 visible successes, 125 hidden successes, 167 errors, zero skips/unfinished**, all with actual terminal `done` events. **Not a green broad suite.** Every currently failing full file (28 files) was rerun against byte-restored base production with the final test bytes: **167 exact `(file, test name)` failed keys match; no introduced/resolved keys**. Tests remain enabled and unweakened. No keyboard/golden refresh was required by this bridge.

The broad run's first feature batch exposed a **test-fixture** invalid generation-zero watermark after switching from timestamps to ordered process generations. Its failing raw stream is preserved, not declared green. Only the loopback test/capture and producer probe harness changed afterward: the probe now captures the **real authenticated `session.stats` binding response**, instead of synthesizing generation−1. No production bytes changed. All six final feature files were rerun completely: **30 visible +8 hidden successes**, including the previous complete 15 cases. Final whole-project `flutter analyze --no-pub --fatal-infos`: **exit 0, no issues**. Hashes verify frozen inputs during accepted runs and restored final production bytes.

Python canonical runner: **228 passed, zero failed, 15 complete files, exit 0**, retaining the previous full 162 selection and adding live/lifecycle/stream/transport coverage. It tests actual SQLite persistence/reopen across 13 unequal-duration calls/models and proves live progress does not enter completed totals. Exact selection/command is in the companion producer documentation and evidence.

### Before-terminal, cross-language evidence (fixture counts, not inference)

1. Before implementation, the actual phone Python HTTP test failed: no numeric observation before terminal. With the new phone server it passes over a real loopback HTTP SSE connection and checks unchanged user content, numeric counts unrelated to text length, and terminal-only standard usage.
2. The final probe drives a synthetic numeric backend through **actual LocalLlama HTTP SSE → actual OpenAI SDK → actual Hermes streaming handler → existing scoped publisher → ticket-authenticated public Python `/api/ws`**. It receives count **17 while the backend is blocked before completion**, then releases it and confirms **standard final usage =23 exactly once**, not 17+23. The upstream authenticated WS uses ASGI TestClient; it is not physical-device inference.
3. [`test/fixtures/generation_live_producer.json`](../test/fixtures/generation_live_producer.json) is that actual serialized producer capture, including authenticated binding/WS frames and its generated strict params schema. Mounted `NgChatView` consumes it over **actual host TCP HTTP/WebSocket**, changes to Current before the terminal fixture frame, handles replay and old-terminal-after-new-call, then retains truthful Last. This is a generated-producer-fixture integration, not a single continuous device-to-widget run.
4. With Hermes `chat_completion_helpers.py` verified byte-identical to base `6dcc8d3f…`, the same physical HTTP/SDK capture fails with **actual exit 1**, `no actual stream observation before completion` (`base-hermes-no-live.stderr`). Final handler restored and final authenticated wire probe exits **0**.
5. Additional mounted scope tests cover a terminal crossing a pending stats read, socket outage/reconnect replay, account transaction, A→B→A late read, aliases and disposal. Unit guards cover missing/nonfinite/negative/zero timing/counts, duplicate/out-of-order/regressing observations, cancellation/error/disconnect and old-scope closure after a newer call. Numeric test values are explicitly fixtures, never a reported model benchmark.

Commands used (all Flutter through shared slots, with `PYTHONPATH` unset):

```sh
env -u PYTHONPATH python3 tool/generation_live_proof.py
# Bounded runner: keyboard, six feature files, 40/40/33 relevant files,
# analyze, real phone HTTP test, complete Python selection; separate streams.

# Final test-only supplement after the fixture correction:
env -u PYTHONPATH python3 /Users/sam.russell/.hermes/cache/scratch/ares-flutter-slots.py -- \
  flutter test --no-pub -j1 --reporter json \
  test/generation_live_test.dart test/generation_live_scope_test.dart \
  test/generation_speed_loopback_test.dart test/generation_speed_scope_test.dart \
  test/generation_speed_test.dart test/generation_speed_widget_test.dart

env -u PYTHONPATH python3 /Users/sam.russell/.hermes/cache/scratch/ares-flutter-slots.py -- \
  flutter analyze --no-pub --fatal-infos

env -u PYTHONPATH python3 -m unittest python_tests/test_live_generation_speed.py
```

The old completed-only evidence/images remain historical artifacts in `ng-generation-speed-evidence.json` and `generation-speed-images/`; they are not live/native proof. No full-suite/APK readiness, physical-device inference, native packaging or installed-runtime deployment is claimed.
