# Qwen4 Tarkh 96E + native MTP option

## Product behavior

The experimental local-runtime build offers four allow-listed models; this document covers the Qwen4 option and its updated MTP companion.

| Model | Capability | Context | Download |
|---|---|---:|---:|
| Qwen3 0.6B Q8_0 | **Basic chat only**, zero tools | 2–4K | 639,446,688 bytes |
| Qwen4 35B A3B Tarkh 96E + updated MTP | **Tools enabled**, text only | 65,536 | 12,420,629,152 bytes across two GGUFs |

Qwen3 remains the default. Selection is persisted, and changing models is blocked while the runtime or a download is active. Starting a different local model updates the managed local default but does not replace a cloud default. The loopback server rejects stale per-chat model IDs that do not match the loaded model, preventing an old Qwen4 tool-enabled pin from running against Qwen3.

Qwen4's setup panel shows:

- 12 GB+ RAM required, 16 GB recommended, plus the device's reported RAM;
- required and available free storage, including both artifacts and verification headroom;
- 64K context, tool support, text-only operation, Android 7.0+/ARM64 and CPU thread count;
- native two-token MTP and the unverified phone speed/thermal/memory-retention status.

Downloads remain explicit, resumable, size-pinned and SHA-256-verified. The target and companion are staged separately and published atomically per file; startup verifies both. An explicit Qwen4 download/delete action also removes the catalog-allow-listed superseded Q4_0 draft and its partial/metadata/verification sidecars before the storage preflight.

## Immutable artifacts

Target repository: `RTorney/Qwen4-35B-A3B-Tarkh-Mobile-GGUF`
Target revision: `862d684cd1fb8bce5a48425a6f4df164539a695e`

- `Qwen4-35B-A3B-Tarkh-Mobile-96E-Turbo-Q4Core-Q2-PV.gguf`
  - 10,842,199,232 bytes
  - SHA-256 `ce2f417e7ca77ffd2042bb2b5da385d7d936d0ab7861dcd3637a2bdc5b821c5c`

Updated MTP repository: `unsloth/Qwen4-35B-A3B-GGUF`
Updated MTP revision: `400b9113d44de8dfb8541a690aebbeaf8f597d3b`

- `MTP/mtp-Qwen4-35B-A3B-Q4_K.gguf`
  - 1,578,429,920 bytes
  - SHA-256 `7f8c0bb48b83d2cb25bc97d1106c6d751a8be588ef8dd4a109b18b15e86e33aa`

This carries Qwen's December 7 updated MTP weights. The main target is unchanged, and Ares retains its bounded two-token draft pending physical-device depth-2/depth-3 benchmarking.

This uses llama.cpp's `COMMON_SPECULATIVE_TYPE_DRAFT_MTP`, not Tarkh's incompatible `qwen4-dflash2-q4.pack`. No DFlash2-pack performance claim is made.

## Native implementation

The existing single-sequence JNI generator now supports an optional native MTP companion with a two-token draft bound. Initialization fails visibly on target/draft incompatibility, missing rollback support, or speculative setup failure. There is no silent fallback to ordinary decoding.

The implementation includes:

- target recurrent-state rollback configuration and draft-context rollback;
- draft prefill mirroring and pending-hidden-state reset;
- target verification with checked target/draft rollback after rejection;
- queued accepted-token streaming without an extra target decode per accepted token;
- EOG, stop-string, max-token, context-limit and cancellation handling;
- speculative statistics in native generation observations;
- explicit speculative enablement/type/draft limit in model information.

Qwen4 OpenAI tool definitions and assistant/tool history flow through llama.cpp's Jinja template. The loopback server converts Qwen `<tool_call>` blocks into streaming and non-streaming OpenAI `tool_calls`, with `finish_reason: tool_calls`. Tool markup is buffered rather than leaked as assistant content.

## Host verification

- Android ARM64 NDK 28.2 build: **passed**, including `common/speculative.cpp` and the modified JNI source.
- ELF audit: **passed** — ELF64 AArch64, all `PT_LOAD` alignments 16 KB, only `libandroid`, `liblog`, `libm`, `libdl` and `libc` needed.
- Native library: 13,213,808 bytes; SHA-256 `382744bbcb0de3e26e618129ad27a069938db34fb276a48dc75989b01dc19b73`; matches `runtime-artifacts.lock.json`.
- Both immutable model URLs: **HTTP 206**, `GGUF` magic and exact expected sizes.
- Focused Kotlin catalog/download tests: **passed**, including companion verification and cancellation between artifacts. Host-only invocation explicitly excluded APK input preparation and Python-wheel installation.
- Production server/config/model-selection tests with the Hermes venv: **21 passed**.
- Broader Flutter local-runtime set: **45 passed**; subsequent focused UI/model-picker set also passed.
- Focused Flutter analyzer: **no issues**.
- `git diff --check` and llama lock validation: **passed**.

A broader Python discovery run was not wholly green in the available old integration venv: unrelated real-web fixtures lacked `python-multipart` and the CLI self-test lacked host `_cffi_backend`. The affected non-web runtime/config suites were rerun separately and passed. This is not recorded as a full-suite pass.

## Remaining device gate

No suitable physical 12/16 GB phone is attached. The following are therefore **not yet proven**:

- actual Qwen4 target + MTP loading and accepted-token parity on Android;
- sustained decode/prefill speed, MTP acceptance rate, thermals, RSS/PSS, swap and LMK behavior;
- a real Hermes tool-call round trip on Qwen4;
- foreground reload preserving active MTP on the physical device;
- a complete packaged localdebug APK containing the rebuilt library and full locked wheel closure.

Do not promote Qwen4 to the default or claim DFlash2-level speed until those gates pass.
