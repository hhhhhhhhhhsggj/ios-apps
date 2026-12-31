#!/bin/bash
# Generated from studio.yml commands. No signing credentials or publishing permissions needed.
set -euo pipefail
cd "$(dirname "$0")/.."
export RUNNER_TEMP="$(mktemp -d)"
export HOMEBREW_NO_AUTO_UPDATE=1
export HOMEBREW_NO_INSTALL_CLEANUP=1
mkdir -p out
trap 'if test -s "$RUNNER_TEMP/xcodebuild-guest.log"; then cp "$RUNNER_TEMP/xcodebuild-guest.log" out/build.log; fi' EXIT
xcodebuild -version
xcrun --sdk iphoneos --show-sdk-version

echo '== Install build tools =='
(
need=()
for pkg in xcodegen meson ninja llvm lld e2fsprogs zstd; do
  brew list --versions "$pkg" >/dev/null 2>&1 || need+=("$pkg")
done
if [ "${#need[@]}" -gt 0 ]; then brew install "${need[@]}"; fi
python3 --version
go version || brew install go

)

echo '== Verify on-device Swift frontend, linker and SDK file index =='
(
set -eu
cd MinisKit
python3 DeviceBuild/prepare.py
sh Tests/Studio/check.sh

)

echo '== Prepare iSH and Alpine userland =='
(
set -eu
cd MinisKit
bash ISHBuild/prepare-kernel.sh prepare
bash ISHBuild/prepare-rootfs.sh --packer=python
cp .ishbuild/ish/LICENSE.md MinisKit/Resources/Alpine/iSH-License.md
cp .ishbuild/ish/LICENSE.IOS MinisKit/Resources/Alpine/iSH-iOS.txt

)

echo '== Build built-in GuestKit root image =='
(
set -eu
cd MinisKit
ROOTFS="$PWD/.ishbuild/work/alpine-rootfs/plain"
DEST="$PWD/MinisKit/Resources/GuestKit/root"
E2FS="$(brew --prefix e2fsprogs)/sbin"
test -d "$ROOTFS"
mkdir -p "$DEST"
mkfile -n 256m "$DEST/root.ext4"
"$E2FS/mke2fs" -q -F -t ext4 -b 4096 -I 256 -m 1 -L guestkit \
  -E lazy_itable_init=0,lazy_journal_init=0,nodiscard,root_owner=0:0 \
  -d "$ROOTFS" "$DEST/root.ext4" 256M
printf '{"version":2,"disk":"root.ext4"}\n' > "$DEST/swipterm.json"
printf 'alpine=3.21.3\nkernel=swipterm-native\n' > "$DEST/.revision"
"$E2FS/e2fsck" -fn "$DEST/root.ext4" >/tmp/e2fsck.log 2>&1 || { cat /tmp/e2fsck.log; exit 1; }
"$E2FS/dumpe2fs" -h "$DEST/root.ext4" 2>/dev/null | grep -E 'Block size: *4096|Inode size: *256'
ls -lh "$DEST"

)

echo '== Audit pinned Swipterm API =='
(
set -eu
cd MinisKit
python3 DeviceBuild/guest_dependency.py

)

echo '== Prepare frameworks and assets =='
(
set -eu
cd MinisKit
bash LLMBuild/prepare-llama.sh
bash LLMBuild/prepare-llama.sh --check
mkdir -p MinisKit/Resources/fonts MinisKit/Resources/NodeMobile
curl -fsSL --retry 3 --max-time 300 -o MinisKit/Resources/fonts/SourceHanSansSC-Regular.otf \
  https://cdn.jsdelivr.net/gh/adobe-fonts/source-han-sans@release/OTF/SimplifiedChinese/SourceHanSansSC-Regular.otf
curl -fsSL --retry 3 --max-time 400 -o /tmp/nodemobile.zip \
  https://github.com/nodejs-mobile/nodejs-mobile/releases/download/v18.20.4/nodejs-mobile-v18.20.4-ios.zip
mkdir -p /tmp/nodemobile && unzip -q /tmp/nodemobile.zip -d /tmp/nodemobile
cp -R /tmp/nodemobile/NodeMobile.xcframework MinisKit/Resources/NodeMobile/

)

echo '== Build iSH guest support =='
(
set -eu
cd MinisKit
bash ISHBuild/prepare-kernel.sh --profile iphoneos all --jobs 4

)

echo '== Generate GuestKit project and resolve SwiftPM =='
(
set -eu
cd MinisKit
rm -rf MinisKit.xcodeproj
xcodegen generate --spec project-studio.yml
xcodebuild -resolvePackageDependencies -project MinisKit.xcodeproj -scheme MinisKit -sdk iphoneos

)

echo '== Build actual GuestKit Linux engine =='
(
set -o pipefail
cd MinisKit
xcodebuild -project MinisKit.xcodeproj -scheme MinisKit -sdk iphoneos -configuration Release \
  -derivedDataPath "$RUNNER_TEMP/dd" CODE_SIGNING_ALLOWED=NO CODE_SIGNING_REQUIRED=NO \
  CODE_SIGN_IDENTITY='' CODE_SIGN_ENTITLEMENTS='' build 2>&1 | tee "$RUNNER_TEMP/xcodebuild-guest.log"

)

echo '== Package and verify Studio IPA =='
(
set -eu
APP=$(find "$RUNNER_TEMP/dd/Build/Products/Release-iphoneos" -maxdepth 1 -name '*.app' | head -1)
test -n "$APP"
BIN="$APP/$(/usr/libexec/PlistBuddy -c 'Print :CFBundleExecutable' "$APP/Info.plist")"
nm -g "$BIN" > "$RUNNER_TEMP/symbols.txt"
grep -q '_swipterm_boot' "$RUNNER_TEMP/symbols.txt"
strings "$BIN" > "$RUNNER_TEMP/names.txt"
grep -q SwiptermKernel "$RUNNER_TEMP/names.txt"
test -f "$APP/GuestKit/root/swipterm.json"
test -f "$APP/GuestKit/root/root.ext4"
test -s "$APP/StudioResourceDir/runtime.deflate"
test -s "$APP/StudioResourceDir/clang/include/stddef.h"
test -s "$APP/iphoneos-27.2.json"
test -s "$APP/Notices/Appwright-LICENSE.txt"
test ! -e "$APP/SDK/iphoneos"
test -f "$APP/pets/lilac.png"
for pet in azure lilac maple mist cobalt noir frost; do test -s "$APP/pets/$pet.png"; done
mkdir -p out/Payload
cp -R "$APP" out/Payload/
python3 MinisKit/DeviceBuild/sign_bundle.py out/Payload/MinisKit.app
codesign --verify --deep --strict --verbose=2 out/Payload/MinisKit.app
cd out && zip -qry Lumo-Studio.ipa Payload
shasum -a 256 Lumo-Studio.ipa

)

(cd out && shasum -a 256 Lumo-Studio.ipa > SHA256SUMS.txt)
