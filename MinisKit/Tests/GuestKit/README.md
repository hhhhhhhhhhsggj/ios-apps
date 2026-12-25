# GuestKit（可选私有源码入口）：SwiptermKit 接入说明、审计与平台限制

给 MinisKit 加一条**可选**的 ARM64 Linux 分支：按上游公开 Swift API 调用 SwiptermKit，启动用户自己导入的
「根目录」镜像，开一个真实交互终端（ANSI / 光标 / 颜色 / Ctrl-C），并处理启动诊断、前台/后台、卸载释放。

> **现状一句话（2026-12-25，iSH 内实测）**
> 上一轮钉的 `0.2.2026112502`（commit `6adc43a…`）的预编译资产 `binary.da2dd590ec7f` 线上**不存在（HTTP 404）**，
> 所以当时只能把包依赖注释掉。这一轮把上游 **76 条线上 release** 全过了一遍，改钉**真的有可下载资产**的
> **`0.2.2026122101`（commit `36655225094ced8b267d4398f4dcd95cec1d77e0`，资产 release `binary.eaed9fe4e13d`）**，
> 把两个 Swift 文件里与该版本不一致的调用**逐条改完**，`project-guest.yml` 的包依赖**已经真的打开**
> （`packages: SwiptermKit` + `exactVersion: 0.2.2026122101` + dependencies 里的 `- package: SwiptermKit`），
> 因此**实验工程现在会真的链接上游并编译引擎分支**。审计 `python3 Tests/GuestKit/audit.py --ref <0.2.2026122101 源码树> --online`
> **165 项全过**，两个资产 HEAD **HTTP 200**。
>
> 代价必须写清：`memorySize / cpuCount / panicHandler / hostCommandsDirectory / extraKernelArguments /
> Readiness / bootedKernel` **在任何有可下载资产的版本里都不存在**，所以这些旋钮被**真的删掉**了
> （不是留着不用）：内存与 vCPU 由引擎按设备决定，界面和文档都不再声称能钳制它们。详见 §7 平台限制。
>
> 本环境**没有 Swift 工具链、没有 Xcode**：Swift 改动只做了源码级核对 + 括号/字符串配平扫描 + 审计脚本，
> **未经编译、未经 xcodegen、未经真机**。需要真机/CI 时按 §10 复核。

---

## 1. 文件清单

| 路径 | 内容 |
| --- | --- |
| `MinisKit/Core/GuestKitSession.swift` | 自写终端屏幕模型 `GuestKitVT`（ANSI/CSI/SGR/OSC/备用屏幕/滚动区域/宽字符/DSR·DA）；配置；根目录定位/体检/卸载范围；真实会话 `GuestKitSession`（全部在 `#if canImport(SwiptermKit) && LUMO_GUESTKIT` 内，按 0.2.2026122101 写的）；无引擎时同名空壳 |
| `MinisKit/Views/GuestKitTerminal.swift` | `@MainActor struct GuestKitTerminal: View`；UIKit 终端视图（绘制、软键盘 `UIKeyInput`、硬件键盘 `pressesBegan`、Ctrl 修饰、快捷键条含 ⌃C、回看滚动、bracketed paste）；启动/启动中/失败/关机面板；引擎信息面板；缺依赖说明 |
| `Tests/GuestKit/VTCheck.swift` | 纯 Foundation 自检（18 组）：`GuestKitVT` + 配置钳制（就绪等待 / 后台阈值 / 回看）+ 根目录体检 + 卸载范围 + 独立编译走缺依赖分支 |
| `Tests/GuestKit/audit.py` | **不需要 Xcode** 的静态核对：参考树 API 签名、我们的调用点、**不得出现这一版没有的 API**、errno 数值表、禁用词、条件编译门禁、`project-guest.yml` 与普通 `project.yml` 的一致性；可选线上探活 |
| `Tests/GuestKit/README.md` | 本文件（版本选择、API 对照、平台限制、审计结果、重新钉版本流程） |
| `project-guest.yml` | 实验工程：`packages:` 真启用 `exactVersion: 0.2.2026122101`；`dependencies:` 真启用 `- package: SwiptermKit / product: SwiptermKit`；Debug/Release 带 `LUMO_GUESTKIT` |

