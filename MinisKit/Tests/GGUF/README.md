# Tests/GGUF — 真 GGUF 推理桥的验收

这里有两层验证，都针对**真实 llama.cpp**（`ggml-org/llama.cpp` b13544 的官方 xcframework），没有任何模拟输出。

| 文件 | 作用 | 需要什么 |
| --- | --- | --- |
| `gguf-contract.test.mjs` | 源码契约：固定版本/checksum、C ABI 完整性、b13544 新旧 API 选择、Swift 公开 API 与线程模型、无联网/无假输出 | 只要 `node`（可在任意机器/iSH 里跑） |
| `host_check.mm` | 真跑桥：错误路径 + （给模型时）模板、贪心解码、确定性、停止/clear_stop、UTF-8 完整性 | macOS + Xcode 命令行工具 + 已解压的 xcframework；可选真实 GGUF 模型 |
| `../GGUFEngine` 本身 | `MinisKit/Core/GGUFEngine.swift` 在 app target 里随 `xcodegen generate && xcodebuild` 一起编译 | macOS + Xcode（CI） |

## 1. 契约测试（随时可跑）

```bash
# 在 MinisKit/ 工程目录
node --test Tests/GGUF/*.test.mjs
```

## 2. 主机侧真推理验收（macOS）

```bash
cd MinisKit
bash LLMBuild/prepare-llama.sh            # 下载/校验/解压到 MinisKit/Resources/LLama/llama.xcframework

SLICE=MinisKit/Resources/LLama/llama.xcframework/macos-arm64_x86_64
clang++ -std=c++17 -fobjc-arc -O1 \
  -F "$SLICE" -framework llama -framework Metal -framework Foundation -framework Accelerate \
  -Wl,-rpath,"$PWD/$SLICE" \
  MinisKit/Alpine/LumoGGUF.mm Tests/GGUF/host_check.mm -o /tmp/lumo-gguf-host

# 只跑错误路径（无需模型）：
/tmp/lumo-gguf-host

# 真推理（建议 0.5–2B 的 Q4_K_M / Q4_0 小模型，例如 Qwen2.5-0.5B-Instruct-Q4_K_M.gguf）：
LUMO_GGUF_MODEL="$HOME/Models/qwen2.5-0.5b-instruct-q4_k_m.gguf" /tmp/lumo-gguf-host
```

期望：末尾打印 `== PASS ==`，退出码 0；真推理时还能看到 `describe:`（llama.cpp 版本、n_ctx、模板有无、metal on/off）与模板化后的提示词，并断言两次贪心输出完全一致、UTF-8 合法、增量拼接等于全文。

说明：
- `LUMO_GGUF_LOG=1` 打开 llama.cpp 日志（默认静默，只走 stderr）。
- macOS 切片与 iOS 切片同一份源码/同一版本，主机验收足以证明桥的调用顺序与内存生命周期正确；iOS 端再用 Xcode 构建 + 真机跑一次 `GGUFEngine.shared`。
- **本地 iSH 没有 Swift/Xcode 工具链**：`.mm` 已用 g++ 14 对着 b13544 的 `llama.h/ggml*.h` 做 `-fsyntax-only -Wall -Wextra` 检查（0 警告 0 错误），`LumoGGUF.h` 用 gcc `-std=c11 -fsyntax-only` 通过；Swift 与 ObjC++/ARC 那部分只能在 macOS 的 CI/本机 Xcode 里最终编译验证，本地无法完成 —— 报告里已明确标注这一点，没有把“未编译”说成“已通过”。
