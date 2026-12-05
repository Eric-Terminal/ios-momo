#!/bin/sh
set -eu

script_dir=$(CDPATH= cd -- "$(dirname -- "$0")" && pwd)
project_dir=$(CDPATH= cd -- "$script_dir/.." && pwd)
. "$project_dir/Core/VERSION"

for forbidden_path in \
    Config/Local.xcconfig \
    PLAN.md \
    docs/device-validation.md \
    Frameworks/MihomoCore.xcframework
do
    if git -C "$project_dir" ls-files --error-unmatch "$forbidden_path" >/dev/null 2>&1; then
        echo "隐私检查失败：$forbidden_path 不得被 Git 跟踪。" >&2
        exit 1
    fi
done

actual_go_version=$(go env GOVERSION | sed 's/^go//')
if [ "$actual_go_version" != "$GO_VERSION" ]; then
    echo "Go 版本不一致，期望 $GO_VERSION，实际 $actual_go_version。" >&2
    exit 1
fi

derived_root=$(mktemp -d)
trap 'chmod -R u+w "$derived_root" 2>/dev/null || true; rm -rf "$derived_root"' EXIT HUP INT TERM

echo "准备固定的 mihomo 上游。"
"$project_dir/Core/scripts/prepare-upstream.sh"

echo "验证 mihomo 稳定版本检查器。"
"$project_dir/Core/scripts/test-check-upstream.sh"

echo "运行 Go 与 race 测试。"
go -C "$project_dir/Core/mobile" test ./...
go -C "$project_dir/Core/mobile" test -race ./...

echo "运行 Swift 单元测试。"
swift test --package-path "$project_dir"
swift run \
    --package-path "$project_dir/Tests/TemporaryInspectionHarness" \
    TemporaryInspectionHarness

echo "验证 C ABI 与 XCFramework。"
"$project_dir/Core/scripts/test-c-abi.sh"
"$project_dir/Core/scripts/build-xcframework.sh"

echo "重新生成 Xcode 工程并执行两个 SDK 的无签名构建。"
xcodegen generate --spec "$project_dir/project.yml"
xcodebuild \
    -project "$project_dir/ClashVergeIOS.xcodeproj" \
    -scheme ClashVergeIOS \
    -configuration Debug \
    -sdk iphonesimulator \
    -destination 'generic/platform=iOS Simulator' \
    -derivedDataPath "$derived_root/simulator" \
    CODE_SIGNING_ALLOWED=NO \
    build
xcodebuild \
    -project "$project_dir/ClashVergeIOS.xcodeproj" \
    -scheme ClashVergeIOS \
    -configuration Debug \
    -sdk iphoneos \
    -destination 'generic/platform=iOS' \
    -derivedDataPath "$derived_root/device" \
    CODE_SIGNING_ALLOWED=NO \
    CODE_SIGNING_REQUIRED=NO \
    build

echo "归档当前构建依赖的许可证。"
"$project_dir/Core/scripts/archive-licenses.sh"

if ! git -C "$project_dir" diff --quiet \
    || ! git -C "$project_dir" diff --cached --quiet
then
    echo "验收后存在已跟踪文件变化，请检查生成物或未提交修改。" >&2
    exit 1
fi

echo "源码仓库完整验收通过。"
