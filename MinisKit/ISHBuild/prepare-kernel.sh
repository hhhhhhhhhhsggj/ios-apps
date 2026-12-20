#!/bin/bash
# ============================================================================
# prepare-kernel.sh - Lumo 独立分支：iSH ARM64 内核最小构建
#   profile=iphoneos（默认）：iPhoneOS arm64 设备交叉编译
#   profile=host           ：Apple silicon macOS 宿主原生编译（同一份源码/同一组选项，
#                            供 ISHBuild/test-host.sh 在云 macOS 上跑宿主自测）
# ============================================================================
# 作用
#   1. 只从 codeload 下载 pin 固定的 OpenMinis/ish-arm64 提交，下载后做 SHA-256
#      校验；不使用 git submodule（libapps / libarchive / linux 对 kernel=ish
#      三个静态库完全无用，已静态核对 meson.build），不 vendoring 任何源码。
#   2. macOS 云构建上用 meson/ninja 编译：
#        libish.a  libish_emu.a  libfakefs.a   （+ 嵌入 libish 的 guest VDSO）
#   3. 校验 VDSO 产物是真正的 aarch64 ELF（meson 在找不到交叉 clang 时只
#      touch 一个空文件而不报错，必须由本脚本拦截），并在 meson setup 之前
#      用与 meson 完全相同的参数把 VDSO 真实链接一遍（链接器/链接脚本问题
#      提前暴露，而不是等 ninja 半路失败）。
#   4. 校验实际编译命令行（compile_commands.json）：编译器必须是 Apple clang、
#      目标必须是 ios/macOS arm64、宏必须与清单一致（不依赖 meson 版本
#      对 --buildtype/-D 选项的处理细节）。
#   5. 校验三个归档的真实平台（LC_BUILD_VERSION：iphoneos=IOS / host=MACOS）、
#      架构（lipo）与导出符号（每个符号归属到真正定义它的那个库）。
#   6. 输出（均在 MinisKit/.ishbuild 下，不改仓库其他文件）：
#        iphoneos: .ishbuild/libs/   .ishbuild/include/ish/   .ishbuild/kernel-manifest.env
#        host    : .ishbuild/host/libs/ .ishbuild/host/include/ish/ .ishbuild/host/kernel-manifest.env
#      两个 profile 的 build dir 分开（build-iphoneos / build-host-macos），
#      host 构建不会写 iphoneos 的任何输出。
#
# 后端
#   -Djit=true -Djit_emit=false：AOT-only 运行时，编译出的代码路径永远不映射
#   可执行内存（ISH_JIT_NO_EMIT），不需要 JIT 权限、不需特殊签名；且不链接任何
#   AOT 镜像（libish_aot.a 属可选产物，本脚本不构建也不链接）。
#   宏与 OpenMinis 线上配置一致：GUEST_ARM64=1 ENGINE_ASBESTOS=1
#   LOG_HANDLER_NSLOG=1 ISH_JIT=1 ISH_JIT_NO_EMIT=1（宿主侧另需 ISH_INTERNAL=1）。
#
# 用法
#   MinisKit/ISHBuild/prepare-kernel.sh [all|prepare|build|stage|verify]
#                                      [--profile iphoneos|host] [--clean] [--jobs N]
#     all      默认。prepare + build + verify + stage；任何一步失败即非零退出。
#     prepare  只下载 / 校验 / 解包源码（两个 profile 共用 .ishbuild/ish）。
#     build    只配置 + 编译（要求 prepare 已完成）。
#     stage    复制库与头文件、写清单。
#     verify   只做产物校验（ELF / 符号 / 平台 / 架构 / 头文件完整性）。
#     --profile  iphoneos（默认）或 host。
#     --clean  先清理该 profile 的 build dir、libs、include、manifest。
#     --jobs N 传给 ninja -j。
#
# 环境变量（可选）
#   ISH_PROFILE       同 --profile
#   IOS_MIN_VERSION   默认 17.0（Lumo 只支持 iOS 17+）
#   VDSO_CLANG        覆盖 VDSO 交叉编译器（LLVM clang，需同目录或 PATH 里有
#                     ld.lld；一般无需设置，脚本自动找 Homebrew LLVM）
#   JOBS              同 --jobs
#
# 依赖（仅构建机，macOS）：Xcode + Command Line Tools（xcrun/clang/ar/lipo/nm/
#   otool）、python3 + meson、ninja、LLVM + lld（brew install meson ninja llvm lld；
#   提供 clang 与 ld.lld 给 aarch64-linux-gnu VDSO）。
#   iphoneos profile 还需要 iphoneos SDK；host profile 需要 Apple silicon（arm64）。
# ============================================================================
set -euo pipefail
export LC_ALL=C

# ---- pin（不可变） ---------------------------------------------------------
REPO="OpenMinis/ish-arm64"
PIN="8a61cd5d3a6e226d6a56cfd556123b8658225f69"
# 该提交 codeload tar.gz 的 SHA-256（2025 核对；换 pin 必须同步换这里）
TARBALL_SHA256="cdd74bd1d9b9f556c094bc10c0381d06eaae35ddd3c3a13309a40fee33baa52a"
URL="https://codeload.github.com/${REPO}/tar.gz/${PIN}"

SCRIPT_DIR="$(cd "$(dirname "$0")" && pwd)"
MINISKIT_DIR="$(cd "$SCRIPT_DIR/.." && pwd)"
OUT="$MINISKIT_DIR/.ishbuild"
SRC="$OUT/ish"                        # 完整源码（两个 profile 共用同一个 pin）
DOWNLOADS="$OUT/downloads"
TARBALL="$DOWNLOADS/ish-${PIN}.tar.gz"
PIN_MARKER="$OUT/.ish-src-pin"        # 源码树对应的 pin（命中则不重复解包）

IOS_MIN_VERSION="${IOS_MIN_VERSION:-17.0}"
PROFILE="${ISH_PROFILE:-iphoneos}"
JOBS="${JOBS:-}"
DO_CLEAN=0
ACTION="all"

