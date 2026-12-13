// C-ABI (iOS / macOS) port of tools/local_runtime/llama-android-jni/ares_llama_jni.cpp.
//
// Same engine logic as the Android JNI wrapper; only the transport changed:
// NUL-terminated UTF-8 in, malloc'd NUL-terminated UTF-8 JSON out (free with
// ares_llama_free). Driven from Python via ctypes (CtypesLlamaBackend).
//
// Design invariants (unchanged from Android):
// - Explicit context-budget accounting: never silently truncates system/messages/tools.
// - Thread-safe lifecycle + atomic lock-free cancellation wired into llama.cpp's
//   ggml abort_callback (aborts mid-prefill and mid-decode on the CPU backend;
//   with Metal offload cancellation is honoured between prefill chunks and
//   between decoded tokens, because ggml-metal does not expose the abort hook
//   through its backend registry).
// - Real upstream GGUF Jinja chat templates (common_chat_templates_apply) with
//   non-thinking mode support where the model template supports enable_thinking.
// - No C++ exception ever crosses the C ABI (ctypes cannot unwind them).
// iOS additions:
// - n_gpu_layers > 0 (or < 0 = all) offloads to Metal with offload_kqv=true;
//   n_gpu_layers == 0 attaches no GPU device at all (strict CPU).

#include "ares_llama.h"

#include <algorithm>
#include <atomic>
#include <chrono>
#include <condition_variable>
#include <cstdint>
#include <cstdarg>
#include <cstdio>
#include <cstdlib>
#include <cstring>
#include <deque>
#include <memory>
#include <mutex>
#include <numeric>
#include <string>
#include <vector>

#include "chat.h"
#include "common.h"
#include "json.h"
#include "llama.h"
#include "sampling.h"
#include "gguf.h"
#include "speculative.h"

// llama.cpp recognises an MTP draft by its nextn.eh_proj tensor (Qwen's layout). Gemma 4's
// draft head is a model of its own ("gemma4-assistant") with nextn layers and no such tensor,
// which llama-server runs only under an explicit draft-mtp: treat it as MTP here.
static bool ares_draft_is_assistant_mtp(const std::string & path) {
    gguf_init_params params = { /* .no_alloc = */ true, /* .ctx = */ nullptr };
    gguf_context * ctx = gguf_init_from_file(path.c_str(), params);
    if (ctx == nullptr) {
        return false;
    }
    bool assistant = false;
    const int64_t arch_id = gguf_find_key(ctx, "general.architecture");
    if (arch_id >= 0 && gguf_get_kv_type(ctx, arch_id) == GGUF_TYPE_STRING) {
        const std::string arch = gguf_get_val_str(ctx, arch_id);
        const std::string suffix = "-assistant";
        if (arch.size() > suffix.size() &&
            arch.compare(arch.size() - suffix.size(), suffix.size(), suffix) == 0) {
            const int64_t n_id = gguf_find_key(ctx, (arch + ".nextn_predict_layers").c_str());
            if (n_id >= 0) {
                const auto type = gguf_get_kv_type(ctx, n_id);
                const int64_t n = type == GGUF_TYPE_UINT32 ? gguf_get_val_u32(ctx, n_id)
                    : type == GGUF_TYPE_INT32 ? gguf_get_val_i32(ctx, n_id) : 0;
                assistant = n > 0;
            }
        }
    }
    gguf_free(ctx);
    return assistant;
}

#if defined(__APPLE__)
#include <TargetConditionals.h>
#include <os/log.h>
#endif

#ifndef ARES_LLAMA_COMMIT
#define ARES_LLAMA_COMMIT "unknown"
#endif
#ifndef ARES_LLAMA_METAL
#define ARES_LLAMA_METAL 0
#endif
#if ARES_LLAMA_METAL
#define ARES_LLAMA_METAL_JSON "true"
#else
#define ARES_LLAMA_METAL_JSON "false"
#endif

#if defined(__APPLE__) && TARGET_OS_SIMULATOR
#define ARES_LLAMA_PLATFORM "ios-simulator"
#elif defined(__APPLE__) && TARGET_OS_IOS
#define ARES_LLAMA_PLATFORM "ios"
#elif defined(__APPLE__) && TARGET_OS_OSX
#define ARES_LLAMA_PLATFORM "macos"
#elif defined(__APPLE__)
#define ARES_LLAMA_PLATFORM "apple"
#else
#define ARES_LLAMA_PLATFORM "other"
#endif

