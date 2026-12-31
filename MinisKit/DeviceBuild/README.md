# Lumo Studio 1.8.0 (16) · 可选真机编译版

Studio 保留 Lumo 的 GuestKit、iSH、MCP、Ultra 探测、桌宠等功能，另在 **设置 → 私有运行区 → 本机打包台** 加入 iPhone Swift 编译与导出。它使用 `project-studio.yml`；普通 `project.yml`、`project-guest.yml` 不引入这些编译组件。这是实验性功能，不是完整 Xcode，也不在设备上重新构建 Lumo 自己。

## 使用

1. 发布包采用 ad hoc 占位签名，安装前请用自己的有效开发证书重新签名，包括嵌套代码。未提供证书或 Apple SDK。
2. 本机打包台可离线导入自己从 [Apple](https://developer.apple.com/download/all/?q=Xcode%2027.2) 获取的原版 `Xcode_27.2.xip`（构建 27B52；仅这个版本），或用固定上游 `scripts/make-sdk-slice.py --zip /tmp/sdk.zip --index <本目录>/iphoneos-27.2.json "$(xcrun --sdk iphoneos --show-sdk-path)"` 生成的切片。索引由固定摘要保护，安装时逐文件校验 6614 个条目。不要上传 SDK 或用户凭据。预留 XIP、解压、缓存和编译的空间。
3. 载入示例或文件夹、.swift、项目 ZIP。项目限 128 个 Swift 文件、源码总计 4 MiB，项目文件最多 512 个、每个 8 MiB、合计 32 MiB。资源放在 `Resources/` 内。只处理可信的单目标程序；不执行工程脚本，不支持 SwiftPM、多目标、XCFramework、C 混编、资源目录编译和依赖外部宏插件的写法。SDK 中的 `@State` 可能需要宏；见不依赖外部宏的示例。
4. 检查源码快照和 Bundle ID，先点「只检查 Swift 类型」，再确认编译。使用 Swift 6.4.2 前端（Swift 5 语言模式）和 ld64.lld，校验设备架构、Mach-O、LC_MAIN、签名结构、权限和 CRC 后写入 `Documents/StudioExports`。生成的 IPA 仍需重签。首次编译可占用较多内存，建议先关闭其他引擎。停止只在阶段之间生效；编译器与 App 同进程，不要输入不信任的代码。
5. 主 Agent 的 `ios_project` 支持 `status`、`inspect`、`stage`。仅完全权限，可检查 `work/` 下的项目；用户同意后加载快照，不允许从工具、子 Agent 或 MCP 自动发起编译、安装、分享。其余功能参阅仓库根目录 LUMO-AGENT.md。

## 从源代码重建

完整设备流程见 `.github/workflows/studio.yml`（只有手动或由手动工作流调用），参考宿主为 Xcode 27.2 (27B52)、macOS arm64，使用 Apple 官方工具，设备端不需 JIT。仓库根目录下进入 MinisKit：

- `python3 DeviceBuild/prepare.py --sources-only` 核对移植文件及索引；`python3 DeviceBuild/prepare.py` 校验获取的 arm64 ToolchainKit、Clang 21 头文件和 LLVM compiler-rt 21.1.8 源码。可用 `--offline` 指定已预取到 `.downloads` 的文件。`llvm_runtime.py` 从开源 C 文件构建常用内建函数，不复制 Xcode 自带静态库或宏插件。
- `sh Tests/Studio/check.sh` 验证 ZIP 与 SDK 索引并对 iPhone 前端进行类型检查。`node --test --test-concurrency=1 Tests/*/*.test.mjs Tests/GuestKit/command_script_check.mjs` 运行离线回归。额外 GuestKit API 自检及设备依赖准备见工作流；必须完成 iSH、Alpine、GuestKit ext4、字体、NodeMobile 和 llama.cpp 步骤。
- `xcodegen generate --spec project-studio.yml`，按工作流编译 Release iphoneos，嵌套签名、验证和归档。签名身份不属于本仓库；请按本机开发配置生成你自己的签名。

## 来源和许可证

本版 **Studio 组合程序** 按 GNU AGPLv3 条件分发，GPLv3 组件按相应条款组合；不重写原 Lumo MIT 源文件及各依赖的独立许可。无任何担保。公开分发请保留署名、许可和对应版本的完整源代码及构建说明。源码入口：https://github.com/hhhhhhhhhhsggj/ios-apps/releases/tag/v1.8.0 。

- [Appwright 源代码](https://github.com/blackpaw-studio/appwright/tree/1bc4ef31494c67aecc2c69fdc706c04ce4c3247a) © 2026 Blackpaw Studio。移植日期 2026-12-31，详见 upstream.json。使用上游原创文件的 AGPL-3.0-or-later 授权，做了命名隔离、本地 CRC、摘要、资源适配及手动离线 XIP 接入。未嵌入其 LiveContainer。预构建静态编译器、接口、补丁及构建配方：同一上游的 `host/Toolchain`、`scripts`、`patches`、`docs/building.md`、`Notices/ToolchainKit-SOURCES.txt` 和 `toolchain.json`。许可全文和保留声明在 `Notices/`。
- [LLVM compiler-rt 21.1.8](https://github.com/llvm/llvm-project/releases/download/llvmorg-21.1.8/compiler-rt-21.1.8.src.tar.xz) · Apache-2.0 WITH LLVM-exception；[iSH ARM64](https://github.com/OpenMinis/ish-arm64/tree/8a61cd5d3a6e226d6a56cfd556123b8658225f69) 与 [GuestKit 的上游](https://github.com/swipt-automation/SwiptermKit/tree/36655225094ced8b267d4398f4dcd95cec1d77e0) · GPLv3 系列及原有命名限制；本项目独立维护，不代表上游。其他依赖的来源和版本见工作流、ISHBuild、LLMBuild、project-guest.yml。编译出的自有项目仍须根据你使用的组件审查其分发权利。