# ---- 宏（写进 manifest，并在 build 后用 compile_commands.json 交叉校验） ----
MAC_GUEST_ARM64="GUEST_ARM64=1"
MAC_ENGINE="ENGINE_ASBESTOS=1"
MAC_LOG_HANDLER="LOG_HANDLER_NSLOG=1"
MAC_ISH_JIT="ISH_JIT=1"
MAC_ISH_JIT_NO_EMIT="ISH_JIT_NO_EMIT=1"
MAC_HOST_SIDE="ISH_INTERNAL=1"
# 编译期必须出现在 libish 编译命令行里的宏（b_ndebug=true -> -DNDEBUG）
REQUIRED_LIB_MACROS=("-DGUEST_ARM64=1" "-DENGINE_ASBESTOS=1" "-DLOG_HANDLER_NSLOG=1"
                     "-DISH_JIT=1" "-DISH_JIT_NO_EMIT=1" "-DNDEBUG")

log()  { printf '\033[0;34m[prepare-kernel]\033[0m %s\n' "$*"; }
ok()   { printf '\033[0;32m[ ok ]\033[0m %s\n' "$*"; }
warn() { printf '\033[0;33m[warn]\033[0m %s\n' "$*" >&2; }
die()  { printf '\033[0;31m[fail]\033[0m %s\n' "$*" >&2; exit 1; }

usage() { sed -n '/^# 用法/,/^# ====/p' "$0" | sed 's/^# \{0,1\}//' | sed '$d'; }

while [ $# -gt 0 ]; do
    case "$1" in
        all|prepare|build|stage|verify) ACTION="$1"; shift ;;
        --profile) [ $# -ge 2 ] || die "--profile 需要 iphoneos 或 host"; PROFILE="$2"; shift 2 ;;
        --profile=*) PROFILE="${1#--profile=}"; shift ;;
        --clean) DO_CLEAN=1; shift ;;
        --jobs) [ $# -ge 2 ] || die "--jobs 需要一个数字"; JOBS="$2"; shift 2 ;;
        --jobs=*) JOBS="${1#--jobs=}"; shift ;;
        -h|--help) usage; exit 0 ;;
        *) die "未知参数：${1}（-h 查看用法）" ;;
    esac
done

case "$PROFILE" in
    iphoneos)
        BUILD="$OUT/build-iphoneos"
        LIBS="$OUT/libs"
        INCLUDE_ROOT="$OUT/include"
        MANIFEST="$OUT/kernel-manifest.env"
        MACHINE_FILE_NAME="ios-arm64-cross.txt"
        ;;
    host)
        BUILD="$OUT/build-host-macos"
        LIBS="$OUT/host/libs"
        INCLUDE_ROOT="$OUT/host/include"
        MANIFEST="$OUT/host/kernel-manifest.env"
        MACHINE_FILE_NAME="macos-arm64-native.txt"
        ;;
    *) die "--profile 只能是 iphoneos 或 host（收到：${PROFILE}）" ;;
esac
INC="$INCLUDE_ROOT/ish"
MACHINE_FILE="$OUT/$MACHINE_FILE_NAME"

if [ -n "$JOBS" ]; then
    case "$JOBS" in ''|*[!0-9]*) die "--jobs 必须是正整数" ;; esac
fi

# ---- 工具函数 --------------------------------------------------------------
sha256_of() {
    if command -v shasum >/dev/null 2>&1; then
        shasum -a 256 "$1" | awk '{print $1}'
    elif command -v sha256sum >/dev/null 2>&1; then
        sha256sum "$1" | awk '{print $1}'
    else
        die "找不到 shasum / sha256sum"
    fi
}

# 十六进制字节序列（小写，无空格）：hex_at <file> <offset> <count>
hex_at() {
    od -An -tx1 -j "$2" -N "$3" "$1" | tr -d ' \t\n' | tr 'A-F' 'a-f'
}

file_size() {
    wc -c < "$1" | tr -d ' '
}

require_tools() {
    [ "$(uname -s)" = "Darwin" ] || die "build/stage/verify 只能在 macOS 上运行；prepare 可在任意系统运行"
    command -v xcrun >/dev/null 2>&1 || die "缺 xcrun：请安装 Xcode Command Line Tools"
    command -v python3 >/dev/null 2>&1 || die "缺 python3（meson 依赖）"
    command -v meson >/dev/null 2>&1 || die "缺 meson：pip3 install meson 或 brew install meson"
    command -v ninja >/dev/null 2>&1 || die "缺 ninja：brew install ninja"
    if [ "$PROFILE" = "iphoneos" ]; then
        xcrun --sdk iphoneos --show-sdk-path >/dev/null 2>&1 \
            || die "找不到 iphoneos SDK（xcrun --sdk iphoneos --show-sdk-path 失败）"
    else
        [ "$(uname -m)" = "arm64" ] || die "host profile 需要 Apple silicon（uname -m=$(uname -m)）；don't run under Rosetta"
        xcrun --sdk macosx --show-sdk-path >/dev/null 2>&1 \
            || die "找不到 macOS SDK（xcrun --sdk macosx --show-sdk-path 失败）"
    fi
}

sdk_path() {
    if [ "$PROFILE" = "iphoneos" ]; then
        xcrun --sdk iphoneos --show-sdk-path
    else
        xcrun --sdk macosx --show-sdk-path
    fi
}

# Apple clang 绝对路径：交叉编译 iphoneos 必须用 Apple clang（Homebrew LLVM
# clang 不能链接 Apple SDK / 不能产出带正确 LC_BUILD_VERSION 的 iOS 目标文件）。
apple_clang() { # <sdk 名>；返回 Apple clang 绝对路径（xcrun --find，而非 shim）
    local sdkname="$1" p
    p="$(xcrun --sdk "$sdkname" --find clang 2>/dev/null || true)"
    [ -n "$p" ] && [ -x "$p" ] || die "找不到 Apple clang（xcrun --sdk $sdkname --find clang 失败）"
    printf '%s\n' "$p"
}

