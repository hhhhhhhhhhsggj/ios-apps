//  LumoGGUF.mm
//  MinisKit — llama.cpp GGUF 真实推理桥（C++ 实现，C ABI 见 LumoGGUF.h）。
//
//  对应 llama.cpp b13544（ggml-org/llama.cpp，release 资产 llama-b13544-xcframework.zip）。
//  该版本的批量接口是 llama_batch_ext_* + llama_process(ctx, LLAMA_PROCESS_TYPE_DECODE, batch)，
//  采样是 llama_sampler_sample(chain, ctx, -1)，与本文件一致（对齐上游 examples/simple/simple.cpp）。
//
//  线程模型：本文件不做任何加锁以外的调度；generate 会长时间阻塞，调用方必须放在专属后台串行队列。
//  唯一可跨线程调用的是 lumo_gguf_request_stop（原子标志，也被注册为实例级 abort_callback）。
//  不抓取、不上传、不写文件、不打印用户提示或生成内容。

#include "LumoGGUF.h"

#include <llama/llama.h>

#include <algorithm>
#include <atomic>
#include <chrono>
#include <cmath>
#include <cstdio>
#include <cstring>
#include <memory>
#include <mutex>
#include <new>
#include <string>
#include <thread>
#include <vector>

namespace {

// MARK: - 日志

std::atomic<bool> g_log_enabled{false};

void lumo_log_callback(enum ggml_log_level level, const char * text, void * /*user_data*/) {
    if (level == GGML_LOG_LEVEL_NONE || text == nullptr) {
        return;
    }
    if (!g_log_enabled.load(std::memory_order_relaxed)) {
        return;
    }
    fputs(text, stderr);
}

// MARK: - 后端初始化（进程内一次）

std::once_flag g_backend_once;

void lumo_ensure_backend() {
    std::call_once(g_backend_once, []() {
        llama_log_set(&lumo_log_callback, nullptr);
        ggml_log_set(&lumo_log_callback, nullptr);
        llama_backend_init();
        // 静态链接时这是空操作；动态后端构建里负责注册 Metal/CPU 等设备。
        ggml_backend_load_all();
    });
}

bool lumo_detect_gpu_device() {
    lumo_ensure_backend();
    const size_t count = ggml_backend_dev_count();
    for (size_t i = 0; i < count; ++i) {
        ggml_backend_dev_t dev = ggml_backend_dev_get(i);
        if (dev == nullptr) {
            continue;
        }
        const enum ggml_backend_dev_type type = ggml_backend_dev_type(dev);
        if (type == GGML_BACKEND_DEVICE_TYPE_GPU || type == GGML_BACKEND_DEVICE_TYPE_IGPU) {
            return true;
        }
    }
    return false;
}

// MARK: - 小工具

void lumo_set_error(char * buffer, size_t size, const char * message) {
    if (buffer == nullptr || size == 0) {
        return;
    }
    if (message == nullptr) {
        message = "";
    }
    snprintf(buffer, size, "%s", message);
}

int32_t lumo_auto_threads() {
    unsigned hw = std::thread::hardware_concurrency();
    if (hw == 0) {
        hw = 2;
    }
    // 只给一半核心（且最多 4 个）：留出性能余量给前台/解码后处理，也压低峰值功耗与内存带宽。
    int t = static_cast<int>(hw / 2);
    return std::max(1, std::min(t, 4));
}

// 返回从开头起完整 UTF-8 序列的字节数；末尾被 token 切开的多字节字符会留下等下一个片段。
size_t lumo_utf8_complete_prefix(const std::string & s) {
    const size_t n = s.size();
    size_t i = 0;
    while (i < n) {
        const unsigned char c = static_cast<unsigned char>(s[i]);
        size_t len = 0;
        if (c < 0x80) {
            len = 1;
        } else if ((c & 0xE0) == 0xC0) {
            len = 2;
        } else if ((c & 0xF0) == 0xE0) {
            len = 3;
        } else if ((c & 0xF8) == 0xF0) {
            len = 4;
        } else {
            // 非法起始字节：原样放行一个字节，避免卡死。
            i += 1;
            continue;
        }
        if (i + len > n) {
            break; // 不完整尾字节，留给下一个片段
        }
        bool ok = true;
        for (size_t k = 1; k < len; ++k) {
            if ((static_cast<unsigned char>(s[i + k]) & 0xC0) != 0x80) {
                ok = false;
                break;
            }
        }
        if (!ok) {
            i += 1;
            continue;
        }
        i += len;
    }
    return i;
}

} // namespace