没有复制任何一行上游 Swift 源码；两个 Swift 文件只 `import SwiptermKit`（在旗标内）并调用其 `public` 接口，
没有私有符号、没有 `@_spi`、没有直调 `swipterm_*` C 函数（`audit.py` 强制检查）。
普通 `project.yml` **完全不出现** `SwiptermKit` / `LUMO_GUESTKIT`（`audit.py` 也检查这一点），所以普通工程不受影响、
也不需要任何网络下载。

---

## 2. 怎么选的版本（线上盘点，2026-12-25）

`api.github.com/repos/swipt-automation/SwiptermKit/releases?per_page=100` 共 76 条，加上 `git/ref/tags`、`codeload` 源码树核对：

| 候选 | commit | 资产 | 结论 |
| --- | --- | --- | --- |
| `0.2.2026112502`（上一轮钉的） | `6adc43a7b690d163957db90fb48c04eb83539c48` | `binary.da2dd590ec7f/LibSwipterm.xcframework.zip` → **404**，该 release 也不存在；tag 也不存在 | **不可用**：SwiftPM 解析必失败 |
| `0.2.2026112902` | `4bd59df4…` | `binary.b35a7a2a6219`（23.8 MB）可下 | API 更旧（Configuration 只有 hostname/consoleOutput/haltHandler/clipboard），不用 |
| `0.2.2026120303` / `0.2.2026120804` / `0.2.2026122005` | — | 可下 | 同一 API 家族但更旧，不用 |
| **`0.2.2026122101`** | **`36655225094ced8b267d4398f4dcd95cec1d77e0`** | **`binary.eaed9fe4e13d`：LibSwipterm 25.6 MB + LibSwiptermKernel 33.6 MB，HEAD 都 200** | **选它**：两个资产都真实可下；API 是「有资产的版本里最贴近本仓库代码」的一档（`LinuxTerminal.Size` / `LinuxSignal` / `LinuxProcess.Termination` / 同步 `makeTerminal` 都还没改名），且**没有**额外第三方包依赖 |
| `0.2.2026122201`…`0.2.2026122206` | — | 可下 | 已改成 `TerminalSize` / `ProcessSignal` / `ProcessTermination`，改名更多 |
| `0.2.2026122301`…`0.2.2026122404` | — | 可下（3–4 个二进制） | 额外依赖 `swipterm-darwin-system`（另一个仓库，需要另行核对/下载），`makeTerminal` 也变成 `async`；风险更大，不选 |
| `main`（快照 `88e2044db097`） | — | `Package.swift` 用 `path: "Frameworks/*.xcframework"`，但该 commit 的树里**没有 `Frameworks/` 目录**（资产在 release 构建时注入） | **不可用**：光钉 commit 缺二进制 |

也就是说：**「带 memorySize / cpuCount / panicHandler / Readiness / bootedKernel 的 commit」没有可下载资产；
「有可下载资产的 commit」都没有那几个旋钮。** 二者不可兼得，本轮选择「真的能下载、能编译」，把旋钮删干净。

---

## 3. 钉住的版本事实

| 项 | 值 | 来源 |
| --- | --- | --- |
| 包名 / product | `SwiptermKit` | 上游 `Package.swift` |
| 仓库 | `https://github.com/swipt-automation/SwiptermKit` | 同上 |
| 标签 / commit | `0.2.2026122101` / `36655225094ced8b267d4398f4dcd95cec1d77e0` | `git/ref/tags/0.2.2026122101` |
| `swift-tools-version` | `6.2`（Xcode 26+） | `Package.swift` |
| `platforms` | `.iOS(.v15), .macOS(.v14)`（本 App 部署目标 iOS 17.0，满足） | 同上 |
| 预编译资产 release | `binary.eaed9fe4e13d` | 同上 |
| LibSwipterm | `releases/download/binary.eaed9fe4e13d/LibSwipterm.xcframework.zip`，25 652 038 字节，checksum `47d99c8a7080e044b9fa5dbd99c23d9add43db06160e36d62e4d166fe1471c72` | HEAD 实测 200 |
| LibSwiptermKernel | `releases/download/binary.eaed9fe4e13d/LibSwiptermKernel.xcframework.zip`，33 614 569 字节，checksum `4a7b71a4e1277d2af143298cf22889bd4263a037f6d25890ddbd966696d6bb48` | HEAD 实测 200 |
| 链接设置 | `-larchive`、`-lz`、`IOKit.framework` | `Package.swift` |
| 许可 | GPL-3.0-or-later，`Copyright (C) 2026 nekohasekai <i@sekai.icu>`，附加「no derivative work may use the name or imply association with this application without prior consent」 | 仓库 `README.md` / `LICENSE` |

