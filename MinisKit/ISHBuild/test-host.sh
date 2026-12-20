#!/bin/bash
# ============================================================================
# test-host.sh - 在 Apple silicon macOS 上原生构建同一份 iSH 内核并运行
#                LumoLinux / Alpine 宿主自测（ISSUE: 云端实测）
# ============================================================================
# 做什么
#   1. 调用 ISHBuild/prepare-kernel.sh --profile host all：
#        用与 iphoneos 完全相同的源码 pin / 宏 / meson 选项（kernel=ish,
#        engine=asbestos, guest_arch=arm64, jit=true, jit_emit=false,
#        log_handler=nslog, release+NDEBUG），但用 Apple clang 原生编译
#        macOS arm64（不跨 iOS）。产物只落在
#          .ishbuild/build-host-macos/  .ishbuild/host/{libs,include}/  .ishbuild/host/kernel-manifest.env
#        iphoneos 的 .ishbuild/build-iphoneos、.ishbuild/libs、.ishbuild/include、
#        .ishbuild/kernel-manifest.env 一概不碰（只读取共享源码树）。
#   2. 把 MinisKit/Resources/Alpine/alpine-rootfs.zip（由 prepare-rootfs.sh 生成）
#      安全解包到临时目录，取得 fakefs 根数据目录（.../alpine-rootfs/data）和
#      一个全新的可写交换目录（.../exchange，交给 guest 挂到 /work）。
#   3. 编译 MinisKit/Alpine/LumoLinux.c + Tests/Alpine/HostCheck.c（同一份宿主
#      源码，-fblocks、-DISH_INTERNAL=1），链接 host profile 的三个静态库
#      （-Wl,-force_load 整体装入）与 sqlite3 / CoreFoundation / Foundation。
#   4. 以 argv[1]=rootfs data、argv[2]=交换目录 运行 HostCheck，带看门狗超时；
#      任何一步失败都打印明确原因并以非零码退出（超时 = 124）。
#
# 用法
#   MinisKit/ISHBuild/test-host.sh [--timeout N] [--build-timeout N]
#                                  [--rootfs-zip PATH] [--jobs N]
#                                  [--skip-build] [--keep] [-h]
#     --timeout N        HostCheck 运行超时秒数（默认 300，或 ${HOST_TEST_TIMEOUT}）。
#                        超时 → 杀进程组、打印日志、退出码 124（明确失败）。
#     --build-timeout N  prepare-kernel/编译阶段超时秒数（默认 2400，或 ${HOST_BUILD_TIMEOUT}）。
#     --rootfs-zip PATH  默认 MinisKit/Resources/Alpine/alpine-rootfs.zip。
#     --jobs N           传给 prepare-kernel.sh --jobs。
#     --skip-build       复用已存在的 host 构建与 .ishbuild/host 清单。
#     --keep             保留临时工作目录（默认结束即删；失败时也保留以便取证，
#                        除非 --no-keep-on-fail）。日志路径始终打印。
#
# 环境变量
#   HOST_TEST_TIMEOUT / HOST_BUILD_TIMEOUT / ALPINE_ROOTFS_ZIP / ISH_HOST_TEST_DIR
#   （ISH_HOST_TEST_DIR 指定工作目录时不再自动删除）
#
# 依赖（云端 macOS 机，CI 已装）：Xcode（xcrun/clang/ditto/lipo/otool/nm/ar）、
#   python3、meson、ninja、brew 的 llvm + lld（VDSO 的 aarch64-linux-gnu 交叉编译）。
#   另外需要先运行 ISHBuild/prepare-rootfs.sh 生成 alpine-rootfs.zip。
#   本脚本不安装任何依赖、不联网下载源码以外的内容、不提交/推送。
# ============================================================================
set -euo pipefail
export LC_ALL=C

SCRIPT_DIR="$(cd "$(dirname "$0")" && pwd)"
PROJECT_DIR="$(cd "$SCRIPT_DIR/.." && pwd)"          # MinisKit（project.yml 所在）
REPO_ROOT="$(cd "$PROJECT_DIR/.." && pwd)"           # ios-apps

