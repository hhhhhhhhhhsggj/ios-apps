#!/usr/bin/env bash
# ============================================================================
# Lumo · iSH (ARM64) Alpine 根文件系统准备脚本  —— 仅在 CI / 开发机上运行
# ============================================================================
# 产物（写入统一的 CI 资源目录 MinisKit/MinisKit/Resources/Alpine/）：
#   alpine-rootfs.zip   iSH fakefs 树（alpine-rootfs/{data/**,meta.db}），
#                       由 App 内 AlpineRoot.prepare() 解包到沙盒
#   manifest.json       把该 zip 绑定到「固定 SHA256 的官方 Alpine minirootfs」
#
# 可信链路（全部 fail-closed）：
#   1. 下载官方 Alpine aarch64 minirootfs（或复用缓存 / 本地 ALPINE_TARBALL），
#      校验钉死的 SHA256，不匹配直接失败。
#   2. 用本仓库 lib/alpine_rootfs.py 安全解包（拒绝越界 / 绝对路径 / 穿过符号
#      链接写入），只做必要的 rootfs 调整（/etc/passwd root shell、resolv.conf、
#      /etc/profile 默认值、缺失的 /proc /sys /dev … 目录），不执行任何 guest 代码。
#   3. 打包成 iSH fakefs：优先使用上游 OpenMinis/ish-arm64（钉死 commit，
#      校验 fakefs 源码文件 SHA256）的 tools/fakefsify；工具链不可用或其产物
#      未通过校验时回退到等价实现的纯 Python packer。
#   4. 结构 + 语义校验：meta.db schema/user_version、每条 paths 都有 stats 且宿主
#      文件存在、宿主树无多余条目、/bin/sh、/bin/busybox（AArch64 ELF）、
#      /etc/alpine-release、/etc/passwd、必需目录。
#   5. 生成确定性 zip + manifest.json（先写 .tmp 再原子 rename）。
#
# 用法：
#   ISHBuild/prepare-rootfs.sh [--packer auto|fakefsify|python] [--clean]
# 常用环境变量：
#   ALPINE_RESOURCE_DIR  覆盖输出目录（默认 <MinisKit>/MinisKit/Resources/Alpine）
#   ISH_SOURCE_DIR       上游 iSH 源码（默认 <MinisKit>/.ishbuild/ish，由他人准备）
#   ISHBUILD_WORK_DIR    中间产物目录（默认 <MinisKit>/.ishbuild/work/alpine-rootfs）
#   ALPINE_CACHE_DIR     下载缓存（默认 <MinisKit>/.ishbuild/cache）
#   ALPINE_TARBALL       本地已有 tarball（仍强制校验 SHA256）
#   ALPINE_MIRROR        镜像基址（默认 https://dl-cdn.alpinelinux.org/alpine）
#   FAKEFSIFY            预编译好的 fakefsify 可执行文件（跳过编译）
#   REBUILD_TOOLS=1      强制重新编译 fakefsify
#   SKIP_ISH_SOURCE_CHECK=1  跳过上游源码摘要校验（仅本地调试，不用于 CI）
# ============================================================================
set -euo pipefail
export LC_ALL=C

# ---------------------------------------------------------------------------
# 固定上游版本（修改这里 = 一次受审计的升级）
# ---------------------------------------------------------------------------
ISH_REPO="https://github.com/OpenMinis/ish-arm64"
ISH_COMMIT="8a61cd5d3a6e226d6a56cfd556123b8658225f69"

ALPINE_BRANCH="v3.21"
ALPINE_VERSION="3.21.3"
ALPINE_ARCH="aarch64"
ALPINE_TARBALL_FILE="alpine-minirootfs-${ALPINE_VERSION}-${ALPINE_ARCH}.tar.gz"
ALPINE_TARBALL_SHA256="ead8a4b37867bd19e7417dd078748e2312c0aea364403d96758d63ea8ff261ea"
ALPINE_MIRROR="${ALPINE_MIRROR:-https://dl-cdn.alpinelinux.org/alpine}"
ALPINE_TARBALL_URL="${ALPINE_MIRROR}/${ALPINE_BRANCH}/releases/${ALPINE_ARCH}/${ALPINE_TARBALL_FILE}"