// MARK: - 会话

struct lumo_gguf_session {
    lumo_gguf_config cfg{};
    llama_model * model = nullptr;
    llama_context * ctx = nullptr;
    const llama_vocab * vocab = nullptr;
    llama_batch_ext * batch = nullptr;
    std::string chat_template;   // 模型内置模板（原样），空表示没有
    bool has_chat_template = false;
    bool use_metal = false;
    uint32_t n_ctx = 0;
    uint32_t n_batch = 0;
    int32_t n_threads = 0;
    std::atomic<bool> stop{false};
    std::string pending_utf8;    // 被 token 切开、还没凑成完整字符的尾字节
};

namespace {

bool lumo_abort_callback(void * data) {
    auto * s = static_cast<lumo_gguf_session *>(data);
    return s != nullptr && s->stop.load(std::memory_order_relaxed);
}

std::string lumo_format_prompt_internal(const lumo_gguf_session * s,
                                        const char * user_text,
                                        size_t user_length) {
    const std::string content(user_text, user_length);

    auto apply = [&content](const char * tmpl) -> std::string {
        llama_chat_message msg;
        msg.role = "user";
        msg.content = content.c_str();
        size_t cap = std::max<size_t>(256, content.size() * 2 + 256);
        std::vector<char> buf(cap, 0);
        int32_t n = llama_chat_apply_template(tmpl, &msg, 1, true, buf.data(),
                                              static_cast<int32_t>(buf.size()));
        if (n < 0) {
            return std::string(); // 模板无法识别 / 不支持的 jinja
        }
        if (static_cast<size_t>(n) >= buf.size()) {
            buf.assign(static_cast<size_t>(n) + 1, 0);
            n = llama_chat_apply_template(tmpl, &msg, 1, true, buf.data(),
                                          static_cast<int32_t>(buf.size()));
            if (n < 0 || static_cast<size_t>(n) >= buf.size()) {
                return std::string();
            }
        }
        if (n == 0) {
            return std::string();
        }
        return std::string(buf.data(), static_cast<size_t>(n));
    };

    // 1) 模型内置模板（GGUF tokenizer.chat_template）。
    if (s->has_chat_template) {
        std::string out = apply(s->chat_template.c_str());
        if (!out.empty()) {
            return out;
        }
    }
    // 2) 内置模板名回退：llama.cpp 的检测表里 "chatml" 是精确名字，几乎所有现代指令微调模型都认。
    {
        std::string out = apply("chatml");
        if (!out.empty()) {
            return out;
        }
    }
    // 3) 最后兜底：纯文本补全格式，不注入任何角色标记。
    return content + "\n";
}

int32_t lumo_tokenize(lumo_gguf_session * s, const std::string & text, bool add_special,
                      std::vector<llama_token> & out) {
    out.clear();
    const int32_t text_len = static_cast<int32_t>(text.size());
    if (text_len <= 0) {
        return 0;
    }
    // 传入 NULL/0 时 llama_tokenize 返回 -(所需 token 数)。
    const int32_t need = -llama_tokenize(s->vocab, text.data(), text_len, nullptr, 0,
                                         add_special, true);
    if (need <= 0) {
        return need; // 0 或负错误
    }
    out.resize(static_cast<size_t>(need));
    const int32_t got = llama_tokenize(s->vocab, text.data(), text_len, out.data(), need,
                                       add_special, true);
    if (got < 0) {
        out.clear();
        return got;
    }
    out.resize(static_cast<size_t>(got));
    return got;
}

llama_sampler * lumo_build_sampler(const lumo_gguf_session * s) {
    llama_sampler_chain_params params = llama_sampler_chain_default_params();
    params.no_perf = true;
    llama_sampler * chain = llama_sampler_chain_init(params);
    if (chain == nullptr) {
        return nullptr;
    }
    const lumo_gguf_config & c = s->cfg;

    if (!(c.temperature > 0.0f) || !std::isfinite(c.temperature)) {
        // temperature <= 0：确定性贪心，连惩罚都不上（保证同一输入同一输出，便于测试）。
        llama_sampler_chain_add(chain, llama_sampler_init_greedy());
        return chain;
    }
    if (c.repeat_penalty > 0.0f && c.repeat_penalty != 1.0f && c.repeat_last_n > 0) {
        const int32_t n_vocab = llama_vocab_n_tokens(s->vocab);
        if (n_vocab > 0) {
            llama_sampler_chain_add(chain, llama_sampler_init_penalties(
                n_vocab, c.repeat_last_n, c.repeat_penalty, 0.0f, 0.0f));
        }
    }
    if (c.top_k > 0) {
        llama_sampler_chain_add(chain, llama_sampler_init_top_k(static_cast<int32_t>(c.top_k)));
    }
    if (c.top_p > 0.0f && c.top_p < 1.0f) {
        llama_sampler_chain_add(chain, llama_sampler_init_top_p(c.top_p, 1));
    }
    llama_sampler_chain_add(chain, llama_sampler_init_temp(c.temperature));
    llama_sampler_chain_add(chain, llama_sampler_init_dist(c.seed));
    return chain;
}

void lumo_destroy_session(lumo_gguf_session * s) {
    if (s == nullptr) {
        return;
    }
    if (s->batch != nullptr) {
        llama_batch_ext_free(s->batch);
        s->batch = nullptr;
    }
    if (s->ctx != nullptr) {
        llama_free(s->ctx);
        s->ctx = nullptr;
    }
    if (s->model != nullptr) {
        llama_model_free(s->model);
        s->model = nullptr;
    }
    s->vocab = nullptr;
    delete s;
}

// 把一个 UTF-8 片段并入待发缓冲，只把凑完整的前缀吐给回调。
void lumo_emit_bytes(lumo_gguf_session * s,
                     const char * bytes,
                     size_t length,
                     lumo_gguf_token_callback on_token,
                     void * context) {
    if (s == nullptr || length == 0) {
        return;
    }
    s->pending_utf8.append(bytes, length);
    const size_t ready = lumo_utf8_complete_prefix(s->pending_utf8);
    if (ready == 0) {
        return;
    }
    on_token(context, s->pending_utf8.data(), ready);
    s->pending_utf8.erase(0, ready);
}

void lumo_flush_pending(lumo_gguf_session * s,
                        lumo_gguf_token_callback on_token,
                        void * context) {
    if (s->pending_utf8.empty()) {
        return;
    }
    // 结尾残留 < 4 字节的残片：原样交出，由上层按替换字符处理（比静默丢字诚实）。
    on_token(context, s->pending_utf8.data(), s->pending_utf8.size());
    s->pending_utf8.clear();
}

} // namespace

