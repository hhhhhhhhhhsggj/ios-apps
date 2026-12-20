# GuestKit（可选私有源码入口）

给 MinisKit 增加一条**可选**的 ARM64 Linux 分支：用公开、非 JIT 的方式调用 [SwiptermKit](https://github.com/swipt-automation/SwiptermKit)，启动**用户自己导入**的兼容内核 + ext4 根镜像，并开一个真实交互终端（ANSI / 光标 / 颜色 / Ctrl-C）。

不打包、不编译、不跑 CI、不提交、不改 `project.yml`、不动现有 iSH 代码、不引入任何二进制到交付目录。

## 本目录与新增文件

| 路径 | 内容 | 编写者 |
| --- | --- | --- |
| `MinisKit/Core/GuestKitSession.swift` | 自写终端屏幕模型 `GuestKitVT`（ANSI/CSI/SGR/OSC/备用屏幕/滚动区域/宽字符/DSR·DA 应答）；配置与资源上限；根目录定位与诊断；真实会话 `GuestKitSession`（全部在 `#if canImport(SwiptermKit) && LUMO_GUESTKIT` 内）；无引擎时的同名空壳 | MinisKit 项目自写 |
| `MinisKit/Views/GuestKitTerminal.swift` | `@MainActor struct GuestKitTerminal: View { init() }`；UIKit 终端视图（绘制、软键盘 `UIKeyInput`、硬件键盘 `pressesBegan`、Ctrl/Alt 修饰、快捷键条、回看滚动、bracketed paste）；启动/启动中/失败/关机面板；缺依赖说明 | MinisKit 项目自写 |
| `Tests/GuestKit/VTCheck.swift` | `GuestKitVT` 的纯 Foundation 自检（不依赖 SwiptermKit / UIKit） | MinisKit 项目自写 |
| `Tests/GuestKit/README.md` | 本文件 | MinisKit 项目自写 |

一行上游代码都没有复制；两个 Swift 文件只 `import SwiptermKit`（在旗标内）并调用其公开 API：`LinuxRootImage.isInstalled`、`LinuxRuntime.Configuration`、`LinuxRuntime.boot`、`waitReady(.login, timeout:)`、`makeTerminal(size:)`、`login(user:on:environment:)`、`LinuxTerminal.write/read/resize/close`、`LinuxProcess.termination`、`LinuxRuntime.suspend/resume/shutdown`。没有私有符号、没有 `@_spi`、没有 C 接口直调。

## 许可（分开说明）

- **本次新增的 4 个文件**：由 MinisKit 项目自行编写，随 MinisKit 按其自身许可证发布，不带入任何上游条款。
- **SwiptermKit（被调用的上游包）**：GPL-3.0-or-later，`Copyright (C) 2026 by nekohasekai <i@sekai.icu>`，并附加命名约束：
  > In addition, no derivative work may use the name or imply association with this application without prior consent.
  其 `Package.swift` 还引用一个预编译二进制 `LibSwipterm.xcframework`（GitHub Release 下载，带 checksum）和 `initramfs.cpio.gz` 资源，并链接 `libarchive`、`z`。
- **后果**：一旦打开 `LUMO_GUESTKIT` 并把 SwiptermKit 链接进 App，分发的整体就属于 GPLv3 衍生作品，需要按 GPLv3 兼容方式开源/授权，并且不得用上游名称宣传或暗示关联。未打开该旗标时，即便工程里加了包，也不会编译任何上游代码。
- 为避免命名问题，本实现自身的类名、旗标（`LUMO_GUESTKIT`）、目录（`GuestKit/root`）、界面标题一律用 GuestKit；只有「依赖说明」和引擎信息里为让你能加对依赖而事实性写出包名。

## 需要你在 `project.yml` 里加的依赖（准确写法）

```yaml
packages:
  SwiptermKit:
    url: https://github.com/swipt-automation/SwiptermKit
    revision: 6adc43a7b690d163957db90fb48c04eb83539c48   # 固定提交，不用分支、不用 from/exactVersion

targets:
  MinisKit:
    dependencies:
      - package: SwiptermKit
        product: SwiptermKit
    settings:
      configs:
        Debug:
          SWIFT_ACTIVE_COMPILATION_CONDITIONS: "$(inherited) DEBUG LUMO_GUESTKIT"
        Release:
          SWIFT_ACTIVE_COMPILATION_CONDITIONS: "$(inherited) LUMO_GUESTKIT"
```

要点：

1. 上游 `Package.swift` 是 `swift-tools-version: 6.2`、`platforms: [.iOS(.v17), .macOS(.v14)]`，需要支持它的 Xcode（26 及以上）；上游自带的 `Package.resolved` 把该提交标为 `0.2.2026112502`，如果你更想按版本钉，可改用 `exactVersion: 0.2.2026112502`，二选一，别同时写。
2. XcodeGen 的 `revision:` 对应 Xcode 的 revision 需求（直接钉 commit）；`xcodegen generate` 后包由 SwiftPM 拉取，**交付目录里不放任何二进制**。
3. `SWIFT_ACTIVE_COMPILATION_CONDITIONS` 目前 `MinisKit` target 没设过，上面按 Debug/Release 分开写是为了保住 `DEBUG`；你若有自己的写法，只要最终包含 `LUMO_GUESTKIT` 即可。
4. 上游 target 自带 `linkerSettings: -larchive -lz`；本 App 已经在 `OTHER_LDFLAGS` 里链 `-lz`。`libarchive` 与现有 `libish.a` 的符号冲突只能在真机链接时确认，这一步我没法替你验证。
5. 包内的 `LibSwipterm.xcframework`、`initramfs.cpio.gz` 由 SwiftPM 下载进 `SourcePackages`，不在本仓库里；我也没有下载、没有运行其中任何二进制或脚本。

## 启动镜像的必要条件（引擎约束，不是我能绕过的）

`LinuxRuntime.boot` 只接受**根目录**，不能直接挂裸 ext4 文件或单放的 `Image` 文件：

- 目录内必须有 `swipterm.json`（`{"version": 2}`）和 `root.ext4`，由上游公开接口 `LinuxRootImageBuilder` / `LinuxRootImage.install` / `LinuxRootImage.export` 产生（`LinuxRootImage.isInstalled(at:)` 校验）。**如果你的「已导入镜像」不是这种根目录，本入口不能直接用**，需要先用上游 builder 转成根目录；本次没有写转换流程。
- 内核必须装在 `root.ext4` 里（`/boot/vmlinuz-*`、`/boot/Image` 等，或 NixOS 布局），且是**小端、4K 页的 ARM64 内核**；不满足时引擎抛 `KernelUnavailableError`（逐条给出哪个内核为什么不能启动），本实现原样显示这些原因。
- 同一根目录同时只能被一个运行中的会话占用（引擎用 `flock` 上锁，冲突报 `EBUSY`，已本地化提示）。
- 默认初始化方式为 `.managed`：不运行镜像自带 `/sbin/init`，由客户机代理直接提供登录会话，对任意导入 rootfs 最稳；镜像本身能正常开机时可在 `GuestKitConfiguration.initMode` 改成 `.system`。
- 账户默认 `root`，不在镜像 `/etc/passwd` 里会得到 `ENOENT` 的明确提示。

目录查找顺序（`GuestKitRootLocator`）：

1. 环境变量 `LUMO_GUESTKIT_ROOT`
2. `UserDefaults` 键 `guestkit.rootPath`
3. `Application Support/GuestKit/root`（首选）
4. `Documents/GuestKit/root`

只在 App 自己的沙盒里找，不扫其它 App 容器；不自动下载镜像；不写客户机文件系统（只在内存里给 `/etc/hostname` 之类的虚拟化配置，不落盘改镜像）。

## 行为与资源上限

| 项目 | 值 | 位置 |
| --- | --- | --- |
| 内存 | 默认 512 MiB，钳到 256–2048 MiB（上游默认值下限也是 256 MiB） | `GuestKitConfiguration.memoryMiB / memoryBytes` |
| vCPU | 默认 2，钳到 1–4 | `cpuCount / cpus` |
| 终端尺寸 | 列 2–400、行 2–200，随视图尺寸同步给客户机 PTY | `GuestKitConfiguration.columnRange / rowRange` + `GuestKitSession.resize` |
| 回看缓冲 | 400 行；每行最多 400 格 | `GuestKitVT.maxScrollbackLines` |
| 启动日志 | 只留末尾 32 KiB | `GuestKitSession.bootLogLimit` |
| 界面未接管时的输出 | 最多挂起 64 KiB，超出丢一半头部 | `pendingOutputLimit` |
| 就绪等待 | 默认 180 s；登录 `EAGAIN` 重试 20 次 × 150 ms | `readyTimeout` / `openShell` |
| 后台 | `scenePhase != .active` → `runtime.suspend()`，回前台 `resume()`，不关机 | `setPaused(_:)` |

非 JIT：从不调用 `LinuxRuntime.prepareJIT()`（那是需要调试器的路径），启动前还显式把 `LinuxRuntime.isJITEnabled = false`，引擎默认走解释器。

边界（刻意不做）：不调试/不配对、不请求额外 entitlement、不注入、不调用私有 API、不管理本 App 以外的进程、不触碰现有 iSH（`Alpine/*`、`LinuxTerminalKit`、`AlpineSession`、`project.yml` 一概未改）。宿主命令目录传 `nil`，客户机里不注册任何宿主命令，窗口里也没有任何把宿主能力暴露给客户机的入口。

## 界面 / 交互

- `@MainActor struct GuestKitTerminal: View { init() }`，放在 `NavigationStack` 下；自带 `.navigationTitle("GuestKit 终端")`，不自己再套一层 `NavigationStack`（信息面板是独立 `sheet`）。不会自动启动：首屏显示根镜像位置、要求和资源上限，点「启动引擎」才开机。
- 状态条：指示灯、步骤/内核/会话状态、唤起键盘、关机、引擎信息（含启动日志、查过的根目录、复制日志）。
- 终端输入：
  - 软键盘：`UIKeyInput`；关掉自动大写、自动纠错、拼写检查。
  - 硬件键盘：`pressesBegan` 识别 Esc/Tab/回车/退格/前删/四个方向/Home/End/PageUp/PageDown；`Ctrl+字母` 转 `0x01–0x1A`（Ctrl-C = `0x03`，交给客户机行规程产生 SIGINT）；`Alt+键` 作 ESC 前缀；`Cmd` 组合不拦截，留给系统粘贴。
  - 快捷键条：`Esc`、`Tab`、`Ctrl`（锁存，下一个软键盘字符转控制字节）、`⌃C`、`⌃D`、`⌃Z`、`⌃L`、`←↑↓→`、`粘贴`（处于 bracketed paste 模式时自动包 `ESC[200~ … ESC[201~`）。
  - 方向键按 `DECCKM`（`?1h/?1l`）在 `ESC O x` 与 `ESC [ x` 间切换。
- 终端解析（`GuestKitVT`，自写）：UTF-8 增量解码（允许单字节拆喂）、C0 控制、CR/LF/BS/TAB、延迟换行、CSI 光标/擦除/插删字符与行/滚动/滚动区域、SGR（0/1/2/3/4/7/8/22/23/24/27/30–37/38·48 的 256 色与真彩色/39/40–47/49/90–97/100–107）、DEC 私有模式 `?1 ?7 ?25 ?47 ?1047 ?1048 ?1049 ?2004`、OSC 0/2 标题、DCS/APC 等字符串整段跳过、DSR `6n` 与 DA 应答、备用屏幕与主屏保存/恢复。
- 明确不支持的终端特性（避免误以为支持）：鼠标上报（`?1000/?1002/?1003/?1006` 只记录不回应，触摸用于回看滚动）、自定义制表位、光标形状（DECSCUSR）、G0/G1 字符集切换（只吃掉指示符）、下划线与斜体不单独绘制（`NSAttributedString` 只带字体/前景/背景色；bold 用粗体字重、dim 用半透明）、真「隐藏」属性简化为暗淡。宽字符按 2 列排版，但绘图用等宽字体推进，个别非等宽中文字形可能略有偏移。
- 回看：单指上下拖动；任何输入会回到底部。

## 自检

```sh
cd /var/minis/workspace/ios-apps/MinisKit   # 或你的仓库根目录
xcrun --sdk macosx swiftc -parse-as-library \
  MinisKit/Core/GuestKitSession.swift Tests/GuestKit/VTCheck.swift \
  -o /tmp/lumo-guestkit-vt && /tmp/lumo-guestkit-vt
```

`VTCheck.swift` 只验证自写的 `GuestKitVT`（15 组：打印/换行/回看/SGR/宽字符/插删/滚动区域/备用屏幕/应答/控制字符/UTF-8 跨块/OSC/DCS/复位/尺寸变化/回看上限定长）和「独立编译时走缺依赖分支」。**这些用例我没有在本机跑过**（这里没有 Swift 工具链，按要求也不做云编译）；请你在 Mac 上跑一遍，失败项会逐条打印。

真实引擎路径（定位镜像 → boot → `waitReady(.login)` → 建终端 → `login` → 收发 → 关机）只能在装有 iOS SDK 与上游包后于设备上验证。我所在环境没有 Swift 编译器、也无法运行 iOS 二进制，所以这部分属于**按公开 API 源码适配完成、未经编译/真机验证**；如果 Xcode 报错或引擎行为与文档不符，请把错误原文发我，我按实际 API 修正。

## 已知风险与诚实说明

1. **未经编译**：当前环境无 Swift 工具链，新增源码是按上游 `6adc43a…` 的公开 API 手写的，未编译、未真机运行。最可能出问题的点：`UIKeyInput`/`UITextInputTraits` 的 `@objc` 属性声明、`pressesBegan` 与系统插入的边界、上游包与现有 `libish.a` 的链接冲突。
2. **镜像格式受限**：如上一节，必须是上游 builder 装好的根目录；直接的 `.ext4` 文件、单独的 `Image` 文件不受公开 API 支持，我没有用私有接口绕过。
3. **iPad 外接键盘**：`pressesBegan` 的硬件键映射按标准 `UIKeyboardHIDUsage` 写，个别第三方键盘的键码可能不在映射内，此时会退回系统默认处理。
4. **许可**：启用即触发 GPLv3 分发义务与上游命名约束，见上文。
