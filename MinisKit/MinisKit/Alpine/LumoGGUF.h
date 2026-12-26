//  LumoGGUF.h
//  MinisKit — llama.cpp GGUF 真实推理桥的 C ABI（由 LumoGGUF.mm 实现，Swift 经桥接头调用）。
//
//  设计约束：
//   • 纯 C 头，不暴露 llama.h / C++；Swift 只需看到本文件。
//   • 所有输入输出都是 UTF-8；生成的回调只吐“完整的 UTF-8 序列”，多字节字符被 token 切开时由桥缓存。
//   • 单会话：一个 lumo_gguf_session 绑定一个模型 + 一个上下文，不可并发调用 generate。
//   • 内存安全：句柄只能由 Worker 串行队列创建/使用/释放；request_stop 只碰一个原子标志，可从任意线程调用。
//   • 不可用时不伪造：open 失败会给出明确错误文本，绝不返回假结果。
//
//  新增文件：只依赖 MinisKit/Resources/LLama/llama.xcframework（llama.cpp b13544）。

#pragma once

#include <stdbool.h>
#include <stddef.h>
#include <stdint.h>

#if defined(__GNUC__) && !defined(__clang__)
// 本地（非 Apple clang）语法检查用；Xcode 里是 clang 的空值标注关键字。
#ifndef _Nonnull
#define _Nonnull
#endif
#ifndef _Nullable
#define _Nullable
#endif
#endif