// MARK: - C ABI

extern "C" {

lumo_gguf_config lumo_gguf_default_config(void) {
    lumo_gguf_config c{};
    c.n_ctx = 2048;
    c.n_batch = 128;
    c.n_threads = 0;          // 自动
    c.n_gpu_layers = -1;      // 自动（有 Metal 才用）
    c.max_tokens = 256;
    c.max_seconds = 180;
    c.temperature = 0.7f;
    c.top_p = 0.9f;
    c.top_k = 40;
    c.repeat_penalty = 1.1f;
    c.repeat_last_n = 64;
    c.seed = LLAMA_DEFAULT_SEED;
    c.flags = LUMO_GGUF_FLAG_MMAP | LUMO_GGUF_FLAG_METAL | LUMO_GGUF_FLAG_SILENT;
    return c;
}

const char * lumo_gguf_version(void) {
    lumo_ensure_backend();
    return llama_version();
}

bool lumo_gguf_metal_available(void) {
    return lumo_detect_gpu_device();
}

void lumo_gguf_set_logging(bool enabled) {
    g_log_enabled.store(enabled, std::memory_order_relaxed);
}

lumo_gguf_session * lumo_gguf_open(const char * model_path,
                                   const lumo_gguf_config * config,
                                   char * error,
                                   size_t error_size) {
    if (model_path == nullptr || config == nullptr || model_path[0] == '\0') {
        lumo_set_error(error, error_size, "参数非法：缺少模型路径");
        return nullptr;
    }
    lumo_ensure_backend();

    // 先做便宜的检查，错误信息尽量可操作，但不泄露无关信息。
    FILE * probe = fopen(model_path, "rb");
    if (probe == nullptr) {
        lumo_set_error(error, error_size, "无法打开模型文件（不存在或不可读）");
        return nullptr;
    }
    char magic[4] = {0, 0, 0, 0};
    const size_t got = fread(magic, 1, 4, probe);
    fclose(probe);
    if (got != 4 || memcmp(magic, "GGUF", 4) != 0) {
        lumo_set_error(error, error_size, "不是有效的 GGUF 模型文件");
        return nullptr;
    }

    auto * s = new (std::nothrow) lumo_gguf_session();
    if (s == nullptr) {
        lumo_set_error(error, error_size, "内存不足：无法创建会话");
        return nullptr;
    }
    s->cfg = *config;
    s->stop.store(false);

    lumo_gguf_config & cfg = s->cfg;
    const bool gpu_present = lumo_detect_gpu_device();
    const bool want_metal = (cfg.flags & LUMO_GGUF_FLAG_METAL) != 0 && gpu_present;
    s->use_metal = want_metal;

    // 线程：显式值夹到 1…8；自动值取硬件并发的一半（最多 4），给前台留余量。
    int32_t threads = cfg.n_threads > 0 ? cfg.n_threads : lumo_auto_threads();
    threads = std::max<int32_t>(1, std::min<int32_t>(threads, 8));
    s->n_threads = threads;

    // 统一钳制预算，避免上层给个离谱值把手机打爆。
    uint32_t n_ctx = cfg.n_ctx == 0 ? 2048u : cfg.n_ctx;
    n_ctx = std::max<uint32_t>(256u, std::min<uint32_t>(n_ctx, 32768u));
    uint32_t n_batch = cfg.n_batch == 0 ? 128u : cfg.n_batch;
    n_batch = std::max<uint32_t>(16u, std::min<uint32_t>(n_batch, n_ctx));
    cfg.n_ctx = n_ctx;
    cfg.n_batch = n_batch;
    cfg.n_threads = threads;

    // 权重加载：mmap 让文件页可被系统回收，明显降低进程常驻峰值。
    llama_model_params mp = llama_model_default_params();
    if (cfg.n_gpu_layers < 0) {
        mp.n_gpu_layers = want_metal ? 99999 : 0;
    } else {
        mp.n_gpu_layers = want_metal ? cfg.n_gpu_layers : 0;
    }
    mp.load_mode = (cfg.flags & LUMO_GGUF_FLAG_MMAP) != 0 ? LLAMA_LOAD_MODE_MMAP
                                                           : LLAMA_LOAD_MODE_NONE;
    mp.check_tensors = false;
    mp.vocab_only = false;
    mp.use_extra_bufts = false; // iOS 上不启用额外的权重重排缓冲，省一份内存
    s->model = llama_model_load_from_file(model_path, mp);
    if (s->model == nullptr) {
        lumo_set_error(error, error_size, "模型加载失败（可能内存不足、量化类型不支持或文件不完整）");
        lumo_destroy_session(s);
        return nullptr;
    }

    if (!llama_model_has_decoder(s->model)) {
        lumo_set_error(error, error_size, "该 GGUF 没有可解码的语言模型（例如仅编码器的嵌入模型）");
        lumo_destroy_session(s);
        return nullptr;
    }
    if (llama_model_has_encoder(s->model)) {
        // 编码器-解码器（如 T5）需要额外的 encode 阶段，不在本桥支持范围；明确拒绝而不是给出错误输出。
        lumo_set_error(error, error_size, "暂不支持编码器-解码器结构的 GGUF 模型");
        lumo_destroy_session(s);
        return nullptr;
    }

    if (const char * tmpl = llama_model_chat_template(s->model, nullptr)) {
        if (tmpl[0] != '\0') {
            s->chat_template = tmpl;
            s->has_chat_template = true;
        }
    }
    s->vocab = llama_model_get_vocab(s->model);
    if (s->vocab == nullptr) {
        lumo_set_error(error, error_size, "模型词表不可用");
        lumo_destroy_session(s);
        return nullptr;
    }

    // 上下文：单序列、受限批与 ubatch，把计算缓冲区压到最小可用。
    llama_context_params cp = llama_context_default_params();
    cp.n_ctx = n_ctx;
    cp.n_batch = n_batch;
    cp.n_ubatch = std::min<uint32_t>(n_batch, 128u);
    cp.n_seq_max = 1;
    cp.n_threads = threads;
    cp.n_threads_batch = threads;
    cp.no_perf = true;
    cp.embeddings = false;
    cp.offload_kqv = want_metal;
    if (cfg.flags & LUMO_GGUF_FLAG_KV_Q8) {
        cp.type_k = GGML_TYPE_Q8_0;
        cp.type_v = GGML_TYPE_Q8_0;
        cp.flash_attn_type = LLAMA_FLASH_ATTN_TYPE_ENABLED; // 量化 V 缓存要求 flash attention
    } else {
        cp.type_k = GGML_TYPE_F16;
        cp.type_v = GGML_TYPE_F16;
        cp.flash_attn_type = (cfg.flags & LUMO_GGUF_FLAG_FLASH_ATTN) != 0
                                 ? LLAMA_FLASH_ATTN_TYPE_ENABLED
                                 : LLAMA_FLASH_ATTN_TYPE_AUTO;
    }
    cp.abort_callback = &lumo_abort_callback;
    cp.abort_callback_data = s;

    s->ctx = llama_init_from_model(s->model, cp);
    if (s->ctx == nullptr) {
        char msg[160];
        snprintf(msg, sizeof(msg),
                 "创建推理上下文失败（上下文 %u token 可能超出可用内存；请换更小的量化或更短的上下文）",
                 n_ctx);
        lumo_set_error(error, error_size, msg);
        lumo_destroy_session(s);
        return nullptr;
    }
    // 以运行时真实值回填（个别模型会把 n_ctx 向上取整）。
    s->n_ctx = llama_n_ctx(s->ctx);
    s->n_batch = n_batch;
    if (s->n_ctx == 0) {
        s->n_ctx = n_ctx;
    }

    s->batch = llama_batch_ext_init(s->ctx);
    if (s->batch == nullptr) {
        lumo_set_error(error, error_size, "无法创建推理批次缓冲（内存不足）");
        lumo_destroy_session(s);
        return nullptr;
    }
    llama_memory_clear(llama_get_memory(s->ctx), true);
    s->pending_utf8.clear();

    if (error != nullptr && error_size > 0) {
        error[0] = '\0';
    }
    return s;
}

void lumo_gguf_close(lumo_gguf_session * session) {
    lumo_destroy_session(session);
}

void lumo_gguf_request_stop(lumo_gguf_session * session) {
    if (session == nullptr) {
        return;
    }
    session->stop.store(true, std::memory_order_relaxed);
}

void lumo_gguf_clear_stop(lumo_gguf_session * session) {
    if (session == nullptr) {
        return;
    }
    session->stop.store(false, std::memory_order_relaxed);
}

void lumo_gguf_update_config(lumo_gguf_session * session,
                             const lumo_gguf_config * config) {
    if (session == nullptr || config == nullptr) {
        return;
    }
    // 只覆盖生成期字段；上下文布局字段已由 open 固化，可安全复用模型。
    session->cfg.max_tokens = config->max_tokens;
    session->cfg.max_seconds = config->max_seconds;
    session->cfg.temperature = config->temperature;
    session->cfg.top_p = config->top_p;
    session->cfg.top_k = config->top_k;
    session->cfg.repeat_penalty = config->repeat_penalty;
    session->cfg.repeat_last_n = config->repeat_last_n;
    session->cfg.seed = config->seed;
}

int32_t lumo_gguf_describe(const lumo_gguf_session * session, char * buffer, size_t buffer_size) {
    if (session == nullptr || buffer == nullptr || buffer_size == 0) {
        return LUMO_GGUF_ERR_ARGUMENT;
    }
    char desc[160] = {0};
    llama_model_desc(session->model, desc, sizeof(desc));
    const uint64_t bytes = llama_model_size(session->model);
    const int32_t train_ctx = llama_model_n_ctx_train(session->model);
    const char * tmpl_state = session->has_chat_template ? "model" : "fallback(chatml)";
    const char * kv_state = (session->cfg.flags & LUMO_GGUF_FLAG_KV_Q8) != 0 ? "q8_0" : "f16";
    const int32_t needed = snprintf(
        buffer, buffer_size,
        "llama.cpp %s | %s | %.1f MiB | n_ctx=%u | n_batch=%u | train_ctx=%d | threads=%d | "
        "metal=%s | template=%s | kv=%s",
        llama_version(), desc, static_cast<double>(bytes) / (1024.0 * 1024.0),
        session->n_ctx, session->n_batch, train_ctx, session->n_threads,
        session->use_metal ? "on" : "off", tmpl_state, kv_state);
    return needed < 0 ? LUMO_GGUF_ERR_INTERNAL : needed;
}

int32_t lumo_gguf_format_prompt(const lumo_gguf_session * session,
                                const char * user_text,
                                size_t user_length,
                                char * buffer,
                                size_t buffer_size) {
    if (session == nullptr || user_text == nullptr || buffer == nullptr || buffer_size == 0) {
        return LUMO_GGUF_ERR_ARGUMENT;
    }
    const std::string prompt = lumo_format_prompt_internal(session, user_text, user_length);
    if (prompt.empty()) {
        return LUMO_GGUF_ERR_INTERNAL;
    }
    const size_t copy = std::min(prompt.size(), buffer_size - 1);
    memcpy(buffer, prompt.data(), copy);
    buffer[copy] = '\0';
    return static_cast<int32_t>(prompt.size());
}

int32_t lumo_gguf_generate(lumo_gguf_session * s,
                           const char * user_text,
                           size_t user_length,
                           lumo_gguf_token_callback on_token,
                           void * context,
                           char * error,
                           size_t error_size) {
    if (s == nullptr || s->ctx == nullptr || s->batch == nullptr ||
        user_text == nullptr || on_token == nullptr) {
        lumo_set_error(error, error_size, "参数非法：会话或回调为空");
        return LUMO_GGUF_ERR_ARGUMENT;
    }
    if (user_length == 0) {
        lumo_set_error(error, error_size, "输入为空");
        return LUMO_GGUF_ERR_ARGUMENT;
    }
    if (error != nullptr && error_size > 0) {
        error[0] = '\0';
    }
    // 不在入口复位 stop：停止位由调用方用 lumo_gguf_clear_stop() 在开跑前清理，
    // 这样“加载途中/刚开跑时按下停止”不会被 generate 自己抹掉。
    if (s->stop.load(std::memory_order_relaxed)) {
        lumo_set_error(error, error_size, "已停止");
        return LUMO_GGUF_ERR_CANCELED;
    }
    s->pending_utf8.clear();

    // 1) 模板 → 提示词文本。
    std::string prompt = lumo_format_prompt_internal(s, user_text, user_length);
    if (prompt.empty()) {
        lumo_set_error(error, error_size, "提示词构建失败");
        return LUMO_GGUF_ERR_INTERNAL;
    }

    // 2) 分词。add_special = true 让模板开头需要的 BOS 由模型自己决定。
    std::vector<llama_token> tokens;
    int32_t n_prompt = lumo_tokenize(s, prompt, true, tokens);
    if (n_prompt <= 0 || tokens.empty()) {
        lumo_set_error(error, error_size, "提示分词失败（词表不受支持或提示超出范围）");
        return LUMO_GGUF_ERR_TOKENIZE;
    }

    // 3) 预算：本地 Agent 的 system/tool/history 可能比小模型上下文更长。
    // 保留尾部（当前用户问题和最近工具结果），按字符安全裁剪后重新分词，
    // 只有仍无法容纳时才返回明确错误，不再让 6494 token 直接撞上 2048。
    const uint32_t n_ctx = s->n_ctx;
    const uint32_t reserve = std::min<uint32_t>(static_cast<uint32_t>(std::max<uint32_t>(64u, s->cfg.max_tokens)), n_ctx / 3u);
    const uint32_t prompt_limit = n_ctx > reserve + 32u ? n_ctx - reserve : n_ctx - 1u;
    if (static_cast<uint32_t>(n_prompt) > prompt_limit) {
        size_t keep = std::max<size_t>(256, prompt.size() * static_cast<size_t>(prompt_limit) / static_cast<size_t>(std::max(1, n_prompt)));
        for (int attempt = 0; attempt < 5 && static_cast<uint32_t>(n_prompt) > prompt_limit; ++attempt) {
            keep = std::max<size_t>(128, keep * 3 / 4);
            size_t start = prompt.size() > keep ? prompt.size() - keep : 0;
            // begin on a UTF-8 leading byte (never cut through a multibyte character).
            while (start < prompt.size() &&
                   (static_cast<unsigned char>(prompt[start]) & 0xC0) == 0x80) {
                ++start;
            }
            const size_t end = lumo_utf8_complete_prefix(prompt.substr(start));
            std::string candidate = prompt.substr(start, end);
            std::vector<llama_token> retryTokens;
            const int32_t retryCount = lumo_tokenize(s, candidate, true, retryTokens);
            if (retryCount > 0 && !retryTokens.empty()) {
                prompt = std::move(candidate);
                tokens = std::move(retryTokens);
                n_prompt = retryCount;
            } else {
                break;
            }
        }
    }
    if (static_cast<uint32_t>(n_prompt) > prompt_limit) {
        char msg[160];
        snprintf(msg, sizeof(msg), "输入过长：裁剪后提示约 %d token，仍超过上下文窗口 %u", n_prompt, n_ctx);
        lumo_set_error(error, error_size, msg);
        return LUMO_GGUF_ERR_PROMPT_TOO_LONG;
    }

    // 提示与新 token 必须共同装入 n_ctx。
    if (static_cast<uint32_t>(n_prompt) >= n_ctx) {
        char msg[128];
        snprintf(msg, sizeof(msg), "输入过长：提示约 %d token，超过上下文窗口 %u", n_prompt, n_ctx);
        lumo_set_error(error, error_size, msg);
        return LUMO_GGUF_ERR_PROMPT_TOO_LONG;
    }
    const uint32_t want_new = s->cfg.max_tokens == 0 ? 256u : s->cfg.max_tokens;
    uint32_t max_new = std::min<uint32_t>(want_new, n_ctx - static_cast<uint32_t>(n_prompt));
    if (max_new == 0) {
        lumo_set_error(error, error_size, "上下文窗口已被提示占满，无法生成");
        return LUMO_GGUF_ERR_PROMPT_TOO_LONG;
    }

    // 4) 每次生成用全新的采样器链（无跨轮状态残留）。
    std::unique_ptr<llama_sampler, decltype(&llama_sampler_free)> sampler(
        lumo_build_sampler(s), &llama_sampler_free);
    if (!sampler) {
        lumo_set_error(error, error_size, "无法创建采样器");
        return LUMO_GGUF_ERR_INTERNAL;
    }
    llama_sampler_reset(sampler.get());

    // 5) 清空 KV，从头算。
    llama_memory_clear(llama_get_memory(s->ctx), true);

    const auto t_start = std::chrono::steady_clock::now();
    auto timed_out = [&]() -> bool {
        if (s->cfg.max_seconds == 0) {
            return false;
        }
        const auto elapsed = std::chrono::duration_cast<std::chrono::seconds>(
                                 std::chrono::steady_clock::now() - t_start)
                                 .count();
        return elapsed >= static_cast<long long>(s->cfg.max_seconds);
    };

    // 6) 提示分块送进解码器；只有最后一块的最后一个 token 要 logits。
    uint32_t n_past = 0;
    const uint32_t chunk_cap = std::max<uint32_t>(1u, s->n_batch);
    const uint32_t n_prompt_u = static_cast<uint32_t>(n_prompt);

    while (n_past < n_prompt_u) {
        if (s->stop.load(std::memory_order_relaxed)) {
            lumo_set_error(error, error_size, "已停止");
            return LUMO_GGUF_ERR_CANCELED;
        }
        const uint32_t take = std::min<uint32_t>(chunk_cap, n_prompt_u - n_past);

        llama_batch_ext_clear(s->batch);
        for (uint32_t i = 0; i < take; ++i) {
            const int32_t idx = llama_batch_ext_add_token(s->batch, 0, tokens[n_past + i]);
            if (idx < 0) {
                lumo_set_error(error, error_size, "构建推理批次失败");
                return LUMO_GGUF_ERR_INTERNAL;
            }
            const llama_pos pos = static_cast<llama_pos>(n_past + i);
            llama_batch_ext_set_pos(s->batch, idx, &pos);
        }
        // 每块都只要最后一个 token 的 logits：既保证批次里总有输出（避免空输出批次），
        // 又让最终采样（idx = -1）正好落在最后一块的最后一个提示 token 上。
        llama_batch_ext_set_output_logits(s->batch, static_cast<int32_t>(take) - 1, true);

        const int32_t rc = llama_process(s->ctx, LLAMA_PROCESS_TYPE_DECODE, s->batch);
        if (rc != 0) {
            if (s->stop.load(std::memory_order_relaxed)) {
                // abort_callback 触发的返回码不是真正的解码失败：按“用户停止”上报，
                // 上层据此把已生成内容（此处为空）正常收尾，而不是抛推理错误。
                lumo_set_error(error, error_size, "已停止");
                return LUMO_GGUF_ERR_CANCELED;
            }
            char msg[128];
            snprintf(msg, sizeof(msg), "处理提示失败（llama_process 返回 %d，可能上下文/内存不足）", rc);
            lumo_set_error(error, error_size, msg);
            return LUMO_GGUF_ERR_DECODE;
        }
        n_past += take;
    }

    // 7) 逐 token 采样 → 解码成本 → 回调 → 把新 token 送回解码器。
    uint32_t n_generated = 0;
    int32_t status = LUMO_GGUF_OK;
    while (true) {
        if (s->stop.load(std::memory_order_relaxed)) {
            break;
        }
        if (n_generated >= max_new) {
            break;
        }
        if (n_past >= n_ctx) {
            break; // 上下文用满：正常收尾
        }
        if (timed_out()) {
            break; // 墙钟保护：正常收尾，保留已生成内容
        }

        const llama_token id = llama_sampler_sample(sampler.get(), s->ctx, -1);
        if (id == LLAMA_TOKEN_NULL) {
            lumo_set_error(error, error_size, "采样得到无效 token");
            status = LUMO_GGUF_ERR_DECODE;
            break;
        }
        if (llama_vocab_is_eog(s->vocab, id)) {
            break;
        }

        // token → 字节片段（可能只是半个多字节汉字，交给 lumo_emit_bytes 拼）。
        char piece[256];
        int32_t plen = llama_token_to_piece(s->vocab, id, piece, static_cast<int32_t>(sizeof(piece)),
                                            0, true);
        if (plen < 0) {
            std::vector<char> big(static_cast<size_t>(-plen) + 1);
            plen = llama_token_to_piece(s->vocab, id, big.data(), static_cast<int32_t>(big.size()),
                                        0, true);
            if (plen < 0) {
                lumo_set_error(error, error_size, "token 转文本失败");
                status = LUMO_GGUF_ERR_DECODE;
                break;
            }
            lumo_emit_bytes(s, big.data(), static_cast<size_t>(plen), on_token, context);
        } else if (plen > 0) {
            lumo_emit_bytes(s, piece, static_cast<size_t>(plen), on_token, context);
        }
        n_generated += 1;

        // 下一个输入就是刚采到的 token。
        llama_batch_ext_clear(s->batch);
        const int32_t idx = llama_batch_ext_add_token(s->batch, 0, id);
        if (idx < 0) {
            lumo_set_error(error, error_size, "构建推理批次失败");
            status = LUMO_GGUF_ERR_INTERNAL;
            break;
        }
        const llama_pos pos = static_cast<llama_pos>(n_past);
        llama_batch_ext_set_pos(s->batch, idx, &pos);
        llama_batch_ext_set_output_logits(s->batch, idx, true);
        const int32_t rc = llama_process(s->ctx, LLAMA_PROCESS_TYPE_DECODE, s->batch);
        if (rc != 0) {
            if (s->stop.load(std::memory_order_relaxed)) {
                // 停止请求被 abort_callback 截断当前解码：当作正常收尾，保留已生成的文本。
                break;
            }
            char msg[128];
            snprintf(msg, sizeof(msg), "生成中断（llama_process 返回 %d）", rc);
            lumo_set_error(error, error_size, msg);
            status = LUMO_GGUF_ERR_DECODE;
            break;
        }
        n_past += 1;
    }

    lumo_flush_pending(s, on_token, context);
    return status;
}

} // extern "C"