# 钉死 commit 下 fakefs 相关源码的 SHA256（git 元数据缺失时仍能验证源码身份）
ISH_PINNED_FILES="
tools/fakefs.c 37e3d6dc498d226e1739468fbaec2fa83af370bb4e9346b0ad51ac3c0740fcaf
tools/fakefs.h 2555eaf71b80d1266419e07720eb77f3fafd71f0c8bf6862ad8fc881ee8e2ccb
tools/fakefsify.c 477721b817d6dbfcd16920083189fb36c8baf2ea61fc5885b9b5c0db5f67d51d
fs/fake-db.h c9f0d61d9fd530b935bd0b433bf60196d369331ea0fd2527fa1d8a73f5df1dc2
fs/fake-db.c 2b4f628143a7bb6bb7ace8c2cc3e12747709d441e3d8621c13fcdaa29a2fb2ef
tools/meson.build 480f245d74f7ef0a28a678196ce68a89c199c2ffe3ff0eaa22f07c482d716529
util/fchdir.c 08bddafa0386e830b025c4c3713e4eb310079415c17641fe0aec1690e1409127
meson.build ba52d9b98d44289229092933cac70954a2d4f061ea2dac909b9e5e4edce230d9
meson_options.txt 7e21824fd2b5957bd5372455a64672098f540ca8ed6cab0a89d39512adfea499
"

# ---------------------------------------------------------------------------
# 路径
# ---------------------------------------------------------------------------
SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
PROJECT_DIR="$(cd "${SCRIPT_DIR}/.." && pwd)"            # MinisKit（project.yml 所在）
REPO_ROOT="$(cd "${PROJECT_DIR}/.." && pwd)"             # ios-apps
LIB_DIR="${SCRIPT_DIR}/lib"
HELPER="${LIB_DIR}/alpine_rootfs.py"

RES_DIR="${ALPINE_RESOURCE_DIR:-${PROJECT_DIR}/MinisKit/Resources/Alpine}"
ISH_SRC="${ISH_SOURCE_DIR:-${PROJECT_DIR}/.ishbuild/ish}"
WORK_DIR="${ISHBUILD_WORK_DIR:-${PROJECT_DIR}/.ishbuild/work/alpine-rootfs}"
CACHE_DIR="${ALPINE_CACHE_DIR:-${PROJECT_DIR}/.ishbuild/cache}"
FAKEFS_BUILD_DIR="${WORK_DIR}/fakefsify-build"

PACKER="auto"
DO_CLEAN=0

# ---------------------------------------------------------------------------
# 日志
# ---------------------------------------------------------------------------
log()  { printf '[prepare-rootfs] %s\n' "$*" >&2; }
step() { printf '\n[prepare-rootfs] === %s ===\n' "$*" >&2; }
warn() { printf '[prepare-rootfs] WARNING: %s\n' "$*" >&2; }
fail() { printf '[prepare-rootfs] ERROR: %s\n' "$*" >&2; exit 1; }

trap 'rc=$?; if [ $rc -ne 0 ]; then printf "[prepare-rootfs] FAILED (exit %d)\n" $rc >&2; fi' EXIT

usage() {
    sed -n '2,35p' "${BASH_SOURCE[0]}" | sed 's/^# \{0,1\}//'
    exit 0
}

while [ $# -gt 0 ]; do
    case "$1" in
        --packer)
            [ $# -ge 2 ] || fail "--packer 需要参数"
            PACKER="$2"; shift 2 ;;
        --packer=*)
            PACKER="${1#*=}"; shift ;;
        --clean)
            DO_CLEAN=1; shift ;;
        --help|-h)
            usage ;;
        *)
            fail "未知参数：${1}（--help 查看用法）" ;;
    esac