apple_tool() { # <工具名>，失败回退 /usr/bin/<工具名>
    local t
    t="$(xcrun --find "$1" 2>/dev/null || true)"
    [ -n "$t" ] && [ -x "$t" ] || t="$(command -v "/usr/bin/$1" 2>/dev/null || true)"
    [ -n "$t" ] && [ -x "$t" ] || die "找不到 Apple 工具：$1"
    printf '%s\n' "$t"
}

# ---------------------------------------------------------------------------
# prepare: 下载 + pin 校验 + 解包
# ---------------------------------------------------------------------------
do_prepare() {
    mkdir -p "$DOWNLOADS"

    if [ ! -f "$TARBALL" ]; then
        log "下载 $URL"
        curl -fL --retry 3 --retry-delay 2 --connect-timeout 30 -o "$TARBALL.part" "$URL" \
            || { rm -f "$TARBALL.part"; die "下载失败：$URL"; }
        mv "$TARBALL.part" "$TARBALL"
    else
        log "复用已下载的 $(basename "$TARBALL")（仍做 SHA-256 校验）"
    fi

    local got
    got="$(sha256_of "$TARBALL")"
    if [ "$got" != "$TARBALL_SHA256" ]; then
        rm -f "$TARBALL"
        die "tarball SHA-256 不匹配：期望 ${TARBALL_SHA256}，实际 ${got}（已删除，请重试）"
    fi
    ok "tarball SHA-256 = $got"

    # 源码树已在位且 pin 一致 → 不重复解包（避免删掉另一 profile 正在用的源码树）
    if [ -f "$SRC/meson.build" ] && [ -f "$PIN_MARKER" ] && [ "$(cat "$PIN_MARKER")" = "$PIN" ]; then
        ok "源码树已在位（${PIN}），跳过解包"
        return 0
    fi

    # 解包到临时目录，确认只有一个顶层目录后再替换 $SRC
    local tmp="$OUT/.extract.$$"
    rm -rf "$tmp"; mkdir -p "$tmp"
    tar -xzf "$TARBALL" -C "$tmp" || { rm -rf "$tmp"; die "解包失败"; }

    local top
    top="$(ls -A "$tmp")"
    [ -n "$top" ] || { rm -rf "$tmp"; die "tarball 为空"; }
    case "$top" in
        *"
"*) rm -rf "$tmp"; die "tarball 顶层不唯一：$top" ;;
    esac
    [ -d "$tmp/$top" ] || { rm -rf "$tmp"; die "tarball 顶层不是目录：$top"; }

    # 顶层目录名必须是 ish-arm64-<pin>，防止拿到别的提交
    [ "$top" = "ish-arm64-$PIN" ] || { rm -rf "$tmp"; die "顶层目录 '$top' 与 pin 不符（期望 ish-arm64-${PIN}）"; }

    rm -rf "$SRC"
    mv "$tmp/$top" "$SRC"
    rm -rf "$tmp"
    printf '%s\n' "$PIN" > "$PIN_MARKER"

    # 确认关键文件在位，并且我们没有依赖子模块
    local f
    for f in meson.build meson_options.txt vdso/arm64/meson.build vdso/arm64/vdso.S \
             vdso/arm64/vdso.c vdso/arm64/vdso.lds \
             kernel/vdso.c kernel/vdso.h kernel/init.c fs/fake.c fs/fake.h fs/fake-db.c \
             fs/fake-rebuild.c fs/fake-migrate.c fs/xnet.c kernel/freeze_watch.h kernel/mm.h \
             asbestos/asbestos.c asbestos/guest-arm64/jit.c asbestos/guest-arm64/jit.h \
             asbestos/offsets.c platform/darwin.c tools/ptraceomatic-config.h; do
        [ -f "$SRC/$f" ] || die "源码缺文件：${f}（pin 不对或 tarball 不完整）"
    done
    ok "源码已解包：${SRC}（${PIN}）"
}

# ---------------------------------------------------------------------------
# VDSO 交叉工具链（guest 是 aarch64-linux，VDSO 与宿主 profile 无关，两个
# profile 都需要它）
# ---------------------------------------------------------------------------
find_vdso_clang() {
    local c
    if [ -n "${VDSO_CLANG:-}" ]; then
        [ -x "$VDSO_CLANG" ] || die "VDSO_CLANG 不可执行：$VDSO_CLANG"
        printf '%s\n' "$VDSO_CLANG"; return 0
    fi
    for c in /opt/homebrew/opt/llvm/bin/clang /usr/local/opt/llvm/bin/clang /opt/local/bin/clang; do
        [ -x "$c" ] && { printf '%s\n' "$c"; return 0; }
    done
    if command -v brew >/dev/null 2>&1; then
        local p
        p="$(brew --prefix llvm 2>/dev/null || true)"
        if [ -n "$p" ] && [ -x "$p/bin/clang" ]; then printf '%s\n' "$p/bin/clang"; return 0; fi
    fi
    return 1
}

# 找到 ld.lld（VDSO 链接必需），把它的目录打印出来
find_ld_lld() {
    local d
    for d in "${VDSO_BIN_DIR:-}" /opt/homebrew/opt/llvm/bin /usr/local/opt/llvm/bin \
             /opt/homebrew/opt/lld/bin /usr/local/opt/lld/bin /opt/homebrew/bin /usr/local/bin /opt/local/bin; do
        [ -n "$d" ] && [ -x "$d/ld.lld" ] && { printf '%s\n' "$d"; return 0; }
    done
    return 1
}

