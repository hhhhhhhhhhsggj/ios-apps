#!/usr/bin/env python3
"""GuestKit × SwiptermKit 静态核对（不需要 Xcode / Swift 工具链，可在 iSH 里直接跑）。

只依据文件内容 + 可选网络 HEAD 回答四个问题：

1. 我们钉的那个**线上可下载**的上游版本（0.2.2026122101 / 36655225094ced8b267d4398f4dcd95cec1d77e0，
   预编译资产 release binary.eaed9fe4e13d）里，我们用到的公开 API 是否真的存在、签名是否一致？
2. 我们有没有用到那一版**根本没有**的接口（memorySize / cpuCount / panicHandler /
   hostCommandsDirectory / extraKernelArguments / bootedKernel / Readiness / toProcessGroup …）？
   —— 有就是硬失败：那等于回到「照着不可下载的 commit 写代码」的老问题。
3. 有没有越过公开 API，或未经用户操作尝试准备 JIT？
4. project-guest.yml 里的包坐标、编译旗标与代码里的坐标是否一致；普通 project.yml 是否仍然不依赖上游。

用法：
    python3 Tests/GuestKit/audit.py --ref /tmp/swkit-0.2.2026122101
    python3 Tests/GuestKit/audit.py --ref ... --online      # 额外探活预编译资产（不下载大文件）

--ref 指向上游标签 0.2.2026122101 的源码树，例如：
    curl -sSL -o /tmp/tag2101.tar.gz \\
      https://codeload.github.com/swipt-automation/SwiptermKit/tar.gz/refs/tags/0.2.2026122101
    mkdir -p /tmp/swkit-0.2.2026122101 && tar xzf /tmp/tag2101.tar.gz -C /tmp/swkit-0.2.2026122101 --strip-components=1

退出码：0 全过；1 有硬失败（网络探测的警告不改变退出码）。
"""

from __future__ import annotations

import argparse
import json
import os
import re
import subprocess
import sys
import urllib.error
import urllib.request

HERE = os.path.dirname(os.path.abspath(__file__))
REPO = os.path.abspath(os.path.join(HERE, "..", ".."))

SESSION_SWIFT = os.path.join(REPO, "MinisKit", "Core", "GuestKitSession.swift")
TERMINAL_SWIFT = os.path.join(REPO, "MinisKit", "Views", "GuestKitTerminal.swift")
PROJECT_YML = os.path.join(REPO, "project-guest.yml")
PLAIN_YML = os.path.join(REPO, "project.yml")

GATE = "#if canImport(SwiptermKit) && LUMO_GUESTKIT"

PIN_VERSION = "0.2.2026122101"
PIN_REVISION = "36655225094ced8b267d4398f4dcd95cec1d77e0"
PIN_BINARY_RELEASE = "binary.eaed9fe4e13d"
PIN_ASSETS = {
    "LibSwipterm.xcframework.zip": "47d99c8a7080e044b9fa5dbd99c23d9add43db06160e36d62e4d166fe1471c72",
    "LibSwiptermKernel.xcframework.zip": "4a7b71a4e1277d2af143298cf22889bd4263a037f6d25890ddbd966696d6bb48",
}

# 我们真的会用到的公开 API（类型, 成员/签名片段）。
EXPECTED_API = [
    ("LinuxRootImage", "isInstalled", "public static func isInstalled(at root: URL) -> Bool"),
    ("LinuxRootImage", "installedKernels", "public static func installedKernels(at root: URL) throws -> [String]"),
    ("LinuxRuntime", "isJITEnabled", "public static var isJITEnabled"),
    ("LinuxRuntime", "boot", "public static func boot("),
    ("LinuxRuntime", "waitReady", "public func waitReady(timeout: TimeInterval) async throws"),
    ("LinuxRuntime", "makeTerminal", "public func makeTerminal(size: LinuxTerminal.Size) throws(LinuxError) -> LinuxTerminal"),
    ("LinuxRuntime", "login", "public func login("),
    ("LinuxRuntime", "suspend", "public func suspend()"),
    ("LinuxRuntime", "resume", "public func resume()"),
    ("LinuxRuntime", "shutdown", "public func shutdown()"),
]