> 提醒：链接进 App 后，整个 App 的分发条款要按 GPLv3 兼容处理；界面与代码里没有沿用上游名称、也没有暗示关联。
> 只做事实性引用（包 URL / 版本号 / 许可证）属于必要说明。

---

## 4. API 对照：旧 pin（不可下载）→ 现 pin（可下载）→ 怎么改的

| 调用点 | 旧（6adc43a） | 现（0.2.2026122101，已改） |
| --- | --- | --- |
| 构造 | `Configuration(root:initMode:kernel:hostname:hostCommandsDirectory:memorySize:cpuCount:extraKernelArguments:consoleOutput:panicHandler:haltHandler:clipboard:)` | `Configuration(root:initMode:kernel:hostname:forwarding:blocksDevicePairing:consoleOutput:haltHandler:clipboard:)`；**显式** `forwarding: [:]`、`blocksDevicePairing: true`，省略带默认值的 `clipboard` |
| 启动 | `LinuxRuntime.boot(config)`（`prepare` 有默认值） | `LinuxRuntime.boot(config, prepare: { _ in })`（这一版 `prepare` **没有**默认值，必须显式传；我们不做任何启动前注入） |
| 就绪 | `booted.waitReady(.login, timeout: Duration)` | `booted.waitReady(timeout: TimeInterval)`（把我们的 `Duration` 转成秒，钳 5–1800）；这一版只有**一个**就绪点，没有 `.login/.system` |
| 内核 | `booted.bootedKernel.release` / `.fallbackReason` | 这一版**没有** `bootedKernel`：改调 `LinuxRootImage.installedKernels(at: root)` 只列「根镜像里装了什么」，并在日志/界面写明「实际启动的内核由引擎自选，这一版不返回」 |
| 终端 | `makeTerminal(size: LinuxTerminal.Size)` | 同（同步 `throws(LinuxError)`） |
| 读 | `read(maxLength:)` | `read()`（这一版没有 `maxLength` 参数；缓冲仍由上游固定 64 KiB 一块） |
| 写 / 尺寸 / 关闭 | `write(_:)` / `resize(_:)` / `close()` | 同 |
| 登录 | `login(user:on:environment:)` | `login(user:on:workingDirectory:command:environment:)`，中间两个有默认值，按序跳过仍然合法 |
| 中断 | `send(.interrupt, toProcessGroup: true)` | `send(_:)` 没有 `toProcessGroup`；`LinuxSignal` 只公开 `.kill`，改用公开 `init(rawValue:)`：`LinuxSignal(rawValue: 2)`（SIGINT），**只发给登录进程本身** |
| 错误 | `LinuxError` 有 EAGAIN/ETIMEDOUT/ENOSYS/ENOMEM/EINVAL/EACCES/EPERM/ENOEXEC 静态量 | 只公开 `ENOENT ESRCH EBADF EBUSY ENODEV ENOSPC EPIPE ENOTEMPTY`；其余用公开 `init(rawValue:)` 在 `GuestKitErrno` 表里按 POSIX 数值构造（audit 逐条比对数值） |
| 内核不可用错误 | `KernelUnavailableError.reasons: [String]` | `reason` 是 **internal**，只能读公开的 `errorDescription`；「没有装内核」时上游文案是 `No kernel is installed in the root.`，我们据此映射成中文说明 |
| 停机事件 | `HaltReason` = `reboot / powerOff / exited(Termination?)` | 同 |
| JIT | `isJITEnabled` / `isJITPrepared` / `prepareJIT()` | 同；本 App 只写 `isJITEnabled = false`，**从不**调用 `prepareJIT()` |
| 根镜像 | `swipterm.json`（`version == 2`）+ `root.ext4`，`isInstalled(at:)` | 同（未变） |

`audit.py` 除了「签名在参考树里存在」，还**反向**检查我们的引擎段里**不得出现** `memorySize:`、`cpuCount:`、
`panicHandler:`、`hostCommandsDirectory:`、`extraKernelArguments:`、`bootedKernel`、`.reasons`、`waitReady(.`、
`toProcessGroup:`、`read(maxLength:`、`.ECANCELED` —— 出现任何一个都算硬失败（防止又回到「照着不可下载的
commit 写代码」）。

---

## 5. 接入点（`GuestKitSession` 真实分支）

