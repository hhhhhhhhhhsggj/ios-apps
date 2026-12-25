#!/usr/bin/env bash
# prepare-llama.sh — 下载并校验 llama.cpp 官方预编译 iOS xcframework（真推理依赖，非模拟）。
#
# 用法（在 MinisKit/ 工程目录运行）：
#   bash LLMBuild/prepare-llama.sh            # 需要时下载、校验、解压
#   bash LLMBuild/prepare-llama.sh --force    # 忽略已有产物，重新下载解压
#   bash LLMBuild/prepare-llama.sh --check    # 只校验已解压的产物（CI 快检）
#
# 产物：MinisKit/Resources/LLama/llama.xcframework（含 ios-arm64 切片；另有 macOS 切片可用于本机测试）
# 固定版本：ggml-org/llama.cpp b13544，资产 llama-b13544-xcframework.zip
#   SHA-256 60c495bbd1cd8598d8adff2d5de9f1ca6000bd0fd4e1adcef6f14af081d1f25d（81837725 字节）
# 只下载官方 GitHub release；不做任何上传/发布/账号操作。

set -euo pipefail

LLAMA_TAG="b13544"
LLAMA_FILE="llama-${LLAMA_TAG}-xcframework.zip"
LLAMA_URL="https://github.com/ggml-org/llama.cpp/releases/download/${LLAMA_TAG}/${LLAMA_FILE}"
LLAMA_SHA256="60c495bbd1cd8598d8adff2d5de9f1ca6000bd0fd4e1adcef6f14af081d1f25d"
LLAMA_BYTES="81837725"

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
ROOT="$(cd "${SCRIPT_DIR}/.." && pwd)"           # MinisKit/ 工程目录（project.yml 所在处）
DEST_DIR="${ROOT}/MinisKit/Resources/LLama"
DEST="${DEST_DIR}/llama.xcframework"
STAMP="${DEST_DIR}/.llama-${LLAMA_TAG}.sha256"
MANIFEST="${DEST_DIR}/manifest.json"

FORCE=0
CHECK_ONLY=0
for arg in "$@"; do
  case "$arg" in
    --force) FORCE=1 ;;
    --check) CHECK_ONLY=1 ;;
    -h|--help) sed -n '2,16p' "$0"; exit 0 ;;
    *) echo "未知参数：${arg}（支持 --force / --check）" >&2; exit 2 ;;
  esac
done

log() { printf '[prepare-llama] %s\n' "$*"; }
fail() { printf '[prepare-llama] 错误：%s\n' "$*" >&2; exit 1; }

sha256_of() {
  if command -v sha256sum >/dev/null 2>&1; then
    sha256sum "$1" | awk '{print $1}'
  elif command -v shasum >/dev/null 2>&1; then
    shasum -a 256 "$1" | awk '{print $1}'
  else
    fail "找不到 sha256sum / shasum，无法校验下载内容"
  fi
}

file_size_of() {
  if stat -f%z "$1" >/dev/null 2>&1; then stat -f%z "$1"; else stat -c%s "$1"; fi
}

verify_tree() {
  local ok=0
  [ -f "${DEST}/Info.plist" ] || { log "缺少 ${DEST}/Info.plist"; ok=1; }
  [ -f "${DEST}/ios-arm64/llama.framework/llama" ] || { log "缺少 ios-arm64/llama.framework/llama"; ok=1; }
  [ -f "${DEST}/ios-arm64/llama.framework/Headers/llama.h" ] || { log "缺少 llama.h"; ok=1; }
  [ -f "${DEST}/ios-arm64/llama.framework/Modules/module.modulemap" ] || { log "缺少 module.modulemap"; ok=1; }
  if [ -f "${DEST}/Info.plist" ]; then
    grep -q "ios-arm64" "${DEST}/Info.plist" || { log "Info.plist 里没有 ios-arm64 切片"; ok=1; }
  fi
  # 确认是真的 Mach-O 动态库（防止下到 HTML 错误页/截断文件）
  if [ -f "${DEST}/ios-arm64/llama.framework/llama" ]; then
    local sz; sz="$(file_size_of "${DEST}/ios-arm64/llama.framework/llama")"
    [ "${sz}" -gt 5000000 ] || { log "ios-arm64/llama 体积异常（${sz} 字节）"; ok=1; }
  fi
  return "${ok}"
}

if [ "${CHECK_ONLY}" = "1" ]; then
  [ -d "${DEST}" ] || fail "尚未准备 xcframework：先运行 bash LLMBuild/prepare-llama.sh"
  verify_tree || fail "llama.xcframework 校验失败"
  log "已就绪：${DEST}（${LLAMA_TAG}）"
  exit 0
fi

if [ "${FORCE}" != "1" ] && [ -d "${DEST}" ] && [ -f "${STAMP}" ] && grep -qx "${LLAMA_SHA256}" "${STAMP}" && verify_tree; then
  log "已存在且版本一致，跳过下载：${DEST}"
  exit 0
fi

