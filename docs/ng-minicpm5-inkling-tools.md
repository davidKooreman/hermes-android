# MiniCPM5 and Inkling 2 Mini tool-capable options

## Model picker

Ares now has five explicit local options:

| Option | Tools | Acceleration | RAM gate | Download |
|---|---|---|---|---|
| Qwen3 0.6B Q8_0 | Disabled — **Basic chat only** | None | 2 GB+ | 639,446,688 bytes |
| Gemma 4 E2B QAT + MTP | Enabled, 32K | Native two-token MTP from the Gemma 4 assistant head | 6 GB+; 8 GB recommended | 2,245,422,432 bytes |
| Qwen4 35B Tarkh 96E | Enabled, 64K | Updated native two-token MTP Q4_K | 12 GB+; 16 GB recommended | 12,420,629,152 bytes |
| MiniCPM5 15B A2.5B Q4_K_M | Enabled, 64K | Native two-token DSpark | 16 GB+; 24 GB recommended | 9,978,329,408 bytes |
| Inkling 2 Mini dondon Q2_K_XXS | Enabled, 64K | Native two-token DSpark | 12 GB+; 16 GB recommended | 6,986,328,640 bytes |

All tool-capable models remain text-only in Ares and work only in the foreground. Requirements panels are model-driven and show required/recommended RAM, detected RAM, required/available storage, context, tool support, ABI/API, threads and acceleration caveats.

## MiniCPM5 artifacts

- Target: `openbmb/MiniCPM5-15B-A2.5B-GGUF` @ `9f0e57b2c67d789c4d746ea10090653fa37886c9`
  - `MiniCPM5-15B-A2.5B-Q4_K_M.gguf`
  - 9,115,883,936 bytes
  - SHA-256 `658e7b698a9ad0a7bd061b9a676a48c5c6acc0cf8bb98e327d6b3c8b306cf523`
- Drafter: `openbmb/MiniCPM5-15B-A2.5B-DSpark-GGUF` @ `fbb7871fae0a29ca526185497e6aafe15e024e99`
  - `MiniCPM5-15B-A2.5B-DSpark.gguf`
  - 862,445,472 bytes
  - SHA-256 `13841d58795d722acfe260b30f8ef2bcd7dfa83709309287d399bb7ecd46df9e`

The 16 GB gate is for Ares's full Hermes + llama.cpp + 64K KV path. OpenBMB's roughly 3 GB measurement belongs to its separate LES runtime and is not claimed here.

## Inkling artifacts and the 5 GB question

The article's exact 5 GB `chimachima Q1_0_XS` file is **kaiPTQ for CUDA kaiLLM**, not a llama.cpp GGUF, so it is not compatible with Ares's Android runtime.

The included alternative is the author's CPU-compatible dondon GGUF plus Unsloth's current mainline-layout DSpark:

- Target: `kaitchup/Inkling-2-Mini-dondon-GGUF` @ `3979ca364825c630e076fffd7593e363960b4f3f`
  - `Inkling-2-Mini-dondon-Q2_K_XXS.gguf`
  - 6,482,438,688 bytes
  - SHA-256 `6544363539ea3ada86eab7ddb0f51e327c9104a32185b5b1b028551bdfbffe12`
- Drafter: `unsloth/Inkling-2-Mini-GGUF` @ `8078d149286eec7193795413b9e0643da6d11fa1`
  - `dspark-Inkling-2-Mini-Q8_0.gguf`
  - 503,889,952 bytes
  - SHA-256 `3da00cf7c31bbe5662b3c0d373ecf782d74d32ef43990acc158ce60c2add72e0`

This deliberately uses the current mainline-layout 503,889,952-byte drafter, not the older 402,278,560-byte layout. The pinned llama.cpp source includes the relevant d2t/padded-vocabulary handling.

The UI labels this as a low-bit experimental option and not the 5 GB kaiPTQ release. The author's reported GPQA Diamond score for this target is 81.1%, versus 86.4% BF16; quality must be checked on Ares tasks.

The historical Inkling NaN report concerns GPU/host expert offload. Ares uses pure CPU inference, which was the working reference path in that report. Physical-device output still needs validation.