| 阶段 | 调用 | 说明 |
| --- | --- | --- |
| 定位 | `GuestKitRootLocator.candidates()` + `LinuxRootImage.isInstalled(at:)` | 依次：`LUMO_GUESTKIT_ROOT` → `UserDefaults "guestkit.rootPath"` → `Application Support/GuestKit/root` → `Documents/GuestKit/root`；找不到就列每个候选的体检结果，不启动 |
| 关 JIT | `LinuxRuntime.isJITEnabled = false` | 从不调用 `prepareJIT()`；全程解释执行 |
| 启动 | `LinuxRuntime.Configuration(...)` + `LinuxRuntime.boot(config, prepare: { _ in })` | `forwarding: [:]`、`blocksDevicePairing: true`；接 `consoleOutput` 与 `haltHandler`（这一版没有 `panicHandler`） |
| 就绪 | `booted.waitReady(timeout: configuration.readyTimeoutSeconds)` | 默认 180 s，钳 5–1800 s；超时 / 关机 / init 退出分别给中文原因 |
| 内核信息 | `LinuxRootImage.installedKernels(at: root)` | 只列已安装内核；**不声称**哪个在跑 |
| 开终端 | `runtime.makeTerminal(size:)` | 尺寸用视图最近一次布局算出的列/行（钳 2–400 × 2–200），登录前就传对 |
| 登录 | `runtime.login(user:on:environment:)` | 环境只留 `TERM=xterm-256color`、`COLORTERM=truecolor`、`LANG=C.UTF-8`、`TZ`；`EAGAIN`（errno 11）按 `20 × 150 ms` 重试，其余错误立即停 |
| 收发 | `terminal.read()` 循环 → `onOutput`；`terminal.write(_:)` | 输出未接管时最多挂起 64 KiB（超了丢前一半）；`send()` 只在会话运行时写 |
| 尺寸 | `terminal.resize(_:)` | 视图 `layoutSubviews` 变了就同步给客户机 PTY |
| 中断 | ⌃C → `session.interrupt()` | 见 §6 |
| 退出 | `await process.termination` | `.exited(Int32)` / `.signaled(LinuxSignal)` 本地化显示；结束后可在同一台机器上「重新打开」 |
| 关机 | `booted.shutdown()`（`Task.detached`） | 上游 `shutdown()` 阻塞到客户机真的停下来，所以放后台线程 |

`GuestKitPhase`：`idle → preparing → booting(步骤) → ready（无关联值）| stopped(原因) | failed(原因)`；
`GuestKitShellState`：`none / running / exited(原因)`。

---

## 6. Ctrl-C、ANSI、PTY

**Ctrl-C（`interrupt()`）**

1. 正常路径和真终端一致：往客户机 PTY 写 `0x03`，由客户机行规程把它变成前台进程组的 `SIGINT`——`bash`、`python`、`vim`、`less` 自己接管按键的程序也照样收到。
2. 只有终端已经关闭、登录进程还在时，才退一步 `process.send(LinuxSignal(rawValue: 2))` 给**登录进程本身**发 SIGINT。
   这一版的 `send(_:)` **没有** `toProcessGroup` 参数，`LinuxSignal` 也只公开 `.kill`，所以无法整组发；失败写进启动日志。
3. 入口：快捷键条 ⌃C → `session.interrupt()`；硬件键盘 `Ctrl+C` 走 `pressesBegan` → `0x01–0x1A` 映射；软键盘锁存 `Ctrl` 后按字符也能发控制字节。
4. ⌃D(`0x04`)、⌃Z(`0x1A`)、⌃L(`0x0C`) 同理走 PTY 字节；不会绕过客户机自己去 kill 进程。

**ANSI（自写 `GuestKitVT`）**：UTF-8 增量解码、C0 控制、CR/LF/BS/TAB、延迟换行、CSI 光标/擦除/插删字符与行/滚动/滚动区域、
SGR（0/1/2/3/4/7/8/22/23/24/27/30–37/38·48 的 256 色与真彩色/39/40–47/49/90–97/100–107）、
DEC 私有模式 `?1 ?7 ?25 ?47 ?1047 ?1048 ?1049 ?2004`、OSC 0/2 标题、DCS/APC 等字符串整段跳过、DSR `6n` 与 DA 应答、
主/备用屏幕与光标保存恢复、回看 400 行。
**明确不支持**：鼠标上报（只记录不回应）、自定义制表位、DECSCUSR 光标形状、G0/G1 字符集切换、下划线/斜体不单独绘制、
真「隐藏」退化成暗淡；宽字符按 2 列排版但绘制用等宽字体推进，个别非等宽中文字形可能偏移。方向键按 `DECCKM` 切换。