# 用与 meson 完全相同的参数把 VDSO 真实链接一遍（vdso/arm64/meson.build 的 command）
probe_vdso_link() { # <clang> <outfile>
    local cc="$1" out="$2" d log
    d="$(mktemp -d "${TMPDIR:-/tmp}/ish-vdso-probe.XXXXXX")"
    log="$d/log"
    if ! "$cc" -target aarch64-linux-gnu -fuse-ld=lld \
            -o "$out" "$SRC/vdso/arm64/vdso.S" "$SRC/vdso/arm64/vdso.c" \
            -nostdlib -Wl,-T,"$SRC/vdso/arm64/vdso.lds" -Wl,--hash-style,sysv \
            -shared -fPIC -ffreestanding >"$log" 2>&1; then
        cat "$log" >&2
        rm -rf "$d"
        return 1
    fi
    rm -rf "$d"
    return 0
}

resolve_vdso_toolchain() {
    local cc lld_dir
    cc="$(find_vdso_clang)" || die "找不到带 lld 的 LLVM clang（VDSO 必须用 aarch64-linux-gnu 交叉编译）。请：brew install llvm lld"
    case "$("$cc" --version 2>/dev/null || true)" in
        *"Apple clang"*) die "VDSO 不能用 Apple clang（${cc}）：需要 Homebrew LLVM clang + ld.lld" ;;
    esac
    VDSO_CC="$cc"
    VDSO_BIN_DIR="$(dirname "$cc")"
    lld_dir="$(find_ld_lld || true)"
    [ -n "$lld_dir" ] || die "找不到 ld.lld（VDSO 链接器）。请：brew install lld llvm"
    export PATH="$VDSO_BIN_DIR:$lld_dir:$PATH"    # ld.lld 与 VDSO 的 'clang' 都命中 LLVM
    log "VDSO 交叉编译器：${VDSO_CC}（ld.lld: $lld_dir/ld.lld）"
}

check_vdso_elf() { # <file> <label>
    local f="$1" label="${2:-VDSO}" size ident class data type mach pages
    [ -f "$f" ] || die "$label 产物不存在：$f"
    size="$(file_size "$f")"
    [ "$size" -gt 0 ] || die "$label 产物是空文件（meson 降级成了 stub）：$f"
    # ELF 头真实布局（ELF64）：
    #   [0..3]  EI_MAG0..3 = 7f 45 4c 46
    #   [4]     EI_CLASS   = 2（ELFCLASS64）
    #   [5]     EI_DATA    = 1（ELFDATA2LSB）
    #   [16..17] e_type    = 0x0003（ET_DYN）
    #   [18..19] e_machine = 0x00b7（EM_AARCH64）
    ident="$(hex_at "$f" 0 4)"
    [ "$ident" = "7f454c46" ] || die "$label 不是 ELF（magic=${ident}）：$f"
    class="$(hex_at "$f" 4 1)"
    [ "$class" = "02" ] || die "$label 不是 64 位 ELF（EI_CLASS=${class}）：$f"
    data="$(hex_at "$f" 5 1)"
    [ "$data" = "01" ] || die "$label 不是小端 ELF（EI_DATA=${data}）：$f"
    type="$(hex_at "$f" 16 2)"
    [ "$type" = "0300" ] || die "$label 不是共享对象 ET_DYN（e_type=0x${type}，期望 0x0003）：$f"
    mach="$(hex_at "$f" 18 2)"
    [ "$mach" = "b700" ] || die "$label 不是 aarch64 ELF（e_machine=0x${mach}，期望 0xb7）：$f"
    # 上限：VDSO_PAGES（tools/ptraceomatic-config.h）* 4096；kernel/vdso.c 用
    # .incbin + .skip 填充到该大小，超了汇编直接失败。
    [ -f "$SRC/tools/ptraceomatic-config.h" ] || die "缺 $SRC/tools/ptraceomatic-config.h（VDSO_PAGES 来源）"
    pages="$(sed -n 's/^#define VDSO_PAGES \([0-9][0-9]*\).*/\1/p' "$SRC/tools/ptraceomatic-config.h" | head -1)"
    [ -n "$pages" ] || die "tools/ptraceomatic-config.h 里没有 #define VDSO_PAGES"
    [ "$size" -le $((pages * 4096)) ] || die "${label}（$size 字节）超过 VDSO_PAGES*4096=$((pages * 4096))"
    ok "$label 有效：$size 字节，ELF64/LSB/ET_DYN/EM_AARCH64（aarch64-linux-gnu）"
}

# ---------------------------------------------------------------------------
# machine file（iphoneos 交叉 / host 原生）
# ---------------------------------------------------------------------------
write_machine_file() {
    local apple_cc="$1" apple_ar="$2" apple_strip="$3" sdk="$4"
    if [ "$PROFILE" = "iphoneos" ]; then
        cat > "$MACHINE_FILE" <<EOF
# 自动生成（prepare-kernel.sh）：iphoneos / arm64 交叉文件（设备；不构建模拟器切片）
# 编译器必须是 Apple clang 的绝对路径：Homebrew LLVM clang 不能链接 iphoneos SDK。
# 目标用显式 -target（比 -arch/-miphoneos-version-min 组合更不容易被误解析）。
[binaries]
c = '$apple_cc'
ar = '$apple_ar'
strip = '$apple_strip'
pkg-config = 'false'

[host_machine]
system = 'darwin'
cpu_family = 'aarch64'
cpu = 'aarch64'
endian = 'little'

[built-in options]
c_args = ['-target', 'arm64-apple-ios${IOS_MIN_VERSION}', '-isysroot', '$sdk']
c_link_args = ['-target', 'arm64-apple-ios${IOS_MIN_VERSION}', '-isysroot', '$sdk', '-arch', 'arm64']

[properties]
needs_exe_wrapper = true
sys_root = '$sdk'
library_dirs = ['$sdk/usr/lib']
EOF
    else
        cat > "$MACHINE_FILE" <<EOF
# 自动生成（prepare-kernel.sh）：macOS arm64 原生文件（不跨 iOS；同一份 ish 源码）
[binaries]
c = '$apple_cc'
ar = '$apple_ar'
strip = '$apple_strip'
pkg-config = 'false'
EOF
    fi
    ok "machine file：$MACHINE_FILE"
}