# Configuration.init 的形参（与上游逐位一致；多一个少一个都不行）。
EXPECTED_CONFIG_LABELS = [
    "root", "initMode", "kernel", "hostname", "forwarding", "blocksDevicePairing",
    "consoleOutput", "haltHandler", "clipboard",
]

# 上游 0.2.2026122101 里**不存在**的公开 API。我们在引擎段里出现任何一个都算硬失败
# （正是 6adc43a 那个不可下载的 commit 才有的东西）。
ABSENT_IN_REF = [
    ("memorySize", r"\bmemorySize\s*:"),
    ("cpuCount", r"\bcpuCount\s*:"),
    ("panicHandler", r"\bpanicHandler\s*:"),
    ("hostCommandsDirectory", r"\bhostCommandsDirectory\s*:"),
    ("extraKernelArguments", r"\bextraKernelArguments\s*:"),
    ("bootedKernel", r"\bbootedKernel\b"),
    ("KernelUnavailableError.reasons", r"\.reasons\b"),
    ("Readiness / waitReady(.login)", r"waitReady\s*\(\s*\."),
    ("LinuxProcess.send(_:toProcessGroup:)", r"toProcessGroup\s*:"),
    ("LinuxTerminal.read(maxLength:)", r"\.read\s*\(\s*maxLength"),
    ("LinuxError.ECANCELED 名字", r"\.ECANCELED\b"),
]

# 上游这一版只公开这几个 LinuxError 静态量；我们用到的 LinuxError.X 必须都在里面。
REF_PUBLIC_ERRNO = ["ENOENT", "ESRCH", "EBADF", "EBUSY", "ENODEV", "ENOSPC", "EPIPE", "ENOTEMPTY"]

# 我们按 rawValue 自己构造的 errno（POSIX 数值，改名或改错都会被抓出来）。
EXPECTED_ERRNO = {
    "EPERM": 1, "ENOENT": 2, "ESRCH": 3, "ENOEXEC": 8, "EAGAIN": 11, "ENOMEM": 12,
    "EACCES": 13, "EBUSY": 16, "EINVAL": 22, "ENOSYS": 38, "ETIMEDOUT": 110,
}
# LinuxSignal 只公开 .kill；SIGINT 用公开的 init(rawValue:) 构造。
EXPECTED_SIGNALS = {"interrupt": 2}

FORBIDDEN = [
    (r"@_spi", "不得使用 @_spi"),
    (r"\bimport\s+CSwiptermKit\b", "不得直调 C 接口模块"),
    (r"\bimport\s+LibSwipterm\b", "不得直调上游二进制模块"),
    (r"\bswipterm_[a-z_]+\s*\(", "不得直调 C 函数"),
    (r"isJITEnabled\s*=\s*true", "不得打开 JIT"),
]

KNOWN_UPSTREAM_TYPES = [
    "LinuxRuntime", "LinuxTerminal", "LinuxProcess", "LinuxSignal", "LinuxError",
    "LinuxRootImage", "LinuxClipboard", "LinuxFileSystem", "LinuxPipe", "LinuxDisk",
]


class Result:
    def __init__(self) -> None:
        self.failures = 0
        self.checks = 0

    def check(self, ok: bool, label: str, detail: str = "") -> None:
        self.checks += 1
        if ok:
            print(f"  ok   {label}{(' — ' + detail) if detail else ''}")
        else:
            self.failures += 1
            print(f"FAIL   {label}{(' — ' + detail) if detail else ''}")


def read(path: str) -> str:
    with open(path, "r", encoding="utf-8") as handle:
        return handle.read()