**PTY**：尺寸在登录前就按视图算好传给 `makeTerminal(size:)`；后续布局变化同步 `resize`；输入只在会话运行时写
（避开上游 `write` 在 attach 前阻塞）；`read()` 返回 `nil` 或 `termination` 到达都会收尾；关机先 `terminal.close()` 再 `shutdown()`。

---

## 7. 平台限制（必须连同「能用」一起讲）

**A. 这一版公开接口给不了的（不是「我们懒得做」，是上游没有）**

| 想要的能力 | 0.2.2026122101 的事实 | 我们的处理 |
| --- | --- | --- |
| 指定内存 / vCPU 上限 | `Configuration` 没有 `memorySize` / `cpuCount`。引擎自己算：`default_ram_size()` 取 `hw.memsize` 的一半、按 16 MiB 向下取整、下限 256 MiB（已知 Jetsam 额度时再减宿主预留）；`default_cpu_count()` 取 `hw.activecpu`，上限 `VMM_MAX_VCPUS` | 把 `memoryMiB / cpuCount / memoryBytes / cpus / memoryRange / cpuRange` **删掉**；界面与日志改成 `GuestKitConfiguration.resourcePolicyNote`（「由引擎按设备决定，没有覆盖参数」）。旧文档里「内存 256–2048 MiB、vCPU 1–4」的说法已作废 |
| CPU panic 回调 | 没有 `panicHandler` | 只有 `consoleOutput`（`.system` 模式才有启动控制台输出）与 `haltHandler`；恐慌只能从控制台输出/停机事件间接看到 |
| 不暴露宿主命令目录 / 内核额外参数 | 没有 `hostCommandsDirectory` / `extraKernelArguments` | 无（这一版本来也没有这两条通道；`extraKernelArguments` 无法传） |
| 启动前注入（`prepare`） | `prepare` 存在但没有默认值 | 显式传 `{ _ in }`，什么都不做 |
| 报告「实际启动的内核 release / 回退原因」 | 没有 `bootedKernel` | 用 `LinuxRootImage.installedKernels(at:)` 只列根镜像里装了什么，界面标签写「根镜像里的内核」，并注明「实际启动的内核由引擎自选，这一版不返回」 |
| 只等「登录就绪」 | `waitReady(timeout:)` 只有一个就绪点 | 用 `waitReady(timeout: 秒)`；超时=errno 110 映射为中文提示 |
| 给进程组发信号 | `send(_:)` 没有 `toProcessGroup`，`LinuxSignal` 只公开 `.kill` | 用 `LinuxSignal(rawValue: 2)` 给登录进程本身发 SIGINT；整组信号做不到 |
| 细分的 errno 常量 | 只公开 8 个 `LinuxError` 静态量 | 其余用公开 `init(rawValue:)` 自己建表（数值由 audit 比对） |

**B. 平台与设备层面的已知限制（与上游/系统有关，本轮未在真机验证）**

- **需要 Xcode 26+ / Swift 6.2 工具链**：上游 `// swift-tools-version: 6.2`。本 App 部署目标 iOS 17.0，包声明 iOS 15+，匹配。
- **构建时必须联网**：SwiftPM 要在解析阶段从 GitHub release 下 25.6 MB + 33.6 MB 两个 xcframework（`binary.eaed9fe4e13d`）。
  资产被上游撤下就会解析失败；普通 `project.yml` 不涉及这一步。
- **非 JIT**：本 App 从不调用 `prepareJIT()`，`isJITEnabled` 在启动前置 false；上游文档明确「在 iOS 上要 JIT 必须有调试器应答 `brk #0xf00d`」。
  因此这里只跑解释执行，速度慢、没有 JIT 的性能；没有使用任何 hypervisor / 调试 / 注入能力。
- **必须自己准备根镜像**：`LinuxRootImage.isInstalled(at:)` 只认 `swipterm.json`（`{"version": 2}`）+ `root.ext4` 的**根目录**；
  `root.ext4` 的 `/boot`（或 `/usr/lib/modules` 对应位置）里要有**小端、4K 页的 ARM64 内核**。App 不下载镜像、不生成镜像。
  没有根镜像时页面只给体检报告与失败原因。