namespace {

enum class LogLevel { Info, Warn, Error };

bool stderr_logging_enabled() {
    static const bool enabled = []() {
        const char * v = std::getenv("ARES_LLAMA_LOG_STDERR");
        return v != nullptr && v[0] != '\0' && v[0] != '0';
    }();
    return enabled;
}

void ares_log_str(LogLevel level, const char * msg) {
#if defined(__APPLE__)
    static os_log_t log = os_log_create("com.hermesagent.ares.AresLlama", "engine");
    const os_log_type_t type = level == LogLevel::Error ? OS_LOG_TYPE_ERROR
        : level == LogLevel::Warn ? OS_LOG_TYPE_DEFAULT : OS_LOG_TYPE_INFO;
    os_log_with_type(log, type, "%{public}s", msg);
    if (stderr_logging_enabled()) {
        std::fprintf(stderr, "[AresLlama] %s\n", msg);
    }
#else
    (void) level;
    std::fprintf(stderr, "[AresLlama] %s\n", msg);
#endif
}

__attribute__((format(printf, 2, 3)))
void ares_logf(LogLevel level, const char * fmt, ...) {
    char buf[1024];
    va_list ap;
    va_start(ap, fmt);
    std::vsnprintf(buf, sizeof(buf), fmt, ap);
    va_end(ap);
    ares_log_str(level, buf);
}

#define LOGI(...) ares_logf(LogLevel::Info, __VA_ARGS__)
#define LOGW(...) ares_logf(LogLevel::Warn, __VA_ARGS__)
#define LOGE(...) ares_logf(LogLevel::Error, __VA_ARGS__)

std::string cstr_to_string(const char * s) {
    return s == nullptr ? std::string() : std::string(s);
}

// malloc'd NUL-terminated copy; released by ares_llama_free.
char * string_to_c(const std::string & s) {
    char * out = static_cast<char *>(std::malloc(s.size() + 1));
    if (out == nullptr) {
        return nullptr;
    }
    if (!s.empty()) {
        std::memcpy(out, s.data(), s.size());
    }
    out[s.size()] = '\0';
    return out;
}

// Compute the length of the longest valid complete UTF-8 prefix of `buf`,
// leaving any trailing incomplete multi-byte sequence for subsequent BPE tokens.
// Any truly invalid lead/continuation byte is skipped safely with replacement.
size_t valid_utf8_prefix_len(const std::string & buf, bool flush_incomplete) {
    const unsigned char * p = reinterpret_cast<const unsigned char *>(buf.data());
    const size_t n = buf.size();
    size_t i = 0;
    while (i < n) {
        const unsigned char c = p[i];
        size_t need = 0;
        if (c < 0x80) {
            need = 1;
        } else if ((c & 0xE0) == 0xC0) {
            need = 2;
        } else if ((c & 0xF0) == 0xE0) {
            need = 3;
        } else if ((c & 0xF8) == 0xF0) {
            need = 4;
        } else {
            // Invalid byte: stop before it unless flushing.
            if (flush_incomplete) {
                i += 1;
                continue;
            }
            break;
        }

        if (i + need > n) {
            // Incomplete sequence at tail: hold for next token unless flushing.
            break;
        }
        bool cont_ok = true;
        for (size_t k = 1; k < need; ++k) {
            if ((p[i + k] & 0xC0) != 0x80) {
                cont_ok = false;
                break;
            }
        }
        if (!cont_ok) {
            if (flush_incomplete) {
                i += 1;
                continue;
            }
            break;
        }
        i += need;
    }
    return i;
}

// Sanitize invalid UTF-8 bytes into U+FFFD so emitted JSON is always valid UTF-8.
std::string sanitize_utf8(const std::string & s) {
    std::string out;
    out.reserve(s.size());
    const unsigned char * p = reinterpret_cast<const unsigned char *>(s.data());
    const size_t n = s.size();
    size_t i = 0;
    while (i < n) {
        const unsigned char c = p[i];
        size_t need = 0;
        if (c < 0x80) {
            need = 1;
        } else if ((c & 0xE0) == 0xC0 && c >= 0xC2) {
            need = 2;
        } else if ((c & 0xF0) == 0xE0) {
            need = 3;
        } else if ((c & 0xF8) == 0xF0 && c <= 0xF4) {
            need = 4;
        } else {
            out.append("\xEF\xBF\xBD");
            i += 1;
            continue;
        }
        if (i + need > n) {
            out.append("\xEF\xBF\xBD");
            break;
        }
        bool ok = true;
        for (size_t k = 1; k < need; ++k) {
            if ((p[i + k] & 0xC0) != 0x80) {
                ok = false;
                break;
            }
        }
        if (ok) {
            out.append(reinterpret_cast<const char *>(p + i), need);
            i += need;
        } else {
            out.append("\xEF\xBF\xBD");
            i += 1;
        }
    }
    return out;
}

void ares_llama_log_cb(enum ggml_log_level level, const char * text, void * /*user_data*/) {
    if (text == nullptr) {
        return;
    }
    if (level >= GGML_LOG_LEVEL_ERROR) {
        ares_log_str(LogLevel::Error, text);
    } else if (level == GGML_LOG_LEVEL_WARN) {
        ares_log_str(LogLevel::Warn, text);
    }
}

struct ActiveGeneration {
    common_sampler * sampler = nullptr;
    int32_t cur_pos = 0;
    int32_t prompt_tokens = 0;
    int32_t completion_tokens = 0;
    int32_t max_tokens = 128;
    int32_t n_ctx = 0;
    bool finished = false;
    std::string pending_utf8;
    std::string generated_tail;
    std::vector<std::string> stop_strings;
    std::shared_ptr<common_chat_params> chat_params;
    std::string raw_generated_text;
    std::deque<llama_token> spec_ready_tokens;
    llama_tokens spec_prompt_anchor;
    llama_tokens spec_draft;
    llama_token spec_last_tok = LLAMA_TOKEN_NULL;
    int64_t spec_drafted_tokens = 0;
    int64_t spec_accepted_tokens = 0;
    std::chrono::steady_clock::time_point t_start;
    std::chrono::steady_clock::time_point t_prefill_done;

    void reset() {
        if (sampler != nullptr) {
            common_sampler_free(sampler);
            sampler = nullptr;
        }
        cur_pos = 0;
        prompt_tokens = 0;
        completion_tokens = 0;
        max_tokens = 128;
        n_ctx = 0;
        finished = true;
        pending_utf8.clear();
        generated_tail.clear();
        stop_strings.clear();
        chat_params.reset();
        raw_generated_text.clear();
        spec_ready_tokens.clear();
        spec_prompt_anchor.clear();
        spec_draft.clear();
        spec_last_tok = LLAMA_TOKEN_NULL;
        spec_drafted_tokens = 0;
        spec_accepted_tokens = 0;
    }

    ~ActiveGeneration() {
        reset();
    }
};

struct EngineState {
    std::mutex lifecycle_mu;
    std::condition_variable gen_done_cv;

    bool backend_initialized = false;
    llama_model * model = nullptr;
    llama_context * ctx = nullptr;
    llama_model * model_dft = nullptr;
    llama_context * ctx_dft = nullptr;
    common_speculative * spec = nullptr;
    common_speculative_type spec_kind = COMMON_SPECULATIVE_TYPE_NONE;
    common_batch batch;
    common_chat_templates_ptr templates;

    std::string model_path;
    std::string draft_model_path;
    int32_t spec_n_max = 0;
    int32_t mtp_n_embd_out = 0;
    int32_t n_ctx = 0;
    int32_t n_batch = 0;
    int32_t n_threads = 2;
    int32_t n_gpu_layers = 0;
    int64_t load_ms = 0;

    std::atomic<bool> generating{false};
    std::atomic<bool> cancel_requested{false};
    ActiveGeneration active;

    static bool abort_cb(void * data) {
        auto * self = static_cast<EngineState *>(data);
        return self != nullptr && self->cancel_requested.load(std::memory_order_acquire);
    }

    void ensure_backend_locked() {
        if (!backend_initialized) {
            llama_log_set(ares_llama_log_cb, nullptr);
            llama_backend_init();
            backend_initialized = true;
            LOGI("llama_backend_init complete");
        }
    }

    void unload_locked(std::unique_lock<std::mutex> & lk) {
        if (generating.load(std::memory_order_acquire)) {
            cancel_requested.store(true, std::memory_order_release);
            gen_done_cv.wait(lk, [this]() { return !generating.load(std::memory_order_acquire); });
        }
        active.reset();
        templates.reset();
        batch = common_batch();
        if (spec != nullptr) {
            common_speculative_free(spec);
            spec = nullptr;
            spec_kind = COMMON_SPECULATIVE_TYPE_NONE;
        }
        if (ctx_dft != nullptr) {
            llama_free(ctx_dft);
            ctx_dft = nullptr;
        }
        if (model_dft != nullptr) {
            llama_model_free(model_dft);
            model_dft = nullptr;
        }
        if (ctx != nullptr) {
            llama_free(ctx);
            ctx = nullptr;
        }
        if (model != nullptr) {
            llama_model_free(model);
            model = nullptr;
        }
        model_path.clear();
        draft_model_path.clear();
        spec_n_max = 0;
        mtp_n_embd_out = 0;
        n_ctx = 0;
        n_batch = 0;
        n_gpu_layers = 0;
        load_ms = 0;
        cancel_requested.store(false, std::memory_order_release);
    }

