#!/bin/sh
set -eu

script_dir=$(CDPATH= cd -- "$(dirname -- "$0")" && pwd)
project_dir=$(CDPATH= cd -- "$script_dir/../.." && pwd)
. "$project_dir/Core/VERSION"

"$script_dir/prepare-upstream.sh"

actual_go_version=$(go env GOVERSION | sed 's/^go//')
if [ "$actual_go_version" != "$GO_VERSION" ]; then
    echo "Go 版本不一致，期望 $GO_VERSION，实际 $actual_go_version。" >&2
    exit 1
fi

build_dir="$project_dir/Core/mobile/build"
device_dir="$build_dir/device"
simulator_arm64_dir="$build_dir/simulator-arm64"
simulator_x86_64_dir="$build_dir/simulator-x86_64"
simulator_dir="$build_dir/simulator"
output="$project_dir/Frameworks/MihomoCore.xcframework"
header_dir="$project_dir/Core/mobile/include"
ldflags="-s -w -buildid= -X github.com/metacubex/mihomo/constant.Version=$MIHOMO_TAG"

mkdir -p "$device_dir" "$simulator_arm64_dir" "$simulator_x86_64_dir" "$simulator_dir" "$project_dir/Frameworks"

build_archive() {
    sdk=$1
    architecture=$2
    destination=$3
    cache_dir="$build_dir/go-cache/$sdk-$architecture"
    mkdir -p "$cache_dir"
    APPLE_SDK=$sdk \
    GOOS=ios \
    GOARCH=$architecture \
    CGO_ENABLED=1 \
    CC="$script_dir/clangwrap.sh" \
    GOCACHE="$cache_dir" \
    IPHONEOS_DEPLOYMENT_TARGET=17.0 \
    go -C "$project_dir/Core/mobile" build \
        -buildmode=c-archive \
        -trimpath \
        -tags "$BUILD_TAGS" \
        -ldflags "$ldflags" \
        -o "$destination/libMihomoCore.a" .
}

build_archive iphoneos arm64 "$device_dir"
build_archive iphonesimulator arm64 "$simulator_arm64_dir"
build_archive iphonesimulator amd64 "$simulator_x86_64_dir"

lipo -create \
    "$simulator_arm64_dir/libMihomoCore.a" \
    "$simulator_x86_64_dir/libMihomoCore.a" \
    -output "$simulator_dir/libMihomoCore.a"

if [ -d "$output" ]; then
    rm -r "$output"
fi
xcodebuild -create-xcframework \
    -library "$device_dir/libMihomoCore.a" -headers "$header_dir" \
    -library "$simulator_dir/libMihomoCore.a" -headers "$header_dir" \
    -output "$output"

echo "已生成 $output"