OUT="$PROJECT_DIR/.ishbuild"
MANIFEST="$OUT/host/kernel-manifest.env"

TIMEOUT="${HOST_TEST_TIMEOUT:-300}"
BUILD_TIMEOUT="${HOST_BUILD_TIMEOUT:-2400}"
ROOTFS_ZIP="${ALPINE_ROOTFS_ZIP:-$PROJECT_DIR/MinisKit/Resources/Alpine/alpine-rootfs.zip}"
JOBS="${JOBS:-}"
SKIP_BUILD=0
KEEP=0
KEEP_ON_FAIL=1
WORK=""
CHILD_PID=""

log()  { printf '\033[0;34m[test-host]\033[0m %s\n' "$*"; }
ok()   { printf '\033[0;32m[ ok ]\033[0m %s\n' "$*"; }
warn() { printf '\033[0;33m[warn]\033[0m %s\n' "$*" >&2; }
die()  { printf '\033[0;31m[fail]\033[0m %s\n' "$*" >&2; exit 1; }

usage() { sed -n '/^# 用法/,/^# ====/p' "$0" | sed 's/^# \{0,1\}//' | sed '$d'; }

while [ $# -gt 0 ]; do
    case "$1" in
        --timeout) [ $# -ge 2 ] || die "--timeout 需要秒数"; TIMEOUT="$2"; shift 2 ;;
        --timeout=*) TIMEOUT="${1#--timeout=}"; shift ;;
        --build-timeout) [ $# -ge 2 ] || die "--build-timeout 需要秒数"; BUILD_TIMEOUT="$2"; shift 2 ;;
        --build-timeout=*) BUILD_TIMEOUT="${1#--build-timeout=}"; shift ;;
        --rootfs-zip) [ $# -ge 2 ] || die "--rootfs-zip 需要路径"; ROOTFS_ZIP="$2"; shift 2 ;;
        --rootfs-zip=*) ROOTFS_ZIP="${1#--rootfs-zip=}"; shift ;;
        --jobs) [ $# -ge 2 ] || die "--jobs 需要数字"; JOBS="$2"; shift 2 ;;
        --jobs=*) JOBS="${1#--jobs=}"; shift ;;
        --skip-build) SKIP_BUILD=1; shift ;;
        --keep) KEEP=1; shift ;;
        --no-keep-on-fail) KEEP_ON_FAIL=0; shift ;;
        -h|--help) usage; exit 0 ;;
        *) die "未知参数：${1}（-h 查看用法）" ;;
    esac
done

for n in "$TIMEOUT" "$BUILD_TIMEOUT"; do
    case "$n" in ''|*[!0-9]*|0) die "超时必须是正整数秒（收到：${n}）" ;; esac
done

# ---- 退出处理：失败必须明确失败 --------------------------------------------
cleanup() {
    local rc=$?
    trap - EXIT INT TERM
    if [ -n "${CHILD_PID:-}" ]; then
        kill -TERM "$CHILD_PID" 2>/dev/null || true
    fi
    if [ -n "$WORK" ] && [ -d "$WORK" ]; then
        if [ "$rc" -eq 0 ] && [ "$KEEP" = 0 ]; then
            rm -rf "$WORK" 2>/dev/null || true
        elif [ "$rc" -ne 0 ] && [ "$KEEP_ON_FAIL" = 0 ]; then
            rm -rf "$WORK" 2>/dev/null || true
        else
            printf '[test-host] 工作目录保留：%s\n' "$WORK" >&2
        fi
    fi
    if [ "$rc" -ne 0 ]; then
        printf '\033[0;31m[test-host] FAILED (exit %d)\033[0m\n' "$rc" >&2
    fi
    exit "$rc"
}
trap cleanup EXIT
trap 'exit 130' INT
trap 'exit 143' TERM