    common_json build_info_locked() const {
        common_json obj = common_json::object();
        obj["ok"] = true;
        obj["loaded"] = (model != nullptr && ctx != nullptr);
        obj["generating"] = generating.load(std::memory_order_acquire);
        obj["backend"] = n_gpu_layers != 0 ? "llama.cpp-metal" : "llama.cpp-cpu";
        obj["n_gpu_layers"] = n_gpu_layers;
        obj["offload_kqv"] = n_gpu_layers != 0;
        obj["metal_compiled"] = ARES_LLAMA_METAL != 0;
        obj["platform"] = ARES_LLAMA_PLATFORM;
        obj["llama_commit"] = ARES_LLAMA_COMMIT;
        obj["n_threads"] = n_threads;
        obj["n_ctx"] = n_ctx;
        obj["n_batch"] = n_batch;
        obj["load_ms"] = load_ms;
        obj["speculative_enabled"] = spec != nullptr && ctx_dft != nullptr;
        obj["speculative_type"] = spec != nullptr ? common_speculative_type_to_str(spec_kind) : "";
        obj["speculative_n_max"] = spec_n_max;
        obj["draft_model_path"] = draft_model_path;
        obj["n_rs_seq"] = ctx != nullptr ? llama_n_rs_seq(ctx) : 0;
        if (model != nullptr && ctx != nullptr) {
            char desc[256] = {0};
            llama_model_desc(model, desc, sizeof(desc));
            const llama_vocab * vocab = llama_model_get_vocab(model);
            obj["model_path"] = model_path;
            obj["model_desc"] = std::string(desc);
            obj["n_ctx_train"] = llama_model_n_ctx_train(model);
            obj["n_params"] = static_cast<uint64_t>(llama_model_n_params(model));
            obj["model_size_bytes"] = static_cast<uint64_t>(llama_model_size(model));
            obj["vocab_size"] = vocab != nullptr ? llama_vocab_n_tokens(vocab) : 0;
            obj["has_explicit_chat_template"] =
                templates != nullptr && common_chat_templates_was_explicit(templates.get());
            obj["supports_enable_thinking"] =
                templates != nullptr && common_chat_templates_support_enable_thinking(templates.get());
            obj["system_info"] = std::string(llama_print_system_info());
        }
        return obj;
    }

    common_chat_params apply_template_locked(
        const std::string & messages_json,
        bool enable_thinking
    ) const {
        common_json parsed = common_json::parse(messages_json);
        common_json raw_messages = parsed;
        if (parsed.is_object()) {
            raw_messages = parsed.at("messages");
        }
        std::vector<common_chat_msg> msgs = common_chat_msgs_parse_oaicompat(raw_messages);
        common_chat_templates_inputs inputs;
        inputs.messages = std::move(msgs);
        if (parsed.is_object() && parsed.contains("tools")) {
            inputs.tools = common_chat_tools_parse_oaicompat(parsed.at("tools"));
            if (parsed.contains("tool_choice")) {
                inputs.tool_choice = common_chat_tool_choice_parse_oaicompat(parsed.at("tool_choice"), inputs.tools);
            }
            inputs.parallel_tool_calls = parsed.value("parallel_tool_calls", false);
        }
        inputs.use_jinja = true;
        inputs.add_generation_prompt = true;
        inputs.enable_thinking = enable_thinking;
        inputs.reasoning_format =
            enable_thinking ? COMMON_REASONING_FORMAT_DEEPSEEK : COMMON_REASONING_FORMAT_NONE;
        return common_chat_templates_apply(templates.get(), inputs);
    }
};

EngineState & engine() {
    static EngineState instance;
    return instance;
}

std::string json_error(const std::string & code, const std::string & message) {
    common_json obj = common_json::object();
    obj["ok"] = false;
    obj["error_code"] = code;
    obj["error"] = sanitize_utf8(message);
    return obj.dump_safe();
}

}  // namespace

extern "C" {

#define ARES_GUARD_BEGIN try {
#define ARES_GUARD_END                                                              \
    } catch (const std::exception & exc) {                                          \
        return string_to_c(json_error("internal_error", exc.what()));              \
    } catch (...) {                                                                 \
        return string_to_c(json_error("internal_error", "unknown native exception")); \
    }

ARES_LLAMA_API char * ares_llama_init(void) {
    ARES_GUARD_BEGIN
    auto & st = engine();
    std::lock_guard<std::mutex> lk(st.lifecycle_mu);
    st.ensure_backend_locked();
    common_json obj = common_json::object();
    obj["ok"] = true;
    obj["system_info"] = std::string(llama_print_system_info());
    obj["build_info"] = common_json::parse(ares_llama_build_info());
    return string_to_c(obj.dump_safe());
    ARES_GUARD_END
}

