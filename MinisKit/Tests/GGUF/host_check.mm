// host_check.mm — 真推理桥的主机侧验收（macOS 上编译运行；用 xcframework 里的 macOS 切片 + 真实 GGUF 模型）。
//
// 它不是单元测试的替身，而是直接调用 MinisKit/Alpine/LumoGGUF.mm 的 C ABI：
//   1) 错误路径：模型不存在 / 不是 GGUF → 明确 NULL + 可读错误文本；
//   2) 可选的真实生成（设 LUMO_GGUF_MODEL=/path/model.gguf）：描述、提示词模板、贪心解码、停止、确定性；
//   3) 没有模型时也在错误路径全部通过后以 0 退出（打印 SKIP），不伪造推理结果。
//
// 编译运行步骤见 Tests/GGUF/README.md。

#include "../../MinisKit/Alpine/LumoGGUF.h"

#include <cstdio>
#include <cstdlib>
#include <cstring>
#include <string>
#include <vector>

static int g_failures = 0;

#define CHECK(cond, what)                                                              \
    do {                                                                               \
        if (!(cond)) {                                                                 \
            fprintf(stderr, "FAIL: %s (%s:%d)\n", what, __FILE__, __LINE__);           \
            ++g_failures;                                                              \
        } else {                                                                       \
            printf("ok: %s\n", what);                                                  \
        }                                                                              \
    } while (0)

struct Collector {
    std::string text;
    std::vector<std::string> deltas;
};

static void on_token(void * context, const char * bytes, size_t length) {
    auto * collector = static_cast<Collector *>(context);
    collector->deltas.emplace_back(bytes, length);
    collector->text.append(bytes, length);
}

static bool is_valid_utf8(const std::string & s) {
    const size_t n = s.size();
    size_t i = 0;
    while (i < n) {
        const unsigned char c = static_cast<unsigned char>(s[i]);
        size_t len = 0;
        if (c < 0x80) len = 1;
        else if ((c & 0xE0) == 0xC0) len = 2;
        else if ((c & 0xF0) == 0xE0) len = 3;
        else if ((c & 0xF8) == 0xF0) len = 4;
        else return false;
        if (i + len > n) return false;
        for (size_t k = 1; k < len; ++k) {
            if ((static_cast<unsigned char>(s[i + k]) & 0xC0) != 0x80) return false;
        }
        i += len;
    }
    return true;
}

