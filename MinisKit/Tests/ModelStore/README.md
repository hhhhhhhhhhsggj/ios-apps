# Tests/ModelStore · Lumo 本地模型市场数据核验

本目录只包含**独立**的验证脚本与自检，不参与 App 目标编译（`project.yml` 只收录 `MinisKit/` 目录）。

| 文件 | 作用 |
| --- | --- |
| `verify_catalog.py` | 联网核验目录里的下载直链（只做元数据 + `Range: bytes=0-3`，**不下载完整模型**） |
| `verified-catalog.json` | 上述脚本的实测输出（时间、revision、大小、SHA-256、HTTP 206 探测结果） |
| `ModelStoreCheck.swift` | 数据层行为自检（目录一致性 / 路径防越界 / 哈希 / 校验发布不覆盖 / 导入去重 / 重启恢复） |

## 1. 实测的 5 个公开无门槛 GGUF（0.5B–3B）

核验时间：**2026-12-20T12:22:40Z**（UTC）。方法：Hugging Face 官方 API 读 `gated/private/license/tree(lfs)`，
再用 `resolve/<commit sha>/<file>` 发 `Range: bytes=0-3`，要求同时满足：

1. `gated=false`、`private=false`（公开、无需登录申请权限）；
2. 直链 HTTP **206**，`Content-Range` 总长 == 元数据大小；
3. 前 4 字节 == `GGUF`（`47475546`）；
4. 响应头 `x-linked-etag` == LFS `sha256`（即下面的 SHA-256，可作端到端校验锚点）。

| 模型 | 仓库（固定 revision） | 文件 | 字节数 | SHA-256 | 许可 |
| --- | --- | --- | ---: | --- | --- |
| Qwen2.5 0.5B Instruct Q4_K_M | `Qwen/Qwen2.5-0.5B-Instruct-GGUF` @ `9217f5db79a29953eb74d5343926648285ec7e67` | `qwen2.5-0.5b-instruct-q4_k_m.gguf` | 491400032 | `74a4da8c9fdbcd15bd1f6d01d621410d31c6fc00986f5eb687824e7b93d7a9db` | Apache-2.0 |
| Qwen3 0.6B Q8_0 | `Qwen/Qwen3-0.6B-GGUF` @ `23749fefcc72300e3a2ad315e1317431b06b590a` | `Qwen3-0.6B-Q8_0.gguf` | 639446688 | `9465e63a22add5354d9bb4b99e90117043c7124007664907259bd16d043bb031` | Apache-2.0 |
| DeepSeek-R1-Distill-Qwen 1.5B Q4_K_M | `unsloth/DeepSeek-R1-Distill-Qwen-1.5B-GGUF` @ `3cb4d15544a2a5e07439592b9a0965b6445fbd34` | `DeepSeek-R1-Distill-Qwen-1.5B-Q4_K_M.gguf` | 1117321312 | `f3bdf9cf31dee4b57ae4e455a1cb0d01b5c2c1b50d72d3112141c195506c2840` | 仓库标注 Apache-2.0；基座 `deepseek-ai/DeepSeek-R1-Distill-Qwen-1.5B` 为 MIT |
| Qwen2.5 1.5B Instruct Q4_K_M | `Qwen/Qwen2.5-1.5B-Instruct-GGUF` @ `91cad51170dc346986eccefdc2dd33a9da36ead9` | `qwen2.5-1.5b-instruct-q4_k_m.gguf` | 1117320736 | `6a1a2eb6d15622bf3c96857206351ba97e1af16c30d7a74ee38970e434e9407e` | Apache-2.0 |
| Qwen2.5 3B Instruct Q4_K_M | `Qwen/Qwen2.5-3B-Instruct-GGUF` @ `7dabda4d13d513e3e842b20f0d435c732f172cbe` | `qwen2.5-3b-instruct-q4_k_m.gguf` | 2104932768 | `626b4a6678b86442240e33df819e00132d3ba7dddfe1cdc4fbb18e0a9615c62d` | **Qwen Research License**（官方 `qwen-research`，仅研究/非商用，商用需另行授权） |

直链形态：`https://huggingface.co/<repo>/resolve/<commit sha>/<file>`，revision 固定 → 内容不可变，可安全断点续传。

### 内存建议（**理论估算，不是真机测试**）

