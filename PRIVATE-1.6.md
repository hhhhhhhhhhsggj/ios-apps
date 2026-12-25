# Lumo 1.6.0 (7) · 私有开发源码

基于 1.5.0 / d543550。本目录仅是源码快照，不是 IPA，也不是经过 iOS 编译验证的发行版。未在本轮触发 Codemagic、签名或上传。请勿把旧 README 中公开的 IPA 当作本版本。

## 工程

- 入口为 `MinisKit/MinisKit/MinisKitApp.swift`。使用 XcodeGen，iOS 17+。普通配置 `MinisKit/project.yml` 继续使用 iSH 和 Alpine；实验配置 `MinisKit/project-guest.yml` 额外指定 SwiptermKit，需 Xcode 26+ / Swift tools 6.2。二者均有 llama.cpp 依赖。
- 未来自行编译时，先读根目录的 `codemagic.yaml` 中 iOS 工作流。本地需按其步骤先准备 iSH、Alpine、NodeMobile、字体和 `bash LLMBuild/prepare-llama.sh`（工作目录是 `MinisKit/`）。在该目录用 `xcodegen generate --spec project.yml` 或 `xcodegen generate --spec project-guest.yml`。本次没有生成 Xcode 工程或 IPA。云工作流保留在源码内但不会自行运行。
- 不包含本地模型、虚拟机镜像、缓存、账号令牌、配对文件或签名材料。归档包含项目内原有 Python/JS/WASM 运行资源以及固定依赖准备脚本。第三方库按各自许可证使用，含 iSH 的程序遵守 GPLv3；SwiptermKit 为 GPLv3-or-later，另有名称及关联性限制。没有使用其商标或声称获得背书。仅向少数人分发也要遵守相应许可。

## 功能和限制

1. 控制台 → iSH 是现有真实后端。完全权限主对话与工具箱调用 linux_exec 不再逐条确认；非完全权限、已取消、子任务和参数不合法时仍拒绝。完全权限可联网且可修改 Linux 及共享 `work/Alpine`，命令不自动快照；不要输入不可信命令。
2. 设置 → 虚拟机终端是独立实验入口，**没有直接替换 iSH**。SwiptermKit 使用完整内核与 ext4 容器，而旧版是 iSH fakefs，不能直接复用。只有实验配置链接真实依赖、提供符合上游 v2 格式的容器与 4 KiB 页 ARM64 内核才可能启动，细节和自测看 `MinisKit/Tests/GuestKit/README.md`。包含 ANSI/VT 和输入控制键逻辑，未在设备核验。没有配对调试、注入、跨进程操作或沙盒绕过。
3. 设置首页 → 后台保护：音频与粗略定位分别开启。定位需用户主动同意、只在本次会话使用，不保存轨迹。任务结束后停止，iOS 仍可挂起；连续静音音频或为保活定位不适合作为公开上架方案。若需长期可靠执行请用真实系统允许的任务调度或独立服务器。面板仅管理 Lumo 自己的任务。旧 .lumo 恢复仅允许既有显示偏好白名单，不授予权限。
4. 网页显示规则：`web_search` / `web_read` / `browser_text` 只返回给 AI，不自动弹出或把网页正文当成用户气泡；`open_url` 和 `browser_navigate` 只有传 `show:true` 或用户在界面点击浏览器时才打开。AI 打开的浮窗不会因工具返回自动关闭，用户点 `×` 才关闭。work/Sites 下的本地网站通过 DevHTTPServer 的回环端口打开，不再使用短生命周期的 `loadFileURL`；服务需在设置页手动停止，若端口已被占用会显示端口错误而不伪装连接成功。
5. 设置 → 本地模型市场：5 款公开 GGUF。目录的 Range 结果和摘要元数据在 `MinisKit/Tests/ModelStore/verified-catalog.json`。首选 Qwen2.5 0.5B Q4；可用内存充足再选 1.5B。Qwen 3B 注意研究许可。公开链接只核实过文件头、总长和远端声明，未下载整个模型做推理。模型下载到 Application Support，完成后按内容 SHA-256 校验；支持暂停、继续、取消、删除和文件导入。下载依赖 App 可执行时间，不保证锁屏续传。
5. 点已安装模型的「用这个模型」进入独立离线单轮生成页，不将请求转发云端，不接工具。桥接 llama.cpp b13544、单任务、mmap、按内存和温度定预算、节流刷新；关闭页面释放模型。请按 `MinisKit/Tests/GGUF/README.md` 在有条件时进行真推理验收。未承诺任何真机速度。
6. 设置 → 本机开发服务：手动启动，默认回环 `127.0.0.1:8080`，站点目录 `work/Sites/`；`/api/health` 与 `/api/files` 只读。局域网需确认并使用随机访问令牌；HTTP 明文，不要共享隐私、源码密钥或使用公共 Wi-Fi。未提供远程命令或推理 API。
7. 设置 → Minis 文件交换：在系统「文件」里选择已授权的专用目录，在 Minis 里挂载同一目录。每次手动确认导入或导出 `work/Exchange/`，不覆盖同名文件；非自动双向镜像。没有读取其它应用私有数据。端口和局域网可达性取决于两端网络与前后台状态。

## 验证

本轮 Node 测试 112/112，Swift 仅做语法树解析；未运行 Xcode、Swift 语义编译、Swift 自检、真实 iOS 监听、推理、定位或虚拟机。复测：项目根目录 `node --test --test-concurrency=1 MinisKit/Tests/*/*.test.mjs`。本地模型、服务器、终端另有源码测试工具，详见对应 Tests 子目录。不要将静态契约测试等同于真机通过。