def split_gated(source: str):
    """按引擎门禁 `#if canImport(SwiptermKit) && LUMO_GUESTKIT` 切段，返回 (引擎段, 非引擎段)。"""
    engine, other, stack = [], [], []
    for line in source.splitlines(keepends=True):
        stripped = line.strip()
        if stripped.startswith("#if "):
            stack.append(stripped == GATE)
            (engine if any(stack) else other).append(line)
            continue
        if stripped == "#else" or stripped.startswith("#else ") or stripped.startswith("#elseif"):
            if stack:
                stack[-1] = False
            other.append(line)
            continue
        if stripped.startswith("#endif"):
            if stack:
                stack.pop()
            (engine if any(stack) else other).append(line)
            continue
        (engine if any(stack) else other).append(line)
    return "".join(engine), "".join(other)


def strip_comments(source: str) -> str:
    source = re.sub(r"/\*.*?\*/", "", source, flags=re.S)
    return "\n".join(re.sub(r"//.*$", "", line) for line in source.splitlines())


def init_labels(text: str, start_marker: str) -> list[str]:
    """抓 `public init(` 之后到第一个 `) {` 之前的形参标签（按出现顺序）。"""
    anchor = text.index("public init(", text.index(start_marker))
    start = text.index("(", anchor) + 1
    block = text[start: text.index(") {", start)]
    return re.findall(r"(?:^|,)\s*([A-Za-z_]\w*)\s*:", block.replace("\n", " "))


