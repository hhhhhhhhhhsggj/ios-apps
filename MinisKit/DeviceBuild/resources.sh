#!/bin/sh
# Executed only by the local Studio target; never copy a user's SDK or Swift project.
set -eu
[ "${PLATFORM_NAME:?}" = iphoneos ] || { echo 'error: Studio requires an arm64 iPhone target'; exit 1; }
src="${SRCROOT:?}/DeviceBuild/.local/ResourceDir"
dst="${TARGET_BUILD_DIR:?}/${UNLOCALIZED_RESOURCES_FOLDER_PATH:?}/StudioResourceDir"
[ -f "$src/runtime.deflate" ] && [ -f "$src/clang/include/stddef.h" ] || { echo 'error: run python3 DeviceBuild/prepare.py first'; exit 1; }
mkdir -p "$dst"
rsync -a --delete "$src/" "$dst/"