ARES_LLAMA_API char * ares_llama_load_model(
    const char * c_model_path,
    const char * c_draft_model_path,
    int32_t n_ctx,
    int32_t n_batch,
    int32_t n_threads,
    int32_t n_gpu_layers
) {
    ARES_GUARD_BEGIN
    const std::string path = cstr_to_string(c_model_path);
    const std::string draft_path = cstr_to_string(c_draft_model_path);
    if (path.empty()) {
        return string_to_c(json_error("invalid_args", "model_path is empty"));
    }

    auto & st = engine();
    std::unique_lock<std::mutex> lk(st.lifecycle_mu);
    st.ensure_backend_locked();
    st.unload_locked(lk);

    auto fail_load = [&](const std::string & code, const std::string & message) {
        st.unload_locked(lk);
        return string_to_c(json_error(code, message));
    };

    const bool want_spec = !draft_path.empty();
    const int32_t draft_max = want_spec ? 2 : 0;
    common_speculative_type spec_kind = COMMON_SPECULATIVE_TYPE_NONE;
    if (want_spec) {
        auto detected = common_speculative_types_from_gguf(draft_path);
        if (detected.empty() && ares_draft_is_assistant_mtp(draft_path)) {
            detected = { COMMON_SPECULATIVE_TYPE_DRAFT_MTP };
        }
        if (detected.size() != 1 ||
            (detected.front() != COMMON_SPECULATIVE_TYPE_DRAFT_MTP &&
             detected.front() != COMMON_SPECULATIVE_TYPE_DRAFT_DFLASH)) {
            return fail_load("spec_unsupported_draft", "Draft must be native Qwen or Gemma MTP, or a supported DSpark GGUF");
        }
        spec_kind = detected.front();
    }
    const int32_t safe_ctx = std::max<int32_t>(512, std::min<int32_t>(n_ctx, 65536));
    const int32_t safe_batch = std::max<int32_t>(64, std::min<int32_t>(n_batch, safe_ctx));
    const int32_t safe_threads = std::max<int32_t>(1, std::min<int32_t>(n_threads, 4));
    const auto t0 = std::chrono::steady_clock::now();

    // n_gpu_layers == 0: strict CPU, attach no GPU device (empty NULL-terminated list)
    // and disable host-op offload so Metal is never touched.
    // n_gpu_layers != 0: default device selection (Metal) with that many layers.
    const bool use_gpu = ARES_LLAMA_METAL != 0 && n_gpu_layers != 0;
    static ggml_backend_dev_t no_devices[1] = { nullptr };

    llama_model_params mparams = llama_model_default_params();
    mparams.n_gpu_layers = use_gpu ? n_gpu_layers : 0;
    if (!use_gpu) {
        mparams.devices = no_devices;
    }
    mparams.load_mtp = false; // the companion GGUF owns speculative draft layers
    st.model = llama_model_load_from_file(path.c_str(), mparams);
    if (st.model == nullptr) {
        return fail_load("load_failed", "llama_model_load_from_file failed for " + path);
    }
    st.model_path = path;

    llama_context_params cparams = llama_context_default_params();
    cparams.n_ctx = static_cast<uint32_t>(safe_ctx);
    cparams.n_batch = static_cast<uint32_t>(safe_batch);
    cparams.n_ubatch = static_cast<uint32_t>(safe_batch);
    cparams.n_seq_max = 1;
    cparams.n_rs_seq = static_cast<uint32_t>(draft_max);
    cparams.n_outputs_max = static_cast<uint32_t>(want_spec ? draft_max + 1 : 1);
    cparams.n_outputs_max_per_seq = cparams.n_outputs_max;
    cparams.n_threads = safe_threads;
    cparams.n_threads_batch = safe_threads;
    cparams.offload_kqv = use_gpu;
    cparams.op_offload = use_gpu;
    cparams.abort_callback = EngineState::abort_cb;
    cparams.abort_callback_data = &st;

    st.ctx = llama_init_from_model(st.model, cparams);
    if (st.ctx == nullptr) {
        return fail_load("context_init_failed", "llama_init_from_model failed");
    }
    st.n_ctx = static_cast<int32_t>(llama_n_ctx(st.ctx));
    st.n_batch = safe_batch;
    st.n_threads = safe_threads;
    st.n_gpu_layers = use_gpu ? n_gpu_layers : 0;

    if (want_spec) {
        const auto rm_type = common_context_can_seq_rm(st.ctx);
        const bool rollback_ok = rm_type == COMMON_CONTEXT_SEQ_RM_TYPE_PART ||
            (rm_type == COMMON_CONTEXT_SEQ_RM_TYPE_RS && llama_n_rs_seq(st.ctx) >= static_cast<uint32_t>(draft_max));
        if (!rollback_ok) {
            return fail_load("spec_unsupported_target", "Target context cannot roll back the two-token draft");
        }
    }

    common_chat_templates_ptr tmpls = common_chat_templates_init(st.model, "");
    if (tmpls == nullptr) {
        return fail_load("template_init_failed", "common_chat_templates_init failed");
    }
    st.templates = std::move(tmpls);

    if (want_spec) {
        // Speculative draft stays CPU-only exactly as on Android.
        llama_model_params dparams = llama_model_default_params();
        dparams.n_gpu_layers = 0;
        dparams.devices = no_devices;
        dparams.load_mtp = true;
        st.model_dft = llama_model_load_from_file(draft_path.c_str(), dparams);
        if (st.model_dft == nullptr) {
            return fail_load("draft_load_failed", "Failed to load native speculative draft GGUF");
        }
        st.draft_model_path = draft_path;
        if (spec_kind == COMMON_SPECULATIVE_TYPE_DRAFT_DFLASH) {
            if (llama_model_dflash_variant(st.model_dft) != LLAMA_DFLASH_VARIANT_DSPARK) {
                return fail_load("spec_unsupported_draft", "Only DSpark DFlash-family drafts are supported");
            }
            spec_kind = COMMON_SPECULATIVE_TYPE_DRAFT_DSPARK;
        }
        if (!common_speculative_are_compatible(st.model, st.model_dft)) {
            return fail_load("spec_incompatible_draft", "Draft vocabulary is incompatible with the target model");
        }
        if (spec_kind == COMMON_SPECULATIVE_TYPE_DRAFT_MTP &&
            (llama_model_n_layer_nextn(st.model_dft) <= 0 ||
             llama_model_n_embd_out(st.model_dft) != llama_model_n_embd_out(st.model))) {
            return fail_load("spec_incompatible_draft", "MTP draft is incompatible with the target model");
        }

        llama_context_params dcparams = llama_context_default_params();
        dcparams.ctx_type = spec_kind == COMMON_SPECULATIVE_TYPE_DRAFT_MTP
            ? LLAMA_CONTEXT_TYPE_MTP
            : LLAMA_CONTEXT_TYPE_DEFAULT;
        dcparams.n_ctx = llama_n_ctx(st.ctx);
        dcparams.n_batch = static_cast<uint32_t>(safe_batch);
        dcparams.n_ubatch = static_cast<uint32_t>(safe_batch);
        dcparams.n_seq_max = 1;
        dcparams.n_rs_seq = static_cast<uint32_t>(
            spec_kind == COMMON_SPECULATIVE_TYPE_DRAFT_MTP ? 0 : draft_max);
        dcparams.n_outputs_max = static_cast<uint32_t>(
            spec_kind == COMMON_SPECULATIVE_TYPE_DRAFT_MTP ? 1 : safe_batch);
        dcparams.n_outputs_max_per_seq = dcparams.n_outputs_max;
        dcparams.n_threads = safe_threads;
        dcparams.n_threads_batch = safe_threads;
        dcparams.offload_kqv = false;
        dcparams.op_offload = false;
        dcparams.ctx_other = st.ctx;
        dcparams.abort_callback = EngineState::abort_cb;
        dcparams.abort_callback_data = &st;
        st.ctx_dft = llama_init_from_model(st.model_dft, dcparams);
        if (st.ctx_dft == nullptr) {
            return fail_load("spec_draft_ctx_failed", "Could not create native draft context");
        }
        const auto draft_rm_type = common_context_can_seq_rm(st.ctx_dft);
        const bool draft_rollback_ok = draft_rm_type == COMMON_CONTEXT_SEQ_RM_TYPE_PART ||
            (draft_rm_type == COMMON_CONTEXT_SEQ_RM_TYPE_RS &&
             llama_n_rs_seq(st.ctx_dft) >= static_cast<uint32_t>(draft_max));
        if (!draft_rollback_ok) {
            return fail_load("spec_draft_ctx_failed", "Native draft context cannot roll back rejected tokens");
        }

        common_params_speculative sparams;
        sparams.types = { spec_kind };
        sparams.draft.n_max = draft_max;
        sparams.draft.n_min = 0;
        sparams.draft.p_min = 0.0f;
        sparams.draft.backend_sampling = false;
        sparams.draft.probabilistic = false;
        sparams.draft.ctx_tgt = st.ctx;
        sparams.draft.ctx_dft = st.ctx_dft;
        try {
            st.spec = common_speculative_init(sparams, 1);
        } catch (const std::exception & exc) {
            return fail_load("spec_init_failed", exc.what());
        }
        if (st.spec == nullptr || common_speculative_n_max(st.spec) < draft_max) {
            return fail_load("spec_init_failed", "Native speculative decoding did not initialize");
        }
        st.spec_kind = spec_kind;
        st.spec_n_max = draft_max;
        if (spec_kind == COMMON_SPECULATIVE_TYPE_DRAFT_MTP) {
            st.mtp_n_embd_out = llama_model_n_embd_out(st.model);
        }
    }

    st.batch = common_batch(st.ctx);
    const auto t1 = std::chrono::steady_clock::now();
    st.load_ms = std::chrono::duration_cast<std::chrono::milliseconds>(t1 - t0).count();

    LOGI("Loaded model %s (draft=%s, n_ctx=%d, n_batch=%d, n_threads=%d, n_gpu_layers=%d, load_ms=%lld)",
         path.c_str(), want_spec ? draft_path.c_str() : "none", st.n_ctx, st.n_batch,
         st.n_threads, st.n_gpu_layers, static_cast<long long>(st.load_ms));
    return string_to_c(st.build_info_locked().dump_safe());
    ARES_GUARD_END
}