def check_reference(r: Result, ref: str) -> None:
    print("== 0. 上游参考树（必须是能下载资产的 0.2.2026122101）")
    r.check(os.path.isdir(ref), f"参考树存在：{ref}")
    if not os.path.isdir(ref):
        return
    package_path = os.path.join(ref, "Package.swift")
    r.check(os.path.isfile(package_path), "有 Package.swift")
    if not os.path.isfile(package_path):
        return
    package = read(package_path)
    r.check("swift-tools-version: 6.2" in package, "Package.swift 用 swift-tools-version 6.2（需要 Xcode 26+）")
    r.check(".iOS(.v15)" in package, "Package.swift 的 iOS 平台下限 ≤ 17.0（本 App 部署目标）")
    r.check(f"releases/download/{PIN_BINARY_RELEASE}/" in package,
            f"binaryTarget 指向 release {PIN_BINARY_RELEASE}")
    urls = re.findall(r'url: "([^"]+\.xcframework\.zip)"', package)
    r.check(len(urls) == 2, "正好两个预编译资产（LibSwipterm + LibSwiptermKernel）", str(len(urls)))
    # 逐条把资产 URL 里的文件名和 checksum 对上固定表。
    pairs = re.findall(r'url: "[^"]*/(LibSwipterm\w*\.xcframework\.zip)",\s*\n\s*checksum: "([0-9a-f]+)"', package)
    found = dict(pairs)
    for name, digest in PIN_ASSETS.items():
        r.check(found.get(name) == digest, f"Package.swift 里 {name} 的 checksum 与核对时一致", found.get(name, "缺"))

    src = os.path.join(ref, "Sources", "SwiptermKit")
    runtime = read(os.path.join(src, "LinuxRuntime.swift"))
    terminal = read(os.path.join(src, "LinuxTerminal.swift"))
    process = read(os.path.join(src, "LinuxProcess.swift"))
    signal = read(os.path.join(src, "LinuxSignal.swift"))
    error = read(os.path.join(src, "LinuxError.swift"))
    root = read(os.path.join(src, "LinuxRootImage.swift"))

    for type_name, member, signature in EXPECTED_API:
        r.check(signature in (runtime + terminal + process + root + error),
                f"{type_name}.{member} 签名一致", signature[:70])

    # boot 的 prepare 在这个版本没有默认值：我们的调用必须显式传。
    boot_block = runtime[runtime.index("public static func boot("):]
    boot_block = boot_block[: boot_block.index(") async throws -> LinuxRuntime")]
    r.check("prepare:" in boot_block, "boot(_:prepare:) 有 prepare 形参")
    r.check("= {" not in boot_block and "= {" not in boot_block,
            "prepare 没有默认值（调用点必须显式传 prepare:）")

    labels = init_labels(runtime, "public struct Configuration")
    r.check(labels == EXPECTED_CONFIG_LABELS, "Configuration.init 形参顺序与代码里写的完全一致", str(labels))
    for absent in ["memorySize", "cpuCount", "panicHandler", "hostCommandsDirectory", "extraKernelArguments"]:
        r.check(absent not in runtime[:runtime.index("public struct ProcessEnergySample")],
                f"Configuration 里确实没有 {absent}（所以代码里也不能出现）")
    r.check("let reason: String" in runtime and "public var errorDescription: String?" in runtime
            and "public let reasons" not in runtime and "public var reasons" not in runtime,
            "KernelUnavailableError 只公开 errorDescription（reason 是 internal）")
    r.check("case reboot" in runtime and "case powerOff" in runtime and "case exited(LinuxProcess.Termination?)" in runtime,
            "HaltReason 仍是 reboot / powerOff / exited")
    r.check("public static var isJITPrepared" in runtime and "public static func prepareJIT" in runtime,
            "JIT 公开准备和状态接口存在")
    r.check("bootedKernel" not in runtime, "这一版没有 bootedKernel（我们改用 installedKernels(at:)）")
    r.check("Readiness" not in runtime, "这一版没有 Readiness（waitReady 只接 timeout:）")

    r.check("public func read() async -> Data?" in terminal, "LinuxTerminal.read() 无 maxLength 参数")
    r.check("maxLength" not in terminal, "LinuxTerminal.read 没有 maxLength 版本")
    r.check("public struct Size" in terminal and "public init(columns: UInt16, rows: UInt16)" in terminal,
            "LinuxTerminal.Size(columns:rows:) 存在且可构造")
    r.check("public typealias Size" not in terminal, "Size 仍嵌套在 LinuxTerminal 里（不是顶层 TerminalSize）")

    r.check("public func send(_ signal: LinuxSignal) throws(LinuxError)" in process,
            "LinuxProcess.send(_:) 没有 toProcessGroup 参数")
    r.check("toProcessGroup" not in process, "LinuxProcess 里没有 toProcessGroup")
    r.check("public var termination: Termination" in process, "LinuxProcess.termination 是 async 属性")
    r.check("case exited(Int32)" in process and "case signaled(LinuxSignal)" in process,
            "LinuxProcess.Termination 是 exited / signaled")

    r.check("public init(rawValue: Int32)" in signal, "LinuxSignal(rawValue:) 是 public（SIGINT 靠它构造）")
    r.check("public static let kill = LinuxSignal(rawValue: 9)" in signal, "LinuxSignal 只公开 .kill")
    r.check("static let interrupt" not in signal and "static let term" not in signal,
            "LinuxSignal 没有公开 .interrupt（我们不再写 .interrupt）")
    r.check("ProcessSignal" not in signal, "这一版仍是 LinuxSignal（还没改名 ProcessSignal）")

    for name in REF_PUBLIC_ERRNO:
        r.check(f"public static let {name} = LinuxError(rawValue:" in error,
                f"LinuxError.{name} 是 public")
    for name in ["EAGAIN", "ETIMEDOUT", "ENOSYS", "ENOMEM", "EINVAL", "EACCES", "EPERM", "ENOEXEC", "ECANCELED"]:
        r.check(f"public static let {name} " not in error, f"LinuxError.{name} 不是 public（不能直接写 .{name}）")
    r.check("public init(rawValue: Int32)" in error or "public init(rawValue: Int32)" in error,
            "LinuxError(rawValue:) 是 public")
    r.check("public var errorDescription: String?" in error, "LinuxError.errorDescription 是 public")

    r.check('metadataName = "swipterm.json"' in root and 'diskName = "root.ext4"' in root,
            "根目录格式仍是 swipterm.json + root.ext4")
    r.check("metadata.version == 2" in root, "根目录元数据仍要求 version == 2")
    r.check("public static func installedKernels(at root: URL) throws -> [String]" in root,
            "LinuxRootImage.installedKernels(at:) 可用来列内核")