- **同一根目录只能起一台机器**：上游用 `flock` 锁根目录，冲突返回 `EBUSY`（界面有中文说明）。
- **后台会被系统挂起**：退后台先 `suspend()` 冻住 vCPU，超过 `backgroundStopSeconds`（默认 30 s，钳 5–600 s）就自动关机释放内存；
  回前台 `resume()`。不能承诺锁屏/后台常驻；自检与真机都未验证整机内存压力下的表现。
- **内存由系统给**：因为不能覆盖内存上限，设备内存紧张时只能等引擎自己 `default_ram_size()` 算小一点，或先释放其它内存；
  `ENOMEM` 的提示已改成「这一版不能调低内存上限」。
- **首次启动可能触发 Jetsam**：xcframework 加起来约 59 MB，加上客户机内存，低内存设备上可能被系统终止。本轮未实测。
- **许可与分发**：GPL-3.0-or-later + 命名限制；真的把 `project-guest.yml` 产物分发出去前必须处理 GPLv3 兼容与命名条款。
  普通 `project.yml` 不链接上游，因此不受 SwiptermKit 许可影响（仍受 iSH 的 GPLv3 影响，见根 README/PRIVATE 文档）。
- **未验证清单**：未跑 `xcodegen generate`、未跑 `xcodebuild`、未在设备启动客户机、未验证终端绘制/键盘/滚动/卸载实际表现、
  未下载并校验 xcframework 全量内容（只做了 HEAD 状态码 + 上游 `Package.swift` 里的 checksum 比对）。

---

## 8. 怎么跑检查

### 8.1 静态审计（**本环境就能跑，本轮跑过**）

```sh
cd /var/minis/workspace/ios-apps/MinisKit
curl -sSL -o /tmp/tag2101.tar.gz \
  https://codeload.github.com/swipt-automation/SwiptermKit/tar.gz/refs/tags/0.2.2026122101
mkdir -p /tmp/swkit-0.2.2026122101 && tar xzf /tmp/tag2101.tar.gz -C /tmp/swkit-0.2.2026122101 --strip-components=1
python3 Tests/GuestKit/audit.py --ref /tmp/swkit-0.2.2026122101 --online
# 本轮结果：共 165 项检查，0 项失败；LibSwipterm / LibSwiptermKernel 资产均 HTTP 200
```

它检查：

- 参考树 `Package.swift`：tools 6.2、iOS 15+、指向 `binary.eaed9fe4e13d`、正好两个 `binaryTarget`、两个 checksum 与固定表一致；
- 参考树公开 API：`isInstalled(at:)`、`installedKernels(at:)`、`isJITEnabled`、`boot(_:prepare:)`（**确认 `prepare` 没有默认值**）、
  `waitReady(timeout: TimeInterval)`、`makeTerminal(size:)`、`login`、`suspend/resume/shutdown`、`LinuxTerminal.Size/read()/write/resize/close`、
  `LinuxProcess.send(_:)`（**确认没有 `toProcessGroup`**）/`termination`/`Termination`、`LinuxSignal(rawValue:)` 只公开 `.kill`、
  `LinuxError` 只公开那 8 个静态量、`KernelUnavailableError` 只公开 `errorDescription`、根目录 `version == 2` 等；
- 反向检查：`Configuration` 里确实没有 `memorySize/cpuCount/panicHandler/hostCommandsDirectory/extraKernelArguments`，`bootedKernel`/`Readiness` 也不存在；
- 我们的代码：`Configuration` 实参标签/顺序与上游**逐位一致**（省略的只有带默认值的 `clipboard`）、显式 `forwarding: [:]` 与
  `blocksDevicePairing: true`、`boot(..., prepare:)`、`waitReady(timeout:)`、`GuestKitErrno` 数值表、`GuestKitSignal`（SIGINT=2）、
  **引擎段里不得出现任何这一版没有的 API**、禁用词（`prepareJIT(`、`@_spi`、`import CSwiptermKit/LibSwipterm`、`swipterm_*(`、`isJITEnabled = true`）；