# ---- 看门狗：在 macOS 上没有 GNU timeout，用纯 bash 轮询 + 进程终止 ----------
# 用法：run_watchdog <秒> <日志文件> <命令...>；超时返回 124。
run_watchdog() {
    local limit="$1" logfile="$2" pid rc killed=0 start=$SECONDS
    shift 2
    "$@" >>"$logfile" 2>&1 &
    pid=$!
    CHILD_PID="$pid"
    while kill -0 "$pid" 2>/dev/null; do
        if [ $((SECONDS - start)) -ge "$limit" ]; then
            killed=1
            printf '\n[test-host] TIMEOUT: 超过 %s 秒，终止 pid %s\n' "$limit" "$pid" >>"$logfile"
            kill -TERM "$pid" 2>/dev/null || true
            sleep 3
            kill -KILL "$pid" 2>/dev/null || true
            break
        fi
        sleep 1
    done
    rc=0
    wait "$pid" 2>/dev/null || rc=$?
    CHILD_PID=""
    if [ "$killed" = 1 ]; then
        return 124
    fi
    return "$rc"
}

# ---- 1. 环境检查 ------------------------------------------------------------
[ "$(uname -s)" = "Darwin" ] || die "只能在 macOS 上运行（当前 $(uname -s)）"
[ "$(uname -m)" = "arm64" ] || die "需要 Apple silicon（uname -m=$(uname -m)）；不要在 Rosetta 下运行"
command -v xcrun >/dev/null 2>&1 || die "缺 xcrun：请安装 Xcode"
command -v python3 >/dev/null 2>&1 || die "缺 python3"
command -v meson >/dev/null 2>&1 || die "缺 meson（brew install meson）"
command -v ninja >/dev/null 2>&1 || die "缺 ninja（brew install ninja）"
xcrun --sdk macosx --show-sdk-path >/dev/null 2>&1 || die "找不到 macOS SDK（xcrun --sdk macosx --show-sdk-path 失败）"
for f in "$PROJECT_DIR/MinisKit/Alpine/LumoLinux.c" "$PROJECT_DIR/MinisKit/Alpine/LumoLinux.h" \
         "$PROJECT_DIR/Tests/Alpine/HostCheck.c" "$SCRIPT_DIR/prepare-kernel.sh"; do
    [ -f "$f" ] || die "缺文件：$f"
done

# ---- 2. 构建 host profile 内核（不触碰 iphoneos 输出） ----------------------
if [ "$SKIP_BUILD" = 1 ]; then
    log "--skip-build：复用已有 host 构建"
    [ -s "$MANIFEST" ] || die "--skip-build 但缺 ${MANIFEST}（先不带 --skip-build 跑一次）"
else
    WORK_BUILD="$(mktemp -d "${TMPDIR:-/tmp}/lumo-host-build.XXXXXX")"
    BUILD_LOG="$WORK_BUILD/build.log"
    log "构建 host profile（同一份 ish 源码，macOS arm64 原生；超时 ${BUILD_TIMEOUT}s）"
    set +e
    run_watchdog "$BUILD_TIMEOUT" "$BUILD_LOG" \
        env ISH_PROFILE=host "$SCRIPT_DIR/prepare-kernel.sh" all ${JOBS:+--jobs "$JOBS"}
    build_rc=$?
    set -e
    if [ "$build_rc" -ne 0 ]; then
        printf -- '----- prepare-kernel(host) 输出（末 200 行）-----\n' >&2
        tail -n 200 "$BUILD_LOG" >&2 || true
        printf -- '--------------------------------------------------\n' >&2
        rm -rf "$WORK_BUILD"
        if [ "$build_rc" = 124 ]; then
            die "host 内核构建超时（${BUILD_TIMEOUT}s）"
        fi
        die "host 内核构建失败（exit ${build_rc}，见上面的输出）"
    fi
    tail -n 20 "$BUILD_LOG"
    rm -rf "$WORK_BUILD"
    ok "host 内核构建 + 校验通过"
fi

# ---- 3. 读清单、准备 rootfs 与交换目录 --------------------------------------
[ -s "$MANIFEST" ] || die "缺 host 清单：${MANIFEST}（prepare-kernel.sh --profile host stage 未完成？）"
# shellcheck disable=SC1090
. "$MANIFEST"
: "${ISH_DEFINES:?清单缺 ISH_DEFINES}"
: "${ISH_HOST_ONLY_DEFINES:?清单缺 ISH_HOST_ONLY_DEFINES}"
: "${ISH_HEADER_SEARCH_PATHS:?清单缺 ISH_HEADER_SEARCH_PATHS}"
: "${ISH_LIBS_DIR:?清单缺 ISH_LIBS_DIR}"
[ "${ISH_PROFILE:-}" = "host" ] || die "清单 profile 不是 host（ISH_PROFILE=${ISH_PROFILE:-未设置}）：$MANIFEST"