# 校验 meson 真正生成的编译命令行：编译器 / 目标平台 / 宏（版本无关的实测）
verify_compile_commands() {
    local cc_path="$1" sdk="$2" compdb="$BUILD/compile_commands.json"
    [ -s "$compdb" ] || die "meson 没有生成 ${compdb}（无法实测编译参数）；请确认 meson 版本（>=1.x）"
    python3 - "$compdb" "$cc_path" "$sdk" "$PROFILE" "$IOS_MIN_VERSION" "${REQUIRED_LIB_MACROS[@]}" <<'PY' \
        || die "compile_commands.json 校验失败：实际编译参数与预期不符（见上面的输出）"
import json, os, shlex, sys

compdb, cc, sdk, profile, ios_min = sys.argv[1:6]
required = sys.argv[6:]
entries = json.load(open(compdb))
if not isinstance(entries, list) or not entries:
    print("compile_commands.json 为空", file=sys.stderr); sys.exit(1)

targets = {}
for e in entries:
    f = (e.get("file") or "").replace("\\", "/")
    out = (e.get("output") or "").replace("\\", "/")
    cmd = e.get("command") or " ".join(e.get("arguments") or [])
    for key, needle in (("libish/kernel/init.c", "/kernel/init.c"),
                        ("libish/fs/fake.c", "/fs/fake.c"),
                        ("libish_emu/asbestos.c", "/asbestos/asbestos.c"),
                        ("libish_emu/jit.c", "/asbestos/guest-arm64/jit.c"),
                        ("libfakefs/fake-db.c", "/fs/fake-db.c")):
        if f.endswith(needle) and out.endswith(".o") and key not in targets:
            targets[key] = cmd

missing = [k for k in ("libish/kernel/init.c", "libish/fs/fake.c",
                       "libish_emu/asbestos.c", "libish_emu/jit.c", "libfakefs/fake-db.c")
           if k not in targets]
if missing:
    print("compile_commands.json 里找不到这些目标：%s" % missing, file=sys.stderr)
    sys.exit(1)

bad = 0
cc_base = os.path.realpath(cc)
for key, cmd in targets.items():
    toks = shlex.split(cmd)
    if not toks:
        print("%s: 空命令行" % key, file=sys.stderr); bad = 1; continue
    got_cc = os.path.realpath(toks[0]) if os.path.exists(toks[0]) else toks[0]
    if got_cc != cc_base and toks[0] != cc:
        print("%s: 编译器不是 Apple clang（%s != %s）" % (key, toks[0], cc), file=sys.stderr); bad = 1
    def has(flag):
        return flag in toks
    for m in required:
        if not has(m):
            print("%s: 缺少宏 %s" % (key, m), file=sys.stderr); bad = 1
    if profile == "iphoneos":
        want_target = "arm64-apple-ios%s" % ios_min
        if not has(want_target):
            print("%s: 缺少目标三元组 %s" % (key, want_target), file=sys.stderr); bad = 1
        if sdk not in toks:
            print("%s: 缺少 sysroot %s" % (key, sdk), file=sys.stderr); bad = 1
        for t in toks:
            if t.endswith("-apple-macosx") or t.endswith("-apple-darwin") or "-linux" in t:
                print("%s: 目标平台错误（%s）" % (key, t), file=sys.stderr); bad = 1
    else:
        # host 原生：-isysroot 由 meson 决定是否传（不同版本行为不同）；传了就必须是 macOS SDK
        if "-isysroot" in toks:
            i = toks.index("-isysroot")
            if i + 1 >= len(toks) or toks[i + 1] != sdk:
                print("%s: -isysroot 不是 macOS SDK（%s）" % (key, toks[i + 1:i + 2]), file=sys.stderr); bad = 1
        if "-arch" in toks:
            i = toks.index("-arch")
            if i + 1 >= len(toks) or toks[i + 1] != "arm64":
                print("%s: -arch 不是 arm64（%s）" % (key, toks[i + 1:i + 2]), file=sys.stderr); bad = 1
        for t in toks:
            if "-apple-ios" in t or "-linux" in t or t == "x86_64":
                print("%s: 目标平台错误（%s）" % (key, t), file=sys.stderr); bad = 1
if bad:
    sys.exit(1)
print("实测编译参数一致：%s ×%d 个目标（宏 %s）" % (os.path.basename(cc), len(targets), " ".join(required)))
PY
    ok "compile_commands.json 实测通过（Apple clang / 目标平台 / 宏）"
}