done
case "${PACKER}" in
    auto|fakefsify|python) ;;
    *) fail "--packer 只能是 auto|fakefsify|python（收到：${PACKER}）" ;;
esac

# ---------------------------------------------------------------------------
# 小工具
# ---------------------------------------------------------------------------
PYTHON="${PYTHON:-python3}"

sha256_of() {
    # $1 = file
    if command -v sha256sum >/dev/null 2>&1; then
        sha256sum "$1" | awk '{print $1}'
    elif command -v shasum >/dev/null 2>&1; then
        shasum -a 256 "$1" | awk '{print $1}'
    else
        "${PYTHON}" - "$1" <<'PY'
import hashlib, sys
h = hashlib.sha256()
with open(sys.argv[1], 'rb') as f:
    for chunk in iter(lambda: f.read(1 << 20), b''):
        h.update(chunk)
print(h.hexdigest())
PY
    fi
}

size_of() {
    # $1 = file
    if stat -f%z "$1" >/dev/null 2>&1; then
        stat -f%z "$1"
    else
        stat -c%s "$1"
    fi
}

have() { command -v "$1" >/dev/null 2>&1; }

helper() {
    "${PYTHON}" "${HELPER}" "$@"
}

require_prereqs() {
    have "${PYTHON}" || fail "缺少 python3（macOS runner 需自备 python3）"
    "${PYTHON}" -c 'import sys; sys.exit(0 if sys.version_info >= (3, 8) else 1)' \
        || fail "python3 版本需 >= 3.8（当前 $(${PYTHON} -V 2>&1)）"
    [ -f "${HELPER}" ] || fail "缺少辅助脚本 ${HELPER}"
    if ! have curl && ! have wget; then
        fail "需要 curl 或 wget 下载 Alpine minirootfs"
    fi
}

# ---------------------------------------------------------------------------
# 1. 拉取并校验官方 Alpine minirootfs
# ---------------------------------------------------------------------------
fetch_tarball() {
    step "1/6 获取并校验 Alpine minirootfs ${ALPINE_VERSION} (${ALPINE_ARCH})"

    TARBALL=""

    # 1a. 调用方显式提供的本地文件（仍强制校验）
    if [ -n "${ALPINE_TARBALL:-}" ]; then
        [ -f "${ALPINE_TARBALL}" ] || fail "ALPINE_TARBALL 不存在：${ALPINE_TARBALL}"
        TARBALL="${ALPINE_TARBALL}"
    fi

    # 1b. 缓存
    mkdir -p "${CACHE_DIR}"
    if [ -z "${TARBALL}" ] && [ -f "${CACHE_DIR}/${ALPINE_TARBALL_FILE}" ]; then
        TARBALL="${CACHE_DIR}/${ALPINE_TARBALL_FILE}"
        log "使用缓存：${TARBALL}"
    fi

    # 1c. 下载（先落临时文件，校验通过后再原子改名，避免污染缓存）
    if [ -z "${TARBALL}" ]; then
        local tmp="${CACHE_DIR}/.dl-${ALPINE_TARBALL_FILE}.$$"
        rm -f "${tmp}"
        log "下载 ${ALPINE_TARBALL_URL}"
        if have curl; then
            curl -fL --retry 3 --retry-delay 2 --connect-timeout 20 --max-time 600 \
                -o "${tmp}" "${ALPINE_TARBALL_URL}" || { rm -f "${tmp}"; fail "下载失败：${ALPINE_TARBALL_URL}"; }
        else
            wget -O "${tmp}" "${ALPINE_TARBALL_URL}" || { rm -f "${tmp}"; fail "下载失败：${ALPINE_TARBALL_URL}"; }
        fi
        TARBALL="${tmp}"
    fi

    log "校验 SHA256 ..."
    local actual
    actual="$(sha256_of "${TARBALL}")"
    if [ "${actual}" != "${ALPINE_TARBALL_SHA256}" ]; then
        # 只清理我们自己下载/缓存的副本，绝不删除调用方提供的文件
        case "${TARBALL}" in
            "${CACHE_DIR}/.dl-${ALPINE_TARBALL_FILE}."*|"${CACHE_DIR}/${ALPINE_TARBALL_FILE}")
                rm -f "${TARBALL}" ;;
        esac
        fail "Alpine tarball SHA256 不匹配（期望 ${ALPINE_TARBALL_SHA256}，实际 ${actual}）"
    fi
    log "SHA256 校验通过：${actual}"

    # 校验通过的下载产物进入缓存（本地/缓存来源无需移动）
    if [ "${TARBALL}" = "${CACHE_DIR}/.dl-${ALPINE_TARBALL_FILE}.$$" ]; then
        mv -f "${TARBALL}" "${CACHE_DIR}/${ALPINE_TARBALL_FILE}"
        TARBALL="${CACHE_DIR}/${ALPINE_TARBALL_FILE}"
    fi
    log "tarball: ${TARBALL} ($(size_of "${TARBALL}") 字节)"
}