for l in libish.a libish_emu.a libfakefs.a; do
    [ -s "$ISH_LIBS_DIR/$l" ] || die "缺 host 静态库：$ISH_LIBS_DIR/$l"
done

[ -f "$ROOTFS_ZIP" ] || die "缺 rootfs zip：${ROOTFS_ZIP}。请先运行 ISHBuild/prepare-rootfs.sh 生成 MinisKit/Resources/Alpine/alpine-rootfs.zip"

if [ -n "${ISH_HOST_TEST_DIR:-}" ]; then
    WORK="$ISH_HOST_TEST_DIR"
    rm -rf "$WORK"; mkdir -p "$WORK"
    KEEP=1
else
    WORK="$(mktemp -d "${TMPDIR:-/tmp}/lumo-host-test.XXXXXX")"
fi
log "工作目录：$WORK"

log "解包 rootfs：$(basename "$ROOTFS_ZIP") → $WORK/rootfs"
mkdir -p "$WORK/rootfs"
ditto -x -k "$ROOTFS_ZIP" "$WORK/rootfs" || die "rootfs 解包失败：$ROOTFS_ZIP"
ROOTFS_ROOT="$WORK/rootfs/alpine-rootfs"
[ -d "$ROOTFS_ROOT/data" ] || die "rootfs 布局不符：缺 $ROOTFS_ROOT/data"
[ -f "$ROOTFS_ROOT/meta.db" ] || die "rootfs 布局不符：缺 $ROOTFS_ROOT/meta.db"
ROOTFS_DATA="$ROOTFS_ROOT/data"
[ -f "$ROOTFS_DATA/bin/sh" ] || die "rootfs 缺 /bin/sh"
[ -f "$ROOTFS_DATA/bin/busybox" ] || die "rootfs 缺 /bin/busybox"
[ -f "$ROOTFS_DATA/etc/alpine-release" ] || die "rootfs 缺 /etc/alpine-release"
RELEASE="$(tr -d '\r\n' < "$ROOTFS_DATA/etc/alpine-release" || true)"
case "$RELEASE" in
    3.21.3*) : ;;
    *) die "rootfs 是 Alpine ${RELEASE:-未知}，但 Tests/Alpine/HostCheck.c 断言 /etc/alpine-release 含 3.21.3；请用 prepare-rootfs.sh 重新生成 alpine-rootfs.zip" ;;
esac
# 交换目录必须是全新的空目录（HostCheck 用 fopen("wx") 创建 probe.txt，已存在会失败）
EXCHANGE="$WORK/exchange"
mkdir -p "$EXCHANGE"
if [ -n "$(ls -A "$EXCHANGE")" ]; then
    die "交换目录非空：$EXCHANGE"
fi
ok "rootfs 数据目录：${ROOTFS_DATA}（Alpine ${RELEASE}）"
ok "可写交换目录：$EXCHANGE"

# ---- 4. 编译宿主自测程序 ----------------------------------------------------
CC="$(xcrun --sdk macosx --find clang 2>/dev/null || true)"
[ -n "$CC" ] && [ -x "$CC" ] || die "找不到 Apple clang（xcrun --sdk macosx --find clang 失败）"
BIN="$WORK/LumoHostCheck"
COMPILE_LOG="$WORK/compile.log"

INC_ARGS=()
for d in $ISH_HEADER_SEARCH_PATHS; do
    INC_ARGS+=("-I$d")
done
DEF_ARGS=()
for d in $ISH_DEFINES $ISH_HOST_ONLY_DEFINES; do
    DEF_ARGS+=("-D$d")
done
LIB_ARGS=(
    "-Wl,-force_load,$ISH_LIBS_DIR/libish.a"
    "-Wl,-force_load,$ISH_LIBS_DIR/libish_emu.a"
    "-Wl,-force_load,$ISH_LIBS_DIR/libfakefs.a"
)
SYS_ARGS=(-L"$ISH_LIBS_DIR" -lsqlite3 -lpthread -lm -framework CoreFoundation -framework Foundation)