ARES_LLAMA_API char * ares_llama_model_info(void) {
    ARES_GUARD_BEGIN
    auto & st = engine();
    std::lock_guard<std::mutex> lk(st.lifecycle_mu);
    return string_to_c(st.build_info_locked().dump_safe());
    ARES_GUARD_END
}

ARES_LLAMA_API char * ares_llama_format_chat(const char * c_messages_json, int32_t enable_thinking_i) {
    ARES_GUARD_BEGIN
    const std::string messages_json = cstr_to_string(c_messages_json);
    const bool enable_thinking = enable_thinking_i != 0;
    auto & st = engine();
    std::lock_guard<std::mutex> lk(st.lifecycle_mu);
    if (st.model == nullptr || st.ctx == nullptr || st.templates == nullptr) {
        return string_to_c(json_error("not_loaded", "Model is not loaded"));
    }
    try {
        auto chat_params = st.apply_template_locked(messages_json, enable_thinking);
        const std::string rendered = chat_params.prompt.str();
        const llama_vocab * vocab = llama_model_get_vocab(st.model);
        const auto tokens = common_tokenize(vocab, rendered, /*add_special*/ true, /*parse_special*/ true);
        common_json obj = common_json::object();
        obj["ok"] = true;
        obj["rendered_prompt"] = sanitize_utf8(rendered);
        obj["prompt_tokens"] = static_cast<int32_t>(tokens.size());
        obj["n_ctx"] = st.n_ctx;
        obj["supports_enable_thinking"] = common_chat_templates_support_enable_thinking(st.templates.get());
        obj["enable_thinking"] = enable_thinking;
        return string_to_c(obj.dump_safe());
    } catch (const std::exception & exc) {
        return string_to_c(json_error("template_error", exc.what()));
    }
    ARES_GUARD_END
}

