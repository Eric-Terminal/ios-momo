#!/bin/sh
set -eu

sdk=${APPLE_SDK:-iphonesimulator}
minimum_version=${IPHONEOS_DEPLOYMENT_TARGET:-17.0}

case "$GOARCH" in
    arm64) clang_arch=arm64 ;;
    amd64) clang_arch=x86_64 ;;
    *)
        echo "不支持的 iOS Go 架构：$GOARCH" >&2
        exit 1
        ;;
esac

case "$sdk" in
    iphoneos) target="$clang_arch-apple-ios$minimum_version" ;;
    iphonesimulator) target="$clang_arch-apple-ios$minimum_version-simulator" ;;
    *)
        echo "不支持的 Apple SDK：$sdk" >&2
        exit 1
        ;;
esac

sdk_path=$(xcrun --sdk "$sdk" --show-sdk-path)
clang=$(xcrun --sdk "$sdk" --find clang)
exec "$clang" -target "$target" -isysroot "$sdk_path" "$@"
