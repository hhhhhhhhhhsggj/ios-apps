#!/bin/sh
set -eu
cd "$(dirname "$0")/../.."
work=$(mktemp -d)
trap 'rm -f "$work/check"; rmdir "$work"' EXIT
xcrun --sdk macosx swiftc -parse-as-library -swift-version 5 DeviceBuild/Sources/Appwright/*.swift \
 DeviceBuild/Sources/StudioSDK.swift DeviceBuild/Sources/StudioProject.swift \
 Tests/Studio/StudioChecks.swift -o "$work/check"
"$work/check" "$PWD/DeviceBuild/iphoneos-27.2.json"
xcrun --sdk iphoneos swiftc -typecheck -swift-version 5 -target arm64-apple-ios17.0 \
 -sdk "$(xcrun --sdk iphoneos --show-sdk-path)" -I DeviceBuild/.local/headers \
 DeviceBuild/Sources/Appwright/*.swift DeviceBuild/Sources/StudioSDK.swift \
 DeviceBuild/Sources/StudioProject.swift DeviceBuild/Sources/StudioCompiler.swift