# ---------------------------------------------------------------------------
# build: 配置 + 编译
# ---------------------------------------------------------------------------
do_build() {
    require_tools
    # Upstream gen.c emits an extra operand for UXTB/UXTH/REV32. Bind to math.S,
    # not the duplicate legacy helpers in bits.S. Only alter the pinned build tree.
    python3 - "$SRC/asbestos/guest-arm64/gadgets-aarch64" <<'PY'
from pathlib import Path
import sys
base=Path(sys.argv[1]); path=base/'bits.S'; source=path.read_text()
for op in ('sxtw','uxtb','uxth','rev32'):
    old='.gadget '+op+'\n'; new='.gadget lumo_unused_'+op+'\n'
    assert (base/'math.S').read_text().count(old)==1, op
    assert source.count(old)+source.count(new)==1, op
    source=source.replace(old,new)
path.write_text(source)
PY
    [ -f "$SRC/meson.build" ] || die "先运行 prepare（$SRC 不存在）"
    mkdir -p "$BUILD"

    local sdk
    sdk="$(sdk_path)"
    [ -d "$sdk" ] || die "SDK 路径不存在：$sdk"

    # VDSO（两个 profile 都要：guest 永远是 aarch64-linux）
    resolve_vdso_toolchain

    # Apple clang 绝对路径（交叉编译 iphoneos 必须 Apple clang；host 也固定用它）
    local apple_cc apple_ar apple_strip sdkname
    if [ "$PROFILE" = "iphoneos" ]; then sdkname=iphoneos; else sdkname=macosx; fi
    apple_cc="$(apple_clang "$sdkname")"
    apple_ar="$(apple_tool ar)"
    apple_strip="$(apple_tool strip)"
    log "C 编译器：${apple_cc}（${sdkname}，sdk=${sdk}）"

    # VDSO 先真实链接一次：链接器/链接脚本/大小问题在 meson setup 前暴露
    probe_vdso_link "$VDSO_CC" "$OUT/.vdso-probe.elf" \
        || die "VDSO 预链接失败（$VDSO_CC + ld.lld；brew install llvm lld，或设 VDSO_CLANG）"
    check_vdso_elf "$OUT/.vdso-probe.elf" "VDSO 预链接产物"
    rm -f "$OUT/.vdso-probe.elf"

    write_machine_file "$apple_cc" "$apple_ar" "$apple_strip" "$sdk"

    # 选项：只用 meson setup 的 --buildtype 表达优化档（release -> -O3 + NDEBUG），
    # 不用 `meson configure -Dbuildtype=...`（各版本对 buildtype 作为 -D 选项的
    # 处理不一致）；已存在的 build dir 用 `meson setup --reconfigure` 对齐，
    # 失败（例如 machine file 变了）就删掉重建。
    local -a setup_args machine_args
    machine_args=()
    if [ "$PROFILE" = "iphoneos" ]; then
        machine_args=(--cross-file "$MACHINE_FILE")
    else
        machine_args=(--native-file "$MACHINE_FILE")
    fi
    setup_args=(
        "${machine_args[@]}"
        --prefix=/nonexistent
        --buildtype=release
        -Db_ndebug=true
        -Dlog=
        -Dlog_handler=nslog
        -Dkernel=ish
        -Dengine=asbestos
        -Dguest_arch=arm64
        -Djit=true
        -Djit_emit=false
    )

    if [ -f "$BUILD/build.ninja" ]; then
        log "meson setup --reconfigure（已有 build dir，重新对齐选项）"
        if ! ( cd "$SRC" && meson setup --reconfigure "$BUILD" "${setup_args[@]}" ); then
            warn "reconfigure 失败 → 删除 build dir 重新 setup"
            rm -rf "$BUILD"; mkdir -p "$BUILD"
            write_machine_file "$apple_cc" "$apple_ar" "$apple_strip" "$sdk"
            ( cd "$SRC" && meson setup "$BUILD" "${setup_args[@]}" ) || die "meson setup 失败"
        fi
    else
        log "meson setup ${BUILD}（${PROFILE}）"
        ( cd "$SRC" && meson setup "$BUILD" "${setup_args[@]}" ) || die "meson setup 失败"
    fi

    verify_compile_commands "$apple_cc" "$sdk"

    # 先单独构建 VDSO：失败必须中止（meson 自己只会降级成空 stub，不会报错）
    log "ninja vdso/arm64/libvdso.so.elf"
    ninja -C "$BUILD" ${JOBS:+-j "$JOBS"} vdso/arm64/libvdso.so.elf || die "VDSO 构建失败（检查 LLVM/lld）"
    check_vdso_elf "$BUILD/vdso/arm64/libvdso.so.elf" "meson 构建的 VDSO"

    log "ninja libish.a libish_emu.a libfakefs.a"
    ninja -C "$BUILD" ${JOBS:+-j "$JOBS"} libish.a libish_emu.a libfakefs.a \
        || die "iSH 库编译失败"
    ok "三个静态库编译完成（${PROFILE}）→ $BUILD"
}