`峰值 ≈ 权重大小 + 上下文 KV 缓存 + 运行时开销`，列在 `LocalModelSpec.peakMemoryMB`（1.1 / 1.4 / 2.2 / 2.2 / 3.3 GB），
并给出建议设备内存下限（4 / 4 / 6 / 6 / 8 GB，设备物理内存低于建议值只提示不阻止）。
未在真机上逐台测速/测内存，真实表现还取决于系统内存压力、可用后台内存与热降频；UI 内也明确写着「理论估算，非真机实测」。

## 2. 下载 / 恢复 / 导入的内部规则

- 目录：`Application Support/LocalModels/`（设置 `isExcludedFromBackup`，不占 iCloud 备份），状态文件 `state.json`。
- 下载中：`<fileName>.part`。暂停只取消请求并保留 `.part`；继续时发 `Range: bytes=<已下载字节>-`，
  严格校验 `206 + Content-Range 起点 == 本地大小 + 总长 == 目录固定值`；服务器回 200（忽略 Range）则截断重下；
  416 直接报错让用户重新开始。重启后 `.part` 自动恢复为「已暂停」；超过目标大小的脏 `.part` 自动丢弃。
- 落盘校验：大小精确相等 + 流式 SHA-256 与固定值一致 + 前 4 字节 `GGUF`，任何一项失败都删除 `.part` 并报错；
  通过后 `moveItem` 原子发布。**任何情况下都不覆盖已存在文件**（同名 / 同内容 / 符号链接均报错，保留用户文件）。
- 下载源：默认 `https://huggingface.co`，可在市场顶部切换为自定义镜像（仅接受 https 根地址，例如 `https://hf-mirror.com`）；
  镜像只替换根地址，仍拼接 `/<repo>/resolve/<commit sha>/<file>`，并且**始终按目录固定的字节数与 SHA-256 校验**，
  不一致就丢弃，不会因为换源而放宽校验。切换源只影响新发起或暂停后继续的下载，正在传输的任务保持原地址；选择会写入 `state.json`。
- 导入：要求扩展名 `.gguf`、文件非空、前 4 字节 `GGUF`、剩余空间 ≥ 大小 + 64 MB；复制到隐藏暂存
  `.import-<uuid>.part` 并按 1 MiB 分块流式计算 SHA-256（源文件不动），随后去重与重名校验后原子发布；
  与目录条目同内容时自动归到该条目固定文件名；重启时清理残留的 `.import-*.part`。
- 并发与内存：默认 `maxConcurrentDownloads = 1`（可传 2），单连接不分片；写盘直接写 URLSession 回调块，
  校验 / 导入用 1 MiB 缓冲，**峰值内存与模型大小无关**（几 MB 级）。
- 路径安全：只接受安全单文件名（拒绝 `..`、`/`、`\`、`:`、NUL、隐藏名、超长名）；`safeChild` 强制父目录等于模型根；
  `isContained` 同时比对字面路径与 `resolvingSymlinksInPath()` 真实路径（兼容 `/var` → `/private/var`），
  符号链接逃逸一律拒绝；删除前再次校验包含关系。
- 网络：直链 `https://huggingface.co/...`，固定 UA、`Accept-Encoding: identity`（保证字节偏移一致）、
  `waitsForConnectivity=true`、请求超时 60s、资源超时 6h；错误映射为中文提示（断网/超时/中断都保留断点）。
  刻意不申请后台传输：App 进后台会挂起，回到前台点「继续」即可从断点续传（不做后台 URLSession 恢复，避免与宿主 AppDelegate 耦合）。

## 3. 运行

```bash
# 联网核验直链（只取元数据 + 4 字节 Range）
python3 Tests/ModelStore/verify_catalog.py Tests/ModelStore/verified-catalog.json

# 自检（macOS 宿主，无网络；也会比对 verified-catalog.json 与 Swift 常量）
xcrun --sdk macosx swiftc -parse-as-library \
  MinisKit/Core/LocalModelStore.swift Tests/ModelStore/ModelStoreCheck.swift \
  -o /tmp/lumo-modelstore-check && /tmp/lumo-modelstore-check
```

## 4. 已知限制

- 核验是「元数据 + 4 字节 Range」级别，没有下载完整模型做端到端哈希复算（体积 0.5–2.1 GB 且明确禁止大下载）；
  完整 SHA-256 由 App 下载完成后在本地复算并比对。
- 内存建议为理论估算，非真机测试；未包含具体机型帧率 / token/s。
- 上游若重新上传同名文件，直链因固定 commit sha 不受影响；但 `state.json` 只记录本地校验结果，不做远端版本追踪。
- 3B 条目为 Qwen Research License（非商用），界面按仓库元数据原样标注。