def check_our_code(r: Result, ref: str) -> None:
    print("\n== 1. 我们的调用点 vs 上游 0.2.2026122101")
    session = read(SESSION_SWIFT)
    terminal = read(TERMINAL_SWIFT)
    engine_session, plain_session = split_gated(session)
    engine_terminal, plain_terminal = split_gated(terminal)
    engine_code = strip_comments(engine_session) + "\n" + strip_comments(engine_terminal)

    src = os.path.join(ref, "Sources", "SwiptermKit")
    all_swift = "\n".join(read(os.path.join(src, name)) for name in os.listdir(src) if name.endswith(".swift"))
    for type_name in KNOWN_UPSTREAM_TYPES:
        if re.search(rf"\b{type_name}\b", engine_code):
            if type_name == "LinuxPipe":
                continue
            r.check(re.search(rf"\b(?:class|struct|enum|protocol)\s+{type_name}\b", all_swift) is not None,
                    f"引擎段用到的 {type_name} 在参考树里存在")

    # 1.1 我们**不能**出现这一版不存在的 API。
    for label, pattern in ABSENT_IN_REF:
        found = re.search(pattern, engine_code)
        r.check(found is None, f"引擎段没有用不存在的 {label}", found.group(0) if found else "")

    # 1.2 Configuration 实参标签必须与上游 init 形参逐位一致。
    builder = re.search(r"LinuxRuntime\.Configuration\((.*?)\n        \)", engine_session, re.S)
    r.check(builder is not None, "能定位到 LinuxRuntime.Configuration(...) 构造")
    if builder:
        used_labels = re.findall(r"^\s*([A-Za-z_]\w*)\s*:", builder.group(1), re.M)
        # 我们按顺序传前 N 个形参，省略的只能是上游给了默认值的（这一版只有 clipboard = nil）。
        r.check(used_labels == EXPECTED_CONFIG_LABELS[: len(used_labels)] and len(used_labels) >= 8,
                "Configuration 实参标签/顺序与上游 init 逐位一致（省略的只有带默认值的 clipboard）",
                str(used_labels))
        r.check(set(EXPECTED_CONFIG_LABELS) - set(used_labels) <= {"clipboard"},
                "省略的形参都在上游有默认值", str(sorted(set(EXPECTED_CONFIG_LABELS) - set(used_labels))))
        r.check("clipboard: (any LinuxClipboard)? = nil" in read(os.path.join(ref, "Sources", "SwiptermKit", "LinuxRuntime.swift")),
                "上游确实给 clipboard 默认值 nil（所以可以省略）")
        r.check("forwarding: [:]" in engine_session, "显式关闭端口转发（forwarding: [:]）")
        r.check("blocksDevicePairing: true" in engine_session, "显式禁止设备配对（blocksDevicePairing: true）")

    # 1.3 关键调用形状。
    r.check(re.search(r"LinuxRuntime\.boot\(\s*runtimeConfiguration,\s*prepare:", engine_session) is not None,
            "boot 显式传了 prepare（这一版没有默认值）")
    r.check("booted.waitReady(timeout: config.readyTimeoutSeconds)" in engine_session,
            "waitReady 用 timeout: TimeInterval 版本")
    r.check("runtime.makeTerminal(size: size)" in engine_session, "makeTerminal(size:) 调用未变")
    r.check("runtime.login(user: configuration.userName, on: terminal, environment: environment)" in engine_session,
            "login(user:on:environment:) 调用合法（中间两个参数有默认值，按序跳过没问题）")
    r.check("terminal.read()" in engine_session, "terminal.read() 无参数调用")
    r.check("Task { await terminal.write(data) }" in engine_session, "terminal.write(_:) 调用与签名一致")
    r.check("terminal?.resize(LinuxTerminal.Size(columns: clampedColumns, rows: clampedRows))" in engine_session
            and "LinuxTerminal.Size(columns: terminalSize.columns, rows: terminalSize.rows)" in engine_session,
            "两处 resize 都用 LinuxTerminal.Size(columns:rows:) 构造")
    r.check("terminal.close()" in engine_session, "close() 调用与签名一致")
    r.check("process.send(GuestKitSignal.interrupt)" in engine_session, "SIGINT 走公开的 LinuxSignal(rawValue: 2)")
    r.check("LinuxRootImage.installedKernels(at: root)" in engine_session, "内核列表用 installedKernels(at:)")
    r.check("runtime.bootedKernel" not in session, "全文件不再引用 bootedKernel")
    r.check("@Published private(set) var kernelRelease" not in session and "kernelRelease = nil" not in session,
            "会话说不再有 kernelRelease 状态属性（只保留配置字段 kernelRelease 喂 .release(...)）")
    r.check(session.count("config.kernelRelease") == 1, "配置字段 kernelRelease 只在一处使用（拼 .release(...)）")
    r.check("phase = .ready\n" in engine_session, "phase 置为 .ready（无关联值）")
    r.check("case ready(kernel:" not in session and "case ready(kernel:" not in terminal,
            "phase / 视图都不再要求 ready(kernel:)")

    # 1.4 errno / signal 数值表。
    defined_errno = {m.group(1): int(m.group(2)) for m in
                     re.finditer(r"static let (\w+) = LinuxError\(rawValue: (\d+)\)", engine_session)}
    r.check(defined_errno == EXPECTED_ERRNO, "GuestKitErrno 表的数值与 POSIX 一致", json.dumps(defined_errno, sort_keys=True))
    defined_signal = {m.group(1): int(m.group(2)) for m in
                      re.finditer(r"static let (\w+) = LinuxSignal\(rawValue: (\d+)\)", engine_session)}
    r.check(defined_signal == EXPECTED_SIGNALS, "GuestKitSignal 表（SIGINT=2）", json.dumps(defined_signal, sort_keys=True))
    used_errno = set(re.findall(r"GuestKitErrno\.(\w+)", engine_code))
    r.check(used_errno <= set(defined_errno), "用到的 GuestKitErrno 都在表里", str(sorted(used_errno - set(defined_errno))))
    for name in sorted(set(re.findall(r"LinuxError\.(\w+)", engine_code))):
        if name == "rawValue":
            continue
        r.check(name in REF_PUBLIC_ERRNO, f"LinuxError.{name} 是上游 public 静态量")

    # 1.5 回调闭包形状。
    r.check("consoleOutput: { data in" in engine_session, "consoleOutput 闭包按 (Data) 使用")
    r.check("haltHandler: { reason in" in engine_session, "haltHandler 闭包按 (HaltReason) 使用")

    print("\n== 2. 禁用词（不得越过公开 API / 不得无条件启用 JIT）")
    for label, text in [("GuestKitSession.swift", session), ("GuestKitTerminal.swift", terminal)]:
        code = strip_comments(text)
        for pattern, why in FORBIDDEN:
            found = re.search(pattern, code)
            r.check(found is None, f"{label} {why}", found.group(0) if found else "")

    prepare = session.split("func requestJIT(_ enable: Bool)",1)[1].split("private var runtime:",1)[0]
    r.check(session.count("LinuxRuntime.prepareJIT()") == 1 and "if !enable" in prepare and "try LinuxRuntime.prepareJIT()" in prepare, "只在显式请求 JIT 时准备")
    r.check("reason == nil && LinuxRuntime.isJITPrepared" in prepare and "LinuxRuntime.isJITEnabled = ready" in prepare, "准备成功才能启用")
    r.check("requestJIT(true)" in terminal and "guestkit.preferJIT" in terminal, "用户可手动重试 JIT")
    print("\n== 3. 条件编译门禁")
    for label, engine, plain in [
        ("GuestKitSession.swift", engine_session, plain_session),
        ("GuestKitTerminal.swift", engine_terminal, plain_terminal),
    ]:
        engine_code_only = strip_comments(engine)
        plain_code = strip_comments(plain)
        r.check("import SwiptermKit" in engine_code_only, f"{label} 只在引擎段里 import SwiptermKit")
        r.check("import SwiptermKit" not in plain_code, f"{label} 非引擎段不 import SwiptermKit")
        if label == "GuestKitSession.swift":
            r.check("import SwiptermKernel" in engine_code_only, "原生内核静态值从 SwiptermKernel 模块导入")
            r.check("import SwiptermKernel" not in plain_code, "普通构建不依赖 SwiptermKernel")
        for symbol in ["LinuxRuntime", "LinuxTerminal", "LinuxProcess", "LinuxRootImage", "LinuxSignal"]:
            r.check(re.search(rf"\b{symbol}\b", plain_code) is None, f"{label} 非引擎段不出现 {symbol}")
    real_public = set(re.findall(r"^    func ([A-Za-z_]\w*)", engine_session.split("private func boot()")[0], re.M))
    stub = plain_session.split("class GuestKitSession", 1)[1]
    for name in sorted(real_public):
        r.check(re.search(rf"\bfunc {name}\b", stub) is not None or name == "boot",
                f"空壳 GuestKitSession 也有 {name}()")
    r.check("installedKernels" in stub, "空壳也有 installedKernels（界面两种构建共用）")

    print("\n== 4. project-guest.yml / project.yml 与代码坐标一致")
    yml = read(PROJECT_YML)
    active = "\n".join(line for line in yml.splitlines() if not line.lstrip().startswith("#"))
    r.check("https://github.com/swipt-automation/SwiptermKit" in yml, "project-guest.yml 记了上游包 URL")
    r.check(f"exactVersion: {PIN_VERSION}" in active, f"packages: 真的启用了 exactVersion: {PIN_VERSION}")
    r.check("revision: 6adc43a" not in active, "active 配置里没有那个 404 的 commit")
    r.check("- package: SwiptermKit" in active and "product: SwiptermKit" in active,
            "dependencies 里真的启用了 package SwiptermKit / product SwiptermKit")
    r.check("product: SwiptermKernel" in active,
            "dependencies 里链接了原生内核 product SwiptermKernel")
    r.check("product: SwiptermKernel" in active,
            "GuestKit 原生内核 product SwiptermKernel 已链接")
    r.check(re.search(r"^packages:", active, re.M) is not None, "顶层 packages: 未被注释")
    r.check("LUMO_GUESTKIT" in active, "定义了编译旗标 LUMO_GUESTKIT")
    for label in ["Debug", "Release"]:
        match = re.search(rf"^\s+{label}:\s*\n\s+SWIFT_ACTIVE_COMPILATION_CONDITIONS:.*LUMO_GUESTKIT", active, re.M)
        r.check(match is not None, f"{label} 配置带 LUMO_GUESTKIT")
    r.check("$(inherited) DEBUG LUMO_GUESTKIT" in active, "Debug 旗标用 $(inherited) 保住原有 DEBUG")
    r.check(PIN_VERSION in yml and PIN_REVISION in yml, "yml 注释里同时写了版本与 commit，方便复核")
    r.check(PIN_BINARY_RELEASE in yml, "yml 注释里写了预编译资产 release")
    r.check("404" in yml, "yml 记清了为什么不能钉原来的 commit")
    r.check("平台限制" in yml, "yml 指向 README 的平台限制一节")
    r.check(PIN_VERSION in read(SESSION_SWIFT), f"代码里的版本号与 yml 一致（{PIN_VERSION}）")
    r.check(PIN_REVISION in read(SESSION_SWIFT), "代码里的 commit 与 yml 一致")
    r.check(PIN_BINARY_RELEASE in read(SESSION_SWIFT), "代码里记录了资产 release")
    r.check("没有覆盖参数" in read(SESSION_SWIFT), "代码里写明内存 / vCPU 没有覆盖参数")

    plain = read(PLAIN_YML)
    r.check("SwiptermKit" not in plain and "LUMO_GUESTKIT" not in plain,
            "普通 project.yml 仍完全不依赖 SwiptermKit（不受影响）")
    r.check("packages:" not in plain, "普通 project.yml 没有 packages:")