# ---------------------------------------------------------------------------
# stage: 输出 libs / include / manifest
# ---------------------------------------------------------------------------
copy_headers() {
    rm -rf "$INCLUDE_ROOT"
    mkdir -p "$INC"
    # 与源码树一致的子目录布局；只取内核/emu/fs/util/platform/asbestos 的头，
    # 不取 tests / app / linux / deps/config.h（libarchive 的 config，与本库无关）。
    local d
    for d in "" emu emu/arch/arm64 kernel kernel/arch/arm64 fs fs/proc util platform \
             asbestos asbestos/guest-arm64 asbestos/guest-arm64/gadgets-aarch64 tools; do
        if [ -n "$d" ] && [ ! -d "$SRC/$d" ]; then continue; fi
        local srcdir="$SRC${d:+/$d}"
        local dst="$INC${d:+/$d}"
        mkdir -p "$dst"
        local f
        for f in "$srcdir"/*.h; do
            [ -f "$f" ] || continue
            cp "$f" "$dst/"
        done
    done
    # tools/ 只需要 VDSO_PAGES 配置头（kernel/vdso.h 里 #include "tools/ptraceomatic-config.h"）
    rm -f "$INC"/tools/ptraceomatic.h 2>/dev/null || true
    # 生成的 offsets 头：源码里以 #include "cpu-offsets.h"（gadgets.h）和
    # #include "ish/cpu-offsets.h"（宿主）两种形式被引用，所以放在 include/ish/ 下，
    # 编译时 -I include/ish 让两种写法都能解析。
    [ -f "$BUILD/cpu-offsets.h" ] || die "缺少生成头 $BUILD/cpu-offsets.h（build 未完成）"
    cp "$BUILD/cpu-offsets.h" "$INC/cpu-offsets.h"

    # 自检：宿主侧会用到的头必须存在
    local h
    for h in misc.h debug.h xX_main_Xx.h cpu-offsets.h \
             emu/cpu.h kernel/init.h kernel/task.h kernel/calls.h kernel/fs.h kernel/mm.h \
             kernel/signal.h kernel/freeze_watch.h kernel/vdso.h fs/fake.h fs/fd.h fs/tty.h \
             fs/dev.h fs/devices.h fs/path.h fs/real.h fs/netfs.h fs/xnet.h platform/platform.h \
             tools/ptraceomatic-config.h; do
        [ -f "$INC/$h" ] || die "include 输出缺 $h"
    done
    ok "头文件已输出：${INC}（保留源码树相对布局）"
}

do_stage() {
    require_tools
    [ -f "$BUILD/libish.a" ] && [ -f "$BUILD/libish_emu.a" ] && [ -f "$BUILD/libfakefs.a" ] \
        || die "库尚未构建（$BUILD/*.a 缺失），先运行 build"

    rm -rf "$LIBS"; mkdir -p "$LIBS"
    cp "$BUILD/libish.a" "$BUILD/libish_emu.a" "$BUILD/libfakefs.a" "$LIBS/"
    ok "库已输出：$LIBS"

    copy_headers

    local syslibs ldflds stack_note
    if [ "$PROFILE" = "iphoneos" ]; then
        syslibs="-lsqlite3 -framework CoreFoundation -framework Foundation -lresolv"
        ldflds="-Wl,-stack_size,0x1000000"
        stack_note="# iPhone 主线程默认栈 1MB，guest 递归需要更大栈"
    else
        syslibs="-lsqlite3 -lpthread -lm -framework CoreFoundation -framework Foundation"
        ldflds=""
        stack_note="# host 测试用主线程（macOS arm64 固定 8MB 栈），无需 -stack_size"
    fi

    cat > "$MANIFEST" <<EOF
# 由 MinisKit/ISHBuild/prepare-kernel.sh 生成；来源 ${REPO}@${PIN}
ISH_PROFILE=${PROFILE}
ISH_PIN=${PIN}
ISH_BUILD_DIR=${BUILD}
ISH_SOURCE_DIR=${SRC}
ISH_LIBS_DIR=${LIBS}
ISH_INCLUDE_ROOT=${INCLUDE_ROOT}
ISH_INCLUDE_DIR=${INC}
ISH_MIN_VERSION=$IOS_MIN_VERSION

# --- 交叉编译宏（meson 为库生成；宿主源码必须与之一致）---
ISH_DEFINES="${MAC_GUEST_ARM64} ${MAC_ENGINE} ${MAC_LOG_HANDLER} ${MAC_ISH_JIT} ${MAC_ISH_JIT_NO_EMIT}"
ISH_HOST_ONLY_DEFINES="${MAC_HOST_SIDE}"

# --- 头搜索路径（两者都要；宿主写 #include "ish/..."，库头互相写 "kernel/..."）---
ISH_HEADER_SEARCH_PATHS="${INCLUDE_ROOT} ${INC}"

# --- 链接（${PROFILE} arm64）---
ISH_LIBRARY_SEARCH_PATHS="${LIBS}"
ISH_LIBS="-lish_emu -lish -lfakefs -lsqlite3"
ISH_FORCE_LOAD_LIBS="-Wl,-force_load,${LIBS}/libish.a -Wl,-force_load,${LIBS}/libish_emu.a -Wl,-force_load,${LIBS}/libfakefs.a"
ISH_SYSTEM_LIBS="${syslibs}"
ISH_LDFLAGS="${ldflds}"
${stack_note}
# libish 与 libish_emu 互相引用（kernel/task.c -> asbestos.c 的 cpu_run_to_interrupt），
# 静态链接时按 -Wl,-force_load,<lib> 整体装入最稳（三个库都 force_load）：
#   -Wl,-force_load,${LIBS}/libish.a -Wl,-force_load,${LIBS}/libish_emu.a -Wl,-force_load,${LIBS}/libfakefs.a
# 不要链接 libish_aot.a：AOT 为可选路径，本次未启用（无镜像，运行时全走 gadget 引擎）。
EOF
    ok "清单已写入：$MANIFEST"
}

# ---------------------------------------------------------------------------
# verify: 平台 / 架构 / 符号 / VDSO / include
# ---------------------------------------------------------------------------
# 注意：set -o pipefail 下 `... | grep -q` 会因为 grep 提前退出导致上游 SIGPIPE，
# 整条管道返回非零 → 误判失败。所以这里先把 nm 输出收进变量，再用不带 -q 的
# grep -F -x（读完所有输入，不会给上游发 SIGPIPE）。
archive_symbols() { # <archive> → 换行分隔的符号名（带下划线前缀）
    local out
    out="$(xcrun nm -gU "$1" 2>/dev/null | awk 'NF >= 2 && $1 ~ /^[0-9a-fA-F]+$/ {print $NF}' || true)"
    printf '%s\n' "$out"
}

require_symbols() { # <archive> <lib 名> <符号...>
    local archive="$1" name="$2" syms missing=0 s
    shift 2
    syms="$(archive_symbols "$archive")"
    for s in "$@"; do
        if ! printf '%s\n' "$syms" | grep -Fx -e "_$s" -e "$s" >/dev/null; then
            printf '\033[0;31m[fail]\033[0m %s: 缺少导出符号 _%s\n' "$name" "$s" >&2
            missing=1
        fi
    done
    [ "$missing" = 0 ] || die "$name 导出符号不全（上面列出的符号在 pin 源码中确有定义，若缺失说明编译选项/库归属不对）"
    ok "$name 导出符号齐全（$# 个）"
}

# 归档内目标文件的真实平台：LC_BUILD_VERSION.platform（1=MACOS 2=IOS 7=IOSSIMULATOR）
check_archive_platform() { # <archive> <期望 platform 数字> <lib 名>
    local lib="$1" want="$2" name="$3" tmp member plat
    tmp="$(mktemp -d "${TMPDIR:-/tmp}/ish-plat.XXXXXX")"
    member="$(xcrun ar t "$lib" 2>/dev/null | sed -n '1p' || true)"
    if [ -z "$member" ] || ! xcrun ar p "$lib" "$member" > "$tmp/obj.o" 2>/dev/null || [ ! -s "$tmp/obj.o" ]; then
        rm -rf "$tmp"
        warn "${name}：无法抽取成员做平台校验（跳过；lipo/符号校验仍然有效）"
        return 0
    fi
    plat="$(xcrun otool -l "$tmp/obj.o" 2>/dev/null | awk '/cmd LC_BUILD_VERSION/{f=1} f && $1=="platform"{print $2; exit}' || true)"
    rm -rf "$tmp"
    if [ -z "$plat" ]; then
        warn "${name}：目标文件没有 LC_BUILD_VERSION（跳过平台校验）"
        return 0
    fi
    if [ "$plat" != "$want" ]; then
        die "$name 平台不符：LC_BUILD_VERSION.platform=${plat}，期望 ${want}（1=MACOS 2=IOS 7=IOSSIMULATOR）。$lib"
    fi
    ok "$name 平台正确（LC_BUILD_VERSION.platform=${plat}）"
}

do_verify() {
    require_tools
    local l info want_platform
    if [ "$PROFILE" = "iphoneos" ]; then want_platform=2; else want_platform=1; fi

    for l in libish.a libish_emu.a libfakefs.a; do
        [ -s "$LIBS/$l" ] || die "缺库：$LIBS/$l"
        info="$(xcrun lipo -info "$LIBS/$l" 2>&1 || true)"
        case "$info" in
            *Non-fat*arm64*|*arm64*) : ;;
            *) die "$l 不是 arm64 归档：$info" ;;
        esac
        case "$info" in
            *x86_64*) die "$l 含 x86_64 切片（应为纯 arm64）：$info" ;;
            *arm64e*) die "$l 含 arm64e 切片：$info" ;;
        esac
    done
    ok "三个库均为 arm64 归档"

    # 平台校验：iphoneos 必须是 IOS（2），host 必须是 MACOS（1）
    if [ "$PROFILE" = "host" ]; then
        check_archive_platform "$LIBS/libish.a" "$want_platform" "libish.a"
    else
        check_archive_platform "$LIBS/libish.a" "$want_platform" "libish.a"
        check_archive_platform "$LIBS/libish_emu.a" "$want_platform" "libish_emu.a"
    fi

    # 符号归属（每个符号都按 pin 源码核对过定义所在文件 → 库）
    # libish.a：kernel/*、fs/*、platform/darwin.c
    #   mount_root            kernel/init.c
    #   fakefs / fakefs_bind_mount / fakefs_bind_unmount /
    #   fakefs_set_rootfs_data_path              fs/fake.c
    #   ish_xnet_configure    fs/xnet.c
    #   task_start            kernel/task.c
    #   vdso_data             kernel/vdso.c（内联汇编 .global vdso_data，嵌 VDSO）
    #   become_first_process / become_new_init_child   kernel/init.c
    #   ish_set_anon_page_limit                        kernel/mmap.c
    #   do_execve / do_wait / sys_kill                 kernel/exec.c / exit.c / signal.c
    #   adhoc_fd_create                                fs/adhoc.c
    require_symbols "$LIBS/libish.a" "libish.a" \
        mount_root fakefs fakefs_bind_mount fakefs_bind_unmount fakefs_set_rootfs_data_path \
        ish_xnet_configure task_start vdso_data \
        become_first_process become_new_init_child ish_set_anon_page_limit \
        do_execve do_wait sys_kill adhoc_fd_create

    # libish_emu.a：asbestos/*
    #   cpu_run_to_interrupt  asbestos/asbestos.c
    #   jit_control / jit_describe / jit_crash_sync   asbestos/guest-arm64/jit.c（-Djit=true）
    # 注意：ish_freeze_watch_step 是 kernel/freeze_watch.h 里的 static inline，
    # 没有任何导出符号，不能当作导出符号检查。
    # 注意：cpu_run_to_interrupt 属于 libish_emu.a，不属于 libish.a。
    require_symbols "$LIBS/libish_emu.a" "libish_emu.a" \
        cpu_run_to_interrupt jit_control jit_describe jit_crash_sync

    # libfakefs.a：fs/fake-db.c  fs/fake-migrate.c  fs/fake-rebuild.c
    require_symbols "$LIBS/libfakefs.a" "libfakefs.a" \
        db_exec fakefs_migrate fakefs_rebuild

    # VDSO 确实被嵌入 libish（vdso_data 符号存在）且 meson 产物是真 aarch64 ELF
    [ -f "$BUILD/vdso/arm64/libvdso.so.elf" ] || die "缺 $BUILD/vdso/arm64/libvdso.so.elf"
    check_vdso_elf "$BUILD/vdso/arm64/libvdso.so.elf" "meson 构建的 VDSO"

    # 头文件完整性：宿主写 #include "ish/xxx.h"，需 -I include；库头互相引用需 -I include/ish
    local h
    for h in misc.h debug.h xX_main_Xx.h cpu-offsets.h tools/ptraceomatic-config.h \
             emu/cpu.h kernel/init.h kernel/task.h kernel/calls.h kernel/fs.h kernel/mm.h \
             kernel/freeze_watch.h kernel/vdso.h fs/fake.h fs/fd.h fs/tty.h fs/dev.h fs/xnet.h \
             platform/platform.h asbestos/guest-arm64/jit.h asbestos/guest-arm64/gadgets-aarch64/gadgets.h; do
        [ -f "$INC/$h" ] || die "include 缺 $h"
    done
    ok "include 完整：$INC"
    [ -s "$MANIFEST" ] || die "缺 manifest：$MANIFEST"
    ok "verify 全部通过（${PROFILE}）"
}

# ---- clean / dispatch ------------------------------------------------------
if [ "$DO_CLEAN" = "1" ]; then
    log "清理 $PROFILE 构建产物（保留源码与下载缓存）"
    rm -rf "$BUILD" "$LIBS" "$INCLUDE_ROOT" "$MANIFEST"
fi

case "$ACTION" in
    prepare) do_prepare ;;
    build)   do_build ;;
    stage)   do_stage ;;
    verify)  do_verify ;;
    all)
        do_prepare
        do_build
        do_stage
        do_verify
        printf '\n'
        ok "iSH ARM64 内核构建与校验全部通过（profile=${PROFILE}，${REPO}@${PIN}）"
        printf '  libs     : %s\n' "$LIBS"
        printf '  include  : %s\n' "$INC"
        printf '  manifest : %s\n' "$MANIFEST"
        ;;
esac