- 条件编译门禁：`import SwiptermKit` 与上游类型只出现在 `#if canImport(SwiptermKit) && LUMO_GUESTKIT` 段内，非引擎段不出现；空壳覆盖真实类的公开方法；
- `project-guest.yml`：`packages:` 未被注释且 `exactVersion: 0.2.2026122101`、`- package: SwiptermKit` / `product: SwiptermKit`、
  active 行里没有 `revision: 6adc43a`、Debug/Release 都带 `LUMO_GUESTKIT` 且 Debug 用 `$(inherited) DEBUG`、版本/commit/资产 release 与代码一致、
  写明 404 原因与「平台限制」；**普通 `project.yml` 里不出现 `SwiptermKit` / `LUMO_GUESTKIT` / `packages:`**；
- 线上探活（只提示）：两个资产 HEAD 状态、钉住的 commit / 资产 release 页可取。

### 8.2 纯 Foundation 自检（有 Swift 工具链的机器上）

```sh
swiftc -parse MinisKit/Core/GuestKitSession.swift MinisKit/Views/GuestKitTerminal.swift     # 语法树（不带旗标）
xcrun --sdk macosx swiftc -parse-as-library \
  MinisKit/Core/GuestKitSession.swift Tests/GuestKit/VTCheck.swift \
  -o /tmp/lumo-guestkit-vt && /tmp/lumo-guestkit-vt
```

`VTCheck.swift` 的 18 组断言本轮全部按新配置更新过（内存 / vCPU 钳制断言已删，换成就绪等待 5–1800 s 钳制、
钉住版本与 commit、预编译资产 release 记录等）。**本环境没有 Swift 工具链，没跑过。**

### 8.3 真机 / CI

在 macOS + Xcode 26 上：准备 iSH / Alpine / NodeMobile / 字体 / `bash LLMBuild/prepare-llama.sh` 后，
`xcodegen generate --spec project-guest.yml`，让 SwiftPM 下载两个 xcframework，再编译运行；按 §7 的未验证清单逐项验收。

---

## 9. 重新钉版本流程（上游变动时）

1. 列出 release：`curl -sS "https://api.github.com/repos/swipt-automation/SwiptermKit/releases?per_page=100" | python3 -m json.tool`，
   找出资产里有 `LibSwipterm.xcframework.zip` 的 `binary.*`；
2. 取候选标签的 `Package.swift`：`https://raw.githubusercontent.com/swipt-automation/SwiptermKit/<tag>/Package.swift`，
   确认 `binary.*` 与 checksum，并 `curl -IL` 两个资产都要 **200**；
3. 解压该标签源码树到 `/tmp/swkit-<tag>`，改 `audit.py` 顶部的 `PIN_VERSION / PIN_REVISION / PIN_BINARY_RELEASE / PIN_ASSETS`，
   跑 `python3 Tests/GuestKit/audit.py --ref /tmp/swkit-<tag>`，按它报的签名差异改 `GuestKitSession.swift`（别改 audit 去迁就代码）；
4. 同步 `project-guest.yml` 的 `exactVersion`（或改 `revision:`）、注释里的 checksum / 字节数，以及代码里的 `GuestKitEngineInfo`；
5. 更新本文件 §2/§3/§4/§7 与 `VTCheck.swift` 里对版本号的断言；
6. 若出现带 `memorySize/cpuCount/panicHandler/bootedKernel` 且**资产可下载**的版本，才可以把 §7 里删掉的旋钮加回来——
   加回来时要同时改 audit 的 `ABSENT_IN_REF` 与 `EXPECTED_CONFIG_LABELS`，并重新核对内存 / vCPU 钳制测试。

---

## 10. 本轮改动与未验证事项

**改了**：`Core/GuestKitSession.swift`（版本 pin、Configuration、boot、waitReady、内核信息、中断信号、errno 表、
`phase.ready` 去掉关联值、删掉内存/vCPU 旋钮、描述「未链接」文案）、`Views/GuestKitTerminal.swift`（状态文案、资源卡片、
内核行、依赖说明里的资产说明）、`project-guest.yml`（真启用包 + 新的说明与旗标注释）、`Tests/GuestKit/audit.py`（按新版本重写的审计）、
`Tests/GuestKit/VTCheck.swift`（配置断言更新）、本 `README.md`。

**没改**：`project.yml`、`Tools/`、`MinisKitApp.swift`、iSH / Alpine / 其它任何功能文件；没有提交、没有推送、没有构建。

**未验证**：Swift 编译（无工具链）、`xcodegen generate`、真机启动与终端交互、xcframework 全量下载与校验和本地计算、
低内存设备表现、GPLv3 分发合规意见。
