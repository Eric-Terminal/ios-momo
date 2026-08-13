#!/bin/sh
set -eu

script_dir=$(CDPATH= cd -- "$(dirname -- "$0")" && pwd)
project_dir=$(CDPATH= cd -- "$script_dir/../.." && pwd)
. "$project_dir/Core/VERSION"

"$script_dir/prepare-upstream.sh"

build_dir="$project_dir/Core/mobile/build/host-test"
mkdir -p "$build_dir"
go -C "$project_dir/Core/mobile" build \
    -buildmode=c-archive \
    -trimpath \
    -tags "$BUILD_TAGS" \
    -ldflags "-s -w -buildid= -X github.com/metacubex/mihomo/constant.Version=$MIHOMO_TAG" \
    -o "$build_dir/libMihomoCore.a" .

clang \
    -I "$project_dir/Core/mobile/include" \
    "$project_dir/Core/mobile/test/cabi_smoke.c" \
    "$build_dir/libMihomoCore.a" \
    -framework CoreFoundation \
    -framework Security \
    -lresolv \
    -o "$build_dir/cabi_smoke"

fixture_dir=$(mktemp -d)
trap 'rm -r "$fixture_dir"' EXIT HUP INT TERM
fixture_path="$fixture_dir/canonical.json"
printf '%s\n' '{"mode":"rule","log-level":"silent","rules":["MATCH,DIRECT"],"tun":{"enable":false,"stack":"system"}}' > "$fixture_path"
"$build_dir/cabi_smoke" "$fixture_dir" "$fixture_path"

echo "C ABI 生命周期与调用方缓冲区测试通过。"