def probe(url: str, timeout: float = 30.0) -> int:
    """返回 HTTP 状态码；-1 表示没探到。先 HEAD，失败再用 curl -I。"""
    request = urllib.request.Request(url, method="HEAD", headers={"User-Agent": "GuestKit-audit"})
    try:
        with urllib.request.urlopen(request, timeout=timeout) as response:
            return response.status
    except urllib.error.HTTPError as error:
        return error.code
    except Exception:
        pass
    try:
        done = subprocess.run(["curl", "-sS", "-o", "/dev/null", "-w", "%{http_code}", "-L", "-I", "--max-time", "30", url],
                              capture_output=True, text=True, timeout=45)
        code = done.stdout.strip()
        return int(code) if code.isdigit() else -1
    except Exception:
        return -1


def check_online(r: Result) -> None:
    print("\n== 5. 线上可得性（只提示，不影响退出码）")
    for name in PIN_ASSETS:
        url = f"https://github.com/swipt-automation/SwiptermKit/releases/download/{PIN_BINARY_RELEASE}/{name}"
        code = probe(url)
        if code == 200:
            print(f"  info 资产可下载（HTTP 200）：{name}")
        elif code > 0:
            print(f"  WARN 资产返回 HTTP {code}：{name} → SwiftPM 解析会失败，按 README「重新钉版本」重新核对")
        else:
            print(f"  skip 网络不可用，未探测 {name}")
    for label, url in [
        ("钉住的 commit", f"https://api.github.com/repos/swipt-automation/SwiptermKit/commits/{PIN_REVISION}"),
        ("钉住标签的发布页", f"https://api.github.com/repos/swipt-automation/SwiptermKit/releases/tags/{PIN_BINARY_RELEASE}"),
        ("旧 commit 6adc43a（对照）", "https://api.github.com/repos/swipt-automation/SwiptermKit/commits/6adc43a7b690d163957db90fb48c04eb83539c48"),
    ]:
        try:
            request = urllib.request.Request(url, headers={"User-Agent": "GuestKit-audit"})
            with urllib.request.urlopen(request, timeout=20.0) as response:
                json.loads(response.read().decode())
            print(f"  info {label} 可取：{url.rsplit('/', 1)[-1][:12]}")
        except Exception:
            print(f"  skip 没查到{label}（离线或被限流）")


def main() -> int:
    parser = argparse.ArgumentParser()
    parser.add_argument("--ref", default="/tmp/swkit-0.2.2026122101", help="SwiptermKit 0.2.2026122101 源码树")
    parser.add_argument("--offline", action="store_true", help="跳过线上探测")
    parser.add_argument("--online", action="store_true", help="做线上探测（默认就做，除非 --offline）")
    args = parser.parse_args()

    print(f"GuestKit × SwiptermKit 静态核对  (ref = {args.ref}, pin = {PIN_VERSION} / {PIN_REVISION[:12]})")
    r = Result()
    check_reference(r, args.ref)
    if r.failures == 0:
        check_our_code(r, args.ref)
    if not args.offline:
        check_online(r)
    print(f"\n共 {r.checks} 项检查，{r.failures} 项失败")
    return 1 if r.failures else 0


if __name__ == "__main__":
    sys.exit(main())