# ---------------------------------------------------------------------------
# 2. 校验上游源码 / 编译 tools/fakefsify（可失败 -> 调用方决定是否回退）
# ---------------------------------------------------------------------------
verify_ish_source() {
    [ -d "${ISH_SRC}" ] || { warn "上游源码目录不存在：${ISH_SRC}"; return 1; }
    if [ "${SKIP_ISH_SOURCE_CHECK:-0}" = "1" ]; then
        warn "SKIP_ISH_SOURCE_CHECK=1：跳过 fakefs 源码摘要校验"
        return 0
    fi
    # 2a. 若带 git 元数据，要求 HEAD == 钉死 commit
    if have git && [ -e "${ISH_SRC}/.git" ] && git -C "${ISH_SRC}" rev-parse --verify HEAD >/dev/null 2>&1; then
        local head
        head="$(git -C "${ISH_SRC}" rev-parse HEAD)"
        if [ "${head}" != "${ISH_COMMIT}" ]; then
            warn "上游源码 HEAD=${head}，期望 ${ISH_COMMIT}"
            return 1
        fi
        log "上游源码 commit 匹配：${head}"
    else
        warn "上游源码无 .git 元数据，改为校验关键文件的 SHA256"
    fi
    # 2b. 关键文件摘要（fakefs 格式/工具/构建脚本）
    local path expected actual bad=0
    while read -r path expected; do
        [ -n "${path}" ] || continue
        if [ ! -f "${ISH_SRC}/${path}" ]; then
            warn "缺少上游文件：${ISH_SRC}/${path}"
            bad=1
            continue
        fi
        actual="$(sha256_of "${ISH_SRC}/${path}")"
        if [ "${actual}" != "${expected}" ]; then
            warn "上游文件摘要不匹配：${path}（期望 ${expected}，实际 ${actual}）"
            bad=1
        fi
    done <<< "${ISH_PINNED_FILES}"
    [ "${bad}" -eq 0 ] || return 1
    log "上游 fakefs 源码摘要全部匹配（${ISH_COMMIT:0:12}）"
    return 0
}