log "编译 LumoLinux.c + HostCheck.c（Apple clang，arm64 macOS，-fblocks）"
set +e
run_watchdog "$BUILD_TIMEOUT" "$COMPILE_LOG" \
    "$CC" -arch arm64 -O1 -g -fblocks -fno-strict-aliasing \
    "${DEF_ARGS[@]}" "${INC_ARGS[@]}" \
    $ISH_LDFLAGS \
    "$PROJECT_DIR/MinisKit/Alpine/LumoLinux.c" \
    "$PROJECT_DIR/Tests/Alpine/HostCheck.c" \
    -o "$BIN" "${LIB_ARGS[@]}" "${SYS_ARGS[@]}"
compile_rc=$?
set -e
if [ "$compile_rc" -ne 0 ]; then
    printf -- '----- 编译/链接输出 -----\n' >&2
    cat "$COMPILE_LOG" >&2 || true
    printf -- '-------------------------\n' >&2
    if [ "$compile_rc" = 124 ]; then
        die "宿主自测程序编译超时（${BUILD_TIMEOUT}s）"
    fi
    die "宿主自测程序编译/链接失败（exit ${compile_rc}）"
fi
[ -s "$BIN" ] || die "编译没有产出可执行文件：$BIN"
ARCHS="$(xcrun lipo -archs "$BIN" 2>/dev/null || true)"
[ "$ARCHS" = "arm64" ] || die "自测程序架构不是纯 arm64：${ARCHS:-未知}"
PLAT="$(xcrun otool -l "$BIN" 2>/dev/null | awk '/cmd LC_BUILD_VERSION/{f=1} f && $1=="platform"{print $2; exit}' || true)"
if [ -n "$PLAT" ] && [ "$PLAT" != "1" ]; then
    die "自测程序平台不是 macOS（LC_BUILD_VERSION.platform=${PLAT}，期望 1）"
fi
ok "自测程序已编译：${BIN}（arm64 macOS）"

# ---- 5. 运行（带超时） ------------------------------------------------------
TEST_LOG="$WORK/hostcheck.log"
: > "$TEST_LOG"
log "运行 HostCheck（超时 ${TIMEOUT}s）：$BIN \"$ROOTFS_DATA\" \"$EXCHANGE\""
set +e
run_watchdog "$TIMEOUT" "$TEST_LOG" "$BIN" "$ROOTFS_DATA" "$EXCHANGE"
test_rc=$?
set -e

printf '\n===== HostCheck 输出（%s）=====\n' "$TEST_LOG"
cat "$TEST_LOG" || true
printf '===== HostCheck 输出结束 =====\n\n'

if [ "$test_rc" = 124 ]; then
    die "宿主自测超时（${TIMEOUT}s 内未结束，已强制终止）。日志：$TEST_LOG"
fi
if [ "$test_rc" -ne 0 ]; then
    die "宿主自测失败（HostCheck 退出码 ${test_rc}；2=断言失败，见上面的 HOST CHECK FAILED 行）。日志：$TEST_LOG"
fi
grep -Fx 'LUMO_ALPINE_HOST_PASS' "$TEST_LOG" >/dev/null || die "HostCheck 退出码 0 但输出里没有 LUMO_ALPINE_HOST_PASS 标记，按失败处理。日志：$TEST_LOG"

# 成功时工作目录会被清理，先把日志留一份稳定副本（仍在 .ishbuild/host 下，不碰 iphoneos 输出）
mkdir -p "$OUT/host"
cp "$TEST_LOG" "$OUT/host/last-hostcheck.log" 2>/dev/null || true

ok "宿主自测通过（LUMO_ALPINE_HOST_PASS，profile=host，${ISH_PIN}）"
printf '  rootfs : %s\n' "$ROOTFS_DATA"
printf '  libs   : %s\n' "$ISH_LIBS_DIR"
printf '  log    : %s\n' "$OUT/host/last-hostcheck.log"
exit 0