ARES_LLAMA_API char * ares_llama_begin_generation(
    const char * c_messages_json,
    int32_t max_tokens,
    int32_t output_reserve,
    float temperature,
    float top_p,
    int32_t enable_thinking_i,
    int32_t seed,
    const char * c_stops_json
) {
    // Copy inputs before claiming so allocation failures cannot strand the claim.
    std::string messages_json;
    std::string stops_json;
    try {
        messages_json = cstr_to_string(c_messages_json);
        stops_json = cstr_to_string(c_stops_json);
    } catch (...) {
        return string_to_c(json_error("internal_error", "failed to copy inputs"));
    }
    const bool enable_thinking = enable_thinking_i != 0;

    auto & st = engine();

    // Non-blocking atomic claim so overlapping calls fail fast with "busy".
    bool expected = false;
    if (!st.generating.compare_exchange_strong(expected, true, std::memory_order_acq_rel)) {
        return string_to_c(json_error("busy", "Another generation is already in progress"));
    }

    auto release_generation_claim = [&st]() {
        st.active.reset();
        st.generating.store(false, std::memory_order_release);
        st.gen_done_cv.notify_all();
    };

    try {
        std::string rendered_prompt;
        std::vector<llama_token> prompt_tokens;
        std::vector<std::string> all_stops;
        int32_t n_ctx = 0;
        int32_t n_batch = 0;
        bool supports_thinking = false;

        {
            std::lock_guard<std::mutex> lk(st.lifecycle_mu);
            if (st.model == nullptr || st.ctx == nullptr || st.templates == nullptr) {
                release_generation_claim();
                return string_to_c(json_error("not_loaded", "Model is not loaded"));
            }

            st.cancel_requested.store(false, std::memory_order_release);
            st.active.reset();
            st.active.t_start = std::chrono::steady_clock::now();

            auto chat_params = st.apply_template_locked(messages_json, enable_thinking);
            rendered_prompt = chat_params.prompt.str();
            all_stops = chat_params.additional_stops;
            supports_thinking = common_chat_templates_support_enable_thinking(st.templates.get());

            if (!stops_json.empty()) {
                common_json parsed_stops = common_json::parse(stops_json);
                if (parsed_stops.is_array()) {
                    for (size_t i = 0; i < parsed_stops.size(); ++i) {
                        std::string s = parsed_stops[i].get<std::string>();
                        if (!s.empty()) {
                            all_stops.push_back(std::move(s));
                        }
                    }
                }
            }

            const llama_vocab * vocab = llama_model_get_vocab(st.model);
            prompt_tokens = common_tokenize(vocab, rendered_prompt, /*add_special*/ true, /*parse_special*/ true);
            n_ctx = st.n_ctx;
            n_batch = st.n_batch;

            const int32_t n_prompt = static_cast<int32_t>(prompt_tokens.size());
            const int32_t req_max = std::max<int32_t>(1, max_tokens);
            const int32_t reserve = std::max<int32_t>(1, std::min<int32_t>(output_reserve > 0 ? output_reserve : req_max, n_ctx));

            // Strict context budget check: NEVER silently truncate system prompt/messages/tools.
            if (n_prompt == 0) {
                release_generation_claim();
                return string_to_c(json_error("empty_prompt", "Rendered prompt produced 0 tokens"));
            }
            if (n_prompt + reserve > n_ctx) {
                release_generation_claim();
                common_json err = common_json::object();
                err["ok"] = false;
                err["error_code"] = "context_length_exceeded";
                err["error"] = "Rendered prompt plus output reserve exceeds configured context window (no silent truncation)";
                err["prompt_tokens"] = n_prompt;
                err["output_reserve"] = reserve;
                err["n_ctx"] = n_ctx;
                return string_to_c(err.dump_safe());
            }

            const int32_t effective_max = std::min<int32_t>(req_max, n_ctx - n_prompt);

            // Reset KV cache cleanly for this completion request.
            llama_memory_clear(llama_get_memory(st.ctx), true);
            if (st.ctx_dft != nullptr) {
                llama_memory_clear(llama_get_memory(st.ctx_dft), true);
            }
            if (st.spec != nullptr && st.spec_kind == COMMON_SPECULATIVE_TYPE_DRAFT_MTP) {
                std::vector<uint8_t> zeros(static_cast<size_t>(st.mtp_n_embd_out) * sizeof(float), 0);
                common_speculative_set_state(st.spec, 0, zeros);
            }

            // Configure sampler.
            common_params_sampling sparams;
            sparams.temp = temperature;
            sparams.top_p = top_p;
            sparams.seed = (seed < 0) ? LLAMA_DEFAULT_SEED : static_cast<uint32_t>(seed);

            st.active.sampler = common_sampler_init(st.model, sparams);
            if (st.active.sampler == nullptr) {
                release_generation_claim();
                return string_to_c(json_error("sampler_init_failed", "common_sampler_init failed"));
            }

            // Prefill prompt in chunks of n_batch, honoring cancel_requested between and inside batches.
            for (int32_t i = 0; i < n_prompt; i += n_batch) {
                if (st.cancel_requested.load(std::memory_order_acquire)) {
                    release_generation_claim();
                    common_json obj = common_json::object();
                    obj["ok"] = false;
                    obj["error_code"] = "cancelled";
                    obj["cancelled"] = true;
                    obj["prompt_tokens"] = n_prompt;
                    obj["n_ctx"] = n_ctx;
                    return string_to_c(obj.dump_safe());
                }
                const int32_t cur = std::min<int32_t>(n_prompt - i, n_batch);
                st.batch.clear();
                for (int32_t j = 0; j < cur; ++j) {
                    const bool want_logits = (i + j == n_prompt - 1);
                    st.batch.add(prompt_tokens[static_cast<size_t>(i + j)], i + j, 0, want_logits);
                }
                const int rc = llama_process(st.ctx, LLAMA_PROCESS_TYPE_DECODE, st.batch.get());
                if (rc != 0) {
                    const bool was_cancelled = st.cancel_requested.load(std::memory_order_acquire);
                    release_generation_claim();
                    if (was_cancelled) {
                        common_json obj = common_json::object();
                        obj["ok"] = false;
                        obj["error_code"] = "cancelled";
                        obj["cancelled"] = true;
                        obj["prompt_tokens"] = n_prompt;
                        obj["n_ctx"] = n_ctx;
                        return string_to_c(obj.dump_safe());
                    }
                    return string_to_c(json_error("prefill_failed", "llama_process failed during prefill with code " + std::to_string(rc)));
                }
                if (st.spec != nullptr && !common_speculative_process(st.spec, st.batch)) {
                    const bool was_cancelled = st.cancel_requested.load(std::memory_order_acquire);
                    release_generation_claim();
                    if (was_cancelled) {
                        common_json obj = common_json::object();
                        obj["ok"] = false;
                        obj["error_code"] = "cancelled";
                        obj["cancelled"] = true;
                        return string_to_c(obj.dump_safe());
                    }
                    return string_to_c(json_error("spec_prefill_failed", "Native draft prefill failed"));
                }
            }

            if (st.spec != nullptr) {
                common_speculative_begin(st.spec, 0, prompt_tokens);
            }
            st.active.spec_prompt_anchor = prompt_tokens;
            st.active.chat_params = std::make_shared<common_chat_params>(std::move(chat_params));
            st.active.cur_pos = n_prompt;
            st.active.prompt_tokens = n_prompt;
            st.active.completion_tokens = 0;
            st.active.max_tokens = effective_max;
            st.active.n_ctx = n_ctx;
            st.active.finished = false;
            st.active.stop_strings = std::move(all_stops);
            st.active.t_prefill_done = std::chrono::steady_clock::now();

            const int64_t prefill_ms = std::chrono::duration_cast<std::chrono::milliseconds>(
                st.active.t_prefill_done - st.active.t_start).count();

            common_json ok = common_json::object();
            ok["ok"] = true;
            ok["prompt_tokens"] = n_prompt;
            ok["n_ctx"] = n_ctx;
            ok["output_reserve"] = reserve;
            ok["effective_max_tokens"] = effective_max;
            ok["prefill_ms"] = prefill_ms;
            ok["rendered_prompt_chars"] = static_cast<int32_t>(rendered_prompt.size());
            ok["supports_enable_thinking"] = supports_thinking;
            ok["enable_thinking"] = enable_thinking;
            ok["backend"] = st.n_gpu_layers != 0 ? "llama.cpp-metal" : "llama.cpp-cpu";
            ok["speculative_enabled"] = st.spec != nullptr;
            ok["speculative_type"] = st.spec != nullptr ? common_speculative_type_to_str(st.spec_kind) : "";
            ok["speculative_n_max"] = st.spec_n_max;
            return string_to_c(ok.dump_safe());
        }
    } catch (const std::exception & exc) {
        release_generation_claim();
        return string_to_c(json_error("begin_failed", exc.what()));
    } catch (...) {
        release_generation_claim();
        return string_to_c(json_error("begin_failed", "unknown native exception"));
    }
}