build_fakefsify() {
    # 成功时设置全局 FAKEFSIFY；失败返回 1（不退出，供 auto 回退）
    if [ -n "${FAKEFSIFY:-}" ] && [ -x "${FAKEFSIFY}" ]; then
        log "使用预编译 fakefsify：${FAKEFSIFY}"
        return 0
    fi
    local built="${FAKEFS_BUILD_DIR}/tools/fakefsify"
    if [ -x "${built}" ] && [ "${REBUILD_TOOLS:-0}" != "1" ]; then
        FAKEFSIFY="${built}"
        log "复用已编译 fakefsify：${built}"
        return 0
    fi

    verify_ish_source || return 1

    have meson || { warn "缺少 meson（brew install meson），无法编译 fakefsify"; return 1; }
    have ninja || { warn "缺少 ninja（brew install ninja），无法编译 fakefsify"; return 1; }

    mkdir -p "${WORK_DIR}"
    local build_log="${WORK_DIR}/fakefsify-build.log"
    if [ ! -f "${FAKEFS_BUILD_DIR}/build.ninja" ] || [ "${REBUILD_TOOLS:-0}" = "1" ]; then
        log "配置 native meson 构建（仅 tools/fakefsify，不用于设备）"
        rm -rf "${FAKEFS_BUILD_DIR}"
        if ! meson setup "${FAKEFS_BUILD_DIR}" "${ISH_SRC}" \
                --buildtype=release \
                -Dlog="" \
                -Dkernel=ish \
                -Dengine=asbestos \
                -Dguest_arch=arm64 >"${build_log}" 2>&1; then
            warn "meson setup 失败，日志末尾："
            tail -n 20 "${build_log}" >&2 || true
            return 1
        fi
    fi

    log "编译 tools/fakefsify"
    if ! ninja -C "${FAKEFS_BUILD_DIR}" tools/fakefsify >>"${build_log}" 2>&1; then
        warn "ninja 编译 fakefsify 失败，日志末尾："
        tail -n 20 "${build_log}" >&2 || true
        return 1
    fi
    [ -x "${built}" ] || { warn "编译结束但未找到 ${built}"; return 1; }
    FAKEFSIFY="${built}"
    log "fakefsify 就绪：${FAKEFSIFY}"
    return 0
}

# ---------------------------------------------------------------------------
# 3. 解包 + 调整（纯 python，不执行 guest 代码）
# ---------------------------------------------------------------------------
stage_plain_tree() {
    step "2/6 解包 Alpine minirootfs 并做最小调整"
    rm -rf "${WORK_DIR}/plain"
    mkdir -p "${WORK_DIR}"
    helper stage "${TARBALL}" "${WORK_DIR}/plain" --expected-release "${ALPINE_VERSION}" \
        > "${WORK_DIR}/stage.json"
    log "解包/调整完成：${WORK_DIR}/plain"
}

# ---------------------------------------------------------------------------
# 4. 打包为 iSH fakefs
# ---------------------------------------------------------------------------
pack_with_python() {
    rm -rf "${WORK_DIR}/fakefs"
    helper pack --plain "${WORK_DIR}/plain" --out "${WORK_DIR}/fakefs" > "${WORK_DIR}/pack.json"
    log "Python packer 完成：${WORK_DIR}/fakefs"
}

pack_with_fakefsify() {
    local tool="$1"
    rm -rf "${WORK_DIR}/fakefs" "${WORK_DIR}/plain.tar.gz"
    helper make-tar --plain "${WORK_DIR}/plain" --out "${WORK_DIR}/plain.tar.gz" > "${WORK_DIR}/make-tar.json"
    log "调用上游 fakefsify 导入 ${WORK_DIR}/plain.tar.gz"
    local out_log="${WORK_DIR}/fakefsify-import.log"
    if ! "${tool}" "${WORK_DIR}/plain.tar.gz" "${WORK_DIR}/fakefs" >"${out_log}" 2>&1; then
        warn "fakefsify 导入失败，日志末尾："
        tail -n 20 "${out_log}" >&2 || true
        return 1
    fi
    helper finalize --fakefs "${WORK_DIR}/fakefs" > "${WORK_DIR}/finalize.json" || return 1
    log "fakefsify 完成：${WORK_DIR}/fakefs"
    return 0
}

verify_fakefs() {
    helper verify --fakefs "${WORK_DIR}/fakefs" \
        --expected-release "${ALPINE_VERSION}" \
        --summary-json "${WORK_DIR}/verify.json" > /dev/null
}

