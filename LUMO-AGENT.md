# Lumo · 外部 Agent、强度探测与 Linux

本文件对应源码快照，旧 IPA 不会因为下载源码而改变。GuestKit 和普通工程使用同一组服务代码。虚拟机和相应命令要求 `MinisKit/project-guest.yml`、已链接 SwiptermKit、有效的 Linux 镜像和工具箱完全权限。镜像和二进制依赖由构建流程准备，不在源码压缩包里。

## 外部 Agent 接入

1. 安装含本改动的 Lumo，打开 **设置 → 私有运行区 → 本机开发服务 → 外部 Agent · MCP 服务**。无需先开启静态 HTTP 站点或本地模型 API。
2. 先不要开工具授权，直接启动。默认只绑定 `127.0.0.1`，默认端口 `8092`，也可填 `0` 随机分配。使用页面上显示的完整地址及令牌。
3. 在支持 **Streamable HTTP** 的客户端添加服务器，URL 例如 `http://127.0.0.1:8092/mcp`，请求头 `Authorization: Bearer <本次令牌>`。Minis 可在「设置 → MCP 集成」填写。Lumo 的复制配置按钮也提供 `mcpServers.lumo` JSON；不要把带令牌的配置文件提交到仓库。
4. 首次仅调用 `linux_status`，它不会启动引擎。然后逐项打开需要的权限并刷新客户端的工具列表。权限变更后服务端仍将针对每次调用复核。停止服务会撤销本次授权和令牌，无法撤销已执行的命令。

外部工具最多 17 项（默认状态查询 + 16 个可选工具）。文件操作限定 work/，不得使用隐藏文件、上级目录、符号链接或插件索引。工作区可能含私有资料，开启读取权限后持有令牌的客户端即可读取。写入和编辑经过用户确认，复用现有工具的快照、校验路径；命令执行不属于可自动撤销的文件写入。Python 使用应用内 Pyodide；Node 只允许运行本机预先保存的 `Documents/node/main.js`，不接受远程上传任意 Node 源码。网页使用独立临时 WebView，仅允许 HTTPS 导航，不共享主浏览器的登录态。本地推理需在启动前选择已安装的 GGUF，工具为 `local_generate`，不执行模型工具请求。

- 终端、脚本、网页操作和写文件须在 Lumo 中逐次确认，等待 45 秒自动拒绝。建议将客户端超时调到至少 120 秒，虚拟机冷启动可先在 Lumo 内完成。一次处理一项调用；重试前请先检查上次操作是否实际执行。
- 同一手机使用回环地址；其它设备需手动确认局域网模式，使用页面显示的 Wi-Fi 私有地址。局域网 HTTP **未加密**，只在可信网络使用。同一个令牌对应同一授权集和临时网页会话，不能当成多租户隔离。iOS 可能挂起后台进程，建议 Lumo 在前台；锁屏、切后台或退出后不保证可用。
- 协议为无状态 HTTP POST `/mcp`，JSON-RPC 2.0，请求体不超过 128 KiB，需要 Content-Length；支持 initialize、initialized 通知、ping、tools/list、tools/call 和取消通知。响应为 JSON；没有传统 SSE 长连接、浏览器跨域访问或 stdio 服务。输出超长会保留首尾。停止或取消不保证已经启动的程序及其子进程立即终止。

## 模型强度

OpenAI 兼容模型：聊天输入区思考强度按钮 → **探测**，或模型参数 / 服务商高级参数 → **探测思考强度**。可单测 `ultra`、依次测试 `ultra / xhigh / high` 或逐档检测非默认候选。点确认后才发独立短请求，每个档位一次，可能收费，不带聊天内容、工具、图片或额外请求体。自定义请求头会沿用。若额外请求体指定 `model`、`reasoning` 或 `reasoning_effort`，请先移除冲突字段。

按配置、完整地址和模型隔离记录，有效期 7 天。服务商拒绝、接受但未确认、回显档位、返回不同档位及无法判断分别显示。接受请求或报告推理 token **不等于** 使用了所选档位。只会发送服务商可理解的协议值，`ultra` 并非通用标准，不能强制解锁。原生 Claude/Gemini 沿用思考预算，本地 GGUF 不发送该字段。

选择较低的已接受档位可直接避免重复错误。自动降档默认关闭；手动开启后，仅参数被明确拒绝（400/422）才会采用已探测接受的较低档，最多降档一次，主聊天会提示。认证、限流、网络错误以及已经开始输出的流不触发强度重试。

## Linux / AI

- `linux_status {}`：查看两套引擎状态。`linux_exec` 默认 `/work`，对应原生 `work/Alpine`。`guestkit_exec` 默认为 `/root`，可传 `{"cwd":"/tmp","command":"pwd && uname -m","timeout":15}`。虚拟机和 iSH 不是同一文件系统。每次新 shell，文件在所属引擎保留，不要依赖上一次 `cd` 。
- GuestKit 复用已启动的虚拟机，AI 使用独立 PTY，不读取交互终端。JIT 只由用户在 Lumo 手动检查启用，外部 Agent 不能开启。大量输出保留首尾并提供退出码。工具结果发送给模型时有额外的长度控制，完整大日志请先重定向到文件再按需读取。
- iSH 复用已校验的根路径，合并屏幕更新；输入和运行使用不同队列。短命令先检查子进程是否已退出，避免每次 EOF 都睡眠。这里不改变 CPU 指令执行方式，也不声称真机有固定加速倍数。

## 验证

在 `MinisKit/` 目录运行：

```sh
node --test --test-concurrency=1 Tests/*/*.test.mjs Tests/GuestKit/command_script_check.mjs
python3 Tests/Alpine/poll_check.py
python3 Tests/GuestKit/audit.py --ref /path/to/SwiptermKit-0.2.2026122101 --offline
# Mac：原生协议、强度策略、GuestKit 输出缓冲及小基准，不触发云构建
sh Tests/Protocol/check-agent.sh
# 已运行新版 Lumo：交互式输入本次令牌，仅测试鉴权、握手、工具列表与 linux_status，不运行命令
python3 Tests/Protocol/mcp_smoke.py http://127.0.0.1:8092/mcp
```