#ifdef __cplusplus
extern "C" {
#endif

/// 不透明会话句柄：一个已加载模型 + 一个推理上下文（含 KV 缓存）。
typedef struct lumo_gguf_session lumo_gguf_session;

/// 状态码（返回 int32_t，匿名枚举常量便于 Swift 直接当 Int32 使用）。
enum {
    LUMO_GGUF_OK                 =   0, // 正常结束（遇到 EOG、达到 max_tokens、上下文用满、用户停止或超时）
    LUMO_GGUF_ERR_ARGUMENT       =  -1, // 参数非法（空指针、空提示等）
    LUMO_GGUF_ERR_MODEL          =  -2, // 模型文件打不开 / 不是 GGUF / 没有可解码的语言模型 / 加载失败
    LUMO_GGUF_ERR_CONTEXT        =  -3, // 推理上下文创建失败（多为内存不足或上下文过大）
    LUMO_GGUF_ERR_TOKENIZE       =  -4, // 提示分词失败
    LUMO_GGUF_ERR_PROMPT_TOO_LONG=  -5, // 提示本身已超出上下文窗口
    LUMO_GGUF_ERR_DECODE         =  -6, // 解码/采样失败
    LUMO_GGUF_ERR_CANCELED       =  -7, // 提示处理阶段被停止（尚未产出任何 token）
    LUMO_GGUF_ERR_INTERNAL       =  -8  // 其它内部错误
};

/// 内存/设备策略位（lumo_gguf_config.flags）。
enum {
    LUMO_GGUF_FLAG_MMAP        = 1 << 0, // 权重走 mmap（文件页可回收，降低常驻内存与 jetsam 风险）
    LUMO_GGUF_FLAG_METAL       = 1 << 1, // 检测到 Metal GPU 设备时把可卸载的层放到 GPU
    LUMO_GGUF_FLAG_FLASH_ATTN  = 1 << 2, // 开启 flash attention（省 KV/计算显存；AUTO 之外显式打开）
    LUMO_GGUF_FLAG_KV_Q8       = 1 << 3, // KV 缓存用 Q8_0 而不是 F16（约省一半 KV，需要 flash attention）
    LUMO_GGUF_FLAG_SILENT      = 1 << 4  // 屏蔽 llama.cpp 的日志输出
};

/// 一次会话的预算与采样参数。一律先用 lumo_gguf_default_config() 再改需要的字段。
typedef struct lumo_gguf_config {
    uint32_t n_ctx;          // 上下文窗口 token 数；0 = 2048。上限由桥钳到 [256, 32768]
    uint32_t n_batch;        // 单次 llama_process 的 token 上限；0 = 128（也限制提示分块大小）
    int32_t  n_threads;      // 计算线程；<= 0 = 自动（硬件并发度的一半，夹到 1…4）
    int32_t  n_gpu_layers;   // 放到 GPU 的层数；< 0 = 自动（有 Metal 则全部），0 = 纯 CPU
    uint32_t max_tokens;     // 最多生成的新 token；0 = 256
    uint32_t max_seconds;    // 单次生成的墙钟上限（秒），防止卡死；0 = 不限
    float    temperature;    // <= 0 用贪心解码
    float    top_p;          // (0, 1]；1 = 不截断
    uint32_t top_k;          // 0 = 不截断
    float    repeat_penalty; // 1.0 = 关闭
    int32_t  repeat_last_n;  // 重复惩罚回看窗口；0 = 关闭
    uint32_t seed;           // 0xFFFFFFFF = 随机种子
    uint32_t flags;          // LUMO_GGUF_FLAG_* 位掩码
} lumo_gguf_config;

/// 增量回调：bytes 是本次新增的完整 UTF-8 片段（不保证 NUL 结尾）。
typedef void (*lumo_gguf_token_callback)(void * _Nullable context,
                                         const char * _Nonnull bytes,
                                         size_t length);

/// 默认配置（低内存取向：2048 上下文、128 批、自动线程、有 Metal 就用、mmap、贪心以外的常规采样参数）。
lumo_gguf_config lumo_gguf_default_config(void);

/// llama.cpp 版本字符串（例如 "b13544 (xxxx)"）；静态常量，无需释放。
const char * _Nonnull lumo_gguf_version(void);

/// 当前进程是否存在可用的 Metal/GPU 后端设备。首次调用会初始化 ggml 后端。
bool lumo_gguf_metal_available(void);

/// 运行期开关 llama.cpp 日志（默认关闭；只写 stderr，不含任何凭据）。
void lumo_gguf_set_logging(bool enabled);

/// 加载模型并建上下文。失败返回 NULL，并把可读的原因写进 error（UTF-8，允许传 NULL/0）。
/// 反直觉但重要：这里不调用 stop 标志复位之外的用户回调，全程阻塞，必须在后台队列调用。
lumo_gguf_session * _Nullable lumo_gguf_open(const char * _Nonnull model_path,
                                             const lumo_gguf_config * _Nonnull config,
                                             char * _Nullable error,
                                             size_t error_size);

/// 释放模型/上下文/采样器/批缓存。调用方必须保证此刻没有线程在 generate 或 request_stop 里持有的指针上奔跑。
void lumo_gguf_close(lumo_gguf_session * _Nullable session);

/// 请求停止当前生成（线程安全，只写一个原子标志；可在 generate 之前或期间任意线程调用）。
void lumo_gguf_request_stop(lumo_gguf_session * _Nonnull session);

/// 清除停止标志，为下一次生成做准备（open 之后默认是“未停止”）。
/// 与 request_stop 的顺序约定：先清再核对，避免加载/开跑之间的停止请求被吞掉。
void lumo_gguf_clear_stop(lumo_gguf_session * _Nonnull session);

/// 更新不改变上下文布局的采样/时间预算；用于复用已加载权重，避免仅改温度就重载模型。
/// 必须在 generate 前由同一后台串行队列调用。
void lumo_gguf_update_config(lumo_gguf_session * _Nonnull session,
                             const lumo_gguf_config * _Nonnull config);

/// 写入一行会话描述（llama 版本、模型描述、n_ctx、训练上下文、模板有无、是否 Metal、实际线程数）。
/// 返回值：需要的字节数（不含结尾 NUL）；buffer_size 不足时内容被截断但仍以 NUL 结尾。
int32_t lumo_gguf_describe(const lumo_gguf_session * _Nonnull session,
                           char * _Nonnull buffer,
                           size_t buffer_size);

/// 用模型内置聊天模板（不可用时依次回退 chatml → 纯文本补全格式）把纯文本用户输入包成提示词，
/// 方便测试与排查，不触碰 KV。返回值同 describe（需要的字节数，>=0；失败为负的错误码）。
int32_t lumo_gguf_format_prompt(const lumo_gguf_session * _Nonnull session,
                                const char * _Nonnull user_text,
                                size_t user_length,
                                char * _Nonnull buffer,
                                size_t buffer_size);

/// 同步生成（阻塞，放在后台串行队列调用）。用户纯文本 user_text 由桥内部套模板。
/// 每个新增文本片段经 on_token 回调；返回值是 LUMO_GGUF_OK 或负的错误码（错误详情写入 error）。
int32_t lumo_gguf_generate(lumo_gguf_session * _Nonnull session,
                           const char * _Nonnull user_text,
                           size_t user_length,
                           lumo_gguf_token_callback _Nonnull on_token,
                           void * _Nullable context,
                           char * _Nullable error,
                           size_t error_size);

#ifdef __cplusplus
}
#endif