ARES_LLAMA_API char * ares_llama_next_delta(void) {
    ARES_GUARD_BEGIN
    auto & st = engine();
    if (!st.generating.load(std::memory_order_acquire)) {
        return string_to_c(json_error("not_generating", "No active generation"));
    }

    std::lock_guard<std::mutex> lk(st.lifecycle_mu);
    if (st.model == nullptr || st.ctx == nullptr || st.active.sampler == nullptr) {
        return string_to_c(json_error("not_loaded", "Model context unavailable"));
    }

    auto make_step_json = [&](const std::string & text, bool done, const std::string & finish_reason, bool cancelled) {
        const auto now = std::chrono::steady_clock::now();
        const int64_t total_ms = std::chrono::duration_cast<std::chrono::milliseconds>(now - st.active.t_start).count();
        const int64_t decode_ms = std::chrono::duration_cast<std::chrono::milliseconds>(now - st.active.t_prefill_done).count();
        common_json obj = common_json::object();
        obj["ok"] = true;
        obj["text"] = sanitize_utf8(text);
        obj["done"] = done;
        obj["finish_reason"] = finish_reason;
        obj["cancelled"] = cancelled;
        obj["prompt_tokens"] = st.active.prompt_tokens;
        obj["completion_tokens"] = st.active.completion_tokens;
        obj["decode_ms"] = decode_ms;
        obj["total_ms"] = total_ms;
        obj["speculative_enabled"] = st.spec != nullptr;
        obj["spec_drafted_tokens"] = st.active.spec_drafted_tokens;
        obj["spec_accepted_tokens"] = st.active.spec_accepted_tokens;
        if (done && st.active.chat_params != nullptr) {
            try {
                const auto & applied = *st.active.chat_params;
                const auto parsed = common_chat_peg_parse(
                    applied.parser,
                    common_chat_input(st.active.raw_generated_text),
                    false,
                    common_chat_parser_params(applied));
                obj["parsed_content"] = sanitize_utf8(parsed.content);
                obj["reasoning_content"] = sanitize_utf8(parsed.reasoning_content);
                common_json calls = common_json::array();
                for (size_t i = 0; i < parsed.tool_calls.size(); ++i) {
                    const auto & call = parsed.tool_calls[i];
                    common_json item = common_json::object();
                    item["id"] = call.id.empty() ? "call_" + std::to_string(i) : call.id;
                    item["type"] = "function";
                    item["function"] = {
                        {"name", call.name},
                        {"arguments", call.arguments},
                    };
                    calls.push_back(std::move(item));
                }
                obj["tool_calls"] = std::move(calls);
            } catch (const std::exception & exc) {
                obj["tool_parse_error"] = sanitize_utf8(exc.what());
            }
        }
        return obj.dump_safe();
    };

    if (st.active.finished) {
        return string_to_c(make_step_json("", true, "stop", false));
    }

    if (st.cancel_requested.load(std::memory_order_acquire)) {
        st.active.finished = true;
        std::string tail = std::move(st.active.pending_utf8);
        st.active.pending_utf8.clear();
        return string_to_c(make_step_json(tail, true, "cancelled", true));
    }

    if (st.active.completion_tokens >= st.active.max_tokens ||
        (st.active.cur_pos >= st.active.n_ctx && st.active.spec_ready_tokens.empty())) {
        st.active.finished = true;
        std::string tail = std::move(st.active.pending_utf8);
        st.active.pending_utf8.clear();
        return string_to_c(make_step_json(tail, true, "length", false));
    }

    const llama_vocab * vocab = llama_model_get_vocab(st.model);

    auto refill_spec_tokens = [&]() -> std::string {
        if (st.spec == nullptr || !st.active.spec_ready_tokens.empty()) return "";
        if (st.active.spec_last_tok == LLAMA_TOKEN_NULL) {
            const llama_token first = common_sampler_sample(st.active.sampler, st.ctx, -1);
            common_sampler_accept(st.active.sampler, first, true);
            st.active.spec_last_tok = first;
            st.active.spec_prompt_anchor.push_back(first);
            st.active.spec_ready_tokens.push_back(first);
            return "";
        }
        if (st.active.cur_pos >= st.active.n_ctx) return "";

        st.active.spec_draft.clear();
        const int32_t max_by_ctx = st.active.n_ctx - st.active.cur_pos - 1;
        const int32_t max_by_gen = st.active.max_tokens - st.active.completion_tokens - 1;
        const int32_t n_draft = std::max<int32_t>(0, std::min({st.spec_n_max, max_by_ctx, max_by_gen}));
        if (n_draft > 0) {
            auto & dp = common_speculative_get_draft_params(st.spec, 0);
            dp.drafting = true;
            dp.n_max = n_draft;
            dp.pos0 = st.active.cur_pos;
            dp.id_last = st.active.spec_last_tok;
            dp.prompt = &st.active.spec_prompt_anchor;
            dp.result = &st.active.spec_draft;
            dp.result_q = nullptr;
            common_speculative_draft(st.spec);
            if (!llama_memory_seq_rm(llama_get_memory(st.ctx_dft), 0, st.active.cur_pos, -1)) {
                return "spec_draft_rollback_failed";
            }
            if (st.cancel_requested.load(std::memory_order_acquire)) return "cancelled";
        }

        st.batch.clear();
        st.batch.add(st.active.spec_last_tok, st.active.cur_pos, 0, true);
        for (size_t i = 0; i < st.active.spec_draft.size(); ++i) {
            st.batch.add(st.active.spec_draft[i], st.active.cur_pos + 1 + static_cast<int32_t>(i), 0, true);
        }
        const int rc = llama_process(st.ctx, LLAMA_PROCESS_TYPE_DECODE, st.batch.get());
        if (rc != 0) {
            return st.cancel_requested.load(std::memory_order_acquire) ? "cancelled" : "decode_failed";
        }
        if (!common_speculative_process(st.spec, st.batch)) {
            return st.cancel_requested.load(std::memory_order_acquire) ? "cancelled" : "spec_process_failed";
        }

        if (st.active.spec_draft.empty()) {
            const llama_token next = common_sampler_sample(st.active.sampler, st.ctx, 0);
            common_sampler_accept(st.active.sampler, next, true);
            st.active.cur_pos += 1;
            st.active.spec_last_tok = next;
            st.active.spec_prompt_anchor.push_back(next);
            st.active.spec_ready_tokens.push_back(next);
            return "";
        }

        std::vector<int> idxs(st.active.spec_draft.size() + 1);
        std::iota(idxs.begin(), idxs.end(), 0);
        const auto accepted = common_sampler_sample_and_accept_n(
            st.active.sampler, st.ctx, idxs, st.active.spec_draft);
        if (accepted.empty()) return "spec_verify_failed";
        const auto n_accepted = static_cast<uint16_t>(accepted.size() - 1);
        common_speculative_accept(st.spec, 0, n_accepted);
        st.active.spec_drafted_tokens += static_cast<int64_t>(st.active.spec_draft.size());
        st.active.spec_accepted_tokens += static_cast<int64_t>(n_accepted);
        st.active.cur_pos += static_cast<int32_t>(accepted.size());
        if (n_accepted < st.active.spec_draft.size()) {
            if (!llama_memory_seq_rm(llama_get_memory(st.ctx), 0, st.active.cur_pos, -1) ||
                !llama_memory_seq_rm(llama_get_memory(st.ctx_dft), 0, st.active.cur_pos, -1)) {
                return "spec_verify_rollback_failed";
            }
        }
        st.active.spec_last_tok = accepted.back();
        st.active.spec_prompt_anchor.insert(
            st.active.spec_prompt_anchor.end(), accepted.begin(), accepted.end());
        for (const llama_token token : accepted) st.active.spec_ready_tokens.push_back(token);
        return "";
    };

    // Sample up to 4 tokens in one JNI call only when buffering incomplete multi-byte UTF-8;
    // normally emits 1 token per call for responsive streaming and fast cancellation.
    for (int sub = 0; sub < 4; ++sub) {
        if (st.cancel_requested.load(std::memory_order_acquire)) {
            st.active.finished = true;
            std::string tail = std::move(st.active.pending_utf8);
            st.active.pending_utf8.clear();
            return string_to_c(make_step_json(tail, true, "cancelled", true));
        }

        llama_token tok = LLAMA_TOKEN_NULL;
        if (st.spec != nullptr) {
            const std::string spec_error = refill_spec_tokens();
            if (spec_error == "cancelled") {
                st.active.finished = true;
                std::string tail = std::move(st.active.pending_utf8);
                st.active.pending_utf8.clear();
                return string_to_c(make_step_json(tail, true, "cancelled", true));
            }
            if (!spec_error.empty()) {
                st.active.finished = true;
                return string_to_c(json_error(spec_error, "Native speculative decoding failed"));
            }
            if (st.active.spec_ready_tokens.empty()) {
                st.active.finished = true;
                std::string tail = std::move(st.active.pending_utf8);
                st.active.pending_utf8.clear();
                return string_to_c(make_step_json(tail, true, "length", false));
            }
            tok = st.active.spec_ready_tokens.front();
            st.active.spec_ready_tokens.pop_front();
        } else {
            tok = common_sampler_sample(st.active.sampler, st.ctx, -1);
            common_sampler_accept(st.active.sampler, tok, true);
        }

        if (llama_vocab_is_eog(vocab, tok)) {
            st.active.finished = true;
            std::string tail = std::move(st.active.pending_utf8);
            st.active.pending_utf8.clear();
            return string_to_c(make_step_json(tail, true, "stop", false));
        }

        const std::string piece = common_token_to_piece(vocab, tok, /*special*/ false);
        st.active.raw_generated_text.append(piece);
        st.active.pending_utf8.append(piece);
        st.active.completion_tokens += 1;

        // Decode this sampled token into KV cache so next step has updated logits.
        if (st.spec == nullptr && st.active.completion_tokens < st.active.max_tokens && st.active.cur_pos < st.active.n_ctx) {
            st.batch.clear();
            st.batch.add(tok, st.active.cur_pos, 0, true);
            const int rc = llama_process(st.ctx, LLAMA_PROCESS_TYPE_DECODE, st.batch.get());
            if (rc != 0) {
                st.active.finished = true;
                const bool was_cancelled = st.cancel_requested.load(std::memory_order_acquire);
                std::string tail = std::move(st.active.pending_utf8);
                st.active.pending_utf8.clear();
                if (was_cancelled) {
                    return string_to_c(make_step_json(tail, true, "cancelled", true));
                }
                return string_to_c(json_error("decode_failed", "llama_process failed during decode with code " + std::to_string(rc)));
            }
            st.active.cur_pos += 1;
        }

        const size_t ready_len = valid_utf8_prefix_len(st.active.pending_utf8, false);
        if (ready_len > 0) {
            std::string emitted = st.active.pending_utf8.substr(0, ready_len);
            st.active.pending_utf8.erase(0, ready_len);

            // Check additional/user stop sequences against rolling tail.
            st.active.generated_tail.append(emitted);
            if (st.active.generated_tail.size() > 128) {
                st.active.generated_tail.erase(0, st.active.generated_tail.size() - 128);
            }
            for (const auto & stop : st.active.stop_strings) {
                if (!stop.empty()) {
                    const size_t pos = st.active.generated_tail.find(stop);
                    if (pos != std::string::npos) {
                        st.active.finished = true;
                        // Trim any stop string suffix from this emitted delta.
                        const size_t stop_in_emitted = emitted.find(stop);
                        if (stop_in_emitted != std::string::npos) {
                            emitted.erase(stop_in_emitted);
                        }
                        return string_to_c(make_step_json(emitted, true, "stop", false));
                    }
                }
            }

            const bool hit_limit = (st.active.completion_tokens >= st.active.max_tokens ||
                                    (st.active.cur_pos >= st.active.n_ctx && st.active.spec_ready_tokens.empty()));
            if (hit_limit) {
                st.active.finished = true;
                return string_to_c(make_step_json(emitted, true, "length", false));
            }
            return string_to_c(make_step_json(emitted, false, "", false));
        }

        if (st.active.completion_tokens >= st.active.max_tokens ||
        (st.active.cur_pos >= st.active.n_ctx && st.active.spec_ready_tokens.empty())) {
            st.active.finished = true;
            std::string tail = std::move(st.active.pending_utf8);
            st.active.pending_utf8.clear();
            return string_to_c(make_step_json(tail, true, "length", false));
        }
    }

    // Still waiting for remaining continuation bytes of a multi-byte UTF-8 sequence.
    return string_to_c(make_step_json("", false, "", false));
    ARES_GUARD_END
}

