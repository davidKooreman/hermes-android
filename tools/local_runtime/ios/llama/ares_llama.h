/*
 * AresLlama: C ABI around the pinned llama.cpp engine for iOS / macOS hosts.
 *
 * This is a 1:1 port of tools/local_runtime/llama-android-jni/ares_llama_jni.cpp
 * (the Android JNI engine) so the Python loopback server can drive it through
 * ctypes (ares_local_runtime.ctypes_llama_backend.CtypesLlamaBackend).
 *
 * Conventions:
 * - Every `char *` returned by an ares_llama_* function is a malloc'd,
 *   NUL-terminated UTF-8 JSON document. The caller MUST release it with
 *   ares_llama_free(). Returned JSON is always valid UTF-8 (invalid model
 *   bytes are replaced with U+FFFD).
 * - All `const char *` inputs are NUL-terminated UTF-8. NULL is treated as "".
 * - Errors are reported in-band: {"ok": false, "error_code": "...", "error": "..."}.
 *   Notable error codes: "busy" (overlapping generation), "cancelled",
 *   "context_length_exceeded", "not_loaded", "not_generating", "load_failed".
 * - ares_llama_build_info() returns a static string that must NOT be freed.
 * - Thread-safety: one global engine. Lifecycle calls are serialised by an
 *   internal mutex; ares_llama_begin_generation claims the engine atomically
 *   and fails fast with "busy"; ares_llama_cancel() is lock-free and may be
 *   called from any thread at any time.
 */
#ifndef ARES_LLAMA_H
#define ARES_LLAMA_H

#include <stdint.h>

#if defined(_WIN32)
#define ARES_LLAMA_API __declspec(dllexport)
#else
#define ARES_LLAMA_API __attribute__((visibility("default")))
#endif

#ifdef __cplusplus
extern "C" {
#endif

ARES_LLAMA_API char * ares_llama_init(void);

/* n_gpu_layers > 0 enables Metal offload of that many layers (and offloads the
 * KV cache / KQV ops); n_gpu_layers < 0 means "all layers" on Metal;
 * n_gpu_layers == 0 is strictly CPU (no Metal device is attached). */
ARES_LLAMA_API char * ares_llama_load_model(
    const char * model_path,
    const char * draft_model_path,
    int32_t      n_ctx,
    int32_t      n_batch,
    int32_t      n_threads,
    int32_t      n_gpu_layers);

ARES_LLAMA_API char * ares_llama_model_info(void);

ARES_LLAMA_API char * ares_llama_format_chat(const char * messages_json, int32_t enable_thinking);

ARES_LLAMA_API char * ares_llama_begin_generation(
    const char * messages_json,
    int32_t      max_tokens,
    int32_t      output_reserve,
    float        temperature,
    float        top_p,
    int32_t      enable_thinking,
    int32_t      seed,
    const char * stops_json);

ARES_LLAMA_API char * ares_llama_next_delta(void);

ARES_LLAMA_API char * ares_llama_end_generation(void);

ARES_LLAMA_API void ares_llama_cancel(void);

ARES_LLAMA_API char * ares_llama_unload(void);

ARES_LLAMA_API void ares_llama_free(char * p);

/* Static JSON (do not free): {"llama_commit", "metal", "platform", ...}. */
ARES_LLAMA_API const char * ares_llama_build_info(void);

#ifdef __cplusplus
}  /* extern "C" */
#endif

#endif /* ARES_LLAMA_H */