int main() {
    printf("== LumoGGUF host check ==\n");
    printf("llama.cpp: %s\n", lumo_gguf_version());
    printf("metal device: %s\n", lumo_gguf_metal_available() ? "yes" : "no");

    lumo_gguf_set_logging(std::getenv("LUMO_GGUF_LOG") != nullptr);

    char err[512] = {0};
    lumo_gguf_config cfg = lumo_gguf_default_config();
    CHECK(cfg.n_ctx == 2048 && cfg.n_batch == 128 && cfg.max_tokens == 256, "默认配置（低内存预算）");
    CHECK((cfg.flags & LUMO_GGUF_FLAG_MMAP) != 0 && (cfg.flags & LUMO_GGUF_FLAG_METAL) != 0, "默认启用 mmap + Metal 探测");

    // 1) 不存在
    CHECK(lumo_gguf_open("/nonexistent/lumo-gguf-check.gguf", &cfg, err, sizeof(err)) == nullptr,
          "不存在的模型必须返回 NULL");
    CHECK(err[0] != '\0', "错误文本非空");
    printf("  error: %s\n", err);

    // 2) 不是 GGUF
    const char * junk_path = "/tmp/lumo-gguf-not-a-model.gguf";
    FILE * junk = fopen(junk_path, "wb");
    CHECK(junk != nullptr, "写测试用伪模型文件");
    if (junk != nullptr) {
        fputs("NOTGGUF-0123456789", junk);
        fclose(junk);
        err[0] = '\0';
        CHECK(lumo_gguf_open(junk_path, &cfg, err, sizeof(err)) == nullptr, "非 GGUF 文件必须返回 NULL");
        CHECK(err[0] != '\0', "非 GGUF 错误文本非空");
        printf("  error: %s\n", err);
        remove(junk_path);
    }

    // 3) 参数检查
    Collector collector;
    CHECK(lumo_gguf_generate(nullptr, "x", 1, on_token, &collector, err, sizeof(err)) ==
              LUMO_GGUF_ERR_ARGUMENT, "generate(NULL) 必须报参数错误");
    CHECK(lumo_gguf_format_prompt(nullptr, "x", 1, err, sizeof(err)) == LUMO_GGUF_ERR_ARGUMENT,
          "format_prompt(NULL) 必须报参数错误");
    lumo_gguf_close(nullptr);
    lumo_gguf_request_stop(nullptr);
    lumo_gguf_clear_stop(nullptr);
    CHECK(true, "close/request_stop/clear_stop 容忍 NULL");

    // 4) 可选的真实推理
    const char * model = std::getenv("LUMO_GGUF_MODEL");
    if (model == nullptr || model[0] == '\0') {
        printf("SKIP: 未设置 LUMO_GGUF_MODEL，只完成了错误路径检查\n");
        printf("== %s ==\n", g_failures == 0 ? "PASS" : "FAIL");
        return g_failures == 0 ? 0 : 1;
    }

    cfg.temperature = 0.0f;  // 贪心：两次结果必须一致，便于断言
    cfg.max_tokens = 96;
    cfg.n_ctx = 2048;
    cfg.n_batch = 128;
    cfg.n_threads = 0;       // 自动（≤4）
    cfg.flags |= LUMO_GGUF_FLAG_SILENT;

    err[0] = '\0';
    lumo_gguf_session * session = lumo_gguf_open(model, &cfg, err, sizeof(err));
    if (session == nullptr) {
        fprintf(stderr, "FAIL: 模型加载失败：%s\n", err);
        return 1;
    }
    CHECK(session != nullptr, "真实模型加载成功");

    char info[512] = {0};
    lumo_gguf_describe(session, info, sizeof(info));
    printf("  describe: %s\n", info);
    CHECK(strstr(info, "n_ctx=") != nullptr && strstr(info, "template=") != nullptr, "describe 输出完整");

    std::string prompt = "用一句话介绍你自己。";
    std::string formatted(2048, '\0');
    const int32_t needed = lumo_gguf_format_prompt(session, prompt.c_str(), prompt.size(),
                                                   formatted.data(), formatted.size() - 1);
    CHECK(needed > 0, "提示词模板可用");
    formatted.resize(static_cast<size_t>(needed > 0 ? needed : 0));
    printf("  formatted prompt (%d bytes):\n%s\n", needed, formatted.c_str());
    CHECK(formatted.find(prompt) != std::string::npos, "模板结果包含用户原文（纯文本）");

    Collector run1;
    err[0] = '\0';
    int32_t status = lumo_gguf_generate(session, prompt.c_str(), prompt.size(), on_token, &run1, err, sizeof(err));
    CHECK(status == LUMO_GGUF_OK, "第一次生成返回 OK");
    if (status != LUMO_GGUF_OK) {
        fprintf(stderr, "  generate error: %s\n", err);
    }
    printf("  generated %zu deltas, %zu bytes\n", run1.deltas.size(), run1.text.size());
    CHECK(!run1.text.empty() && !run1.deltas.empty(), "生成出真实文本");
    CHECK(is_valid_utf8(run1.text), "拼接结果是合法 UTF-8");
    std::string joined;
    for (const auto & d : run1.deltas) joined += d;
    CHECK(joined == run1.text, "增量片段拼接等于完整文本");

    // 确定性（贪心）
    Collector run2;
    status = lumo_gguf_generate(session, prompt.c_str(), prompt.size(), on_token, &run2, err, sizeof(err));
    CHECK(status == LUMO_GGUF_OK, "第二次生成返回 OK");
    CHECK(run2.text == run1.text, "贪心解码下两次结果一致（无残留 KV/采样状态）");

    // 停止：长输出中途请求停止，应很快正常收尾
    cfg.max_tokens = 512;
    lumo_gguf_session * stopper = lumo_gguf_open(model, &cfg, err, sizeof(err));
    CHECK(stopper != nullptr, "为停止测试再开一个会话");
    if (stopper != nullptr) {
        Collector run3;
        lumo_gguf_request_stop(stopper); // 开跑前就停止：入口即取消，不产出任何 token
        status = lumo_gguf_generate(stopper, prompt.c_str(), prompt.size(), on_token, &run3, err, sizeof(err));
        CHECK(status == LUMO_GGUF_ERR_CANCELED && run3.text.empty(), "预置停止位时生成立即取消");
        lumo_gguf_clear_stop(stopper);
        status = lumo_gguf_generate(stopper, prompt.c_str(), prompt.size(), on_token, &run3, err, sizeof(err));
        CHECK(status == LUMO_GGUF_OK && !run3.text.empty(), "clear_stop 后可正常生成");
        lumo_gguf_close(stopper);
    }

    lumo_gguf_close(session);
    printf("== %s ==\n", g_failures == 0 ? "PASS" : "FAIL");
    return g_failures == 0 ? 0 : 1;
}