ARES_LLAMA_API char * ares_llama_end_generation(void) {
    ARES_GUARD_BEGIN
    auto & st = engine();
    {
        std::lock_guard<std::mutex> lk(st.lifecycle_mu);
        st.active.reset();
        st.cancel_requested.store(false, std::memory_order_release);
    }
    st.generating.store(false, std::memory_order_release);
    st.gen_done_cv.notify_all();

    common_json obj = common_json::object();
    obj["ok"] = true;
    return string_to_c(obj.dump_safe());
    ARES_GUARD_END
}

ARES_LLAMA_API void ares_llama_cancel(void) {
    auto & st = engine();
    st.cancel_requested.store(true, std::memory_order_release);
}

ARES_LLAMA_API char * ares_llama_unload(void) {
    ARES_GUARD_BEGIN
    auto & st = engine();
    std::unique_lock<std::mutex> lk(st.lifecycle_mu);
    st.unload_locked(lk);
    return string_to_c(st.build_info_locked().dump_safe());
    ARES_GUARD_END
}

ARES_LLAMA_API void ares_llama_free(char * p) {
    std::free(p);
}

ARES_LLAMA_API const char * ares_llama_build_info(void) {
    return "{\"ok\":true"
           ",\"engine\":\"ares_llama_c\""
           ",\"abi_version\":1"
           ",\"llama_commit\":\"" ARES_LLAMA_COMMIT "\""
           ",\"metal\":" ARES_LLAMA_METAL_JSON
           ",\"platform\":\"" ARES_LLAMA_PLATFORM "\""
           "}";
}

}  // extern "C"