# ---------------------------------------------------------------------------
# 5. 归档 + manifest
# ---------------------------------------------------------------------------
emit_outputs() {
    local used_packer="$1"
    step "5/6 生成确定性 zip"
    mkdir -p "${RES_DIR}"
    helper archive --fakefs "${WORK_DIR}/fakefs" --out "${RES_DIR}/alpine-rootfs.zip" \
        > "${WORK_DIR}/archive.json"

    step "6/6 生成 manifest.json"
    helper manifest \
        --zip "${RES_DIR}/alpine-rootfs.zip" \
        --out "${RES_DIR}/manifest.json" \
        --alpine-version "${ALPINE_VERSION}" \
        --tarball-file "${ALPINE_TARBALL_FILE}" \
        --tarball-url "${ALPINE_TARBALL_URL}" \
        --tarball-sha256 "${ALPINE_TARBALL_SHA256}" \
        --ish-repo "${ISH_REPO}" \
        --ish-commit "${ISH_COMMIT}" \
        --packer "${used_packer}" \
        --verify-json "${WORK_DIR}/verify.json" > "${WORK_DIR}/manifest-print.json"
}

print_summary() {
    local used_packer="$1"
    local zip="${RES_DIR}/alpine-rootfs.zip"
    cat >&2 <<EOF

============================================================
 Alpine rootfs 准备完成
------------------------------------------------------------
 输出目录 : ${RES_DIR}
   - alpine-rootfs.zip  $(size_of "${zip}") 字节
   - manifest.json
 Alpine   : v${ALPINE_VERSION} (${ALPINE_ARCH})
 Tarball  : ${ALPINE_TARBALL_FILE}
   sha256 : ${ALPINE_TARBALL_SHA256}
 iSH      : ${ISH_REPO} @ ${ISH_COMMIT}
 Packer   : ${used_packer}
 校验摘要 : ${WORK_DIR}/verify.json
============================================================
EOF
    cat "${WORK_DIR}/verify.json" >&2
    printf '\n' >&2
}

# ---------------------------------------------------------------------------
# clean
# ---------------------------------------------------------------------------
do_clean() {
    step "清理"
    rm -rf "${WORK_DIR}"
    rm -f "${RES_DIR}/alpine-rootfs.zip" "${RES_DIR}/alpine-rootfs.zip.tmp" \
          "${RES_DIR}/manifest.json" "${RES_DIR}/manifest.json.tmp"
    log "已删除中间产物与 ${RES_DIR} 下生成的 zip/manifest（缓存 tarball 保留）"
    exit 0
}

# ---------------------------------------------------------------------------
# main
# ---------------------------------------------------------------------------
main() {
    if [ "${DO_CLEAN}" = "1" ]; then
        do_clean
    fi

    log "仓库：${REPO_ROOT}"
    log "输出：${RES_DIR}"
    log "packer 模式：${PACKER}"

    require_prereqs
    fetch_tarball
    stage_plain_tree

    local used_packer=""

    if [ "${PACKER}" = "python" ]; then
        step "3/6 打包 fakefs（Python packer）"
        pack_with_python
        used_packer="python"
    else
        step "3/6 准备上游 tools/fakefsify（${ISH_COMMIT:0:12}）"
        if build_fakefsify; then
            step "4/6 打包 fakefs（上游 fakefsify）并校验"
            if pack_with_fakefsify "${FAKEFSIFY}" && verify_fakefs; then
                used_packer="fakefsify"
            elif [ "${PACKER}" = "fakefsify" ]; then
                fail "强制 fakefsify 模式失败（导入或校验未通过）"
            else
                warn "fakefsify 产物未通过校验，回退到 Python packer"
            fi
        elif [ "${PACKER}" = "fakefsify" ]; then
            fail "无法获得可用的 fakefsify（检查 ${ISH_SRC} / meson / ninja / libarchive）"
        fi

        if [ -z "${used_packer}" ]; then
            warn "使用 Python packer（与上游 fakefs 格式等价；未使用上游工具产物）"
            step "4/6 打包 fakefs（Python packer）"
            pack_with_python
            used_packer="python"
        fi
    fi

    if [ "${used_packer}" = "python" ]; then
        step "4/6 校验 fakefs 结构与语义"
        verify_fakefs
    fi

    emit_outputs "${used_packer}"
    print_summary "${used_packer}"
}

main "$@"