## Native tool parsing

The JNI terminal generation result now includes native `parsed_content`, `reasoning_content` and OpenAI `tool_calls`. Ares prefers these schema-aware native results and retains the Qwen parser as a legacy/test fallback.

This enables MiniCPM5's XML format through llama.cpp's native parser, including typed string/number/boolean/JSON arguments, CDATA and parallel calls. Inkling and Qwen use their respective native template parsers as well.

## Native DSpark support

The speculative loader now accepts only:

- native Qwen MTP detected from GGUF metadata; or
- the DFlash family whose loaded draft head is explicitly DSpark.

Other draft types fail startup. There is no silent non-speculative fallback. Both MTP and DSpark use a two-token bound and the same verified-token streaming, cancellation, rollback and lifecycle path. Draft prompts include the full evolving token history, and ordinary-KV or recurrent-snapshot rollback is checked for target and draft contexts.

## Verification

- Final ARM64 NDK 28.2 build and ELF audit: **passed**.
- Native library: 13,213,808 bytes; SHA-256 `382744bbcb0de3e26e618129ad27a069938db34fb276a48dc75989b01dc19b73`; matches the runtime lock.
- MiniCPM5 target and all three new DSpark/Inkling immutable URLs: **HTTP 206**, `GGUF` magic and exact expected sizes.
- Upstream llama.cpp `test-chat`: **all tests passed**, including MiniCPM5 XML tools, parallel calls, CDATA, reasoning and Qwen4 templates.
- Production Python server/config tests: **12 passed**.
- Kotlin catalog/downloader tests: **passed**; host-only run excluded APK packaging and Python-wheel installation.
- Broader Flutter local-runtime set: **45 passed**.
- Focused Flutter analyzer: **no issues**.

## Remaining physical-device gate

No compatible high-RAM phone is attached. Actual MiniCPM5/Inkling target+drafter loading, accepted-token parity, tool round trips, speedup, thermals, RSS/PSS, swap/LMK and foreground reload remain unproven. No complete packaged localdebug APK has been produced. These options must remain experimental until those checks pass.

## Gemma 4 E2B artifacts

- Target: `unsloth/gemma-4-E2B-it-qat-GGUF` @ `66a399f68ddd113b06dff02fca9523e55465d11d`
  - `gemma-4-E2B-it-qat-UD-Q4_K_XL.gguf` (Google's QAT build, 4-bit)
  - 2,620,370,976 bytes
  - SHA-256 `e531007218dfab990486a5de7676a6932d6ea8dea233d1f698d7c21cf8a16889`
  - Replaced the 2-bit mobile build (`qat-UD-Q2_K_XL`, `unsloth/gemma-4-E2B-it-qat-mobile-GGUF`), which emitted a schema-valid
    tool call for Hermes's real request (17 tools) in 3 of 24 streamed runs; this build did in 24 of 24
    (llama.cpp b12969, default sampling).
- Drafter: same repository and revision, `MTP/mtp-gemma-4-E2B-it-Q4_0.gguf`
  - 59,235,648 bytes
  - SHA-256 `586f2460b909008640981ec34060aa864e03c144fbabfb3173c4335087e4aae0`

llama.cpp recognises an MTP draft by its `nextn.eh_proj` tensor (Qwen's layout). Gemma's draft is a separate `gemma4-assistant` model with no such tensor, so the engine (`ares_llama_jni.cpp` and its Apple port `ares_llama_c.cpp`) now treats a draft whose architecture ends in `-assistant` and that declares `nextn_predict_layers` as MTP. The draft context is already linked to the target (`ctx_other`), which the assistant head needs.

Image input needs llama.cpp's `mtmd`, which the phone engine does not build, so Gemma 4 E2B is text and tools only on the phone. On the desktop it runs through Hermes with its vision projector.

Measured with the Apple port of the engine on macOS (CPU only, 4 threads, the pinned llama.cpp `1579b025`): the target alone ran 50 tok/s on code and 54 tok/s on prose. With the MTP draft the output was identical, 68% of drafted tokens were accepted on code and 32% on prose, and speed was 47 and 34 tok/s. On this CPU the draft costs more than it saves. Phone speed is not measured.