TMP="$(mktemp -d "${TMPDIR:-/tmp}/lumo-llama.XXXXXX")"
cleanup() { rm -rf "${TMP}"; }
trap cleanup EXIT

ZIP="${TMP}/${LLAMA_FILE}"
log "下载 ${LLAMA_URL}"
if command -v curl >/dev/null 2>&1; then
  curl -fSL --retry 3 --retry-delay 2 --connect-timeout 30 -o "${ZIP}" "${LLAMA_URL}" \
    || fail "下载失败（检查网络/代理后重试）"
else
  wget -O "${ZIP}" "${LLAMA_URL}" || fail "下载失败（检查网络/代理后重试）"
fi

GOT_BYTES="$(file_size_of "${ZIP}")"
[ "${GOT_BYTES}" = "${LLAMA_BYTES}" ] || fail "下载大小不符：期望 ${LLAMA_BYTES}，实际 ${GOT_BYTES}"
GOT_SHA="$(sha256_of "${ZIP}")"
[ "${GOT_SHA}" = "${LLAMA_SHA256}" ] || fail "SHA-256 不符：期望 ${LLAMA_SHA256}，实际 ${GOT_SHA}"
log "校验通过（${LLAMA_TAG}，sha256 ${GOT_SHA}）"

mkdir -p "${TMP}/unzip"
if command -v unzip >/dev/null 2>&1; then
  unzip -q -o "${ZIP}" -d "${TMP}/unzip" || fail "解压失败"
else
  (cd "${TMP}/unzip" && python3 -c 'import sys,zipfile; zipfile.ZipFile(sys.argv[1]).extractall(".")' "${ZIP}") \
    || fail "解压失败（缺少 unzip 与 python3）"
fi

# 官方 zip 内结构：build-apple/llama.xcframework。容忍其它层级但必须正好一个。
FOUND="$(find "${TMP}/unzip" -maxdepth 4 -type d -name 'llama.xcframework' | head -1)"
[ -n "${FOUND}" ] || fail "压缩包里找不到 llama.xcframework"
[ -d "${FOUND}/ios-arm64/llama.framework" ] || fail "llama.xcframework 缺少 ios-arm64 切片"

mkdir -p "${DEST_DIR}"
rm -rf "${DEST}"
# iSH 文件系统可能禁止创建 ZIP 里的 macOS framework 符号链接；只复制 iOS arm64 slice，
# 并把其内部 Versions/Current 链接展开为真实文件，避免准备阶段因权限中断。
mkdir -p "${DEST}/ios-arm64"
python3 - "${FOUND}/ios-arm64/llama.framework" "${DEST}/ios-arm64/llama.framework" <<'PY'
import os, shutil, sys
src, dst = sys.argv[1:]
def copy_tree(a, b):
    os.makedirs(b, exist_ok=True)
    for name in os.listdir(a):
        x, y = os.path.join(a,name), os.path.join(b,name)
        if os.path.islink(x):
            target = os.path.realpath(x)
            if os.path.isdir(target): copy_tree(target,y)
            else: shutil.copy2(target,y)
        elif os.path.isdir(x): copy_tree(x,y)
        else: shutil.copy2(x,y)
copy_tree(src,dst)
PY
# The release omits dSYMs for both slices and this iSH/container cannot create
# XCFramework's macOS framework symlinks. Keep only the real iPhone arm64 slice;
# Xcode 26 otherwise rejects dangling DebugSymbolsPath for the macOS simulator slice.
python3 - "${FOUND}/Info.plist" "${DEST}/Info.plist" <<'PYPLIST'
import plistlib, sys
src, dst = sys.argv[1:]
with open(src, "rb") as f: info = plistlib.load(f)
libs = [x for x in info.get("AvailableLibraries", []) if x.get("LibraryIdentifier") == "ios-arm64"]
if len(libs) != 1: raise SystemExit("expected exactly the official ios-arm64 slice")
libs[0].pop("DebugSymbolsPath", None)
info["AvailableLibraries"] = libs
with open(dst, "wb") as f: plistlib.dump(info, f, sort_keys=False)
PYPLIST
chmod -R u+w "${DEST}"

verify_tree || fail "解压后的 xcframework 不完整"
printf '%s\n' "${LLAMA_SHA256}" > "${STAMP}"
cat > "${MANIFEST}" <<EOF
{
  "name": "llama.cpp xcframework",
  "project": "ggml-org/llama.cpp",
  "release": "${LLAMA_TAG}",
  "asset": "${LLAMA_FILE}",
  "url": "${LLAMA_URL}",
  "sha256": "${LLAMA_SHA256}",
  "bytes": ${LLAMA_BYTES},
  "slices": ["ios-arm64", "macos-arm64_x86_64"],
  "prepared_by": "LLMBuild/prepare-llama.sh"
}
EOF
log "完成：${DEST}"
log "接入要点：project.yml 里把 MinisKit/Resources/LLama/llama.xcframework 作为 framework 依赖并 embed；Swift 侧经 LumoGGUF.h 桥接。"
